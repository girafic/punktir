import '../format/json_utils.dart';
import '../model/document.dart';
import '../model/shape.dart';
import 'text_edit.dart';

/// All colors on shapes, no matter whether on fill, stroke, shadow, guide or
/// text, in one form: that of a fill (`fillColor`, `fillOpacity`,
/// `fillColorGradient`, `fillImage`, `fillColorRefId`, `fillColorRefFile`).

const List<String> _paintKeys = [
  'fillColor',
  'fillColorGradient',
  'fillImage',
  'fillOpacity',
  'fillColorRefId',
  'fillColorRefFile',
];
const List<String> _strokeKeys = [
  'strokeColor',
  'strokeColorGradient',
  'strokeImage',
  'strokeOpacity',
  'strokeColorRefId',
  'strokeColorRefFile',
];
const List<String> _shadowKeys = [
  'color',
  'gradient',
  'image',
  'opacity',
  'refId',
  'refFile',
];

/// On guides and in old files the reference has a different name.
const List<String> _guideKeys = [
  'color',
  'gradient',
  'image',
  'opacity',
  'id',
  'fileId',
];

/// Calls [edit] with every color of [shape] and puts in what comes back. The
/// same instance means: no change. `null` if nothing changes at all.
///
/// With [byHand], a component copy remembers the deviation. If the change comes
/// from the library, it is none. [visibleOnly] leaves out what does not appear
/// in the picture: guides, and colors of paragraphs that are covered by those
/// of their text.
Shape? mapColors(
  Shape shape,
  Json Function(Json paint) edit, {
  bool byHand = false,
  bool visibleOnly = false,
}) {
  var next = shape;
  var changed = false;

  Json through(Json entry, List<String> keys) {
    final paint = {
      for (final (i, key) in keys.indexed)
        if (entry[key] != null) _paintKeys[i]: entry[key],
    };
    if (!paint.keys.any(_paintKeys.take(3).contains)) return entry;
    final edited = edit(paint);
    if (identical(edited, paint)) return entry;
    changed = true;
    final rest = {...entry};
    keys.forEach(rest.remove);
    return {
      ...rest,
      for (final (i, key) in keys.indexed) key: ?edited[_paintKeys[i]],
    };
  }

  List<Json> all(Object? entries, List<String> keys) => [
    for (final entry in asJsonList(entries)) through(entry, keys),
  ];

  void visit(String key, String touch, Object? Function(Object? value) apply) {
    if (shape.json[key] == null) return;
    changed = false;
    final value = apply(shape.json[key]);
    if (changed) {
      next = next.patched({key: value}, touch: byHand ? touch : null);
    }
  }

  visit('fills', 'fill-group', (value) => all(value, _paintKeys));
  visit('strokes', 'stroke-group', (value) => all(value, _strokeKeys));
  visit(
    'shadow',
    'shadow-group',
    (value) => [
      for (final shadow in asJsonList(value))
        if (asJson(shadow['color']) case final color?)
          {
            ...shadow,
            'color': through(
              color,
              color['id'] == null ? _shadowKeys : _guideKeys,
            ),
          }
        else
          shadow,
    ],
  );
  if (!visibleOnly) {
    visit(
      'grids',
      'grids-group',
      (value) => [
        for (final grid in asJsonList(value))
          if (asJson(grid['params']) case final params?
              when asJson(params['color']) != null)
            {
              ...grid,
              'params': {
                ...params,
                'color': through(asJson(params['color'])!, _guideKeys),
              },
            }
          else
            grid,
      ],
    );
  }
  if (asJson(shape.json['content']) case final content?) {
    changed = false;
    final edited = mapTextNodes(content, (node) {
      if (visibleOnly && node['children'] != null) return node;
      // Old files have the color directly on the text.
      final own = through(node, _paintKeys);
      return own['fills'] is List
          ? {...own, 'fills': all(own['fills'], _paintKeys)}
          : own;
    });
    if (changed) {
      next = byHand
          ? withContent(next, edited)
          : next.patched({'content': edited}, remove: const ['positionData']);
    }
  }
  return identical(next, shape) ? null : next;
}

/// Under which key in `appliedTokens` a token is attached to color number
/// [index], counted as in [mapColors] with `visibleOnly`. Tokens only go to the
/// first fill and the first stroke, for text to its color.
String? colorAttrAt(Shape shape, int index) {
  final look = shape.form.json;
  int count(String key) => [
    for (final entry in asJsonList(look[key]))
      if (switch (key) {
            'fills' => (entry, _paintKeys),
            'strokes' => (entry, _strokeKeys),
            _ => (asJson(entry['color']) ?? const {}, _shadowKeys),
          }
          case (final paint, final keys)
          when keys.take(3).any((part) => paint[part] != null))
        1,
  ].length;
  final fills = count('fills');
  final strokes = count('strokes');
  if (index == 0 && fills > 0) return 'fill';
  if (index == fills && strokes > 0) return 'strokeColor';
  final written = index >= fills + strokes + count('shadow');
  return written && shape.type == ShapeType.text ? 'fill' : null;
}

/// A color and where it occurs.
class UsedColor {
  UsedColor(this.paint, [this.token]);

  /// In the form of a fill.
  final Json paint;

  /// Design token it is attached to.
  final String? token;

  /// Shape → which of its colors they are, by number. This stays valid if the
  /// color changes, for example while dragging in the color picker.
  final Map<String, Set<int>> places = {};

  String? get hex => paint['fillColor'] as String?;
  Json? get gradient => asJson(paint['fillColorGradient']);
  double get opacity => doubleOr(paint['fillOpacity'], 1);
  bool get isLinked => paint['fillColorRefId'] != null;
}

/// Colors on [roots] and everything inside, each of them once. As in Penpot,
/// those from libraries come first and those on tokens last.
List<UsedColor> colorsIn(PenpotPage page, Iterable<Shape> roots) {
  final colors = ColorCollector();
  for (final root in roots) {
    page.subtreeOf(root.id).forEach(colors.add);
  }
  return colors.result;
}

/// The same for shapes that come one after the other.
class ColorCollector {
  final Map<String, UsedColor> _found = {};

  void add(Shape shape) {
    // It does not matter where the shape lies.
    final look = shape.form;
    final applied = asJson(look.json['appliedTokens']);
    var index = 0;
    mapColors(look, (paint) {
      // An image is not a color.
      if (paint['fillImage'] == null) {
        final attr = applied == null || applied.isEmpty
            ? null
            : colorAttrAt(look, index);
        final token = attr == null ? null : applied![attr] as String?;
        final key = [
          '${paint['fillColor']}'.toLowerCase(),
          paint['fillColorGradient'],
          doubleOr(paint['fillOpacity'], 1),
          paint['fillColorRefId'],
          paint['fillColorRefFile'],
          token,
        ].join('|');
        _found
            .putIfAbsent(key, () => UsedColor(paint, token))
            .places
            .putIfAbsent(shape.id, () => {})
            .add(index);
      }
      index++;
      return paint;
    }, visibleOnly: true);
  }

  List<UsedColor> get result {
    int rank(UsedColor color) => color.token != null
        ? 2
        : color.isLinked
        ? 0
        : 1;
    return [
      for (final wanted in const [0, 1, 2])
        ..._found.values.where((color) => rank(color) == wanted),
    ];
  }
}

/// Changes the colors at [places].
Map<String, Shape> recolored(
  PenpotPage page,
  Map<String, Set<int>> places,
  Json Function(Json paint) edit,
) {
  final result = <String, Shape>{};
  for (final MapEntry(key: id, value: wanted) in places.entries) {
    final shape = page[id];
    if (shape == null || shape.blocked) continue;
    var index = 0;
    final next = mapColors(
      shape,
      (paint) => wanted.contains(index++) ? edit(paint) : paint,
      byHand: true,
      visibleOnly: true,
    );
    if (next != null) result[id] = next;
  }
  return result;
}
