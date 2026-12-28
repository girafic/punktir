import 'dart:ui';

import '../editor/grid_cells.dart';
import '../editor/reflow.dart';
import '../editor/text_edit.dart';
import '../format/json_utils.dart';
import '../model/document.dart';
import '../model/interaction.dart';
import '../model/paint_source.dart';
import '../model/path_data.dart';
import '../model/shape.dart';
import 'prototype_json.dart';

/// Shapes in the notation the tools accept too: short names, position relative
/// to the board a shape is in.

/// Nearest board around [shape], otherwise the page itself.
Shape boardAround(PenpotPage page, Shape shape) {
  for (final ancestor in page.ancestorsOf(shape.id)) {
    if (ancestor.type == ShapeType.frame) return ancestor;
  }
  return page.root;
}

/// Top left corner of [shape] in the axes of its board.
({double x, double y}) placeOf(PenpotPage page, Shape shape) {
  final board = boardAround(page, shape);
  if (board.isRoot) return (x: shape.bounds.left, y: shape.bounds.top);
  final toLocal = boardAxes(board).inverted();
  final box = Shape.boundsOf(shape.points.map(toLocal.apply));
  return (x: box.left, y: box.top);
}

num _rounded(double value) {
  final rounded = (value * 100).roundToDouble() / 100;
  return rounded == rounded.roundToDouble() ? rounded.round() : rounded;
}

String kindOf(Shape shape) => switch (shape.type) {
  ShapeType.frame => 'board',
  ShapeType.circle => 'ellipse',
  ShapeType.boolean => 'boolean',
  ShapeType.svgRaw => 'svg',
  _ => shape.type.name,
};

/// One line per shape, indented by depth. At most [limit] lines.
String describeTree(
  PenpotPage page,
  Shape root, {
  required int depth,
  int limit = 400,
}) {
  final lines = <String>[];
  var hidden = 0;
  void visit(Shape shape, int level) {
    if (lines.length >= limit) {
      hidden++;
      return;
    }
    lines.add('${'  ' * level}${_line(page, shape)}');
    if (level < depth) {
      // The top of the layer list first, the way it is visible too.
      for (final id in shape.children.reversed) {
        if (page[id] case final child?) visit(child, level + 1);
      }
    } else if (shape.children.isNotEmpty) {
      lines[lines.length - 1] += ' … ${shape.children.length} children';
    }
  }

  if (root.isRoot) {
    for (final id in root.children.reversed) {
      if (page[id] case final child?) visit(child, 0);
    }
  } else {
    visit(root, 0);
  }
  if (hidden > 0) lines.add('… more shapes, use root or a smaller depth');
  return lines.isEmpty ? '(empty)' : lines.join('\n');
}

String _line(PenpotPage page, Shape shape) {
  final place = placeOf(page, shape);
  final text = shape.type == ShapeType.text
      ? plainText(shape).replaceAll('\n', ' ⏎ ')
      : '';
  final layout = shape.isGrid
      ? ' grid'
      : shape.isFlex
      ? ' flex-${shape.json['layoutFlexDir'] ?? 'row'}'
      : '';
  return [
    '${kindOf(shape)} "${shape.name}" id=${shape.id}',
    'at ${_rounded(place.x)},${_rounded(place.y)} size '
        '${_rounded(shape.selrect.width)}x${_rounded(shape.selrect.height)}$layout',
    if (text.isNotEmpty)
      'text="${text.length > 60 ? '${text.substring(0, 60)}…' : text}"',
    if (shape.isMainComponent) 'main-component',
    if (!shape.isMainComponent && shape.isComponentRoot) 'component-instance',
    if (shape.hidden) 'hidden',
    if (shape.blocked) 'locked',
  ].join(' ');
}

/// All properties of a shape, defaults left out.
Json describeShape(PenpotPage page, Shape shape) {
  final json = shape.json;
  final place = placeOf(page, shape);
  final parent = page[shape.parentId];
  final radii = [for (final r in shape.radii) _rounded(r)];
  final sizing = {
    for (final (key, name) in const [
      ('layoutItemHSizing', 'width'),
      ('layoutItemVSizing', 'height'),
    ])
      if (json[key] case final String value when value != 'fix')
        name: value == 'auto' ? 'hug' : value,
  };
  return {
    'id': shape.id,
    'type': kindOf(shape),
    'name': shape.name,
    'parent': shape.parentId == kRootId ? null : shape.parentId,
    'x': _rounded(place.x),
    'y': _rounded(place.y),
    'width': _rounded(shape.selrect.width),
    'height': _rounded(shape.selrect.height),
    if (shape.rotation != 0) 'rotation': _rounded(shape.rotation),
    if (shape.hidden) 'hidden': true,
    if (shape.blocked) 'locked': true,
    if (shape.opacity != 1) 'opacity': shape.opacity,
    if (json['blendMode'] case final String mode when mode != 'normal')
      'blendMode': mode,
    if (radii.any((r) => r != 0))
      'radius': radii.every((r) => r == radii.first) ? radii.first : radii,
    if (shape.rawFills.isNotEmpty)
      'fills': [for (final fill in shape.rawFills) _paint(fill, 'fill')],
    if (shape.rawStrokes.isNotEmpty)
      'strokes': [
        for (final stroke in shape.rawStrokes)
          {
            ..._paint(stroke, 'stroke'),
            'width': switch (shape.hasStrokeSides
                ? StrokeSpec.sidesOf(stroke)
                : null) {
              [final top, final right, final bottom, final left] => {
                'top': _rounded(top),
                'right': _rounded(right),
                'bottom': _rounded(bottom),
                'left': _rounded(left),
              },
              _ => _rounded(doubleOr(stroke['strokeWidth'], 1)),
            },
            'align': stroke['strokeAlignment'] ?? 'center',
            if ((stroke['strokeStyle'] ?? 'solid') != 'solid')
              'style': stroke['strokeStyle'],
            if (stroke['strokeStyle'] == 'dashed') ...{
              'dash': ?asDouble(stroke['strokeDash']),
              'gap': ?asDouble(stroke['strokeGap']),
            },
          },
      ],
    if (shape.rawShadows.isNotEmpty)
      'shadows': [
        for (final shadow in shape.rawShadows)
          {
            if (shadow['style'] == 'inner-shadow') 'inner': true,
            'x': shadow['offsetX'],
            'y': shadow['offsetY'],
            'blur': shadow['blur'],
            'spread': shadow['spread'],
            'color': asJson(shadow['color'])?['color'],
            'opacity': asJson(shadow['color'])?['opacity'],
          },
      ],
    if (shape.layerBlur > 0) 'blur': shape.layerBlur,
    if (shape.backgroundBlur > 0) 'backgroundBlur': shape.backgroundBlur,
    if (shape.type == ShapeType.text) ..._text(shape),
    if (shape.type == ShapeType.frame && !shape.clipsContent) 'clip': false,
    if (shape.hasLayout) 'layout': _layout(shape),
    if (sizing.isNotEmpty) 'sizing': sizing,
    if (parent != null && parent.hasLayout) ..._item(parent, shape),
    if (shape.type == ShapeType.boolean)
      'operation': json['boolType'] ?? 'union',
    if (shape.type == ShapeType.path) 'd': _pathOf(shape),
    if (json['componentId'] != null) 'componentId': json['componentId'],
    if (shape.isMainComponent) 'mainComponent': true,
    if (shape.isVariantContainer) 'variantSet': true,
    'variant': ?json['variantName'],
    if (asJson(json['appliedTokens']) case final tokens? when tokens.isNotEmpty)
      'tokens': tokens,
    if (Interaction.of(shape) case final links when links.isNotEmpty)
      'interactions': [for (final link in links) describeLink(link)],
    if (shape.type == ShapeType.frame)
      'flow': ?flowsOf(
        page,
      ).where((flow) => flow.board == shape.id).firstOrNull?.name,
    if (shape.children.isNotEmpty) 'children': shape.children.reversed.toList(),
  };
}

/// SVG path from the top left corner of the shape, the way `d` expects it.
String _pathOf(Shape shape) {
  final origin = shape.bounds.topLeft;
  final path = shape.pathData!.map((p) {
    final local = p - origin;
    return Offset(_rounded(local.dx).toDouble(), _rounded(local.dy).toDouble());
  });
  final d = '${PathData(path.segments, asString: true).toJson()}';
  return d.length <= 4000
      ? d
      : '${d.substring(0, 4000)}… (${path.segments.length} segments)';
}

Json _paint(Json entry, String prefix) {
  final gradient = asJson(entry['${prefix}ColorGradient']);
  final opacity = doubleOr(entry['${prefix}Opacity'], 1);
  return {
    'gradient': ?gradient,
    'image': ?entry['${prefix}Image'],
    if (entry['${prefix}Color'] case final String color) 'color': color,
    if (opacity != 1) 'opacity': opacity,
    'libraryColor': ?entry['${prefix}ColorRefId'],
  };
}

/// Name in the tool → attribute in the text tree.
const Map<String, String> textKeys = {
  'fontSize': 'fontSize',
  'fontFamily': 'fontFamily',
  'fontWeight': 'fontWeight',
  'lineHeight': 'lineHeight',
  'letterSpacing': 'letterSpacing',
  'textAlign': 'textAlign',
  'verticalAlign': 'verticalAlign',
  'textTransform': 'textTransform',
  'textDecoration': 'textDecoration',
  'list': 'listStyleType',
};

Json _text(Shape shape) {
  final common = commonTextAttrs([?asJson(shape.json['content'])]);
  final fills = asJsonList(common['fills']);
  return {
    'text': plainText(shape),
    for (final MapEntry(key: name, value: key) in textKeys.entries)
      if (common[key] case final value? when value != 'none') name: value,
    if (common['fontStyle'] == 'italic') 'italic': true,
    'typography': ?common['typographyRefId'],
    if (fills.isNotEmpty)
      'fills': [for (final fill in fills) _paint(fill, 'fill')],
    'grow': switch (shape.json['growType']) {
      'auto-width' => 'width',
      'auto-height' => 'height',
      _ => 'none',
    },
  };
}

Json _layout(Shape board) {
  final json = board.json;
  final gap = asJson(json['layoutGap']);
  final padding = asJson(json['layoutPadding']);
  final sides = [
    for (final side in const ['p1', 'p2', 'p3', 'p4'])
      doubleOr(padding?[side], 0),
  ];
  final cells = board.isGrid ? GridPlan(board) : null;
  return {
    'type': board.isGrid ? 'grid' : 'flex',
    if (board.isFlex) 'direction': json['layoutFlexDir'] ?? 'row',
    if (json['layoutWrapType'] == 'wrap' && board.isFlex) 'wrap': true,
    'rowGap': _rounded(doubleOr(gap?['rowGap'], 0)),
    'columnGap': _rounded(doubleOr(gap?['columnGap'], 0)),
    if (sides.any((side) => side != 0))
      'padding': [for (final side in sides) _rounded(side)],
    'align': json['layoutAlignItems'] ?? 'start',
    if (board.isGrid) 'justifyItems': json['layoutJustifyItems'] ?? 'start',
    'justify': json['layoutJustifyContent'] ?? 'start',
    if (cells != null) ...{
      'columns': [for (final track in cells.columns) _track(track)],
      'rows': [for (final track in cells.rows) _track(track)],
    },
  };
}

/// As in CSS: `1fr`, `auto`, `120px`, `25%`.
String _track(Json track) {
  final value = _rounded(doubleOr(track['value'], 1));
  return switch (track['type']) {
    'auto' => 'auto',
    'fixed' => '${value}px',
    'percent' => '$value%',
    _ => '${value}fr',
  };
}

Json _item(Shape parent, Shape shape) {
  final json = shape.json;
  final margin = asJson(json['layoutItemMargin']);
  final sides = [
    for (final side in const ['m1', 'm2', 'm3', 'm4'])
      doubleOr(margin?[side], 0),
  ];
  final cell = parent.isGrid ? GridPlan(parent).cellOf(shape.id) : null;
  return {
    if (shape.isAbsolute) 'absolute': true,
    if (sides.any((side) => side != 0))
      'margin': [for (final side in sides) _rounded(side)],
    'alignSelf': ?json['layoutItemAlignSelf'],
    for (final (key, name) in const [
      ('layoutItemMinW', 'minWidth'),
      ('layoutItemMaxW', 'maxWidth'),
      ('layoutItemMinH', 'minHeight'),
      ('layoutItemMaxH', 'maxHeight'),
    ])
      name: ?json[key],
    if (cell != null)
      'cell': {
        'row': cell.row,
        'column': cell.column,
        if (cell.rowSpan > 1) 'rowSpan': cell.rowSpan,
        if (cell.columnSpan > 1) 'columnSpan': cell.columnSpan,
      },
  };
}
