import 'dart:ui';

import '../format/json_utils.dart';
import '../model/document.dart';
import '../model/shape.dart';
import 'components.dart';
import 'resize.dart';
import 'shape_factory.dart';
import 'swap.dart';
import 'sync.dart';

/// Gives the main component what is different on its copy [copyId] on [page].
/// Afterwards it looks like the copy, and the copy no longer deviates from it.
/// It can be in the library of another file. `null` if it does not exist.
///
/// The reverse of `syncCopies`, after `generate-sync-shape-inverse` in Penpot.
/// The caller then updates the other copies.
PenpotDocument? updateMain(
  PenpotDocument document,
  PenpotPage page,
  String copyId,
) {
  final main = findMain(document, '${page[copyId]?.json['componentId']}');
  return main == null
      ? null
      : _MainUpdate(document, page, copyId, main.page, main.shape.id).run();
}

typedef _Parents = ({Shape before, Shape after});

class _MainUpdate {
  _MainUpdate(
    this._document,
    this._copyPage,
    this.copyId,
    this._mainPage,
    this.mainId,
  );

  PenpotDocument _document;
  final PenpotPage _copyPage;
  final PenpotPage _mainPage;
  final String copyId;
  final String mainId;

  /// Page with the copy. Both can be the same.
  PenpotPage get _source => _document.latest(_copyPage);

  late final PageEdit _edit;

  /// Moves the copy to where the main component is.
  late final Offset _shift;

  /// The copy is only larger or smaller because its layout wants it that way.
  /// That is none of the main component's business.
  late final bool _isStretched;

  /// The whole copy is not inside another component itself.
  late final bool _isTop;

  /// New references for parts of the copy that did not exist in the main
  /// component yet.
  final Map<String, String> _references = {};
  final Set<String> _synced = {};

  static Set<String> _touchedOf(Shape shape) =>
      asStringList(shape.json['touched']).toSet();

  static bool _blank(Object? v) =>
      v == null || v == false || (v is List && v.isEmpty);

  static bool _same(Object? a, Object? b) =>
      sameJson(a, b) || (_blank(a) && _blank(b));

  PenpotDocument run() {
    _takeSwaps();
    final copy = _source[copyId]!;
    _edit = PageEdit(_document.latest(_mainPage));
    final main = _edit[mainId]!;
    _shift = main.selrect.topLeft - copy.selrect.topLeft;
    _isTop = copy.json['componentRoot'] == true;
    final gap =
        main.selrect.size.bottomRight(Offset.zero) -
        copy.selrect.size.bottomRight(Offset.zero);
    _isStretched =
        gap.distance > 0.01 && !_touchedOf(copy).contains(geometryGroup);
    _give(copy, main, null, const []);

    _document = _document.withPage(_edit.result);
    final page = _source;
    return _document.withPage(
      page.withShapes({
        for (final id in _synced)
          if (page[id] case final shape?) id: _settled(shape),
      }),
    );
  }

  /// [shape] from the copy, which no longer deviates from the template now.
  Shape _settled(Shape shape) {
    // Variants are named after their set, the copy's own name stays its own.
    final keepsName =
        shape.id == copyId &&
        _touchedOf(shape).contains('name-group') &&
        _edit[mainId]?.json['variantId'] != null;
    final reference = _references[shape.id];
    return shape.patched(
      {
        'shapeRef': ?reference,
        if (keepsName) 'touched': const ['name-group'],
        // Another component still holds the old state.
        if (!_isTop && (reference ?? shape.json['shapeRef']) != null)
          'remoteSynced': true,
      },
      remove: [
        if (!keepsName) 'touched',
        if (_isTop) 'remoteSynced',
        if (reference != null) 'componentRoot',
      ],
    );
  }

  // --- Swapped parts --------------------------------------------------------

  /// Parts that were swapped for another component in the copy are swapped in
  /// the main component too. Afterwards both match part by part again.
  void _takeSwaps() {
    final stuck = <String>{};
    while (true) {
      final pair = _nextSwap(
        _source[copyId]!,
        _document.latest(_mainPage)[mainId]!,
        stuck,
      );
      if (pair == null) return;
      final (mine, theirs) = pair;
      stuck.add(mine.id);
      final target = findMain(_document, '${mine.json['componentId']}');
      if (target == null) continue;
      final swapped = swapCopy(
        _document,
        _document.latest(_mainPage),
        theirs.id,
        target,
        keepsChanges: false,
      );
      _document = _document.withPage(swapped);
      final fresh = {
        for (final shape in swapped.subtreeOf(theirs.id))
          shape.json['shapeRef']: shape.id,
      };
      final page = _source;
      _document = _document.withPage(
        page.withShapes({
          for (final shape in page.subtreeOf(mine.id))
            if (fresh[shape.json['shapeRef']] case final reference?)
              shape.id: shape.patched({
                'shapeRef': reference,
                if (shape.id == mine.id)
                  'touched': [
                    for (final group in asStringList(shape.json['touched']))
                      if (!group.startsWith('swap-slot-')) group,
                  ],
              }),
        }),
      );
    }
  }

  (Shape, Shape)? _nextSwap(Shape inst, Shape main, Set<String> stuck) {
    final source = _source;
    final target = _document.latest(_mainPage);
    final children = [for (final id in inst.children) ?source[id]];
    final open = [for (final id in main.children) ?target[id]];
    for (final child in children) {
      final at = open.indexWhere((s) => s.id == child.json['shapeRef']);
      if (at < 0) continue;
      final found = _nextSwap(child, open.removeAt(at), stuck);
      if (found != null) return found;
    }
    for (final child in children) {
      if (stuck.contains(child.id) || swapSlotOf(child) == null) continue;
      for (final other in open) {
        if (fillsSlotOf(_document, child, other)) return (child, other);
      }
    }
    return null;
  }

  // --- Transferring ---------------------------------------------------------

  /// [parents] are the parents in the copy, already moved, and in the main
  /// component. [itemKeys] apply to elements of a layout.
  void _give(Shape inst, Shape main, _Parents? parents, List<String> itemKeys) {
    final placed = inst.translated(_shift.dx, _shift.dy);
    final next = _withAttrs(main, placed, parents, itemKeys);
    if (!identical(next, main)) _edit.changed[main.id] = next;
    _synced.add(inst.id);

    final open = {for (final id in main.children) id: ?_edit[id]};
    final keys = next.hasLayout ? layoutItemAttrs : const <String>[];
    final ids = <String, String>{};
    for (final id in inst.children) {
      final child = _source[id];
      if (child == null) continue;
      final match = open.remove(child.json['shapeRef']);
      if (match == null) {
        ids[id] = _adopt(child, next);
      } else {
        ids[id] = match.id;
        _give(child, match, (before: placed, after: next), keys);
      }
    }
    open.keys.forEach(_edit.remove);

    final cells = asJson(inst.json['layoutGridCells']);
    final grid = cells == null || !next.isGrid
        ? null
        : remappedCells(cells, ids);
    final order = ids.values.toList();
    final patch = {
      if (!sameJson(order, main.children)) 'shapes': order,
      if (grid != null && !sameJson(grid, next.json['layoutGridCells']))
        'layoutGridCells': grid,
    };
    if (patch.isNotEmpty) {
      _edit.changed[main.id] = (_edit[main.id] ?? next).patched(patch);
    }
  }

  Shape _withAttrs(
    Shape main,
    Shape inst,
    _Parents? parents,
    List<String> itemKeys,
  ) {
    final touched = _touchedOf(inst);
    final patch = <String, dynamic>{};
    void copy(String key) {
      if (!_same(main.json[key], inst.json[key])) patch[key] = inst.json[key];
    }

    for (final MapEntry(:key, value: group) in syncGroups.entries) {
      if (parents == null) {
        // How the copy sits in its parent is its own business.
        if (group == 'constraints-group' && !touched.contains(group)) continue;
        if (key == 'name' &&
            (!touched.contains(group) || main.json['variantId'] != null)) {
          continue;
        }
      }
      copy(key);
    }
    layoutContainerKeys.forEach(copy);
    itemKeys.forEach(copy);
    if (inst.isFlex) {
      for (final key in const ['layoutItemHSizing', 'layoutItemVSizing']) {
        if (const ['auto', 'fix'].contains(inst.json[key])) copy(key);
      }
    }

    final takesShape = !_isStretched || touched.contains(geometryGroup);
    if (takesShape) {
      final goal = _following(inst, parents);
      if (!sameGeometry(main, goal)) {
        for (final key in geometryKeys) {
          patch[key] = goal.json[key];
        }
        if (goal.isPathLike) {
          for (final key in const ['content', 'boolContent']) {
            patch[key] = goal.json[key];
          }
        }
        if (goal.type == ShapeType.text) {
          patch['positionData'] = goal.json['positionData'];
        }
      }
      if (parents != null) copy('type');
      if (inst.type == ShapeType.boolean || main.type == ShapeType.boolean) {
        copy('boolType');
      }
    }
    if (inst.type == ShapeType.text &&
        !sameJson(main.json['content'], inst.json['content'])) {
      patch['content'] = inst.json['content'];
      patch['positionData'] = takesShape ? inst.json['positionData'] : null;
    }
    _copyTokens(patch, main, inst, {
      for (final group in groupTokens.keys)
        if ((!group.startsWith('layout-item') ||
                itemKeys.any((key) => layoutGroups[key] == group)) &&
            (group != geometryGroup || takesShape))
          group,
    });

    // If this part is inside a copy within the main component itself, that copy
    // now deviates from its template.
    if (main.isCopy) {
      final theirs = asStringList(main.json['touched']);
      final merged = inst.json['remoteSynced'] == true
          ? theirs.where((group) => group.startsWith('swap-slot-')).toList()
          : {
              ...theirs,
              for (final group in touched)
                if (!group.startsWith('swap-slot-')) group,
            }.toList();
      if (merged.length != theirs.length) {
        patch['touched'] = merged.isEmpty ? null : merged;
      }
    }
    if (patch.isEmpty) return main;
    return main.patched(
      {for (final MapEntry(:key, :value) in patch.entries) key: ?value},
      remove: [
        for (final MapEntry(:key, :value) in patch.entries)
          if (value == null) key,
      ],
    );
  }

  /// Follows the parent if it has a different size in the main component.
  static Shape _following(Shape shape, _Parents? parents) {
    if (parents == null) return shape;
    final before = parents.before.points;
    final after = parents.after.points;
    final isSame = before.indexed.every(
      (entry) => (entry.$2 - after[entry.$1]).distance < 0.002,
    );
    if (isSame) return shape;
    final isFrame = parents.before.type == ShapeType.frame;
    final t = constraintTransform(
      child: shape.points,
      horizontal: horizontalConstraint(shape, parentIsFrame: isFrame),
      vertical: verticalConstraint(shape, parentIsFrame: isFrame),
      before: before,
      after: after,
    ).page;
    return shape.mapped(
      t,
      growType: shape.type == ShapeType.text
          ? shape.json['growType'] as String?
          : null,
    );
  }

  static void _copyTokens(
    Json patch,
    Shape main,
    Shape inst,
    Set<String> groups,
  ) {
    for (final key in const ['appliedTokens', 'tokenValues']) {
      final mine = asJson(inst.json[key]) ?? const {};
      final theirs = asJson(main.json[key]) ?? const {};
      if (mine.isEmpty && theirs.isEmpty) continue;
      final next = {...theirs};
      for (final group in groups) {
        for (final name in groupTokens[group] ?? const <String>[]) {
          if (mine[name] case final value?) {
            next[name] = value;
          } else {
            next.remove(name);
          }
        }
      }
      if (!sameJson(next, theirs)) patch[key] = next.isEmpty ? null : next;
    }
  }

  /// Creates [shape], which only exists in the copy, with its content in the
  /// main component below [parent] as well.
  String _adopt(Shape shape, Shape parent) {
    final page = _source;
    final all = page.subtreeOf(shape.id).toList();
    final ids = {for (final s in all) s.id: newId()};
    for (final s in all) {
      final id = ids[s.id]!;
      final above = s.id == shape.id ? parent.id : ids[s.parentId]!;
      final board = page[s.parentId];
      _edit.changed[id] = s
          .translated(_shift.dx, _shift.dy)
          .patched(
            {
              'id': id,
              'parentId': above,
              'frameId': s.id == shape.id
                  ? frameIdUnder(parent)
                  : board?.type == ShapeType.frame
                  ? above
                  : _edit[above]!.json['frameId'],
              if (s.json['shapes'] != null)
                'shapes': [for (final c in s.children) ?ids[c]],
              if (asJson(s.json['layoutGridCells']) case final cells?)
                'layoutGridCells': remappedCells(cells, ids),
            },
            remove: [
              'componentRoot',
              if (s.json['shapeRef'] == null) ...componentLinkKeys,
            ],
          );
      _references[s.id] = id;
      _synced.add(s.id);
    }
    return ids[shape.id]!;
  }
}
