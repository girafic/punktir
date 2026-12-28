import '../format/json_utils.dart';
import '../geometry/combine.dart';
import '../l10n/l10n.dart';
import '../model/document.dart';
import '../model/shape.dart';
import 'grid_cells.dart';
import 'outline.dart';
import 'shape_factory.dart';
import 'structure.dart';
import 'text_edit.dart';
import 'text_outline.dart';

/// Boolean shapes: create, convert and recalculate after changes.

/// Recalculates boolean shapes whose children have changed, from the inside
/// out. Groups above follow.
///
/// A shape that has only moved as a whole keeps its path.
PenpotPage refreshBools(PenpotPage before, PenpotPage after) {
  if (identical(before, after)) return after;
  final candidates = <String>{};
  for (final shape in after.changedSince(before)) {
    if (shape.type == ShapeType.boolean) candidates.add(shape.id);
    if (after.movedAlong(shape, before)) continue;
    for (final ancestor in after.ancestorsOf(shape.id)) {
      if (ancestor.type == ShapeType.boolean) candidates.add(ancestor.id);
    }
  }
  final stale = <String>{};
  for (final id in candidates) {
    if (!_isStale(before, after, id)) continue;
    stale.add(id);
    for (final ancestor in after.ancestorsOf(id)) {
      if (ancestor.type == ShapeType.boolean) stale.add(ancestor.id);
    }
  }
  if (stale.isEmpty) return after;

  final depth = {for (final id in stale) id: after.ancestorsOf(id).length};
  final changed = <String, Shape>{};
  Shape? at(String id) => changed[id] ?? after[id];
  for (final id in stale.toList()..sort((a, b) => depth[b]! - depth[a]!)) {
    final shape = at(id)!;
    changed[id] = shape.withPath(boolPathOf(shape, at));
    refitGroupsFrom(after, shape.parentId, changed);
  }
  return after.withShapes(changed);
}

bool _isStale(PenpotPage before, PenpotPage after, String id) {
  final shape = after[id]!;
  if (shape.json['content'] == null && shape.json['boolContent'] == null) {
    return true;
  }
  final old = before[id];
  // A copy brings its path along.
  if (old == null) return false;
  // Without the font file, the path calculated by Penpot stays.
  return _looksDifferent(before, after, old, shape) &&
      !_lettersMissing(after, id);
}

bool _looksDifferent(
  PenpotPage before,
  PenpotPage after,
  Shape old,
  Shape shape,
) {
  if (old.json['boolType'] != shape.json['boolType']) return true;
  final dx = shape.points.first.dx - old.points.first.dx;
  final dy = shape.points.first.dy - old.points.first.dy;
  for (final inner in after.subtreeOf(shape.id)) {
    if (inner.id == shape.id && old.type != ShapeType.boolean) return true;
    final previous = before[inner.id];
    if (previous == null || _outlineDiffers(previous, inner, dx, dy)) {
      return true;
    }
  }
  return false;
}

/// Whether [id] contains a text whose characters cannot be outlined.
bool _lettersMissing(PenpotPage page, String id) => page
    .subtreeOf(id)
    .any((s) => s.type == ShapeType.text && textOutlineBlocker(s) != null);

/// Attributes that determine the outline, besides the position.
const List<String> _outlineKeys = [
  'type',
  'shapes',
  'hidden',
  'r1',
  'r2',
  'r3',
  'r4',
  'rx',
  'ry',
  'svgAttrs',
];

bool _outlineDiffers(Shape a, Shape b, double dx, double dy) {
  if (b.movedSince(a) case final way?) {
    return (way.dx - dx).abs() > 1e-6 || (way.dy - dy).abs() > 1e-6;
  }
  if (_outlineKeys.any((key) => !sameJson(a.json[key], b.json[key]))) {
    return true;
  }
  for (var i = 0; i < 4; i++) {
    if ((b.points[i].dx - a.points[i].dx - dx).abs() > 1e-6 ||
        (b.points[i].dy - a.points[i].dy - dy).abs() > 1e-6) {
      return true;
    }
  }
  if (b.type == ShapeType.text) {
    return !sameJson(a.json['content'], b.json['content']);
  }
  final p = a.pathData;
  final q = b.pathData;
  if (p == null ||
      q == null ||
      sameJson(a.json['content'], b.json['content'])) {
    return false;
  }
  if (p.segments.length != q.segments.length) return true;
  for (final (i, s) in p.segments.indexed) {
    final t = q.segments[i];
    if (s.type != t.type) return true;
    if (s.type.name == 'close') continue;
    if ((t.x - s.x - dx).abs() > 1e-6 ||
        (t.y - s.y - dy).abs() > 1e-6 ||
        (t.c1x - s.c1x - dx).abs() > 1e-6 ||
        (t.c1y - s.c1y - dy).abs() > 1e-6 ||
        (t.c2x - s.c2x - dx).abs() > 1e-6 ||
        (t.c2y - s.c2y - dy).abs() > 1e-6) {
      return true;
    }
  }
  return false;
}

/// What does not fit into a boolean shape, otherwise `null`. Boards have no
/// outline that could be combined, text only with its font file.
String? outlineBlocker(PenpotPage page, Shape shape) {
  for (final inner in page.subtreeOf(shape.id)) {
    if (inner.type == ShapeType.frame) return tr('contains a board');
    if (inner.type == ShapeType.text) {
      if (textOutlineBlocker(inner) case final reason?) return reason;
    }
  }
  return null;
}

/// Properties that a boolean shape takes from one of its children.
const List<String> _groupStyle = ['shadow', 'blur', 'backgroundBlur'];
const List<String> _style = [..._groupStyle, 'fills', 'strokes'];

/// For a difference the bottom element provides the appearance, otherwise the
/// top one.
Json _styleFrom(Shape head) => {
  for (final key in _style)
    if (head.json[key] != null) key: head.json[key],
  // An SVG without a fill is black.
  if (head.rawFills.isEmpty && head.json['svgAttrs'] != null)
    'fills': [
      {'fillColor': '#000000', 'fillOpacity': 1},
    ],
};

Shape _headOf(List<Shape> shapes, BoolKind kind) =>
    kind == BoolKind.difference ? shapes.first : shapes.last;

/// Parent of the shape that [ids] would become.
Shape? combineParent(PenpotPage page, Set<String> ids, BoolKind kind) {
  final shapes = inPaintOrder(page, ids);
  return shapes.isEmpty ? null : page[_headOf(shapes, kind).parentId];
}

/// Combines [ids] into a boolean shape with the ID [boolId], like `create-bool`
/// in Penpot. [refreshBools] calculates the path.
PenpotPage combineShapes(
  PenpotPage page,
  Set<String> ids,
  BoolKind kind, {
  required String boolId,
}) {
  final shapes = inPaintOrder(page, ids);
  final head = _headOf(shapes, kind);
  final parent = page[head.parentId]!;
  final at = parent.children.indexOf(head.id) + 1;
  final created = createGroup(
    id: boolId,
    name: kind.layerName,
    rect: Shape.boundsOf([for (final shape in shapes) ...shape.points]),
    parent: parent,
  ).patched({'type': 'bool', 'boolType': kind.name, ..._styleFrom(head)});
  final prepared = page.withShapes({
    boolId: created,
    parent.id: editGrid(
      parent.patched({
        'shapes': [
          ...parent.children.take(at),
          boolId,
          ...parent.children.skip(at),
        ],
      }),
      (plan) => plan.replace(ids, boolId),
    ),
  });
  return relocateShapes(prepared, ids, boolId, index: 0);
}

/// Turns the group [id] into a boolean shape.
PenpotPage groupToBool(PenpotPage page, String id, BoolKind kind) {
  final group = page[id]!;
  final shapes = [for (final child in group.children) ?page[child]];
  return page.withShapes({
    id: group.patched(
      {
        'type': 'bool',
        'boolType': kind.name,
        ..._styleFrom(_headOf(shapes, kind)),
      },
      remove: const ['maskedGroup', 'content'],
    ),
  });
}

/// Turns the boolean shape [id] into a group.
PenpotPage boolToGroup(PenpotPage page, String id) {
  final changed = {
    id: page[id]!.patched(
      {'type': 'group'},
      remove: const ['boolType', 'content', 'boolContent', ..._groupStyle],
    ),
  };
  refitGroupsFrom(page, id, changed);
  return page.withShapes(changed);
}

/// Turns [id] into a single path that absorbs its children. Corresponds to
/// `convert-selected-to-path` in Penpot. `null` if there is nothing to outline.
PenpotPage? flattenShape(PenpotPage page, String id) {
  final shape = page[id]!;
  if (_lettersMissing(page, id)) return null;
  final path = outlineOf(shape, (inner) => page[inner]);
  if (path.isEmpty) return null;
  final image = asJson(shape.json['metadata']);
  final Shape flat;
  if (shape.type == ShapeType.path) {
    // The content is already in page coordinates, so only the rotation goes.
    flat = shape.patched(
      {
        'rotation': 0,
        'transform': {
          'a': 1.0,
          'b': 0.0,
          'c': 0.0,
          'd': 1.0,
          'e': 0.0,
          'f': 0.0,
        },
        'transformInverse': {
          'a': 1.0,
          'b': 0.0,
          'c': 0.0,
          'd': 1.0,
          'e': 0.0,
          'f': 0.0,
        },
        'flipX': null,
        'flipY': null,
      },
      remove: const ['points'],
      touch: 'geometry-group',
    );
  } else {
    final top = shape.children.isEmpty ? null : page[shape.children.last];
    flat = shape.patched(
      {
        'type': 'path',
        if (shape.type == ShapeType.group && top != null) ..._styleFrom(top),
        if (shape.type == ShapeType.image && image != null)
          'fills': [
            {'fillImage': image, 'fillOpacity': 1},
            ...shape.rawFills,
          ],
        // A path has a single appearance, in Penpot that of the first span.
        if (shape.type == ShapeType.text)
          'fills': firstTextFills(asJson(shape.json['content'])),
      },
      remove: const [
        'x', 'y', 'width', 'height', 'rx', 'ry', 'r1', 'r2', 'r3', 'r4', //
        'metadata', 'shapes', 'boolType', 'boolContent', 'maskedGroup',
        'growType', 'positionData',
      ],
    );
  }
  final changed = {id: flat.withPath(path)};
  final doomed = {
    for (final inner in page.subtreeOf(id))
      if (inner.id != id) inner.id,
  };
  refitGroupsFrom(page, shape.parentId, changed);
  return doomed.isEmpty
      ? page.withShapes(changed)
      : removeShapes(page, doomed, changed: changed);
}
