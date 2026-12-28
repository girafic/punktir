import 'dart:math' as math;
import 'dart:ui';

import '../geometry/combine.dart';
import '../geometry/edge.dart';
import '../geometry/stroke_outline.dart';
import '../model/path_data.dart';
import '../model/shape.dart';
import 'text_outline.dart';

/// Outlines of shapes as a path, like `shape-to-path` in Penpot.

/// Looks up a shape in the current state.
typedef ShapeLookup = Shape? Function(String id);

/// Handle length with which four curves make a circle, `bezier-circle-c`.
const double _circle = 0.551915024494;

/// Outline of [shape] in page coordinates. Groups consist of the outlines of
/// their children, boolean shapes of their combination.
PathData outlineOf(Shape shape, ShapeLookup at) {
  switch (shape.type) {
    case ShapeType.path:
      return shape.pathData!;
    case ShapeType.boolean:
      return boolPathOf(shape, at);
    case ShapeType.group:
    case ShapeType.frame:
      return PathData([
        for (final id in shape.children)
          if (at(id) case final child? when _counts(child))
            ..._plain(child, at).segments,
      ], asString: true);
    case ShapeType.circle:
    case ShapeType.rect:
    case ShapeType.image:
    case ShapeType.text:
    case ShapeType.svgRaw:
      final hasLetters =
          shape.type == ShapeType.text && textOutlineBlocker(shape) == null;
      final local = hasLetters ? textOutlineOf(shape) : boxOutline(shape);
      return shape.matrix.isIdentity ? local : local.map(shape.matrix.apply);
  }
}

/// Outline of an ellipse or a rectangle before `Shape.matrix`.
PathData boxOutline(Shape shape) => PathData(
  shape.type == ShapeType.circle
      ? _ellipse(shape.selrect)
      : _roundedRect(shape.selrect, shape.radii),
  asString: true,
);

/// Outline that is right even without a fill rule of its own. In a group, the
/// same one applies to all parts.
PathData _plain(Shape child, ShapeLookup at) {
  final path = outlineOf(child, at);
  if (!child.isPathLike || !child.evenOdd) return path;
  return pathOfLoops(
    combineOutlines([Outline(loopsOf(path), evenOdd: true)], BoolKind.union),
  );
}

bool _counts(Shape child) => !child.hidden && child.type != ShapeType.svgRaw;

/// Calculates the boolean shape [shape] from its children.
PathData boolPathOf(Shape shape, ShapeLookup at) {
  final kind = BoolKind.parse(shape.json['boolType']);
  return pathOfLoops(
    combineOutlines([
      for (final id in shape.children)
        if (at(id) case final child? when _counts(child))
          Outline(
            loopsOf(outlineOf(child, at)),
            evenOdd: child.isPathLike && child.evenOdd,
          ),
    ], kind),
  );
}

/// Closed loops of a path. Open subpaths are closed by a straight line, the
/// renderer fills them that way too.
List<List<Edge>> loopsOf(PathData path) {
  final loops = <List<Edge>>[];
  var loop = <Edge>[];
  var start = Offset.zero;
  var from = Offset.zero;
  void finish() {
    if (loop.isNotEmpty) {
      if (from != start) loop.add(Edge.line(from, start));
      loops.add(loop);
    }
    loop = <Edge>[];
    from = start;
  }

  for (final s in path.segments) {
    final to = Offset(s.x, s.y);
    switch (s.type) {
      case SegmentType.move:
        finish();
        start = to;
        from = to;
      case SegmentType.line:
        loop.add(Edge.line(from, to));
        from = to;
      case SegmentType.curve:
        loop.add(
          Edge.curve(from, Offset(s.c1x, s.c1y), Offset(s.c2x, s.c2y), to),
        );
        from = to;
      case SegmentType.close:
        finish();
    }
  }
  finish();
  return loops;
}

/// Contours of a path, open where it is not closed explicitly.
List<Contour> contoursOf(PathData path) {
  final contours = <Contour>[];
  var edges = <Edge>[];
  var start = Offset.zero;
  var from = Offset.zero;
  void finish({bool closed = false}) {
    if (closed && from != start) edges.add(Edge.line(from, start));
    if (edges.isNotEmpty) contours.add(Contour(edges, closed: closed));
    edges = <Edge>[];
    from = start;
  }

  for (final s in path.segments) {
    final to = Offset(s.x, s.y);
    switch (s.type) {
      case SegmentType.move:
        finish();
        start = to;
      case SegmentType.line:
        edges.add(Edge.line(from, to));
      case SegmentType.curve:
        edges.add(
          Edge.curve(from, Offset(s.c1x, s.c1y), Offset(s.c2x, s.c2y), to),
        );
      case SegmentType.close:
        finish(closed: true);
        continue;
    }
    from = to;
  }
  finish();
  return contours;
}

/// Path from closed loops, rounded to one hundred-thousandth.
PathData pathOfLoops(List<List<Edge>> loops) {
  double round(double v) => (v * 1e5).roundToDouble() / 1e5;
  final segments = <PathSegment>[];
  for (final loop in loops) {
    segments.add(
      PathSegment.move(round(loop.first.a.dx), round(loop.first.a.dy)),
    );
    for (final (index, edge) in loop.indexed) {
      if (!edge.isLine) {
        segments.add(
          PathSegment.curve(
            round(edge.c1.dx),
            round(edge.c1.dy),
            round(edge.c2.dx),
            round(edge.c2.dy),
            round(edge.b.dx),
            round(edge.b.dy),
          ),
        );
      } else if (index < loop.length - 1) {
        // Closing already draws the last straight line.
        segments.add(PathSegment.line(round(edge.b.dx), round(edge.b.dy)));
      }
    }
    segments.add(const PathSegment.close());
  }
  return PathData(segments, asString: true);
}

List<PathSegment> _ellipse(Rect r) {
  final c = r.center;
  final dx = r.width / 2 * _circle;
  final dy = r.height / 2 * _circle;
  return [
    PathSegment.move(c.dx, r.top),
    PathSegment.curve(c.dx + dx, r.top, r.right, c.dy - dy, r.right, c.dy),
    PathSegment.curve(r.right, c.dy + dy, c.dx + dx, r.bottom, c.dx, r.bottom),
    PathSegment.curve(c.dx - dx, r.bottom, r.left, c.dy + dy, r.left, c.dy),
    PathSegment.curve(r.left, c.dy - dy, c.dx - dx, r.top, c.dx, r.top),
    const PathSegment.close(),
  ];
}

List<PathSegment> _roundedRect(Rect r, List<double> radii) {
  // Radii that are too large shrink together, as in CSS.
  final [tl, tr, br, bl] = radii;
  var scale = 1.0;
  for (final (sum, side) in [
    (tl + tr, r.width),
    (tr + br, r.height),
    (br + bl, r.width),
    (bl + tl, r.height),
  ]) {
    if (sum > side) scale = math.min(scale, side / sum);
  }
  final [r1, r2, r3, r4] = [for (final radius in radii) radius * scale];
  // Distance of the handle from the corner.
  const k = 1 - _circle;
  return [
    PathSegment.move(r.left + r1, r.top),
    PathSegment.line(r.right - r2, r.top),
    if (r2 > 0)
      PathSegment.curve(
        r.right - r2 * k,
        r.top, //
        r.right,
        r.top + r2 * k,
        r.right,
        r.top + r2,
      ),
    PathSegment.line(r.right, r.bottom - r3),
    if (r3 > 0)
      PathSegment.curve(
        r.right,
        r.bottom - r3 * k, //
        r.right - r3 * k,
        r.bottom,
        r.right - r3,
        r.bottom,
      ),
    PathSegment.line(r.left + r4, r.bottom),
    if (r4 > 0)
      PathSegment.curve(
        r.left + r4 * k,
        r.bottom, //
        r.left,
        r.bottom - r4 * k,
        r.left,
        r.bottom - r4,
      ),
    PathSegment.line(r.left, r.top + r1),
    if (r1 > 0)
      PathSegment.curve(
        r.left,
        r.top + r1 * k, //
        r.left + r1 * k,
        r.top,
        r.left + r1,
        r.top,
      ),
    const PathSegment.close(),
  ];
}
