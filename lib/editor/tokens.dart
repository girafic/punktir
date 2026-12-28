import '../format/json_utils.dart';
import '../model/document.dart';
import '../model/shape.dart';
import 'text_edit.dart';
import 'token_apply.dart';

/// Detaches design tokens whose value was changed by hand between [before] and
/// [after], like `generate-unapply-tokens` in Penpot.
///
/// Otherwise Penpot would still show the token there and overwrite the change
/// as soon as the token changes.
PenpotPage detachTokens(PenpotPage before, PenpotPage after) {
  if (identical(before, after)) return after;
  final changed = <String, Shape>{};
  for (final shape in after.changedSince(before)) {
    final tokens = asJson(shape.form.json['appliedTokens']);
    final old = before[shape.id];
    if (tokens == null || tokens.isEmpty || old == null) continue;
    if (shape.movedSince(old) != null) {
      final hasPlace = tokens.containsKey('x') || tokens.containsKey('y');
      if (!hasPlace || after.movedAlong(shape, before)) continue;
    }
    // A token that was just set is bringing its value right now.
    final previous = asJson(old.json['appliedTokens']) ?? const {};
    final touched = _changedTokens(before, old, after, shape);
    final stale = {
      for (final key in touched)
        if (tokens.containsKey(key) && tokens[key] == previous[key]) key,
    };
    if (stale.isEmpty) continue;
    final next = withoutTokens(shape, stale);
    // One for all sides of the stroke until now: the others keep it.
    final sides = {
      if (stale.contains('strokeWidth') &&
          !strokeSides.any(tokens.containsKey))
        for (final side in strokeSides)
          if (!touched.contains(side)) side: tokens['strokeWidth'],
    };
    changed[shape.id] = sides.isEmpty
        ? next
        : next.patched({
            'appliedTokens': {...?asJson(next.json['appliedTokens']), ...sides},
          });
  }
  return after.withShapes(changed);
}

/// Attributes whose token has the same name.
const List<String> _plain = [
  'r1',
  'r2',
  'r3',
  'r4',
  'opacity',
  'rotation',
  'shadow',
  'layoutItemMinW',
  'layoutItemMaxW',
  'layoutItemMinH',
  'layoutItemMaxH',
];

/// Attributes with several values, each with its own token.
const Map<String, List<String>> _parts = {
  'layoutGap': ['rowGap', 'columnGap'],
  'layoutPadding': ['p1', 'p2', 'p3', 'p4'],
  'layoutItemMargin': ['m1', 'm2', 'm3', 'm4'],
};

const Map<String, List<String>> _textTokens = {
  'fontSize': ['fontSize', 'typography'],
  'letterSpacing': ['letterSpacing', 'typography'],
  'lineHeight': ['lineHeight', 'typography'],
  // A different font brings its own weight along.
  'fontId': ['fontFamily', 'fontWeight', 'typography'],
  'fontFamily': ['fontFamily', 'fontWeight', 'typography'],
  'fontWeight': ['fontWeight', 'typography'],
  'textTransform': ['textCase', 'typography'],
  'textDecoration': ['textDecoration', 'typography'],
  'fills': ['fill'],
  // A typography from the library replaces everything.
  'typographyRefId': [
    'fontSize',
    'letterSpacing',
    'lineHeight',
    'fontFamily',
    'fontWeight',
    'textCase',
    'textDecoration',
    'typography',
  ],
};

Set<String> _changedTokens(
  PenpotPage before,
  Shape old,
  PenpotPage after,
  Shape shape,
) {
  bool differs(Object? a, Object? b) {
    final x = asDouble(a);
    final y = asDouble(b);
    return x != null && y != null ? (x - y).abs() > 0.01 : '$a' != '$b';
  }

  final result = <String>{
    for (final key in _plain)
      if (differs(old.json[key], shape.json[key])) key,
    for (final MapEntry(:key, value: parts) in _parts.entries)
      for (final part in parts)
        if (differs(
          asJson(old.json[key])?[part],
          asJson(shape.json[key])?[part],
        ))
          part,
  };

  // Text that grows with its content measures itself.
  final growType = shape.type == ShapeType.text
      ? shape.json['growType']
      : 'fixed';
  if (growType != 'auto-width' &&
      differs(old.selrect.width, shape.selrect.width)) {
    result.add('width');
  }
  if (growType == 'fixed' &&
      differs(old.selrect.height, shape.selrect.height)) {
    result.add('height');
  }

  // Tokens for X and Y apply within the board. Moving along with it changes
  // nothing.
  final from = before[old.parentId];
  final to = after[shape.parentId];
  if (from != null && to != null) {
    final a =
        old.bounds.topLeft - (from.isRoot ? from.selrect : from.bounds).topLeft;
    final b =
        shape.bounds.topLeft - (to.isRoot ? to.selrect : to.bounds).topLeft;
    if (differs(a.dx, b.dx)) result.add('x');
    if (differs(a.dy, b.dy)) result.add('y');
  }

  // For fills and strokes, the token always belongs to the first one.
  if ('${old.rawFills.firstOrNull}' != '${shape.rawFills.firstOrNull}') {
    result.add('fill');
  }
  final a = old.rawStrokes.firstOrNull;
  final b = shape.rawStrokes.firstOrNull;
  if ('$a' != '$b') {
    Set<String> keys(Json? stroke) => {...?stroke?.keys};
    for (final key in {...keys(a), ...keys(b)}) {
      if (!differs(a?[key], b?[key])) continue;
      if (key.startsWith('strokeColor') || key == 'strokeOpacity') {
        result.add('strokeColor');
      }
    }
    // A side without a value of its own has the width that applies to all. If
    // only one changes, the others keep their token.
    for (final side in strokeSides) {
      if (differs(
        a?[side] ?? a?['strokeWidth'],
        b?[side] ?? b?['strokeWidth'],
      )) {
        result.addAll(['strokeWidth', side]);
      }
    }
  }

  if (shape.type == ShapeType.text) {
    final diff = contentDiff(
      asJson(old.json['content']),
      asJson(shape.json['content']),
    );
    for (final key in diff.attrs) {
      result.addAll(_textTokens[key] ?? const []);
    }
  }
  return result;
}
