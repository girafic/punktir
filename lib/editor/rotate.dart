import 'dart:ui';

import '../model/document.dart';
import '../model/shape.dart';
import 'structure.dart';

/// Rotates [roots] rigidly with their content by [degrees], without [center]
/// each around its own center.
///
/// Children follow regardless of their constraints. In component copies, only
/// the rotated element itself therefore counts as changed.
Map<String, Shape> rotateShapes(
  PenpotPage page,
  Iterable<Shape> roots,
  double Function(Shape root) degrees, {
  Offset? center,
}) {
  final changed = <String, Shape>{};
  for (final root in roots) {
    final angle = degrees(root);
    if (angle % 360 == 0) continue;
    final pivot = center ?? root.selrect.center;
    for (final shape in page.subtreeOf(root.id)) {
      changed[shape.id] = shape.rotated(
        angle,
        pivot,
        touch: shape.id == root.id ? 'geometry-group' : null,
      );
    }
  }
  refitGroupsAround(page, changed);
  return changed;
}
