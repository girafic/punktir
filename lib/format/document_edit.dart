import 'dart:convert';
import 'dart:typed_data';

import '../l10n/l10n.dart';
import '../model/document.dart';
import '../model/shape.dart';
import 'json_utils.dart';

/// Changes to the package itself that concern no page: new file, name and
/// images.

const JsonEncoder _encoder = JsonEncoder.withIndent('  ');

Uint8List _json(Json value) => utf8.encode(_encoder.convert(value));

/// Empty file with one page. [newId] provides IDs for both.
PenpotDocument blankDocument(String name, String Function() newId) {
  final fileId = newId();
  const features = [
    'fdata/path-data',
    'design-tokens/v1',
    'layout/grid',
    'components/v2',
    'fdata/shape-data-type',
  ];
  return PenpotDocument(
    name: name,
    pages: [
      blankPage(fileId: fileId, id: newId(), name: tr('Page 1'), index: 0),
    ],
    mediaToObject: const {},
    entries: {
      'manifest.json': _json({
        'type': 'penpot/export-files',
        'version': 1,
        'generatedBy': 'punktir',
        'files': [
          {'id': fileId, 'name': name, 'features': features},
        ],
        'relations': <Json>[],
      }),
      'files/$fileId.json': _json({
        'id': fileId,
        'name': name,
        'features': features,
        'revn': 1,
        'vern': 0,
        // State of the migrations in Penpot 2.4, the import catches up on newer
        // ones.
        'version': 67,
        'isShared': false,
        'options': {'componentsV2': true},
      }),
    },
  );
}

PenpotPage blankPage({
  required String fileId,
  required String id,
  required String name,
  required int index,
}) {
  final meta = {
    'id': id,
    'name': name,
    'index': index,
    'options': <String, dynamic>{},
  };
  const identity = {'a': 1.0, 'b': 0.0, 'c': 0.0, 'd': 1.0, 'e': 0.0, 'f': 0.0};
  final root = Shape({
    'id': kRootId,
    'type': 'frame',
    'name': 'Root Frame',
    'x': 0,
    'y': 0,
    'width': 0.01,
    'height': 0.01,
    'rotation': 0,
    'selrect': {
      'x': 0,
      'y': 0,
      'width': 0.01,
      'height': 0.01,
      'x1': 0,
      'y1': 0,
      'x2': 0.01,
      'y2': 0.01,
    },
    'points': [
      {'x': 0, 'y': 0},
      {'x': 0.01, 'y': 0},
      {'x': 0.01, 'y': 0.01},
      {'x': 0, 'y': 0.01},
    ],
    'transform': identity,
    'transformInverse': identity,
    'parentId': kRootId,
    'frameId': kRootId,
    'flipX': null,
    'flipY': null,
    'proportion': 1.0,
    'proportionLock': false,
    'hideFillOnExport': false,
    'strokes': <Json>[],
    'fills': [
      {'fillColor': '#FFFFFF', 'fillOpacity': 1},
    ],
    'shapes': <String>[],
  });
  return PenpotPage(
    fileId: fileId,
    meta: meta,
    objects: {kRootId: root},
  ).withChanges(meta: meta);
}

/// New name, in the directory of the package too.
PenpotDocument renamedDocument(PenpotDocument document, String name) {
  final fileId = document.mainFileId;
  final path = 'files/$fileId.json';
  Json read(String entry) => asJson(decodeJson(document.entries[entry]!))!;
  final manifest = read('manifest.json');
  return document.copyWith(
    name: name,
    entries: {
      ...document.entries,
      'manifest.json': _json({
        ...manifest,
        'files': [
          for (final file in asJsonList(manifest['files']))
            file['id'] == fileId ? {...file, 'name': name} : file,
        ],
      }),
      if (document.entries.containsKey(path))
        path: _json({...read(path), 'name': name}),
    },
  );
}

/// Sets the entry [path] in the package. If the file needs a [feature] for it
/// that is not recorded yet, it is added.
PenpotDocument withJsonEntry(
  PenpotDocument document,
  String path,
  Json value, {
  String? feature,
}) {
  final next = document.copyWith(
    entries: {...document.entries, path: _json(value)},
  );
  return feature == null
      ? next
      : withFeature(next, path.split('/')[1], feature);
}

/// Records that the file [fileId] uses a feature of Penpot.
PenpotDocument withFeature(
  PenpotDocument document,
  String fileId,
  String feature,
) {
  Json? added(Json? file) {
    final known = asStringList(file?['features']);
    return file == null || known.contains(feature)
        ? null
        : {
            ...file,
            'features': [...known, feature],
          };
  }

  Json? read(String entry) => switch (document.entries[entry]) {
    final bytes? => asJson(decodeJson(bytes)),
    null => null,
  };
  final path = 'files/$fileId.json';
  final file = added(read(path));
  final manifest = read('manifest.json');
  final listed = asJsonList(manifest?['files']);
  final updated = [
    for (final entry in listed)
      if (entry['id'] == fileId) added(entry) ?? entry else entry,
  ];
  if (file == null && sameJson(listed, updated)) return document;
  return document.copyWith(
    entries: {
      ...document.entries,
      if (file != null) path: _json(file),
      if (manifest != null)
        'manifest.json': _json({...manifest, 'files': updated}),
    },
  );
}

/// Image, ready for inserting.
class ImageAsset {
  const ImageAsset({
    required this.name,
    required this.bytes,
    required this.mimeType,
    required this.width,
    required this.height,
  });

  final String name;
  final Uint8List bytes;
  final String mimeType;
  final int width;
  final int height;

  /// Type and extension by the first bytes, `null` for everything Penpot does
  /// not accept as an image.
  static (String, String)? formatOf(Uint8List bytes) {
    bool starts(List<int> magic, [int at = 0]) {
      if (bytes.length < at + magic.length) return false;
      for (var i = 0; i < magic.length; i++) {
        if (bytes[at + i] != magic[i]) return false;
      }
      return true;
    }

    if (starts(const [0x89, 0x50, 0x4E, 0x47])) return ('image/png', 'png');
    if (starts(const [0xFF, 0xD8, 0xFF])) return ('image/jpeg', 'jpg');
    if (starts(const [0x47, 0x49, 0x46, 0x38])) return ('image/gif', 'gif');
    if (starts(const [0x52, 0x49, 0x46, 0x46]) &&
        starts(const [0x57, 0x45, 0x42, 0x50], 8)) {
      return ('image/webp', 'webp');
    }
    return null;
  }

  /// Reference for fills and strokes, the image is under [mediaId] in the
  /// package.
  Json reference(String mediaId) => {
    'id': mediaId,
    'name': name,
    'width': width,
    'height': height,
    'mtype': mimeType,
    'keepAspectRatio': true,
  };
}

/// Puts [image] into the package. Returns the file and the media ID.
(PenpotDocument, String) withImage(
  PenpotDocument document,
  String fileId,
  ImageAsset image,
  String Function() newId,
) {
  final mediaId = newId();
  final objectId = newId();
  final extension = ImageAsset.formatOf(image.bytes)?.$2 ?? 'png';
  final path = 'objects/$objectId.$extension';
  return (
    document.copyWith(
      entries: {
        ...document.entries,
        'files/$fileId/media/$mediaId.json': _json({
          'id': mediaId,
          'name': image.name,
          'width': image.width,
          'height': image.height,
          'mtype': image.mimeType,
          'mediaId': objectId,
          'isLocal': true,
        }),
        'objects/$objectId.json': _json({
          'id': objectId,
          'size': image.bytes.length,
          'contentType': image.mimeType,
          'bucket': 'file-media-object',
        }),
        path: image.bytes,
      },
      mediaToObject: {...document.mediaToObject, mediaId: path},
    ),
    mediaId,
  );
}
