import 'dart:math' as math;
import 'dart:ui';

import '../geometry/edge.dart';
import '../model/path_data.dart';
import '../model/shape.dart';

/// How the two handles of a point are connected when you drag one.
enum HandleType {
  /// Opposite and equally long.
  mirror,

  /// Opposite, each with its own length.
  aligned,

  independent,
}

/// Point of a path. The handles are in the same coordinates as the point.
/// Without a handle, the line is straight on that side.
class PathNode {
  const PathNode(this.at, {this.before, this.after});

  final Offset at;

  /// Handle to the previous and to the next point.
  final Offset? before;
  final Offset? after;

  bool get isCorner => before == null && after == null;

  PathNode map(Offset Function(Offset p) f) => PathNode(
    f(at),
    before: before == null ? null : f(before!),
    after: after == null ? null : f(after!),
  );

  PathNode moved(Offset delta) => map((p) => p + delta);

  PathNode get reversed => PathNode(at, before: after, after: before);

  PathNode withBefore(Offset? handle) =>
      PathNode(at, before: handle, after: after);

  PathNode withAfter(Offset? handle) =>
      PathNode(at, before: before, after: handle);

  /// Whether both handles lie on a straight line through the point.
  bool get isSmooth {
    if (before == null || after == null) return false;
    final a = before! - at;
    final b = after! - at;
    final cross = (a.dx * b.dy - a.dy * b.dx).abs();
    // A tenth of a degree, as in Penpot.
    return a.dx * b.dx + a.dy * b.dy < 0 &&
        cross <= 0.0018 * a.distance * b.distance;
  }

  /// Behavior that can be read from the position of the handles.
  HandleType get handleType => !isSmooth
      ? HandleType.independent
      : ((before! - at).distance - (after! - at).distance).abs() < 1e-3
      ? HandleType.mirror
      : HandleType.aligned;

  /// Where the handle [other] belongs if the opposite one is at [handle].
  Offset opposite(Offset other, Offset handle, HandleType type) {
    final way = handle - at;
    return switch (type) {
      HandleType.mirror => at - way,
      HandleType.aligned when way.distance > 0 =>
        at - way * ((other - at).distance / way.distance),
      _ => other,
    };
  }
}

/// Connected part of a path.
class SubPath {
  const SubPath(this.nodes, {this.closed = false});

  final List<PathNode> nodes;
  final bool closed;

  int get segmentCount => closed ? nodes.length : nodes.length - 1;

  /// Segment from the point [index] to the next one.
  Edge segment(int index) {
    final a = nodes[index];
    final b = nodes[(index + 1) % nodes.length];
    return a.after == null && b.before == null
        ? Edge.line(a.at, b.at)
        : Edge.curve(a.at, a.after ?? a.at, b.before ?? b.at, b.at);
  }

  bool isEnd(int index) => !closed && (index == 0 || index == nodes.length - 1);

  SubPath get reversed => SubPath([
    for (final node in nodes.reversed) node.reversed,
  ], closed: closed);
}

/// Reference to a point: subpath and position in it.
typedef NodeRef = ({int part, int node});

/// Reference to a handle.
typedef HandleRef = ({NodeRef node, bool after});

/// Position on a segment: behind the point [from], at [t] between 0 and 1.
typedef SegmentRef = ({NodeRef from, double t});

/// Path as points with handles, the way it is edited.
///
/// Immutable, every change returns a new path.
class NodePath {
  const NodePath(this.parts);

  factory NodePath.of(PathData path) {
    final parts = <SubPath>[];
    var nodes = <PathNode>[];
    void finish({required bool closed}) {
      if (nodes.length > 1) {
        final first = nodes.first;
        final last = nodes.last;
        // Start and end in the same place are one point.
        if (nodes.length > 2 && (last.at - first.at).distance < 0.01) {
          nodes.removeLast();
          nodes[0] = first.withBefore(last.before);
          parts.add(SubPath(nodes, closed: true));
        } else {
          parts.add(SubPath(nodes, closed: closed));
        }
      }
      nodes = [];
    }

    var start = Offset.zero;
    for (final s in path.segments) {
      final at = Offset(s.x, s.y);
      if (s.type == SegmentType.move) {
        finish(closed: false);
        start = at;
        nodes.add(PathNode(at));
        continue;
      }
      if (s.type == SegmentType.close) {
        finish(closed: true);
        continue;
      }
      // After closing, it continues at the start of the old part.
      if (nodes.isEmpty) nodes.add(PathNode(start));
      if (s.type == SegmentType.line) {
        nodes.add(PathNode(at));
        continue;
      }
      final from = nodes.last;
      final c1 = Offset(s.c1x, s.c1y);
      final c2 = Offset(s.c2x, s.c2y);
      nodes[nodes.length - 1] = from.withAfter(c1 == from.at ? null : c1);
      nodes.add(PathNode(at, before: c2 == at ? null : c2));
    }
    finish(closed: false);
    return NodePath(parts);
  }

  final List<SubPath> parts;

  bool get isEmpty => parts.isEmpty;

  /// Center of the frame around all points.
  Offset get center => Shape.boundsOf([
    for (final part in parts)
      for (final node in part.nodes) node.at,
  ]).center;

  PathData toPath() {
    double round(double v) => (v * 1e5).roundToDouble() / 1e5;
    final segments = <PathSegment>[];
    for (final part in parts) {
      final first = part.nodes.first.at;
      segments.add(PathSegment.move(round(first.dx), round(first.dy)));
      for (var i = 0; i < part.segmentCount; i++) {
        final edge = part.segment(i);
        final last = part.closed && i == part.segmentCount - 1;
        if (!edge.isLine) {
          segments.add(
            PathSegment.curve(
              round(edge.c1.dx),
              round(edge.c1.dy),
              round(edge.c2.dx),
              round(edge.c2.dy),
              round(edge.b.dx),
              round(edge.b.dy),
            ),
          );
        } else if (!last) {
          segments.add(PathSegment.line(round(edge.b.dx), round(edge.b.dy)));
        }
      }
      if (part.closed) segments.add(const PathSegment.close());
    }
    return PathData(segments, asString: true);
  }

  // --- Finding ------------------------------------------------------------

  bool contains(NodeRef ref) =>
      ref.part >= 0 &&
      ref.part < parts.length &&
      ref.node >= 0 &&
      ref.node < parts[ref.part].nodes.length;

  PathNode operator [](NodeRef ref) => parts[ref.part].nodes[ref.node];

  Iterable<NodeRef> get refs sync* {
    for (var part = 0; part < parts.length; part++) {
      for (var node = 0; node < parts[part].nodes.length; node++) {
        yield (part: part, node: node);
      }
    }
  }

  bool isEnd(NodeRef ref) => parts[ref.part].isEnd(ref.node);

  /// Point closest to [p], at most [reach] away.
  NodeRef? nodeAt(Offset p, double reach) {
    NodeRef? best;
    var distance = reach;
    for (final ref in refs) {
      final d = (this[ref].at - p).distance;
      if (d <= distance) {
        distance = d;
        best = ref;
      }
    }
    return best;
  }

  Iterable<HandleRef> get handles sync* {
    for (final ref in refs) {
      if (this[ref].before != null) yield (node: ref, after: false);
      if (this[ref].after != null) yield (node: ref, after: true);
    }
  }

  Offset? handlePoint(HandleRef ref) {
    if (!contains(ref.node)) return null;
    final node = this[ref.node];
    return ref.after ? node.after : node.before;
  }

  HandleRef? handleAt(Offset p, double reach) {
    HandleRef? best;
    var distance = reach;
    for (final ref in handles) {
      final d = (handlePoint(ref)! - p).distance;
      if (d <= distance) {
        distance = d;
        best = ref;
      }
    }
    return best;
  }

  /// Position on a line of the path, at most [reach] away from [p].
  SegmentRef? segmentAt(Offset p, double reach) {
    SegmentRef? best;
    var distance = reach;
    for (var part = 0; part < parts.length; part++) {
      for (var i = 0; i < parts[part].segmentCount; i++) {
        final edge = parts[part].segment(i);
        if (!edge.hull.inflate(distance).contains(p)) continue;
        final (t, d) = edge.nearest(p);
        if (d <= distance) {
          distance = d;
          best = (from: (part: part, node: i), t: t);
        }
      }
    }
    return best;
  }

  // --- Changing -----------------------------------------------------------

  NodePath _withPart(int index, SubPath part) => NodePath([
    for (var i = 0; i < parts.length; i++) i == index ? part : parts[i],
  ]);

  NodePath mapNodes(
    Set<NodeRef> refs,
    PathNode Function(NodeRef ref, PathNode node) f,
  ) => NodePath([
    for (var part = 0; part < parts.length; part++)
      SubPath([
        for (var i = 0; i < parts[part].nodes.length; i++)
          refs.contains((part: part, node: i))
              ? f((part: part, node: i), parts[part].nodes[i])
              : parts[part].nodes[i],
      ], closed: parts[part].closed),
  ]);

  NodePath moved(Set<NodeRef> refs, Offset delta) =>
      mapNodes(refs, (_, node) => node.moved(delta));

  /// Puts a handle at [to], the other one follows [type]. If it is not given,
  /// the other one turns along if both were in one line before.
  NodePath withHandle(HandleRef ref, Offset to, [HandleType? type]) =>
      mapNodes({ref.node}, (_, node) {
        final other = ref.after ? node.before : node.after;
        final next = other == null
            ? null
            : node.opposite(
                other,
                to,
                type ??
                    (node.isSmooth
                        ? HandleType.aligned
                        : HandleType.independent),
              );
        return PathNode(
          node.at,
          before: ref.after ? next : to,
          after: ref.after ? to : next,
        );
      });

  NodePath withoutHandle(HandleRef ref) => mapNodes({
    ref.node,
  }, (_, node) => ref.after ? node.withAfter(null) : node.withBefore(null));

  /// New point on the line, the form stays the same.
  (NodePath, NodeRef) withSplit(SegmentRef at) {
    final part = parts[at.from.part];
    final i = at.from.node;
    final next = (i + 1) % part.nodes.length;
    final edge = part.segment(i);
    final (left, right) = edge.split(at.t);
    final nodes = [...part.nodes];
    final PathNode middle;
    if (edge.isLine) {
      middle = PathNode(left.b);
    } else {
      nodes[i] = nodes[i].withAfter(_handle(left.a, left.c1));
      nodes[next] = nodes[next].withBefore(_handle(right.b, right.c2));
      middle = PathNode(
        left.b,
        before: _handle(left.b, left.c2),
        after: _handle(right.a, right.c1),
      );
    }
    nodes.insert(i + 1, middle);
    return (
      _withPart(at.from.part, SubPath(nodes, closed: part.closed)),
      (part: at.from.part, node: i + 1),
    );
  }

  static Offset? _handle(Offset node, Offset handle) =>
      (handle - node).distance < 1e-9 ? null : handle;

  /// Removes points. The neighbors are connected by a line that follows the old
  /// form as closely as possible. What keeps fewer than two points is dropped.
  NodePath without(Set<NodeRef> refs) => NodePath([
    for (var part = 0; part < parts.length; part++)
      ?_thinned(parts[part], {
        for (final ref in refs)
          if (ref.part == part) ref.node,
      }),
  ]);

  static SubPath? _thinned(SubPath part, Set<int> gone) {
    if (gone.isEmpty) return part;
    final kept = [
      for (var i = 0; i < part.nodes.length; i++)
        if (!gone.contains(i)) i,
    ];
    if (kept.length < 2) return null;
    final nodes = [for (final i in kept) part.nodes[i]];
    final count = part.nodes.length;
    for (var k = 0; k < kept.length; k++) {
      final last = k == kept.length - 1;
      if (last && !part.closed) {
        nodes[k] = nodes[k].withAfter(null);
        break;
      }
      final from = kept[k];
      final to = kept[(k + 1) % kept.length];
      final steps = (to - from + count) % count;
      if (steps == 1 || (steps == 0 && kept.length > 1)) continue;
      final chain = [
        for (var s = 0; s < steps; s++) part.segment((from + s) % count),
      ];
      final (h1, h2) = _bridge(chain);
      nodes[k] = nodes[k].withAfter(h1);
      final next = (k + 1) % kept.length;
      nodes[next] = nodes[next].withBefore(h2);
    }
    if (!part.closed) nodes[0] = nodes[0].withBefore(null);
    return SubPath(nodes, closed: part.closed && !_isFlat(nodes));
  }

  /// Handles for a segment that replaces [chain]. Two halves of a split curve
  /// give exactly this curve again.
  static (Offset?, Offset?) _bridge(List<Edge> chain) {
    if (chain.every((e) => e.isLine)) return (null, null);
    final lengths = [for (final e in chain) _lengthOf(e)];
    final total = lengths.reduce((a, b) => a + b);
    if (total == 0) return (null, null);
    final first = chain.first;
    final last = chain.last;
    double share(double length, Offset inner, Offset middle, Offset outer) {
      final sum = (inner - middle).distance + (outer - middle).distance;
      if (chain.length == 2 && sum > 0) return (inner - middle).distance / sum;
      return length / total;
    }

    final t1 = share(lengths.first, first.c2, first.b, chain[1].c1);
    final t2 = share(lengths.last, last.c1, last.a, chain[chain.length - 2].c2);
    return (
      _handle(first.a, first.a + (first.c1 - first.a) / math.max(t1, 0.05)),
      _handle(last.b, last.b + (last.c2 - last.b) / math.max(t2, 0.05)),
    );
  }

  static double _lengthOf(Edge edge) {
    var length = 0.0;
    var from = edge.a;
    for (var i = 1; i <= 16; i++) {
      final to = edge.at(i / 16);
      length += (to - from).distance;
      from = to;
    }
    return length;
  }

  NodePath toCorners(Set<NodeRef> refs) =>
      mapNodes(refs, (_, node) => PathNode(node.at));

  /// Rounds points. The tangent lies halfway between both neighbors, an open
  /// end points to its only one. Measures as in `make-curve-point`.
  NodePath toCurves(Set<NodeRef> refs) => mapNodes(refs, (ref, node) {
    final part = parts[ref.part];
    final count = part.nodes.length;
    final hasPrevious = part.closed || ref.node > 0;
    final hasNext = part.closed || ref.node < count - 1;
    final previous = part.nodes[(ref.node - 1 + count) % count].at - node.at;
    final next = part.nodes[(ref.node + 1) % count].at - node.at;
    if (!hasPrevious) {
      return PathNode(node.at, after: _handle(node.at, node.at + next / 3));
    }
    if (!hasNext) {
      return PathNode(
        node.at,
        before: _handle(node.at, node.at + previous / 3),
      );
    }
    final a = previous.distance;
    final b = next.distance;
    if (a == 0 || b == 0) return node;
    var tangent = next / b - previous / a;
    // Both neighbors lie in the same direction.
    if (tangent.distance < 1e-6) tangent = Offset(-next.dy, next.dx);
    final reach = tangent / tangent.distance * (math.min(a, b) / 3);
    return PathNode(node.at, before: node.at - reach, after: node.at + reach);
  });

  /// Attaches [node] to the open end [end].
  (NodePath, NodeRef) extended(NodeRef end, PathNode node) {
    final part = parts[end.part];
    return end.node == 0 && part.nodes.length > 1
        ? (
            _withPart(end.part, SubPath([node.reversed, ...part.nodes])),
            (part: end.part, node: 0),
          )
        : (
            _withPart(end.part, SubPath([...part.nodes, node])),
            (part: end.part, node: part.nodes.length),
          );
  }

  /// New subpath of two points.
  (NodePath, NodeRef) started(PathNode first, PathNode second) => (
    NodePath([
      ...parts,
      SubPath([first, second]),
    ]),
    (part: parts.length, node: 1),
  );

  /// Connects two open ends with a line. If both belong to the same part, it
  /// closes.
  NodePath joined(NodeRef a, NodeRef b) {
    if (a == b || !isEnd(a) || !isEnd(b)) return this;
    if (a.part == b.part) {
      final part = parts[a.part];
      return part.nodes.length < 2
          ? this
          : _withPart(a.part, SubPath(part.nodes, closed: true));
    }
    final first = a.node == 0 ? parts[a.part].reversed : parts[a.part];
    final second = b.node == 0 ? parts[b.part] : parts[b.part].reversed;
    return NodePath([
      for (var i = 0; i < parts.length; i++)
        if (i == a.part)
          SubPath([...first.nodes, ...second.nodes])
        else if (i != b.part)
          parts[i],
    ]);
  }

  /// Connects the points [refs] with lines where there are none yet. At open
  /// ends the path continues there. Like `join-nodes` in Penpot.
  NodePath connected(Set<NodeRef> refs) {
    final points = <Offset>[];
    for (final ref in this.refs) {
      final at = this[ref].at;
      if (refs.contains(ref) && !points.any((p) => _meet(p, at))) {
        points.add(at);
      }
    }
    final linked = [
      for (final part in parts)
        for (var i = 0; i < part.segmentCount; i++)
          (part.segment(i).a, part.segment(i).b),
    ];
    var next = this;
    NodeRef? endAt(Offset p) => next.refs
        .where((ref) => next.isEnd(ref) && _meet(next[ref].at, p))
        .firstOrNull;
    for (final (i, a) in points.indexed) {
      for (final b in points.skip(i + 1)) {
        if (linked.any(
          (l) =>
              _meet(l.$1, a) && _meet(l.$2, b) ||
              _meet(l.$1, b) && _meet(l.$2, a),
        )) {
          continue;
        }
        final from = endAt(a);
        final to = endAt(b);
        next = from != null && to != null
            ? next.joined(from, to)
            : from != null
            ? next.extended(from, PathNode(b)).$1
            : to != null
            ? next.extended(to, PathNode(a)).$1
            : next.started(PathNode(a), PathNode(b)).$1;
      }
    }
    return next;
  }

  static bool _meet(Offset a, Offset b) => (a - b).distance < 0.01;

  /// Merges the points [refs] at their center. Lines between them go, ends that
  /// meet there are connected. Also returns the center. Like `merge-nodes` in
  /// Penpot, except that the handles move along.
  (NodePath, Offset) merged(Set<NodeRef> refs) {
    final center =
        [for (final ref in refs) this[ref].at].reduce((a, b) => a + b) /
        refs.length.toDouble();
    final open = <SubPath>[];
    for (var part = 0; part < parts.length; part++) {
      final picked = {
        for (final ref in refs)
          if (ref.part == part) ref.node,
      };
      final next = picked.isEmpty
          ? parts[part]
          : _collapsed(parts[part], picked, center);
      if (next != null) open.add(next);
    }
    return (NodePath(_stitched(_untraced(open, center), center)), center);
  }

  static SubPath? _collapsed(SubPath part, Set<int> picked, Offset center) {
    final count = part.nodes.length;
    // The start of a closed part must not lie in the middle of a group.
    final start = part.closed
        ? [
            for (var i = 0; i < count; i++)
              if (!picked.contains(i)) i,
          ].firstOrNull
        : 0;
    if (start == null) return null;
    final nodes = <PathNode>[];
    var inGroup = false;
    for (var i = 0; i < count; i++) {
      final index = (start + i) % count;
      final node = part.nodes[index];
      if (!picked.contains(index)) {
        nodes.add(node);
        inGroup = false;
        continue;
      }
      final moved = node.moved(center - node.at);
      if (inGroup) {
        nodes[nodes.length - 1] = nodes.last.withAfter(moved.after);
      } else {
        nodes.add(moved);
      }
      inGroup = true;
    }
    if (nodes.length < 2) return null;
    if (!part.closed) {
      nodes[0] = nodes.first.withBefore(null);
      nodes[nodes.length - 1] = nodes.last.withAfter(null);
    }
    return SubPath(nodes, closed: part.closed && !_isFlat(nodes));
  }

  /// Two points only enclose an area if something is curved.
  static bool _isFlat(List<PathNode> nodes) =>
      nodes.length == 2 && nodes.every((n) => n.isCorner);

  /// Without lines that start at [at] and are already drawn once.
  static List<SubPath> _untraced(List<SubPath> parts, Offset at) {
    (int, int) key(Offset p) => ((p.dx * 10).round(), (p.dy * 10).round());
    final drawn = <Object>{};
    final result = <SubPath>[];
    for (final part in parts) {
      final again = <int>{};
      for (var i = 0; i < part.segmentCount; i++) {
        final edge = part.segment(i);
        if (!_meet(edge.a, at) && !_meet(edge.b, at)) continue;
        final there = (key(edge.a), key(edge.c1), key(edge.c2), key(edge.b));
        final back = (key(edge.b), key(edge.c2), key(edge.c1), key(edge.a));
        if (drawn.contains(there) || drawn.contains(back)) {
          again.add(i);
        } else {
          drawn.add(there);
        }
      }
      result.addAll(again.isEmpty ? [part] : _cut(part, again));
    }
    return result;
  }

  /// Parts of [part] without the segments [gone].
  static List<SubPath> _cut(SubPath part, Set<int> gone) {
    final count = part.nodes.length;
    final start = part.closed ? gone.first + 1 : 0;
    final result = <SubPath>[];
    var nodes = <PathNode>[part.nodes[start % count]];
    void finish() {
      if (nodes.length > 1) {
        result.add(
          SubPath([
            nodes.first.withBefore(null),
            ...nodes.sublist(1, nodes.length - 1),
            nodes.last.withAfter(null),
          ]),
        );
      }
    }

    for (var i = 0; i < part.segmentCount; i++) {
      final index = (start + i) % count;
      final next = part.nodes[(index + 1) % count];
      if (gone.contains(index)) {
        finish();
        nodes = [next];
      } else {
        nodes.add(next);
      }
    }
    finish();
    return result;
  }

  /// Connects open ends that meet at [at], two at a time, to one point.
  static List<SubPath> _stitched(List<SubPath> parts, Offset at) {
    final result = [...parts];
    while (true) {
      final ends = [
        for (final (i, part) in result.indexed)
          if (!part.closed) ...[
            if (_meet(part.nodes.first.at, at)) (part: i, last: false),
            if (_meet(part.nodes.last.at, at)) (part: i, last: true),
          ],
      ];
      if (ends.length < 2) return result;
      final a = ends.first;
      final b = ends.where((end) => end.part != a.part).firstOrNull ?? ends[1];
      final first = a.last ? result[a.part] : result[a.part].reversed;
      if (a.part == b.part) {
        final nodes = [
          first.nodes.first.withBefore(first.nodes.last.before),
          ...first.nodes.sublist(1, first.nodes.length - 1),
        ];
        // There and back on the same line gives no area.
        if (nodes.length < 2 && nodes.single.isCorner) {
          result.removeAt(a.part);
        } else {
          result[a.part] = SubPath(nodes, closed: true);
        }
        continue;
      }
      final second = b.last ? result[b.part].reversed : result[b.part];
      result[a.part] = SubPath([
        ...first.nodes.take(first.nodes.length - 1),
        first.nodes.last.withAfter(second.nodes.first.after),
        ...second.nodes.skip(1),
      ]);
      result.removeAt(b.part);
    }
  }

  /// Without the lines [segments], named after their first point.
  NodePath opened(Set<NodeRef> segments) => NodePath([
    for (var part = 0; part < parts.length; part++)
      ...switch ({
        for (final ref in segments)
          if (ref.part == part) ref.node,
      }) {
        final gone when gone.isEmpty => [parts[part]],
        final gone => _cut(parts[part], gone),
      },
  ]);

  /// Without the lines whose two points are both in [refs].
  NodePath withoutSegments(Set<NodeRef> refs) => opened({
    for (var part = 0; part < parts.length; part++)
      for (final node in _between(part, refs)) (part: part, node: node),
  });

  /// Segments of the part [part] between two points from [refs].
  Set<int> _between(int part, Set<NodeRef> refs) {
    final count = parts[part].nodes.length;
    return {
      for (var i = 0; i < parts[part].segmentCount; i++)
        if (refs.contains((part: part, node: i)) &&
            refs.contains((part: part, node: (i + 1) % count)))
          i,
    };
  }

  bool hasSegmentsIn(Set<NodeRef> refs) => [
    for (var part = 0; part < parts.length; part++) ..._between(part, refs),
  ].isNotEmpty;

  /// The lines whose two points are both in [refs], as a path of their own.
  NodePath extracted(Set<NodeRef> refs) => NodePath([
    for (var part = 0; part < parts.length; part++)
      ...switch (_between(part, refs)) {
        final kept when kept.isEmpty => const <SubPath>[],
        final kept when kept.length == parts[part].segmentCount => [
          parts[part],
        ],
        final kept => _cut(parts[part], {
          for (var i = 0; i < parts[part].segmentCount; i++)
            if (!kept.contains(i)) i,
        }),
      },
  ]);

  /// Appends a copy of the points [refs], shifted by [offset], and names them.
  /// Single points stay connected with their neighbors.
  (NodePath, Set<NodeRef>) duplicated(Set<NodeRef> refs, Offset offset) {
    final copies = extracted(refs).movedBy(offset).parts;
    final added = <NodeRef>{
      for (final (i, part) in copies.indexed)
        for (var node = 0; node < part.nodes.length; node++)
          (part: parts.length + i, node: node),
    };
    final all = [...copies];
    for (final ref in this.refs) {
      if (!refs.contains(ref)) continue;
      final part = parts[ref.part];
      final count = part.nodes.length;
      PathNode? neighbour(int step) {
        final at = ref.node + step;
        return part.closed || (at >= 0 && at < count)
            ? part.nodes[at % count]
            : null;
      }

      bool isPicked(int step) =>
          neighbour(step) != null &&
          refs.contains((part: ref.part, node: (ref.node + step) % count));
      if (isPicked(-1) || isPicked(1)) continue;
      final before = neighbour(-1)?.withBefore(null);
      added.add((
        part: parts.length + all.length,
        node: before == null ? 0 : 1,
      ));
      all.add(
        SubPath([
          ?before,
          this[ref].moved(offset),
          ?neighbour(1)?.withAfter(null),
        ]),
      );
    }
    return (NodePath([...parts, ...all]), added);
  }

  NodePath movedBy(Offset delta) => moved(refs.toSet(), delta);

  /// Appends [other] as further parts.
  (NodePath, Set<NodeRef>) withParts(NodePath other) => (
    NodePath([...parts, ...other.parts]),
    {
      for (final ref in other.refs)
        (part: parts.length + ref.part, node: ref.node),
    },
  );

  /// Separates the path at a point. Afterwards two ends lie on top of each
  /// other there, the second one is shifted by [offset].
  NodePath separated(NodeRef ref, Offset offset) {
    final part = parts[ref.part];
    if (part.isEnd(ref.node)) return this;
    final node = part.nodes[ref.node];
    final arriving = node.withAfter(null);
    final leaving = node.withBefore(null).moved(offset);
    if (part.closed) {
      return _withPart(
        ref.part,
        SubPath([
          leaving,
          ...part.nodes.skip(ref.node + 1),
          ...part.nodes.take(ref.node),
          arriving,
        ]),
      );
    }
    return NodePath([
      for (var i = 0; i < parts.length; i++)
        if (i == ref.part) ...[
          SubPath([...part.nodes.take(ref.node), arriving]),
          SubPath([leaving, ...part.nodes.skip(ref.node + 1)]),
        ] else
          parts[i],
    ]);
  }
}
