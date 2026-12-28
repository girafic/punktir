import '../format/json_utils.dart';
import '../model/shape.dart';

/// Name under which Penpot records the deviation of a component copy.
String layoutTouch(String key) => switch (key) {
  'layout' => 'layout-container',
  'layoutGapType' => 'layout-gap',
  'layoutPaddingType' => 'layout-padding',
  'layoutItemMarginType' => 'layout-item-margin',
  _ => key.replaceAllMapped(RegExp('[A-Z]'), (m) => '-${m[0]!.toLowerCase()}'),
};

/// Sets layout attributes, `null` removes one. Copies remember each of them as
/// a deviation.
Shape patchLayout(Shape shape, Json attrs) {
  var next = shape;
  for (final MapEntry(:key, :value) in attrs.entries) {
    next = next.patched(
      {key: value},
      // Otherwise `null` would be in the file, and Penpot expects nothing at
      // all then.
      remove: [if (value == null) key],
      touch: layoutTouch(key),
    );
  }
  return next;
}
