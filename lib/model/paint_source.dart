import 'dart:math' as math;
import 'dart:ui';

import '../format/json_utils.dart';
import 'svg_paint.dart';

class GradientSpec {
  const GradientSpec({
    required this.radial,
    required this.start,
    required this.end,
    required this.width,
    required this.colors,
    required this.offsets,
  });

  static GradientSpec? parse(Object? source, double opacity) {
    final json = asJson(source);
    if (json == null) return null;
    final stops =
        asJsonList(json['stops'])
            .map(
              (s) => (
                color: parseHexColor(
                  s['color'],
                  doubleOr(s['opacity'], 1) * opacity,
                ),
                offset: doubleOr(s['offset'], 0).clamp(0.0, 1.0),
              ),
            )
            .where((s) => s.color != null)
            .toList()
          ..sort((a, b) => a.offset.compareTo(b.offset));
    if (stops.isEmpty) return null;
    // dart:ui wants at least two stops.
    if (stops.length == 1) stops.add(stops.first);
    return GradientSpec(
      radial: json['type'] == 'radial',
      start: Offset(doubleOr(json['startX'], 0), doubleOr(json['startY'], 0)),
      end: Offset(doubleOr(json['endX'], 0), doubleOr(json['endY'], 1)),
      width: doubleOr(json['width'], 1),
      colors: [for (final s in stops) s.color!],
      offsets: [for (final s in stops) s.offset],
    );
  }

  final bool radial;

  /// Relative to the rectangle of the shape, 0…1.
  final Offset start;
  final Offset end;
  final double width;
  final List<Color> colors;
  final List<double> offsets;

  GradientSpec mapped(Color Function(Color color) change) => GradientSpec(
    radial: radial,
    start: start,
    end: end,
    width: width,
    colors: colors.map(change).toList(),
    offsets: offsets,
  );
}

class ImageRef {
  const ImageRef(this.id, {this.keepAspectRatio = false, this.crop, this.size});

  static ImageRef? parse(Object? source) {
    final json = asJson(source);
    final id = json?['id'];
    if (json == null || id is! String) return null;
    final t = asJson(json['transform']);
    final width = asDouble(json['width']);
    final height = asDouble(json['height']);
    return ImageRef(
      id,
      size: width == null || height == null ? null : Size(width, height),
      keepAspectRatio: json['keepAspectRatio'] == true,
      crop: t == null
          ? null
          : Rect.fromLTWH(
              doubleOr(t['x'], 0),
              doubleOr(t['y'], 0),
              doubleOr(t['width'], 1),
              doubleOr(t['height'], 1),
            ),
    );
  }

  final String id;
  final bool keepAspectRatio;

  /// Image rectangle relative to the shape, in case the image is cropped.
  final Rect? crop;

  /// Size in pixels as it is in the file.
  final Size? size;

  /// Area over which the image is laid in the area [box].
  Rect targetIn(Rect box) => switch (crop) {
    null => box,
    final crop => Rect.fromLTWH(
      box.left + crop.left * box.width,
      box.top + crop.top * box.height,
      crop.width * box.width,
      crop.height * box.height,
    ),
  };

  /// Smallest area in the aspect ratio of [size] that covers [target]
  /// completely, centered on it.
  static Rect cover(Rect target, Size size) {
    final scale = math.max(
      target.width / size.width,
      target.height / size.height,
    );
    return Rect.fromCenter(
      center: target.center,
      width: size.width * scale,
      height: size.height * scale,
    );
  }
}

/// Paint of a fill or stroke: color, gradient, image or something from an SVG.
class PaintSource {
  const PaintSource({
    this.color,
    this.gradient,
    this.image,
    this.svg,
    this.opacity = 1,
  });

  /// [prefix] is `fill` or `stroke`.
  static PaintSource? parse(Json json, String prefix) {
    final opacity = doubleOr(json['${prefix}Opacity'], 1).clamp(0.0, 1.0);
    final image = ImageRef.parse(json['${prefix}Image']);
    if (image != null) return PaintSource(image: image, opacity: opacity);
    final gradient = GradientSpec.parse(
      json['${prefix}ColorGradient'],
      opacity,
    );
    if (gradient != null) {
      return PaintSource(gradient: gradient, opacity: opacity);
    }
    final color = parseHexColor(json['${prefix}Color'], opacity);
    if (color != null) return PaintSource(color: color, opacity: opacity);
    return null;
  }

  /// Opacity is already included in [color] and the gradient colors.
  final Color? color;
  final GradientSpec? gradient;
  final ImageRef? image;
  final SvgPaint? svg;
  final double opacity;

  /// Images and patterns cannot simply be used as a color.
  bool get isTexture => image != null || svg is SvgPattern;

  bool get isVisible => opacity > 0;
}

enum StrokeAlignment { center, inner, outer }

enum StrokeStyle { solid, dotted, dashed, mixed }

/// Dashes and gaps in turn, and how much of them is dropped at the start.
typedef DashPattern = ({List<double> steps, double offset});

class StrokeSpec {
  const StrokeSpec({
    required this.source,
    required this.width,
    required this.alignment,
    required this.style,
    this.sides,
    this.dash,
    this.gap,
    this.pattern,
    this.capStart,
    this.capEnd,
  });

  /// Keys for the width per side: top, right, bottom, left.
  static const List<String> sideKeys = [
    'strokeWidthTop',
    'strokeWidthRight',
    'strokeWidthBottom',
    'strokeWidthLeft',
  ];

  /// Only rectangles and boards have a width per side, with [allowSides] then.
  ///
  /// [pattern] are dashes and gaps from an SVG. As in Penpot, they apply as
  /// long as the stroke has none itself.
  static StrokeSpec? parse(
    Json json, {
    bool allowSides = false,
    DashPattern? pattern,
  }) {
    final source = PaintSource.parse(json, 'stroke');
    final width = doubleOr(json['strokeWidth'], 1);
    final sides = allowSides ? sidesOf(json) : null;
    final style = json['strokeStyle'];
    if (source == null || !source.isVisible) return null;
    if (sides == null ? width <= 0 : sides.every((side) => side <= 0)) {
      return null;
    }
    if (style == 'none' || json['hidden'] == true) return null;
    return StrokeSpec(
      source: source,
      width: width,
      sides: sides,
      alignment: switch (json['strokeAlignment']) {
        'inner' => StrokeAlignment.inner,
        'outer' => StrokeAlignment.outer,
        _ => StrokeAlignment.center,
      },
      style: switch (style) {
        'dotted' => StrokeStyle.dotted,
        'dashed' => StrokeStyle.dashed,
        'mixed' => StrokeStyle.mixed,
        _ => pattern == null ? StrokeStyle.solid : StrokeStyle.dashed,
      },
      pattern: const {'dotted', 'dashed', 'mixed'}.contains(style)
          ? null
          : pattern,
      dash: asDouble(json['strokeDash']),
      gap: asDouble(json['strokeGap']),
      capStart: json['strokeCapStart'] as String?,
      capEnd: json['strokeCapEnd'] as String?,
    );
  }

  /// Widths top, right, bottom and left. `null` if all are equal.
  static List<double>? sidesOf(Json json) {
    if (!sideKeys.any((key) => json[key] != null)) return null;
    final width = doubleOr(json['strokeWidth'], 1);
    final sides = [for (final key in sideKeys) doubleOr(json[key], width)];
    return sides.every((side) => side == sides.first) ? null : sides;
  }

  final PaintSource source;

  /// If the stroke has a width per side, this is the top one.
  final double width;
  final List<double>? sides;
  final StrokeAlignment alignment;
  final StrokeStyle style;
  final double? dash;
  final double? gap;

  /// Dashes and gaps from an SVG.
  final DashPattern? pattern;
  final String? capStart;
  final String? capEnd;

  /// Whether there is more on one end than a round or square cap.
  bool get hasMarkers => _isMarker(capStart) || _isMarker(capEnd);

  static bool _isMarker(String? cap) =>
      cap != null && cap != 'round' && cap != 'square';

  /// Width of the thickest side.
  double get thickest => sides?.reduce((a, b) => a > b ? a : b) ?? width;

  /// How far the stroke extends beyond the outline.
  double get outset => switch (alignment) {
    StrokeAlignment.center => thickest / 2,
    StrokeAlignment.inner => 0,
    StrokeAlignment.outer => thickest,
  };

  /// Lengths of dashes and gaps in turn for the width [width].
  List<double> dashes(double width) {
    if (pattern case final pattern?) return _shifted(pattern);
    return style == StrokeStyle.mixed
        ? [width + 5, width + 5, width + 1, width + 5]
        : [dash ?? width + 10, gap ?? width + 10];
  }

  /// Steps from the position where the line starts.
  static List<double> _shifted(DashPattern pattern) {
    // With round caps, dashes without length become dots.
    final steps = [
      for (final (i, step) in pattern.steps.indexed)
        i.isEven ? math.max(step, 0.01) : step,
    ];
    var skip = pattern.offset % steps.reduce((a, b) => a + b);
    if (skip == 0) return steps;
    var at = 0;
    while (skip >= steps[at]) {
      skip -= steps[at];
      at = (at + 1) % steps.length;
    }
    // The step that was cut is there once more at the end, with its beginning.
    // A zero keeps dash and gap alternating and draws nothing.
    return [
      if (at.isOdd) 0,
      steps[at] - skip,
      ...steps.skip(at + 1),
      ...steps.take(at),
      skip,
      if (at.isEven) 0,
    ];
  }
}

class ShadowSpec {
  const ShadowSpec({
    required this.inner,
    required this.offset,
    required this.blur,
    required this.spread,
    required this.color,
  });

  static ShadowSpec? parse(Json json) {
    if (json['hidden'] == true) return null;
    final c = asJson(json['color']);
    final color = parseHexColor(c?['color'], doubleOr(c?['opacity'], 1));
    if (color == null) return null;
    return ShadowSpec(
      inner: json['style'] == 'inner-shadow',
      offset: Offset(
        doubleOr(json['offsetX'], 0),
        doubleOr(json['offsetY'], 0),
      ),
      blur: doubleOr(json['blur'], 0),
      spread: doubleOr(json['spread'], 0),
      color: color,
    );
  }

  final bool inner;
  final Offset offset;
  final double blur;
  final double spread;
  final Color color;

  /// Penpot sets `stdDeviation = blur / 2`.
  double get sigma => blur / 2;

  double get reach => offset.distance + blur * 1.5 + spread.abs();
}
