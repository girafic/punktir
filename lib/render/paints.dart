import 'dart:ui';

import '../model/matrix2d.dart';
import '../model/paint_source.dart';
import '../model/svg_paint.dart';

/// Paint for a color or gradient. The renderer draws images and patterns
/// itself.
Paint fillPaint(PaintSource source, Rect box, {double alpha = 1}) {
  final paint = Paint()..isAntiAlias = true;
  final gradient = source.gradient;
  if (gradient != null) {
    paint.shader = gradientShader(gradient, box);
    // With a shader set, only the opacity of the color still takes effect.
    paint.color = Color.fromRGBO(0, 0, 0, alpha);
  } else if (source.svg case final SvgGradient svg) {
    paint
      ..shader = svg.shader
      ..color = Color.fromRGBO(0, 0, 0, alpha);
  } else {
    final color = source.color ?? const Color(0x00000000);
    paint.color = alpha == 1 ? color : color.withValues(alpha: color.a * alpha);
  }
  return paint;
}

/// The same colors with one more stop that changes nothing.
///
/// On OpenGL ES, so on Linux, Windows and older Android devices, Impeller puts
/// a gradient with three or more stops into a texture whose width depends on
/// the smallest distance. With 0, 0.6 and 1 that is three pixels, and the
/// middle color ends up at 0.5. Two stops very close to each other make the
/// texture so fine that every one sits in its place.
(List<Color>, List<double>) fineStops(
  List<Color> colors,
  List<double> offsets,
) {
  const step = 1 / 1000;
  if (offsets.length < 2 ||
      offsets.length == 2 && offsets.first <= 0 && offsets.last >= 1) {
    return (colors, offsets);
  }
  for (var i = 1; i < offsets.length; i++) {
    final gap = offsets[i] - offsets[i - 1];
    if (gap <= step * 2) continue;
    return (
      [
        ...colors.take(i),
        Color.lerp(colors[i - 1], colors[i], step / gap)!,
        ...colors.skip(i),
      ],
      [...offsets.take(i), offsets[i - 1] + step, ...offsets.skip(i)],
    );
  }
  return (colors, offsets);
}

/// Penpot measures gradients in fractions of [box], including what lies across
/// them, see `shapes/gradients.cljs`. Its new renderer still deviates from this
/// in boxes that are not square.
Shader gradientShader(GradientSpec g, Rect box) {
  final (colors, offsets) = fineStops(g.colors, g.offsets);
  if (!g.radial) {
    final (start, end) = Matrix2D.unit(box).gradientLine(g.start, g.end);
    return Gradient.linear(start, end, colors, offsets);
  }
  return Gradient.radial(
    Offset.zero,
    1,
    colors,
    offsets,
    TileMode.clamp,
    radialMatrix(g, box).toMatrix4(),
  );
}

/// Turns the circle around the origin with radius 1 into the ellipse of a
/// radial gradient. Across its direction it is [GradientSpec.width] times as
/// wide.
Matrix2D radialMatrix(GradientSpec g, Rect box) {
  final along = g.end - g.start;
  // Without an extent, the gradient could not be drawn.
  final reach = along.distance < 1e-6 ? const Offset(0, 1e-6) : along;
  final width = g.width.abs() < 1e-6 ? 1e-6 : g.width;
  return Matrix2D.unit(box).multiply(
    Matrix2D(
      -reach.dy * width,
      reach.dx * width,
      reach.dx,
      reach.dy,
      g.start.dx,
      g.start.dy,
    ),
  );
}
