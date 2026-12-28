import 'dart:math' as math;
import 'dart:ui';

import '../model/document.dart';
import '../model/matrix2d.dart';
import '../model/shape.dart';
import 'scale_content.dart';

/// The eight handles. [dx] and [dy] tell which edge moves along.
enum ResizeHandle {
  topLeft(-1, -1),
  top(0, -1),
  topRight(1, -1),
  right(1, 0),
  bottomRight(1, 1),
  bottom(0, 1),
  bottomLeft(-1, 1),
  left(-1, 0);

  const ResizeHandle(this.dx, this.dy);

  final int dx;
  final int dy;

  bool get isCorner => dx != 0 && dy != 0;
}

/// Frame around the selection: for one shape including its rotation, for
/// several parallel to the axes.
class SelectionFrame {
  const SelectionFrame(this.rect, this.matrix);

  static SelectionFrame? of(List<Shape> shapes) {
    if (shapes.isEmpty) return null;
    if (shapes.length == 1) {
      return SelectionFrame(shapes.single.selrect, shapes.single.matrix);
    }
    return SelectionFrame(
      shapes.map((s) => s.bounds).reduce((a, b) => a.expandToInclude(b)),
      Matrix2D.identity,
    );
  }

  /// In its own coordinate system without rotation.
  final Rect rect;
  final Matrix2D matrix;

  List<Offset> get corners => cornersFor(rect);

  /// Corners of another rectangle in the same coordinate system.
  List<Offset> cornersFor(Rect r) => Shape.cornersOf(r, matrix);

  /// New rectangle if [handle] moves by [delta] (page coordinates). With
  /// [onPixels] it falls on whole units, see [settled].
  ///
  /// Nothing is mirrored, it stops at one unit.
  Rect dragged(
    ResizeHandle handle,
    Offset delta, {
    bool keepRatio = false,
    bool fromCenter = false,
    bool onPixels = true,
  }) {
    final local = matrix.inverted().applyLinear(delta);
    final least = onPixels ? 1.0 : 0.01;

    double size(double length, double move, int direction) => direction == 0
        ? length
        : math.max(least, length + move * direction * (fromCenter ? 2 : 1));

    var w = size(rect.width, local.dx, handle.dx);
    var h = size(rect.height, local.dy, handle.dy);
    if (keepRatio && rect.width > 0 && rect.height > 0) {
      final sx = w / rect.width;
      final sy = h / rect.height;
      final scale = handle.dx == 0
          ? sy
          : handle.dy == 0
          ? sx
          : math.max(sx, sy);
      w = rect.width * scale;
      h = rect.height * scale;
    }

    double start(double lo, double hi, double length, int direction) {
      if (direction == 0 && !keepRatio) return lo;
      return switch (direction) {
        1 when !fromCenter => lo,
        -1 when !fromCenter => hi - length,
        // When dragging an edge, the other axis grows along on both sides.
        _ => (lo + hi - length) / 2,
      };
    }

    final next = Rect.fromLTWH(
      start(rect.left, rect.right, w, handle.dx),
      start(rect.top, rect.bottom, h, handle.dy),
      w,
      h,
    );
    return onPixels ? settled(next) : next;
  }

  /// [next] with whole width and height, moved on the page so that the frame
  /// around it starts at whole units. After `pixel_precision.cljc`.
  Rect settled(Rect next) {
    final sized = Rect.fromLTWH(
      next.left,
      next.top,
      _whole(next.width),
      _whole(next.height),
    );
    final corner = Shape.boundsOf(cornersFor(sized)).topLeft;
    final shift =
        Offset(corner.dx.roundToDouble(), corner.dy.roundToDouble()) - corner;
    return shift.distance < 1e-9
        ? sized
        : sized.shift(matrix.inverted().applyLinear(shift));
  }

  /// Lines stay lines, everything else is at least one unit large.
  static double _whole(double length) =>
      length <= 0.01 ? length : math.max(1, length.roundToDouble());
}

/// Behavior of a child on one axis when its container grows.
enum AxisConstraint { start, end, center, stretch, scale }

AxisConstraint horizontalConstraint(
  Shape child, {
  required bool parentIsFrame,
}) => switch (child.json['constraintsH']) {
  'left' => AxisConstraint.start,
  'right' => AxisConstraint.end,
  'center' => AxisConstraint.center,
  'leftright' => AxisConstraint.stretch,
  'scale' => AxisConstraint.scale,
  _ => parentIsFrame ? AxisConstraint.start : AxisConstraint.scale,
};

AxisConstraint verticalConstraint(Shape child, {required bool parentIsFrame}) =>
    switch (child.json['constraintsV']) {
      'top' => AxisConstraint.start,
      'bottom' => AxisConstraint.end,
      'center' => AxisConstraint.center,
      'topbottom' => AxisConstraint.stretch,
      'scale' => AxisConstraint.scale,
      _ => parentIsFrame ? AxisConstraint.start : AxisConstraint.scale,
    };

/// Axes of a container: origin at the top left, unit vectors along the edges.
class _Axes {
  _Axes(List<Offset> corners)
    : width = (corners[1] - corners[0]).distance,
      height = (corners[3] - corners[0]).distance,
      matrix = _build(corners);

  final double width;
  final double height;
  final Matrix2D matrix;

  static Matrix2D _build(List<Offset> p) {
    Offset unit(Offset v, Offset fallback) =>
        v.distance < 1e-9 ? fallback : v / v.distance;
    final x = unit(p[1] - p[0], const Offset(1, 0));
    final y = unit(p[3] - p[0], const Offset(0, 1));
    return Matrix2D(x.dx, x.dy, y.dx, y.dy, p[0].dx, p[0].dy);
  }
}

/// Mapping of a child whose container grows from [before] to [after].
///
/// Penpot calculates this in `constraints.cljc` with intersections and angles.
/// In the axes of the container, only `x' = scale·x + shift` per axis is left
/// of it. The result is the same, see test/constraints_test.dart.
///
/// `relative` is the movement compared to the container. If it is the identity,
/// a component copy does not deviate from its template.
({Matrix2D page, Matrix2D relative}) constraintTransform({
  required List<Offset> child,
  required AxisConstraint horizontal,
  required AxisConstraint vertical,
  required List<Offset> before,
  required List<Offset> after,
}) {
  final from = _Axes(before);
  final to = _Axes(after);
  final toLocal = from.matrix.inverted();
  final extent = Shape.boundsOf(child.map(toLocal.apply));

  (double, double) axis(
    AxisConstraint c,
    double lo,
    double hi,
    double old,
    double now,
  ) {
    final grow = now - old;
    switch (c) {
      case AxisConstraint.start:
        return (1, 0);
      case AxisConstraint.end:
        return (1, grow);
      case AxisConstraint.center:
        return (1, grow / 2);
      case AxisConstraint.scale:
        return (now / math.max(old, 0.01), 0);
      case AxisConstraint.stretch:
        final scale = math.max(hi - lo + grow, 0.01) / math.max(hi - lo, 0.01);
        return (scale, lo - scale * lo);
    }
  }

  final (sx, dx) = axis(
    horizontal,
    extent.left,
    extent.right,
    from.width,
    to.width,
  );
  final (sy, dy) = axis(
    vertical,
    extent.top,
    extent.bottom,
    from.height,
    to.height,
  );
  final relative = Matrix2D(sx, 0, 0, sy, dx, dy);
  return (
    page: to.matrix.multiply(relative).multiply(toLocal),
    relative: relative,
  );
}

/// Resizes [roots] so that the frame moves from [before] to [after]. Children
/// follow their constraints. Children in the flow of a layout only move along,
/// `reflow` determines their place afterwards.
///
/// With [content] everything grows evenly, no matter what the constraints say,
/// and fonts, strokes and distances grow by this factor too.
Map<String, Shape> resizeShapes(
  PenpotPage page,
  Iterable<Shape> roots, {
  required List<Offset> before,
  required List<Offset> after,
  double? content,
}) {
  final changed = <String, Shape>{};
  final whole = constraintTransform(
    child: before,
    horizontal: AxisConstraint.scale,
    vertical: AxisConstraint.scale,
    before: before,
    after: after,
  ).page;
  for (final root in roots) {
    resizeTree(
      (id) => page[id],
      root,
      whole,
      changed,
      touched: true,
      rigid: content != null,
    );
  }
  return content == null
      ? changed
      : changed.map((id, shape) => MapEntry(id, scaledContent(shape, content)));
}

/// Applies [t] to [shape] and passes it on to the content by the constraints.
/// [lookup] provides the state before, results go into [changed]. With [rigid]
/// the content does exactly the same as [shape].
void resizeTree(
  Shape? Function(String id) lookup,
  Shape shape,
  Matrix2D t,
  Map<String, Shape> changed, {
  required bool touched,
  bool rigid = false,
}) {
  if (t.isIdentity) return;
  final next = shape.mapped(t, touch: touched ? 'geometry-group' : null);
  changed[shape.id] = next;
  if (shape.children.isEmpty) return;

  final parentIsFrame = shape.type == ShapeType.frame;
  final after = [for (final p in shape.points) t.apply(p)];
  for (final id in shape.children) {
    final child = lookup(id);
    if (child == null) continue;
    if (rigid || t.isTranslation) {
      resizeTree(lookup, child, t, changed, touched: false, rigid: rigid);
      continue;
    }
    final placed = shape.hasLayout && child.inFlow;
    final result = constraintTransform(
      child: child.points,
      horizontal: placed
          ? AxisConstraint.start
          : horizontalConstraint(child, parentIsFrame: parentIsFrame),
      vertical: placed
          ? AxisConstraint.start
          : verticalConstraint(child, parentIsFrame: parentIsFrame),
      before: shape.points,
      after: after,
    );
    resizeTree(
      lookup,
      child,
      result.page,
      changed,
      touched: !result.relative.isIdentity,
    );
  }

  // Children with fixed distances no longer fill a group.
  if (shape.type == ShapeType.group) {
    final ids = shape.isMaskedGroup ? shape.children.take(1) : shape.children;
    changed[shape.id] = next.fittedTo([
      for (final id in ids) ...?(changed[id] ?? lookup(id))?.points,
    ]);
  }
}

/// Brings each of the [roots] to whole units on its own after they were resized
/// together. [page] is the state afterwards, [changed] what has changed.
Map<String, Shape> settleResized(
  PenpotPage page,
  Iterable<Shape> roots,
  Map<String, Shape> changed,
) {
  final next = {...changed};
  for (final Shape(:id) in roots) {
    final root = page[id]!;
    final frame = SelectionFrame(root.selrect, root.matrix);
    final rect = frame.settled(root.selrect);
    final after = frame.cornersFor(rect);
    if ((rect.width - root.selrect.width).abs() > 1e-6 ||
        (rect.height - root.selrect.height).abs() > 1e-6) {
      next.addAll(
        resizeShapes(page, [root], before: frame.corners, after: after),
      );
      continue;
    }
    final way = after.first - frame.corners.first;
    if (way.distance < 1e-6) continue;
    for (final shape in page.subtreeOf(id)) {
      next[shape.id] = shape.translated(way.dx, way.dy);
    }
  }
  return next;
}
