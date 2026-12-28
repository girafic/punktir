import 'dart:convert';
import 'dart:typed_data';

import '../format/json_utils.dart';
import '../format/token_store.dart';
import '../l10n/l10n.dart';
import '../model/document.dart';
import '../model/library.dart';
import '../model/shape.dart';
import 'editor_controller.dart';
import 'fonts.dart';
import 'library_sync.dart';
import 'sync.dart';
import 'token_apply.dart';
import 'token_values.dart';

/// Libraries of other files in the same package.
///
/// In Penpot, a library is a file of its own on the server, and “Update”
/// fetches its new state. Here it comes from a `.penpot` file: it is put into
/// the package, just as Penpot does itself when exporting with libraries.

/// A library as it appears in the list.
typedef LinkedLibrary = ({
  String id,
  String name,
  int components,
  int colors,
  int typographies,
});

/// What has changed by adding a library.
typedef LibraryChange = ({
  PenpotDocument document,
  bool isNew,
  int components,
  int colors,
  int typographies,
  int tokens,
});

/// Files whose library the file [fileId] can use.
List<String> librariesOf(PenpotDocument document, String fileId) {
  final others = {
    for (final page in document.pages)
      if (page.fileId != fileId && page.fileId != document.mainFileId)
        page.fileId,
  };
  if (fileId == document.mainFileId) return others.toList();
  // Only the directory of the package names the libraries of libraries.
  final relations = document.jsonOf('manifest.json')?['relations'];
  final linked = {
    if (relations is List)
      for (final pair in relations)
        if (pair case [final String from, final String to] when from == fileId)
          to,
  };
  return others.where(linked.contains).toList();
}

/// Adds [library] to the package or replaces the version in it, and updates
/// everything that uses it.
LibraryChange withLibrary(
  PenpotDocument document,
  PenpotDocument library, {
  List<FontFamily> fonts = const [],
}) {
  final source = library.mainFileId;
  // Its own libraries come along.
  final incoming = {
    for (final page in library.pages)
      if (page.fileId != document.mainFileId) page.fileId,
  };
  final known = {for (final page in document.pages) page.fileId};
  final merged = _merged(document, library, incoming);
  if (!known.contains(source)) {
    final shelf = FileLibrary(merged, source);
    return (
      document: merged,
      isNew: true,
      components: shelf.components.length,
      colors: shelf.colors.length,
      typographies: shelf.typographies.length,
      tokens: shelf.tokens.sets.length,
    );
  }

  var next = syncLibraries(document, merged, incoming);
  var colors = 0;
  var typographies = 0;
  var components = 0;
  var tokens = 0;
  for (final id in incoming.where(known.contains)) {
    final before = FileLibrary(document, id);
    final after = FileLibrary(merged, id);
    for (final (itemId, item) in _changed(before.colors, after.colors)) {
      next = syncColor(next, id, itemId, item, everywhere: true);
      colors++;
    }
    for (final (itemId, item) in _changed(
      before.typographies,
      after.typographies,
    )) {
      next = syncTypography(next, id, itemId, item, everywhere: true);
      typographies++;
    }
    components += changedComponents(document, merged, within: id).length;
  }
  for (final fileId in known.difference(incoming)) {
    final before = TokenStore(document, fileId);
    if (!incoming.contains(before.sourceId)) continue;
    final old = resolveTokens(before.library.active);
    final now = resolveTokens(TokenStore(next, fileId).library.active);
    tokens += now.entries
        .where((e) => !sameTokenValue(old[e.key]?.value, e.value.value))
        .length;
    next = propagateTokens(next, fileId, old, now, fonts: fonts);
  }
  return (
    document: next,
    isNew: false,
    components: components,
    colors: colors,
    typographies: typographies,
    tokens: tokens,
  );
}

/// Entries that look new, and deleted ones without a value.
Iterable<(String, LibraryItem?)> _changed(
  List<LibraryItem> before,
  List<LibraryItem> after,
) sync* {
  final now = {for (final item in after) item.id: item};
  Json plain(LibraryItem item) => {...item.json}..remove('modifiedAt');
  for (final old in before) {
    final item = now[old.id];
    if (item == null || !sameJson(plain(old), plain(item))) {
      yield (old.id, item);
    }
  }
}

bool _belongsTo(String path, Set<String> files) {
  if (!path.startsWith('files/')) return false;
  final rest = path.substring('files/'.length);
  final id = rest.split('/').first;
  return files.contains(id) ||
      id.endsWith('.json') &&
          files.contains(id.substring(0, id.length - '.json'.length));
}

PenpotDocument _merged(
  PenpotDocument document,
  PenpotDocument library,
  Set<String> incoming,
) {
  final source = library.mainFileId;
  final entries = {
    for (final MapEntry(:key, :value) in document.entries.entries)
      if (!_belongsTo(key, incoming)) key: value,
    for (final MapEntry(:key, :value) in library.entries.entries)
      if (_belongsTo(key, incoming) || key.startsWith('objects/')) key: value,
  };

  final manifest =
      document.jsonOf('manifest.json') ?? const <String, dynamic>{};
  final theirs = library.jsonOf('manifest.json') ?? const <String, dynamic>{};
  final file = library.jsonOf('files/$source.json');
  List<Object?> pairs(Json json) => switch (json['relations']) {
    final List<Object?> list => list,
    _ => const [],
  };
  entries['manifest.json'] = _encoded({
    ...manifest,
    'files': [
      for (final file in asJsonList(manifest['files']))
        if (!incoming.contains(file['id'])) file,
      for (final file in asJsonList(theirs['files']))
        if (incoming.contains(file['id'])) file,
    ],
    'relations': _distinct([
      for (final pair in pairs(manifest))
        if (pair is List && !incoming.contains(pair.firstOrNull)) pair,
      for (final pair in pairs(theirs))
        if (pair is List && incoming.contains(pair.firstOrNull)) pair,
      [document.mainFileId, source],
    ]),
  });
  // Penpot only offers shared files as a library.
  if (file != null && file['isShared'] != true) {
    entries['files/$source.json'] = _encoded({...file, 'isShared': true});
  }

  final old = {
    for (final page in document.pages)
      if (incoming.contains(page.fileId)) (page.fileId, page.id): page,
  };
  return _withoutLooseObjects(
    document,
    document.copyWith(
      entries: entries,
      mediaToObject: {...document.mediaToObject, ...library.mediaToObject},
      pages: [
        for (final page in document.pages)
          if (!incoming.contains(page.fileId)) page,
        for (final page in library.pages)
          if (incoming.contains(page.fileId))
            _kept(old[(page.fileId, page.id)], page),
      ],
    ),
  );
}

/// [next] with the shapes from [old] that stayed the same. This shows what has
/// really changed.
PenpotPage _kept(PenpotPage? old, PenpotPage next) {
  if (old == null) return next;
  var same = old.objects.length == next.objects.length;
  final objects = {
    for (final MapEntry(key: id, value: shape) in next.objects.entries)
      id: switch (old[id]) {
        final before? when sameJson(before.json, shape.json) => before,
        _ => shape,
      },
  };
  same = same && objects.entries.every((e) => identical(old[e.key], e.value));
  return same && sameJson(old.meta, next.meta)
      ? old
      : PenpotPage(fileId: next.fileId, meta: next.meta, objects: objects);
}

/// Throws out images that came with the old version and that nobody needs any
/// more.
PenpotDocument _withoutLooseObjects(
  PenpotDocument before,
  PenpotDocument after,
) {
  Set<String> objects(PenpotDocument document) => {
    for (final path in document.entries.keys)
      if (path.startsWith('files/') &&
          (path.contains('/media/') || path.contains('/thumbnails/')))
        if (document.jsonOf(path)?['mediaId'] case final String id) id,
  };
  final loose = objects(before).difference(objects(after));
  if (loose.isEmpty) return after;
  return after.copyWith(
    entries: {
      for (final MapEntry(:key, :value) in after.entries.entries)
        if (!key.startsWith('objects/') ||
            !loose.contains(key.substring('objects/'.length).split('.').first))
          key: value,
    },
  );
}

List<Object?> _distinct(List<List<Object?>> pairs) {
  final seen = <String>{};
  return [
    for (final pair in pairs)
      if (seen.add(pair.join(' '))) pair,
  ];
}

Uint8List _encoded(Json json) =>
    utf8.encode(const JsonEncoder.withIndent('  ').convert(json));

/// Libraries of the open document, as steps in the history.
class LibraryFiles {
  LibraryFiles(this._editor);

  final EditorController _editor;

  /// Shared libraries on the server that the user agreed to change. This
  /// applies until another file is opened.
  final Set<String> approved = {};

  /// Libraries of the open file.
  List<LinkedLibrary> get linked {
    final document = _editor.document;
    final page = _editor.page;
    if (document == null || page == null) return const [];
    return [
      for (final id in librariesOf(document, page.fileId))
        if (_editor.libraryOf(id) case final shelf)
          (
            id: id,
            name: document.fileName(id),
            components: _editor.variants.componentsIn(id).length,
            colors: shelf.colors.length,
            typographies: shelf.typographies.length,
          ),
    ];
  }

  /// Adds [library] or replaces its version in the package. With [expected], it
  /// may only be this one. Returns a message.
  String add(PenpotDocument library, {String? expected}) {
    final document = _editor.document!;
    final id = library.mainFileId;
    final name = library.name;
    if (id == document.mainFileId) {
      return tr('“{0}” is the open file itself.', [name]);
    }
    if (expected != null && id != expected) {
      return tr(
        '“{0}” is a different file than “{1}”.',
        [name, document.fileName(expected)],
      );
    }
    // The pages of a library can disappear when it is replaced.
    if (_editor.page!.fileId != document.mainFileId) _editor.selectPage(0);
    late LibraryChange change;
    _editor.replaceDocument(
      document.pages.any((page) => page.fileId == id)
          ? tr('Update library')
          : tr('Add library'),
      (document) {
        change = withLibrary(
          document,
          library,
          fonts: [..._editor.fonts.fonts, ..._editor.fonts.usedIn(document)],
        );
        return change.document;
      },
    );
    final parts = [
      _count(change.components, tr('component'), tr('components')),
      _count(change.colors, tr('color'), tr('colors')),
      _count(change.typographies, tr('typography'), tr('typographies')),
      _count(
        change.tokens,
        change.isNew ? tr('token set') : tr('token'),
        change.isNew ? tr('token sets') : tr('tokens'),
      ),
    ].nonNulls.join(', ');
    if (change.isNew) {
      return parts.isEmpty
          ? tr('“{0}” was added, its library is still empty.', [name])
          : tr('“{0}” was added: {1}.', [name, parts]);
    }
    return parts.isEmpty
        ? tr('“{0}” is already up to date.', [name])
        : tr('“{0}” was updated, changed: {1}.', [name, parts]);
  }

  static String? _count(int number, String one, String many) =>
      number == 0 ? null : '$number ${number == 1 ? one : many}';

  /// Takes the library [id] out of the package again. Only works as long as
  /// nothing uses it. Returns the reason if not.
  String? remove(String id) {
    final document = _editor.document!;
    final name = document.fileName(id);
    final uses = [
      for (final page in document.pages)
        if (page.fileId != id)
          for (final shape in page.objects.values)
            if (_uses(shape, id)) shape,
    ];
    if (uses.isNotEmpty) {
      return tr(
        '“{0}” is still in use, for example by “{1}”.',
        [name, uses.first.name],
      );
    }
    if (document.pages.any(
      (page) =>
          page.fileId != id && TokenStore(document, page.fileId).sourceId == id,
    )) {
      return tr('The tokens of this file come from “{0}”.', [name]);
    }
    if (_editor.page!.fileId == id) _editor.selectPage(0);
    _editor.replaceDocument(tr('Remove library'), (document) {
      final manifest = document.jsonOf('manifest.json')!;
      return _withoutLooseObjects(
        document,
        document.copyWith(
          pages: [
            for (final page in document.pages)
              if (page.fileId != id) page,
          ],
          entries: {
            for (final MapEntry(:key, :value) in document.entries.entries)
              if (!_belongsTo(key, {id})) key: value,
            'manifest.json': _encoded({
              ...manifest,
              'files': [
                for (final file in asJsonList(manifest['files']))
                  if (file['id'] != id) file,
              ],
              'relations': [
                if (manifest['relations'] case final List<Object?> pairs)
                  for (final pair in pairs)
                    if (pair is! List || !pair.contains(id)) pair,
              ],
            }),
          },
        ),
      );
    });
    return null;
  }

  /// References are in many places: components, colors on fills, strokes,
  /// shadows and text, typographies.
  static bool _uses(Shape shape, String id) {
    bool holds(Object? value) => switch (value) {
      final String text => text == id,
      final Map<Object?, Object?> map => map.values.any(holds),
      final List<Object?> list => list.any(holds),
      _ => false,
    };
    return holds(shape.json);
  }
}
