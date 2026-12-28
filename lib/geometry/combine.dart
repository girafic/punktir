import 'dart:math' as math;
import 'dart:ui';

import 'edge.dart';

/// Combination of boolean shapes, names like `boolType` in Penpot.
enum BoolKind {
  union('Union'),
  difference('Difference'),
  intersection('Intersection'),
  exclude('Exclude');

  const BoolKind(this.layerName);

  /// Name of new layers, as in Penpot.
  final String layerName;

  static BoolKind parse(Object? value) =>
      values.where((kind) => kind.name == value).firstOrNull ?? union;
}

/// Area of closed loops.
class Outline {
  const Outline(this.loops, {this.evenOdd = false});

  final List<List<Edge>> loops;

  /// Fill rule: even and odd instead of the winding number.
  final bool evenOdd;
}

/// Combines areas and returns the edge of the result.
///
/// Penpot folds in pairs and decides per piece whether its middle lies in the
/// other shape. Here everything happens in one pass: all edges are split at
/// their intersections, and a piece belongs to the result if exactly one of its
/// two sides lies in it. This way shared edges, holes and shapes that intersect
/// themselves are right too.
///
/// The loops run so that the area is always on the right. They are therefore
/// correct with both fill rules.
List<List<Edge>> combineOutlines(List<Outline> shapes, BoolKind kind) {
  final size = _sizeOf(shapes);
  if (size == 0) return const [];
  final tolerance = math.min(0.005, size / 1000);
  _Attempt? best;
  // Edges that almost coincide usually work out with a different tolerance.
  for (final factor in const [1.0, 5.0, 0.1, 20.0]) {
    final attempt = _Combiner(shapes, kind, tolerance * factor).run();
    if (attempt.gaps == 0) return attempt.loops;
    if (best == null || attempt.gaps < best.gaps) best = attempt;
  }
  return best!.loops;
}

double _sizeOf(List<Outline> shapes) {
  Rect? all;
  for (final shape in shapes) {
    for (final loop in shape.loops) {
      for (final edge in loop) {
        all = all?.expandToInclude(edge.hull) ?? edge.hull;
      }
    }
  }
  return all?.longestSide ?? 0;
}

typedef _Attempt = ({List<List<Edge>> loops, int gaps});

/// Piece of an edge between two nodes.
class _Piece {
  _Piece(
    this.shape,
    this.source,
    this.from,
    this.to,
    this.edge,
    this.start,
    this.end,
  );

  /// Which of the combined shapes it belongs to.
  final int shape;

  /// Original edge and part of it, to join pieces again.
  final Edge source;
  final double from;
  final double to;

  final Edge edge;
  final int start;
  final int end;

  late final Offset middle = edge.at(0.5);
}

/// Piece of the result, the area lies to its right.
class _Border {
  _Border(this.piece, {required this.reversed});

  final _Piece piece;
  final bool reversed;
  bool used = false;

  int get start => reversed ? piece.end : piece.start;
  int get end => reversed ? piece.start : piece.end;
  late final Edge edge = reversed ? piece.edge.reversed : piece.edge;
}

/// Pieces in strips, so that a ray only checks those in its own and not all of
/// them.
class _Strips {
  _Strips(List<_Piece> pieces, this._spanOf) {
    var from = double.infinity;
    var to = double.negativeInfinity;
    for (final piece in pieces) {
      final (low, high) = _spanOf(piece.edge.hull);
      from = math.min(from, low);
      to = math.max(to, high);
    }
    _strips = [
      for (var i = 0; i < math.min(1024, pieces.length ~/ 4 + 1); i++) [],
    ];
    _from = from;
    _width = math.max(to - from, 1e-9) / _strips.length;
    for (final piece in pieces) {
      final (low, high) = _spanOf(piece.edge.hull);
      for (var i = _indexOf(low); i <= _indexOf(high); i++) {
        _strips[i].add(piece);
      }
    }
  }

  final (double, double) Function(Rect box) _spanOf;
  late final List<List<_Piece>> _strips;
  late final double _from;
  late final double _width;

  int _indexOf(double value) =>
      ((value - _from) / _width).floor().clamp(0, _strips.length - 1);

  List<_Piece> at(double value) => _strips[_indexOf(value)];
}

class _Combiner {
  _Combiner(this.shapes, this.kind, this.tolerance);

  final List<Outline> shapes;
  final BoolKind kind;
  final double tolerance;

  final List<Offset> _nodes = [];
  final Map<(int, int), List<int>> _grid = {};

  _Attempt run() {
    final pieces = _split();
    final runs = _select(pieces);
    return _connect(runs);
  }

  // --- Splitting ----------------------------------------------------------

  /// Node at [p]. What is closer than the tolerance is the same one.
  int _nodeAt(Offset p) {
    final cell = tolerance * 4;
    final x = (p.dx / cell).floor();
    final y = (p.dy / cell).floor();
    var best = -1;
    var bestDistance = tolerance * 2;
    for (var i = x - 1; i <= x + 1; i++) {
      for (var j = y - 1; j <= y + 1; j++) {
        for (final node in _grid[(i, j)] ?? const <int>[]) {
          final distance = (_nodes[node] - p).distance;
          if (distance <= bestDistance) {
            bestDistance = distance;
            best = node;
          }
        }
      }
    }
    if (best >= 0) return best;
    _nodes.add(p);
    (_grid[(x, y)] ??= []).add(_nodes.length - 1);
    return _nodes.length - 1;
  }

  List<_Piece> _split() {
    // Split curves at their turning points: afterwards no piece intersects
    // itself any more, and the search for intersections stays small.
    final parts =
        <
          ({
            int shape,
            Edge source,
            double from,
            double to,
            Edge edge,
            Rect box,
          })
        >[];
    for (final (index, shape) in shapes.indexed) {
      for (final loop in shape.loops) {
        for (final raw in loop) {
          final source = _straightened(raw);
          if (source.hull.longestSide <= tolerance) continue;
          final cuts = [0.0, ...source.turns, 1.0]..sort();
          for (var i = 1; i < cuts.length; i++) {
            final from = cuts[i - 1];
            final to = cuts[i];
            if (to - from < 1e-6) continue;
            final edge = source.range(from, to);
            parts.add((
              shape: index,
              source: source,
              from: from,
              to: to,
              edge: edge,
              box: edge.hull.inflate(tolerance * 2),
            ));
          }
        }
      }
    }

    final order = [for (var i = 0; i < parts.length; i++) i]
      ..sort((a, b) => parts[a].box.left.compareTo(parts[b].box.left));
    final cuts = [for (final _ in parts) <double>[]];
    for (var i = 0; i < order.length; i++) {
      final a = parts[order[i]];
      for (var j = i + 1; j < order.length; j++) {
        final b = parts[order[j]];
        if (b.box.left > a.box.right) break;
        if (a.box.top > b.box.bottom || b.box.top > a.box.bottom) continue;
        for (final (s, t) in crossings(a.edge, b.edge, tolerance)) {
          cuts[order[i]].add(s);
          cuts[order[j]].add(t);
          // Both sides should find the same node.
          _nodeAt(a.edge.at(s));
        }
      }
    }

    final pieces = <_Piece>[];
    for (final (index, part) in parts.indexed) {
      final at = [0.0, ...cuts[index], 1.0]..sort();
      var from = at.first;
      var start = _nodeAt(part.edge.a);
      for (final to in at.skip(1)) {
        final end = _nodeAt(part.edge.at(to));
        // Too short to bound anything.
        if (end == start) continue;
        final edge = part.edge
            .range(from, to)
            .withEnds(_nodes[start], _nodes[end]);
        final scale = part.to - part.from;
        pieces.add(
          _Piece(
            part.shape,
            part.source,
            part.from + from * scale,
            part.from + to * scale,
            edge,
            start,
            end,
          ),
        );
        from = to;
        start = end;
      }
    }
    return pieces;
  }

  /// Curves that are straight, as a line. Otherwise one would not find out that
  /// they lie on one line.
  Edge _straightened(Edge edge) {
    if (edge.isLine) return edge;
    final line = Edge.line(edge.a, edge.b);
    return line.nearest(edge.c1).$2 <= tolerance * 0.1 &&
            line.nearest(edge.c2).$2 <= tolerance * 0.1
        ? line
        : edge;
  }

  // --- Selecting ----------------------------------------------------------

  List<_Border> _select(List<_Piece> pieces) {
    final between = <(int, int), List<_Piece>>{};
    for (final piece in pieces) {
      final key = piece.start < piece.end
          ? (piece.start, piece.end)
          : (piece.end, piece.start);
      (between[key] ??= []).add(piece);
    }

    if (pieces.isEmpty) return const [];
    final rows = _Strips(pieces, (box) => (box.top, box.bottom));
    final columns = _Strips(pieces, (box) => (box.left, box.right));
    final runs = <_Border>[];
    final done = <_Piece>{};
    for (final piece in pieces) {
      if (done.contains(piece)) continue;
      final key = piece.start < piece.end
          ? (piece.start, piece.end)
          : (piece.end, piece.start);
      final same = [
        for (final other in between[key]!)
          if (identical(other, piece) ||
              (!done.contains(other) &&
                  other.edge.nearest(piece.middle).$2 <= tolerance * 3))
            other,
      ];
      done.addAll(same);
      final (right, left) = _sidesOf(piece, same, rows, columns);
      if (right != left) runs.add(_Border(piece, reversed: left));
    }
    return runs;
  }

  /// Whether the area of the result lies to the right and left of [piece].
  /// [same] are all pieces that run exactly here.
  (bool, bool) _sidesOf(
    _Piece piece,
    List<_Piece> same,
    _Strips rows,
    _Strips columns,
  ) {
    final origin = piece.middle;
    final along = piece.edge.direction(0.5);
    // To the right of the direction, y points down. The ray there runs
    // horizontally or vertically, depending on what is closer.
    final normal = Offset(-along.dy, along.dx);
    final isLevel = normal.dx.abs() >= normal.dy.abs();
    final ray = isLevel
        ? Offset(normal.dx.sign, 0)
        : Offset(0, normal.dy.sign);
    final up = Offset(ray.dy, -ray.dx);
    final right = List.filled(shapes.length, 0);
    for (final other in isLevel ? rows.at(origin.dy) : columns.at(origin.dx)) {
      if (same.contains(other)) continue;
      right[other.shape] += _crossingsOf(other.edge, origin, ray, up);
    }
    final left = [...right];
    for (final other in same) {
      left[other.shape] += other.start == piece.start ? 1 : -1;
    }
    return (_inside(right), _inside(left));
  }

  /// How often [edge] crosses the ray from [origin] in the direction [ray],
  /// with a sign depending on the direction.
  static int _crossingsOf(Edge edge, Offset origin, Offset ray, Offset up) {
    double height(Offset p) =>
        (p.dx - origin.dx) * up.dx + (p.dy - origin.dy) * up.dy;
    double reach(Offset p) =>
        (p.dx - origin.dx) * ray.dx + (p.dy - origin.dy) * ray.dy;
    final ha = height(edge.a);
    final hb = height(edge.b);
    if (edge.isLine) {
      if ((ha > 0) == (hb > 0)) return 0;
      final ra = reach(edge.a);
      final at = ra + (reach(edge.b) - ra) * ha / (ha - hb);
      return at <= 0 ? 0 : (hb > 0 ? 1 : -1);
    }
    final h1 = height(edge.c1);
    final h2 = height(edge.c2);
    if (ha > 0 && hb > 0 && h1 > 0 && h2 > 0) return 0;
    if (ha <= 0 && hb <= 0 && h1 <= 0 && h2 <= 0) return 0;
    var sum = 0;
    var from = 0.0;
    var below = ha;
    for (final to in [...turningPoints(ha, h1, h2, hb), 1.0]..sort()) {
      final above = to == 1 ? hb : height(edge.at(to));
      if ((below > 0) != (above > 0)) {
        var low = from;
        var high = to;
        for (var i = 0; i < 60 && high - low > 1e-14; i++) {
          final t = (low + high) / 2;
          if ((height(edge.at(t)) > 0) == (above > 0)) {
            high = t;
          } else {
            low = t;
          }
        }
        if (reach(edge.at((low + high) / 2)) > 0) sum += above > 0 ? 1 : -1;
      }
      from = to;
      below = above;
    }
    return sum;
  }

  bool _inside(List<int> windings) {
    bool within(int i) =>
        shapes[i].evenOdd ? windings[i].isOdd : windings[i] != 0;
    switch (kind) {
      case BoolKind.union:
        return [
          for (var i = 0; i < shapes.length; i++) within(i),
        ].contains(true);
      case BoolKind.intersection:
        return ![
          for (var i = 0; i < shapes.length; i++) within(i),
        ].contains(false);
      case BoolKind.difference:
        return within(0) &&
            ![for (var i = 1; i < shapes.length; i++) within(i)].contains(true);
      case BoolKind.exclude:
        var odd = false;
        for (var i = 0; i < shapes.length; i++) {
          if (within(i)) odd = !odd;
        }
        return odd;
    }
  }

  // --- Connecting ---------------------------------------------------------

  _Attempt _connect(List<_Border> runs) {
    final leaving = <int, List<_Border>>{};
    for (final run in runs) {
      (leaving[run.start] ??= []).add(run);
    }
    var gaps = 0;
    final loops = <List<Edge>>[];
    for (final first in runs) {
      if (first.used) continue;
      first.used = true;
      final chain = [first];
      while (chain.last.end != first.start) {
        final next = _nextOf(chain.last, leaving[chain.last.end] ?? const []);
        if (next == null) {
          gaps++;
          break;
        }
        next.used = true;
        chain.add(next);
      }
      final loop = _merged(chain);
      if (loop.length > 1) loops.add(loop);
    }
    return (loops: loops, gaps: gaps);
  }

  /// At a node with several ways, the sharpest turn to the right, so towards
  /// the area. This way loops only touch there instead of crossing.
  static _Border? _nextOf(_Border run, List<_Border> options) {
    _Border? best;
    var bestTurn = double.negativeInfinity;
    final heading = run.edge.direction(1);
    for (final option in options) {
      if (option.used) continue;
      final d = option.edge.direction(0);
      var turn = math.atan2(
        heading.dx * d.dy - heading.dy * d.dx,
        heading.dx * d.dx + heading.dy * d.dy,
      );
      // Straight back is the farthest way, not the shortest.
      if (turn > math.pi - 1e-6) turn = -math.pi;
      if (turn > bestTurn) {
        bestTurn = turn;
        best = option;
      }
    }
    return best;
  }

  /// Joins what was split without need.
  List<Edge> _merged(List<_Border> chain) {
    // Start at a real corner, so that start and end do not lie in between.
    var begin = 0;
    for (var i = 0; i < chain.length; i++) {
      if (_join(chain[(i - 1) % chain.length], chain[i]) == null) {
        begin = i;
        break;
      }
    }
    final result = <Edge>[];
    _Border? open;
    for (var i = 0; i < chain.length; i++) {
      final run = chain[(begin + i) % chain.length];
      final joined = open == null ? null : _join(open, run);
      if (joined != null) {
        open = joined;
        result[result.length - 1] = joined.edge;
      } else {
        open = run;
        result.add(run.edge);
      }
    }
    return result;
  }

  /// [a] and [b] as one piece if both belong to the same edge or lie on a
  /// straight line.
  _Border? _join(_Border a, _Border b) {
    if (a.end != b.start || a.start == b.end) return null;
    final p = a.piece;
    final q = b.piece;
    if (a.edge.isLine && b.edge.isLine) {
      final whole = Edge.line(a.edge.a, b.edge.b);
      final (t, distance) = whole.nearest(a.edge.b);
      if (distance > tolerance * 0.5 || t <= 0 || t >= 1) return null;
      return _Border(
        _Piece(p.shape, whole, 0, 1, whole, a.start, b.end),
        reversed: false,
      );
    }
    if (!identical(p.source, q.source) || a.reversed != b.reversed) return null;
    final gap = a.reversed ? p.from - q.to : q.from - p.to;
    if (gap.abs() > 1e-9) return null;
    final from = math.min(p.from, q.from);
    final to = math.max(p.to, q.to);
    final start = a.reversed ? q.start : p.start;
    final end = a.reversed ? p.end : q.end;
    final edge = p.source.range(from, to).withEnds(_nodes[start], _nodes[end]);
    return _Border(
      _Piece(p.shape, p.source, from, to, edge, start, end),
      reversed: a.reversed,
    );
  }
}
