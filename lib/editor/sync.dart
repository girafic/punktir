import 'dart:math' as math;
import 'dart:ui';

import '../format/json_utils.dart';
import '../model/document.dart';
import '../model/matrix2d.dart';
import '../model/path_data.dart';
import '../model/shape.dart';
import '../model/shape_map.dart';
import 'bools.dart';
import 'layout_attrs.dart';
import 'reflow.dart';
import 'resize.dart';
import 'shape_factory.dart';
import 'structure.dart';
import 'text_edit.dart';

/// Keeps copies of components up to date with their main component, by the
/// rules of `generate-sync-shape-direct` in Penpot: copies take over everything
/// except what is in their `touched`.
///
/// Unlike Penpot, the editor only syncs what has just changed on the main
/// component. Copies from old files that never quite matched it therefore do
/// not jump just because someone changes a color.

/// Attribute → group under which `touched` records a deviation. Geometry, text
/// and layout are added, see below.
const Map<String, String> syncGroups = {
  'name': 'name-group',
  'fills': 'fill-group',
  'hideFillOnExport': 'fill-group',
  'hidden': 'visibility-group',
  'blocked': 'modifiable-group',
  'growType': 'text-font-group',
  'strokes': 'stroke-group',
  'r1': 'radius-group',
  'r2': 'radius-group',
  'r3': 'radius-group',
  'r4': 'radius-group',
  'opacity': 'layer-effects-group',
  'blendMode': 'layer-effects-group',
  'shadow': 'shadow-group',
  'blur': 'blur-group',
  'backgroundBlur': 'blur-group',
  'maskedGroup': 'mask-group',
  'constraintsH': 'constraints-group',
  'constraintsV': 'constraints-group',
  'fixedScroll': 'constraints-group',
  'exports': 'exports-group',
  'grids': 'grids-group',
  'showContent': 'show-content',
};

/// Settings of a layout, each is a group of its own.
const List<String> layoutContainerKeys = [
  'layout',
  'layoutAlignContent',
  'layoutAlignItems',
  'layoutFlexDir',
  'layoutGap',
  'layoutGapType',
  'layoutJustifyContent',
  'layoutJustifyItems',
  'layoutWrapType',
  'layoutPadding',
  'layoutPaddingType',
  'layoutGridDir',
  'layoutGridRows',
  'layoutGridColumns',
];

/// Apply to an element in a layout.
const List<String> layoutItemAttrs = [
  'layoutItemMargin',
  'layoutItemMarginType',
  'layoutItemHSizing',
  'layoutItemVSizing',
  'layoutItemMaxH',
  'layoutItemMinH',
  'layoutItemMaxW',
  'layoutItemMinW',
  'layoutItemAbsolute',
  'layoutItemZIndex',
  'layoutItemAlignSelf',
];

final Map<String, String> layoutGroups = {
  for (final key in layoutContainerKeys.followedBy(layoutItemAttrs))
    key: layoutTouch(key),
};

const String geometryGroup = 'geometry-group';
const String contentGroup = 'content-group';

/// Everything that describes size, position and rotation.
const List<String> geometryKeys = [
  'selrect',
  'points',
  'x',
  'y',
  'width',
  'height',
  'rotation',
  'transform',
  'transformInverse',
  'flipX',
  'flipY',
  'proportion',
  'proportionLock',
];

/// Group → tokens that belong to its attributes.
const Map<String, List<String>> groupTokens = {
  'fill-group': ['fill'],
  'stroke-group': [
    'strokeColor',
    'strokeWidth',
    'strokeWidthTop',
    'strokeWidthRight',
    'strokeWidthBottom',
    'strokeWidthLeft',
  ],
  'radius-group': ['r1', 'r2', 'r3', 'r4'],
  'layer-effects-group': ['opacity'],
  'shadow-group': ['shadow'],
  geometryGroup: ['width', 'height', 'rotation', 'x', 'y'],
  contentGroup: [
    'fontSize',
    'fontFamily',
    'fontWeight',
    'letterSpacing',
    'lineHeight',
    'textCase',
    'textDecoration',
    'typography',
  ],
  'layout-gap': ['rowGap', 'columnGap'],
  'layout-padding': ['p1', 'p2', 'p3', 'p4'],
  'layout-item-margin': ['m1', 'm2', 'm3', 'm4'],
  'layout-item-max-h': ['layoutItemMaxH'],
  'layout-item-min-h': ['layoutItemMinH'],
  'layout-item-max-w': ['layoutItemMaxW'],
  'layout-item-min-w': ['layoutItemMinW'],
};

/// How many components may be nested, as in Penpot.
const int _maxDepth = 8;

/// Transfers what has changed on main components between [before] and [after]
/// to their copies in the same file.
PenpotDocument syncCopies(PenpotDocument before, PenpotDocument after) =>
    _syncAll(before, after, const {});

/// The same for new versions of the libraries [libraries]: copies in the other
/// files catch up. Like `sync-file` in Penpot, this syncs every affected copy
/// completely, not only in what is new. It keeps what it determines itself.
/// With [within] it is only about this file.
PenpotDocument syncLibraries(
  PenpotDocument before,
  PenpotDocument after,
  Set<String> libraries, {
  String? within,
}) => _syncAll(before, after, libraries, within: within);

/// Syncs all copies in the file [fileId] completely with the main components of
/// the library [source], even if it is not known what has changed there.
PenpotDocument syncFrom(
  PenpotDocument document,
  String fileId,
  String source,
) {
  final links = _Links(document);
  final next = _syncComponents(
    document,
    links.componentsIn(source),
    links,
    before: null,
    libraries: {source},
    within: fileId,
  );
  return _syncAll(document, next, const {}, links: links);
}

PenpotDocument _syncAll(
  PenpotDocument before,
  PenpotDocument after,
  Set<String> libraries, {
  _Links? links,
  String? within,
}) {
  var changed = changedComponents(before, after);
  if (changed.isEmpty) return after;
  if (links == null) {
    for (final page in before.pages) {
      _PageLinks.of(page, null);
    }
    links = _Links(after, before);
  }
  var stand = before;
  var document = after;
  // A copy can be inside another main component, then it continues with the
  // copies of that one.
  for (var depth = 0; depth < _maxDepth && changed.isNotEmpty; depth++) {
    final next = _syncComponents(
      document,
      changed,
      links,
      before: stand,
      libraries: libraries,
      within: within,
    );
    changed = changedComponents(document, next);
    stand = document;
    document = next;
  }
  return document;
}

/// Discards all deviations of the copy [id] from its main component. `null` if
/// that is not in the package.
PenpotPage? resetCopy(PenpotDocument document, PenpotPage page, String id) {
  final head = page[id];
  final main = head == null
      ? null
      : findShape(document, '${head.json['shapeRef']}');
  if (head == null || main == null) return null;
  final edit = PageEdit(page);
  _CopySync(document, edit, main.page, id, main.shape, null).run();
  return edit.result;
}

/// Shape [id] on one of the pages.
({PenpotPage page, Shape shape})? findShape(
  PenpotDocument document,
  String id,
) {
  for (final page in document.pages) {
    if (page[id] case final shape?) return (page: page, shape: shape);
  }
  return null;
}

/// Main component of [componentId] on one of the pages.
({PenpotPage page, Shape shape})? findMain(
  PenpotDocument document,
  String componentId,
) {
  for (final page in document.pages) {
    for (final shape in page.objects.having(ShapeTrait.mainComponent)) {
      if (shape.json['componentId'] == componentId) {
        return (page: page, shape: shape);
      }
    }
  }
  return null;
}

/// Components whose main component has changed in some way, with [within] only
/// those of this file.
Set<String> changedComponents(
  PenpotDocument before,
  PenpotDocument after, {
  String? within,
}) {
  final result = <String>{};
  if (identical(before, after)) return result;
  final old = {for (final page in before.pages) page.id: page};

  void add(Shape shape) {
    if (shape.isMainComponent) result.add('${shape.form.json['componentId']}');
  }

  for (final page in after.pages) {
    if (within != null && page.fileId != within) continue;
    final previous = old[page.id];
    if (previous == null || identical(previous, page)) continue;
    final changed = page.changedSince(previous);
    final ids = {for (final shape in changed) shape.id};
    for (final shape in changed) {
      add(shape);
      // Otherwise that one takes care of what is above.
      if (!ids.contains(shape.parentId)) {
        page.ancestorsOf(shape.id).forEach(add);
      }
    }
    for (final shape in page.goneSince(previous)) {
      add(shape);
      previous.ancestorsOf(shape.id).forEach(add);
    }
  }
  return result;
}

/// Where main components and their direct copies are.
///
/// Syncing does not create new ones, so the state from the start applies until
/// the end.
class _Links {
  /// What is known about the state [before] saves most of the work.
  _Links(PenpotDocument document, [PenpotDocument? before])
    : _pages = [
        for (final (i, page) in document.pages.indexed)
          (
            page,
            _PageLinks.of(
              page,
              before != null && i < before.pages.length
                  ? before.pages[i]
                  : null,
            ),
          ),
      ];

  final List<(PenpotPage, _PageLinks)> _pages;

  static _Spot _spot(PenpotPage page, String id) =>
      (fileId: page.fileId, pageId: page.id, id: id);

  /// Main component of [component].
  _Spot? mainOf(String component) {
    for (final (page, links) in _pages.reversed) {
      if (links.mains[component] case final id?) return _spot(page, id);
    }
    return null;
  }

  /// Heads of copies that refer directly to the shape [id].
  List<_Spot> copiesOf(String id) => [
    for (final (page, links) in _pages)
      for (final copy in links.copies[id] ?? const <String>[])
        _spot(page, copy),
  ];

  /// Components with their main component in the file [fileId].
  Set<String> componentsIn(String fileId) => {
    for (final (page, links) in _pages)
      if (page.fileId == fileId)
        for (final component in links.mains.keys)
          if (mainOf(component)?.fileId == fileId) component,
  };
}

/// The same for one page, only calculated anew if something about it changes.
class _PageLinks {
  _PageLinks(PenpotPage page) {
    for (final shape in page.objects.having(ShapeTrait.componentRoot)) {
      final id = shape.form.json['componentId'] as String;
      if (shape.isMainComponent) {
        mains[id] = shape.id;
      } else if (shape.form.json['shapeRef'] case final String reference) {
        copies.putIfAbsent(reference, () => []).add(shape.id);
      }
    }
  }

  static _PageLinks of(PenpotPage page, PenpotPage? before) {
    if (_known[page] case final known?) return known;
    final old = before == null ? null : _known[before];
    if (old != null &&
        before!.id == page.id &&
        before.fileId == page.fileId &&
        page.goneSince(before).every((shape) => !shape.isComponentRoot) &&
        page.changedSince(before).every((shape) {
          final was = before[shape.id];
          return was == null
              ? !shape.isComponentRoot
              : shape.movedSince(was) != null ||
                    const [
                      'componentId',
                      'mainInstance',
                      'shapeRef',
                    ].every((key) => shape.json[key] == was.json[key]);
        })) {
      return _known[page] = old;
    }
    return _known[page] = _PageLinks(page);
  }

  static final Expando<_PageLinks> _known = Expando();

  final Map<String, String> mains = {};
  final Map<String, List<String>> copies = {};
}

typedef _Spot = ({String fileId, String pageId, String id});

/// Copy and the main component it follows, with its page now and before the
/// change.
typedef _Pair = ({String copy, int depth, Shape main, _Change change});

/// Page of a main component before and after the change.
class _Change {
  _Change(this.before, this.after, {this.isForeign = false});

  /// Without the state before, every difference counts, in the structure too.
  final PenpotPage? before;
  final PenpotPage after;

  /// The main component is in a library. Every difference in the attributes
  /// counts then, even an old one.
  final bool isForeign;

  /// Changed shapes and everything above them. The rest is done before looking
  /// at it.
  late final Set<String> ids = _changedIds();

  Set<String> _changedIds() {
    final ids = <String>{};
    if (before case final before?) {
      for (final shape in after.changedSince(before)) {
        // Whoever is in there already is there with everything above.
        if (!ids.add(shape.id)) continue;
        for (final above in after.ancestorsOf(shape.id)) {
          if (!ids.add(above.id)) break;
        }
      }
    }
    return ids;
  }
}

/// Syncs all direct copies of [components], with [within] only those in this
/// file. Without [before] completely.
PenpotDocument _syncComponents(
  PenpotDocument document,
  Set<String> components,
  _Links links, {
  required PenpotDocument? before,
  required Set<String> libraries,
  String? within,
}) {
  PenpotPage? pageOf(PenpotDocument from, _Spot spot) => from.pages
      .where((p) => p.id == spot.pageId && p.fileId == spot.fileId)
      .firstOrNull;

  final work = <PenpotPage, List<_Pair>>{};
  final changes = <PenpotPage, _Change>{};
  for (final component in components) {
    final main = links.mainOf(component);
    if (main == null) continue;
    final source = pageOf(document, main);
    final old = before == null ? null : pageOf(before, main);
    final shape = source?[main.id];
    if (source == null ||
        shape == null ||
        before != null && old?[main.id] == null) {
      continue;
    }
    for (final spot in links.copiesOf(main.id)) {
      if (within != null && spot.fileId != within) continue;
      // Libraries arrive consistent, nothing needs to catch up there.
      final foreign = libraries.contains(main.fileId);
      if (foreign
          ? libraries.contains(spot.fileId)
          : spot.fileId != main.fileId) {
        continue;
      }
      final page = pageOf(document, spot);
      final head = page?[spot.id];
      if (page == null ||
          head == null ||
          head.json['componentId'] != component) {
        continue;
      }
      work.putIfAbsent(page, () => []).add((
        copy: head.id,
        depth: page.ancestorsOf(head.id).length,
        main: shape,
        change: changes.putIfAbsent(
          source,
          () => _Change(old, source, isForeign: foreign),
        ),
      ));
    }
  }

  var next = document;
  for (final MapEntry(key: page, value: pairs) in work.entries) {
    final edit = PageEdit(page);
    // From the inside out, so that swapped parts land in their place
    // afterwards.
    pairs.sort((a, b) => b.depth.compareTo(a.depth));
    for (final pair in pairs) {
      _CopySync(
        document,
        edit,
        pair.change.after,
        pair.copy,
        pair.main,
        pair.change,
      ).run();
    }
    final result = edit.result;
    if (!identical(result, page)) next = next.withPage(result);
  }
  return next;
}

/// Collected changes to a page.
class PageEdit {
  PageEdit(this.page);

  final PenpotPage page;
  final Map<String, Shape> changed = {};
  final Set<String> removed = {};

  Shape? operator [](String id) =>
      removed.contains(id) ? null : changed[id] ?? page[id];

  /// The shape itself and everything below it, the way it currently is.
  Iterable<Shape> subtreeOf(String id) sync* {
    final shape = this[id];
    if (shape == null) return;
    yield shape;
    for (final child in shape.children) {
      yield* subtreeOf(child);
    }
  }

  void remove(String id) {
    final ids = [for (final shape in subtreeOf(id)) shape.id];
    removed.addAll(ids.where(page.objects.containsKey));
    ids.forEach(changed.remove);
  }

  /// Page afterwards, with recalculated groups, boolean shapes and layouts.
  PenpotPage get result {
    if (changed.isEmpty && removed.isEmpty) return page;
    final next = page.withChanges(changed: changed, removed: removed);
    final fitted = <String, Shape>{};
    for (final shape in changed.values) {
      // Groups themselves count too, they can have lost children.
      final isGroup = shape.type == ShapeType.group;
      refitGroupsFrom(next, isGroup ? shape.id : shape.parentId, fitted);
    }
    return reflow(page, refreshBools(page, next.withShapes(fitted)));
  }
}

/// Syncs a copy, from its root [root] to the leaves.
class _CopySync {
  _CopySync(
    this.document,
    this.edit,
    this.source,
    String rootId,
    this.mainRoot,
    this.change,
  ) : root = edit[rootId]!;

  final PenpotDocument document;

  final PageEdit edit;

  /// Page of the main component.
  final PenpotPage source;
  final Shape root;
  final Shape mainRoot;

  /// What has changed on the main component. `null` resets the copy completely,
  /// with everything it determines itself.
  final _Change? change;

  bool get _reset => change == null;

  /// Whether every difference counts in the structure too.
  bool get _isWhole => change?.before == null;

  Map<String, Shape> get _changed => edit.changed;

  void run() => _sync(root, mainRoot, null, const []);

  /// [parents] are the parents of the copy before and after syncing, [itemKeys]
  /// the attributes that [inst] takes over as an element of a layout.
  void _sync(
    Shape inst,
    Shape main,
    ({Shape before, Shape after})? parents,
    List<String> itemKeys,
  ) {
    if (change case final change?
        when !change.isForeign && !change.ids.contains(main.id)) {
      if (parents == null ||
          _closePoints(parents.before.points, parents.after.points)) {
        return;
      }
    }
    final touched = _reset
        ? const <String>{}
        : asStringList(inst.json['touched']).toSet();
    final old = change?.before?[main.id];
    final target = _placed(main);
    // In a library the whole state counts, not only what is new.
    final known = (change?.isForeign ?? false) ? null : old;
    var next = _withAttrs(inst, target, known, touched, [
      ...itemKeys,
      if (main.isFlex)
        for (final key in const ['layoutItemHSizing', 'layoutItemVSizing'])
          if (const ['auto', 'fix'].contains(main.json[key])) key,
    ]);
    if (touched.contains(geometryGroup) && parents != null) {
      next = _following(next, parents);
    }
    if (_reset && inst.json['touched'] != null) {
      next = next.patched(const {}, remove: const ['touched']);
    }
    // The children need the new measures.
    if (!identical(next, inst)) _changed[inst.id] = next;

    final adopts = !touched.contains('shapes-group');
    final former = old?.children ?? const <String>[];
    final open = [for (final id in inst.children) ?edit[id]];
    final children = <String, String>{};
    final order = <String>[];
    for (final id in main.children) {
      final child = source[id];
      if (child == null) continue;
      final at = open.indexWhere((s) => s.json['shapeRef'] == id);
      final slot = at >= 0 || _reset
          ? -1
          : open.indexWhere((s) => fillsSlotOf(document, s, child));
      if (at < 0 && slot < 0) {
        if (adopts && !former.contains(id)) {
          order.add(children[id] = _adopt(child, next));
        }
        continue;
      }
      final match = open.removeAt(at < 0 ? slot : at);
      order.add(children[id] = match.id);
      // Penpot only syncs this in flex layouts, but it applies to grids too.
      final keys = main.hasLayout ? layoutItemAttrs : const <String>[];
      if (at >= 0) {
        _sync(match, child, (before: inst, after: next), keys);
      } else {
        _place(match, child, inst, next, target, keys);
      }
    }
    if (adopts && (_isWhole || !sameJson(former, main.children))) {
      for (final shape in open) {
        if (_isWhole || former.contains(shape.json['shapeRef'])) {
          edit.remove(shape.id);
        } else {
          // Never was part of the main component, stays next to its neighbor.
          final below = inst.children
              .take(inst.children.indexOf(shape.id))
              .toList();
          order.insert(order.lastIndexWhere(below.contains) + 1, shape.id);
        }
      }
      if (!sameJson(order, inst.children)) {
        next = next.patched({'shapes': order});
      }
    }
    if (_gridCells(main, next, children, touched) case final cells?) {
      next = next.patched({'layoutGridCells': cells});
    }
    if (!identical(next, inst)) _changed[inst.id] = next;
  }

  /// [shape] from the main component where it would lie in the copy.
  ///
  /// Where a copy lies is its own business. If someone rotated it, everything
  /// in it turns along.
  Shape _placed(Shape shape, {Shape? origin}) {
    final from = origin ?? mainRoot;
    final delta = root.selrect.topLeft - from.selrect.topLeft;
    final moved = delta == Offset.zero
        ? shape
        : shape.translated(delta.dx, delta.dy);
    if (!asStringList(root.json['touched']).contains(geometryGroup)) {
      return moved;
    }
    final turn = _linear(
      root.transform,
    ).multiply(_linear(from.transform).inverted());
    if (_closeMatrix(turn, Matrix2D.identity)) return moved;
    return moved
        .mapped(turn.around(root.selrect.center), growType: _growType(shape))
        .patched({
          'rotation': (shape.rotation + root.rotation - from.rotation) % 360,
        });
  }

  /// State before the change in the same place as [_placed].
  Shape _placedBefore(Shape shape) {
    final origin = change?.before?[mainRoot.id] ?? mainRoot;
    return _placed(shape, origin: origin);
  }

  static Matrix2D _linear(Matrix2D m) => Matrix2D(m.a, m.b, m.c, m.d, 0, 0);

  static String? _growType(Shape shape) =>
      shape.type == ShapeType.text ? shape.json['growType'] as String? : null;

  /// Follows the parent by its own constraints.
  Shape _following(Shape shape, ({Shape before, Shape after}) parents) {
    final t = _followTransform(shape, parents);
    return t == null ? shape : shape.mapped(t, growType: _growType(shape));
  }

  Matrix2D? _followTransform(
    Shape shape,
    ({Shape before, Shape after}) parents,
  ) {
    final before = parents.before.points;
    final after = parents.after.points;
    if (_closePoints(before, after)) return null;
    final isFrame = parents.before.type == ShapeType.frame;
    return constraintTransform(
      child: shape.points,
      horizontal: horizontalConstraint(shape, parentIsFrame: isFrame),
      vertical: verticalConstraint(shape, parentIsFrame: isFrame),
      before: before,
      after: after,
    ).page;
  }

  // --- Attributes ---------------------------------------------------------

  /// [inst] with the attributes of [main] that have changed since [old] and
  /// that it does not determine itself. The same instance if everything is
  /// right already.
  Shape _withAttrs(
    Shape inst,
    Shape main,
    Shape? old,
    Set<String> touched,
    List<String> itemKeys,
  ) {
    final patch = <String, dynamic>{};
    bool fresh(String key) =>
        old == null || !sameJson(old.json[key], main.json[key]);
    void copy(String key) {
      if (fresh(key) && !_same(key, inst, main)) patch[key] = main.json[key];
    }

    for (final MapEntry(:key, value: group) in syncGroups.entries) {
      if (!touched.contains(group)) copy(key);
    }
    for (final key in layoutContainerKeys.followedBy(itemKeys)) {
      if (!touched.contains(layoutGroups[key])) copy(key);
    }

    final keepsShape = touched.contains(geometryGroup);
    var goal = main;
    if (inst.type == ShapeType.text && touched.contains(contentGroup)) {
      goal = _withOwnSize(
        main,
        inst,
        grow: '${(patch['growType'] ?? inst.json['growType'])}',
      );
    }
    // Whether the main component has moved on the page is none of the copies'
    // business.
    final reshaped = old == null || !sameGeometry(_placedBefore(old), main);
    if (!keepsShape && reshaped && !sameGeometry(inst, goal)) {
      for (final key in geometryKeys) {
        patch[key] = goal.json[key];
      }
      if (goal.isPathLike) {
        for (final key in const ['content', 'boolContent']) {
          patch[key] = goal.json[key];
        }
      }
    }
    if (inst.type != main.type && !keepsShape && fresh('type')) {
      patch['type'] = main.json['type'];
    }
    if ((patch['type'] ?? inst.json['type']) != 'bool') {
      if (inst.json['boolType'] != null) patch['boolType'] = null;
    } else if (!touched.contains(contentGroup) &&
        main.json['boolType'] != null) {
      copy('boolType');
    }

    final ownText = touched.contains(contentGroup);
    if (inst.type == ShapeType.text && main.type == ShapeType.text) {
      final mine = asJson(inst.json['content']);
      final theirs = asJson(main.json['content']);
      final text = ownText && mine != null && theirs != null
          ? _mergedText(mine, theirs, touched)
          : theirs;
      if (fresh('content') && !sameJson(text, mine)) patch['content'] = text;
      if (patch.keys.any(const {'content', 'selrect', 'growType'}.contains)) {
        // The measured lines only apply as long as the copy has nothing of its
        // own.
        patch['positionData'] = ownText || keepsShape
            ? null
            : main.json['positionData'];
      }
    }

    if (fresh('appliedTokens')) {
      _copyTokens(patch, inst, main, old, touched, itemKeys);
    }
    if (inst.isComponentRoot && inst.json['shapeRef'] == main.id) {
      for (final key in const ['componentId', 'componentFile']) {
        if (fresh(key) && inst.json[key] != main.json[key]) {
          patch[key] = main.json[key];
        }
      }
    }
    if (patch.isEmpty) return inst;
    final next = inst.patched(
      {for (final MapEntry(:key, :value) in patch.entries) key: ?value},
      remove: [
        for (final MapEntry(:key, :value) in patch.entries)
          if (value == null) key,
      ],
    );
    return ownText && patch.containsKey('content') ? fitText(next) : next;
  }

  /// Own text brings its size along, as far as it comes from the content.
  static Shape _withOwnSize(Shape main, Shape inst, {required String grow}) {
    final own = inst.selrect.size;
    final size = Size(
      grow == 'auto-width' ? own.width : main.selrect.width,
      grow == 'auto-width' || grow == 'auto-height'
          ? own.height
          : main.selrect.height,
    );
    return size == main.selrect.size
        ? main
        : main.withLocalRect(main.selrect.topLeft & size, growType: grow);
  }

  void _copyTokens(
    Json patch,
    Shape inst,
    Shape main,
    Shape? old,
    Set<String> touched,
    List<String> itemKeys,
  ) {
    final former = asJson(old?.json['appliedTokens']) ?? const {};
    final mine = asJson(inst.json['appliedTokens']) ?? const {};
    final theirs = asJson(main.json['appliedTokens']) ?? const {};
    if (mine.isEmpty && theirs.isEmpty) return;
    final next = {...mine};
    for (final MapEntry(key: group, value: names) in groupTokens.entries) {
      if (touched.contains(group)) continue;
      if (group.startsWith('layout-item') &&
          !itemKeys.any((k) => layoutGroups[k] == group)) {
        continue;
      }
      for (final name in names) {
        if (old != null && former[name] == theirs[name]) continue;
        if (theirs[name] case final value?) {
          next[name] = value;
        } else {
          next.remove(name);
        }
      }
    }
    if (!sameJson(next, mine)) patch['appliedTokens'] = next;
  }

  bool _same(String key, Shape inst, Shape main) {
    final a = inst.json[key];
    final b = main.json[key];
    if (sameJson(a, b)) return true;
    // If it is not given, a default applies that depends on the place of the
    // shape.
    final isFrame = edit[inst.parentId]?.type == ShapeType.frame;
    if (key == 'constraintsH' && (a == null || b == null)) {
      return horizontalConstraint(inst, parentIsFrame: isFrame) ==
          horizontalConstraint(inst.patched({key: b}), parentIsFrame: isFrame);
    }
    if (key == 'constraintsV' && (a == null || b == null)) {
      return verticalConstraint(inst, parentIsFrame: isFrame) ==
          verticalConstraint(inst.patched({key: b}), parentIsFrame: isFrame);
    }
    // Missing, empty and turned off mean the same.
    bool blank(Object? v) =>
        v == null || v == false || (v is List && v.isEmpty);
    return blank(a) && blank(b);
  }

  // --- Structure ----------------------------------------------------------

  /// Copies [main] with its content as a child of [parent] into the copy.
  String _adopt(Shape main, Shape parent) {
    final ids = {for (final s in source.subtreeOf(main.id)) s.id: newId()};
    void add(Shape shape, String parentId, String frameId) {
      final id = ids[shape.id]!;
      _changed[id] = _placed(shape).patched(
        {
          'id': id,
          'parentId': parentId,
          'frameId': frameId,
          'shapeRef': shape.id,
          if (shape.json['shapes'] != null)
            'shapes': [for (final c in shape.children) ?ids[c]],
          if (asJson(shape.json['layoutGridCells']) case final cells?)
            'layoutGridCells': remappedCells(cells, ids),
        },
        remove: const [
          'touched',
          'mainInstance',
          'componentRoot',
          'remoteSynced',
        ],
      );
      for (final childId in shape.children) {
        if (source[childId] case final child?) {
          add(child, id, shape.type == ShapeType.frame ? id : frameId);
        }
      }
    }

    add(main, parent.id, frameIdUnder(parent));
    return ids[main.id]!;
  }

  /// Moves a swapped part to the place where [main] sits in the main component.
  /// Its content stays as it is.
  void _place(
    Shape inst,
    Shape main,
    Shape before,
    Shape after,
    Shape parentGoal,
    List<String> itemKeys,
  ) {
    final parents = (before: before, after: after);
    if (_followTransform(inst, parents) case final t?) {
      resizeTree((id) => edit[id], inst, t, _changed, touched: false);
    }
    final now = _changed[inst.id] ?? inst;
    final touched = asStringList(inst.json['touched']);
    if (!touched.contains(geometryGroup)) {
      final gap = after.selrect.topLeft - parentGoal.selrect.topLeft;
      final shift = _placed(main).selrect.topLeft + gap - now.selrect.topLeft;
      if (shift.distance > 0.002) {
        for (final shape in edit.subtreeOf(inst.id).toList()) {
          _changed[shape.id] = shape.translated(shift.dx, shift.dy);
        }
      }
    }
    final placed = _changed[inst.id] ?? inst;
    final attrs = {
      for (final key in itemKeys)
        if (!touched.contains(layoutGroups[key]) && !_same(key, placed, main))
          key: main.json[key],
    };
    if (attrs.isEmpty) return;
    _changed[inst.id] = placed.patched(
      attrs,
      remove: [
        for (final MapEntry(:key, :value) in attrs.entries)
          if (value == null) key,
      ],
    );
  }

  /// Cells of the main component with the children of the copy. `null` if there
  /// is nothing to do.
  Json? _gridCells(
    Shape main,
    Shape inst,
    Map<String, String> ids,
    Set<String> touched,
  ) {
    final cells = asJson(main.json['layoutGridCells']);
    if (change?.before?[main.id] case final old? when !change!.isForeign) {
      if (sameJson(old.json['layoutGridCells'], cells)) return null;
    }
    if (!main.isGrid ||
        !inst.isGrid ||
        cells == null ||
        touched.contains('layout-grid-cells')) {
      return null;
    }
    final next = remappedCells(cells, ids);
    return sameJson(next, inst.json['layoutGridCells']) ? null : next;
  }
}

/// Whether [a] and [b] lie in the same place with the same size and rotation.
bool sameGeometry(Shape a, Shape b) =>
    _closePoints(a.points, b.points) &&
    _closePoints(_corners(a.selrect), _corners(b.selrect)) &&
    _closeMatrix(a.transform, b.transform) &&
    _closePath(a.pathData, b.pathData);

List<Offset> _corners(Rect r) => [r.topLeft, r.bottomRight];

bool _closePoints(List<Offset> a, List<Offset> b) =>
    a.length == b.length &&
    a.indexed.every((entry) => (entry.$2 - b[entry.$1]).distance < 0.002);

bool _closeMatrix(Matrix2D a, Matrix2D b) {
  final parts = [a.a - b.a, a.b - b.b, a.c - b.c, a.d - b.d];
  return parts.every((d) => d.abs() < 1e-4);
}

bool _closePath(PathData? a, PathData? b) {
  if (a == null || b == null) return a == b;
  if (a.segments.length != b.segments.length) return false;
  for (final (i, x) in a.segments.indexed) {
    final y = b.segments[i];
    final off = [
      x.x - y.x,
      x.y - y.y,
      x.c1x - y.c1x,
      x.c1y - y.c1y,
      x.c2x - y.c2x,
      x.c2y - y.c2y,
    ];
    if (x.type != y.type || off.map((d) => d.abs()).reduce(math.max) > 0.01) {
      return false;
    }
  }
  return true;
}

/// Cells of a grid with other shapes in them, by [ids].
Json remappedCells(Json cells, Map<String, String> ids) => {
  for (final MapEntry(key: id, value: cell) in cells.entries)
    id: switch (asJson(cell)) {
      final json? => {
        ...json,
        'shapes': [for (final s in asStringList(json['shapes'])) ?ids[s]],
      },
      _ => cell,
    },
};

/// Layer that a swapped part replaces, from `swap-slot-<id>` in `touched`.
String? swapSlotOf(Shape shape) {
  const prefix = 'swap-slot-';
  for (final group in asStringList(shape.json['touched'])) {
    if (group.startsWith(prefix)) return group.substring(prefix.length);
  }
  return null;
}

/// Layer that [shape] stands for, even if the template was already swapped.
/// `find-swap-slot` in Penpot.
String? slotOf(PenpotDocument document, Shape shape, [int depth = 0]) {
  if (swapSlotOf(shape) case final slot?) return slot;
  final reference = shape.json['shapeRef'];
  if (reference is! String || depth > _maxDepth) return null;
  final next = findShape(document, reference)?.shape;
  if (next == null) return null;
  return swapSlotOf(next) ??
      (next.isMainComponent ? shape.id : slotOf(document, next, depth + 1));
}

/// Whether [inst] in a copy was swapped into the place of [main].
bool fillsSlotOf(PenpotDocument document, Shape inst, Shape main) {
  if (!inst.isComponentRoot) return false;
  final slot = slotOf(document, inst);
  return slot != null && (slot == main.id || slot == slotOf(document, main));
}

// --- Text --------------------------------------------------------------------

/// Text of a copy after switching to another variant. [mine] is the text
/// before, [origin] the old and [theirs] the new text of the template. Own
/// words or an own style stay, as far as the templates are alike there.
/// `switch-text-change-value` in Penpot.
Json switchedText(Json mine, Json theirs, Json origin, Set<String> touched) {
  final groups = contentDiff(origin, theirs).groups;
  final sameWords = !groups.contains('text-content-text');
  final sameStyle = !groups.contains('text-content-attribute');
  final myStyle = _uniformStyle(mine);
  final theirStyle = _uniformStyle(theirs);
  if (groups.contains('text-content-structure')) {
    return myStyle != null &&
            theirStyle != null &&
            sameJson(_uniformStyle(origin), theirStyle)
        ? _styled(theirs, myStyle)
        : theirs;
  }
  if (sameWords && sameStyle) return mine;
  if (!sameWords && !sameStyle) return theirs;
  if (touched.contains('text-content-structure')) {
    if (myStyle == null || theirStyle == null) return theirs;
    return sameWords ? _styled(mine, theirStyle) : _styled(theirs, myStyle);
  }
  if (sameWords && touched.contains('text-content-text')) {
    return _withWords(theirs, mine);
  }
  if (sameStyle && touched.contains('text-content-attribute')) {
    return _withWords(mine, theirs);
  }
  return theirs;
}

/// Combines the text of a copy with that of its main component: if only the
/// words were changed, the style follows, and vice versa. `text-change-value`
/// in Penpot.
Json _mergedText(Json mine, Json theirs, Set<String> touched) {
  final words = touched.contains('text-content-text');
  final styles = touched.contains('text-content-attribute');
  final myStyle = _uniformStyle(mine);
  final theirStyle = _uniformStyle(theirs);
  final uniform = myStyle != null && theirStyle != null;

  if (words && styles) return mine;
  if (touched.contains('text-content-structure')) {
    return !styles && uniform ? _styled(mine, theirStyle) : mine;
  }
  if (words) return _withWords(theirs, mine);
  if (styles) {
    if (!contentDiff(mine, theirs).groups.contains('text-content-structure')) {
      return _withWords(mine, theirs);
    }
    return uniform ? _styled(theirs, myStyle) : mine;
  }
  return theirs;
}

const Set<String> _nodeKeys = {'text', 'type', 'key', 'children'};

Json _styleOf(Json node) => {
  for (final MapEntry(:key, :value) in node.entries)
    if (!_nodeKeys.contains(key)) key: value,
};

/// Style of the text, if the same one applies everywhere.
Json? _uniformStyle(Json content) {
  final sets = asJsonList(content['children']);
  final paragraphs = sets.isEmpty
      ? const <Json>[]
      : asJsonList(sets.first['children']);
  if (paragraphs.isEmpty) return null;
  final style = _styleOf(paragraphs.first);
  bool fits(Json node) {
    final own = _styleOf(node);
    return (own.isEmpty || sameJson(own, style)) &&
        asJsonList(node['children']).every(fits);
  }

  return sets.every(fits) ? style : null;
}

Json _styled(Json node, Json style) => {
  for (final MapEntry(:key, :value) in node.entries)
    key: key == 'children'
        ? [for (final child in asJsonList(value)) _styled(child, style)]
        : _nodeKeys.contains(key)
        ? value
        : style[key] ?? value,
};

/// [style] with the words from [words], span by span.
Json _withWords(Json style, Json words) {
  final texts = asJsonList(words['children']);
  return {
    for (final MapEntry(:key, :value) in style.entries)
      key: switch (key) {
        'text' => words['text'] ?? value,
        'children' => [
          for (final (i, child) in asJsonList(value).indexed)
            if (i < texts.length) _withWords(child, texts[i]),
        ],
        _ => value,
      },
  };
}
