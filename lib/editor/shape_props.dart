import '../format/json_utils.dart';
import '../l10n/l10n.dart';
import '../model/document.dart';
import '../model/shape.dart';
import 'layout_edit.dart';
import 'shape_factory.dart';
import 'sync.dart';
import 'text_edit.dart';

/// Copy properties: appearance, layout and font of a shape that can be applied
/// to others. Size, position and content are not part of it. After
/// `extract-props` and `patch-props` in Penpot.

const List<String> _look = [
  'fills',
  'strokes',
  'opacity',
  'shadow',
  'blur',
  'backgroundBlur',
  'r1',
  'r2',
  'r3',
  'r4',
  'constraintsH',
  'constraintsV',
];

const List<String> _layout = [...layoutContainerKeys, 'layoutGridCells'];

/// Penpot leaves out the own alignment in the layout.
final List<String> _item = [
  for (final key in layoutItemAttrs)
    if (key != 'layoutItemAlignSelf') key,
];

const List<String> _textRoot = ['verticalAlign'];
const List<String> _textParagraph = [
  'textAlign',
  'textDirection',
  'listStyleType',
];
const List<String> _textSpan = [
  'typographyRefId',
  'typographyRefFile',
  'fontId',
  'fontFamily',
  'fontVariantId',
  'fontSize',
  'fontWeight',
  'fontStyle',
  'lineHeight',
  'letterSpacing',
  'textDecoration',
  'textTransform',
  'fills',
];

/// Tokens that belong to a property if they do not have the same name.
const Map<String, List<String>> _tokensOf = {
  'fills': ['fill'],
  'strokes': [
    'strokeColor',
    'strokeWidth',
    'strokeWidthTop',
    'strokeWidthRight',
    'strokeWidthBottom',
    'strokeWidthLeft',
  ],
  'layoutGap': ['rowGap', 'columnGap'],
  'layoutPadding': ['p1', 'p2', 'p3', 'p4'],
  'layoutItemMargin': ['m1', 'm2', 'm3', 'm4'],
  'fontId': ['fontFamily'],
  'textTransform': ['textCase'],
  'typographyRefId': ['typography'],
};
const Set<String> _typographyKeys = {
  'fontSize',
  'fontFamily',
  'fontWeight',
  'letterSpacing',
  'lineHeight',
  'textTransform',
  'textDecoration',
};

Set<String> _tokenNames(Iterable<String> keys) => {
  for (final key in keys) ...[
    ..._tokensOf[key] ?? [key],
    if (_typographyKeys.contains(key)) 'typography',
  ],
};

/// What can be transferred from [shape].
Json extractProps(Shape shape) {
  final json = shape.json;
  final isText = shape.type == ShapeType.text;
  final props = <String, dynamic>{
    for (final key in [..._look, ..._item])
      // For texts, the color is on the letters.
      if (!(isText && key == 'fills')) key: ?json[key],
    if (shape.hasLayout)
      for (final key in _layout) key: ?_emptied(key, json[key]),
  };
  if (isText) {
    void add(Json node, List<String> keys) {
      for (final key in keys) {
        if (node[key] != null) props.putIfAbsent(key, () => node[key]);
      }
    }

    final content = asJson(json['content']) ?? const {};
    add(content, _textRoot);
    for (final set in asJsonList(content['children'])) {
      for (final paragraph in asJsonList(set['children'])) {
        add(paragraph, _textParagraph);
        for (final leaf in asJsonList(paragraph['children'])) {
          add(leaf, _textSpan);
        }
      }
    }
  }
  final names = _tokenNames(props.keys);
  final tokens = {
    for (final MapEntry(:key, :value)
        in (asJson(json['appliedTokens']) ?? const {}).entries)
      if (names.contains(key)) key: value,
  };
  return {...props, if (tokens.isNotEmpty) 'appliedTokens': tokens};
}

/// Cells of a grid without the shapes in them.
Object? _emptied(String key, Object? value) => key != 'layoutGridCells'
    ? value
    : {
        for (final MapEntry(key: id, value: cell)
            in (asJson(value) ?? const {}).entries)
          id: {...?asJson(cell), 'shapes': const <String>[]},
      };

/// A shape that carries exactly [props], so that they can be brought into
/// another file like copied shapes.
Shape carrierOf(Json props, String id) {
  Json only(List<String> keys) => {for (final key in keys) key: ?props[key]};
  final span = only(_textSpan);
  final isText = span.keys.any((key) => key != 'fills');
  return Shape({
    'id': id,
    'name': tr('Properties'),
    'type': isText
        ? 'text'
        : props['layout'] != null
        ? 'frame'
        : 'rect',
    'parentId': kRootId,
    'frameId': kRootId,
    ...only([..._look, ..._item, ..._layout]),
    'appliedTokens': ?props['appliedTokens'],
    if (isText) ...{
      'fills': const <Json>[],
      'content': {
        'type': 'root',
        ...only(_textRoot),
        'children': [
          {
            'type': 'paragraph-set',
            'children': [
              {
                'type': 'paragraph',
                ...only(_textParagraph),
                'children': [
                  {...span, 'text': ' '},
                ],
              },
            ],
          },
        ],
      },
    },
  });
}

/// Applies [props] to the shapes [ids]. Each takes what fits its kind.
PenpotPage withProps(PenpotPage page, Iterable<String> ids, Json props) {
  var next = page;
  for (final id in ids) {
    final shape = next[id];
    if (shape == null) continue;
    final isGrid = props['layout'] == 'grid';
    final layout = <String, dynamic>{
      for (final key in _item) key: ?props[key],
      // In copies the children lie as the template wants.
      if (shape.type == ShapeType.frame &&
          !shape.isVariantContainer &&
          !(isGrid && shape.isCopy))
        for (final key in _layout) key: ?props[key],
    };
    // Only a layout can follow its content, and only what lies in one can fill
    // the space.
    final hasLayout = shape.hasLayout || layout['layout'] != null;
    final isInLayout = next[shape.parentId]?.hasLayout ?? false;
    layout.removeWhere(
      (key, value) =>
          (value == 'auto' && !hasLayout) || (value == 'fill' && !isInLayout),
    );
    next = withLayoutAttrs(next, [id], layout);

    var patched = next[id]!;
    final isText = shape.type == ShapeType.text;
    final look = [
      for (final key in _look)
        if (props[key] != null && !(isText && key == 'fills')) key,
    ];
    for (final key in look) {
      patched = patched.patched({key: props[key]}, touch: syncGroups[key]);
    }
    final text = [
      if (isText)
        for (final key in [..._textRoot, ..._textParagraph, ..._textSpan])
          if (props[key] != null) key,
    ];
    if (text.isNotEmpty) {
      Json merged(Json node, List<String> keys) => {
        ...node,
        for (final key in keys) key: ?props[key],
      };
      final content = asJson(patched.json['content']) ?? emptyTextContent;
      patched = fitText(
        withContent(
          patched,
          merged(
            mapTextNodes(
              content,
              (node) => merged(
                node,
                node['children'] == null ? _textSpan : _textParagraph,
              ),
            ),
            _textRoot,
          ),
        ),
      );
    }

    // A token only goes along with the value it determines.
    final names = _tokenNames([...look, ...layout.keys, ...text]);
    final mine = asJson(patched.json['appliedTokens']) ?? const {};
    final theirs = asJson(props['appliedTokens']) ?? const {};
    final tokens = {
      for (final MapEntry(:key, :value) in mine.entries)
        if (!names.contains(key)) key: value,
      for (final MapEntry(:key, :value) in theirs.entries)
        if (names.contains(key)) key: value,
    };
    if (!sameJson(tokens, mine)) {
      patched = tokens.isEmpty
          ? patched.patched(const {}, remove: const ['appliedTokens'])
          : patched.patched({'appliedTokens': tokens});
    }
    next = next.withShapes({id: patched});
  }
  return next;
}
