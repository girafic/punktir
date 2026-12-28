import 'dart:ui';

import '../l10n/l10n.dart';
import '../model/document.dart';
import '../model/matrix2d.dart';
import '../model/shape.dart';
import 'structure.dart';

/// Edge or center to align to. Values as in `geom/align.cljc`.
enum AlignEdge {
  left('align-left', 'Align left', horizontal: true, at: 0),
  center(
    'align-horizontal-center',
    'Align horizontal center',
    horizontal: true,
    at: 0.5,
  ),
  right('align-right', 'Align right', horizontal: true, at: 1),
  top('align-top', 'Align top', horizontal: false, at: 0),
  middle(
    'align-vertical-center',
    'Align vertical center',
    horizontal: false,
    at: 0.5,
  ),
  bottom('align-bottom', 'Align bottom', horizontal: false, at: 1);

  const AlignEdge(
    this.icon,
    this._label, {
    required this.horizontal,
    required this.at,
  });

  final String icon;
  final String _label;
  String get label => tr(_label);
  final bool horizontal;

  /// Position on the axis, from 0 at the start to 1 at the end.
  final double at;

  /// Offset that moves [box] to this edge of [area].
  Offset offset(Rect box, Rect area) => horizontal
      ? Offset(area.left - box.left + (area.width - box.width) * at, 0)
      : Offset(0, area.top - box.top + (area.height - box.height) * at);
}

/// Offsets to align [shapes]: a single one in its parent, several to their
/// common frame. The bounds including rotation are measured.
Map<String, Offset> alignedBy(
  PenpotPage page,
  List<Shape> shapes,
  AlignEdge edge,
) {
  if (shapes.length > 1) {
    final area = shapes
        .map((s) => s.bounds)
        .reduce((a, b) => a.expandToInclude(b));
    return {
      for (final shape in shapes) shape.id: edge.offset(shape.bounds, area),
    };
  }
  final parent = shapes.isEmpty ? null : page[shapes.single.parentId];
  if (parent == null || parent.isRoot) return const {};
  // In the axes of the parent, which can be rotated.
  final box = Shape.boundsOf(
    shapes.single.points.map(parent.inverseMatrix.apply),
  );
  return {
    shapes.single.id: parent.matrix.applyLinear(
      edge.offset(box, parent.selrect),
    ),
  };
}

/// Offsets to even out the distance between [shapes]. The first and the last
/// one stay in place. If they overlap, the distance becomes negative.
Map<String, Offset> distributedBy(
  List<Shape> shapes, {
  required bool horizontal,
}) {
  if (shapes.length < 3) return const {};
  double start(Rect r) => horizontal ? r.left : r.top;
  double size(Rect r) => horizontal ? r.width : r.height;
  double middle(Shape s) => start(s.bounds) + size(s.bounds) / 2;
  final sorted = [...shapes]..sort((a, b) => middle(a).compareTo(middle(b)));
  final area = shapes
      .map((s) => s.bounds)
      .reduce((a, b) => a.expandToInclude(b));
  final used = sorted.fold(0.0, (sum, s) => sum + size(s.bounds));
  final gap = (size(area) - used) / (shapes.length - 1);
  final result = <String, Offset>{};
  var at = start(area);
  for (final shape in sorted) {
    final delta = at - start(shape.bounds);
    result[shape.id] = horizontal ? Offset(delta, 0) : Offset(0, delta);
    at += size(shape.bounds) + gap;
  }
  return result;
}

/// Flips [roots] with their content at the center of their common frame.
Map<String, Shape> flipShapes(
  PenpotPage page,
  List<Shape> roots, {
  required bool horizontal,
}) {
  if (roots.isEmpty) return const {};
  final center = Shape.boundsOf([
    for (final root in roots) ...root.points,
  ]).center;
  final mirror = Matrix2D(
    horizontal ? -1 : 1,
    0,
    0,
    horizontal ? 1 : -1,
    0,
    0,
  ).around(center);
  final changed = <String, Shape>{};
  for (final root in roots) {
    for (final shape in page.subtreeOf(root.id)) {
      changed[shape.id] = shape.mapped(
        mirror,
        touch: shape.id == root.id ? 'geometry-group' : null,
      );
    }
  }
  refitGroupsAround(page, changed);
  return changed;
}

/// Moves [roots] with their content, each by its own offset.
Map<String, Shape> moveShapes(
  PenpotPage page,
  Iterable<Shape> roots,
  Offset Function(Shape root) way,
) {
  final changed = <String, Shape>{};
  for (final root in roots) {
    final delta = way(root);
    if (delta == Offset.zero) continue;
    // Moving a copy as a whole is no deviation from the main component, moving
    // a single part inside it is.
    final insideCopy = root.isCopy && !root.isComponentRoot;
    for (final shape in page.subtreeOf(root.id)) {
      changed[shape.id] = shape.translated(
        delta.dx,
        delta.dy,
        touch: insideCopy && shape.id == root.id ? 'geometry-group' : null,
      );
    }
  }
  if (changed.isNotEmpty) refitGroupsAround(page, changed);
  return changed;
}
