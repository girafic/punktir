import '../format/json_utils.dart';
import 'paint_source.dart';

class TextSpanData {
  const TextSpanData({
    required this.text,
    required this.raw,
    required this.fontId,
    required this.fontFamily,
    required this.fontSize,
    required this.fontWeight,
    required this.italic,
    required this.letterSpacing,
    required this.lineHeight,
    required this.decoration,
    required this.fills,
  });

  /// With `textTransform` applied, this is what gets drawn.
  final String text;

  /// As it is in the file, this is what gets edited.
  final String raw;

  /// Starts with `gfont-` for Google fonts.
  final String fontId;
  final String fontFamily;
  final double fontSize;
  final int fontWeight;
  final bool italic;
  final double letterSpacing;
  final double lineHeight;
  final String decoration;
  final List<PaintSource> fills;
}

class TextParagraph {
  const TextParagraph({
    required this.align,
    required this.rtl,
    required this.spans,
    this.isListItem = false,
  });

  /// Text of all spans.
  String get text => spans.map((span) => span.text).join();

  final String align;
  final bool rtl;

  /// With a dot in front of it.
  final bool isListItem;
  final List<TextSpanData> spans;
}

/// Text tree of a shape: `root → paragraph-set → paragraph → text node`.
class TextContent {
  const TextContent({required this.verticalAlign, required this.paragraphs});

  factory TextContent.parse(Object? source) {
    final root = asJson(source);
    if (root == null) {
      return const TextContent(verticalAlign: 'top', paragraphs: []);
    }
    final paragraphs = <TextParagraph>[];
    for (final set in asJsonList(root['children'])) {
      for (final p in asJsonList(set['children'])) {
        paragraphs.add(
          TextParagraph(
            align: _string(p['textAlign'], 'left'),
            rtl: _string(p['textDirection'] ?? p['direction'], 'ltr') == 'rtl',
            isListItem: p['listStyleType'] == 'disc',
            spans: [
              for (final leaf in asJsonList(p['children'])) _span(leaf, p),
            ],
          ),
        );
      }
    }
    return TextContent(
      verticalAlign: _string(root['verticalAlign'], 'top'),
      paragraphs: paragraphs,
    );
  }

  final String verticalAlign;
  final List<TextParagraph> paragraphs;

  double get maxFontSize {
    var size = 14.0;
    for (final p in paragraphs) {
      for (final s in p.spans) {
        if (s.fontSize > size) size = s.fontSize;
      }
    }
    return size;
  }

  static String _string(Object? value, String fallback) =>
      value is String && value.isNotEmpty ? value : fallback;

  static TextSpanData _span(Json leaf, Json paragraph) {
    Object? attr(String key) {
      final value = leaf[key];
      return value == null || value == '' ? paragraph[key] : value;
    }

    final raw = _string(leaf['text'], '');
    return TextSpanData(
      text: _transformCase(raw, _string(attr('textTransform'), 'none')),
      raw: raw,
      fontId: _string(attr('fontId'), 'sourcesanspro'),
      fontFamily: _string(attr('fontFamily'), 'sourcesanspro'),
      fontSize: doubleOr(attr('fontSize'), 14),
      fontWeight: doubleOr(attr('fontWeight'), 400).round(),
      italic: attr('fontStyle') == 'italic',
      letterSpacing: doubleOr(attr('letterSpacing'), 0),
      lineHeight: doubleOr(attr('lineHeight'), 1.2),
      decoration: _string(attr('textDecoration'), 'none'),
      fills: _fills(leaf, paragraph),
    );
  }

  static List<PaintSource> _fills(Json leaf, Json paragraph) {
    // Old files have a single color directly on the node.
    for (final node in [leaf, paragraph]) {
      final legacy = PaintSource.parse(node, 'fill');
      if (legacy != null) return [legacy];
      if (node['fills'] is List) {
        return [
          for (final fill in asJsonList(node['fills']))
            ?PaintSource.parse(fill, 'fill'),
        ];
      }
    }
    return [PaintSource(color: parseHexColor('#000000'))];
  }

  static String _transformCase(String text, String transform) =>
      switch (transform) {
        'uppercase' => text.toUpperCase(),
        'lowercase' => text.toLowerCase(),
        'capitalize' => text.replaceAllMapped(
          RegExp(r'(^|\s)(\S)'),
          (m) => '${m[1]}${m[2]!.toUpperCase()}',
        ),
        _ => text,
      };
}
