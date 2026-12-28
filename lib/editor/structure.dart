import 'dart:math' as math;

import '../format/json_utils.dart';
import '../l10n/l10n.dart';
import '../model/document.dart';
import '../model/shape.dart';
import '../model/shape_map.dart';
import 'flex_layout.dart';
import 'grid_cells.dart';
import 'shape_factory.dart';
import 'text_outline.dart';

/// Rebuilding the layer tree: adjust groups, reorder, move elsewhere.
///
/// Pure functions on [PenpotPage]. Selection and history are in
/// `EditorController`.

/// Fits the group [groupId] and all groups above it to their children. Boards
/// keep their size. [changed] takes precedence over [base].
void refitGroupsFrom(
  PenpotPage base,
  String groupId,
  Map<String, Shape> changed,
) {
  var group = changed[groupId] ?? base[groupId];
  while (group != null && group.type == ShapeType.group) {
    // For mask groups only the mask counts.
    final ids = group.isMaskedGroup ? group.children.take(1) : group.children;
    changed[group.id] = group.fittedTo([
      for (final childId in ids)
        ...?(changed[childId] ?? base[childId])?.points,
    ]);
    group = changed[group.parentId] ?? base[group.parentId];
  }
}

/// Adjust groups above changed shapes.
void refitGroupsAround(PenpotPage base, Map<String, Shape> changed) {
  for (final id in changed.keys.toList()) {
    // Moved children of moved parents are already right. And a group that was
    // already adjusted here knows all changed siblings.
    if (changed.containsKey(base[id]!.parentId)) continue;
    refitGroupsFrom(base, base[id]!.parentId, changed);
  }
}

/// Groups, boolean shapes and variant sets that are left without children,
/// across several levels too.
///
/// [leaving] are shapes that leave their parent. [keep] stays, even if it
/// becomes empty.
Set<String> emptiedGroups(
  PenpotPage page,
  Set<String> leaving, {
  String? keep,
}) {
  final emptied = <String>{};
  bool gone(String id) => leaving.contains(id) || emptied.contains(id);
  for (final id in leaving) {
    for (final ancestor in page.ancestorsOf(id)) {
      // A component stays even when empty, its library entry refers to it.
      final isGroup =
          ancestor.type == ShapeType.group ||
          ancestor.type == ShapeType.boolean ||
          ancestor.isVariantContainer;
      if (!isGroup || ancestor.isComponentRoot || ancestor.id == keep) break;
      if (!ancestor.children.every(gone)) break;
      emptied.add(ancestor.id);
    }
  }
  return emptied;
}

/// The shapes in painting order, from back to front.
List<Shape> inPaintOrder(PenpotPage page, Set<String> ids) {
  if (ids.isEmpty) return [];
  final result = <Shape>[];
  void visit(Shape parent, bool Function(String id) leads) {
    for (final id in parent.children) {
      final shape = page[id];
      if (shape == null) continue;
      if (ids.contains(id)) result.add(shape);
      if (leads(id)) visit(shape, leads);
    }
  }

  // Only where one of them is, the rest can be tens of thousands.
  final above = {
    for (final id in ids)
      for (final ancestor in page.ancestorsOf(id)) ancestor.id,
  };
  visit(page.root, above.contains);
  if (result.length == ids.length) return result;
  // The parts of a copied page do not always know where they are.
  result.clear();
  visit(page.root, (_) => true);
  return result;
}

/// Why [shape] may not land in [parent], otherwise `null`. Also applies to
/// reordering if [parent] is already the current home.
///
/// Based on `valid-move?` from Penpot.
String? relocateBlocker(PenpotPage page, Shape shape, Shape parent) {
  final home = page[shape.parentId];
  if (home == null || shape.isRoot) return tr('cannot be moved');
  final above = page.ancestorsOf(shape.id).toList();
  final target = parent.isRoot
      ? const <Shape>[]
      : [parent, ...page.ancestorsOf(parent.id)];

  if (shape.blocked) return tr('locked');
  if (target.any((s) => s.blocked)) return tr('the target is locked');
  if (!parent.isRoot && !parent.isContainer) {
    return tr('the target cannot contain anything');
  }
  if (target.any((s) => s.id == shape.id)) return tr('the target is inside it');
  if (above.any((s) => s.isCopy)) return tr('part of a component copy');
  if (target.any((s) => s.isCopy)) return tr('the target is a component copy');

  if (home.id == parent.id) {
    // The bottom layer of a mask group is its mask.
    if (home.isMaskedGroup && home.children.first == shape.id) {
      return tr('it is the mask of the group');
    }
    return null;
  }

  if (parent.isVariantContainer && !shape.isMainComponent) {
    return tr('a component with variants can only contain main components');
  }
  final subtree = page.subtreeOf(shape.id).toList();
  if (target.any((s) => s.type == ShapeType.boolean)) {
    if (subtree.any((s) => s.type == ShapeType.frame)) {
      return tr('boards do not fit into a boolean shape');
    }
    for (final inner in subtree) {
      if (inner.type != ShapeType.text) continue;
      if (textOutlineBlocker(inner) case final reason?) return reason;
    }
  }
  final components = {for (final s in target) ?s.json['componentId']};
  if (components.isNotEmpty) {
    if (subtree.any((s) => s.isMainComponent || s.isVariantContainer)) {
      return tr('contains a main component');
    }
    if (subtree.any((s) => components.contains(s.json['componentId']))) {
      return tr('a component cannot contain itself');
    }
  }
  return null;
}

/// Keys that only apply within a layout, like `remove-layout-item-data` in
/// Penpot.
const List<String> layoutItemKeys = [
  'layoutItemMargin',
  'layoutItemMarginType',
  'layoutItemMaxH',
  'layoutItemMinH',
  'layoutItemMaxW',
  'layoutItemMinW',
  'layoutItemAlignSelf',
  'layoutItemAbsolute',
  'layoutItemZIndex',
];

/// Moves [ids] into [parentId], to position [index] of its current children, to
/// the very top if not given. Their order among each other stays.
///
/// Position and size do not change here, in layouts `reflow` calculates
/// afterwards. In a grid they go from [cell] on, or into the next free cells if
/// it is not given. Corresponds to `generate-relocate` in Penpot for everything
/// that [relocateBlocker] allows.
PenpotPage relocateShapes(
  PenpotPage page,
  Set<String> ids,
  String parentId, {
  int? index,
  ({int row, int column})? cell,
}) {
  final moved = inPaintOrder(page, ids);
  final parent = page[parentId]!;
  if (moved.isEmpty) return page;
  final arrivals = [
    for (final shape in moved)
      if (shape.parentId != parentId) shape,
  ];

  final leaving = {for (final shape in arrivals) shape.id};
  final emptied = emptiedGroups(page, leaving, keep: parentId);
  final gone = {for (final shape in moved) shape.id, ...emptied};

  // New home. The mask of a mask group always stays at the very bottom.
  final at = math.max(
    index ?? parent.children.length,
    parent.isMaskedGroup ? 1 : 0,
  );
  final children = [
    for (final id in parent.children.take(at))
      if (!gone.contains(id)) id,
    for (final shape in moved) shape.id,
    for (final id in parent.children.skip(at))
      if (!gone.contains(id)) id,
  ];
  if (arrivals.isEmpty &&
      cell == null &&
      _sameOrder(children, parent.children)) {
    return page;
  }
  final adopting = parent.patched({'shapes': children});
  final changed = <String, Shape>{
    parentId: cell == null
        ? adopting
        // The topmost element goes into the first cell.
        : editGrid(adopting, (plan) {
            plan.push(
              [for (final s in moved.reversed) s.id],
              cell.row,
              cell.column,
            );
          }),
  };

  // Old home.
  final losers = {
    for (final id in [...leaving, ...emptied]) page[id]!.parentId,
  }..removeAll({...emptied, parentId});
  for (final id in losers) {
    final old = page[id]!;
    changed[id] = old.patched({
      'shapes': [
        for (final child in old.children)
          if (!gone.contains(child)) child,
      ],
      // Without its mask, a mask group becomes a normal group.
      if (old.isMaskedGroup && gone.contains(old.children.first))
        'maskedGroup': false,
    });
  }

  for (final shape in arrivals) {
    _adopt(page, shape, parent, changed);
  }
  Shape? now(String id) =>
      emptied.contains(id) ? null : changed[id] ?? page[id];
  admitToLayout(leaving, parentId, now, changed);
  for (final id in losers) {
    if (now(id) case final old? when old.hasLayout) {
      changed[id] = unhugged(old, flowOf(old, now));
    }
  }
  for (final id in [...losers, parentId]) {
    refitGroupsFrom(page, id, changed);
  }
  return page.withChanges(changed: changed, removed: emptied);
}

/// Removes [doomed] with all references to it. [changed] are changes that go
/// along in the same step.
PenpotPage removeShapes(
  PenpotPage page,
  Set<String> doomed, {
  Map<String, Shape> changed = const {},
}) {
  final next = {...changed};
  final parents = <String>{};
  for (final id in doomed) {
    final parentId = page[id]!.parentId;
    final parent = next[parentId] ?? page[parentId];
    if (parent == null || doomed.contains(parentId) || !parents.add(parentId)) {
      continue;
    }
    // Without its mask, a mask group becomes a normal group.
    final lostMask =
        parent.isMaskedGroup && doomed.contains(parent.children.first);
    next[parentId] = parent.patched({
      'shapes': [
        for (final child in parent.children)
          if (!doomed.contains(child)) child,
      ],
      if (lostMask) 'maskedGroup': false,
    });
  }
  Shape? at(String id) => doomed.contains(id) ? null : next[id] ?? page[id];
  for (final id in parents) {
    if (at(id) case final old? when old.hasLayout) {
      next[id] = unhugged(old, flowOf(old, at));
    }
    refitGroupsFrom(page, id, next);
  }
  for (final original in page.objects.having(ShapeTrait.interactions)) {
    if (doomed.contains(original.id)) continue;
    final interactions = asJsonList(original.json['interactions']);
    final kept = [
      for (final i in interactions)
        if (!doomed.contains(i['destination'])) i,
    ];
    if (kept.length == interactions.length) continue;
    next[original.id] = (next[original.id] ?? original).patched({
      'interactions': kept,
    });
  }
  return page.withChanges(
    changed: next,
    removed: doomed,
    meta: _metaWithout(page.meta, doomed),
  );
}

/// Guides and flows of deleted boards, `null` without a change.
Json? _metaWithout(Json meta, Set<String> doomed) {
  Json? result;
  for (final (key, reference) in const [
    ('guides', 'frameId'),
    ('flows', 'startingFrame'),
  ]) {
    final entries = asJson(meta[key]);
    if (entries == null) continue;
    final kept = {
      for (final MapEntry(key: id, value: entry) in entries.entries)
        if (!doomed.contains(asJson(entry)?[reference])) id: entry,
    };
    if (kept.length != entries.length) {
      result = {...(result ?? meta), key: kept};
    }
  }
  return result;
}

// --- Groups -----------------------------------------------------------------

/// Parent of the group that would be made of [ids]: that of the bottom element,
/// like `prepare-create-group` in Penpot.
Shape? groupParent(PenpotPage page, Set<String> ids) {
  final lowest = inPaintOrder(page, ids).firstOrNull;
  return lowest == null ? null : page[lowest.parentId];
}

/// Combines [ids] in a new group with the ID [groupId]. With [masked], the
/// bottom element becomes the mask.
PenpotPage groupShapes(
  PenpotPage page,
  Set<String> ids, {
  required String groupId,
  bool masked = false,
}) {
  final parent = groupParent(page, ids)!;
  // Directly above the topmost element that already lies there.
  final at = parent.children.lastIndexWhere(ids.contains) + 1;
  final group = createGroup(
    id: groupId,
    name: masked ? 'Mask' : 'Group',
    rect: Shape.boundsOf([for (final id in ids) ...page[id]!.points]),
    parent: parent,
  );
  final prepared = page.withShapes({
    groupId: group,
    parent.id: editGrid(
      parent.patched({
        'shapes': [
          ...parent.children.take(at),
          groupId,
          ...parent.children.skip(at),
        ],
      }),
      (plan) => plan.replace(ids, groupId),
    ),
  });
  final grouped = relocateShapes(prepared, ids, groupId, index: 0);
  return masked ? withMask(grouped, groupId, masked: true) : grouped;
}

/// Toggles the mask of a group and adjusts its frame.
PenpotPage withMask(PenpotPage page, String groupId, {required bool masked}) {
  final changed = {
    groupId: page[groupId]!.patched({'maskedGroup': masked}),
  };
  refitGroupsFrom(page, groupId, changed);
  return page.withShapes(changed);
}

/// Why [shape] cannot be dissolved, otherwise `null`.
String? dissolveBlocker(PenpotPage page, Shape shape) {
  if (!shape.isContainer) return tr('it is not a group');
  if (shape.children.isEmpty) return tr('it is empty');
  if (shape.blocked) return tr('locked');
  if (shape.isComponentRoot) return tr('it is a component');
  final above = page.ancestorsOf(shape.id).toList();
  if (shape.isCopy || above.any((s) => s.isCopy)) {
    return tr('part of a component copy');
  }
  return null;
}

/// Dissolves a group, a boolean shape or a board. The content takes its place.
PenpotPage dissolveShape(PenpotPage page, String id) {
  final shape = page[id]!;
  final parent = page[shape.parentId]!;
  final next = relocateShapes(
    page.withShapes({
      // Distances and alignment only applied in this layout.
      if (shape.hasLayout)
        for (final childId in shape.children)
          if (page[childId] case final child?) childId: withoutItemData(child),
      if (parent.isGrid)
        parent.id: editGrid(
          parent,
          (plan) => plan.replace([id], shape.children.last),
        ),
    }),
    shape.children.toSet(),
    parent.id,
    index: parent.children.indexOf(id) + 1,
  );
  // Empty groups are already gone, boards and boolean shapes not yet.
  return next[id] == null ? next : removeShapes(next, {id});
}

enum StackOrder { front, forward, backward, back }

/// New order of the children of [parent] if [ids] move in the layer order. The
/// mask of a mask group stays at the very bottom.
List<String> reorderChildren(Shape parent, Set<String> ids, StackOrder order) {
  final pinned = parent.isMaskedGroup ? 1 : 0;
  final fixed = parent.children.take(pinned);
  final free = parent.children.skip(pinned).toList();
  final picked = [
    for (final id in free)
      if (ids.contains(id)) id,
  ];
  final rest = [
    for (final id in free)
      if (!ids.contains(id)) id,
  ];
  void swap(int a, int b) {
    if (!ids.contains(free[a]) || ids.contains(free[b])) return;
    final id = free[a];
    free[a] = free[b];
    free[b] = id;
  }

  switch (order) {
    case StackOrder.front:
      return [...fixed, ...rest, ...picked];
    case StackOrder.back:
      return [...fixed, ...picked, ...rest];
    // Starting at the destination, so that a multiple selection moves together.
    case StackOrder.forward:
      for (var i = free.length - 2; i >= 0; i--) {
        swap(i, i + 1);
      }
    case StackOrder.backward:
      for (var i = 1; i < free.length; i++) {
        swap(i, i - 1);
      }
  }
  return [...fixed, ...free];
}

bool _sameOrder(List<String> a, List<String> b) {
  if (a.length != b.length) return false;
  for (var i = 0; i < a.length; i++) {
    if (a[i] != b[i]) return false;
  }
  return true;
}

/// Adapts [shape] and everything below it to the new parent.
void _adopt(
  PenpotPage page,
  Shape shape,
  Shape parent,
  Map<String, Shape> changed,
) {
  final frameId = frameIdUnder(parent);

  // Everything up to and including the next board points to the new board.
  void reframe(Shape node) {
    changed[node.id] = node.patched({'frameId': frameId});
    if (node.type == ShapeType.frame) return;
    for (final id in node.children) {
      final child = page[id];
      if (child != null) reframe(child);
    }
  }

  reframe(shape);
  changed[shape.id] = settled(
    changed[shape.id]!.patched({'parentId': parent.id}),
    parent,
  );
  _reroot(page, shape, parent, changed);
}

/// Adapts the attributes of [shape] that only make sense with regard to
/// [parent].
Shape settled(Shape shape, Shape parent, {bool resetConstraints = true}) {
  final inBoard = parent.type == ShapeType.frame;
  final next = shape.patched(
    {
      if (resetConstraints && !parent.isRoot)
        'constraintsH': inBoard ? 'left' : 'scale',
      if (resetConstraints && !parent.isRoot)
        'constraintsV': inBoard ? 'top' : 'scale',
      // Nested boards are not screens of their own in the viewer.
      if (shape.type == ShapeType.frame && inBoard && !parent.isRoot)
        'hideInViewer': true,
    },
    remove: [
      if (parent.isRoot) ...const ['constraintsH', 'constraintsV'],
    ],
  );
  return parent.hasLayout ? next : withoutItemData(next);
}

/// Removes what only applies in a layout, like `remove-layout-item-data`.
Shape withoutItemData(Shape shape) => shape.patched(
  const {},
  remove: [
    ...layoutItemKeys,
    if (!shape.hasLayout || shape.json['layoutItemHSizing'] == 'fill')
      'layoutItemHSizing',
    if (!shape.hasLayout || shape.json['layoutItemVSizing'] == 'fill')
      'layoutItemVSizing',
  ],
);

/// New children [ids] of [parentId] that want to fill the space get a fixed
/// size if the board currently follows its content.
void admitToLayout(
  Iterable<String> ids,
  String parentId,
  Shape? Function(String id) at,
  Map<String, Shape> changed,
) {
  final parent = at(parentId);
  if (parent == null || !parent.hasLayout) return;
  final flow = flowOf(parent, at);
  for (final child in flow) {
    if (ids.contains(child.id)) {
      changed[child.id] = fittedToHug(child, parent, flow);
    }
  }
}

/// Sets `componentRoot` and removes swap slots when components move into
/// another one or out of it.
void _reroot(
  PenpotPage page,
  Shape shape,
  Shape parent,
  Map<String, Shape> changed,
) {
  final target = parent.isRoot
      ? const <Shape>[]
      : [parent, ...page.ancestorsOf(parent.id)];
  final nested = target.any((s) => s.json['componentRoot'] == true);
  final sameMain =
      _mainOf(target)?.id == _mainOf([...page.ancestorsOf(shape.id)])?.id;

  void visit(Shape node) {
    if (!node.isComponentRoot) {
      for (final id in node.children) {
        final child = page[id];
        if (child != null) visit(child);
      }
      return;
    }
    final isRoot = node.json['componentRoot'] == true;
    final touched = asStringList(node.json['touched']);
    final kept = [
      for (final group in touched)
        if (sameMain || !group.startsWith('swap-slot-')) group,
    ];
    if (isRoot == !nested && kept.length == touched.length) return;
    changed[node.id] = (changed[node.id] ?? node).patched(
      {
        if (!nested) 'componentRoot': true,
        if (kept.length != touched.length) 'touched': kept,
      },
      remove: [if (nested) 'componentRoot'],
    );
  }

  visit(shape);
}

/// Next main component without going beyond the root of a copy.
Shape? _mainOf(Iterable<Shape> ancestors) {
  for (final shape in ancestors) {
    if (shape.isMainComponent) return shape;
    if (shape.json['componentRoot'] == true) return null;
  }
  return null;
}

// --- Size by content ---------------------------------------------------------

/// Whether [board] is meant to be as large as its content while that follows
/// the board on the same axis. `change-h-sizing?` in Penpot.
bool _hugCollapses(Shape board, List<Shape> flow, {required bool width}) {
  final key = width ? 'layoutItemHSizing' : 'layoutItemVSizing';
  if (!board.hasLayout || board.json[key] != 'auto') return false;
  bool fills(Shape child) => child.json[key] == 'fill';
  // A grid cannot distribute space on any axis that it has yet to determine.
  if (board.isGrid) return flow.any(fills);
  return FlexSpec(board).row == width ? flow.any(fills) : flow.every(fills);
}

/// [board] with a fixed size on the axes that would go in circles otherwise.
Shape unhugged(Shape board, List<Shape> flow) {
  final width = _hugCollapses(board, flow, width: true);
  final height = _hugCollapses(board, flow, width: false);
  if (!width && !height) return board;
  return board.patched({
    if (width) 'layoutItemHSizing': 'fix',
    if (height) 'layoutItemVSizing': 'fix',
  });
}

/// Counterpart of [unhugged]: the child gives way. `fix-child-sizing` in
/// Penpot.
Shape fittedToHug(Shape child, Shape board, List<Shape> flow) {
  bool gives(String key, {required bool width}) =>
      child.json[key] == 'fill' && _hugCollapses(board, flow, width: width);
  final width = gives('layoutItemHSizing', width: true);
  final height = gives('layoutItemVSizing', width: false);
  if (!width && !height) return child;
  return child.patched({
    if (width) 'layoutItemHSizing': 'fix',
    if (height) 'layoutItemVSizing': 'fix',
  });
}
