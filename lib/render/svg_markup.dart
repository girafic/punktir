import 'dart:ui';

import '../format/json_utils.dart';
import '../format/svg_nodes.dart';
import '../model/document.dart';
import '../model/shape.dart';

/// SVG text of a shape of the type `svg-raw` and the size it has with it.
/// `null` if there is nothing to see.
///
/// The size follows the `viewBox`. This way the text stays the same when
/// resizing, and nothing has to be read again.
///
/// Such shapes come from older imports. Penpot keeps the SVG node in them with
/// name, attributes and content and draws it unchanged.
({String xml, String inner, Rect box, bool clips})? svgMarkup(
  PenpotPage page,
  Shape shape,
) {
  final node = asJson(shape.json['content']);
  final tag = node?['tag'];
  if (node == null || tag is! String || isInvisibleSvg(tag)) return null;
  final body = StringBuffer();
  final Rect box;
  if (tag == 'svg') {
    box = _viewBox(svgNodeAttrs(node)) ?? Offset.zero & shape.selrect.size;
    _children(page, shape, node, body);
  } else {
    final view = asJson(shape.json['svgViewbox']);
    box = view == null
        ? shape.selrect
        : Rect.fromLTWH(
            doubleOr(view['x'], 0),
            doubleOr(view['y'], 0),
            doubleOr(view['width'], 0),
            doubleOr(view['height'], 0),
          );
    _element(page, shape, node, body);
  }
  if (box.isEmpty || body.isEmpty) return null;
  final defs = StringBuffer();
  for (final MapEntry(:key, :value)
      in (asJson(shape.json['svgDefs']) ?? const {}).entries) {
    final def = asJson(value);
    if (def != null) writeSvgNode({...def, 'id': key}, defs);
  }
  final Rect(:left, :top, :width, :height) = box;
  final inner = '${defs.isEmpty ? '' : '<defs>$defs</defs>'}$body';
  return (
    xml:
        '<svg xmlns="http://www.w3.org/2000/svg" '
        'xmlns:xlink="http://www.w3.org/1999/xlink" '
        'width="$width" height="$height" viewBox="$left $top $width $height">'
        '$inner</svg>',
    inner: inner,
    box: box,
    clips: tag == 'svg',
  );
}

Rect? _viewBox(Map<String, String> attrs) {
  final parts = [
    for (final part in (attrs['viewBox'] ?? '').split(RegExp(r'[\s,]+')))
      ?double.tryParse(part),
  ];
  if (parts case [final x, final y, final width, final height]) {
    return Rect.fromLTWH(x, y, width, height);
  }
  final width = double.tryParse(attrs['width'] ?? '');
  final height = double.tryParse(attrs['height'] ?? '');
  return width == null || height == null
      ? null
      : Rect.fromLTWH(0, 0, width, height);
}

/// A shape with its own fills and strokes that were changed in Penpot shows
/// these instead of the attributes from the file.
void _element(PenpotPage page, Shape shape, Json node, StringBuffer out) {
  final attrs = {
    ...svgNodeAttrs(node),
    ...svgNodeAttrs({'attrs': shape.json['svgAttrs']}),
  }..remove('viewBox');
  if (shape.fills.firstOrNull?.color case final color?) {
    attrs['fill'] = _hex(color);
    attrs['fill-opacity'] = '${color.a}';
  }
  if (shape.strokes.firstOrNull case final stroke?
      when stroke.source.color != null) {
    attrs['stroke'] = _hex(stroke.source.color!);
    attrs['stroke-width'] = '${stroke.width}';
  }
  final body = StringBuffer();
  _children(page, shape, node, body);
  writeSvgTag('${node['tag']}', attrs, '$body', out);
}

/// Children are shapes of their own. If they are missing, the content is still
/// on the node.
void _children(PenpotPage page, Shape shape, Json node, StringBuffer out) {
  if (shape.children.isEmpty) return writeSvgContent(node, out);
  for (final id in shape.children) {
    final child = page[id];
    if (child == null || child.hidden) continue;
    final content = child.json['content'];
    if (content is String) {
      out.write(escapeSvg(content));
    } else if (asJson(content) case final inner?) {
      final tag = inner['tag'];
      if (tag is String && !isInvisibleSvg(tag)) {
        _element(page, child, inner, out);
      } else if (tag == 'defs') {
        writeSvgNode(inner, out);
      }
    }
  }
}

String _hex(Color color) =>
    '#${(color.toARGB32() & 0xFFFFFF).toRadixString(16).padLeft(6, '0')}';
