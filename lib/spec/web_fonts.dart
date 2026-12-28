import '../model/document.dart';
import '../model/shape.dart';

/// Font family for CSS and SVG, with a fallback for computers without it.
/// Penpot's own font has a different name everywhere else.
String cssFontFamily(String fontId, String family) => fontId == 'sourcesanspro'
    ? '"Source Sans 3", "Source Sans Pro", sans-serif'
    : family.contains(RegExp('[^A-Za-z-]'))
    ? '"${family.replaceAll('"', '')}", sans-serif'
    : '$family, sans-serif';

/// Address at which Google serves the fonts of [shapes], with exactly the
/// styles that occur. `null` if none is from there.
String? googleFontsUrl(Iterable<Shape> shapes) {
  final families = <String, Set<(int italic, int weight)>>{};
  for (final shape in shapes) {
    for (final paragraph in shape.text.paragraphs) {
      for (final span in paragraph.spans) {
        final name = span.fontId == 'sourcesanspro'
            ? 'Source Sans 3'
            : span.fontId.startsWith('gfont-')
            ? span.fontFamily
            : null;
        if (name == null) continue;
        (families[name] ??= {}).add((span.italic ? 1 : 0, span.fontWeight));
      }
    }
  }
  return families.isEmpty ? null : googleFontsCss(families);
}

/// The same for families and their styles that have already been put together.
String googleFontsCss(Map<String, Set<(int italic, int weight)>> families) {
  final parts = [
    for (final MapEntry(key: name, value: cuts) in families.entries)
      'family=${Uri.encodeQueryComponent(name)}:${_axes(cuts)}',
  ];
  return 'https://fonts.googleapis.com/css2?${parts.join('&')}&display=swap';
}

/// Google wants the styles sorted, otherwise nothing comes back.
String _axes(Set<(int, int)> cuts) {
  final sorted = cuts.toList()
    ..sort((a, b) => a.$1 != b.$1 ? a.$1 - b.$1 : a.$2 - b.$2);
  return sorted.any((cut) => cut.$1 == 1)
      ? 'ital,wght@${sorted.map((cut) => '${cut.$1},${cut.$2}').join(';')}'
      : 'wght@${sorted.map((cut) => cut.$2).join(';')}';
}

/// [shapes] and everything visible in them, from back to front.
Iterable<Shape> visibleIn(PenpotPage page, Iterable<Shape> shapes) sync* {
  for (final shape in shapes) {
    if (shape.hidden) continue;
    yield shape;
    yield* visibleIn(page, shape.children.map((id) => page[id]).nonNulls);
  }
}
