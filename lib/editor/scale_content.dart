import '../format/json_utils.dart';
import '../model/shape.dart';
import 'layout_attrs.dart';
import 'sync.dart';
import 'text_edit.dart';

/// Multiplies everything on [shape] that is measured in units: fonts, corners,
/// strokes, effects, distances. The size itself stays, someone has already
/// changed it before. `apply-scale-content` in `modifiers.cljc`.
Shape scaledContent(Shape shape, double factor) {
  final by = factor.abs();
  if ((by - 1).abs() < 1e-9) return shape;
  Object? times(Object? value) => value is num ? value * by : value;
  Json scaled(Json source, Iterable<String> keys) => {
    ...source,
    for (final key in keys)
      if (source[key] is num) key: times(source[key]),
  };

  var next = shape;
  void put(String key, Object? value) {
    if (sameJson(next.json[key], value)) return;
    next = next.patched({key: value}, touch: syncGroups[key]);
  }

  if (shape.type == ShapeType.text) {
    if (asJson(shape.json['content']) case final content?) {
      String text(Object? value, double fallback) =>
          textNumber((double.tryParse('$value') ?? fallback) * by);
      next = withContent(
        next,
        mapTextNodes(
          content,
          (node) => {
            ...node,
            'fontSize': text(node['fontSize'], 14),
            if (!node.containsKey('children'))
              'letterSpacing': text(node['letterSpacing'], 0),
          },
        ),
      );
    }
  }
  for (final corner in const ['r1', 'r2', 'r3', 'r4']) {
    if (shape.json[corner] is num) put(corner, times(shape.json[corner]));
  }
  if (shape.json['strokes'] case final List<dynamic> strokes) {
    put('strokes', [
      for (final stroke in asJsonList(strokes)) scaled(stroke, ['strokeWidth']),
    ]);
  }
  if (shape.json['shadow'] case final List<dynamic> shadows) {
    put('shadow', [
      for (final shadow in asJsonList(shadows))
        scaled(shadow, ['offsetX', 'offsetY', 'spread', 'blur']),
    ]);
  }
  for (final key in const ['blur', 'backgroundBlur']) {
    if (asJson(shape.json[key]) case final blur?) {
      put(key, scaled(blur, ['value']));
    }
  }

  Json? part(String key, List<String> keys) =>
      switch (asJson(shape.json[key])) {
        null => null,
        final source => scaled(source, keys),
      };
  List<Json> tracks(String key) => [
    for (final track in asJsonList(shape.json[key]))
      track['type'] == 'fixed' ? scaled(track, ['value']) : track,
  ];
  final layout = <String, dynamic>{
    if (shape.isFlex) ...{
      'layoutGap': part('layoutGap', ['rowGap', 'columnGap']),
      'layoutPadding': part('layoutPadding', ['p1', 'p2', 'p3', 'p4']),
    },
    if (shape.isGrid) ...{
      'layoutGridColumns': tracks('layoutGridColumns'),
      'layoutGridRows': tracks('layoutGridRows'),
    },
    for (final key in const [
      'layoutItemMaxH',
      'layoutItemMinH',
      'layoutItemMaxW',
      'layoutItemMinW',
    ])
      key: times(shape.json[key]),
    'layoutItemMargin': part('layoutItemMargin', ['m1', 'm2', 'm3', 'm4']),
  };
  return patchLayout(next, {
    for (final MapEntry(:key, :value) in layout.entries)
      if (value != null && !sameJson(shape.json[key], value)) key: value,
  });
}
