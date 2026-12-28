import 'dart:math' as math;
import 'dart:ui';

import '../format/json_utils.dart';
import '../model/document.dart';
import '../model/matrix2d.dart';
import '../model/shape.dart';
import '../render/text_layout.dart';
import 'flex_layout.dart';
import 'grid_cells.dart';
import 'grid_layout.dart';
import 'resize.dart';
import 'structure.dart';

/// Rearranges all layouts affected by the change between [before] and [after].
/// In grids, every child gets its cell first.
///
/// Untouched boards stay as they are in the file, even if Penpot would arrange
/// them differently today. Moving as a whole does not count as a change.
PenpotPage reflow(PenpotPage before, PenpotPage after) {
  if (identical(before, after)) return after;
  final seated = assignCells(before, after);
  final dirty = _dirtyBoards(before, seated);
  if (dirty.isEmpty) return seated;
  final work = _Reflow(before, seated)..run(dirty);
  return seated.withShapes(work.changed);
}

/// Differences below this count as rounding and are left alone.
const double _tolerance = 0.01;

/// Attributes of a board that arrange its children differently.
const List<String> _boardKeys = [
  'layout',
  'layoutFlexDir',
  'layoutGap',
  'layoutPadding',
  'layoutPaddingType',
  'layoutWrapType',
  'layoutJustifyContent',
  'layoutAlignItems',
  'layoutAlignContent',
  'layoutJustifyItems',
  'layoutGridColumns',
  'layoutGridRows',
  'layoutGridCells',
  'layoutItemHSizing',
  'layoutItemVSizing',
  // If the board follows its content, these limits apply to itself as well.
  'layoutItemMinW',
  'layoutItemMaxW',
  'layoutItemMinH',
  'layoutItemMaxH',
];

/// Attributes of a child that make its layout turn out differently.
const List<String> _itemKeys = [
  'hidden',
  'layoutItemAbsolute',
  'layoutItemMargin',
  'layoutItemMarginType',
  'layoutItemHSizing',
  'layoutItemVSizing',
  'layoutItemMinW',
  'layoutItemMaxW',
  'layoutItemMinH',
  'layoutItemMaxH',
  'layoutItemAlignSelf',
];

Set<String> _dirtyBoards(PenpotPage before, PenpotPage after) {
  final dirty = <String>{};
  for (final shape in after.changedSince(before)) {
    final old = before[shape.id];
    final parent = after[shape.parentId];
    if (old == null && shape.isArranged) {
      // Only where the copy is added, something has to move.
      if (parent != null && parent.hasLayout && !parent.isArranged) {
        dirty.add(parent.id);
      }
      continue;
    }
    if (after.movedAlong(shape, before)) continue;
    if (old == null || !_sameSize(old.selrect.size, shape.selrect.size)) {
      if (shape.hasLayout) dirty.add(shape.id);
      if (parent != null && parent.hasLayout) dirty.add(parent.id);
      continue;
    }
    if (shape.hasLayout &&
        (_differs(old, shape, _boardKeys) ||
            !sameJson(old.children, shape.children))) {
      dirty.add(shape.id);
    }
    if (parent == null || !parent.hasLayout) continue;
    if (_differs(old, shape, _itemKeys)) {
      dirty.add(parent.id);
      continue;
    }
    final oldParent = before[shape.parentId];
    if (!shape.inFlow || oldParent == null) continue;
    // Relative to the board, otherwise a board that was moved would be affected
    // too.
    final moved = _placeIn(parent, shape) - _placeIn(oldParent, old);
    if (moved.distance > _tolerance) dirty.add(parent.id);
  }
  return dirty;
}

Offset _placeIn(Shape board, Shape child) =>
    _boundsIn(boardAxes(board).inverted(), child).topLeft;

Rect _boundsIn(Matrix2D toLocal, Shape shape) =>
    Shape.boundsOf(shape.points.map(toLocal.apply));

bool _sameSize(Size a, Size b) =>
    (a.width - b.width).abs() <= _tolerance &&
    (a.height - b.height).abs() <= _tolerance;

bool _differs(Shape a, Shape b, List<String> keys) =>
    keys.any((key) => !sameJson(a.json[key], b.json[key]));

/// Axes of a board: origin at the top left, rotation included.
Matrix2D boardAxes(Shape board) => board.matrix.multiply(
  Matrix2D(1, 0, 0, 1, board.selrect.left, board.selrect.top),
);

/// Children of [board] that its layout arranges, with the space they need.
List<FlexItem> itemsOf(Shape board, Shape? Function(String id) lookup) {
  final toLocal = boardAxes(board).inverted();
  return [
    for (final child in flowOf(board, lookup))
      FlexItem(
        child,
        _boundsIn(toLocal, child).size,
        content: _contentOf(board, child, lookup),
      ),
  ];
}

/// Space needed by the content of [child] if it is a layout itself and fills
/// the space in [board]. In flex boards this only counts for grids, see
/// `min_size_layout.cljc`.
Size _contentOf(Shape board, Shape child, Shape? Function(String id) lookup) {
  if (!_fills(child) || !(child.isGrid || (board.isGrid && child.isFlex))) {
    return Size.zero;
  }
  final items = itemsOf(child, lookup);
  if (items.isEmpty) return Size.zero;
  final size = child.selrect.size;
  return child.isGrid
      ? arrangeGrid(
          GridSpec(child).hugging(width: true, height: true),
          size,
          items,
        ).hug
      : arrangeFlex(FlexSpec(child), size, items).hug;
}

bool _fills(Shape shape) =>
    shape.json['layoutItemHSizing'] == 'fill' ||
    shape.json['layoutItemVSizing'] == 'fill';

/// Rows, columns and positions of a grid the way it looks now.
GridResult gridOf(PenpotPage page, Shape board) => arrangeGrid(
  GridSpec(board),
  board.selrect.size,
  itemsOf(board, (id) => page[id]),
);

/// Row and column of [board] at [point], or the nearest one beside it.
/// Corresponds to `get-position-grid-coord` in Penpot.
({int row, int column})? cellIndexAt(
  PenpotPage page,
  Shape board,
  Offset point,
) {
  final local = boardAxes(board).inverted().apply(point);
  final grid = gridOf(page, board);
  final row = grid.rows.numberAt(local.dy);
  final column = grid.columns.numberAt(local.dx);
  return row == null || column == null ? null : (row: row, column: column);
}

/// Position among the children of [board] where an element enters the flow that
/// is dropped at [point]. Corresponds to `get-drop-index` in Penpot.
int flowIndexAt(PenpotPage page, Shape board, Offset point) {
  final spec = FlexSpec(board);
  final flow = flowOf(board, (id) => page[id]);
  if (flow.isEmpty) return board.children.length;
  final toLocal = boardAxes(board).inverted();
  final local = toLocal.apply(point);
  final rects = {for (final child in flow) child.id: _boundsIn(toLocal, child)};
  final result = arrangeFlex(spec, board.selrect.size, [
    for (final child in flow) FlexItem(child, rects[child.id]!.size),
  ]);

  double along(Offset p) => spec.row ? p.dx : p.dy;
  double across(Offset p) => spec.row ? p.dy : p.dx;
  final halfGap = (spec.row ? spec.rowGap : spec.columnGap) / 2;

  // The line ends halfway to the next one, the last one at the edge.
  var line = result.lines.last;
  for (final candidate in result.lines) {
    final end = candidate
        .map((id) => across(rects[id]!.bottomRight))
        .reduce(math.max);
    if (across(local) <= end + halfGap) {
      line = candidate;
      break;
    }
  }
  for (final id in line) {
    if (along(local) < along(rects[id]!.center)) {
      final at = board.children.indexOf(id);
      return spec.reverse ? at : at + 1;
    }
  }
  final at = board.children.indexOf(line.last);
  return spec.reverse ? at + 1 : at;
}

/// Index at which an element comes to the start of the flow.
int flowStart(Shape board) =>
    FlexSpec(board).reverse ? 0 : board.children.length;

/// Index at which an element comes to the end of the flow.
int flowEnd(Shape board) => FlexSpec(board).reverse ? board.children.length : 0;

typedef _Arrangement = ({Map<String, Rect> rects, Size hug});

class _Reflow {
  _Reflow(this.before, this.page);

  /// State before the change.
  final PenpotPage before;
  final PenpotPage page;
  final Map<String, Shape> changed = {};

  Shape? at(String id) => changed[id] ?? page[id];

  /// From the inside out, because the size of a board can depend on its content
  /// and then affect the board above it.
  void run(Set<String> dirty) {
    final open = {for (final id in dirty) id: page.ancestorsOf(id).length};
    // Every round moves at least one level outwards.
    while (open.isNotEmpty) {
      final id = open.entries.reduce((a, b) => b.value > a.value ? b : a).key;
      open.remove(id);
      final old = at(id);
      if (old == null) continue;
      _arrange(id);
      final next = at(id)!;
      final outer = _sameSize(old.selrect.size, next.selrect.size)
          ? _pressed(next)
          : _refitAbove(next);
      if (outer != null) open[outer] = page.ancestorsOf(outer).length;
    }
  }

  /// Layout around [shape] that now has to give its content more or less space,
  /// although [shape] itself still has the same size.
  String? _pressed(Shape shape) {
    final parent = at(shape.parentId);
    if (parent == null ||
        !parent.hasLayout ||
        !shape.inFlow ||
        !_fills(shape)) {
      return null;
    }
    final now = _contentOf(parent, shape, at);
    final old = before[shape.id];
    final then = old == null
        ? Size.zero
        : _contentOf(parent, old, (id) => before[id]);
    return _sameSize(now, then) ? null : parent.id;
  }

  /// Adjusts the groups above [shape]. Returns the layout that holds
  /// everything, if it is affected.
  String? _refitAbove(Shape shape) {
    refitGroupsFrom(page, shape.parentId, changed);
    return _layoutAround(shape);
  }

  /// Board whose layout arranges [shape], through groups as well.
  String? _layoutAround(Shape shape) {
    var item = shape;
    var parent = at(shape.parentId);
    while (parent != null && parent.type == ShapeType.group) {
      item = parent;
      parent = at(parent.parentId);
    }
    return parent != null && parent.hasLayout && item.inFlow ? parent.id : null;
  }

  void _arrange(String id) {
    // Usually one round is enough. There are more if text wraps differently or
    // the board follows its content and something shifts again because of it. A
    // column with `space-around` and height by content takes longest: in Penpot
    // this height depends on the previous one.
    for (var round = 0; round < 24; round++) {
      final board = at(id)!;
      final flow = flowOf(board, at);
      if (flow.isEmpty) return;
      final axes = boardAxes(board);
      final toLocal = axes.inverted();
      final (:rects, :size) = _plan(board, itemsOf(board, at));

      var settled = true;
      if (!_sameSize(board.selrect.size, size)) {
        _resize(
          board,
          axes,
          Offset.zero & board.selrect.size,
          size,
          nested: false,
        );
        settled = false;
      }
      for (final child in flow) {
        final target = rects[child.id];
        // A cell outside the grid has no space to give.
        if (target == null) continue;
        // The board has just grown, absolute children and their content too.
        var rect = _boundsIn(toLocal, at(child.id)!);
        if (!_sameSize(rect.size, target.size)) {
          _resize(at(child.id)!, axes, rect, target.size);
          rect = _boundsIn(toLocal, at(child.id)!);
          if (!_sameSize(rect.size, target.size)) settled = false;
        }
        final shift = target.topLeft - rect.topLeft;
        if (shift.distance > _tolerance) {
          _move(child.id, axes.applyLinear(shift));
        }
      }
      if (settled) return;
    }
  }

  /// Calculates the layout and the size the board has afterwards. If it follows
  /// its content, its own limits still apply. If one of them takes effect, the
  /// children are arranged as in a board of fixed size.
  ({Map<String, Rect> rects, Size size}) _plan(
    Shape board,
    List<FlexItem> items,
  ) {
    final now = board.selrect.size;
    double limit(double value, String minKey, String maxKey) {
      final max = asDouble(board.json[maxKey]);
      final min = asDouble(board.json[minKey]);
      final capped = max == null ? value : math.min(value, math.max(max, 0.01));
      return min == null ? capped : math.max(capped, min);
    }

    final hugsWidth = board.json['layoutItemHSizing'] == 'auto';
    final hugsHeight = board.json['layoutItemVSizing'] == 'auto';
    Size sizeFor(
      Size content,
      Size fixed, {
      required bool width,
      required bool height,
    }) => Size(
      width
          ? limit(content.width, 'layoutItemMinW', 'layoutItemMaxW')
          : fixed.width,
      height
          ? limit(content.height, 'layoutItemMinH', 'layoutItemMaxH')
          : fixed.height,
    );

    final first = _compute(
      board,
      now,
      items,
      width: hugsWidth,
      height: hugsHeight,
    );
    final size = sizeFor(first.hug, now, width: hugsWidth, height: hugsHeight);
    final width =
        hugsWidth && (size.width - first.hug.width).abs() > _tolerance;
    final height =
        hugsHeight && (size.height - first.hug.height).abs() > _tolerance;
    if (!width && !height) return (rects: first.rects, size: size);
    // If the layout wraps at the limit, the content still determines how far it
    // reaches in the other direction.
    final spec = FlexSpec(board);
    final breaks = board.isFlex && spec.wraps && (spec.row ? width : height);
    final stillWidth = hugsWidth && !(width && (spec.row || !breaks));
    final stillHeight = hugsHeight && !(height && (!spec.row || !breaks));
    final again = _compute(
      board,
      size,
      items,
      width: stillWidth,
      height: stillHeight,
    );
    return (
      rects: again.rects,
      size: sizeFor(again.hug, size, width: stillWidth, height: stillHeight),
    );
  }

  /// Layout at the size [size]. [width] and [height]: axes on which the board
  /// follows its content.
  static _Arrangement _compute(
    Shape board,
    Size size,
    List<FlexItem> items, {
    required bool width,
    required bool height,
  }) {
    if (board.isGrid) {
      final spec = GridSpec(board).hugging(width: width, height: height);
      final result = arrangeGrid(spec, size, items);
      return (rects: result.rects, hug: result.hug);
    }
    final spec = FlexSpec(board).fixed(width: !width, height: !height);
    final result = arrangeFlex(spec, size, items);
    return (rects: result.rects, hug: result.hug);
  }

  /// Changes the size along the axes [axes]. The top left corner stays.
  void _resize(
    Shape shape,
    Matrix2D axes,
    Rect from,
    Size to, {
    bool nested = true,
  }) {
    final sx = to.width / math.max(from.width, 0.01);
    final sy = to.height / math.max(from.height, 0.01);
    final local = Matrix2D(
      sx,
      0,
      0,
      sy,
      from.left * (1 - sx),
      from.top * (1 - sy),
    );
    final before = {for (final inner in _subtree(shape.id)) inner.id: inner};
    final result = <String, Shape>{};
    resizeTree(
      at,
      shape,
      axes.multiply(local).multiply(axes.inverted()),
      result,
      touched: false,
    );
    for (final next in result.values) {
      final old = before[next.id]!;
      // Do not measure text again that only moved along: our metrics differ
      // slightly from those in the file.
      final rewrapped =
          next.type == ShapeType.text &&
          !_sameSize(next.selrect.size, old.selrect.size);
      changed[next.id] = rewrapped ? _refit(next, old) : next;
    }
    // Text with a new height also changes what surrounds it.
    final stale = <String>{};
    for (final next in result.values) {
      if (_sameSize(at(next.id)!.selrect.size, next.selrect.size)) continue;
      refitGroupsFrom(page, next.parentId, changed);
      if (_layoutAround(next) case final board? when board != shape.id) {
        stale.add(board);
      }
    }
    // Arrange inner boards with a new size, from the outside in: only once the
    // width is fixed is it clear how high wrapped text becomes.
    for (final inner in before.values) {
      if (!inner.hasLayout || (!nested && inner.id == shape.id)) continue;
      if (stale.contains(inner.id) ||
          !_sameSize(inner.selrect.size, at(inner.id)!.selrect.size)) {
        _arrange(inner.id);
      }
    }
  }

  /// Text keeps its growth here, unlike when resizing by hand. What fills the
  /// layout is given by it, the content determines the rest.
  Shape _refit(Shape text, Shape old) {
    final growType = old.json['growType'] as String? ?? 'fixed';
    final kept = text.patched({'growType': growType});
    if (growType == 'fixed') return kept;
    final inFlow = (at(text.parentId)?.hasLayout ?? false) && text.inFlow;
    final content = TextLayout.measure(kept);
    final now = kept.selrect.size;
    final size = Size(
      growType == 'auto-height' ||
              (inFlow && text.json['layoutItemHSizing'] == 'fill')
          ? now.width
          : content.width,
      inFlow && text.json['layoutItemVSizing'] == 'fill'
          ? now.height
          : content.height,
    );
    return size == now
        ? kept
        : kept.withLocalRect(kept.selrect.topLeft & size, growType: growType);
  }

  Iterable<Shape> _subtree(String id) sync* {
    final shape = at(id);
    if (shape == null) return;
    yield shape;
    for (final child in shape.children) {
      yield* _subtree(child);
    }
  }

  void _move(String id, Offset delta) {
    for (final shape in _subtree(id).toList()) {
      changed[shape.id] = shape.translated(delta.dx, delta.dy);
    }
  }
}
