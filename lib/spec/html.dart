import '../model/document.dart';
import '../model/shape.dart';
import 'css.dart';
import 'css_values.dart';
import 'svg_export.dart';

/// HTML for the rules from [CssWriter], after `code_gen/markup_html.cljs` from
/// Penpot. What CSS cannot do is in it as SVG.
String htmlOf(
  PenpotPage page,
  List<Shape> roots, {
  required String Function(String mediaId) imageUrl,
}) {
  final css = CssWriter(page, imageUrl: imageUrl, roots: roots);
  final out = StringBuffer();
  // Otherwise a line break in the text would take the indentation of the code
  // along.
  String escape(String text) => text
      .replaceAll('&', '&amp;')
      .replaceAll('<', '&lt;')
      .replaceAll('>', '&gt;')
      .replaceAll('\n', '<br>');

  /// In one line, because white space between the paragraphs would be visible.
  String text(Shape shape) {
    final line = StringBuffer();
    final classes = css.classesIn(shape);
    var inList = false;
    for (final (index, paragraph) in shape.text.paragraphs.indexed) {
      if (paragraph.isListItem != inList) {
        inList = paragraph.isListItem;
        line.write(inList ? '<ul>' : '</ul>');
      }
      final spans = [
        for (final (i, span) in paragraph.spans.indexed)
          classes.contains('t$index-$i')
              ? '<span class="t$index-$i">${escape(span.text)}</span>'
              : escape(span.text),
      ].join();
      final tag = inList ? 'li' : 'p';
      final name = 'p${index + 1}';
      line
        ..write('<$tag${classes.contains(name) ? ' class="$name"' : ''}>')
        // Otherwise an empty paragraph would have no height.
        ..write(spans.isEmpty ? '<br>' : spans)
        ..write('</$tag>');
    }
    return '$line${inList ? '</ul>' : ''}';
  }

  void element(Shape shape, String indent) {
    if (shape.hidden) return;
    final name = CssWriter.selectorOf(shape);
    final wrapped = css.hasWrapper(shape);
    out.writeln(
      '$indent<!-- ${shape.name.replaceAll(RegExp(r'-{2,}|[<>\n]'), ' ')} -->',
    );
    if (wrapped) out.writeln('$indent<div class="$name-wrapper">');
    final own = wrapped ? '$indent  ' : indent;
    final inner = '$own  ';
    if (CssWriter.needsSvg(shape)) {
      final svg =
          SvgExport(
            page,
            imageUrl: imageUrl,
            isInline: true,
            idPrefix: '${name.substring(name.length - 6)}-',
          ).write([
            shape.opacity < 1 ? shape.patched({'opacity': 1}) : shape,
          ]);
      out
        ..writeln('$own<div class="$name">')
        ..writeln(svg.split('\n').map((line) => '$inner$line').join('\n'))
        ..writeln('$own</div>');
    } else if (shape.type == ShapeType.text) {
      out.writeln('$own<div class="$name">${text(shape)}</div>');
    } else if (shape.children.isEmpty) {
      out.writeln('$own<div class="$name"></div>');
    } else {
      out.writeln('$own<div class="$name">');
      // In a layout the first child comes first, otherwise it is at the bottom.
      for (final id
          in shape.hasLayout ? shape.children.reversed : shape.children) {
        if (page[id] case final child?) element(child, inner);
      }
      out.writeln('$own</div>');
    }
    if (wrapped) out.writeln('$indent</div>');
  }

  for (final shape in roots) {
    element(shape, '');
  }
  return '$out'.trimRight();
}

/// Complete page of CSS and HTML.
String htmlPage(
  PenpotPage page,
  List<Shape> roots, {
  required String Function(String mediaId) imageUrl,
  ColorFormat colors = ColorFormat.hex,
}) {
  String indented(String text) => text
      .split('\n')
      .map((line) => line.isEmpty ? line : '      $line')
      .join('\n');
  return '''
<!DOCTYPE html>
<html>
  <head>
    <meta charset="utf-8">
    <meta name="viewport" content="width=device-width, initial-scale=1">
    <title>${roots.first.name.replaceAll('&', '&amp;').replaceAll('<', '&lt;')}</title>
    <style>
${indented(CssWriter.sheet(page, roots, imageUrl: imageUrl, colors: colors))}
    </style>
  </head>
  <body>
${indented(htmlOf(page, roots, imageUrl: imageUrl))}
  </body>
</html>
''';
}
