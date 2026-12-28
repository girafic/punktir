import 'dart:math' as math;
import 'dart:ui';

import 'package:flutter/painting.dart' as painting show TextStyle;

import '../model/paint_source.dart';
import '../model/shape.dart';
import '../model/text_content.dart';
import 'text_style.dart';

/// Bullet in front of a list entry, relative to `selrect`.
class ListMarker {
  const ListMarker(this.center, this.radius, this.paint, this.fill);

  final Offset center;
  final double radius;
  final Paint paint;

  /// Fill behind [paint].
  final PaintSource? fill;

  Rect get rect => Rect.fromCircle(center: center, radius: radius);
}

/// Character with its left edge and whether it runs from right to left.
///
/// A letter and its accent only have a place together. [first] is where such a
/// group starts in the paragraph.
typedef TextSign = ({int rune, int first, double left, bool rtl});

/// Piece of a line with a uniform style, relative to `selrect`.
class TextFragment {
  const TextFragment(
    this.text,
    this.span, {
    required this.source,
    required this.start,
    required this.left,
    required this.right,
    required this.baseline,
    required this.lineBaseline,
    required this.rtl,
    required ({int first, TextBox? box}) Function(int at) placeOf,
  }) : _placeOf = placeOf;

  final String text;
  final TextSpanData span;

  /// Paragraph that it is part of, from its character [start] on.
  final TextParagraph source;
  final int start;
  final double left;
  final double right;
  final double baseline;

  /// Underline and strikethrough follow this. Skia moves the characters
  /// themselves to a whole distance from the top edge of the line.
  final double lineBaseline;
  final bool rtl;

  /// Area of the character at a position in [source], along with everything
  /// that belongs to it, and where that starts.
  final ({int first, TextBox? box}) Function(int at) _placeOf;

  /// Every letter with what belongs to it, for example an accent, and its left
  /// edge.
  List<({String text, double left})> get letters {
    final signs = this.signs;
    return [
      for (final (i, sign) in signs.indexed)
        if (i == 0 || sign.first != signs[i - 1].first)
          (
            text: String.fromCharCodes([
              for (final part in signs.skip(i))
                if (part.first == sign.first) part.rune,
            ]),
            left: sign.left,
          ),
    ];
  }

  /// Area of the characters from [from] to before [to] in [source].
  Rect? areaOf(int from, int to) {
    Rect? all;
    for (var at = from; at < to; at++) {
      final box = _placeOf(at).box?.toRect();
      if (box != null) all = all?.expandToInclude(box) ?? box;
    }
    return all;
  }

  List<TextSign> get signs {
    final signs = <TextSign>[];
    var at = start;
    for (final rune in text.runes) {
      final (:first, :box) = _placeOf(at);
      signs.add((
        rune: rune,
        first: first,
        left: box?.left ?? signs.lastOrNull?.left ?? left,
        rtl: box == null ? rtl : box.direction == TextDirection.rtl,
      ));
      at += rune > 0xFFFF ? 2 : 1;
    }
    return signs;
  }
}

/// Text of a shape with its wrapping done, positions relative to `selrect`.
class TextLayout {
  TextLayout._(this._sources, this._lines, this.markers);

  /// [stroke] only draws the stroke, [solid] the outline, otherwise [fillIndex]
  /// applies per span.
  factory TextLayout.build(
    Shape shape, {
    int fillIndex = 0,
    Paint? stroke,
    bool solid = false,
  }) {
    final box = shape.selrect;
    painting.TextStyle styled(TextSpanData span) => spanStyle(
      span,
      box,
      fillIndex: fillIndex,
      stroke: stroke,
      solid: solid,
    );
    final paragraphs = <(Paragraph, String)>[
      for (final p in shape.text.paragraphs)
        (_paragraph(p, (span) => styled(span).getTextStyle()), p.align),
    ];

    // `auto-width` never wraps. Our metrics deviate slightly from Chromium, so
    // our own width counts here and not the one from the file.
    var width = box.width;
    if (shape.json['growType'] == 'auto-width') {
      for (final (paragraph, _) in paragraphs) {
        paragraph.layout(const ParagraphConstraints(width: double.infinity));
        width = math.max(width, paragraph.maxIntrinsicWidth.ceilToDouble() + 1);
      }
    }

    var height = 0.0;
    final overflowing = <Paragraph>{};
    for (final (paragraph, _) in paragraphs) {
      if (_wrap(paragraph, width) > width) overflowing.add(paragraph);
      height += paragraph.height;
    }

    var y = switch (shape.text.verticalAlign) {
      'center' => (box.height - height) / 2,
      'bottom' => box.height - height,
      _ => 0.0,
    };
    final lines = <(Paragraph, Offset)>[];
    final markers = <ListMarker>[];
    for (final (index, (paragraph, align)) in paragraphs.indexed) {
      final x = switch (align) {
        _ when overflowing.contains(paragraph) => 0.0,
        'center' => (box.width - width) / 2,
        'right' || 'end' => box.width - width,
        _ => 0.0,
      };
      lines.add((paragraph, Offset(x, y)));
      final marker = _marker(
        shape.text.paragraphs[index],
        paragraph,
        box,
        y,
        fillIndex: fillIndex,
        styled: styled,
        previous: markers.lastOrNull,
      );
      if (marker != null) markers.add(marker);
      y += paragraph.height;
    }
    return TextLayout._(shape.text.paragraphs, lines, markers);
  }

  final List<TextParagraph> _sources;
  final List<(Paragraph, Offset)> _lines;
  final List<ListMarker> markers;

  /// Distance of the first baseline from the top edge of the box.
  double get baseline =>
      _lines.first.$2.dy + _lines.first.$1.alphabeticBaseline;

  /// Area of all lines. Text that is too long sticks out of the box.
  Rect get extent {
    Rect? all;
    for (final (paragraph, origin) in _lines) {
      for (final line in paragraph.computeLineMetrics()) {
        final rect = Rect.fromLTRB(
          line.left,
          line.baseline - line.ascent,
          line.left + line.width,
          line.baseline + line.descent,
        ).shift(origin);
        all = all?.expandToInclude(rect) ?? rect;
      }
    }
    return all ?? Rect.zero;
  }

  /// All visible pieces, line by line.
  late final List<TextFragment> fragments = _split().toList();

  Iterable<TextFragment> _split() sync* {
    for (final (index, (paragraph, origin)) in _lines.indexed) {
      final source = _sources[index];
      final text = source.text;
      var start = 0;
      for (final line in paragraph.computeLineMetrics()) {
        if (start >= text.length) break;
        final range = paragraph.getLineBoundary(TextPosition(offset: start));
        final end = math.max(start + 1, math.min(range.end, text.length));
        // White space at the end of a line does not count.
        final visible = start + text.substring(start, end).trimRight().length;
        var from = 0;
        for (final span in source.spans) {
          final to = from + span.text.length;
          final a = math.max(from, start);
          final b = math.min(to, visible);
          from = to;
          if (a >= b) continue;
          // In justified text, only the words themselves are connected.
          final pieces = source.align == 'justify'
              ? RegExp(r'\S+')
                    .allMatches(text.substring(a, b))
                    .map((m) => (a + m.start, a + m.end))
              : [(a, b)];
          for (final (first, last) in pieces) {
            final boxes = paragraph.getBoxesForRange(first, last);
            if (boxes.isEmpty) continue;
            yield TextFragment(
              text.substring(first, last),
              span,
              source: source,
              start: first,
              left: origin.dx + boxes.map((box) => box.left).reduce(math.min),
              right: origin.dx + boxes.map((box) => box.right).reduce(math.max),
              baseline: origin.dy + _baselineOf(line),
              lineBaseline: origin.dy + line.baseline,
              rtl: source.rtl,
              placeOf: (at) {
                // Skia knows no area for a part of such a group.
                final range = paragraph
                    .getGlyphInfoAt(at)
                    ?.graphemeClusterCodeUnitRange;
                final begin = range?.start ?? at;
                final box = paragraph
                    .getBoxesForRange(begin, range?.end ?? at + 1)
                    .firstOrNull;
                return (
                  first: begin,
                  box: box == null
                      ? null
                      : TextBox.fromLTRBD(
                          origin.dx + box.left,
                          origin.dy + box.top,
                          origin.dx + box.right,
                          origin.dy + box.bottom,
                          box.direction,
                        ),
                );
              },
            );
          }
        }
        start = end;
        if (start < text.length && text[start] == '\n') start++;
      }
    }
  }

  /// Baseline on which the characters really stand, rounded the way
  /// `buildTextBlob` in Skia does it.
  static double _baselineOf(LineMetrics line) =>
      line.baseline +
      line.descent -
      line.height +
      (line.ascent + 0.5).floorToDouble();

  /// Bullets of [shape], without the wrapping if it is not a list.
  static List<ListMarker> markersOf(Shape shape) =>
      shape.text.paragraphs.any((p) => p.isListItem)
      ? TextLayout.build(shape).markers
      : const [];

  /// Sizes from `list_marker` in Penpot's `render-wasm/src/render/text.rs`.
  static ListMarker? _marker(
    TextParagraph source,
    Paragraph paragraph,
    Rect box,
    double y, {
    required int fillIndex,
    required painting.TextStyle Function(TextSpanData span) styled,
    required ListMarker? previous,
  }) {
    final line = paragraph.getLineMetricsAt(0);
    final span = source.spans.firstOrNull;
    if (!source.isListItem || line == null || span == null) return null;
    // An empty entry takes the color of the entry above it.
    final isEmpty = source.spans.every((s) => s.text.isEmpty);
    final paint = isEmpty ? previous?.paint : styled(span).foreground;
    final fill = isEmpty
        ? previous?.fill
        : span.fills.elementAtOrNull(fillIndex);
    if (paint == null) return null;
    final radius = math.max(1.5, span.fontSize * 0.16);
    final gap = radius + span.fontSize * 0.33;
    return ListMarker(
      Offset(
        source.rtl ? box.width + gap : -gap,
        y + line.baseline - span.fontSize * 0.32,
      ),
      radius,
      paint,
      fill,
    );
  }

  /// Our metrics deviate slightly from Chromium. Without this allowance, a word
  /// that just about fits in Penpot would drop into the next line.
  static const _slack = 0.25;

  /// Wraps like the browser: only between words. If a word is wider than the
  /// box, it sticks out on the right instead of being broken in the middle.
  static double _wrap(Paragraph paragraph, double width) {
    // First measure without a limit: after a break inside a word, Skia reports
    // its parts and no longer the whole word.
    paragraph.layout(const ParagraphConstraints(width: double.infinity));
    final longestWord = paragraph.minIntrinsicWidth;
    final fits = longestWord <= width + _slack;
    final target = fits ? width : longestWord.ceilToDouble() + 1;
    paragraph.layout(ParagraphConstraints(width: target + _slack));
    return target;
  }

  /// Space needed by the text. With `auto-width` the longest line counts,
  /// otherwise the wrapping in the existing width.
  static Size measure(Shape shape) {
    final paragraphs = [
      for (final p in shape.text.paragraphs)
        _paragraph(p, (span) => spanStyle(span, shape.selrect).getTextStyle()),
    ];
    final autoWidth = shape.json['growType'] == 'auto-width';
    var width = shape.selrect.width;
    if (autoWidth) {
      width = 1;
      for (final paragraph in paragraphs) {
        paragraph.layout(const ParagraphConstraints(width: double.infinity));
        width = math.max(width, paragraph.maxIntrinsicWidth.ceilToDouble());
      }
    }
    var height = 0.0;
    for (final paragraph in paragraphs) {
      // One unit of room, otherwise the longest line wraps because of rounding.
      _wrap(paragraph, autoWidth ? width + 1 : width);
      height += paragraph.height;
    }
    return Size(width, math.max(1, height.ceilToDouble()));
  }

  void draw(Canvas canvas, Offset origin) {
    for (final (paragraph, offset) in _lines) {
      canvas.drawParagraph(paragraph, origin + offset);
    }
    drawMarkers(canvas, origin);
  }

  void drawMarkers(Canvas canvas, Offset origin) {
    for (final marker in markers) {
      canvas.drawCircle(origin + marker.center, marker.radius, marker.paint);
    }
  }

  static Paragraph _paragraph(
    TextParagraph source,
    TextStyle Function(TextSpanData span) styled,
  ) {
    final builder = ParagraphBuilder(
      ParagraphStyle(
        textAlign: alignOf(source),
        textDirection: source.rtl ? TextDirection.rtl : TextDirection.ltr,
      ),
    );
    for (final span in source.spans) {
      builder.pushStyle(styled(span));
      // Empty paragraphs need a character, otherwise their line height is
      // missing.
      builder.addText(
        span.text.isEmpty && source.spans.length == 1 ? '\u200B' : span.text,
      );
      builder.pop();
    }
    return builder.build();
  }
}
