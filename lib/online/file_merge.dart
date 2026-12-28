import 'dart:convert';
import 'dart:typed_data';

import '../editor/history.dart';
import '../format/document_edit.dart';
import '../format/json_utils.dart';
import '../model/document.dart';
import '../model/shape.dart';

/// Takes own changes along to a state that someone else has saved in the
/// meantime.
///
/// Both start from the common state [base]. What only one side has changed
/// applies. If both changed the same attribute, the own one wins, as in Penpot
/// whoever saves last. What is deleted stays deleted.
class FileMerge {
  FileMerge({required this.base, required this.theirs, required this.fileId});

  final PenpotDocument base;
  final PenpotDocument theirs;
  final String fileId;

  /// Names of the layers for which both had changed the same thing in the last
  /// [merge].
  Set<String> get overruled => _overruled;
  Set<String> _overruled = {};

  /// The state of the others with the changes that [mine] has compared to
  /// [base].
  PenpotDocument merge(PenpotDocument mine) {
    _overruled = {};
    final entries = {...theirs.entries};
    for (final path in {...base.entries.keys, ...mine.entries.keys}) {
      final merged = _entry(path, mine.entries[path]);
      if (merged == null) {
        entries.remove(path);
      } else {
        entries[path] = merged;
      }
    }
    final result = PenpotDocument(
      name: theirs.name,
      pages: _pages(mine.pages),
      entries: entries,
      mediaToObject: {...mine.mediaToObject, ...theirs.mediaToObject},
    );
    return mine.name == base.name || mine.name == theirs.name
        ? result
        : renamedDocument(result, mine.name);
  }

  /// An earlier own state from the history, in the same way.
  HistoryStand carry(HistoryStand stand) {
    final overruled = _overruled;
    _overruled = {};
    final pages = _pages(stand.pages);
    _overruled = overruled;
    return (
      pages: pages,
      page: pages.firstWhere(
        (page) => page.id == stand.page.id && page.fileId == stand.page.fileId,
        orElse: () => pages.first,
      ),
      entries: {
        for (final MapEntry(:key, :value) in stand.entries.entries)
          key: _entry(key, value),
      },
    );
  }

  // --- Package entries ------------------------------------------------------

  /// Entry [path], which is [mine] here. `null` means deleted.
  Uint8List? _entry(String path, Uint8List? mine) {
    final was = base.entries[path];
    final now = theirs.entries[path];
    // Images from here have different names on the server. Own shapes still
    // mean the ones here.
    if (path.startsWith('objects/') || path.contains('/media/')) {
      return now ?? mine;
    }
    if (identical(was, mine) || mine == null && was == null) return now;
    if (mine == null) return null;
    if (now == null) return was == null ? mine : null;
    if (!path.endsWith('.json')) return mine;
    final merged = _json(path, _read(was), _read(mine)!, _read(now)!);
    return sameJson(merged, _read(now))
        ? now
        : utf8.encode(const JsonEncoder.withIndent('  ').convert(merged));
  }

  static Json? _read(Uint8List? bytes) =>
      bytes == null ? null : asJson(decodeJson(bytes));

  Json _json(String path, Json? was, Json mine, Json now) {
    if (path == 'manifest.json') {
      return {
        ...now,
        for (final key in const ['files', 'relations'])
          key: _list(was?[key], mine[key], now[key]),
        // The name comes last, see [merge].
      };
    }
    if (path.endsWith('/tokens-status.json')) {
      return sameJson(was, mine) ? now : mine;
    }
    final merged = _deep(was ?? const <String, dynamic>{}, mine, now) as Json;
    if (path == 'files/$fileId.json') {
      return {
        ...merged,
        'name': now['name'],
        'features': _order(
          asStringList(was?['features']),
          asStringList(mine['features']),
          asStringList(now['features']),
        ),
      };
    }
    if (path.endsWith('/tokens.json')) {
      const themes = r'$themes';
      const meta = r'$metadata';
      List<String> order(Json? json) =>
          asStringList(asJson(json?[meta])?['tokenSetOrder']);
      return {
        ...merged,
        themes: _list(was?[themes], mine[themes], now[themes]),
        meta: {
          ...?asJson(merged[meta]),
          'tokenSetOrder': _order(order(was), order(mine), order(now)),
        },
      };
    }
    return merged;
  }

  /// Goes through maps key by key. A token and a list count as a whole.
  static Object? _deep(Object? was, Object? mine, Object? now) {
    if (sameJson(was, mine)) return now;
    if (sameJson(was, now) || sameJson(mine, now)) return mine;
    if (mine is! Map ||
        now is! Map ||
        was is! Map? ||
        mine.containsKey(r'$value') ||
        now.containsKey(r'$value')) {
      return mine;
    }
    return <String, dynamic>{
      for (final key in {...now.keys, ...mine.keys})
        '$key': ?_deep(was?[key], mine[key], now[key]),
    };
  }

  /// Lists of maps with an identifier.
  static Object? _list(Object? was, Object? mine, Object? now) {
    Map<String, Json> byId(Object? list) => {
      for (final item in asJsonList(list)) '${item['id']}': item,
    };
    final a = byId(was);
    final b = byId(mine);
    final c = byId(now);
    if (b.containsKey('null') || c.containsKey('null') || c.isEmpty) {
      return _deep(was, mine, now);
    }
    return [
      for (final id in _order([...a.keys], [...b.keys], [...c.keys]))
        _deep(a[id], b[id] ?? a[id], c[id] ?? a[id]),
    ].nonNulls.toList();
  }

  /// Merges two orders. If no side has reordered anything, new things go behind
  /// their previous neighbor.
  static List<String> _order(
    List<String> was,
    List<String> mine,
    List<String> now,
  ) {
    if (sameJson(was, mine)) return now;
    if (sameJson(was, now)) return mine;
    final had = {...was};
    final ours = {...mine};
    final others = {...now};
    bool isGone(String id) =>
        had.contains(id) && (!ours.contains(id) || !others.contains(id));
    List<String> shared(List<String> list) => [
      for (final id in list)
        if (had.contains(id) && ours.contains(id) && others.contains(id)) id,
    ];
    final leads = !sameJson(shared(was), shared(mine));
    final (first, second) = leads ? (mine, now) : (now, mine);
    final result = [
      for (final id in first)
        if (!isGone(id)) id,
    ];
    final known = {...result};
    for (final (index, id) in second.indexed) {
      if (isGone(id) || !known.add(id)) continue;
      final before = second.take(index).toList().reversed;
      final neighbour = before.where(result.contains).firstOrNull;
      result.insert(neighbour == null ? 0 : result.indexOf(neighbour) + 1, id);
    }
    return result;
  }

  // --- Pages ----------------------------------------------------------------

  static (String, String) _key(PenpotPage page) => (page.fileId, page.id);

  late final Map<(String, String), PenpotPage> _was = {
    for (final page in base.pages) _key(page): page,
  };
  late final Map<(String, String), PenpotPage> _now = {
    for (final page in theirs.pages) _key(page): page,
  };

  final Map<(String, String), _PageMerge> _merges = {};

  /// States in the history share most of their pages.
  final Map<PenpotPage, PenpotPage?> _known = Map.identity();

  List<PenpotPage> _pages(List<PenpotPage> mine) {
    final own = {
      for (final page in mine)
        if (page.fileId == fileId) page.id: page,
    };
    final others = {
      for (final page in mine)
        if (page.fileId != fileId) _key(page): page,
    };
    List<String> ids(Iterable<PenpotPage> pages) => [
      for (final page in pages)
        if (page.fileId == fileId) page.id,
    ];
    final order = _order(ids(base.pages), [...own.keys], ids(theirs.pages));
    final pages = [
      for (final id in order)
        ?switch (own[id]) {
          final page? => _page(page),
          null => _now[(fileId, id)],
        },
      // Pages of libraries that came along.
      for (final page in theirs.pages)
        if (page.fileId != fileId) ?_foreign(page, others[_key(page)]),
      for (final page in mine)
        if (page.fileId != fileId &&
            !_was.containsKey(_key(page)) &&
            !_now.containsKey(_key(page)))
          page,
    ];
    // If someone else deleted everything that we still had.
    final result = pages.isEmpty ? theirs.pages : pages;
    return [
      for (final (index, page) in result.indexed)
        page.fileId != fileId || doubleOr(page.meta['index'], -1) == index
            ? page
            : page.withChanges(meta: {...page.meta, 'index': index}),
    ];
  }

  /// Page of a library, [now] for the others and [mine] here. Usually only one
  /// side has changed it, or nobody.
  PenpotPage? _foreign(PenpotPage now, PenpotPage? mine) {
    final was = _was[_key(now)];
    if (mine == null) return was == null ? now : null;
    if (identical(mine, was)) return now;
    if (identical(now, was)) return mine;
    return _page(mine);
  }

  PenpotPage? _page(PenpotPage mine) => _known.putIfAbsent(mine, () {
    final key = _key(mine);
    final was = _was[key];
    final now = _now[key];
    if (was == null) return now ?? mine;
    if (now == null) return null;
    final merge = _merges[key] ??= _PageMerge(was, now);
    final (page, overruled) = merge.run(mine);
    _overruled.addAll(overruled);
    return page;
  });
}

/// The same for a page. The state of the others is the basis, our changes go on
/// top.
class _PageMerge {
  _PageMerge(this.base, this.theirs);

  final PenpotPage base;
  final PenpotPage theirs;

  /// Everything that determines the position. All these values belong together.
  static const Set<String> _placing = {
    'x',
    'y',
    'width',
    'height',
    'selrect',
    'points',
    'transform',
    'transformInverse',
    'rotation',
    'flipX',
    'flipY',
    'proportion',
    'positionData',
  };

  /// Follows from the rest or is handled separately.
  static const Set<String> _structure = {
    'shapes',
    'parentId',
    'frameId',
    'touched',
    'positionData',
    'pageId',
  };

  (PenpotPage, Set<String>) run(PenpotPage mine) {
    final overruled = <String>{};
    final next = <String, Shape>{};
    final gone = <String>{};
    Shape? at(String id) => gone.contains(id) ? null : next[id] ?? theirs[id];

    final changed = [
      for (final shape in mine.changedSince(base))
        if (!sameJson(base[shape.id]?.json, shape.json)) shape,
    ];
    // What others created inside goes with what was deleted. What still exists
    // here stays where it is here.
    final rescued = <Shape>[];
    final own = {for (final shape in changed) shape.id};
    for (final shape in mine.goneSince(base)) {
      for (final inner in theirs.subtreeOf(shape.id)) {
        if (mine[inner.id] case final kept?) {
          if (!own.contains(kept.id)) rescued.add(kept);
        } else {
          gone.add(inner.id);
        }
      }
    }
    for (final shape in rescued) {
      final now = theirs[shape.id]!;
      next[shape.id] = gone.contains(now.parentId)
          ? now.patched({'parentId': shape.parentId})
          : now;
    }
    for (final shape in changed) {
      final was = base[shape.id];
      final now = theirs[shape.id];
      if (was == null) {
        // Its bytes are not in the package of the others.
        next[shape.id] = now ?? Shape(shape.json);
      } else if (now != null) {
        final merged = _shape(was, shape, now);
        if (merged.isOverruled) overruled.add(shape.name);
        next[shape.id] = merged.shape;
      }
    }

    // --- Tree ---------------------------------------------------------------

    /// Nearest ancestor that still exists.
    String home(String id) {
      var parent = at(id)!.parentId;
      while (at(parent) == null) {
        final further = (mine[parent] ?? base[parent])?.parentId;
        if (further == null || further == parent) return kRootId;
        parent = further;
      }
      // Both moved it elsewhere, and now it would be inside itself.
      final seen = {id};
      for (var above = parent; above != kRootId;) {
        if (!seen.add(above)) return theirs[id]?.parentId ?? kRootId;
        above = at(above)?.parentId ?? kRootId;
      }
      return parent;
    }

    final moved = <String>{};
    final parents = <String>{
      for (final id in gone) ?theirs[id]?.parentId,
      for (final shape in changed)
        if (!sameJson(base[shape.id]?.children, shape.children)) shape.id,
    };
    for (final shape in [...changed, ...rescued]) {
      final now = next[shape.id];
      if (now == null || now.isRoot) continue;
      final parent = home(shape.id);
      if (parent != now.parentId) {
        next[shape.id] = now.patched({'parentId': parent});
      }
      final old = theirs[shape.id]?.parentId;
      parents.addAll([parent, ?old]);
      if (old != parent || now.parentId != parent) moved.add(shape.id);
    }
    for (final id in parents) {
      final parent = at(id);
      if (parent == null) continue;
      final children = <String>{
        for (final child in FileMerge._order(
          base[id]?.children ?? const [],
          mine[id]?.children ?? base[id]?.children ?? const [],
          theirs[id]?.children ?? const [],
        ))
          if (at(child)?.parentId == id) child,
        // Moved here without the order naming it yet.
        for (final child in [...?theirs[id]?.children, ...moved])
          if (at(child)?.parentId == id) child,
      }.toList();
      if (!sameJson(children, parent.children)) {
        next[id] = parent.patched({'shapes': children});
      }
    }
    // What went into another board belongs to it with everything inside.
    void settle(String id) {
      final shape = at(id);
      if (shape == null || shape.isRoot) return;
      final parent = at(shape.parentId);
      final board = parent == null || parent.isRoot
          ? kRootId
          : parent.type == ShapeType.frame
          ? parent.id
          : parent.json['frameId'] ?? kRootId;
      if (shape.json['frameId'] != board) {
        next[id] = shape.patched({'frameId': board});
      }
      at(id)!.children.forEach(settle);
    }

    moved.forEach(settle);

    final meta = sameJson(base.meta, mine.meta)
        ? null
        : FileMerge._deep(base.meta, mine.meta, theirs.meta) as Json?;
    return (
      theirs.withChanges(
        changed: {
          for (final MapEntry(:key, :value) in next.entries)
            if (!identical(theirs[key], value) && !gone.contains(key))
              key: value,
        },
        removed: gone,
        meta: meta == null || sameJson(meta, theirs.meta) ? null : meta,
      ),
      overruled,
    );
  }

  static ({Shape shape, bool isOverruled}) _shape(
    Shape was,
    Shape mine,
    Shape now,
  ) {
    var isOverruled = false;
    final a = was.json;
    final b = mine.json;
    final c = now.json;
    final placing = {
      ..._placing,
      // For paths, the position is in the points too.
      if (mine.isPathLike) 'content',
    };
    bool differs(Json x, Json y, String key) => !sameJson(x[key], y[key]);
    final isMoved = placing.any((key) => differs(a, b, key));
    final result = {...c};
    for (final key in {...b.keys, ...a.keys}) {
      if (key == 'shapes' || key == 'pageId') continue;
      final isPlace = placing.contains(key);
      if (isPlace ? !isMoved : !differs(a, b, key)) continue;
      if (key == 'touched') {
        result[key] = {
          ...asStringList(c[key]),
          ...asStringList(b[key]),
        }.toList();
        continue;
      }
      final merged = isPlace ? b[key] : FileMerge._deep(a[key], b[key], c[key]);
      if (!_structure.contains(key) &&
          differs(a, c, key) &&
          differs(b, c, key)) {
        isOverruled = true;
      }
      if (merged == null) {
        result.remove(key);
      } else {
        result[key] = merged;
      }
    }
    return (
      shape: sameJson(result, c) ? now : Shape(result),
      isOverruled: isOverruled,
    );
  }
}
