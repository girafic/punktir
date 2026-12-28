import 'dart:ui';

import '../format/json_utils.dart';
import '../geometry/combine.dart';
import '../geometry/edge.dart';
import '../geometry/stroke_outline.dart';
import '../l10n/l10n.dart';
import '../model/document.dart';
import '../model/matrix2d.dart';
import '../model/paint_source.dart';
import '../model/path_data.dart';
import '../model/shape.dart';
import '../model/svg_path.dart';
import '../render/outline.dart' as drawn;
import '../render/paints.dart';
import '../render/shape_geometry.dart';
import '../render/side_strokes.dart';
import 'outline.dart';
import 'shape_factory.dart';
import 'structure.dart';
import 'text_outline.dart';

/// Turns strokes into areas of their own, `convert-selected-strokes-to-path` in
/// Penpot.
///
/// Skia calculates the outline there. `dart:ui` does not give its outline away,
/// so it is created here, with the same joins, caps and dashes that
/// `ShapePainter` draws.

/// Area of [stroke] on [shape] in its own coordinates, so before
/// `Shape.matrix`. `null` if it consists of too many dashes.
PathData? strokeAreaOf(Shape shape, StrokeSpec stroke) {
  if (shape.type == ShapeType.text) return textStrokeAreaOf(shape, stroke);
  if (stroke.sides != null) return pathOfLoops(_sideArea(shape, stroke));

  final isPath = shape.isPathLike;
  final PathData local;
  final Offset? start;
  if (isPath) {
    final data = shape.pathData!;
    local = shape.matrix.isIdentity
        ? data
        : data.map(shape.inverseMatrix.apply);
    start = null;
  } else {
    local = boxOutline(shape);
    // The renderer starts the dashes here too, for rectangles on its own
    // accord.
    start = shape.type == ShapeType.circle ? shape.selrect.centerRight : null;
  }
  final isOpen = isPath && shape.pathData!.isOpen;
  final contours = [
    for (final contour in contoursOf(local))
      start == null ? contour : contour.startingAt(start),
  ];
  // Open paths have no inside and outside.
  final alignment = isOpen ? StrokeAlignment.center : stroke.alignment;
  final width = alignment == StrokeAlignment.center
      ? stroke.width
      : stroke.width * 2;

  final parts = _partsOf(shape, stroke, contours, width);
  if (parts == null) return null;
  if (isOpen) {
    final ends = linePathEnds(local.toPath(), stroke);
    if (ends != null) parts.add(_outlineOf(ends));
  }
  final area = unite(parts);
  if (alignment == StrokeAlignment.center || area.isEmpty) {
    return pathOfLoops(area);
  }
  // Twice as wide and then only the right half.
  return pathOfLoops(
    combineOutlines(
      [
        Outline(area),
        Outline(loopsOf(local), evenOdd: isPath && shape.evenOdd),
      ],
      alignment == StrokeAlignment.inner
          ? BoolKind.intersection
          : BoolKind.difference,
    ),
  );
}

List<Outline>? _partsOf(
  Shape shape,
  StrokeSpec stroke,
  List<Contour> contours,
  double width,
) {
  final parts = <Outline>[];
  for (final contour in contours) {
    if (stroke.style == StrokeStyle.dotted) {
      final dots = dotsOf(contour, stroke.width + 5);
      if (dots == null) return null;
      parts.addAll([for (final dot in dots) circleOutline(dot, width / 2)]);
      continue;
    }
    final lines = stroke.style == StrokeStyle.solid
        ? [contour]
        : dashesOf(contour, stroke.dashes(stroke.width));
    if (lines == null) return null;
    for (final line in lines) {
      parts.addAll(
        strokeOutline(
          line,
          width,
          join: strokeJoinOf(shape),
          cap: strokeCapOf(shape, stroke),
        ),
      );
    }
  }
  return parts;
}

/// Stroke of a rectangle with sides of different width.
List<List<Edge>> _sideArea(Shape shape, StrokeSpec stroke) {
  final (shape: band, :clips) = SideStrokes.of(
    shape.selrect,
    shape.radii,
    stroke,
    profile: SideStrokes.profileOf(shape.strokes),
  ).parts;
  return combineOutlines([
    _outlineOf(band),
    for (final clip in clips) _outlineOf(clip),
  ], BoolKind.intersection);
}

Outline _outlineOf(drawn.Outline outline) =>
    Outline(loopsOf(parseSvgPath(outline.data)), evenOdd: outline.isEvenOdd);

// --- Rebuilding -----------------------------------------------------------

/// Why the stroke of [shape] cannot become an area, otherwise `null`.
String? strokePathBlocker(PenpotPage page, Shape shape) {
  if (shape.blocked) return tr('locked');
  final above = page.ancestorsOf(shape.id).toList();
  if (shape.isCopy || above.any((s) => s.isCopy)) {
    return tr('part of a component copy');
  }
  // The area would go beside it, so out of the component.
  if (shape.isComponentRoot) return tr('it is a component');
  if (above.any((s) => s.type == ShapeType.boolean)) {
    return tr('part of a boolean shape');
  }
  final parent = page[shape.parentId];
  if (parent == null) return tr('the page has no stroke');
  if (parent.isMaskedGroup && parent.children.first == shape.id) {
    return tr('it is the mask of the group');
  }
  if (shape.strokes.isNotEmpty) return _ownBlocker(shape);
  return _strokedIn(page, shape).isEmpty ? tr('it has no stroke') : null;
}

String? _ownBlocker(Shape shape) => switch (shape.type) {
  ShapeType.text => textOutlineBlocker(shape),
  ShapeType.svgRaw => tr('it is embedded SVG'),
  _ => null,
};

/// Shapes in [root] with a stroke that can become an area, from bottom to top.
List<Shape> _strokedIn(PenpotPage page, Shape root) {
  final result = <Shape>[];
  void visit(Shape shape) {
    for (final id in shape.children) {
      final child = page[id];
      if (child == null || child.hidden || child.isComponentRoot) continue;
      if (child.isCopy) continue;
      if (child.strokes.isNotEmpty && _ownBlocker(child) == null) {
        result.add(child);
      }
      if (child.type != ShapeType.boolean) visit(child);
    }
  }

  if (root.type != ShapeType.boolean) visit(root);
  return result;
}

/// Replaces the strokes of [shapes] with paths of the same area.
///
/// As in Penpot, the path goes directly above the shape. If a shape has no
/// stroke itself, but something inside it does, a new group above collects all
/// the paths. [ids] are the new layers.
({PenpotPage page, List<String> ids, String? notice}) strokesToPaths(
  PenpotPage page,
  Iterable<Shape> shapes,
  String Function() newId,
) {
  var next = page;
  final ids = <String>[];
  String? notice;
  for (final shape in shapes) {
    final alone = shape.strokes.isNotEmpty;
    final sources = alone ? [shape] : _strokedIn(page, shape);
    final parent = next[shape.parentId]!;
    // In a layout the area keeps its place above the shape.
    final free = parent.hasLayout
        ? const {'layoutItemAbsolute': true}
        : const <String, dynamic>{};

    final groupId = alone ? null : newId();
    final paths = <Shape>[];
    final changed = <String, Shape>{};
    for (final source in sources) {
      final made = _pathsOf(source, parent, newId);
      if (made == null) {
        notice = tr(
          '“{0}” was left as it is: it has too many dashes',
          [source.name],
        );
        continue;
      }
      paths.addAll(made);
      changed[source.id] = source.patched({'strokes': <Json>[]});
    }
    if (changed.isEmpty) continue;

    final added = <String>[];
    if (groupId != null && paths.isNotEmpty) {
      final group = createGroup(
        id: groupId,
        name: '${shape.name} (strokes)',
        rect: Shape.boundsOf([for (final path in paths) ...path.points]),
        parent: parent,
      );
      changed[groupId] = group.patched({
        'shapes': [for (final path in paths) path.id],
        ...free,
      });
      for (final path in paths) {
        changed[path.id] = path.patched({'parentId': groupId});
      }
      added.add(groupId);
    } else {
      for (final path in paths) {
        changed[path.id] = path.patched(free);
        added.add(path.id);
      }
    }
    final at = parent.children.indexOf(shape.id) + 1;
    changed[parent.id] = (changed[parent.id] ?? parent).patched({
      'shapes': [
        ...parent.children.take(at),
        ...added,
        ...parent.children.skip(at),
      ],
    });
    // Outer strokes extend beyond the group.
    refitGroupsFrom(next, parent.id, changed);
    next = next.withShapes(changed);
    ids.addAll(added);
  }
  return (page: next, ids: ids, notice: notice);
}

/// One path per stroke of [shape], the bottom one first. `null` if one has too
/// many dashes.
List<Shape>? _pathsOf(Shape shape, Shape parent, String Function() newId) {
  final result = <Shape>[];
  final entries = _visibleStrokes(shape);
  for (final (index, (json, stroke)) in entries.indexed) {
    final local = strokeAreaOf(shape, stroke);
    if (local == null) return null;
    if (local.isEmpty) continue;
    final path = local.map(shape.matrix.apply);
    final created = shapeFromPath(id: newId(), path: path, parent: parent);
    if (created == null) continue;
    result.add(
      created
          .patched({
            'name': '${shape.name} (stroke)',
            'frameId': frameIdUnder(parent),
            'fills': [_fillOf(json, shape.selrect, local.bounds)],
            'strokes': <Json>[],
            // Rotation and flipping stay, otherwise a gradient would tilt.
            for (final key in const [
              'rotation',
              'transform',
              'transformInverse',
              'flipX',
              'flipY',
              'opacity',
              'blendMode',
              'blur',
              'constraintsH',
              'constraintsV',
            ])
              key: ?shape.json[key],
            // Without a fill, the shadow came from the stroke alone.
            if (!shape.isContainer && !_hasFill(shape) && entries.length == 1)
              'shadow': ?shape.json['shadow'],
            // The token belongs to the top stroke.
            if (index == 0)
              if (asJson(shape.json['appliedTokens'])?['strokeColor']
                  case final token?)
                'appliedTokens': {'fill': token},
          })
          .withPath(path),
    );
  }
  return result.reversed.toList();
}

bool _hasFill(Shape shape) => shape.type == ShapeType.text
    ? shape.text.paragraphs.any((p) => p.spans.any((s) => s.fills.isNotEmpty))
    : shape.fills.isNotEmpty;

/// Visible strokes with their attributes, the top one first.
List<(Json, StrokeSpec)> _visibleStrokes(Shape shape) => [
  for (final json in asJsonList(shape.json['strokes']))
    if (StrokeSpec.parse(json, allowSides: shape.hasStrokeSides)
        case final stroke?)
      (json, stroke),
];

/// Color, gradient or image of a stroke as a fill, `stroke->fill` in Penpot. A
/// gradient stays in its place, although the area is larger or smaller than the
/// shape.
Json _fillOf(Json stroke, Rect from, Rect to) {
  final gradient = asJson(stroke['strokeColorGradient']);
  return {
    'fillColor': ?stroke['strokeColor'],
    'fillOpacity': stroke['strokeOpacity'] ?? 1,
    if (gradient != null) 'fillColorGradient': _moved(gradient, from, to),
    'fillImage': ?stroke['strokeImage'],
    'fillColorRefId': ?stroke['strokeColorRefId'],
    'fillColorRefFile': ?stroke['strokeColorRefFile'],
  };
}

Json _moved(Json gradient, Rect from, Rect to) {
  final spec = GradientSpec.parse(gradient, 1);
  if (spec == null) return gradient;
  final back = Matrix2D.unit(to).inverted();
  final Offset start;
  final Offset end;
  var width = spec.width;
  if (spec.radial) {
    final shape = back.multiply(radialMatrix(spec, from));
    start = shape.apply(Offset.zero);
    end = start + shape.ellipse.axis;
    width = shape.ellipse.width;
  } else {
    (start, end) = back
        .multiply(Matrix2D.unit(from))
        .gradientLine(spec.start, spec.end);
  }
  return {
    ...gradient,
    'startX': start.dx,
    'startY': start.dy,
    'endX': end.dx,
    'endY': end.dy,
    if (gradient['width'] != null) 'width': width,
  };
}
