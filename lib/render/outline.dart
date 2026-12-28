import 'dart:ui';

import '../format/json_utils.dart';
import '../model/matrix2d.dart';

/// Outline that can be drawn and written as an SVG path. `dart:ui` does not
/// give back a [Path], so both are created at the same time.
class Outline {
  Outline({this.isEvenOdd = false}) {
    if (isEvenOdd) path.fillType = PathFillType.evenOdd;
  }

  final bool isEvenOdd;
  final Path path = Path();
  final StringBuffer _data = StringBuffer();

  /// Content of `d`.
  String get data => '$_data';

  static String _at(Offset p) => '${numberText(p.dx)} ${numberText(p.dy)}';

  void addPolygon(List<Offset> points) {
    path.addPolygon(points, true);
    _data
      ..write('M')
      ..write(points.map(_at).join('L'))
      ..write('Z');
  }

  /// Skewed too with [matrix].
  void addRect(Rect rect, [Matrix2D matrix = Matrix2D.identity]) => addPolygon([
    for (final corner in [
      rect.topLeft,
      rect.topRight,
      rect.bottomRight,
      rect.bottomLeft,
    ])
      matrix.apply(corner),
  ]);

  void addCircle(Offset center, double radius) {
    path.addOval(Rect.fromCircle(center: center, radius: radius));
    final r = numberText(radius);
    final left = _at(center - Offset(radius, 0));
    final right = _at(center + Offset(radius, 0));
    _data.write('M${left}A$r $r 0 0 1 ${right}A$r $r 0 0 1 ${left}Z');
  }

  /// Semicircle from [from] clockwise to [to].
  void addHalfCircle(Offset from, Offset to) {
    final radius = (to - from).distance / 2;
    path
      ..moveTo(from.dx, from.dy)
      ..arcToPoint(to, radius: Radius.circular(radius))
      ..close();
    final r = numberText(radius);
    _data.write('M${_at(from)}A$r $r 0 0 1 ${_at(to)}Z');
  }

  void addRRect(RRect source) {
    path.addRRect(source);
    _data.write(roundedRect(source));
  }

  /// Rounded rectangle as an SVG path.
  static String roundedRect(RRect source) {
    // Radii that are too large share the side, as in CSS.
    final r = source.scaleRadii();
    final out = StringBuffer('M${_at(Offset(r.left + r.tlRadiusX, r.top))}');
    void side(Offset to, Radius radius, Offset end) {
      out.write('L${_at(to)}');
      if (radius.x > 0 && radius.y > 0) {
        out.write(
          'A${numberText(radius.x)} ${numberText(radius.y)} 0 0 1 ${_at(end)}',
        );
      }
    }

    side(
      Offset(r.right - r.trRadiusX, r.top),
      r.trRadius,
      Offset(r.right, r.top + r.trRadiusY),
    );
    side(
      Offset(r.right, r.bottom - r.brRadiusY),
      r.brRadius,
      Offset(r.right - r.brRadiusX, r.bottom),
    );
    side(
      Offset(r.left + r.blRadiusX, r.bottom),
      r.blRadius,
      Offset(r.left, r.bottom - r.blRadiusY),
    );
    side(
      Offset(r.left, r.top + r.tlRadiusY),
      r.tlRadius,
      Offset(r.left + r.tlRadiusX, r.top),
    );
    return '${out}Z';
  }
}
