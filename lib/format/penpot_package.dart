import 'dart:convert';
import 'dart:io' show Platform;
import 'dart:isolate';
import 'dart:math' as math;

import 'package:flutter/foundation.dart';

import '../l10n/l10n.dart';
import '../model/document.dart';
import '../model/shape.dart';
import 'json_reader.dart';
import 'json_utils.dart';
import 'zip_file.dart';

class PenpotFormatException implements Exception {
  const PenpotFormatException(this.message);

  final String message;

  @override
  String toString() => message;
}

/// Reading and writing `.penpot` files (binfile-v3, layout `verbose`).
///
/// Structure of the ZIP:
/// ```
/// manifest.json
/// files/<file>.json
/// files/<file>/pages/<page>.json
/// files/<file>/pages/<page>/<shape>.json
/// files/<file>/media/<media>.json      → mediaId points to objects/
/// objects/<id>.json + objects/<id>.<ext>
/// ```
abstract final class PenpotPackage {
  static Future<PenpotDocument> read(Uint8List bytes) =>
      compute(_decodeTogether, bytes);

  static Future<Uint8List> write(PenpotDocument document) =>
      compute(_encode, _contentOf(document));

  static const _uuid =
      r'[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}';
  static final _pagePath = RegExp('^files/($_uuid)/pages/($_uuid)\\.json\$');
  static final _shapePath = RegExp(
    '^files/($_uuid)/pages/($_uuid)/($_uuid)\\.json\$',
  );
  static const int _shapePathLength = 127;
  static final _thumbnailPath = RegExp(
    '^files/($_uuid)/thumbnails/[^/]+/($_uuid)/($_uuid)\\.json\$',
  );
  static final _mediaPath = RegExp('^files/$_uuid/media/($_uuid)\\.json\$');
  static final _objectPath = RegExp(
    '^objects/($_uuid)\\.(?!json\$)[a-z0-9]+\$',
  );

  /// From this many shapes on, several isolates share the work.
  static const int _manyShapes = 6000;

  static PenpotDocument decode(Uint8List bytes) {
    final parts = _partsOf(bytes);
    final reader = JsonReader();
    return _assembled(parts, [
      for (final part in parts.shapes) _shape(reader, part.path, part.item),
    ]);
  }

  static Future<PenpotDocument> _decodeTogether(Uint8List bytes) async {
    final parts = _partsOf(bytes);
    final helpers = math.min(
      parts.shapes.length ~/ (_manyShapes ~/ 2),
      math.min(Platform.numberOfProcessors - 1, 6),
    );
    if (helpers < 2) return decode(bytes);

    // Pieces of the file with about the same size.
    final total = parts.shapes.fold(0, (sum, part) => sum + part.item.length);
    final jobs = <Future<List<Shape>>>[];
    var from = 0;
    var sum = 0;
    for (final (i, part) in parts.shapes.indexed) {
      sum += part.item.length;
      final isLast = i == parts.shapes.length - 1;
      if (!isLast && sum < total * (jobs.length + 1) / helpers) continue;
      jobs.add(_readElsewhere(bytes, parts.shapes.sublist(from, i + 1)));
      from = i + 1;
    }
    final shapes = await Future.wait(jobs);
    return _assembled(parts, [for (final some in shapes) ...some]);
  }

  static Future<List<Shape>> _readElsewhere(
    Uint8List file,
    List<_ShapePart> parts,
  ) {
    var start = file.length;
    var end = 0;
    for (final part in parts) {
      start = math.min(start, part.item.start);
      end = math.max(end, part.item.start + part.item.length);
    }
    final piece = TransferableTypedData.fromList([
      Uint8List.sublistView(file, start, end),
    ]);
    // One row per shape, because many small objects take long to send.
    final rows = Int64List(parts.length * 5);
    for (final (i, part) in parts.indexed) {
      final item = part.item;
      rows
        ..[i * 5] = item.start - start
        ..[i * 5 + 1] = item.length
        ..[i * 5 + 2] = item.method
        ..[i * 5 + 3] = item.size
        ..[i * 5 + 4] = item.crc;
    }
    return _inIsolate(piece, rows, [for (final part in parts) part.path]);
  }

  /// On its own, so that nothing else is sent along.
  static Future<List<Shape>> _inIsolate(
    TransferableTypedData piece,
    Int64List rows,
    List<String> paths,
  ) => Isolate.run(() {
    final file = piece.materialize().asUint8List();
    final reader = JsonReader();
    return [
      for (final (i, path) in paths.indexed)
        _shape(
          reader,
          path,
          ZipItem(
            file,
            rows[i * 5],
            rows[i * 5 + 1],
            method: rows[i * 5 + 2],
            size: rows[i * 5 + 3],
            crc: rows[i * 5 + 4],
          ),
        ),
    ];
  });

  static Shape _shape(JsonReader reader, String path, ZipItem item) {
    try {
      final json = reader.read(item.read())! as Json;
      return Shape(json, isOriginal: true, entry: item);
    } on Object catch (error) {
      throw PenpotFormatException(tr('Broken entry {0}: {1}', [path, error]));
    }
  }

  static _Parts _partsOf(Uint8List bytes) {
    if (bytes.length < 4 || bytes[0] != 0x50 || bytes[1] != 0x4B) {
      throw PenpotFormatException(
        tr(
          'This is not a ZIP file. It is probably an old .penpot '
          '(binfile-v1): import it into Penpot once and export it again.',
        ),
      );
    }
    final items = Zip.read(bytes);
    final entries = <String, Uint8List>{};
    final shapes = <_ShapePart>[];
    for (final MapEntry(key: path, value: item) in items.entries) {
      final shape = path.length == _shapePathLength
          ? _shapePath.firstMatch(path)
          : null;
      if (shape == null) {
        entries[path] = item.read();
      } else {
        shapes.add((
          page: (shape[1]!, shape[2]!),
          id: shape[3]!,
          path: path,
          item: item,
        ));
      }
    }
    _checkManifest(entries);
    return (entries: entries, shapes: shapes);
  }

  /// [shapes] in the order of the parts.
  static PenpotDocument _assembled(_Parts parts, List<Shape> shapes) {
    final entries = parts.entries;
    final pageMeta = <(String, String), Json>{};
    final pageObjects = <(String, String), Map<String, Shape>>{};
    final mediaIds = <String, String>{};
    final objectPaths = <String, String>{};

    for (final (i, part) in parts.shapes.indexed) {
      (pageObjects[part.page] ??= {})[part.id] = shapes[i];
    }
    for (final path in entries.keys) {
      final page = _pagePath.firstMatch(path);
      if (page != null) {
        pageMeta[(page[1]!, page[2]!)] = _json(entries, path);
        continue;
      }
      final media = _mediaPath.firstMatch(path);
      if (media != null) {
        final target = _json(entries, path)['mediaId'];
        if (target is String) mediaIds[media[1]!] = target;
        continue;
      }
      final object = _objectPath.firstMatch(path);
      if (object != null) objectPaths[object[1]!] = path;
    }

    if (pageMeta.isEmpty) {
      throw PenpotFormatException(tr('The file contains no pages.'));
    }

    final files = _fileOrder(entries);
    int rank(String id) =>
        files.contains(id) ? files.indexOf(id) : files.length;
    final keys = pageMeta.keys.toList()
      ..sort((a, b) {
        final byRank = rank(a.$1).compareTo(rank(b.$1));
        if (byRank != 0) return byRank;
        final byFile = a.$1.compareTo(b.$1);
        if (byFile != 0) return byFile;
        return doubleOr(
          pageMeta[a]!['index'],
          0,
        ).compareTo(doubleOr(pageMeta[b]!['index'], 0));
      });

    return PenpotDocument(
      name: _documentName(entries, keys.first.$1),
      entries: entries,
      mediaToObject: {
        ...objectPaths,
        for (final MapEntry(:key, :value) in mediaIds.entries)
          key: ?objectPaths[value],
      },
      pages: [
        for (final key in keys)
          PenpotPage(
            fileId: key.$1,
            meta: {...pageMeta[key]!, 'id': key.$2},
            objects: _withRoot(pageObjects[key] ?? {}),
          ),
      ],
    );
  }

  static void _checkManifest(Map<String, Uint8List> entries) {
    if (!entries.containsKey('manifest.json')) {
      throw PenpotFormatException(
        tr('Not a .penpot in the binfile-v3 format: manifest.json is missing.'),
      );
    }
    final manifest = _json(entries, 'manifest.json');
    if (manifest['type'] != 'penpot/export-files') {
      throw PenpotFormatException(tr('Unknown package type in the manifest.'));
    }
    final version = doubleOr(manifest['version'], 1).round();
    if (version != 1) {
      // 2 = JSONL chunks, 3 = the same with zstd. Better to refuse than to lose
      // shapes.
      throw PenpotFormatException(
        tr(
          'The compact .penpot layout (manifest version {0}) is not supported '
          'yet. Please export in the regular format.',
          [version],
        ),
      );
    }
  }

  /// Files in the package, libraries of other files last. This way the document
  /// that was exported comes first.
  static List<String> _fileOrder(Map<String, Uint8List> entries) {
    final manifest = _json(entries, 'manifest.json');
    final ids = [
      for (final file in asJsonList(manifest['files'])) '${file['id']}',
    ];
    final libraries = {
      if (manifest['relations'] case final List<dynamic> relations)
        for (final relation in relations)
          if (relation case [_, final String library]) library,
    };
    return [
      ...ids.where((id) => !libraries.contains(id)),
      ...ids.where(libraries.contains),
    ];
  }

  static String _documentName(Map<String, Uint8List> entries, String fileId) {
    for (final file in asJsonList(_json(entries, 'manifest.json')['files'])) {
      if (file['id'] == fileId) {
        return file['name'] as String? ?? tr('Untitled');
      }
    }
    return tr('Untitled');
  }

  /// Penpot adds a missing page root on import too.
  static Map<String, Shape> _withRoot(Map<String, Shape> objects) {
    if (objects.containsKey(kRootId)) return objects;
    return {
      kRootId: Shape({
        'id': kRootId,
        'type': 'frame',
        'name': 'Root Frame',
        'parentId': kRootId,
        'frameId': kRootId,
        'shapes': [
          for (final s in objects.values)
            if (s.parentId == kRootId) s.id,
        ],
      }, isOriginal: true),
      ...objects,
    };
  }

  static Json _json(Map<String, Uint8List> entries, String path) {
    try {
      return (decodeJson(entries[path]!) as Map).cast<String, dynamic>();
    } on Object catch (error) {
      throw PenpotFormatException(tr('Broken entry {0}: {1}', [path, error]));
    }
  }

  /// The content of the package by path.
  static Map<String, Uint8List> collectEntries(PenpotDocument document) {
    final content = _contentOf(document);
    return {
      ...content.entries,
      for (final (:folder, :ids, :items) in content.originals)
        for (final (i, id) in ids.indexed)
          '$folder/$id.json': items[i].read(),
    };
  }

  /// Originals are kept byte for byte. Only what has changed is encoded again,
  /// deleted shapes lose their entry. Thumbnails of changed boards are dropped,
  /// otherwise Penpot shows the old one after the import.
  static _Content _contentOf(PenpotDocument document) {
    const encoder = JsonEncoder.withIndent('  ');
    final pages = {
      for (final page in document.pages) (page.fileId, page.id): page,
    };
    final touched = <String>{};
    final originals = <_Originals>[];
    final changed = <String, Uint8List>{};
    for (final page in document.pages) {
      final folder = 'files/${page.fileId}/pages/${page.id}';
      if (page.metaChanged) {
        changed['$folder.json'] = utf8.encode(encoder.convert(page.meta));
      }
      final ids = <String>[];
      final items = <ZipItem>[];
      for (final shape in page.objects.values) {
        if (shape.entry case final entry? when shape.isOriginal) {
          ids.add(shape.id);
          items.add(entry);
        } else if (!shape.isOriginal) {
          changed['$folder/${shape.id}.json'] = utf8.encode(
            encoder.convert({...shape.json, 'pageId': page.id}),
          );
          touched.add(shape.id);
          for (final ancestor in page.ancestorsOf(shape.id)) {
            touched.add(ancestor.id);
          }
        }
      }
      originals.add((folder: folder, ids: ids, items: items));
    }
    return (
      entries: {
        for (final MapEntry(key: path, value: data) in document.entries.entries)
          if (!_isOnDeletedPage(path, pages) &&
              !_isStaleThumbnail(path, pages, touched))
            path: data,
        ...changed,
      },
      originals: originals,
    );
  }

  static bool _isStaleThumbnail(
    String path,
    Map<(String, String), PenpotPage> pages,
    Set<String> touched,
  ) {
    final match = _thumbnailPath.firstMatch(path);
    if (match == null) return false;
    final page = pages[(match[1]!, match[2]!)];
    return touched.contains(match[3]!) ||
        (page != null && page[match[3]!] == null);
  }

  static bool _isOnDeletedPage(
    String path,
    Map<(String, String), PenpotPage> pages,
  ) {
    final match =
        _pagePath.firstMatch(path) ?? _thumbnailPath.firstMatch(path);
    return match != null && !pages.containsKey((match[1]!, match[2]!));
  }

  static const _stored = [
    '.png',
    '.jpg',
    '.jpeg',
    '.gif',
    '.webp',
    '.woff',
    '.woff2',
  ];

  static Uint8List _encode(_Content content) => Zip.write({
    for (final MapEntry(key: path, value: data) in content.entries.entries)
      path: ZipItem.of(data, compress: !_stored.any(path.endsWith)),
    for (final (:folder, :ids, :items) in content.originals)
      for (final (i, id) in ids.indexed) '$folder/$id.json': items[i],
  });
}

typedef _ShapePart = ({
  (String fileId, String pageId) page,
  String id,
  String path,
  ZipItem item,
});

typedef _Parts = ({Map<String, Uint8List> entries, List<_ShapePart> shapes});

/// Unchanged shapes of a page.
typedef _Originals = ({String folder, List<String> ids, List<ZipItem> items});

/// What goes into a package, [originals] still the way they were packed.
typedef _Content = ({
  Map<String, Uint8List> entries,
  List<_Originals> originals,
});
