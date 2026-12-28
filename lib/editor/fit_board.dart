import 'dart:math' as math;
import 'dart:ui';

import '../model/document.dart';
import '../model/shape.dart';
import 'layout_attrs.dart';
import 'reflow.dart';
import 'resize.dart';

/// Fits [board] to its content, the children stay where they are. This
/// corresponds to `selected-fit-content` in Penpot. [boundsOf] provides the
/// area of a child including strokes and shadows.
Map<String, Shape> fitBoard(
  PenpotPage page,
  Shape board,
  Rect Function(Shape child) boundsOf,
) {
  final children = [for (final id in board.children) ?page[id]];
  if (children.isEmpty) return const {};
  if (board.hasLayout) return _hugged(page, board);

  // In the axes of the board, so that it fits when rotated too.
  final origin = board.points.first;
  final across = _unit(board.points[1] - origin);
  final down = _unit(board.points[3] - origin);
  final upright = board.matrix.isIdentity;
  var left = double.infinity;
  var top = double.infinity;
  var right = double.negativeInfinity;
  var bottom = double.negativeInfinity;
  for (final child in children) {
    final Rect box = boundsOf(child);
    for (final point
        in upright ? [box.topLeft, box.bottomRight] : child.points) {
      final at = point - origin;
      final x = at.dx * across.dx + at.dy * across.dy;
      final y = at.dx * down.dx + at.dy * down.dy;
      left = math.min(left, x);
      right = math.max(right, x);
      top = math.min(top, y);
      bottom = math.max(bottom, y);
    }
  }
  if (right - left < 0.01 || bottom - top < 0.01) return const {};
  Offset corner(double x, double y) => origin + across * x + down * y;
  final t = constraintTransform(
    child: board.points,
    horizontal: AxisConstraint.scale,
    vertical: AxisConstraint.scale,
    before: board.points,
    after: [
      corner(left, top),
      corner(right, top),
      corner(right, bottom),
      corner(left, bottom),
    ],
  ).page;
  if (t.isIdentity) return const {};
  return {board.id: board.mapped(t, touch: 'geometry-group')};
}

Offset _unit(Offset v) => v / v.distance;

/// A board with a layout calculates “by content” once and keeps the size
/// afterwards, its setting stays.
Map<String, Shape> _hugged(PenpotPage page, Shape board) {
  const sizing = ['layoutItemHSizing', 'layoutItemVSizing'];
  final done = reflow(
    page,
    page.withShapes({
      board.id: patchLayout(board, {for (final key in sizing) key: 'auto'}),
    }),
  );
  final changed = {
    for (final MapEntry(:key, :value) in done.objects.entries)
      if (!identical(value, page[key])) key: value,
  };
  final next = done[board.id]!;
  changed[board.id] = next.patched(
    {
      for (final key in sizing)
        if (board.json[key] != null) key: board.json[key],
    },
    remove: [
      for (final key in sizing)
        if (board.json[key] == null) key,
    ],
  );
  return changed;
}
