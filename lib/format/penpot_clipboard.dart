import 'dart:convert';
import 'dart:typed_data';

import '../editor/components.dart';
import '../editor/shape_props.dart';
import '../l10n/l10n.dart';
import '../model/document.dart';
import '../model/path_data.dart';
import '../model/shape.dart';
import 'document_edit.dart';
import 'html_text.dart';
import 'json_utils.dart';
import 'penpot_package.dart';
import 'transit.dart';

/// Whether [text] is something that Penpot in the browser put on the clipboard.
bool isPenpotClipboard(String text) =>
    text.startsWith('{"~:') && text.contains('"~:type":"~:copied-');

/// Whether it is properties of a shape and not shapes.
bool isPenpotProps(String text) =>
    isPenpotClipboard(text) && text.contains('"~:type":"~:copied-props"');

/// Whether it is points of a path.
bool isPenpotNodes(String text) =>
    isPenpotClipboard(text) &&
    text.contains('"~:type":"~:copied-path-content"');

/// Points of a path copied in Penpot.
PathData readPenpotNodes(String text) => PathData.parse(_read(text)['content']);

/// Shapes copied in Penpot as a small file with one page that only holds them.
/// `ids` are the topmost ones from back to front.
///
/// Throws a [PenpotFormatException] if nothing can be done with it.
({PenpotDocument document, PenpotPage page, Set<String> ids})
readPenpotClipboard(String text) {
  final data = _read(text);
  if (data['type'] != 'copied-shapes') {
    throw PenpotFormatException(
      tr('There are no layers in the clipboard from Penpot.'),
    );
  }
  final fileId = '${data['fileId']}';
  final objects = {
    for (final MapEntry(key: id, :value)
        in (asJson(data['objects']) ?? const {}).entries)
      if (asJson(value) case final json?)
        id: {...json, 'id': id}..remove('positionData'),
  };
  final ids = {
    for (final id in asStringList(data['selected']))
      if (objects.containsKey(id)) id,
  };
  if (ids.isEmpty) {
    throw PenpotFormatException(
      tr('There are no layers in the clipboard from Penpot.'),
    );
  }
  final blank = blankPage(
    fileId: fileId,
    id: 'clipboard',
    name: tr('Clipboard'),
    index: 0,
  );
  final page = PenpotPage(
    fileId: fileId,
    meta: blank.meta,
    objects: {
      kRootId: blank.root.patched({'shapes': ids.toList()}),
      for (final MapEntry(key: id, value: json) in objects.entries)
        id: Shape(
          ids.contains(id)
              ? {...json, 'parentId': kRootId, 'frameId': kRootId}
              : json,
        ),
    },
  );

  final (:entries, :media) = _images(data);
  // In Penpot, properties of variants are only on the component.
  final properties = asJson(data['variantProperties']) ?? const {};
  for (final shape in page.objects.values) {
    final id = '${shape.json['componentId']}';
    final list = asJsonList(properties[id]);
    if (!shape.isMainComponent || list.isEmpty) continue;
    final name = splitComponentName(shape.name);
    entries[componentPath(fileId, id)] = utf8.encode(
      jsonEncode({
        'id': id,
        'name': name.name,
        'path': name.path,
        'variantProperties': list,
      }),
    );
  }
  return (
    document: PenpotDocument(
      name: tr('Clipboard'),
      pages: [page],
      entries: entries,
      mediaToObject: media,
    ),
    page: page,
    ids: ids,
  );
}

/// Properties copied in Penpot on a shape in a small file.
({PenpotDocument document, PenpotPage page, String id}) readPenpotProps(
  String text,
) {
  final data = _read(text);
  final props = asJson(data['props']);
  if (props == null || props.isEmpty) {
    throw PenpotFormatException(
      tr('There are no properties in the clipboard from Penpot.'),
    );
  }
  const id = 'properties';
  final blank = blankPage(
    fileId: 'clipboard',
    id: 'clipboard',
    name: tr('Clipboard'),
    index: 0,
  );
  final page = PenpotPage(
    fileId: blank.fileId,
    meta: blank.meta,
    objects: {
      kRootId: blank.root.patched({
        'shapes': [id],
      }),
      id: carrierOf(props, id),
    },
  );
  final (:entries, :media) = _images(data);
  return (
    document: PenpotDocument(
      name: tr('Clipboard'),
      pages: [page],
      entries: entries,
      mediaToObject: media,
    ),
    page: page,
    id: id,
  );
}

/// Text with its styles, and where it comes from.
typedef PenpotText = ({Json content, String fileId, String? teamId});

/// Text copied inside a text, in Penpot or here. It is hidden in [html]. `null`
/// if there is none.
PenpotText? readPenpotText(String html) {
  if (html.length >= maxClipboardHtml) return null;
  final hidden = _hidden.firstMatch(html)?[1];
  if (hidden == null) return null;
  try {
    final json = jsonDecode(utf8.decode(base64Decode(hidden)));
    final data = asJson(
      // Penpot uses the short notation here.
      transitValue(json is List ? expandTransit(jsonEncode(json)) : json),
    )!;
    final content = asJson(data['content'])!;
    if (data['type'] != 'copied-text' || !_isText(content)) return null;
    return (
      content: content,
      fileId: data['fileId'] as String,
      teamId: data['teamId'] as String?,
    );
  } on Object {
    // Any program can write there.
    return null;
  }
}

final RegExp _hidden = RegExp('data-penpot-text="([A-Za-z0-9+/=]*)"');

/// Whether [content] is a text tree with at least one paragraph.
bool _isText(Json content) {
  final sets = asJsonList(content['children']);
  final paragraphs = [for (final set in sets) ...asJsonList(set['children'])];
  return content['type'] == 'root' &&
      paragraphs.isNotEmpty &&
      paragraphs.every(
        (paragraph) => asJsonList(paragraph['children']).every(
          (leaf) => switch (leaf['text']) {
            final String text => !text.contains('\n'),
            _ => false,
          },
        ),
      );
}

Json _read(String text) {
  try {
    return asJson(
      readTransit(
        text,
        onTagged: (tag, value) =>
            value is Uint8List ? pathFromBytes(value) : value,
      ),
    )!;
  } on Object {
    throw PenpotFormatException(
      tr('The clipboard from Penpot cannot be read.'),
    );
  }
}

/// Images copied along as entries of a file.
({Map<String, Uint8List> entries, Map<String, String> media}) _images(
  Json data,
) {
  final entries = <String, Uint8List>{};
  final media = <String, String>{};
  for (final image in asJsonList(data['images'])) {
    final id = '${image['id']}';
    final source = image['data'];
    if (source is! String || !source.startsWith('data:')) continue;
    try {
      entries['objects/$id'] = UriData.parse(source).contentAsBytes();
      media[id] = 'objects/$id';
    } on FormatException {
      // Without the image, the fill shows a placeholder.
      continue;
    }
  }
  return (entries: entries, media: media);
}
