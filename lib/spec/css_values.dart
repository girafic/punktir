import 'dart:math' as math;
import 'dart:ui';

import '../format/json_utils.dart';
import '../model/matrix2d.dart';

/// Notation for colors in the inspect tab.
enum ColorFormat {
  hex('HEX'),
  rgba('RGBA'),
  hsla('HSLA');

  const ColorFormat(this.label);

  final String label;
}

/// Color from a fill, stroke or shadow.
String cssColor(Color color, ColorFormat format) {
  final alpha = numberText(color.a, digits: 2);
  switch (format) {
    case ColorFormat.hex:
      final value = hexOf(color);
      return color.a > 0.9985
          ? value
          : '$value${(color.a * 255).round().toRadixString(16).padLeft(2, '0')}';
    case ColorFormat.rgba:
      final rgb = color.toARGB32();
      return 'rgba(${(rgb >> 16) & 0xFF}, ${(rgb >> 8) & 0xFF}, ${rgb & 0xFF}, $alpha)';
    case ColorFormat.hsla:
      final (h, s, l) = _hsl(color);
      String percent(double value) => '${numberText(value * 100, digits: 0)}%';
      return 'hsla(${numberText(h, digits: 0)}, ${percent(s)}, ${percent(l)}, $alpha)';
  }
}

(double, double, double) _hsl(Color color) {
  final high = [color.r, color.g, color.b].reduce(math.max);
  final low = [color.r, color.g, color.b].reduce(math.min);
  final light = (high + low) / 2;
  final span = high - low;
  if (span < 1e-6) return (0, 0, light);
  final hue = high == color.r
      ? (color.g - color.b) / span % 6
      : high == color.g
      ? (color.b - color.r) / span + 2
      : (color.r - color.g) / span + 4;
  return (hue * 60, span / (1 - (2 * light - 1).abs()), light);
}

/// Backgrounds on top of each other, the first one is on top. In CSS there may
/// only be a color at the very bottom, above that it becomes a gradient.
String cssLayers(List<String> values) => [
  for (final (i, value) in values.indexed)
    i < values.length - 1 &&
            !value.contains('gradient(') &&
            !value.contains('url(')
        ? 'linear-gradient($value, $value)'
        : value,
].join(', ');

/// Gradient in an area of the size [size], after `util/color.cljs` from Penpot.
/// [source] is the gradient from the file, [opacity] the opacity of the fill.
String cssGradient(
  Object? source,
  Size size,
  ColorFormat format, {
  double opacity = 1,
}) {
  final json = asJson(source) ?? const {};
  final radial = json['type'] == 'radial';
  Offset? point(String x, String y) =>
      switch ((asDouble(json[x]), asDouble(json[y]))) {
        (final double dx, final double dy) => Offset(dx, dy),
        _ => null,
      };
  final start = point('startX', 'startY');
  final end = point('endX', 'endY');
  final line = radial ? null : _line(start, end, size);
  final stops = [
    for (final stop in asJsonList(json['stops']))
      (
        color: parseHexColor(
          stop['color'],
          doubleOr(stop['opacity'], 1) * opacity,
        ),
        offset: doubleOr(stop['offset'], 0),
      ),
  ]..sort((a, b) => a.offset.compareTo(b.offset));
  String percent(double value) => '${numberText(value * 100, digits: 2)}%';
  final colors = [
    for (final (:color, :offset) in stops)
      if (color != null)
        '${cssColor(color, format)} ${percent(line == null ? offset : line.start + offset * (line.end - line.start))}',
  ].join(', ');
  if (line != null) {
    return 'linear-gradient(${numberText(line.angle, digits: 2)}deg, $colors)';
  }
  final ellipse = _ellipse(start, end, doubleOr(json['width'], 1), size);
  return 'radial-gradient(ellipse ${percent(ellipse.rx)} ${percent(ellipse.ry)} '
      'at ${percent(ellipse.center.dx)} ${percent(ellipse.center.dy)}, $colors)';
}

/// CSS measures a linear gradient across the whole area. Here, start and end of
/// the gradient lie on this distance.
({double angle, double start, double end}) _line(
  Offset? start,
  Offset? end,
  Size size,
) {
  final (from, to) = start == null || end == null
      ? (Offset.zero, Offset.zero)
      : Matrix2D.unit(Offset.zero & size).gradientLine(start, end);
  final delta = to - from;
  if (delta == Offset.zero) return (angle: 180, start: 0, end: 1);
  final angle = math.atan2(delta.dx, -delta.dy);
  final ux = math.sin(angle);
  final uy = -math.cos(angle);
  final length = (size.width * ux).abs() + (size.height * uy).abs();
  double place(Offset p) =>
      0.5 +
      ((p.dx - size.width / 2) * ux + (p.dy - size.height / 2) * uy) / length;
  return (
    angle: angle * 180 / math.pi % 360,
    start: place(from),
    end: place(to),
  );
}

/// CSS cannot rotate the ellipse. Slanted ones follow the axis that is closer
/// to the end point.
({double rx, double ry, Offset center}) _ellipse(
  Offset? start,
  Offset? end,
  double ratio,
  Size size,
) {
  if (start == null || end == null || size.isEmpty) {
    return (rx: 0.5, ry: 0.5, center: const Offset(0.5, 0.5));
  }
  final along = end - start;
  final radius = along.distance;
  final across = radius * ratio.abs();
  final (rx, ry) = along.dx.abs() > along.dy.abs()
      ? (radius, across)
      : (across, radius);
  return (rx: rx, ry: ry, center: start);
}

String px(double value) => '${numberText(value, digits: 2)}px';
