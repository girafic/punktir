import 'dart:math' as math;
import 'dart:ui';

import '../format/json_utils.dart';
import '../l10n/l10n.dart';
import '../model/document.dart';
import '../model/shape.dart';
import 'flex_layout.dart';
import 'grid_cells.dart';
import 'grid_layout.dart';
import 'layout_attrs.dart';
import 'shape_factory.dart';
import 'structure.dart';
import 'text_edit.dart';

/// Create, remove and adjust layouts, after `shape_layout.cljs` from Penpot.
/// `reflow` calculates the position of the children afterwards.

/// Attributes that turn a board into a layout.
const List<String> _containerKeys = [
  'layout',
  'layoutFlexDir',
  'layoutGapType',
  'layoutGap',
  'layoutAlignItems',
  'layoutJustifyContent',
  'layoutAlignContent',
  'layoutWrapType',
  'layoutPaddingType',
  'layoutPadding',
  'layoutJustifyItems',
  'layoutGridDir',
  'layoutGridColumns',
  'layoutGridRows',
  'layoutGridCells',
];

enum LayoutKind {
  flex('Flex layout'),
  grid('Grid layout');

  const LayoutKind(this._label);

  final String _label;
  String get label => tr(_label);
}

/// Turns the board [boardId] into a layout, derived from the position of the
/// children.
///
/// Without [arrange], direction, distances and grid do not follow the current
/// position of the children, `calculate-params? false` in Penpot.
PenpotPage addLayout(
  PenpotPage page,
  String boardId,
  LayoutKind kind, {
  bool arrange = true,
}) => switch (kind) {
  LayoutKind.flex => addFlex(page, boardId, arrange: arrange),
  LayoutKind.grid => addGrid(page, boardId, arrange: arrange),
};

/// Turns the board [boardId] into a flex layout. Direction, gap and padding
/// result from how the children lie now.
PenpotPage addFlex(PenpotPage page, String boardId, {bool arrange = true}) {
  final board = page[boardId]!;
  final children = [for (final id in board.children) ?page[id]];
  return page.withShapes({
    boardId: patchLayout(board, {
      'layout': 'flex',
      'layoutFlexDir': 'row',
      'layoutGapType': 'multiple',
      'layoutGap': {'rowGap': 0, 'columnGap': 0},
      'layoutAlignItems': 'start',
      'layoutJustifyContent': 'start',
      'layoutAlignContent': 'stretch',
      'layoutWrapType': 'nowrap',
      'layoutPaddingType': 'simple',
      'layoutPadding': {'p1': 0, 'p2': 0, 'p3': 0, 'p4': 0},
      if (arrange) ...?_arrangementOf(board, children),
    }),
    for (final child in children)
      child.id: child.patched(
        const {},
        remove: const ['constraintsH', 'constraintsV'],
      ),
  });
}

/// Turns the board [boardId] into a grid layout. What now lies above or beside
/// each other shares columns and rows.
PenpotPage addGrid(PenpotPage page, String boardId, {bool arrange = true}) {
  final board = page[boardId]!;
  final children = [for (final id in board.children) ?page[id]];
  final visible = [
    for (final child in children)
      if (!child.hidden) child,
  ];
  final plan = GridPlan.arranged(visible);
  var gap = const {'rowGap': 0.0, 'columnGap': 0.0};
  var padding = const {'p1': 0.0, 'p2': 0.0, 'p3': 0.0, 'p4': 0.0};
  if (arrange && visible.isNotEmpty) {
    final box = visible
        .map((s) => s.bounds)
        .reduce((a, b) => a.expandToInclude(b));
    final top = math.max(0.0, box.top - board.selrect.top);
    final left = math.max(0.0, box.left - board.selrect.left);
    gap = {
      'rowGap': _gapBetween(box.height, plan.rowSizes),
      'columnGap': _gapBetween(box.width, plan.columnSizes),
    };
    padding = {'p1': top, 'p2': left, 'p3': top, 'p4': left};
  }
  final grid = patchLayout(board, {
    'layout': 'grid',
    'layoutGapType': 'multiple',
    'layoutGap': gap,
    'layoutAlignItems': 'start',
    'layoutJustifyItems': 'start',
    'layoutAlignContent': 'stretch',
    'layoutJustifyContent': 'stretch',
    'layoutPaddingType': 'simple',
    'layoutPadding': padding,
  });
  return page.withShapes({
    boardId: patchLayout(
      grid,
      arrange
          ? plan.changesTo(grid)
          // Rows and columns only come into being with the children.
          : const {
              'layoutGridDir': 'row',
              'layoutGridColumns': <Json>[],
              'layoutGridRows': <Json>[],
              'layoutGridCells': <String, dynamic>{},
            },
    ),
    for (final child in children)
      child.id: child.patched(
        const {},
        remove: const ['constraintsH', 'constraintsV'],
      ),
  });
}

/// Average distance that rows of the size [sizes] leave in [length].
double _gapBetween(double length, List<double> sizes) => sizes.length < 2
    ? 0
    : math.max(
        0,
        (length - sizes.fold(0.0, (a, b) => a + b)) / (sizes.length - 1),
      );

/// Reads direction and distances from the current position of the children,
/// like `calculate-params` in Penpot. `null` without visible children.
Json? _arrangementOf(Shape board, List<Shape> children) {
  final visible = [
    for (final child in children)
      if (!child.hidden) child,
  ];
  if (visible.isEmpty) return null;
  // The flow starts at the topmost element. If the rest points to the right, it
  // is a row, and so on.
  final start = visible.last.selrect.center;
  final trend = visible.fold(
    Offset.zero,
    (sum, s) => sum + s.selrect.center - start,
  );
  final across = trend.dx.abs();
  final down = trend.dy.abs();
  final horizontal =
      across > down || (across == down && !(trend.dx < 0 && trend.dy < 0));
  final direction = horizontal
      ? (trend.dx < 0 ? 'row-reverse' : 'row')
      : (trend.dy < 0 ? 'column-reverse' : 'column');

  final box = visible
      .map((s) => s.selrect)
      .reduce((a, b) => a.expandToInclude(b));
  final used = visible.fold(
    0.0,
    (sum, s) => sum + (horizontal ? s.selrect.width : s.selrect.height),
  );
  final gap = visible.length == 1
      ? 0.0
      : math.max(
          0.0,
          ((horizontal ? box.width : box.height) - used) / (visible.length - 1),
        );
  final top = math.max(0.0, box.top - board.selrect.top);
  final left = math.max(0.0, box.left - board.selrect.left);
  return {
    'layoutFlexDir': direction,
    'layoutGap': {
      'rowGap': horizontal ? 0 : gap,
      'columnGap': horizontal ? gap : 0,
    },
    'layoutPadding': {'p1': top, 'p2': left, 'p3': top, 'p4': left},
  };
}

/// Removes the layout of [boardId]. The children stay in place.
PenpotPage removeLayout(PenpotPage page, String boardId) {
  final board = page[boardId]!;
  var next = board.patched(
    const {},
    remove: _containerKeys,
    touch: 'layout-container',
  );
  for (final key in _containerKeys.skip(1)) {
    next = next.patched(const {}, touch: layoutTouch(key));
  }
  return page.withShapes({
    boardId: next,
    for (final id in board.children)
      if (page[id] case final child?) id: withoutItemData(child),
  });
}

/// Combines [ids] in a new transparent board, as Penpot does for components.
/// The content grows with the board.
PenpotPage wrapInBoard(
  PenpotPage page,
  Set<String> ids, {
  required String boardId,
  required String name,
}) {
  final wrapped = _intoBoard(page, ids, boardId, {'name': name});
  final at = inPaintOrder(page, ids).map((s) => s.id).toSet();
  final relocated = relocateShapes(wrapped, at, boardId, index: 0);
  return relocated.withShapes({
    for (final id in at)
      if (relocated[id] case final child?)
        id: child.patched(const {
          'constraintsH': 'scale',
          'constraintsV': 'scale',
        }),
  });
}

/// Puts [ids] into a new board around them. Directly on the page, it looks like
/// one that was drawn. Inside another board it is transparent, clips nothing
/// and is missing in the viewer.
PenpotPage newBoardAround(
  PenpotPage page,
  Set<String> ids, {
  required String boardId,
}) {
  final parent = page[inPaintOrder(page, ids).first.parentId]!;
  final onPage = frameIdUnder(parent) == kRootId;
  return relocateShapes(
    _intoBoard(page, ids, boardId, const {}, invisible: !onPage),
    ids,
    boardId,
    index: 0,
  );
}

/// Puts an empty board above the bottom element of [ids], as large as all of
/// them together. A single element in a layout passes its place on to it.
PenpotPage _intoBoard(
  PenpotPage page,
  Set<String> ids,
  String boardId,
  Json attrs, {
  bool invisible = true,
}) {
  final roots = inPaintOrder(page, ids);
  final lowest = roots.first;
  final parent = page[lowest.parentId]!;
  final heir = roots.length == 1 && parent.hasLayout;
  final board =
      createShape(
        id: boardId,
        tool: EditorTool.board,
        rect: Shape.boundsOf([for (final id in ids) ...page[id]!.points]),
        parent: parent,
      ).patched(
        {
          'frameId': frameIdUnder(parent),
          if (invisible) ...{
            'fills': <Json>[],
            'showContent': true,
            'hideInViewer': true,
          },
          if (heir)
            for (final key in layoutItemKeys)
              if (lowest.json[key] != null) key: lowest.json[key],
          ...attrs,
        },
        remove: [if (!invisible) 'hideInViewer'],
      );
  final at = parent.children.lastIndexWhere(ids.contains) + 1;
  return page.withShapes({
    boardId: board,
    parent.id: editGrid(
      parent.patched({
        'shapes': [
          ...parent.children.take(at),
          boardId,
          ...parent.children.skip(at),
        ],
      }),
      (plan) => plan.replace(ids, boardId),
    ),
    if (heir) lowest.id: withoutItemData(lowest),
  });
}

/// Combines [ids] in a new board with a layout that is as large as its content.
/// A single group is replaced by the board.
PenpotPage wrapInLayout(
  PenpotPage page,
  Set<String> ids, {
  required String boardId,
  LayoutKind kind = LayoutKind.flex,
}) {
  final roots = inPaintOrder(page, ids);
  final group = roots.length == 1 && _dissolves(roots.single)
      ? roots.single
      : null;
  final content = group == null ? ids : group.children.toSet();
  final lowest = roots.first;
  final parent = page[lowest.parentId]!;
  // What was already a single element in the layout passes its place on.
  final heir = roots.length == 1 && parent.hasLayout;
  final board =
      createShape(
        id: boardId,
        tool: EditorTool.board,
        rect: Shape.boundsOf([for (final id in content) ...page[id]!.points]),
        parent: parent,
      ).patched({
        'name': group?.name ?? tr('Board'),
        'frameId': frameIdUnder(parent),
        'fills': <Json>[],
        'showContent': true,
        'hideInViewer': true,
        'layoutItemHSizing': 'auto',
        'layoutItemVSizing': 'auto',
        // `addLayout` fills in the rest. This way children keep their
        // distances.
        'layout': kind.name,
        if (heir)
          for (final key in layoutItemKeys)
            if (lowest.json[key] != null) key: lowest.json[key],
      });
  // The mask of a mask group stays at the very bottom.
  final at = parent.children.indexOf(lowest.id) + 1;
  final prepared = page.withShapes({
    boardId: board,
    parent.id: editGrid(
      parent.patched({
        'shapes': [
          ...parent.children.take(at),
          boardId,
          ...parent.children.skip(at),
        ],
      }),
      (plan) => plan.replace(ids, boardId),
    ),
    // In the new board everything follows the content at first.
    for (final id in content)
      if (page[id] case final child?)
        id: _withFixedFill(
          heir && group == null ? withoutItemData(child) : child,
        ),
  });
  return addLayout(
    relocateShapes(prepared, content, boardId, index: 0),
    boardId,
    kind,
  );
}

/// Whether `wrapInLayout` replaces a group instead of wrapping it.
bool _dissolves(Shape shape) =>
    shape.type == ShapeType.group &&
    !shape.isMaskedGroup &&
    !shape.isComponentRoot &&
    !shape.isCopy &&
    shape.children.isNotEmpty;

Shape _withFixedFill(Shape shape) {
  final width = shape.json['layoutItemHSizing'] == 'fill';
  final height = shape.json['layoutItemVSizing'] == 'fill';
  if (!width && !height) return shape;
  return shape.patched({
    if (width) 'layoutItemHSizing': 'fix',
    if (height) 'layoutItemVSizing': 'fix',
  });
}

/// Attributes that decide who follows whom.
const Set<String> _sizingKeys = {
  'layoutFlexDir',
  'layoutItemHSizing',
  'layoutItemVSizing',
};

/// Sets settings on boards and their children, like `update-layout` and
/// `update-layout-child` in Penpot.
///
/// A board cannot be as large as its content if the content follows the board.
/// What was set last wins: if a child fills the space, the board gets a fixed
/// size, and vice versa.
PenpotPage withLayoutAttrs(PenpotPage page, Iterable<String> ids, Json attrs) {
  final changed = <String, Shape>{
    for (final id in ids)
      if (page[id] case final shape?) id: patchLayout(shape, attrs),
  };
  if (!attrs.keys.any(_sizingKeys.contains)) return page.withShapes(changed);
  Shape? at(String id) => changed[id] ?? page[id];

  for (final id in changed.keys.toList()) {
    final shape = changed[id]!;
    if (shape.hasLayout) {
      final flow = flowOf(shape, at);
      for (final child in flow) {
        // Just changed itself, then the child wins.
        if (!ids.contains(child.id)) {
          final fixed = fittedToHug(child, shape, flow);
          if (!identical(fixed, child)) changed[child.id] = fixed;
        }
      }
    }
    final parent = at(shape.parentId);
    if (parent == null || !parent.hasLayout) continue;
    final fixed = unhugged(parent, flowOf(parent, at));
    if (!identical(fixed, parent)) changed[parent.id] = fixed;
  }
  return page.withShapes(changed);
}

/// Adds to [changed] the layouts that lose the last child they could follow.
Map<String, Shape> unhuggedAround(PenpotPage page, Map<String, Shape> changed) {
  final next = {...changed};
  Shape? at(String id) => next[id] ?? page[id];
  for (final shape in changed.values) {
    final parent = at(shape.parentId);
    if (parent == null || !parent.hasLayout) continue;
    final fixed = unhugged(parent, flowOf(parent, at));
    if (!identical(fixed, parent)) next[parent.id] = fixed;
  }
  return next;
}

/// Wrap texts that determine their own height again, and adjust the surrounding
/// groups afterwards. [roots] are the shapes that were dragged.
Map<String, Shape> finishResize(
  PenpotPage base,
  Map<String, Shape> changed,
  List<Shape> roots, {
  bool width = true,
  bool height = true,
}) {
  final refitted = <String>[];
  for (final MapEntry(key: id, value: shape) in changed.entries.toList()) {
    if (shape.type != ShapeType.text ||
        shape.json['growType'] != 'auto-height') {
      continue;
    }
    if (shape.selrect.size == base[id]!.selrect.size) continue;
    changed[id] = fitText(shape);
    refitted.add(shape.parentId);
  }
  for (final parentId in refitted) {
    refitGroupsFrom(base, parentId, changed);
  }
  refitGroupsAround(base, changed);
  fixResized(base, roots, changed, width: width, height: height);
  return changed;
}

/// Remembers sizes that were set by hand. Whoever drags an element in a layout
/// or a layout itself wants to keep this size.
void fixResized(
  PenpotPage base,
  Iterable<Shape> roots,
  Map<String, Shape> changed, {
  bool width = true,
  bool height = true,
}) {
  bool differs(double a, double b) => (a - b).abs() > 1e-3;
  for (final root in roots) {
    final next = changed[root.id];
    final inLayout = base[root.parentId]?.hasLayout ?? false;
    if (next == null || !(inLayout || root.hasLayout)) continue;
    changed[root.id] = patchLayout(next, {
      if (width &&
          differs(next.selrect.width, root.selrect.width) &&
          root.json['layoutItemHSizing'] != 'fix')
        'layoutItemHSizing': 'fix',
      if (height &&
          differs(next.selrect.height, root.selrect.height) &&
          root.json['layoutItemVSizing'] != 'fix')
        'layoutItemVSizing': 'fix',
    });
  }
}

/// Order of the children of [parent] if [ids] move one place forwards or
/// backwards in the flow, like `reorder-selected-layout-child` in Penpot.
List<String> stepInFlow(
  Shape parent,
  Set<String> ids, {
  required bool forward,
}) {
  // In the layer list, the flow without `reverse` runs from top to bottom.
  final up = FlexSpec(parent).reverse == forward;
  return reorderChildren(
    parent,
    ids,
    up ? StackOrder.forward : StackOrder.backward,
  );
}

/// Moves [ids] in the grid [parent] one cell in the direction of [delta],
/// swapping with what lies there.
Shape stepInGrid(Shape parent, Set<String> ids, Offset delta) =>
    editGrid(parent, (plan) {
      final across = delta.dx.abs() > delta.dy.abs();
      final forward = (across ? delta.dx : delta.dy) > 0;
      int along(GridCell cell) => across ? cell.column : cell.row;
      final cells = [for (final id in ids) ?plan.cellOf(id)]
        ..sort(
          (a, b) => forward
              ? along(b).compareTo(along(a))
              : along(a).compareTo(along(b)),
        );
      for (final cell in cells) {
        final next = plan.cellAt(
          cell.row + (across ? 0 : (forward ? cell.rowSpan : -1)),
          cell.column + (across ? (forward ? cell.columnSpan : -1) : 0),
        );
        if (next != null) plan.swap(cell.id, next.id);
      }
    });
