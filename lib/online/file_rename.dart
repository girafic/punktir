import 'dart:convert';
import 'dart:typed_data';

import '../editor/history.dart';
import '../format/json_utils.dart';
import '../model/document.dart';
import '../model/shape.dart';

/// Gives the files of a document other identifiers.
///
/// Penpot hands out new ones when importing. Pages, shapes and everything in
/// the library keep theirs. This way the state here matches what is on the
/// server afterwards. What does not change stays the same object, across
/// several states in the history too.
class FileRename {
  FileRename(this.ids);

  /// Previous identifier → new one.
  final Map<String, String> ids;

  final Map<Uint8List, Uint8List> _bytes = Map.identity();
  final Map<PenpotPage, PenpotPage> _pages = Map.identity();
  final Map<Shape, Shape> _shapes = Map.identity();

  PenpotDocument document(PenpotDocument document) => PenpotDocument(
    name: document.name,
    pages: [for (final page in document.pages) _page(page)],
    entries: {
      for (final MapEntry(:key, :value) in document.entries.entries)
        _text(key): _entry(key, value),
    },
    mediaToObject: document.mediaToObject,
  );

  HistoryStand stand(HistoryStand stand) => (
    pages: [for (final page in stand.pages) _page(page)],
    page: _page(stand.page),
    entries: {
      for (final MapEntry(:key, :value) in stand.entries.entries)
        _text(key): value == null ? null : _entry(key, value),
    },
  );

  String _text(String text) {
    if (text.length < 36) return text;
    var result = text;
    for (final MapEntry(:key, :value) in ids.entries) {
      result = result.replaceAll(key, value);
    }
    return result;
  }

  Uint8List _entry(String path, Uint8List bytes) {
    if (!path.endsWith('.json')) return bytes;
    return _bytes.putIfAbsent(bytes, () {
      final before = utf8.decode(bytes);
      final after = _text(before);
      return after == before ? bytes : utf8.encode(after);
    });
  }

  PenpotPage _page(PenpotPage page) => _pages.putIfAbsent(page, () {
    final fileId = ids[page.fileId];
    final shapes = {
      for (final shape in page.objects.values)
        if (_shape(shape) case final next when !identical(next, shape))
          next.id: next,
    };
    if (fileId == null && shapes.isEmpty) return page;
    return PenpotPage(
      fileId: fileId ?? page.fileId,
      meta: _json(page.meta)! as Json,
      objects: page.objects.replaced(shapes, const {}),
    );
  });

  Shape _shape(Shape shape) => _shapes.putIfAbsent(shape, () {
    final json = _json(shape.json);
    return identical(json, shape.json) ? shape : Shape(json! as Json);
  });

  /// The same object if none of the identifiers occurs in it.
  Object? _json(Object? value) {
    switch (value) {
      case final String text:
        return _text(text);
      case final Map<dynamic, dynamic> map:
        final next = <String, dynamic>{
          for (final MapEntry(:key, :value) in map.entries)
            _text('$key'): _json(value),
        };
        final isSame = map.entries.every(
          (entry) => identical(next[entry.key], entry.value),
        );
        return isSame ? value : next;
      case final List<dynamic> list:
        final next = [for (final item in list) _json(item)];
        for (final (index, item) in list.indexed) {
          if (!identical(next[index], item)) return next;
        }
        return value;
      default:
        return value;
    }
  }
}
