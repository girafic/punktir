import 'dart:math' as math;
import 'dart:ui';

import '../format/json_utils.dart';
import '../model/matrix2d.dart';
import '../model/paint_source.dart';
import '../model/shape.dart';
import 'outline.dart';

/// Outline of a shape in local coordinates, so before `Shape.matrix`.
class ShapeGeometry {
  ShapeGeometry._(this._rrect, this._oval, this._path, {this.isOpen = false});

  factory ShapeGeometry.of(Shape shape) {
    switch (shape.type) {
      case ShapeType.circle:
        return ShapeGeometry._(null, shape.selrect, null);
      case ShapeType.path:
      case ShapeType.boolean:
        final data = shape.pathData!;
        final inverse = shape.inverseMatrix;
        final local = inverse.isIdentity ? data : data.map(inverse.apply);
        return ShapeGeometry._(
          null,
          null,
          local.toPath(evenOdd: shape.evenOdd),
          isOpen: data.isOpen,
        );
      case ShapeType.frame:
      case ShapeType.group:
      case ShapeType.rect:
      case ShapeType.text:
      case ShapeType.svgRaw:
      case ShapeType.image:
        final [r1, r2, r3, r4] = shape.radii;
        return ShapeGeometry._(
          RRect.fromRectAndCorners(
            shape.selrect,
            topLeft: Radius.circular(r1),
            topRight: Radius.circular(r2),
            bottomRight: Radius.circular(r3),
            bottomLeft: Radius.circular(r4),
          ),
          null,
          null,
        );
    }
  }

  final RRect? _rrect;
  final Rect? _oval;
  final Path? _path;

  /// Open paths have no inside and outside, their stroke is always centered.
  final bool isOpen;

  /// Rectangles and ellipses can be enlarged exactly, paths cannot.
  bool get canInflate => _path == null;

  late final Path path = _path ?? (Path()..addShapeOutline(_rrect, _oval));

  void draw(Canvas canvas, Paint paint) {
    final rrect = _rrect;
    final oval = _oval;
    if (rrect != null) {
      canvas.drawRRect(rrect, paint);
    } else if (oval != null) {
      canvas.drawOval(oval, paint);
    } else {
      canvas.drawPath(path, paint);
    }
  }

  void clip(Canvas canvas) {
    final rrect = _rrect;
    if (rrect == null) {
      canvas.clipPath(path);
    } else if (rrect.isRect) {
      canvas.clipRect(rrect.outerRect);
    } else {
      canvas.clipRRect(rrect);
    }
  }

  ShapeGeometry inflated(double delta) {
    if (delta == 0 || !canInflate) return this;
    final rrect = _rrect;
    if (rrect == null) {
      return ShapeGeometry._(null, _oval!.inflate(delta), null);
    }
    // Rectangles with sharp corners keep them, as with feMorphology.
    return ShapeGeometry._(
      rrect.isRect
          ? RRect.fromRectAndRadius(rrect.outerRect.inflate(delta), Radius.zero)
          : rrect.inflate(delta),
      null,
      null,
    );
  }
}

extension on Path {
  /// Starts like the elements in SVG: rectangles top left, ellipses on the
  /// right. The dashes of a stroke begin there.
  void addShapeOutline(RRect? rrect, Rect? oval) {
    if (oval != null) addOval(oval);
    if (rrect == null) return;
    if (rrect.isRect) return addRect(rrect.outerRect);
    final r = rrect.scaleRadii();
    moveTo(r.left + r.tlRadiusX, r.top);
    lineTo(r.right - r.trRadiusX, r.top);
    arcToPoint(Offset(r.right, r.top + r.trRadiusY), radius: r.trRadius);
    lineTo(r.right, r.bottom - r.brRadiusY);
    arcToPoint(Offset(r.right - r.brRadiusX, r.bottom), radius: r.brRadius);
    lineTo(r.left + r.blRadiusX, r.bottom);
    arcToPoint(Offset(r.left, r.bottom - r.blRadiusY), radius: r.blRadius);
    lineTo(r.left, r.top + r.tlRadiusY);
    arcToPoint(Offset(r.left + r.tlRadiusX, r.top), radius: r.tlRadius);
    close();
  }
}

/// Caps, as far as the line draws them itself, see [linePathEnds].
StrokeCap strokeCapOf(Shape shape, StrokeSpec stroke) {
  // Paths imported from SVG bring their line attributes along here.
  if (asJson(shape.json['svgAttrs'])?['strokeLinecap'] == 'round') {
    return StrokeCap.round;
  }
  if (stroke.capStart != stroke.capEnd) return StrokeCap.butt;
  return switch (stroke.capStart) {
    'round' => StrokeCap.round,
    'square' => StrokeCap.square,
    _ => StrokeCap.butt,
  };
}

StrokeJoin strokeJoinOf(Shape shape) =>
    switch (asJson(shape.json['svgAttrs'])?['strokeLinejoin']) {
      'round' => StrokeJoin.round,
      'bevel' => StrokeJoin.bevel,
      _ => StrokeJoin.miter,
    };

/// Arrowheads and other ends of an open path as an area, `null` without any.
///
/// Sizes from `cap-markers` in Penpot. They grow with the width of the line.
Outline? linePathEnds(Path source, StrokeSpec stroke) {
  final start = stroke.capStart;
  final end = stroke.capEnd;
  // The line itself already draws equal round or square ends.
  if (!stroke.hasMarkers && start == end) return null;
  final metrics = source.computeMetrics().toList();
  if (metrics.isEmpty) return null;
  final result = Outline();
  void add(String? cap, Tangent? tangent, {required bool reversed}) {
    if (cap == null || tangent == null) return;
    final direction = reversed ? -tangent.vector : tangent.vector;
    final length = direction.distance;
    if (length == 0) return;
    final x = direction / length * stroke.width;
    _addMarker(
      result,
      cap,
      Matrix2D(
        x.dx,
        x.dy,
        -x.dy,
        x.dx,
        tangent.position.dx,
        tangent.position.dy,
      ),
      stroke.width,
    );
  }

  add(start, metrics.first.getTangentForOffset(0), reversed: true);
  add(
    end,
    metrics.last.getTangentForOffset(metrics.last.length),
    reversed: false,
  );
  return result;
}

/// End for a line of width 1 that ends at the origin towards the right. [at]
/// brings it to its place.
void _addMarker(Outline out, String cap, Matrix2D at, double width) {
  void polygon(double scale, List<Offset> points) =>
      out.addPolygon([for (final p in points) at.apply(p * scale)]);
  switch (cap) {
    case 'line-arrow':
      polygon(8.5 / 6, const [
        Offset(-1.5, -2.5),
        Offset(1, 0),
        Offset(-1.5, 2.5),
        Offset(-2, 2),
        Offset.zero,
        Offset(-2, -2),
      ]);
    case 'triangle-arrow':
      polygon(8.5 / 6, const [Offset(-2, -3), Offset(1, 0), Offset(-2, 3)]);
    case 'square-marker':
      out.addRect(Rect.fromCircle(center: Offset.zero, radius: 4.2426 / 2), at);
    case 'circle-marker':
      out.addCircle(at.apply(Offset.zero), 2 * width);
    case 'diamond-marker':
      polygon(3, const [
        Offset(0, -1),
        Offset(1, 0),
        Offset(0, 1),
        Offset(-1, 0),
      ]);
    case 'round':
      // The other half would lie on the line.
      out.addHalfCircle(
        at.apply(const Offset(0, -0.5)),
        at.apply(const Offset(0, 0.5)),
      );
    case 'square':
      out.addRect(const Rect.fromLTRB(0, -0.5, 0.5, 0.5), at);
  }
}

/// Dashes along a path. [pattern] alternates between dash and gap.
Path dashPath(Path source, List<double> pattern) {
  final total = pattern.fold(0.0, (sum, v) => sum + math.max(0, v));
  if (total <= 0) return source;
  final result = Path();
  for (final metric in source.computeMetrics()) {
    var distance = 0.0;
    var index = 0;
    while (distance < metric.length) {
      final step = pattern[index % pattern.length];
      if (index.isEven && step > 0) {
        result.addPath(
          metric.extractPath(
            distance,
            math.min(distance + step, metric.length),
          ),
          Offset.zero,
        );
      }
      distance += step;
      index++;
    }
  }
  return result;
}

/// Dotted line as filled circles. Dash lengths of 0 with round ends disappear
/// depending on the backend.
Path dotPath(Path source, double radius, double advance) {
  final result = Path();
  if (advance <= 0) return result;
  for (final metric in source.computeMetrics()) {
    for (var d = 0.0; d < metric.length; d += advance) {
      final tangent = metric.getTangentForOffset(d);
      if (tangent != null) {
        result.addOval(
          Rect.fromCircle(center: tangent.position, radius: radius),
        );
      }
    }
  }
  return result;
}
