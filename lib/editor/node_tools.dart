import 'dart:ui';

import '../geometry/edge.dart';
import '../model/shape.dart';
import 'arrange.dart';
import 'node_path.dart';

/// Tools for selected points and lines, after Penpot's `path/selection.cljc`
/// and `path/segment.cljc`. Lines are named after their first point.
extension NodeTools on NodePath {
  NodeRef next(NodeRef ref) =>
      (part: ref.part, node: (ref.node + 1) % parts[ref.part].nodes.length);

  Iterable<NodeRef> get segments =>
      refs.where((ref) => ref.node < parts[ref.part].segmentCount);

  Edge segment(NodeRef from) => parts[from.part].segment(from.node);

  /// Points at both ends of the lines [segments].
  Set<NodeRef> endsOf(Set<NodeRef> segments) => {
    for (final ref in segments) ...[ref, next(ref)],
  };

  Rect boundsOf(Set<NodeRef> refs) =>
      Shape.boundsOf([for (final ref in refs) this[ref].at]);

  /// Frame around the drawn lines, without their handles.
  Rect boundsOfSegments(Set<NodeRef> segments) => Shape.boundsOf([
    for (final edge in segments.map(segment))
      for (final t in [0.0, ...edge.turns, 1.0]) edge.at(t),
  ]);

  // --- Handles --------------------------------------------------------------

  /// Gives the handles of the points [refs] a common behavior. The handle
  /// [lead] stays in place, otherwise the incoming one. If a point has only
  /// one, it gets the second one back.
  NodePath typed(Set<NodeRef> refs, HandleType type, {HandleRef? lead}) =>
      mapNodes(refs, (ref, node) {
        if (type == HandleType.independent || node.isCorner || isEnd(ref)) {
          return node;
        }
        final (before, after) = (node.before, node.after);
        if (before == null || after == null) {
          final other = node.at * 2 - (before ?? after!);
          return PathNode(
            node.at,
            before: before ?? other,
            after: after ?? other,
          );
        }
        return lead == (node: ref, after: true)
            ? node.withBefore(node.opposite(before, after, type))
            : node.withAfter(node.opposite(after, before, type));
      });

  /// Pulls two equally long handles out of a point, one of them follows [to].
  /// Each stays on the side of its line.
  NodePath pulled(NodeRef ref, Offset to) {
    final node = this[ref];
    final way = to - node.at;
    Offset? toward(Offset? p) {
      final d = p == null ? null : p - node.at;
      return d == null || d.distance == 0 ? d : d / d.distance;
    }

    final nodes = parts[ref.part].nodes;
    final before = toward(
      isEnd(ref) && ref.node == 0
          ? null
          : nodes[(ref.node - 1) % nodes.length].at,
    );
    final after = toward(
      isEnd(ref) && ref.node > 0 ? null : nodes[next(ref).node].at,
    );
    if (before == null || after == null) {
      return mapNodes({ref}, (_, _) {
        return PathNode(
          node.at,
          before: before == null ? null : to,
          after: after == null ? null : to,
        );
      });
    }
    final lead = after - before;
    final forward = way.dx * lead.dx + way.dy * lead.dy >= 0;
    return mapNodes({ref}, (_, _) {
      return PathNode(
        node.at,
        before: forward ? node.at - way : to,
        after: forward ? to : node.at - way,
      );
    });
  }

  // --- Lines ----------------------------------------------------------------

  /// Bends a line so that its position [grip] lies at [to]. The handles move as
  /// little as possible for this.
  NodePath bent(SegmentRef grip, Offset to) {
    final line = segment(grip.from);
    final third = (line.b - line.a) / 3;
    final edge = line.isLine
        ? Edge.curve(line.a, line.a + third, line.b - third, line.b)
        : line;
    final t = grip.t;
    final first = 3 * (1 - t) * (1 - t) * t;
    final second = 3 * (1 - t) * t * t;
    final weight = first * first + second * second;
    // Directly at an end there is nothing to bend.
    if (weight < 1e-4) return this;
    final delta = (to - edge.at(t)) / weight;
    return _curved(
      grip.from,
      edge.c1 + delta * first,
      edge.c2 + delta * second,
    );
  }

  /// Turns a straight line into a curve and a curve into a straight line.
  NodePath toggledSegment(NodeRef from) {
    final edge = segment(from);
    if (!edge.isLine) return _curved(from, null, null);
    final way = edge.b - edge.a;
    final bow = Offset(-way.dy, way.dx) / 4;
    return _curved(from, edge.a + way / 3 + bow, edge.b - way / 3 + bow);
  }

  NodePath _curved(NodeRef from, Offset? c1, Offset? c2) => mapNodes(
    {from},
    (_, node) => node.withAfter(c1),
  ).mapNodes({next(from)}, (_, node) => node.withBefore(c2));

  /// Without the points [refs] and the lines at them. Gaps remain, unlike with
  /// [without].
  NodePath torn(Set<NodeRef> refs) => opened({
    for (final from in segments)
      if (refs.contains(from) || refs.contains(next(from))) from,
  });

  // --- Position -------------------------------------------------------------

  /// Flips the points at the center of their frame.
  NodePath flipped(Set<NodeRef> refs, {required bool horizontal}) {
    final center = boundsOf(refs).center;
    return mapNodes(refs, (_, node) {
      return node.map(
        (p) => horizontal
            ? Offset(2 * center.dx - p.dx, p.dy)
            : Offset(p.dx, 2 * center.dy - p.dy),
      );
    });
  }

  NodePath aligned(Set<NodeRef> refs, AlignEdge edge) {
    final area = boundsOf(refs);
    return mapNodes(refs, (_, node) {
      return node.moved(edge.offset(node.at & Size.zero, area));
    });
  }

  /// Distributes the points at equal distances between the outer ones.
  NodePath distributed(Set<NodeRef> refs, {required bool horizontal}) {
    double along(Offset p) => horizontal ? p.dx : p.dy;
    // What lies on top of each other counts as one position.
    bool same(Offset a, Offset b) => (a - b).distance < 0.05;
    final places = <Offset>[];
    for (final ref in refs) {
      if (!places.any((p) => same(p, this[ref].at))) places.add(this[ref].at);
    }
    if (places.length < 3) return this;
    places.sort((a, b) => along(a).compareTo(along(b)));
    final start = along(places.first);
    final step = (along(places.last) - start) / (places.length - 1);
    return mapNodes(refs, (_, node) {
      final index = places.indexWhere((p) => same(p, node.at));
      final way = start + step * index - along(node.at);
      return node.moved(horizontal ? Offset(way, 0) : Offset(0, way));
    });
  }

  /// Merges what lies on top of each other at [places].
  NodePath withoutTwins(Iterable<Offset> places) {
    NodePath result = this;
    for (final place in places) {
      final here = {
        for (final ref in result.refs)
          if ((result[ref].at - place).distance < 0.01) ref,
      };
      if (here.length < 2) continue;
      final (next, _) = result.merged(here);
      if (!next.isEmpty) result = next;
    }
    return result;
  }
}
