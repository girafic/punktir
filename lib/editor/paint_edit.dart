import 'dart:math' as math;
import 'dart:ui';

import '../format/json_utils.dart';
import '../l10n/l10n.dart';
import '../model/paint_source.dart';
import '../model/shape.dart';
import 'shape_factory.dart';
import 'text_edit.dart';

/// Fills, strokes and shadows of a shape. The first entry of the list is on
/// top.
enum PaintKind {
  fill('fills', 'fill', 'fill-group', 'Fill'),
  stroke('strokes', 'stroke', 'stroke-group', 'Stroke'),
  shadow('shadow', '', 'shadow-group', 'Shadow');

  const PaintKind(this.listKey, this.prefix, this.touch, this._label);

  /// Key of the list in the shape.
  final String listKey;

  /// Start of the color keys, for example `fillColor`. For shadows, the color
  /// is in an object of its own.
  final String prefix;
  final String touch;
  final String _label;
  String get label => tr(_label);

  /// Penpot's renderer does not accept more (`MAX-FILLS`).
  int? get limit => this == PaintKind.fill ? 8 : null;

  Json initial() => switch (this) {
    PaintKind.fill => {'fillColor': '#B1B2B5', 'fillOpacity': 1},
    // `default-stroke` from Penpot.
    PaintKind.stroke => {
      'strokeAlignment': 'inner',
      'strokeStyle': 'solid',
      'strokeColor': '#000000',
      'strokeOpacity': 1,
      'strokeWidth': 1,
    },
    // `create-shadow` from Penpot.
    PaintKind.shadow => {
      'id': newId(),
      'style': 'drop-shadow',
      'color': {'color': '#000000', 'opacity': 0.2},
      'offsetX': 4,
      'offsetY': 4,
      'blur': 4,
      'spread': 0,
      'hidden': false,
    },
  };

  /// Groups have neither fill nor stroke.
  bool appliesTo(Shape shape) => switch (shape.type) {
    ShapeType.svgRaw => false,
    ShapeType.group => this == PaintKind.shadow,
    _ => true,
  };

  /// Entries of [shape]. Text has its fills on the text spans, different ones
  /// count as none here, see [isMixed].
  List<Json> of(Shape shape) => switch (this) {
    PaintKind.fill when shape.type == ShapeType.text =>
      commonTextFills(asJson(shape.json['content'])) ?? const [],
    PaintKind.fill => shape.rawFills,
    PaintKind.stroke => shape.rawStrokes,
    PaintKind.shadow => shape.rawShadows,
  };
}

/// Whether a text is filled differently in different places.
bool isMixed(Shape shape, PaintKind kind) =>
    kind == PaintKind.fill &&
    shape.type == ShapeType.text &&
    commonTextFills(asJson(shape.json['content'])) == null;

Shape _with(Shape shape, PaintKind kind, List<Json> entries) {
  if (kind != PaintKind.fill || shape.type != ShapeType.text) {
    return shape.patched({kind.listKey: entries}, touch: kind.touch);
  }
  final content = asJson(shape.json['content']) ?? emptyTextContent;
  return withContent(shape, formatContent(content, {'fills': entries}));
}

/// Change to the list of fills, strokes or shadows. Returning the same list
/// means: nothing to do.
typedef PaintsEdit = List<Json> Function(List<Json> entries);

Shape editPaints(Shape shape, PaintKind kind, PaintsEdit edit) {
  final entries = kind.of(shape);
  final next = edit(entries);
  return identical(next, entries) ? shape : _with(shape, kind, next);
}

/// Puts a new fill or stroke above the existing ones.
PaintsEdit addingPaint(PaintKind kind) => (entries) {
  final limit = kind.limit;
  return limit != null && entries.length >= limit
      ? entries
      : [kind.initial(), ...entries];
};

PaintsEdit removingPaint(int index) =>
    (entries) => index >= entries.length
    ? entries
    : [
        for (final (i, entry) in entries.indexed)
          if (i != index) entry,
      ];

/// Moves the entry [from] to position [to] of the new order.
PaintsEdit movingPaint(int from, int to) => (entries) {
  if (from == to || from >= entries.length || to >= entries.length) {
    return entries;
  }
  final next = [...entries];
  next.insert(to, next.removeAt(from));
  return next;
};

PaintsEdit patchingPaint(int index, Json Function(Json entry) update) =>
    (entries) => index >= entries.length
    ? entries
    : [
        for (final (i, entry) in entries.indexed)
          i == index ? update(entry) : entry,
      ];

Shape addPaint(Shape shape, PaintKind kind) =>
    editPaints(shape, kind, addingPaint(kind));

Shape removePaint(Shape shape, PaintKind kind, int index) =>
    editPaints(shape, kind, removingPaint(index));

Shape movePaint(Shape shape, PaintKind kind, int from, int to) =>
    editPaints(shape, kind, movingPaint(from, to));

Shape patchPaint(
  Shape shape,
  PaintKind kind,
  int index,
  Json Function(Json entry) update,
) => editPaints(shape, kind, patchingPaint(index, update));

Shape clearPaints(Shape shape, PaintKind kind) =>
    kind.of(shape).isEmpty && !isMixed(shape, kind)
    ? shape
    : _with(shape, kind, const []);

/// Sets attributes of an entry, `null` removes one.
Json withPaintAttrs(Json entry, Json attrs) {
  final next = {...entry, ...attrs};
  attrs.forEach((key, value) {
    if (value == null) next.remove(key);
  });
  return next;
}

/// Sets the width. If the stroke has its own values per side, it applies to all
/// of them.
Json withStrokeWidth(Json stroke, double width) => {
  ...stroke,
  'strokeWidth': width,
  for (final side in StrokeSpec.sideKeys)
    if (stroke.containsKey(side)) side: width,
};

/// Width of a single side, [side] from [StrokeSpec.sideKeys]. The others keep
/// what applied to all. `strokeWidth` follows the top side, for whoever does
/// not know the sides.
Json withStrokeSide(Json stroke, String side, double width) {
  final base = doubleOr(stroke['strokeWidth'], 0);
  final sides = {
    for (final key in StrokeSpec.sideKeys)
      key: key == side ? width : doubleOr(stroke[key], base),
  };
  return {...stroke, ...sides, 'strokeWidth': sides[StrokeSpec.sideKeys.first]};
}

/// Replace the color of a fill or stroke. Gradient, image and the reference to
/// the color library go, as in Penpot.
Json withColor(Json source, String prefix, {String? color, double? opacity}) {
  final next = {...source};
  if (color != null) {
    for (final suffix in const [
      'ColorGradient',
      'Image',
      'ColorRefId',
      'ColorRefFile',
    ]) {
      next.remove('$prefix$suffix');
    }
    next['${prefix}Color'] = color;
    next.putIfAbsent('${prefix}Opacity', () => 1);
  }
  if (opacity != null) next['${prefix}Opacity'] = opacity;
  return next;
}

/// Replace the color of a shadow. A reference to the color library goes.
Json withShadowColor(Json shadow, {String? color, double? opacity}) {
  final old = asJson(shadow['color']) ?? const {};
  return {
    ...shadow,
    'color': {
      if (color == null) ...old,
      'color': color ?? old['color'] ?? '#000000',
      'opacity': opacity ?? doubleOr(old['opacity'], 1),
    },
  };
}

/// What a blur affects. A shape can have one of each.
enum BlurKind {
  layer('blur', 'layer-blur', 'Layer'),
  background('backgroundBlur', 'background-blur', 'Background');

  const BlurKind(this.key, this.type, this._label);

  /// Key on the shape.
  final String key;
  final String type;
  final String _label;
  String get label => tr(_label);

  Json? of(Shape shape) => asJson(_blurInPlace(shape).json[key]);
}

/// Older files keep the background blur in the place of the other one. Penpot
/// cleans this up on import, here it happens before a change.
Shape _blurInPlace(Shape shape) {
  final blur = asJson(shape.json['blur']);
  if (blur?['type'] != BlurKind.background.type) return shape;
  return shape.patched(
    {if (shape.json['backgroundBlur'] == null) 'backgroundBlur': blur},
    remove: const ['blur'],
  );
}

/// Sets or changes a blur. Without values it is removed.
Shape withBlur(
  Shape shape, {
  BlurKind kind = BlurKind.layer,
  double? value,
  bool? hidden,
}) {
  final place = _blurInPlace(shape);
  if (value == null && hidden == null) {
    return place.patched(const {}, remove: [kind.key], touch: 'blur-group');
  }
  final old = kind.of(shape);
  return place.patched({
    kind.key: {
      'id': old?['id'] ?? newId(),
      'type': kind.type,
      'value': value ?? old?['value'] ?? 4,
      'hidden': hidden ?? old?['hidden'] ?? false,
    },
  }, touch: 'blur-group');
}

/// Turns the blur [from] into the other kind, if that one is still free.
Shape withBlurKind(Shape shape, BlurKind from, BlurKind to) {
  final blur = from.of(shape);
  if (from == to || blur == null || to.of(shape) != null) return shape;
  return _blurInPlace(shape).patched(
    {
      to.key: {...blur, 'type': to.type},
    },
    remove: [from.key],
    touch: 'blur-group',
  );
}

// --- Gradients --------------------------------------------------------------

Json? gradientOf(Json entry, String prefix) =>
    asJson(entry['${prefix}ColorGradient']);

Json _withGradient(Json entry, String prefix, Json gradient) {
  final next = {...entry, '${prefix}ColorGradient': gradient};
  for (final suffix in const ['Color', 'Image', 'ColorRefId', 'ColorRefFile']) {
    next.remove('$prefix$suffix');
  }
  return next;
}

/// Turns an entry into a gradient of the kind [type] (`linear`, `radial`), or
/// with `null` back into a color.
Json withGradientType(Json entry, String prefix, String? type) {
  final gradient = gradientOf(entry, prefix);
  if (type == null) {
    if (gradient == null && entry['${prefix}Color'] != null) return entry;
    final first = gradient == null ? null : gradientStops(gradient).firstOrNull;
    return withColor(
      entry,
      prefix,
      color: first?['color'] as String? ?? '#000000',
      opacity:
          doubleOr(first?['opacity'], 1) *
          doubleOr(entry['${prefix}Opacity'], 1),
    );
  }
  if (gradient != null) {
    return _withGradient(entry, prefix, {
      ...gradient,
      'type': type,
      ..._placement(type),
    });
  }
  // As in Penpot: from the current color to transparent.
  final color = entry['${prefix}Color'] as String? ?? '#000000';
  return _withGradient(entry, prefix, {
    'type': type,
    ..._placement(type),
    'width': 1,
    'stops': [
      {'color': color, 'opacity': 1, 'offset': 0},
      {'color': color, 'opacity': 0, 'offset': 1},
    ],
  });
}

/// From top to bottom, for radial gradients from the center to the edge.
Json _placement(String type) => {
  'startX': 0.5,
  'startY': type == 'radial' ? 0.5 : 0,
  'endX': 0.5,
  'endY': 1,
};

/// Stops of a gradient, sorted by their position.
List<Json> gradientStops(Json gradient) => [
  ...asJsonList(gradient['stops']),
]..sort((a, b) => doubleOr(a['offset'], 0).compareTo(doubleOr(b['offset'], 0)));

Json withGradientAttrs(Json entry, String prefix, Json attrs) {
  final gradient = gradientOf(entry, prefix);
  return gradient == null
      ? entry
      : _withGradient(entry, prefix, {...gradient, ...attrs});
}

/// Replaces the stops with the result of [edit]. At least two remain.
Json withGradientStops(
  Json entry,
  String prefix,
  List<Json> Function(List<Json> stops) edit,
) {
  final gradient = gradientOf(entry, prefix);
  if (gradient == null) return entry;
  final stops = edit(gradientStops(gradient));
  if (stops.length < 2) return entry;
  return withGradientAttrs(entry, prefix, {'stops': stops});
}

/// New stop at [offset], in the color the gradient already has there.
List<Json> withStopAt(List<Json> stops, double offset) {
  double at(Json stop) => doubleOr(stop['offset'], 0);
  final after = stops.indexWhere((stop) => at(stop) > offset);
  final index = after < 0 ? stops.length : after;
  final a = stops[index == 0 ? 0 : index - 1];
  final b = stops[index == stops.length ? index - 1 : index];
  final span = at(b) - at(a);
  final part = span <= 0 ? 0.0 : (offset - at(a)) / span;
  final from = parseHexColor(a['color']) ?? const Color(0xFF000000);
  final to = parseHexColor(b['color']) ?? from;
  final fade = doubleOr(b['opacity'], 1) - doubleOr(a['opacity'], 1);
  return [
    ...stops.take(index),
    {
      'color': hexOf(Color.lerp(from, to, part)!),
      'opacity': doubleOr(a['opacity'], 1) + fade * part,
      'offset': offset,
    },
    ...stops.skip(index),
  ];
}

/// Moves stop [index] to [offset] and tells which one it is then.
(List<Json>, int) withMovedStop(List<Json> stops, int index, double offset) {
  final moved = {...stops[index], 'offset': offset};
  final rest = [...stops]..removeAt(index);
  var to = 0;
  for (final (i, stop) in rest.indexed) {
    final at = doubleOr(stop['offset'], 0);
    // At the same position the order stays.
    if (at < offset || (at == offset && i < index)) to = i + 1;
  }
  return (rest..insert(to, moved), to);
}

/// Reorders the colors. The stops themselves stay where they are.
List<Json> withReorderedStops(List<Json> stops, int from, int to) {
  final colors = [...stops];
  colors.insert(to, colors.removeAt(from));
  return [
    for (final (index, stop) in colors.indexed)
      {...stop, 'offset': stops[index]['offset']},
  ];
}

/// Gradient rotated by 90 degrees around the center of the area.
Json rotatedGradient(Json gradient) {
  double of(String key, double fallback) => doubleOr(gradient[key], fallback);
  return {
    'startX': 1 - of('startY', 0),
    'startY': of('startX', 0.5),
    'endX': 1 - of('endY', 1),
    'endY': of('endX', 0.5),
  };
}

/// New stop in the middle of the largest gap, in the color in between.
List<Json> withAddedStop(List<Json> stops) {
  double at(int i) => doubleOr(stops[i]['offset'], 0);
  var gap = 0;
  for (var i = 1; i < stops.length - 1; i++) {
    if (at(i + 1) - at(i) > at(gap + 1) - at(gap)) gap = i;
  }
  final a = stops[gap];
  final b = stops[gap + 1];
  final from = parseHexColor(a['color']) ?? const Color(0xFF000000);
  final to = parseHexColor(b['color']) ?? from;
  return [
    ...stops.take(gap + 1),
    {
      'color': hexOf(Color.lerp(from, to, 0.5)!),
      'opacity': (doubleOr(a['opacity'], 1) + doubleOr(b['opacity'], 1)) / 2,
      'offset': (at(gap) + at(gap + 1)) / 2,
    },
    ...stops.skip(gap + 1),
  ];
}

/// Swaps start and end.
List<Json> reversedStops(List<Json> stops) => [
  for (final stop in stops.reversed)
    {...stop, 'offset': 1 - doubleOr(stop['offset'], 0)},
];

/// Position of a linear gradient at the angle [degrees], from corner to corner
/// of the area as with `linear-gradient` in CSS. 0 points to the right, 90
/// down.
Json gradientAt(double degrees, Size size) {
  final angle = degrees * math.pi / 180;
  final direction = Offset(math.cos(angle), math.sin(angle));
  final reach =
      (direction.dx.abs() * size.width + direction.dy.abs() * size.height) / 2;
  double round(double value) => (value * 10000).roundToDouble() / 10000;
  final x = direction.dx * reach / math.max(size.width, 0.01);
  final y = direction.dy * reach / math.max(size.height, 0.01);
  return {
    'startX': round(0.5 - x),
    'startY': round(0.5 - y),
    'endX': round(0.5 + x),
    'endY': round(0.5 + y),
  };
}

/// Entries that all [shapes] have in common, `null` if they differ. Their IDs
/// do not count.
List<Json>? sharedPaints(Iterable<Shape> shapes, PaintKind kind) {
  List<Json>? result;
  for (final shape in shapes) {
    if (isMixed(shape, kind)) return null;
    final entries = kind.of(shape);
    if (result == null) {
      result = entries;
    } else if (!sameJson(_withoutIds(result), _withoutIds(entries))) {
      return null;
    }
  }
  return result ?? const [];
}

List<Json> _withoutIds(List<Json> entries) => [
  for (final entry in entries)
    {
      for (final MapEntry(:key, :value) in entry.entries)
        if (key != 'id') key: value,
    },
];
