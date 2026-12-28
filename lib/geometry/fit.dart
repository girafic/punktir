import 'dart:math' as math;
import 'dart:ui';

import 'edge.dart';

/// Fits smooth curves to a freehand line, nowhere farther than [error] from it.
/// Method by Philip J. Schneider, “An Algorithm for Automatically Fitting
/// Digitized Curves” (1990).
List<Edge> fitCurves(List<Offset> points, double error) {
  final clean = <Offset>[];
  for (final p in points) {
    if (clean.isEmpty || (p - clean.last).distance > 1e-6) clean.add(p);
  }
  if (clean.length < 2) return const [];
  final result = <Edge>[];
  final calm = _calmed(clean);
  _fit(
    calm,
    0,
    calm.length - 1,
    _direction(calm, 0, 1),
    _direction(calm, calm.length - 1, -1),
    error * error,
    result,
  );
  return result;
}

/// Takes out the trembling of the hand. Start and end stay in place.
List<Offset> _calmed(List<Offset> points) {
  var result = points;
  for (var round = 0; round < 3; round++) {
    result = [
      for (var i = 0; i < result.length; i++)
        i == 0 || i == result.length - 1
            ? result[i]
            : (result[i - 1] + result[i] * 2 + result[i + 1]) / 4,
    ];
  }
  return result;
}

Offset _unit(Offset v) => v.distance == 0 ? Offset.zero : v / v.distance;

/// Direction at the end of a line, averaged over a few points.
Offset _direction(List<Offset> p, int at, int step) {
  var sum = Offset.zero;
  for (var i = 1; i <= 4; i++) {
    final other = at + i * step;
    if (other < 0 || other >= p.length) break;
    sum += _unit(p[other] - p[at]);
  }
  return _unit(sum);
}

void _fit(
  List<Offset> p,
  int first,
  int last,
  Offset leaving,
  Offset arriving,
  double limit,
  List<Edge> out,
) {
  final chord = (p[last] - p[first]).distance;
  if (last - first == 1) {
    out.add(
      Edge.curve(
        p[first],
        p[first] + leaving * (chord / 3),
        p[last] + arriving * (chord / 3),
        p[last],
      ),
    );
    return;
  }

  // Fraction of the length as a first estimate, improved step by step
  // afterwards.
  final u = <double>[0];
  for (var i = first + 1; i <= last; i++) {
    u.add(u.last + (p[i] - p[i - 1]).distance);
  }
  final length = u.last;
  for (var i = 0; i < u.length; i++) {
    u[i] /= length;
  }

  var split = (first + last) ~/ 2;
  for (var round = 0; round < 5; round++) {
    final curve = _leastSquares(p, first, last, u, leaving, arriving);
    var worst = 0.0;
    for (var i = first + 1; i < last; i++) {
      final off = (curve.at(u[i - first]) - p[i]).distanceSquared;
      if (off > worst) {
        worst = off;
        split = i;
      }
    }
    if (worst <= limit) {
      out.add(curve);
      return;
    }
    // If it is far off, only splitting helps.
    if (worst > limit * 16) break;
    for (var i = first + 1; i < last; i++) {
      u[i - first] = _closer(curve, p[i], u[i - first]);
    }
  }

  // Across several neighbors, otherwise the trembling of the hand sets the
  // direction.
  var across = Offset.zero;
  for (var i = 1; i <= 4; i++) {
    across += _unit(
      p[math.max(first, split - i)] - p[math.min(last, split + i)],
    );
  }
  var middle = _unit(across);
  if (middle == Offset.zero) middle = _unit(p[split - 1] - p[split]);
  _fit(p, first, split, leaving, middle, limit, out);
  _fit(p, split, last, -middle, arriving, limit, out);
}

Edge _leastSquares(
  List<Offset> p,
  int first,
  int last,
  List<double> u,
  Offset leaving,
  Offset arriving,
) {
  final a = p[first];
  final b = p[last];
  double dot(Offset v, Offset w) => v.dx * w.dx + v.dy * w.dy;
  var c00 = 0.0;
  var c01 = 0.0;
  var c11 = 0.0;
  var x0 = 0.0;
  var x1 = 0.0;
  for (var i = first; i <= last; i++) {
    final t = u[i - first];
    final s = 1 - t;
    final b0 = s * s * s;
    final b1 = 3 * s * s * t;
    final b2 = 3 * s * t * t;
    final b3 = t * t * t;
    final v1 = leaving * b1;
    final v2 = arriving * b2;
    c00 += dot(v1, v1);
    c01 += dot(v1, v2);
    c11 += dot(v2, v2);
    final rest = p[i] - (a * (b0 + b1) + b * (b2 + b3));
    x0 += dot(v1, rest);
    x1 += dot(v2, rest);
  }
  final det = c00 * c11 - c01 * c01;
  final chord = (b - a).distance;
  var alpha = 0.0;
  var beta = 0.0;
  if (det.abs() > 1e-12) {
    alpha = (x0 * c11 - x1 * c01) / det;
    beta = (c00 * x1 - c01 * x0) / det;
  }
  // Handles that are too short or point backwards would make loops.
  if (alpha < chord * 1e-3 || beta < chord * 1e-3) {
    alpha = chord / 3;
    beta = chord / 3;
  }
  return Edge.curve(a, a + leaving * alpha, b + arriving * beta, b);
}

/// One Newton step towards the position closest to [p].
double _closer(Edge curve, Offset p, double t) {
  final d = curve.at(t) - p;
  final d1 = curve.derivative(t);
  final d2 =
      ((curve.c2 - curve.c1 * 2 + curve.a) * (1 - t) +
          (curve.b - curve.c2 * 2 + curve.c1) * t) *
      6;
  final below = d1.dx * d1.dx + d1.dy * d1.dy + d.dx * d2.dx + d.dy * d2.dy;
  if (below.abs() < 1e-12) return t;
  return math.min(1, math.max(0, t - (d.dx * d1.dx + d.dy * d1.dy) / below));
}
