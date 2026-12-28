import 'package:flutter/painting.dart';

import '../model/paint_source.dart';
import '../model/text_content.dart';
import 'font_files.dart';
import 'font_requests.dart';
import 'paints.dart';

/// Colors and gradients on top of each other as one, because the text editor
/// can only draw every character once. If two gradients lie on top of each
/// other, the middle of the lower one counts.
PaintSource? blendedFill(TextSpanData span) {
  if (span.fills.length < 2) return span.fills.firstOrNull;
  var below = const Color(0x00000000);
  GradientSpec? gradient;
  for (final fill in span.fills.reversed) {
    if (fill.color case final top?) {
      below = Color.alphaBlend(top, below);
      gradient = gradient?.mapped((color) => Color.alphaBlend(top, color));
    } else if (fill.gradient case final top?) {
      if (gradient != null) {
        below = gradient.colors[gradient.colors.length ~/ 2];
      }
      gradient = top.mapped((color) => Color.alphaBlend(color, below));
    }
  }
  return gradient == null
      ? PaintSource(color: below, opacity: below.a)
      : PaintSource(gradient: gradient, opacity: 1);
}

/// Style of a span. Canvas and text editor use the same function, otherwise the
/// text jumps when switching to edit mode.
///
/// [fillIndex] chooses the fill, [stroke] replaces it with a stroke. With
/// [blended], [blendedFill] applies. [solid] shows the outline: everything
/// visible in opaque black.
TextStyle spanStyle(
  TextSpanData span,
  Rect box, {
  int fillIndex = 0,
  Paint? stroke,
  bool blended = false,
  bool solid = false,
}) {
  FontRequests.wantSpan(span);
  final fill = blended
      ? blendedFill(span)
      : span.fills.elementAtOrNull(fillIndex);
  final foreground =
      stroke ??
      (solid
          ? (Paint()
              ..color = span.fills.any((fill) => fill.opacity > 0)
                  ? const Color(0xFF000000)
                  : const Color(0x00000000))
          : fill == null
          ? (Paint()..color = const Color(0x00000000))
          : fillPaint(fill, box));
  return TextStyle(
    foreground: foreground,
    // Skia does not derive the color of the line from `foreground`.
    decorationColor:
        stroke?.color ??
        (solid
            ? foreground.color
            : fill?.color ?? fill?.gradient?.colors.firstOrNull),
    fontFamily: span.fontFamily,
    fontFamilyFallback: FontFiles.fallbackFor(span),
    fontSize: span.fontSize,
    fontWeight: _weight(span.fontWeight),
    fontStyle: span.italic ? FontStyle.italic : FontStyle.normal,
    letterSpacing: span.letterSpacing,
    height: span.lineHeight > 0 ? span.lineHeight : null,
    // CSS distributes the leading evenly above and below the line.
    leadingDistribution: TextLeadingDistribution.even,
    decoration: switch (span.decoration) {
      'underline' => TextDecoration.underline,
      'line-through' => TextDecoration.lineThrough,
      _ => TextDecoration.none,
    },
  );
}

TextAlign alignOf(TextParagraph paragraph) => switch (paragraph.align) {
  'center' => TextAlign.center,
  'right' => TextAlign.right,
  'justify' => TextAlign.justify,
  'end' => TextAlign.end,
  'start' => TextAlign.start,
  _ => TextAlign.left,
};

FontWeight _weight(int value) => switch (value) {
  <= 100 => FontWeight.w100,
  <= 200 => FontWeight.w200,
  <= 300 => FontWeight.w300,
  <= 400 => FontWeight.w400,
  <= 500 => FontWeight.w500,
  <= 600 => FontWeight.w600,
  <= 700 => FontWeight.w700,
  <= 800 => FontWeight.w800,
  _ => FontWeight.w900,
};
