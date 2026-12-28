import 'dart:math' as math;
import 'dart:typed_data';
import 'dart:ui';

import '../format/json_utils.dart';

/// 2D affine transform as in Penpot: `x' = a·x + c·y + e`, `y' = b·x + d·y +
/// f`.
class Matrix2D {
  const Matrix2D(this.a, this.b, this.c, this.d, this.e, this.f);

  static const identity = Matrix2D(1, 0, 0, 1, 0, 0);

  /// From 0 to 1 across the whole [box], `objectBoundingBox` in SVG. Even a
  /// line has an area here, otherwise there would be no way back.
  Matrix2D.unit(Rect box)
    : this(
        math.max(box.width, 0.01),
        0,
        0,
        math.max(box.height, 0.01),
        box.left,
        box.top,
      );

  factory Matrix2D.fromJson(Object? source) {
    final json = asJson(source);
    if (json == null) return identity;
    return Matrix2D(
      doubleOr(json['a'], 1),
      doubleOr(json['b'], 0),
      doubleOr(json['c'], 0),
      doubleOr(json['d'], 1),
      doubleOr(json['e'], 0),
      doubleOr(json['f'], 0),
    );
  }

  /// Rotation around the origin, positive clockwise as on the screen.
  factory Matrix2D.rotation(double degrees) {
    final radians = degrees * math.pi / 180;
    // Otherwise cos(90°) gives 6e-17 instead of 0.
    double exact(double v) =>
        (v - v.roundToDouble()).abs() < 1e-15 ? v.roundToDouble() : v;
    final cos = exact(math.cos(radians));
    final sin = exact(math.sin(radians));
    return Matrix2D(cos, sin, -sin, cos, 0, 0);
  }

  final double a, b, c, d, e, f;

  static const double _eps = 1e-9;

  bool get isTranslation =>
      (a - 1).abs() < _eps &&
      b.abs() < _eps &&
      c.abs() < _eps &&
      (d - 1).abs() < _eps;

  bool get isIdentity => isTranslation && e.abs() < _eps && f.abs() < _eps;

  Map<String, double> toJson() => {
    'a': a,
    'b': b,
    'c': c,
    'd': d,
    'e': e,
    'f': f,
  };

  Offset apply(Offset p) =>
      Offset(a * p.dx + c * p.dy + e, b * p.dx + d * p.dy + f);

  /// Only the linear part, for direction vectors.
  Offset applyLinear(Offset v) =>
      Offset(a * v.dx + c * v.dy, b * v.dx + d * v.dy);

  /// `this · other`: `other` takes effect first.
  Matrix2D multiply(Matrix2D o) => Matrix2D(
    a * o.a + c * o.b,
    b * o.a + d * o.b,
    a * o.c + c * o.d,
    b * o.c + d * o.d,
    a * o.e + c * o.f + e,
    b * o.e + d * o.f + f,
  );

  Matrix2D inverted() {
    final det = a * d - b * c;
    if (det.abs() < 1e-12) return identity;
    return Matrix2D(
      d / det,
      -b / det,
      -c / det,
      a / det,
      (c * f - d * e) / det,
      (b * e - a * f) / det,
    );
  }

  /// Penpot stores transforms relative to the center of the shape.
  Matrix2D around(Offset center) => Matrix2D(
    1,
    0,
    0,
    1,
    center.dx,
    center.dy,
  ).multiply(this).multiply(Matrix2D(1, 0, 0, 1, -center.dx, -center.dy));

  double get determinant => a * d - b * c;

  /// Straight line with the same colors as a linear gradient from [from] to
  /// [to] that this matrix distorts.
  ///
  /// Across the gradient, the color is the same everywhere. A distortion tilts
  /// these lines, so the direction has to change too, at a right angle to them.
  (Offset, Offset) gradientLine(Offset from, Offset to) {
    final along = to - from;
    final line = applyLinear(Offset(-along.dy, along.dx));
    final reach = applyLinear(along);
    final start = apply(from);
    if (line.distanceSquared == 0) return (start, start + reach);
    final part =
        (reach.dy * line.dx - reach.dx * line.dy) / line.distanceSquared;
    return (start, start + Offset(-line.dy, line.dx) * part);
  }

  /// What becomes of the circle with radius 1: one semi-axis of the ellipse,
  /// the vertical one if possible, and how many times as wide it is across.
  ({Offset axis, double width}) get ellipse {
    final e = (a + d) / 2;
    final f = (a - d) / 2;
    final g = (b + c) / 2;
    final h = (b - c) / 2;
    final q = math.sqrt(e * e + h * h);
    final s = math.sqrt(f * f + g * g);
    final long = q + s;
    final short = (q - s).abs();
    if (long == 0) return (axis: Offset.zero, width: 1);
    if (s < 1e-6 * long) return (axis: Offset(0, long), width: 1);
    final angle = (math.atan2(h, e) + math.atan2(g, f)) / 2;
    final axis = Offset(math.cos(angle), math.sin(angle)) * long;
    return axis.dy.abs() < 1e-6 * long && short > 0
        ? (axis: Offset(0, short), width: long / short)
        : (axis: axis, width: short / long);
  }

  /// As a value for `transform`.
  String toSvg() =>
      'matrix(${[a, b, c, d, e, f].map((v) => numberText(v, digits: 9)).join(' ')})';

  /// Column-major 4×4 matrix for `Canvas.transform` and shaders.
  Float64List toMatrix4() => Float64List.fromList([
    a, b, 0, 0, //
    c, d, 0, 0, //
    0, 0, 1, 0, //
    e, f, 0, 1, //
  ]);
}
