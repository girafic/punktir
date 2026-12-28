import '../format/json_utils.dart';
import '../l10n/l10n.dart';
import '../model/document.dart';
import '../model/shape.dart';
import 'token_changes.dart';

/// What has changed between two states of a file, in the form that
/// `update-file` in Penpot expects (`common/files/changes.cljc`).
///
/// The server replays the changes in order and checks the file as a whole
/// afterwards. In between, only every single shape has to be valid.
class FileChanges {
  FileChanges._(this.changes, this.blockers, [this.missing = const {}]);

  /// For design tokens one has to know how the server keeps them. What is
  /// missing of that in [tokens] is in [missing] afterwards.
  factory FileChanges.between(
    PenpotDocument before,
    PenpotDocument after,
    String fileId, {
    Map<String, RemoteTokens> tokens = const {},
  }) {
    final blockers = _blockers(before, after, fileId);
    if (blockers.isNotEmpty) return FileChanges._(const [], blockers);
    final tokenChanges = TokenChanges(before, after, fileId);
    final missing = tokenChanges.sources.difference({...tokens.keys});
    return FileChanges._(
      [
        ..._Differ(before, after, fileId).run(),
        if (missing.isEmpty) ...tokenChanges.run(tokens),
      ],
      blockers,
      missing,
    );
  }

  final List<Json> changes;

  /// Files whose tokens have to be known from the server for [changes] to be
  /// complete.
  final Set<String> missing;

  bool get isEmpty => changes.isEmpty && blockers.isEmpty && missing.isEmpty;

  /// What cannot be transferred this way. [changes] is empty then, half a
  /// version should not get to the server.
  final List<String> blockers;

  static List<String> _blockers(
    PenpotDocument before,
    PenpotDocument after,
    String fileId,
  ) {
    Object? links(PenpotDocument document) =>
        document.jsonOf('manifest.json')?['relations'] ?? const <Object>[];
    return [
      // Older servers still remember in a different way what is active.
      if (!before.hasMigration(fileId, '0027-separate-tokens-status') &&
          !TokenChanges(before, after, fileId).isEmpty)
        tr('Design tokens'),
      if (!sameJson(links(before), links(after))) tr('linked libraries'),
    ];
  }

  /// Other files in the package in which something has changed.
  static Set<String> otherFiles(
    PenpotDocument before,
    PenpotDocument after,
    String fileId,
  ) {
    final result = <String>{};
    Map<(String, String), PenpotPage> foreign(PenpotDocument document) => {
      for (final page in document.pages)
        if (page.fileId != fileId) (page.fileId, page.id): page,
    };
    final was = foreign(before);
    final now = foreign(after);
    for (final key in {...was.keys, ...now.keys}) {
      if (!identical(was[key], now[key])) result.add(key.$1);
    }
    for (final path in {...before.entries.keys, ...after.entries.keys}) {
      final id = _filePath.firstMatch(path)?[1];
      if (id == null || id == fileId || result.contains(id)) continue;
      if (!identical(before.entries[path], after.entries[path]) &&
          !sameJson(before.jsonOf(path), after.jsonOf(path))) {
        result.add(id);
      }
    }
    return result;
  }

  static final RegExp _filePath = RegExp(r'^files/([^/]+?)(?:/.+)?\.json$');
}

class _Differ {
  _Differ(this.before, this.after, this.fileId);

  final PenpotDocument before;
  final PenpotDocument after;
  final String fileId;
  final List<Json> _changes = [];

  void _add(String type, Json values) =>
      _changes.add({'type': type, ...values});

  List<Json> run() {
    final old = {
      for (final page in before.pages)
        if (page.fileId == fileId) page.id: page,
    };
    final now = {
      for (final page in after.pages)
        if (page.fileId == fileId) page.id: page,
    };
    for (final page in now.values) {
      if (!old.containsKey(page.id)) {
        _add('add-page', {'id': page.id, 'name': page.name});
      }
    }
    _assets('colors', 'color');
    _assets('typographies', 'typography');
    final components = _Components(before, after, fileId);
    // The server keeps the main component, so it must still be there.
    components.gone.forEach(_changes.add);
    for (final page in now.values) {
      final known = old[page.id];
      if (!identical(known, page)) _page(known, page);
    }
    _touch(old, now, components.rest).forEach(_changes.add);
    components.rest.forEach(_changes.add);
    _pluginData(old, now, {
      for (final change in components.rest)
        if (change['type'] == 'add-component') '${change['id']}',
    });
    for (final id in old.keys) {
      if (!now.containsKey(id)) _add('del-page', {'id': id});
    }
    _order(old.keys.toList(), now.keys.toList());
    return _changes;
  }

  /// Records which main components look different now. Otherwise files that use
  /// them as a library do not learn about it.
  ///
  /// The server sets the time itself, but only for a new name. So the component
  /// briefly gets a different one.
  List<Json> _touch(
    Map<String, PenpotPage> old,
    Map<String, PenpotPage> now,
    List<Json> rest,
  ) {
    final touched = <String>{};
    for (final change in _changes) {
      if (!const {'add-obj', 'mod-obj', 'del-obj'}.contains(change['type'])) {
        continue;
      }
      final id = '${change['id']}';
      final page = change['type'] == 'del-obj'
          ? old[change['pageId']]
          : now[change['pageId']];
      if (page?[id] case final shape?) {
        for (final s in [shape, ...page!.ancestorsOf(id)]) {
          if (s.isMainComponent) touched.add('${s.json['componentId']}');
        }
      }
    }
    // New ones and those brought back are changed anyway.
    touched.removeAll([
      for (final change in rest)
        if (change['type'] != 'mod-component') change['id'],
    ]);
    if (touched.isEmpty) return const [];
    final had = _entriesOf(before, fileId, 'components');
    final has = _entriesOf(after, fileId, 'components');
    final modified = {for (final change in rest) change['id']};
    return [
      for (final id in touched)
        if ((had[id], has[id]) case (
          final was?,
          final item?,
        ) when was['deleted'] != true && item['deleted'] != true) ...[
          {
            'type': 'mod-component',
            'id': id,
            ..._Components._attrs(item),
            'name': '${item['name'] ?? ''} ',
          },
          if (!modified.contains(id))
            {'type': 'mod-component', 'id': id, ..._Components._attrs(item)},
        ],
    ];
  }

  // --- Plugin data ----------------------------------------------------------

  /// What was rewritten as a whole. Its data is gone afterwards.
  final Set<String> _replaced = {};

  /// Sends what plugins have stored, value by value. In an object, the server
  /// would take the names for its own and rewrite them.
  void _pluginData(
    Map<String, PenpotPage> old,
    Map<String, PenpotPage> now,
    Set<String> components,
  ) {
    void compare(
      String type,
      Json? had,
      Json? has, {
      String? id,
      String? page,
    }) {
      final before = asJson(had?['pluginData']) ?? const {};
      final after = asJson(has?['pluginData']) ?? const {};
      for (final space in {...before.keys, ...after.keys}) {
        final was = asJson(before[space]) ?? const {};
        final values = asJson(after[space]) ?? const {};
        for (final key in {...was.keys, ...values.keys}) {
          if (was[key] == values[key]) continue;
          _add('set-plugin-data', {
            'objectType': type,
            'objectId': ?id,
            'pageId': ?page,
            'namespace': space,
            'key': key,
            'value': values[key],
          });
        }
      }
    }

    final path = 'files/$fileId/plugin-data.json';
    compare(
      'file',
      {'pluginData': before.jsonOf(path)},
      {'pluginData': after.jsonOf(path)},
    );
    for (final (folder, type) in const [
      ('colors', 'color'),
      ('typographies', 'typography'),
      ('components', 'component'),
    ]) {
      final had = _entriesOf(before, fileId, folder);
      for (final MapEntry(key: id, value: item) in _entriesOf(
        after,
        fileId,
        folder,
      ).entries) {
        final isNew = _replaced.contains(id) || components.contains(id);
        compare(type, isNew ? null : had[id], item, id: id);
      }
    }
    for (final page in now.values) {
      final known = old[page.id];
      if (identical(known, page)) continue;
      compare('page', known?.meta, page.meta, id: page.id);
      for (final shape
          in known == null ? page.objects.values : page.changedSince(known)) {
        final was = _replaced.contains(shape.id) ? null : known?[shape.id];
        compare('shape', was?.json, shape.json, id: shape.id, page: page.id);
      }
    }
  }

  /// Puts the pages in the right order. The server appends new ones at the end.
  void _order(List<String> old, List<String> now) {
    final order = [
      for (final id in old)
        if (now.contains(id)) id,
      for (final id in now)
        if (!old.contains(id)) id,
    ];
    for (final (index, id) in now.indexed) {
      if (order[index] == id) continue;
      _add('mov-page', {'id': id, 'index': index});
      order
        ..remove(id)
        ..insert(index, id);
    }
  }

  // --- Page -----------------------------------------------------------------

  void _page(PenpotPage? old, PenpotPage now) {
    _meta(old?.meta ?? {'name': now.name}, now);
    _shapes(old, now);
  }

  void _meta(Json old, PenpotPage page) {
    final now = page.meta;
    const keys = [
      'name',
      'background',
      'backgroundToken',
      'pixelGridColor',
      'pixelGridOpacity',
    ];
    final values = {
      for (final key in keys)
        if (!sameJson(old[key], now[key])) key: now[key],
    };
    if (values.isNotEmpty) _add('mod-page', {'id': page.id, ...values});

    for (final (key, type) in const [
      ('guides', 'set-guide'),
      ('flows', 'set-flow'),
    ]) {
      final had = asJson(old[key]) ?? const {};
      final has = asJson(now[key]) ?? const {};
      for (final id in {...had.keys, ...has.keys}) {
        if (sameJson(had[id], has[id])) continue;
        _add(type, {'pageId': page.id, 'id': id, 'params': has[id]});
      }
    }
    final had = asJson(old['defaultGrids']) ?? const {};
    final has = asJson(now['defaultGrids']) ?? const {};
    for (final type in {...had.keys, ...has.keys}) {
      if (sameJson(had[type], has[type])) continue;
      _add('set-default-grid', {
        'pageId': page.id,
        'gridType': type,
        'params': has[type],
      });
    }
  }

  void _shapes(PenpotPage? old, PenpotPage now) {
    final known = old?.objects ?? const <String, Shape>{};
    // Parents before children, otherwise they would end up on the page.
    for (final shape in now.subtreeOf(kRootId)) {
      if (!known.containsKey(shape.id) && !shape.isRoot) {
        _put(now.id, shape);
      }
    }
    for (final shape
        in old == null ? now.objects.values : now.changedSince(old)) {
      final was = known[shape.id];
      if (was == null) {
        // The server creates the root of a new page itself.
        if (shape.isRoot) _assign(now.id, kRootId, {'shapes': shape.children});
      } else {
        _shape(now.id, was, shape);
      }
    }

    final gone = {
      for (final id in known.keys)
        if (!now.objects.containsKey(id)) id,
    };
    for (final id in gone) {
      // Deleting takes everything inside along. What was pulled out has to
      // leave first.
      final children = known[id]!.children;
      final left = [
        for (final child in children)
          if (gone.contains(child)) child,
      ];
      if (left.length < children.length) {
        _assign(now.id, id, {'shapes': left});
      }
    }
    for (final id in gone) {
      if (gone.contains(known[id]!.parentId)) continue;
      _add('del-obj', {'id': id, 'pageId': now.id, 'ignoreTouched': true});
    }
  }

  /// Creates [shape] or replaces it as a whole.
  void _put(String pageId, Shape shape) {
    _replaced.add(shape.id);
    _add('add-obj', {
      'id': shape.id,
      'pageId': pageId,
      'frameId': shape.json['frameId'] ?? kRootId,
      'parentId': shape.parentId,
      'obj': {...shape.json}
        ..remove('pageId')
        ..remove('pluginData'),
      'ignoreTouched': true,
    });
  }

  /// Only the changed attributes, what deviates in a copy is already under
  /// `touched`.
  void _assign(String pageId, String id, Json values) => _add('mod-obj', {
    'id': id,
    'pageId': pageId,
    'operations': [
      {
        'type': 'assign',
        'value': values,
        'ignoreTouched': true,
        'ignoreGeometry': true,
      },
    ],
  });

  void _shape(String pageId, Shape old, Shape now) {
    final had = old.json;
    final has = now.json;
    // The type cannot be assigned, and neither can what is dropped.
    if (had['type'] != has['type'] ||
        had.keys.any(
          (key) =>
              !_apart.contains(key) && had[key] != null && has[key] == null,
        )) {
      return _put(pageId, now);
    }
    final values = {
      for (final MapEntry(:key, :value) in has.entries)
        if (!_apart.contains(key) &&
            value != null &&
            !sameJson(had[key], value))
          key: value,
    };
    if (values.isNotEmpty) _assign(pageId, now.id, values);
  }

  /// Is not on the shape itself or goes its own way.
  static const Set<String> _apart = {'pageId', 'pluginData'};

  // --- Library --------------------------------------------------------------

  void _assets(String folder, String kind) {
    final had = _entriesOf(before, fileId, folder);
    final has = _entriesOf(after, fileId, folder);
    for (final MapEntry(key: id, value: item) in has.entries) {
      final old = had[id];
      if (old != null && _same(old, item)) continue;
      _replaced.add(id);
      _add('${old == null ? 'add' : 'mod'}-$kind', {
        kind: {...item}..remove('pluginData'),
      });
    }
    for (final id in had.keys) {
      if (!has.containsKey(id)) _add('del-$kind', {'id': id});
    }
  }
}

/// JSON entries in a folder of the file, by ID.
Map<String, Json> _entriesOf(
  PenpotDocument document,
  String fileId,
  String folder,
) {
  final prefix = 'files/$fileId/$folder/';
  return {
    for (final path in document.entries.keys)
      if (path.startsWith(prefix) &&
          path.endsWith('.json') &&
          !path.contains('/', prefix.length))
        path.substring(prefix.length, path.length - 5): ?document.jsonOf(path),
  };
}

/// The server sets the time of a change itself, and data of plugins goes its
/// own way.
bool _same(Json a, Json b) {
  Json plain(Json json) => {...json}
    ..remove('modifiedAt')
    ..remove('pluginData');
  return sameJson(plain(a), plain(b));
}

class _Components {
  _Components(PenpotDocument before, PenpotDocument after, String fileId) {
    final had = _entriesOf(before, fileId, 'components');
    final has = _entriesOf(after, fileId, 'components');
    bool isGone(Json? item) => item == null || item['deleted'] == true;
    for (final id in {...had.keys, ...has.keys}) {
      final old = had[id];
      final now = has[id];
      if (isGone(now)) {
        if (!isGone(old)) {
          gone.add({'type': 'del-component', 'id': id});
        }
        continue;
      }
      if (old != null && !_sameHome(old, now!)) {
        // The reference to the main component can only be created anew.
        rest
          ..add({'type': 'purge-component', 'id': id})
          ..add(_new(id, now));
        continue;
      }
      if (old == null) {
        rest.add(_new(id, now!));
        continue;
      }
      if (isGone(old)) {
        rest.add({
          'type': 'restore-component',
          'id': id,
          'pageId': now!['mainInstancePage'],
        });
      }
      if (!sameJson(_attrs(old), _attrs(now!))) {
        // What is missing here gets removed by the server.
        rest.add({'type': 'mod-component', 'id': id, ..._attrs(now)});
      }
    }
  }

  /// Deleted ones, they have to come before the changes to the pages.
  final List<Json> gone = [];
  final List<Json> rest = [];

  static bool _sameHome(Json a, Json b) =>
      a['mainInstanceId'] == b['mainInstanceId'] &&
      a['mainInstancePage'] == b['mainInstancePage'];

  static Json _new(String id, Json item) => {
    'type': 'add-component',
    'id': id,
    'mainInstanceId': item['mainInstanceId'],
    'mainInstancePage': item['mainInstancePage'],
    ..._attrs(item),
  };

  static Json _attrs(Json item) => {
    'name': item['name'] ?? '',
    'path': item['path'] ?? '',
    for (final key in const ['annotation', 'variantId', 'variantProperties'])
      key: ?item[key],
  };
}
