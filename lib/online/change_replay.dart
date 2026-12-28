import 'dart:math' as math;
import 'dart:typed_data';

import '../editor/sync.dart';
import '../editor/text_edit.dart';
import '../format/document_edit.dart';
import '../format/json_utils.dart';
import '../format/transit.dart';
import '../model/document.dart';
import '../model/shape.dart';

/// Applies changes that someone else has just saved, like `process-changes` in
/// Penpot's `files/changes.cljc`.
///
/// This only works with what comes up all the time while drawing. The editor
/// fetches everything else as a whole file, for example new components, tokens
/// and images.
class ChangeReplay {
  ChangeReplay._(this._document, this._fileId) {
    for (final page in _document.pages) {
      if (page.fileId != _fileId) continue;
      _order.add(page.id);
      _pages[page.id] = _PageReplay(page);
    }
  }

  /// [changes] as they arrive in Transit. `null` if there is something that
  /// needs the whole file.
  static PenpotDocument? run(
    PenpotDocument document,
    String fileId,
    List<Object?> changes,
  ) {
    final replay = ChangeReplay._(document, fileId);
    for (final change in changes) {
      final json = asJson(change);
      if (json == null || !replay._apply(_Change(json))) return null;
    }
    return replay._result();
  }

  PenpotDocument _document;
  final String _fileId;
  final List<String> _order = [];
  final Map<String, _PageReplay> _pages = {};

  bool _apply(_Change change) {
    final id = change.text('id');
    switch (change.text('type')) {
      case 'add-obj' ||
          'mod-obj' ||
          'del-obj' ||
          'mov-objects' ||
          'reorder-children':
        final pageId = change.text('page-id');
        // Without a page this is about an old kind of component.
        return pageId != null && (_pages[pageId]?.apply(change) ?? true);
      case 'set-guide':
        _pages[change.text('page-id')]?.put('guides', id!, change.of('params'));
      case 'set-flow':
        _pages[change.text('page-id')]?.put('flows', id!, change.of('params'));
      case 'set-default-grid':
        _pages[change.text('page-id')]?.put(
          'defaultGrids',
          change.text('grid-type')!,
          change.of('params'),
        );
      case 'add-page':
        final name = change.of('name');
        // When duplicating, the page comes with its content.
        if (id == null || name is! String) return false;
        if (_order.contains(id)) return true;
        _pages[id] = _PageReplay(
          blankPage(
            fileId: _fileId,
            id: id,
            name: name,
            index: _order.length,
          ),
        );
        _order.add(id);
      case 'mod-page':
        final page = _pages[id];
        if (page == null) return true;
        for (final (key, name) in const [
          ('name', 'name'),
          ('background', 'background'),
          ('background-token', 'backgroundToken'),
          ('pixel-grid-color', 'pixelGridColor'),
          ('pixel-grid-opacity', 'pixelGridOpacity'),
        ]) {
          if (change.has(key)) page.setMeta(name, change.of(key));
        }
      case 'del-page':
        _order.remove(id);
      case 'mov-page':
        final index = change.number('index') ?? 0;
        if (id == null || !_order.contains(id)) return true;
        _insertAt(_order, index, [id]);
      case 'add-color' || 'mod-color':
        return _setAsset('colors', change.of('color'));
      case 'add-typography' || 'mod-typography':
        return _setAsset('typographies', change.of('typography'));
      case 'del-color':
        _removeEntry(_assetPath('colors', id));
      case 'del-typography':
        _removeEntry(_assetPath('typographies', id));
      case 'mod-component':
        final path = _assetPath('components', id);
        final item = _document.jsonOf(path);
        if (item == null) return true;
        final next = {
          ...item,
          for (final key in const ['name', 'path'])
            if (change.has(key)) key: change.of(key),
          // What is missing here gets removed by the server.
          'annotation': change.of('annotation'),
          'variantId': change.of('variant-id'),
          'variantProperties': change.of('variant-properties'),
          'modifiedAt': DateTime.now().toUtc().toIso8601String(),
        }..removeWhere((_, value) => value == null);
        _document = withJsonEntry(_document, path, next);
      case 'set-plugin-data':
        _setPluginData(change);
      case 'set-comment-thread-position':
        // The editor does not show this from the file.
        break;
      default:
        return false;
    }
    return true;
  }

  void _setPluginData(_Change change) {
    final id = change.text('object-id');
    // The name can contain a slash, Transit writes it out then.
    final space = '${change.of('namespace')}';
    final key = '${change.of('key')}';
    final value = change.of('value');
    Json edited(Object? data) {
      final all = asJson(data) ?? const {};
      final own = {...?asJson(all[space]), key: value}
        ..removeWhere((_, value) => value == null);
      return {...all, space: own};
    }

    void edit(String path, {bool isWhole = false}) {
      final item = _document.jsonOf(path);
      if (item == null && !isWhole) return;
      _document = withJsonEntry(
        _document,
        path,
        isWhole
            ? edited(item)
            : {...item!, 'pluginData': edited(item['pluginData'])},
      );
    }

    switch (change.text('object-type')) {
      case 'file':
        edit('files/$_fileId/plugin-data.json', isWhole: true);
      case 'color':
        edit(_assetPath('colors', id));
      case 'typography':
        edit(_assetPath('typographies', id));
      case 'component':
        edit(_assetPath('components', id));
      case 'page':
        final page = _pages[id];
        page?.setMeta('pluginData', edited(page.meta['pluginData']));
      case 'shape':
        _pages[change.text('page-id')]?.patch(
          id,
          (shape) =>
              shape.patched({'pluginData': edited(shape.json['pluginData'])}),
        );
    }
  }

  String _assetPath(String folder, String? id) =>
      'files/$_fileId/$folder/$id.json';

  /// Color or typography, new or changed.
  bool _setAsset(String folder, Object? value) {
    final item = asJson(value);
    final id = item?['id'];
    // The image for it is still missing here.
    if (item == null || id is! String || item['image'] != null) return false;
    final path = _assetPath(folder, id);
    _document = withJsonEntry(_document, path, {
      if (folder == 'typographies') ...?_document.jsonOf(path),
      ...item..remove('fileId'),
      'modifiedAt': DateTime.now().toUtc().toIso8601String(),
    });
    return true;
  }

  void _removeEntry(String path) {
    if (!_document.entries.containsKey(path)) return;
    _document = _document.copyWith(entries: {..._document.entries}..remove(path));
  }

  PenpotDocument? _result() {
    if (_order.isEmpty) return null;
    final pages = <PenpotPage>[];
    for (final (index, id) in _order.indexed) {
      final replay = _pages[id]!;
      if (doubleOr(replay.meta['index'], -1) != index) {
        replay.setMeta('index', index);
      }
      final page = replay.result();
      final isKnown = page
          .changedSince(replay.page)
          .every((shape) => _isKnown(shape, replay.page));
      if (!isKnown) return null;
      pages.add(page);
    }
    return PenpotDocument(
      name: _document.name,
      pages: [
        ...pages,
        for (final page in _document.pages)
          if (page.fileId != _fileId) page,
      ],
      entries: _document.entries,
      mediaToObject: _document.mediaToObject,
    );
  }

  /// Whether images and templates of [shape] are already there.
  ///
  /// Copies from an unlinked library no longer have a template. If something
  /// like that was already on the page as it was [before], loading does not
  /// help.
  bool _isKnown(Shape shape, PenpotPage before) {
    final file = shape.json['componentFile'];
    if (file is String &&
        file != _fileId &&
        !_document.entries.containsKey('files/$file.json') &&
        !before.objects.values.any((s) => s.json['componentFile'] == file)) {
      return false;
    }
    bool hasImages(Object? value) => switch (value) {
      final Map<dynamic, dynamic> map => map.entries.every(
        (entry) =>
            const {'fillImage', 'strokeImage', 'metadata'}.contains(entry.key)
            ? switch (asJson(entry.value)?['id']) {
                final String id => _document.mediaToObject.containsKey(id),
                _ => true,
              }
            : hasImages(entry.value),
      ),
      final List<dynamic> list => list.every(hasImages),
      _ => true,
    };
    return hasImages(shape.json);
  }
}

/// Puts [ids] at position [index] and takes them out first. As in Penpot, the
/// position before taking them out counts.
void _insertAt(List<String> list, int index, List<String> ids) {
  final at = math.min(math.max(index, 0), list.length);
  final moved = {...ids};
  final next = [
    ...list.take(at).where((id) => !moved.contains(id)),
    ...ids,
    ...list.skip(at).where((id) => !moved.contains(id)),
  ];
  list
    ..clear()
    ..addAll(next);
}

/// A change with the keys as they are in Transit.
class _Change {
  _Change(this._json);

  final Json _json;

  bool has(String key) => _json.containsKey('~:$key');

  Object? of(String key) => _value(_json['~:$key']);

  String? text(String key) => of(key) as String?;

  int? number(String key) => asDouble(of(key))?.toInt();

  bool flag(String key) => of(key) == true;

  List<_Change> get operations => [
    for (final item in asJsonList(_json['~:operations'])) _Change(item),
  ];

  /// Values of an assignment. `null` means that the value is dropped.
  Map<String, Object?> get values => {
    for (final MapEntry(:key, :value)
        in (asJson(_json['~:value']) ?? const <String, dynamic>{}).entries)
      _camel(key): _value(value),
  };

  /// Attribute that this is about, in the notation of the file format.
  String get attribute => _camel('${_json['~:attr']}');

  static String _camel(String key) => key.startsWith('~:')
      ? TransitKeyword(key.substring(2)).camel
      : key;

  static Object? _value(Object? raw) => transitValue(
    raw,
    onTagged: (tag, value) => value is Uint8List ? pathFromBytes(value) : value,
  );
}

class _PageReplay {
  _PageReplay(this.page) : meta = page.meta;

  final PenpotPage page;
  Json meta;

  /// `null` stands for deleted ones.
  final Map<String, Shape?> _edits = {};

  Shape? _at(String? id) => _edits.containsKey(id) ? _edits[id] : page[id ?? ''];

  void setMeta(String key, Object? value) {
    meta = {...meta};
    if (value == null) {
      meta.remove(key);
    } else {
      meta[key] = value;
    }
  }

  void patch(String? id, Shape Function(Shape shape) edit) {
    if (_at(id) case final shape?) _edits[shape.id] = edit(shape);
  }

  void put(String group, String id, Object? params) {
    final entries = {...?asJson(meta[group])};
    if (params == null) {
      entries.remove(id);
    } else {
      final json = asJson(params);
      entries[id] = json == null || group == 'defaultGrids'
          ? params
          : {...json, 'id': id};
    }
    setMeta(group, entries.isEmpty ? null : entries);
  }

  PenpotPage result() => page.withChanges(
    changed: {
      for (final MapEntry(:key, :value) in _edits.entries)
        if (value != null && !identical(value, page[key])) key: value,
    },
    removed: {
      for (final MapEntry(:key, :value) in _edits.entries)
        if (value == null && page[key] != null) key,
    },
    meta: identical(meta, page.meta) ? null : meta,
  );

  bool apply(_Change change) {
    switch (change.text('type')) {
      case 'add-obj':
        _add(change);
      case 'mod-obj':
        return _modify(change);
      case 'del-obj':
        _delete(change);
      case 'mov-objects':
        _move(change);
      case 'reorder-children':
        final parent = _at(change.text('parent-id'));
        if (parent == null ||
            parent.isCopy && !change.flag('allow-altering-copies')) {
          return true;
        }
        final order = asStringList(change.of('shapes'));
        final children = [...parent.children];
        // What is missing in the new order comes first.
        final ranked = [
          for (final (index, id) in children.indexed)
            (order.indexOf(id), index, id),
        ]..sort((a, b) {
          final byRank = a.$1.compareTo(b.$1);
          return byRank != 0 ? byRank : a.$2.compareTo(b.$2);
        });
        _setChildren(parent, [for (final (_, _, id) in ranked) id]);
    }
    return true;
  }

  void _setChildren(
    Shape parent,
    List<String> children, {
    bool isTouched = false,
  }) => _edits[parent.id] = parent.patched(
    {'shapes': children},
    remove: [if (isTouched && parent.isCopy) 'remoteSynced'],
  );

  void _add(_Change change) {
    final id = change.text('id');
    final object = asJson(change.of('obj'));
    if (id == null || object == null) return;
    String known(String? id) => _at(id) == null ? kRootId : id!;
    final frameId = known(change.text('frame-id'));
    final parentId = known(change.text('parent-id') ?? frameId);
    _edits[id] = Shape({
      ...object,
      'id': id,
      'frameId': frameId,
      'parentId': parentId,
    });
    final parent = _at(parentId);
    if (parent == null || id == parentId || parent.children.contains(id)) {
      return;
    }
    final children = [...parent.children];
    final index = change.number('index');
    index == null ? children.add(id) : _insertAt(children, index, [id]);
    _setChildren(parent, children, isTouched: !change.flag('ignore-touched'));
  }

  void _delete(_Change change) {
    final shape = _at(change.text('id'));
    if (shape == null) return;
    final parent = _at(shape.parentId);
    void drop(String id) {
      final children = _at(id)?.children ?? const [];
      _edits[id] = null;
      children.forEach(drop);
    }

    drop(shape.id);
    if (parent != null && _at(parent.id) != null) {
      _setChildren(
        parent,
        [
          for (final id in parent.children)
            if (id != shape.id) id,
        ],
        isTouched: !change.flag('ignore-touched'),
      );
    }
  }

  void _move(_Change change) {
    final parentId = change.text('parent-id');
    final target = _at(parentId);
    final ids = asStringList(change.of('shapes'));
    if (target == null || ids.isEmpty) return;
    final isFree =
        change.flag('allow-altering-copies') || change.flag('syncing');
    // Nothing may end up inside itself.
    final above = <String>{target.id};
    for (var shape = target; !shape.isRoot;) {
      final parent = _at(shape.parentId);
      if (parent == null || !above.add(parent.id)) break;
      shape = parent;
    }
    for (final id in ids) {
      final shape = _at(id);
      if (shape == null || above.contains(id)) return;
      final parent = _at(shape.parentId);
      if (!isFree && (target.isCopy || (parent?.isCopy ?? false))) return;
    }

    final children = [...target.children];
    final after = children.indexOf(change.text('after-shape') ?? '');
    final index = after < 0 ? change.number('index') : after + 1;
    if (index == null) {
      children.addAll(ids.where((id) => !target.children.contains(id)));
    } else {
      _insertAt(children, index, ids);
    }
    _setChildren(target, children);
    for (final id in ids) {
      final shape = _at(id)!;
      final from = shape.parentId;
      if (from == target.id) continue;
      _edits[id] = shape.patched({'parentId': target.id});
      if (_at(from) case final old?) {
        _setChildren(old, [
          for (final child in old.children)
            if (child != id) child,
        ]);
      }
    }
    final frameId = target.type == ShapeType.frame
        ? target.id
        : target.json['frameId'] ?? kRootId;
    void settle(String id) {
      final shape = _at(id);
      if (shape == null) return;
      if (shape.json['frameId'] != frameId) {
        _edits[id] = shape.patched({'frameId': frameId});
      }
      if (shape.type != ShapeType.frame) shape.children.forEach(settle);
    }

    ids.forEach(settle);
  }

  /// `false` if one of the values is unknown.
  bool _modify(_Change change) {
    final shape = _at(change.text('id'));
    if (shape == null) return true;
    final json = {...shape.json};
    for (final operation in change.operations) {
      final keeps = operation.flag('ignore-touched');
      final still = operation.flag('ignore-geometry');
      switch (operation.text('type')) {
        case 'set':
          _set(
            shape,
            json,
            operation.attribute,
            operation.of('val'),
            keepsTouched: keeps,
            ignoresGeometry: still,
          );
        case 'assign':
          for (final MapEntry(:key, :value) in operation.values.entries) {
            if (sameJson(json[key], value)) continue;
            _set(
              shape,
              json,
              key,
              value,
              keepsTouched: keeps,
              ignoresGeometry: still,
            );
          }
        case 'set-touched':
          final touched = asStringList(operation.of('touched'));
          json.remove('touched');
          if (touched.isNotEmpty && json['shapeRef'] != null) {
            json['touched'] = touched;
          }
        case 'set-remote-synced':
          json.remove('remoteSynced');
          if (operation.flag('remote-synced') && json['shapeRef'] != null) {
            json['remoteSynced'] = true;
          }
        default:
          return false;
      }
    }
    _edits[shape.id] = Shape(json);
    return true;
  }

  /// `set-shape-attr` in `types/container.cljc`: parts of copies remember in
  /// what they deviate.
  static void _set(
    Shape shape,
    Json json,
    String key,
    Object? value, {
    required bool keepsTouched,
    required bool ignoresGeometry,
  }) {
    final before = json[key];
    if (value == null) {
      json.remove(key);
    } else {
      json[key] = value;
    }
    if (json['shapeRef'] == null || keepsTouched || key == 'positionData') {
      return;
    }
    final isContent = key == 'content';
    final group = geometryKeys.contains(key)
        ? geometryGroup
        : isContent
        ? contentGroup
        : syncGroups[key] ?? layoutGroups[key];
    if (group == null) return;
    final isGeometry =
        key != 'width' &&
        key != 'height' &&
        (group == geometryGroup || isContent && shape.isPathLike);
    if (isGeometry && ignoresGeometry) return;
    if (_isClose(before, value, isGeometry ? 1 : 0.001)) return;
    json['touched'] = {
      ...asStringList(json['touched']),
      group,
      if (isContent && shape.type == ShapeType.text)
        ...contentDiff(asJson(before), asJson(value)).groups,
    }.toList();
    json.remove('remoteSynced');
  }

  static bool _isClose(Object? a, Object? b, double limit) {
    if (a is num && b is num) return (a - b).abs() <= limit;
    if (a is List && b is List) {
      return a.length == b.length &&
          [
            for (final (index, item) in a.indexed)
              _isClose(item, b[index], limit),
          ].every((isClose) => isClose);
    }
    if (a is Map && b is Map) {
      return {
        ...a.keys,
        ...b.keys,
      }.every((key) => _isClose(a[key], b[key], limit));
    }
    return sameJson(a, b);
  }
}
