import 'dart:math' as math;
import 'dart:ui';

import 'combine.dart';
import 'edge.dart';

/// Contour that a stroke follows.
class Contour {
  const Contour(this.edges, {this.closed = false});

  final List<Edge> edges;
  final bool closed;

  /// The same closed contour, starting at the corner closest to [start]. The
  /// dashes start there.
  Contour startingAt(Offset start) {
    if (!closed || edges.isEmpty) return this;
    var first = 0;
    for (var i = 1; i < edges.length; i++) {
      if ((edges[i].a - start).distance <
          (edges[first].a - start).distance - 1e-9) {
        first = i;
      }
    }
    return Contour([...edges.skip(first), ...edges.take(first)], closed: true);
  }
}

/// Area covered by a line of the width [width] along [contour].
///
/// The result are areas that may overlap. [unite] turns them into one clean
/// edge.
List<Outline> strokeOutline(
  Contour contour,
  double width, {
  StrokeJoin join = StrokeJoin.miter,
  StrokeCap cap = StrokeCap.butt,
}) => _Stroker(width / 2, join, cap).run(contour);

/// Unites [parts]. What does not touch is calculated separately, so that many
/// small dashes stay fast.
List<List<Edge>> unite(List<Outline> parts) => [
  for (final group in touching([for (final part in parts) boxOf(part)]))
    ...combineOutlines([for (final i in group) parts[i]], BoolKind.union),
];

/// Collects what touches or is connected through others. The result are
/// positions in [boxes], empty ones are left out.
Iterable<List<int>> touching(List<Rect?> boxes) {
  final order = [
    for (var i = 0; i < boxes.length; i++)
      if (boxes[i] != null) i,
  ]..sort((a, b) => boxes[a]!.left.compareTo(boxes[b]!.left));

  final leader = [for (var i = 0; i < boxes.length; i++) i];
  int find(int i) {
    var at = i;
    while (leader[at] != at) {
      at = leader[at] = leader[leader[at]];
    }
    return at;
  }

  for (var i = 0; i < order.length; i++) {
    final a = boxes[order[i]]!;
    for (var j = i + 1; j < order.length; j++) {
      final b = boxes[order[j]]!;
      if (b.left > a.right) break;
      if (a.top > b.bottom || b.top > a.bottom) continue;
      leader[find(order[j])] = find(order[i]);
    }
  }

  final groups = <int, List<int>>{};
  for (var i = 0; i < boxes.length; i++) {
    if (boxes[i] != null) (groups[find(i)] ??= []).add(i);
  }
  return groups.values;
}

/// Rectangle around [outline] with some margin, `null` if there is nothing to
/// outline.
Rect? boxOf(Outline outline) {
  Rect? box;
  for (final loop in outline.loops) {
    for (final edge in loop) {
      box = box?.expandToInclude(edge.hull) ?? edge.hull;
    }
  }
  // What merely touches should merge.
  return box?.inflate(0.01);
}

/// Circle of four curves.
Outline circleOutline(Offset center, double radius) {
  const k = 0.551915024494;
  Offset at(double x, double y) => center + Offset(x, y) * radius;
  return Outline([
    [
      Edge.curve(at(0, -1), at(k, -1), at(1, -k), at(1, 0)),
      Edge.curve(at(1, 0), at(1, k), at(k, 1), at(0, 1)),
      Edge.curve(at(0, 1), at(-k, 1), at(-1, k), at(-1, 0)),
      Edge.curve(at(-1, 0), at(-1, -k), at(-k, -1), at(0, -1)),
    ],
  ]);
}

// --- Edge of a line -------------------------------------------------------

/// Follows both sides of a line at the distance [half].
class _Stroker {
  _Stroker(this.half, this.join, this.cap);

  /// Default in SVG and Skia: sharper corners are cut off.
  static const double _miterLimit = 4;

  final double half;
  final StrokeJoin join;
  final StrokeCap cap;

  /// The parallel of a curve may be off by this much.
  late final double _error = (half / 200).clamp(0.002, 0.02);

  /// In tight curves, the inner side runs backwards. The area there counts with
  /// the opposite sign and would cancel out others, so it is added once more on
  /// its own.
  final List<Outline> _folded = [];

  List<Outline> run(Contour contour) {
    final edges = [
      for (final edge in contour.edges)
        if (edge.hull.longestSide > 1e-6) edge,
    ];
    if (edges.isEmpty || half <= 0) return const [];
    final left = <Edge>[];
    final right = <Edge>[];
    for (final (i, edge) in edges.indexed) {
      if (i > 0) _corner(edges[i - 1], edge, left, right);
      _side(edge, -half, left);
      _side(edge, half, right);
    }
    if (contour.closed) {
      _corner(edges.last, edges.first, left, right);
      return [
        Outline([left, _backwards(right)]),
        ..._folded,
      ];
    }
    _end(edges.last.b, edges.last.direction(1), left);
    left.addAll(_backwards(right));
    _end(edges.first.a, -edges.first.direction(0), left);
    return [
      Outline([left]),
      ..._folded,
    ];
  }

  static List<Edge> _backwards(List<Edge> edges) => [
    for (final edge in edges.reversed) edge.reversed,
  ];

  /// To the right of [direction], y points down.
  static Offset _normal(Offset direction) =>
      Offset(-direction.dy, direction.dx);

  static double _cross(Offset a, Offset b) => a.dx * b.dy - a.dy * b.dx;
  static double _dot(Offset a, Offset b) => a.dx * b.dx + a.dy * b.dy;

  // --- Joins and caps -----------------------------------------------------

  /// Connects both sides of [before] and [after]. The join is created on the
  /// outside, inside it goes through the point itself, so that the area stays
  /// closed.
  void _corner(Edge before, Edge after, List<Edge> left, List<Edge> right) {
    final heading = before.direction(1);
    final next = after.direction(0);
    final pivot = after.a;
    final turnsRight = _cross(heading, next) > 0;
    final sign = turnsRight ? -half : half;
    // Starting from the outside, on the inside everything is opposite.
    final from = _normal(heading) * sign;
    final to = _normal(next) * sign;
    final (outside, inside) = turnsRight ? (left, right) : (right, left);
    if ((to - from).distance < 0.001) {
      outside.add(Edge.line(pivot + from, pivot + to));
      inside.add(Edge.line(pivot - from, pivot - to));
      return;
    }
    inside
      ..add(Edge.line(pivot - from, pivot))
      ..add(Edge.line(pivot, pivot - to));

    // Cosine of half the angle by which the line turns.
    final cos = math.sqrt(math.max(0, (1 + _dot(heading, next)) / 2));
    switch (join) {
      case StrokeJoin.miter when cos * _miterLimit >= 1:
        final tip = pivot + (from + to) / (2 * cos * cos);
        outside
          ..add(Edge.line(pivot + from, tip))
          ..add(Edge.line(tip, pivot + to));
      case StrokeJoin.round:
        final sum = from + to;
        final middle = cos > 0.01
            ? sum * (half / sum.distance)
            : heading * half;
        _arc(pivot, from, middle, outside);
        _arc(pivot, middle, to, outside);
      case StrokeJoin.miter:
      case StrokeJoin.bevel:
        outside.add(Edge.line(pivot + from, pivot + to));
    }
  }

  /// End of the line at [p], from the left to the right side.
  void _end(Offset p, Offset direction, List<Edge> out) {
    final across = _normal(direction) * half;
    final ahead = direction * half;
    switch (cap) {
      case StrokeCap.butt:
        out.add(Edge.line(p - across, p + across));
      case StrokeCap.square:
        out
          ..add(Edge.line(p - across, p - across + ahead))
          ..add(Edge.line(p - across + ahead, p + across + ahead))
          ..add(Edge.line(p + across + ahead, p + across));
      case StrokeCap.round:
        _arc(p, -across, ahead, out);
        _arc(p, ahead, across, out);
    }
  }

  /// Arc around [center] on the shorter way.
  static void _arc(Offset center, Offset from, Offset to, List<Edge> out) {
    final angle = math.atan2(_cross(from, to), _dot(from, to));
    if (angle.abs() < 1e-6) return;
    final k = 4 / 3 * math.tan(angle / 4);
    out.add(
      Edge.curve(
        center + from,
        center + from + _normal(from) * k,
        center + to - _normal(to) * k,
        center + to,
      ),
    );
  }

  // --- Parallels ----------------------------------------------------------

  /// Appends the parallel to [edge] at the distance [shift], positive is right.
  void _side(Edge edge, double shift, List<Edge> out) {
    if (edge.isLine) {
      final by = _normal(edge.direction(0)) * shift;
      out.add(Edge.line(edge.a + by, edge.b + by));
      return;
    }
    if (edge.hull.longestSide < _error / 2) {
      _turn(edge, shift, out);
      return;
    }
    final (moved, error) = _parallel(edge, shift);
    if (error > _error || _dot(edge.direction(0), edge.direction(1)) < -0.1) {
      final (first, second) = edge.split(0.5);
      _side(first, shift, out);
      _side(second, shift, out);
      return;
    }
    out.add(moved);
    if ([0.0, 0.5, 1.0].any((t) => (_speed(edge, t, shift) ?? 0) < 0)) {
      _folded.add(
        Outline([
          [
            edge,
            Edge.line(edge.b, moved.b),
            moved.reversed,
            Edge.line(moved.a, edge.a),
          ],
        ]),
      );
    }
  }

  /// So short that only the direction counts: at a cusp the curve turns around
  /// almost on the spot.
  void _turn(Edge edge, double shift, List<Edge> out) {
    final center = edge.at(0.5);
    final spokes = [
      for (final t in const [0.0, 0.5, 1.0]) _normal(edge.direction(t)) * shift,
    ];
    final arc = <Edge>[Edge.line(edge.a + spokes.first, center + spokes.first)];
    _arc(center, spokes[0], spokes[1], arc);
    _arc(center, spokes[1], spokes[2], arc);
    arc.add(Edge.line(center + spokes.last, edge.b + spokes.last));
    out.addAll(arc);
    if ((spokes.last - spokes.first).distance < _error) return;
    _folded.add(
      Outline([
        [Edge.line(center, arc.first.a), ...arc, Edge.line(arc.last.b, center)],
      ]),
    );
  }

  /// Speed of the parallel at [t] in the direction of the curve, negative
  /// behind the center of curvature. `null` where the curve stands still.
  static double? _speed(Edge edge, double t, double shift) {
    final d = edge.derivative(t);
    final speed = d.distance;
    if (speed < 1e-6 * edge.hull.longestSide) return null;
    return speed - shift * _cross(d, edge.acceleration(t)) / (speed * speed);
  }

  /// Curve that comes as close as possible to the parallel, and its greatest
  /// distance from it.
  static (Edge, double) _parallel(Edge edge, double shift) {
    final d0 = edge.direction(0);
    final d1 = edge.direction(1);
    final a = edge.a + _normal(d0) * shift;
    final b = edge.b + _normal(d1) * shift;
    Offset exact(double t) => edge.at(t) + _normal(edge.direction(t)) * shift;

    final options = <Edge>[];
    final v0 = _speed(edge, 0, shift);
    final v1 = _speed(edge, 1, shift);
    if (v0 != null && v1 != null) {
      options.add(Edge.curve(a, a + d0 * (v0 / 3), b - d1 * (v1 / 3), b));
    }
    final cross = _cross(d0, d1);
    if (cross.abs() > 1e-3) {
      // Handles with which the curve is exact in the middle.
      final gap = (exact(0.5) - (a + b) / 2) * (8 / 3);
      options.add(
        Edge.curve(
          a,
          a + d0 * (_cross(gap, d1) / cross),
          b - d1 * (_cross(gap, d0) / cross),
          b,
        ),
      );
    } else if (options.isEmpty) {
      options.add(Edge.curve(a, a + (b - a) / 3, b - (b - a) / 3, b));
    }

    final probes = [
      for (final t in const [0.1, 0.3, 0.5, 0.7, 0.9]) exact(t),
    ];
    var best = options.first;
    var bestError = double.infinity;
    for (final option in options) {
      final error = probes
          .map((p) => option.nearest(p).$2)
          .reduce((x, y) => math.max(x, y));
      if (error < bestError) {
        best = option;
        bestError = error;
      }
    }
    return (best, bestError);
  }
}

// --- Dashes and dots ------------------------------------------------------

/// Splits [contour] into dashes. [pattern] alternates between dash and gap.
/// `null` if there would be more than [limit].
List<Contour>? dashesOf(
  Contour contour,
  List<double> pattern, {
  int limit = 2000,
}) {
  final period = pattern.fold(0.0, (sum, run) => sum + math.max(0, run));
  if (period <= 0) return [contour];
  final ruler = _Ruler(contour.edges);
  if (ruler.length / period * pattern.length / 2 > limit) return null;
  final result = <Contour>[];
  var at = 0.0;
  for (var i = 0; at < ruler.length; i++) {
    final run = math.max(0.0, pattern[i % pattern.length]);
    if (i.isEven && run > 0) {
      final edges = ruler.slice(at, math.min(at + run, ruler.length));
      if (edges.isNotEmpty) result.add(Contour(edges));
    }
    at += run;
  }
  return result;
}

/// Dots at the distance [advance] along [contour]. `null` if there would be
/// more than [limit].
List<Offset>? dotsOf(Contour contour, double advance, {int limit = 2000}) {
  if (advance <= 0) return const [];
  final ruler = _Ruler(contour.edges);
  if (ruler.length / advance > limit) return null;
  return [
    for (var at = 0.0; at < ruler.length; at += advance) ruler.pointAt(at),
  ];
}

/// Measures along a contour.
class _Ruler {
  _Ruler(this.edges) {
    for (final edge in edges) {
      final steps = <double>[0];
      if (edge.isLine) {
        steps.add((edge.b - edge.a).distance);
      } else {
        for (var i = 0; i < _steps; i++) {
          steps.add(steps.last + _between(edge, i / _steps, (i + 1) / _steps));
        }
      }
      _tables.add(steps);
      _starts.add(length);
      length += steps.last;
    }
  }

  static const int _steps = 32;

  final List<Edge> edges;

  /// Length up to every intermediate position of a piece.
  final List<List<double>> _tables = [];

  /// Length up to the start of every piece.
  final List<double> _starts = [];
  double length = 0;

  /// Length of a part by Gaussian quadrature with three nodes.
  static double _between(Edge edge, double from, double to) {
    final middle = (from + to) / 2;
    final reach = (to - from) / 2;
    double speed(double x) => edge.derivative(middle + reach * x).distance;
    const x = 0.7745966692414834;
    return reach * (5 * speed(-x) + 8 * speed(0) + 5 * speed(x)) / 9;
  }

  /// Position on piece [index] that is [distance] away from its start.
  double _stepAt(int index, double distance) {
    final table = _tables[index];
    if (distance <= 0) return 0;
    if (distance >= table.last) return 1;
    var i = 1;
    while (table[i] < distance) {
      i++;
    }
    final part = table[i] - table[i - 1];
    final within = part == 0 ? 0.0 : (distance - table[i - 1]) / part;
    return (i - 1 + within) / (table.length - 1);
  }

  Offset pointAt(double distance) {
    var index = 0;
    while (index < edges.length - 1 && _starts[index + 1] <= distance) {
      index++;
    }
    return edges[index].at(_stepAt(index, distance - _starts[index]));
  }

  List<Edge> slice(double from, double to) {
    final result = <Edge>[];
    for (final (index, edge) in edges.indexed) {
      final start = _starts[index];
      final end = start + _tables[index].last;
      if (end <= from + 1e-9 || start >= to - 1e-9) continue;
      result.add(
        edge.range(_stepAt(index, from - start), _stepAt(index, to - start)),
      );
    }
    return result;
  }
}
