import 'dart:math' as math;
import 'dart:ui';

/// Piece of an outline: straight line or cubic curve from [a] to [b].
class Edge {
  const Edge.line(this.a, this.b) : c1 = a, c2 = b, isLine = true;

  const Edge.curve(this.a, this.c1, this.c2, this.b) : isLine = false;

  final Offset a, c1, c2, b;
  final bool isLine;

  Offset at(double t) {
    if (isLine) return a + (b - a) * t;
    final u = 1 - t;
    return a * (u * u * u) +
        c1 * (3 * u * u * t) +
        c2 * (3 * u * t * t) +
        b * (t * t * t);
  }

  /// First derivative, so direction times speed.
  Offset derivative(double t) {
    if (isLine) return b - a;
    final u = 1 - t;
    return (c1 - a) * (3 * u * u) +
        (c2 - c1) * (6 * u * t) +
        (b - c2) * (3 * t * t);
  }

  /// Second derivative.
  Offset acceleration(double t) {
    if (isLine) return Offset.zero;
    return ((c2 - c1 * 2 + a) * (1 - t) + (b - c2 * 2 + c1) * t) * 6;
  }

  /// Direction with length 1. If handles lie on their point, the derivative is
  /// zero there, then the next part of the curve counts.
  Offset direction(double t) {
    var d = derivative(t);
    if (d.distance < 1e-9 * (1 + (b - a).distance)) {
      final near = t < 0.5 ? at(t + 1e-3) - at(t) : at(t) - at(t - 1e-3);
      d = near.distance > 0 ? near : b - a;
    }
    return d.distance == 0 ? const Offset(1, 0) : d / d.distance;
  }

  Edge get reversed => isLine ? Edge.line(b, a) : Edge.curve(b, c2, c1, a);

  Edge map(Offset Function(Offset p) f) =>
      isLine ? Edge.line(f(a), f(b)) : Edge.curve(f(a), f(c1), f(c2), f(b));

  /// Splits at [t] by de Casteljau.
  (Edge, Edge) split(double t) {
    if (isLine) {
      final p = at(t);
      return (Edge.line(a, p), Edge.line(p, b));
    }
    Offset mix(Offset p, Offset q) => p + (q - p) * t;
    final p1 = mix(a, c1);
    final p2 = mix(c1, c2);
    final p3 = mix(c2, b);
    final p4 = mix(p1, p2);
    final p5 = mix(p2, p3);
    final middle = mix(p4, p5);
    return (Edge.curve(a, p1, p4, middle), Edge.curve(middle, p5, p3, b));
  }

  /// Part from [from] to [to].
  Edge range(double from, double to) {
    if (from <= 0 && to >= 1) return this;
    final tail = from <= 0 ? this : split(from).$2;
    return to >= 1 ? tail : tail.split((to - from) / (1 - from)).$1;
  }

  /// The same piece with shifted ends. The handles move along.
  Edge withEnds(Offset start, Offset end) => isLine
      ? Edge.line(start, end)
      : Edge.curve(start, c1 + (start - a), c2 + (end - b), end);

  /// Bounds including handles, so at most too large.
  Rect get hull => Rect.fromLTRB(
    math.min(math.min(a.dx, b.dx), math.min(c1.dx, c2.dx)),
    math.min(math.min(a.dy, b.dy), math.min(c1.dy, c2.dy)),
    math.max(math.max(a.dx, b.dx), math.max(c1.dx, c2.dx)),
    math.max(math.max(a.dy, b.dy), math.max(c1.dy, c2.dy)),
  );

  /// Positions at which the curve turns back on an axis.
  List<double> get turns => isLine
      ? const []
      : [
          ...turningPoints(a.dx, c1.dx, c2.dx, b.dx),
          ...turningPoints(a.dy, c1.dy, c2.dy, b.dy),
        ];

  /// Position up to which half of the length is covered.
  double get halfway {
    if (isLine) return 0.5;
    const steps = 64;
    final way = <double>[0];
    for (var i = 1; i <= steps; i++) {
      way.add(way.last + (at(i / steps) - at((i - 1) / steps)).distance);
    }
    final half = way.last / 2;
    if (half == 0) return 0.5;
    final after = way.indexWhere((d) => d >= half);
    final (from, to) = (way[after - 1], way[after]);
    return (after - 1 + (half - from) / (to - from)) / steps;
  }

  /// Whether a piece of it lies in [area].
  bool meets(Rect area) {
    if (!area.overlaps(hull)) return false;
    final steps = isLine ? 1 : 24;
    return [
      for (var i = 0; i < steps; i++) (at(i / steps), at((i + 1) / steps)),
    ].any((line) => _enters(area, line.$1, line.$2));
  }

  /// Whether the segment from [from] to [to] passes through [area].
  static bool _enters(Rect area, Offset from, Offset to) {
    var (first, last) = (0.0, 1.0);
    for (final (start, way, low, high) in [
      (from.dx, to.dx - from.dx, area.left, area.right),
      (from.dy, to.dy - from.dy, area.top, area.bottom),
    ]) {
      if (way == 0) {
        if (start < low || start > high) return false;
        continue;
      }
      final a = (low - start) / way;
      final b = (high - start) / way;
      first = math.max(first, math.min(a, b));
      last = math.min(last, math.max(a, b));
    }
    return first <= last;
  }

  /// Position closest to [p], and its distance.
  (double, double) nearest(Offset p) {
    if (isLine) {
      final d = b - a;
      final length = d.distanceSquared;
      final along = length == 0
          ? 0.0
          : ((p - a).dx * d.dx + (p - a).dy * d.dy) / length;
      final t = along.clamp(0.0, 1.0).toDouble();
      return (t, (at(t) - p).distance);
    }
    const steps = 16;
    var best = 0.0;
    var bestDistance = double.infinity;
    for (var i = 0; i <= steps; i++) {
      final d = (at(i / steps) - p).distanceSquared;
      if (d < bestDistance) {
        bestDistance = d;
        best = i / steps;
      }
    }
    // Golden-section search in the part around the best hit.
    var low = math.max(0.0, best - 1 / steps);
    var high = math.min(1.0, best + 1 / steps);
    const ratio = 0.6180339887498949;
    for (var i = 0; i < 48; i++) {
      final m1 = high - (high - low) * ratio;
      final m2 = low + (high - low) * ratio;
      if ((at(m1) - p).distanceSquared < (at(m2) - p).distanceSquared) {
        high = m2;
      } else {
        low = m1;
      }
    }
    var t = (low + high) / 2;
    var distance = (at(t) - p).distance;
    for (final end in const [0.0, 1.0]) {
      final d = (at(end) - p).distance;
      if (d <= distance) {
        t = end;
        distance = d;
      }
    }
    return (t, distance);
  }
}

/// Turning points of a cubic curve on one axis, between 0 and 1.
List<double> turningPoints(double p0, double p1, double p2, double p3) {
  final a = 3 * (-p0 + 3 * p1 - 3 * p2 + p3);
  final b = 6 * (p0 - 2 * p1 + p2);
  final c = 3 * (p1 - p0);
  final size = math.max(a.abs(), math.max(b.abs(), c.abs()));
  if (size == 0) return const [];
  final List<double> roots;
  if (a.abs() < size * 1e-12) {
    if (b.abs() < size * 1e-12) return const [];
    roots = [-c / b];
  } else {
    final under = b * b - 4 * a * c;
    if (under < 0) return const [];
    // Stable even if b is much larger than the rest.
    final q = -(b + (b < 0 ? -1 : 1) * math.sqrt(under)) / 2;
    roots = [q / a, if (q != 0) c / q];
  }
  return [
    for (final t in roots)
      if (t > 1e-9 && t < 1 - 1e-9) t,
  ];
}

/// Common points of two pieces as positions on [f] and [g].
///
/// [tolerance] is the distance below which two points count as the same. If
/// both run on top of each other for a while, start and end of it are given
/// here.
List<(double, double)> crossings(Edge f, Edge g, double tolerance) {
  final found = <(double, double)>[];
  void add(double s, double t) {
    final p = f.at(s);
    for (final (known, _) in found) {
      if ((f.at(known) - p).distance <= tolerance * 2) return;
    }
    found.add((s, t));
  }

  // Ends that lie on the other piece.
  for (final (s, p) in [(0.0, f.a), (1.0, f.b)]) {
    final (t, distance) = g.nearest(p);
    if (distance <= tolerance) add(s, t);
  }
  for (final (t, p) in [(0.0, g.a), (1.0, g.b)]) {
    final (s, distance) = f.nearest(p);
    if (distance <= tolerance) add(s, t);
  }
  if (found.length > 1) {
    final sorted = [for (final (s, _) in found) s]..sort();
    for (var i = 1; i < sorted.length; i++) {
      final middle = f.at((sorted[i - 1] + sorted[i]) / 2);
      if (g.nearest(middle).$2 <= tolerance) return found;
    }
  }

  if (f.isLine && g.isLine) {
    final d = f.b - f.a;
    final e = g.b - g.a;
    final cross = d.dx * e.dy - d.dy * e.dx;
    if (cross.abs() <= 1e-12 * d.distance * e.distance) return found;
    final w = g.a - f.a;
    final s = (w.dx * e.dy - w.dy * e.dx) / cross;
    final t = (w.dx * d.dy - w.dy * d.dx) / cross;
    if (s >= 0 && s <= 1 && t >= 0 && t <= 1) add(s, t);
    return found;
  }

  // Halve both as long as the bounds still touch.
  final candidates = <(double, double)>[];
  var budget = 4000;
  void search(
    Edge p,
    double p0,
    double p1,
    Edge q,
    double q0,
    double q1,
    int depth,
  ) {
    if (budget-- <= 0) return;
    final a = p.hull;
    final b = q.hull;
    if (a.left > b.right ||
        b.left > a.right ||
        a.top > b.bottom ||
        b.top > a.bottom) {
      return;
    }
    if (depth >= 40 || (_isFlat(p) && _isFlat(q))) {
      final (s, t) = _refine(f, g, (p0 + p1) / 2, (q0 + q1) / 2);
      if ((f.at(s) - g.at(t)).distance <= tolerance * 0.1) {
        candidates.add((s, t));
      }
      return;
    }
    final pm = (p0 + p1) / 2;
    final qm = (q0 + q1) / 2;
    final (pa, pb) = p.split(0.5);
    final (qa, qb) = q.split(0.5);
    search(pa, p0, pm, qa, q0, qm, depth + 1);
    search(pa, p0, pm, qb, qm, q1, depth + 1);
    search(pb, pm, p1, qa, q0, qm, depth + 1);
    search(pb, pm, p1, qb, qm, q1, depth + 1);
  }

  search(f, 0, 1, g, 0, 1, 0);
  for (final (s, t) in candidates) {
    add(s, t);
  }
  return found;
}

/// Whether a piece is as good as straight, measured by its length.
bool _isFlat(Edge e) {
  if (e.isLine) return true;
  final d = e.b - e.a;
  final length = d.distance;
  if (length < 1e-9) return e.hull.longestSide < 1e-9;
  double off(Offset p) =>
      ((p - e.a).dx * d.dy - (p - e.a).dy * d.dx).abs() / length;
  return off(e.c1) < length * 0.01 && off(e.c2) < length * 0.01;
}

/// Newton's method for `f(s) = g(t)`, stays within 0 to 1.
(double, double) _refine(Edge f, Edge g, double s0, double t0) {
  var s = s0;
  var t = t0;
  for (var i = 0; i < 24; i++) {
    final gap = g.at(t) - f.at(s);
    if (gap.distance < 1e-12) break;
    final d = f.derivative(s);
    final e = g.derivative(t);
    final cross = d.dx * e.dy - d.dy * e.dx;
    if (cross.abs() < 1e-14 * (1 + d.distance * e.distance)) break;
    s = (s + (gap.dx * e.dy - gap.dy * e.dx) / cross)
        .clamp(0.0, 1.0)
        .toDouble();
    t = (t + (gap.dx * d.dy - gap.dy * d.dx) / cross)
        .clamp(0.0, 1.0)
        .toDouble();
  }
  return (s, t);
}
