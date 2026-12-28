import 'dart:math' as math;
import 'dart:ui';

import '../format/json_utils.dart';
import '../l10n/l10n.dart';
import '../model/css_color.dart';
import '../model/document.dart';
import '../model/paint_source.dart';
import '../model/shape.dart';
import '../model/tokens.dart';
import 'bools.dart';
import 'fonts.dart';
import 'layout_attrs.dart';
import 'layout_edit.dart';
import 'paint_edit.dart';
import 'reflow.dart';
import 'resize.dart';
import 'rotate.dart';
import 'shape_factory.dart';
import 'structure.dart';
import 'text_edit.dart';
import 'token_values.dart';

/// Attach tokens to shapes and set their values, after `application.cljs` and
/// `tokens_propagation.cljc` from Penpot.
///
/// Which tokens are attached to a shape is in `appliedTokens`: attribute → name
/// of the token. The value itself is on the attribute as always.

/// Sides of a stroke, each with its own token.
const List<String> strokeSides = StrokeSpec.sideKeys;

const Set<String> _radii = {'r1', 'r2', 'r3', 'r4'};
const Set<String> _gaps = {'rowGap', 'columnGap'};
const Set<String> _paddings = {'p1', 'p2', 'p3', 'p4'};
const Set<String> _margins = {'m1', 'm2', 'm3', 'm4'};
const Set<String> _limits = {
  'layoutItemMinW',
  'layoutItemMaxW',
  'layoutItemMinH',
  'layoutItemMaxH',
};
const Set<String> _atomicText = {
  'fontFamily',
  'fontSize',
  'fontWeight',
  'letterSpacing',
  'lineHeight',
  'textCase',
  'textDecoration',
};

/// What a token can apply to.
enum TokenTarget {
  fill('Fill', {'fill'}),
  strokeColor('Stroke color', {'strokeColor'}),
  size('Width and height', {'width', 'height'}),
  width('Width', {'width'}),
  height('Height', {'height'}),
  minWidth('Min width', {'layoutItemMinW'}),
  maxWidth('Max width', {'layoutItemMaxW'}),
  minHeight('Min height', {'layoutItemMinH'}),
  maxHeight('Max height', {'layoutItemMaxH'}),
  radius('All corners', _radii),
  topLeft('Top left corner', {'r1'}),
  topRight('Top right corner', {'r2'}),
  bottomRight('Bottom right corner', {'r3'}),
  bottomLeft('Bottom left corner', {'r4'}),
  strokeWidth('Stroke width', {'strokeWidth'}),
  gap('Gap', _gaps),
  columnGap('Column gap', {'columnGap'}),
  rowGap('Row gap', {'rowGap'}),
  padding('Padding', _paddings),
  paddingX('Horizontal padding', {'p2', 'p4'}),
  paddingY('Vertical padding', {'p1', 'p3'}),
  margin('Margin', _margins),
  x('X', {'x'}),
  y('Y', {'y'}),
  opacity('Opacity', {'opacity'}),
  rotation('Rotation', {'rotation'}),
  shadow('Shadow', {'shadow'}),
  lineHeight('Line height', {'lineHeight'}),
  typography('Text style', {'typography'}),
  fontFamily('Font family', {'fontFamily'}),
  fontSize('Font Size', {'fontSize'}),
  fontWeight('Font Style', {'fontWeight'}),
  letterSpacing('Letter Spacing', {'letterSpacing'}),
  textCase('Text case', {'textCase'}),
  textDecoration('Text decoration', {'textDecoration'});

  const TokenTarget(this._label, this.attrs);

  final String _label;
  String get label => tr(_label);

  /// Key in `appliedTokens`. For strokes, `strokeWidth` stands for all sides
  /// here, see [strokeKeys].
  final Set<String> attrs;

  bool covers(String attr) =>
      attrs.contains(attr) ||
      (this == strokeWidth && strokeSides.contains(attr));
}

/// Targets of a kind in the order of the menu. The first one applies when
/// tapping.
List<TokenTarget> targetsOf(TokenType type) => switch (type) {
  TokenType.color => const [TokenTarget.fill, TokenTarget.strokeColor],
  TokenType.spacing => _spacing,
  TokenType.sizing => _sizing,
  TokenType.dimension => const [
    ..._sizing,
    ..._spacing,
    ..._corners,
    TokenTarget.strokeWidth,
    TokenTarget.x,
    TokenTarget.y,
  ],
  TokenType.borderRadius => _corners,
  TokenType.strokeWidth => const [TokenTarget.strokeWidth],
  TokenType.opacity => const [TokenTarget.opacity],
  TokenType.rotation => const [TokenTarget.rotation],
  TokenType.number => const [TokenTarget.rotation, TokenTarget.lineHeight],
  TokenType.shadow => const [TokenTarget.shadow],
  TokenType.typography => const [TokenTarget.typography],
  TokenType.fontFamily => const [TokenTarget.fontFamily],
  TokenType.fontSize => const [TokenTarget.fontSize],
  TokenType.fontWeight => const [TokenTarget.fontWeight],
  TokenType.letterSpacing => const [TokenTarget.letterSpacing],
  TokenType.textCase => const [TokenTarget.textCase],
  TokenType.textDecoration => const [TokenTarget.textDecoration],
};

/// Kinds of tokens for a number field that sets [attrs], `tokens-by-input` in
/// Penpot. The first ones suit it best.
List<TokenType> tokenTypesFor(Set<String> attrs) {
  final attr = attrs.first;
  if (_radii.contains(attr)) {
    return const [TokenType.borderRadius, TokenType.dimension];
  }
  if (attr == 'strokeWidth' || strokeSides.contains(attr)) {
    return const [TokenType.strokeWidth, TokenType.dimension];
  }
  if (_gaps.contains(attr) ||
      _paddings.contains(attr) ||
      _margins.contains(attr)) {
    return const [TokenType.spacing, TokenType.dimension];
  }
  if (_limits.contains(attr)) {
    return const [TokenType.sizing, TokenType.dimension];
  }
  return switch (attr) {
    'width' || 'height' => const [TokenType.sizing, TokenType.dimension],
    'x' || 'y' => const [TokenType.dimension],
    'rotation' => const [TokenType.rotation, TokenType.number],
    'opacity' => const [TokenType.opacity],
    'typography' => const [TokenType.typography],
    _ => const [],
  };
}

const List<TokenTarget> _sizing = [
  TokenTarget.size,
  TokenTarget.width,
  TokenTarget.height,
  TokenTarget.minWidth,
  TokenTarget.maxWidth,
  TokenTarget.minHeight,
  TokenTarget.maxHeight,
];

const List<TokenTarget> _spacing = [
  TokenTarget.gap,
  TokenTarget.columnGap,
  TokenTarget.rowGap,
  TokenTarget.padding,
  TokenTarget.paddingX,
  TokenTarget.paddingY,
  TokenTarget.margin,
];

const List<TokenTarget> _corners = [
  TokenTarget.radius,
  TokenTarget.topLeft,
  TokenTarget.topRight,
  TokenTarget.bottomRight,
  TokenTarget.bottomLeft,
];

/// Attributes of [shape] on which tokens have an effect.
Set<String> tokenAttrsOf(PenpotPage page, Shape shape) {
  if (shape.type == ShapeType.group || shape.isRoot) return {};
  final placed = _isPlaced(page, shape);
  return {
    'fill',
    'strokeColor',
    'strokeWidth',
    'opacity',
    'rotation',
    'shadow',
    if (!isSizedByLayout(page, shape, width: true)) 'width',
    if (!isSizedByLayout(page, shape, width: false)) 'height',
    if (!placed) ...{'x', 'y'},
    if (placed) ...{..._margins, ..._limits},
    if (shape.type == ShapeType.rect ||
        shape.type == ShapeType.image ||
        shape.type == ShapeType.frame)
      ..._radii,
    if (shape.hasLayout) ...{..._gaps, ..._paddings},
    if (shape.type == ShapeType.text) ...{..._atomicText, 'typography'},
  };
}

/// Whether [shape] gets its place from a layout.
bool _isPlaced(PenpotPage page, Shape shape) =>
    !shape.isAbsolute && (page[shape.parentId]?.hasLayout ?? false);

/// Whether a layout determines the size of [shape]: it is as large as its
/// content or fills the space in its board.
bool isSizedByLayout(PenpotPage page, Shape shape, {required bool width}) {
  final sizing = shape.json[width ? 'layoutItemHSizing' : 'layoutItemVSizing'];
  return switch (sizing) {
    'auto' => shape.hasLayout,
    'fill' => _isPlaced(page, shape),
    _ => false,
  };
}

/// Tokens on [shape]. The stroke is in it once if all sides have the same.
Map<String, String> appliedTokens(Shape shape) {
  final raw = asJson(shape.json['appliedTokens']) ?? const {};
  final sides = {for (final side in strokeSides) raw[side]};
  final whole = sides.length == 1 ? sides.single : null;
  return {
    for (final MapEntry(:key, :value) in raw.entries)
      if (value is String && !(whole != null && strokeSides.contains(key)))
        key: value,
    if (whole is String) 'strokeWidth': whole,
  };
}

/// What is attached to [shape], summarized: if all corners have the same token,
/// that is one entry.
List<({String name, TokenTarget target})> tokenUses(Shape shape) {
  final left = appliedTokens(shape);
  final targets = [...TokenTarget.values]
    ..sort((a, b) => b.attrs.length.compareTo(a.attrs.length));
  final result = <({String name, TokenTarget target})>{};
  for (final target in targets) {
    final names = {for (final attr in target.attrs) left[attr]};
    if (names.length != 1) continue;
    if (names.single case final name?) {
      result.add((name: name, target: target));
      target.attrs.forEach(left.remove);
    }
  }
  for (final MapEntry(:key, value: name) in left.entries) {
    if (strokeSides.contains(key)) {
      result.add((name: name, target: TokenTarget.strokeWidth));
    }
  }
  return result.toList()
    ..sort((a, b) => a.target.index.compareTo(b.target.index));
}

/// Keys for the stroke width. Newer versions of Penpot keep a token per side,
/// older ones only know one for all.
Set<String> strokeKeys(PenpotDocument document, String fileId) =>
    document.hasMigration(fileId, '0031-migrate-stroke-width-token-attr') ||
        document.pages.any(
          (page) => page.objects.values.any(
            (shape) => strokeSides.any(
              (asJson(shape.json['appliedTokens']) ?? const {}).containsKey,
            ),
          ),
        )
    ? {...strokeSides}
    : const {'strokeWidth'};

/// Attaches [name] to [attrs] of [shape]. A typography replaces the single font
/// tokens and vice versa. [setTokenValues] sets the value.
Shape withToken(Shape shape, Set<String> attrs, String name) {
  final sides = attrs.intersection({...strokeSides});
  final replaced = {
    if (attrs.contains('typography')) ..._atomicText,
    if (attrs.any(_atomicText.contains)) 'typography',
    if (attrs.contains('strokeWidth')) ...{
      'strokeWidth',
      ...strokeSides,
    } else if (sides.isNotEmpty) ...{
      'strokeWidth',
      ...sides,
    },
  };
  // One for all sides until now: the others keep it.
  final whole = sides.isEmpty
      ? null
      : asJson(shape.json['appliedTokens'])?['strokeWidth'];
  final old = withoutTokens(shape, replaced);
  return old.patched({
    'appliedTokens': {
      if (whole != null)
        for (final side in strokeSides) side: whole,
      ...?asJson(old.json['appliedTokens']),
      for (final attr in attrs) attr: name,
    },
  });
}

/// Detaches tokens, the values stay.
Shape withoutTokens(Shape shape, Set<String> attrs) {
  final tokens = asJson(shape.json['appliedTokens']);
  if (tokens == null || !attrs.any(tokens.containsKey)) return shape;
  // Newer versions of Penpot remember the values here too.
  final values = asJson(shape.json['tokenValues']);
  Json kept(Json source) => {
    for (final MapEntry(:key, :value) in source.entries)
      if (!attrs.contains(key)) key: value,
  };
  return shape.patched({
    'appliedTokens': kept(tokens),
    if (values != null) 'tokenValues': kept(values),
  });
}

/// Sets the values of tokens. [targets] names the attributes from
/// `appliedTokens` per shape. What cannot be resolved or does not fit the shape
/// stays as it is.
///
/// The caller recalculates layouts and boolean shapes afterwards.
PenpotPage setTokenValues(
  PenpotPage page,
  Map<String, Set<String>> targets,
  Map<String, ResolvedToken> tokens, {
  List<FontFamily> fonts = const [],
}) {
  final values = <String, Map<String, Object>>{};
  for (final MapEntry(key: id, value: attrs) in targets.entries) {
    final shape = page[id];
    if (shape == null) continue;
    final applied = asJson(shape.json['appliedTokens']) ?? const {};
    final found = {
      for (final attr in attrs) attr: ?tokens[applied[attr]]?.value,
    };
    if (found.isNotEmpty) values[id] = found;
  }
  if (values.isEmpty) return page;

  final changed = <String, Shape>{};
  for (final MapEntry(key: id, value: attrs) in values.entries) {
    final shape = page[id]!;
    final next = _withValues(page, shape, attrs, fonts);
    if (!identical(next, shape)) changed[id] = next;
  }
  refitGroupsAround(page, changed);
  var result = page.withShapes(changed);

  // From the outside in, children follow their parents first.
  final byDepth = <int, List<String>>{};
  for (final MapEntry(key: id, value: attrs) in values.entries) {
    if (!attrs.keys.any(_geometry.contains)) continue;
    byDepth.putIfAbsent(page.ancestorsOf(id).length, () => []).add(id);
  }
  for (final depth in byDepth.keys.toList()..sort()) {
    for (final step in [_rotated, _moved, _resized]) {
      result = step(result, {
        for (final id in byDepth[depth]!) id: values[id]!,
      });
    }
  }
  return result;
}

const Set<String> _geometry = {'width', 'height', 'rotation', 'x', 'y'};

PenpotPage _rotated(PenpotPage page, Map<String, Map<String, Object>> values) {
  final angles = {
    for (final MapEntry(:key, :value) in values.entries)
      if (value['rotation'] case final double angle)
        if ((page[key]!.rotation - angle) % 360 != 0) key: angle,
  };
  if (angles.isEmpty) return page;
  return page.withShapes(
    rotateShapes(page, [
      for (final id in angles.keys) page[id]!,
    ], (shape) => angles[shape.id]! - shape.rotation),
  );
}

PenpotPage _moved(PenpotPage page, Map<String, Map<String, Object>> values) {
  final changed = <String, Shape>{};
  for (final MapEntry(key: id, value: attrs) in values.entries) {
    final shape = page[id]!;
    if (_isPlaced(page, shape)) continue;
    final board = page
        .ancestorsOf(id)
        .where((s) => s.type == ShapeType.frame)
        .firstOrNull;
    final origin = board?.bounds.topLeft ?? Offset.zero;
    final from = shape.bounds.topLeft - origin;
    final delta = Offset(
      attrs['x'] is double ? attrs['x']! as double : from.dx,
      attrs['y'] is double ? attrs['y']! as double : from.dy,
    );
    final by = delta - from;
    if (by.distance < 1e-3) continue;
    for (final part in page.subtreeOf(id)) {
      changed[part.id] = part.translated(
        by.dx,
        by.dy,
        touch: part.id == id ? 'geometry-group' : null,
      );
    }
  }
  if (changed.isEmpty) return page;
  refitGroupsAround(page, changed);
  return page.withShapes(changed);
}

PenpotPage _resized(PenpotPage page, Map<String, Map<String, Object>> values) {
  final changed = <String, Shape>{};
  for (final MapEntry(key: id, value: attrs) in values.entries) {
    final shape = page[id]!;
    double side(String key, double now) {
      final value = attrs[key];
      return value is double &&
              !isSizedByLayout(page, shape, width: key == 'width')
          ? math.max(0.01, value)
          : now;
    }

    final size = Size(
      side('width', shape.selrect.width),
      side('height', shape.selrect.height),
    );
    if ((size.width - shape.selrect.width).abs() < 1e-3 &&
        (size.height - shape.selrect.height).abs() < 1e-3) {
      continue;
    }
    final frame = SelectionFrame(shape.selrect, shape.matrix);
    changed.addAll(
      resizeShapes(
        page,
        [shape],
        before: frame.corners,
        after: frame.cornersFor(shape.selrect.topLeft & size),
      ),
    );
  }
  if (changed.isEmpty) return page;
  return page.withShapes(finishResize(page, changed, const []));
}

/// Everything except position, size and rotation.
Shape _withValues(
  PenpotPage page,
  Shape shape,
  Map<String, Object> values,
  List<FontFamily> fonts,
) {
  var next = shape;
  final isText = shape.type == ShapeType.text;
  for (final MapEntry(key: attr, :value) in values.entries) {
    next = switch ((attr, value)) {
      (_, final double v) when _radii.contains(attr) => next.patched({
        attr: math.max(0, v),
      }, touch: 'radius-group'),
      ('opacity', final double v) => next.patched({
        'opacity': v,
      }, touch: 'layer-effects-group'),
      ('fill', final CssColor color) when !isText => next.patched({
        'fills': _firstFill(next.rawFills, color),
      }, touch: 'fill-group'),
      ('strokeColor', final CssColor color) => _firstStroke(
        next,
        (stroke) => withColor(
          stroke,
          'stroke',
          color: color.hex,
          opacity: color.opacity,
        ),
      ),
      ('strokeWidth', final double v) => _firstStroke(
        next,
        (stroke) => withStrokeWidth(stroke, math.max(0, v)),
      ),
      (_, final double v) when strokeSides.contains(attr) => _firstStroke(
        next,
        (stroke) => withStrokeSide(stroke, attr, math.max(0, v)),
      ),
      ('shadow', final List<TokenShadow> shadows) => next.patched({
        'shadow': _shadowEntries(shadows, next.rawShadows),
      }, touch: 'shadow-group'),
      (_, final double v) when _gaps.contains(attr) && shape.hasLayout =>
        patchLayout(next, {
          'layoutGap': {
            ...?asJson(next.json['layoutGap']),
            attr: math.max(0, v),
          },
        }),
      (_, final double v) when _paddings.contains(attr) && shape.hasLayout =>
        patchLayout(next, {
          'layoutPadding': {
            for (final side in _paddings) side: 0,
            ...?asJson(next.json['layoutPadding']),
            attr: math.max(0, v),
          },
        }),
      (_, final double v)
          when _margins.contains(attr) && _isPlaced(page, shape) =>
        patchLayout(next, {
          'layoutItemMargin': {
            for (final side in _margins) side: 0,
            ...?asJson(next.json['layoutItemMargin']),
            attr: v,
          },
        }),
      (_, final double v) when _limits.contains(attr) => patchLayout(next, {
        attr: math.max(0, v),
      }),
      _ => next,
    };
  }
  return isText ? _withTextValues(next, values, fonts) : next;
}

List<Json> _firstFill(List<Json> fills, CssColor color) => [
  {'fillColor': color.hex, 'fillOpacity': color.opacity},
  ...fills.skip(1),
];

Shape _firstStroke(Shape shape, Json Function(Json stroke) update) =>
    shape.patched({
      'strokes': [
        update(shape.rawStrokes.firstOrNull ?? PaintKind.stroke.initial()),
        ...shape.rawStrokes.skip(1),
      ],
    }, touch: 'stroke-group');

List<Json> _shadowEntries(List<TokenShadow> shadows, List<Json> old) => [
  for (final (i, s) in shadows.indexed)
    {
      'id': i < old.length ? old[i]['id'] ?? newId() : newId(),
      'style': s.inset ? 'inner-shadow' : 'drop-shadow',
      'color': {'color': s.color.hex, 'opacity': s.color.opacity},
      'offsetX': s.x,
      'offsetY': s.y,
      'blur': s.blur,
      'spread': s.spread,
      'hidden': false,
    },
];

// --- Text -------------------------------------------------------------------

/// Parts of a typography → token that sets the same value on its own.
const Map<String, String> _partAttrs = {
  'fontSizes': 'fontSize',
  'fontFamilies': 'fontFamily',
  'fontWeights': 'fontWeight',
  'letterSpacing': 'letterSpacing',
  'textCase': 'textCase',
  'textDecoration': 'textDecoration',
  'lineHeights': 'lineHeight',
};

Shape _withTextValues(
  Shape shape,
  Map<String, Object> values,
  List<FontFamily> fonts,
) {
  final style = asJson(values['typography']) ?? const {};
  // In this order: the style depends on the font.
  final updates = [
    for (final MapEntry(key: part, value: attr) in _partAttrs.entries)
      if (values[attr] ?? style[part] case final Object value)
        _textUpdate(attr, value, fonts, shape),
  ].nonNulls.toList();
  final fill = values['fill'];
  if (updates.isEmpty && fill is! CssColor) return shape;

  final content = mapTextNodes(
    asJson(shape.json['content']) ?? emptyTextContent,
    (node) {
      var next = node;
      for (final update in updates) {
        next = {...next, ...update(next)}
          ..remove('typographyRefId')
          ..remove('typographyRefFile');
      }
      return fill is CssColor
          ? withNodeFills(next, (fills) => _firstFill(fills, fill))
          : next;
    },
  );
  var next = withContent(shape, content);
  // Otherwise a fill on the shape itself would take precedence.
  if (fill is CssColor && next.json.containsKey('fills')) {
    next = next.patched(const {}, remove: const ['fills']);
  }
  if (updates.isNotEmpty || fill is! CssColor) return fitText(next);
  // A different color shifts nothing, the measured lines still apply.
  final lines = shape.json['positionData'];
  return lines is! List
      ? next
      : next.patched({
          'positionData': [
            for (final line in asJsonList(lines))
              {...line, 'fills': _firstFill(asJsonList(line['fills']), fill)},
          ],
        });
}

Json Function(Json node)? _textUpdate(
  String attr,
  Object value,
  List<FontFamily> fonts,
  Shape shape,
) => switch ((attr, value)) {
  ('fontSize', final double v) => (_) => {'fontSize': textNumber(v)},
  ('letterSpacing', final double v) => (_) => {'letterSpacing': textNumber(v)},
  ('lineHeight', final double v) => (_) => {'lineHeight': v},
  ('textCase', final String v) => (_) => {'textTransform': v},
  ('textDecoration', final String v) => (_) => {
    'textDecoration': v == 'strike-through' ? 'line-through' : v,
  },
  ('fontFamily', final List<Object?> names) => _familyUpdate(
    '${names.first}',
    fonts,
    keepsWeight: appliedTokens(shape).containsKey('fontWeight'),
  ),
  ('fontWeight', final TokenFont font) => (node) {
    final variant = _closest(_fontOf(node, fonts), font);
    return {
      'fontWeight': '${font.weight}',
      'fontStyle': font.italic ? 'italic' : 'normal',
      'fontVariantId': ?variant?.id,
    };
  },
  _ => null,
};

FontFamily? _fontOf(Json node, List<FontFamily> fonts) => fonts
    .where((f) => f.id == (node['fontId'] ?? defaultTextAttrs['fontId']))
    .firstOrNull;

/// A font that Penpot does not know is in the text with an empty ID.
Json Function(Json node) _familyUpdate(
  String name,
  List<FontFamily> fonts, {
  required bool keepsWeight,
}) {
  final family = name.replaceAll(RegExp('''^["']+|["']+\$'''), '');
  final wanted = family.toLowerCase();
  final font = fonts
      .where(
        (f) =>
            f.family.toLowerCase() == wanted || f.name.toLowerCase() == wanted,
      )
      .firstOrNull;
  return (node) {
    if (font == null) return {'fontId': kRootId, 'fontFamily': family};
    final now = (
      weight: doubleOr(node['fontWeight'], 400).round(),
      italic: node['fontStyle'] == 'italic',
    );
    final variant = _closest(font, now) ?? font.regular;
    return {
      'fontId': font.id,
      'fontFamily': font.family,
      'fontVariantId': variant.id,
      // A style that the new font does not have only stays if it comes from a
      // token.
      if (!keepsWeight) ...{
        'fontWeight': '${variant.weight}',
        'fontStyle': variant.italic ? 'italic' : 'normal',
      },
    };
  };
}

/// Closest style. At the same distance the bolder one.
FontVariant? _closest(FontFamily? font, TokenFont wanted) {
  FontVariant? best;
  int distance(FontVariant v) => (v.weight - wanted.weight).abs();
  for (final variant in font?.variants ?? const <FontVariant>[]) {
    final now = best;
    if (now == null ||
        distance(variant) < distance(now) ||
        (distance(variant) == distance(now) &&
            (variant.weight > now.weight ||
                (variant.weight == now.weight &&
                    variant.italic == wanted.italic)))) {
      best = variant;
    }
  }
  return best;
}

// --- Passing on -------------------------------------------------------------

/// Recalculates layouts and boolean shapes. Unlike with changes by hand, no
/// token is detached.
PenpotPage settleTokens(PenpotPage before, PenpotPage after) =>
    reflow(before, refreshBools(before, after));

/// Passes changed tokens on to all shapes of the file [fileId] they are
/// attached to. [renames] are renamed tokens, old name → new one.
///
/// Only what has changed between [before] and [after] is passed on. Shapes from
/// old files that never quite matched their token therefore do not jump. With
/// [only] it is just about these shapes.
PenpotDocument propagateTokens(
  PenpotDocument document,
  String fileId,
  Map<String, ResolvedToken> before,
  Map<String, ResolvedToken> after, {
  Map<String, String> renames = const {},
  List<FontFamily> fonts = const [],
  Set<String>? only,
}) {
  final old = {
    for (final MapEntry(:key, :value) in before.entries)
      renames[key] ?? key: value.value,
  };
  final changed = {
    for (final MapEntry(:key, :value) in after.entries)
      if (value.value != null && !sameTokenValue(old[key], value.value)) key,
  };
  if (changed.isEmpty && renames.isEmpty) return document;
  var next = document;
  for (var page in document.pages) {
    if (page.fileId != fileId) continue;
    if (page.meta['backgroundToken'] case final String name when only == null) {
      final now = renames[name] ?? name;
      if (now != name || changed.contains(now)) {
        page = withPageToken(page, now, after[now]);
        next = next.withPage(page);
      }
    }
    final renamed = <String, Shape>{};
    final targets = <String, Set<String>>{};
    for (final shape in page.objects.values) {
      final applied = asJson(shape.json['appliedTokens']);
      if (applied == null || !(only?.contains(shape.id) ?? true)) continue;
      if (applied.values.any(renames.containsKey)) {
        renamed[shape.id] = shape.patched({
          'appliedTokens': {
            for (final MapEntry(:key, :value) in applied.entries)
              key: renames[value] ?? value,
          },
        });
      }
      final attrs = {
        for (final MapEntry(:key, :value) in applied.entries)
          if (changed.contains(renames[value] ?? value)) key,
      };
      if (attrs.isNotEmpty) targets[shape.id] = attrs;
    }
    if (renamed.isEmpty && targets.isEmpty) continue;
    final base = page.withShapes(renamed);
    final result = settleTokens(
      page,
      setTokenValues(base, targets, after, fonts: fonts),
    );
    next = next.withPage(_untouched(page, result, targets));
  }
  return next;
}

/// Attaches the background color of the page to the token [name]. Without a
/// readable [value] the color stays. The background knows no opacity.
PenpotPage withPageToken(PenpotPage page, String name, ResolvedToken? value) =>
    page.withChanges(
      meta: {
        ...page.meta,
        'background': ?switch (value?.value) {
          final CssColor color => color.hex,
          _ => page.meta['background'],
        },
        'backgroundToken': name,
      },
    );

/// Values from tokens are no deviation of a copy from its main component.
/// Values that Penpot remembers for tokens are no longer right.
PenpotPage _untouched(
  PenpotPage before,
  PenpotPage after,
  Map<String, Set<String>> targets,
) {
  final changed = <String, Shape>{};
  for (final shape in after.changedSince(before)) {
    final old = before[shape.id];
    if (old == null) continue;
    final touched = old.json['touched'];
    final values = asJson(shape.json['tokenValues']);
    final stale = targets[shape.id] ?? const {};
    if (sameJson(touched, shape.json['touched']) &&
        (values == null || !stale.any(values.containsKey))) {
      continue;
    }
    changed[shape.id] = shape.patched(
      {
        'touched': ?touched,
        if (values != null)
          'tokenValues': {
            for (final MapEntry(:key, :value) in values.entries)
              if (!stale.contains(key)) key: value,
          },
      },
      remove: [if (touched == null) 'touched'],
    );
  }
  return changed.isEmpty ? after : after.withShapes(changed);
}
