import 'dart:math';
import 'dart:ui';

import '../format/json_utils.dart';
import '../l10n/l10n.dart';
import '../model/document.dart';
import '../model/matrix2d.dart';
import '../model/path_data.dart';
import '../model/shape.dart';
import '../model/svg_path.dart';
import 'node_path.dart';

enum EditorTool {
  select('move', 'Select', 'V'),
  board('board', 'Board', 'B'),
  rect('rectangle', 'Rectangle', 'R'),
  ellipse('ellipse', 'Ellipse', 'E'),
  line('easing-linear', 'Line', 'L'),
  arrow('stroke-arrow', 'Arrow', '⇧L'),
  text('text', 'Text', 'T'),
  path('path', 'Path', 'P'),
  curve('curve', 'Curve', '⇧C'),
  comment('comments', 'Comments', 'C');

  const EditorTool(this.icon, this._label, this.key);

  final String icon;
  final String _label;
  String get label => tr(_label);
  final String key;

  /// Tools that draw a path from two points.
  bool get isLine => this == line || this == arrow;
}

final Random _random = Random.secure();

/// UUID v4. Penpot creates its own variants, but reads every valid one.
String newId() {
  final bytes = List<int>.generate(16, (_) => _random.nextInt(256));
  bytes[6] = (bytes[6] & 0x0F) | 0x40;
  bytes[8] = (bytes[8] & 0x3F) | 0x80;
  final hex = [
    for (final b in bytes) b.toRadixString(16).padLeft(2, '0'),
  ].join();
  return '${hex.substring(0, 8)}-${hex.substring(8, 12)}-${hex.substring(12, 16)}-'
      '${hex.substring(16, 20)}-${hex.substring(20)}';
}

/// Board that is drawn into at this position, otherwise the page root.
///
/// The structure of component copies and variant containers is left alone, the
/// next board above applies there.
///
/// [except] are shapes that are being dragged, they do not take themselves in.
/// With [intoVariants], variant sets are considered too.
Shape drawingParentAt(
  PenpotPage page,
  Offset point, {
  Set<String> except = const {},
  bool intoVariants = false,
}) {
  Shape deepest(Shape parent) {
    for (final id in page.paintOrderOf(parent).reversed) {
      final child = page[id];
      if (child == null ||
          child.hidden ||
          child.blocked ||
          !child.isContainer) {
        continue;
      }
      if (except.contains(id)) continue;
      if (child.type == ShapeType.frame) {
        if (child.selrect.contains(child.inverseMatrix.apply(point))) {
          return deepest(child);
        }
      } else if (child.type == ShapeType.group) {
        final found = deepest(child);
        if (!identical(found, child)) return found;
      }
    }
    return parent;
  }

  var shape = deepest(page.root);
  while (!shape.isRoot &&
      (shape.type != ShapeType.frame ||
          shape.isCopy ||
          (shape.isVariantContainer && !intoVariants))) {
    shape = page[shape.parentId] ?? page.root;
  }
  return shape;
}

/// New shape with the same defaults as `setup-shape` in Penpot.
Shape createShape({
  required String id,
  required EditorTool tool,
  required Rect rect,
  required Shape parent,
  bool autoWidth = false,
}) {
  final json = <String, dynamic>{
    'id': id,
    'x': rect.left,
    'y': rect.top,
    'width': rect.width,
    'height': rect.height,
    'rotation': 0,
    'selrect': Shape.rectToJson(rect),
    'points': [
      for (final p in Shape.cornersOf(rect, Matrix2D.identity))
        Shape.pointToJson(p),
    ],
    'transform': Matrix2D.identity.toJson(),
    'transformInverse': Matrix2D.identity.toJson(),
    // Drawing always happens in boards or on the page itself.
    'parentId': parent.id,
    'frameId': parent.id,
    'flipX': null,
    'flipY': null,
    'proportion': 1.0,
    'proportionLock': false,
    'strokes': <Json>[],
  };
  const grey = {'fillColor': '#B1B2B5', 'fillOpacity': 1};
  const radii = {'r1': 0, 'r2': 0, 'r3': 0, 'r4': 0};
  switch (tool) {
    case EditorTool.select:
    case EditorTool.comment:
    // `shapeFromPath` builds paths on top of the rectangle.
    case EditorTool.line:
    case EditorTool.arrow:
    case EditorTool.path:
    case EditorTool.curve:
    case EditorTool.rect:
      json.addAll({
        'type': 'rect',
        'name': 'Rectangle',
        'fills': [grey],
        ...radii,
      });
    case EditorTool.ellipse:
      json.addAll({
        'type': 'circle',
        'name': tr('Ellipse'),
        'fills': [grey],
      });
    case EditorTool.board:
      json.addAll({
        'type': 'frame',
        'name': tr('Board'),
        'fills': [
          {'fillColor': '#FFFFFF', 'fillOpacity': 1},
        ],
        ...radii,
        'shapes': <String>[],
        'hideFillOnExport': false,
        if (!parent.isRoot) 'hideInViewer': true,
      });
    case EditorTool.text:
      json
        ..remove('proportion')
        ..remove('proportionLock')
        ..addAll({
          'type': 'text',
          'name': tr('Text'),
          'fills': <Json>[],
          'growType': autoWidth ? 'auto-width' : 'fixed',
          'content': emptyTextContent,
        });
  }
  return Shape(json);
}

/// Path from an SVG path whose origin is at [origin]. `null` if it contains no
/// line.
Shape? createPath({
  required String id,
  required String d,
  required Offset origin,
  required Shape parent,
}) => shapeFromPath(
  id: id,
  path: parseSvgPath(d).map((p) => p + origin),
  parent: parent,
);

/// Path shape around [path] in page coordinates.
Shape? shapeFromPath({
  required String id,
  required PathData path,
  required Shape parent,
}) {
  if (path.segments.length < 2) return null;
  final box = path.bounds;
  // Flat paths keep some extent, otherwise they could not be resized.
  final rect = box.topLeft & Size(max(box.width, 0.01), max(box.height, 0.01));
  final base = createShape(
    id: id,
    tool: EditorTool.rect,
    rect: rect,
    parent: parent,
  );
  return base.patched(
    {
      'type': 'path',
      'name': 'Path',
      'content': path.toJson(),
      'fills': <Json>[],
      'strokes': [
        {
          'strokeStyle': 'solid',
          'strokeAlignment': 'center',
          'strokeWidth': 1,
          'strokeColor': '#000000',
          'strokeOpacity': 1,
        },
      ],
    },
    remove: const ['r1', 'r2', 'r3', 'r4', 'x', 'y', 'width', 'height'],
  );
}

/// Straight line, with [arrow] an arrow head at the end.
Shape createLine({
  required String id,
  required Offset from,
  required Offset to,
  required Shape parent,
  bool arrow = false,
}) {
  final shape = shapeFromPath(
    id: id,
    path: NodePath([
      SubPath([PathNode(from), PathNode(to)]),
    ]).toPath(),
    parent: parent,
  )!;
  if (!arrow) return shape;
  return shape.patched({
    'strokes': [
      for (final stroke in shape.rawStrokes)
        {...stroke, 'strokeCapEnd': 'triangle-arrow'},
    ],
  });
}

/// Empty group in [parent]. Its size results from the children.
Shape createGroup({
  required String id,
  required String name,
  required Rect rect,
  required Shape parent,
}) => Shape({
  'id': id,
  'type': 'group',
  'name': name,
  'x': rect.left,
  'y': rect.top,
  'width': rect.width,
  'height': rect.height,
  'rotation': 0,
  'selrect': Shape.rectToJson(rect),
  'points': [
    for (final p in Shape.cornersOf(rect, Matrix2D.identity))
      Shape.pointToJson(p),
  ],
  'transform': Matrix2D.identity.toJson(),
  'transformInverse': Matrix2D.identity.toJson(),
  'parentId': parent.id,
  'frameId': frameIdUnder(parent),
  'flipX': null,
  'flipY': null,
  'fills': <Json>[],
  'strokes': <Json>[],
  'shapes': <String>[],
});

/// `frameId` for direct children of [parent].
String frameIdUnder(Shape parent) => parent.type == ShapeType.frame
    ? parent.id
    : parent.json['frameId'] as String? ?? kRootId;

/// `default-text-attrs` from Penpot.
const Json defaultTextAttrs = {
  'fontId': 'sourcesanspro',
  'fontFamily': 'sourcesanspro',
  'fontVariantId': 'regular',
  'fontSize': '14',
  'fontWeight': '400',
  'fontStyle': 'normal',
  'lineHeight': '1.2',
  'letterSpacing': '0',
  'textTransform': 'none',
  'textAlign': 'left',
  'textDecoration': 'none',
  'textDirection': 'ltr',
  'fills': [
    {'fillColor': '#000000', 'fillOpacity': 1},
  ],
};

/// Empty text tree in the default style.
const Json emptyTextContent = {
  'type': 'root',
  'verticalAlign': 'top',
  'children': [
    {
      'type': 'paragraph-set',
      'children': [
        {
          ...defaultTextAttrs,
          'type': 'paragraph',
          'children': [
            {...defaultTextAttrs, 'text': ''},
          ],
        },
      ],
    },
  ],
};
