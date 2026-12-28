import 'dart:math' as math;
import 'dart:ui';

import '../model/document.dart';
import '../model/paint_source.dart';
import '../model/shape.dart';

/// Hit testing in page coordinates.
class PageHitTester {
  const PageHitTester(
    this.page, {
    required this.tolerance,
    this.ignoresLocks = false,
    this.seesThrough = false,
  });

  final PenpotPage page;

  /// Catch radius in page coordinates, so already divided by the zoom.
  final double tolerance;

  /// Hit locked shapes, for example while playing a prototype.
  final bool ignoresLocks;

  /// Rectangles and ellipses without a fill are only hit at their stroke, and
  /// going deep skips boards without a fill. What lies behind them can be
  /// reached then, as on the canvas in Penpot.
  final bool seesThrough;

  /// Chain from [root] to the shape hit inside it, or empty.
  List<Shape> chainIn(Shape root, Offset point) =>
      _hit(root, point) ?? const [];

  /// Chain from the child of the page root to the shape that was hit, or empty.
  List<Shape> chainAt(Offset point) {
    for (final id in page.root.children.reversed) {
      final shape = page[id];
      if (shape == null) continue;
      final chain = _hit(shape, point);
      if (chain != null) return chain;
    }
    return const [];
  }

  /// Everything at [point], topmost first. What is in a board or group comes
  /// before it. Unlike with a click, what is covered counts too.
  List<Shape> allAt(Offset point) {
    final found = <Shape>[];
    for (final id in page.root.children.reversed) {
      if (page[id] case final shape?) _collect(shape, point, found);
    }
    return found;
  }

  void _collect(Shape shape, Offset point, List<Shape> found) {
    if (shape.hidden || shape.blocked && !ignoresLocks) return;
    final inside = _inside(shape, point);
    final children = shape.type == ShapeType.frame
        ? page.paintOrderOf(shape)
        : shape.children;
    if (shape.isMaskedGroup) {
      final mask = children.isEmpty ? null : page[children.first];
      if (mask == null || !_inside(mask, point)) return;
    }
    if (inside ||
        shape.type == ShapeType.group ||
        shape.type == ShapeType.frame && !shape.clipsContent) {
      for (final id in children.reversed) {
        if (page[id] case final child?) _collect(child, point, found);
      }
    }
    if (inside) found.add(shape);
  }

  List<Shape>? _hit(Shape shape, Offset point) {
    if (shape.hidden || shape.blocked && !ignoresLocks) return null;
    switch (shape.type) {
      case ShapeType.group:
        final children = shape.children;
        if (shape.isMaskedGroup) {
          final mask = children.isEmpty ? null : page[children.first];
          if (mask == null || !_inside(mask, point)) return null;
        }
        for (final id in children.reversed) {
          final child = page[id];
          final chain = child == null ? null : _hit(child, point);
          if (chain != null) return [shape, ...chain];
        }
        return null;
      case ShapeType.frame:
        final inside = _inside(shape, point);
        if (shape.clipsContent && !inside) return null;
        for (final id in page.paintOrderOf(shape).reversed) {
          final child = page[id];
          final chain = child == null ? null : _hit(child, point);
          if (chain != null) return [shape, ...chain];
        }
        return inside ? [shape] : null;
      case ShapeType.boolean:
        if (!_inside(shape, point)) return null;
        // The children are not visible, a double-click selects them
        // nevertheless.
        for (final id in shape.children.reversed) {
          final child = page[id];
          final chain = child == null ? null : _hit(child, point);
          if (chain != null) return [shape, ...chain];
        }
        return [shape];
      case ShapeType.rect:
      case ShapeType.path:
      case ShapeType.text:
      case ShapeType.circle:
      case ShapeType.svgRaw:
      case ShapeType.image:
        return _inside(shape, point) ? [shape] : null;
    }
  }

  bool _inside(Shape shape, Offset point) {
    final isHollow =
        seesThrough &&
        (shape.type == ShapeType.rect || shape.type == ShapeType.circle) &&
        !shape.hasFill;
    if (isHollow) return _onStroke(shape, point);
    if (!shape.bounds.inflate(tolerance).contains(point)) return false;
    final local = shape.inverseMatrix.apply(point);
    final box = shape.selrect;
    switch (shape.type) {
      case ShapeType.circle:
        return _inEllipse(box.inflate(tolerance), local);
      case ShapeType.path:
      case ShapeType.boolean:
        final path = shape.pathData!.toPath(evenOdd: shape.evenOdd);
        if (shape.fills.isNotEmpty && path.contains(point)) return true;
        final reach =
            tolerance +
            shape.strokes.fold(0.0, (w, s) => math.max(w, s.width / 2));
        return _nearPath(path, point, reach);
      case ShapeType.frame:
      case ShapeType.group:
      case ShapeType.rect:
      case ShapeType.text:
      case ShapeType.svgRaw:
      case ShapeType.image:
        return box.inflate(tolerance).contains(local);
    }
  }

  static bool _inEllipse(Rect box, Offset point) {
    final d = point - box.center;
    final (rx, ry) = (box.width / 2, box.height / 2);
    return (d.dx * d.dx) / (rx * rx) + (d.dy * d.dy) / (ry * ry) <= 1;
  }

  /// Between the outer and the inner edge of the stroke. Without one there is
  /// nothing to hit.
  bool _onStroke(Shape shape, Offset point) {
    if (shape.strokes.isEmpty) return false;
    var (outer, inner) = (tolerance, tolerance);
    for (final stroke in shape.strokes) {
      final width = stroke.sides?.reduce(math.max) ?? stroke.width;
      final (out, into) = switch (stroke.alignment) {
        StrokeAlignment.center => (width / 2, width / 2),
        StrokeAlignment.outer => (width, 0.0),
        StrokeAlignment.inner => (0.0, width),
      };
      outer = math.max(outer, out + tolerance);
      inner = math.max(inner, into + tolerance);
    }
    if (!shape.bounds.inflate(outer).contains(point)) return false;
    final local = shape.inverseMatrix.apply(point);
    final box = shape.selrect;
    bool isIn(Rect area) => shape.type == ShapeType.circle
        ? _inEllipse(area, local)
        : area.contains(local);
    // Too small for a hole.
    final isFull = box.shortestSide <= 2 * inner;
    return isIn(box.inflate(outer)) && (isFull || !isIn(box.deflate(inner)));
  }

  static bool _nearPath(Path path, Offset point, double reach) {
    for (final metric in path.computeMetrics()) {
      // At most 400 samples per subpath, so that long paths stay smooth.
      final step = math.max(reach, metric.length / 400);
      for (var d = 0.0; d <= metric.length; d += step) {
        final position = metric.getTangentForOffset(d)?.position;
        if (position != null &&
            (position - point).distance <= math.max(reach, step / 2)) {
          return true;
        }
      }
    }
    return false;
  }

  /// Which link of the chain a click selects.
  ///
  /// As in Penpot: a click hits the topmost element in the board, a
  /// double-click goes one level deeper, [deep] (Cmd/Ctrl) directly to the very
  /// bottom. Within a group that is already open, the level is kept.
  Shape? target(
    List<Shape> chain, {
    required Set<String> selection,
    bool descend = false,
    bool deep = false,
  }) {
    if (chain.isEmpty) return null;
    if (deep) {
      return chain.lastWhere(
        (shape) =>
            !seesThrough ||
            shape.type != ShapeType.frame ||
            shape == chain.first ||
            shape.hasFill,
        orElse: () => chain.last,
      );
    }
    final board = chain.first.type == ShapeType.frame;
    if (board && chain.length == 1) {
      // The empty area of a board with content starts a selection frame.
      final only = chain.first;
      return only.children.isEmpty || selection.contains(only.id) ? only : null;
    }
    final first = board ? 1 : 0;

    var level = first;
    for (var i = first; i < chain.length; i++) {
      if (selection.contains(chain[i].id)) {
        level = descend ? i + 1 : i;
        break;
      }
      // A sibling is selected: the click stays on this level.
      if (i > first && chain[i - 1].children.any(selection.contains)) level = i;
    }
    return chain[math.min(level, chain.length - 1)];
  }

  /// Shapes for the selection frame: children of the boards and loose elements.
  Set<String> within(Rect area) {
    final result = <String>{};
    for (final id in page.root.children) {
      final shape = page[id];
      if (shape == null || shape.hidden || shape.blocked) continue;
      if (shape.type != ShapeType.frame) {
        if (area.overlaps(shape.bounds)) result.add(id);
        continue;
      }
      if (_containsRect(area, shape.bounds)) {
        result.add(id);
      } else if (area.overlaps(shape.bounds)) {
        for (final childId in shape.children) {
          final child = page[childId];
          if (child != null &&
              !child.hidden &&
              !child.blocked &&
              area.overlaps(child.bounds)) {
            result.add(childId);
          }
        }
      }
    }
    return result;
  }

  static bool _containsRect(Rect outer, Rect inner) =>
      outer.left <= inner.left &&
      outer.top <= inner.top &&
      outer.right >= inner.right &&
      outer.bottom >= inner.bottom;
}
