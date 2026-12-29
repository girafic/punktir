import 'dart:convert';

import '../editor/components.dart';
import '../editor/structure.dart';
import '../model/document.dart';
import '../model/path_data.dart';
import '../model/shape.dart';
import 'json_utils.dart';
import 'transit.dart';

/// Penpot reads at most this many characters when pasting.
const int penpotClipboardLimit = 16 * 1024 * 1024;

/// Writes [ids] on [page] the way Penpot in the browser stores copied shapes.
/// They can be pasted there afterwards. Counterpart of `readPenpotClipboard`
/// and of `copy-selected` in Penpot.
///
/// [newId] provides an ID for the origin if there are images: Penpot does not
/// load any from its own file, but they could be missing there.
String writePenpotClipboard(
  PenpotDocument document,
  PenpotPage page,
  Set<String> ids, {
  required String Function() newId,
}) {
  final roots = inPaintOrder(page, ids);
  final origin = page[_commonBoard(page, roots)]?.selrect.topLeft;
  final shapes = [
    for (final root in roots)
      for (final shape in page.subtreeOf(root.id))
        origin == null ? shape : shape.translated(-origin.dx, -origin.dy),
  ];
  final writer = _ShapeWriter();
  final objects = {
    for (final shape in shapes) '~u${shape.id}': writer.shape(shape),
  };

  final images = writer.imagesFrom(document);
  final properties = <String, Object?>{};
  for (final shape in shapes) {
    final id = '${shape.json['componentId']}';
    if (!shape.isMainComponent || shape.json['variantId'] == null) continue;
    final entry = libraryComponent(document, page.fileId, id);
    properties['~u$id'] = [
      for (final property in asJsonList(entry?['variantProperties']))
        {
          '~:name': transitText('${property['name']}'),
          '~:value': transitText('${property['value'] ?? ''}'),
        },
    ];
  }

  return jsonEncode({
    '~:type': '~:copied-shapes',
    ..._about(document, page),
    '~:file-id': '~u${images.isEmpty ? page.fileId : newId()}',
    '~:selected': {
      '~#ordered-set': [for (final root in roots) '~u${root.id}'],
    },
    '~:objects': objects,
    '~:images': {'~#set': images},
    if (properties.isNotEmpty) '~:variant-properties': properties,
  });
}

/// Writes the properties [props] of a shape on [page] the way Penpot stores
/// them after “Copy properties”, see `extractProps`.
String writePenpotProps(PenpotDocument document, PenpotPage page, Json props) {
  final writer = _ShapeWriter();
  return jsonEncode({
    '~:type': '~:copied-props',
    ..._about(document, page),
    '~:props': writer.attributes(props),
    '~:images': {'~#set': writer.imagesFrom(document)},
  });
}

/// Writes a part of a path, like Penpot when copying points.
String writePenpotNodes(PathData path) => jsonEncode({
  '~:type': '~:copied-path-content',
  '~:content': {'~#penpot/path-data': transitBytes(pathToBytes(path))},
});

/// Writes [text], and [content] with its styles the way Penpot does when copying
/// inside a text: hidden in the HTML, in an attribute that every browser keeps.
/// [fileId] and [teamId] tell where it comes from.
String writePenpotText(
  String text,
  Json content, {
  required String fileId,
  String? teamId,
}) {
  final payload = jsonEncode({
    '~:type': '~:copied-text',
    '~:version': 1,
    '~:file-id': '~u$fileId',
    if (teamId != null) '~:team-id': '~u$teamId',
    '~:content': _ShapeWriter()._text(content),
  });
  final words = const HtmlEscape(
    HtmlEscapeMode.element,
  ).convert(text).replaceAll('\n', '<br>');
  return '<meta charset="utf-8">'
      '<span data-penpot-text="${base64Encode(utf8.encode(payload))}"></span>'
      '$words';
}

Json _about(PenpotDocument document, PenpotPage page) => {
  // Penpot does not ask for more, and it rejects what a file does not know.
  '~:features': {
    '~#set': ['components/v2'],
  },
  '~:version': document.jsonOf('files/${page.fileId}.json')?['version'] ?? 67,
};

/// The innermost board that holds all [roots].
String _commonBoard(PenpotPage page, List<Shape> roots) {
  List<String> boardsAbove(Shape shape) => [
    for (final above in page.ancestorsOf(shape.id))
      if (above.type == ShapeType.frame) above.id,
  ];
  final others = [for (final root in roots.skip(1)) boardsAbove(root).toSet()];
  return boardsAbove(roots.first)
          .where((id) => others.every((boards) => boards.contains(id)))
          .firstOrNull ??
      kRootId;
}

/// Converts the JSON from the file format into Penpot's types. There almost
/// everything is text, here IDs, keywords, points and outlines are
/// distinguished.
class _ShapeWriter {
  /// All images in use by ID.
  final Map<String, Json> images = {};

  static const Set<String> _ids = {
    'id',
    'parentId',
    'frameId',
    'pageId',
    'shapes',
    'componentId',
    'componentFile',
    'shapeRef',
    'variantId',
    'fillColorRefId',
    'fillColorRefFile',
    'strokeColorRefId',
    'strokeColorRefFile',
    'refId',
    'refFile',
    'typographyRefId',
    'typographyRefFile',
    'destination',
    'positionRelativeTo',
  };

  static const Set<String> _keywords = {
    'type',
    'style',
    'blendMode',
    'growType',
    'boolType',
    'constraintsH',
    'constraintsV',
    'strokeStyle',
    'strokeAlignment',
    'strokeCapStart',
    'strokeCapEnd',
    'layout',
    'layoutFlexDir',
    'layoutGridDir',
    'layoutGapType',
    'layoutWrapType',
    'layoutPaddingType',
    'layoutJustifyContent',
    'layoutJustifyItems',
    'layoutAlignContent',
    'layoutAlignItems',
    'layoutItemMarginType',
    'layoutItemHSizing',
    'layoutItemVSizing',
    'layoutItemAlignSelf',
    'position',
    'alignSelf',
    'justifySelf',
    'eventType',
    'actionType',
    'overlayPosType',
    'animationType',
    'easing',
    'direction',
    'way',
  };

  /// Measures that Penpot only accepts from zero on. Rounding errors are
  /// slightly below.
  static const Set<String> _positive = {
    'r1',
    'r2',
    'r3',
    'r4',
    'p1',
    'p2',
    'p3',
    'p4',
    'rowGap',
    'columnGap',
    'layoutItemMinW',
    'layoutItemMaxW',
    'layoutItemMinH',
    'layoutItemMaxH',
    'strokeWidth',
    'strokeWidthTop',
    'strokeWidthRight',
    'strokeWidthBottom',
    'strokeWidthLeft',
    'blur',
    'value',
  };

  // Penpot checks these values strictly, nothing unknown may be included.
  static const Set<String> _fillKeys = {
    'fillColor',
    'fillOpacity',
    'fillColorRefId',
    'fillColorRefFile',
    'fillColorGradient',
    'fillImage',
  };
  static const Set<String> _strokeKeys = {
    'strokeColor',
    'strokeOpacity',
    'strokeColorRefId',
    'strokeColorRefFile',
    'strokeColorGradient',
    'strokeImage',
    'strokeStyle',
    'strokeWidth',
    'strokeWidthTop',
    'strokeWidthRight',
    'strokeWidthBottom',
    'strokeWidthLeft',
    'strokeDash',
    'strokeGap',
    'strokeAlignment',
    'strokeCapStart',
    'strokeCapEnd',
    'hidden',
  };
  static const Set<String> _gradientKeys = {
    'type',
    'startX',
    'startY',
    'endX',
    'endY',
    'width',
    'stops',
  };
  static const Set<String> _imageKeys = {
    'id',
    'name',
    'width',
    'height',
    'mtype',
    'keepAspectRatio',
    'transform',
  };

  static final RegExp _uuid = RegExp(
    r'^[0-9a-f]{8}(-[0-9a-f]{4}){3}-[0-9a-f]{12}$',
    caseSensitive: false,
  );

  Json shape(Shape shape) => {
    '~#shape': _map(_withOutline(shape), (key, value) {
      switch (key) {
        // Penpot recalculates this after pasting.
        case 'positionData' || 'boolContent':
          return null;
        case 'content':
          return switch (shape.type) {
            ShapeType.text => _text(asJson(value)),
            ShapeType.svgRaw => _svgNode(value),
            _ => {
              '~#penpot/path-data': transitBytes(
                pathToBytes(PathData.parse(value)),
              ),
            },
          };
        case 'svgAttrs':
          return _plain(value);
        case 'svgDefs':
          return {
            for (final MapEntry(key: id, value: node)
                in (asJson(value) ?? const {}).entries)
              transitText(id): _svgNode(node),
          };
        case 'appliedTokens':
          return _plain(_tokens(asJson(value)));
        case 'pluginData':
          return {
            for (final MapEntry(key: plugin, value: data)
                in (asJson(value) ?? const {}).entries)
              '~:$plugin': {
                for (final MapEntry(:key, :value)
                    in (asJson(data) ?? const {}).entries)
                  transitText(key): transitText('$value'),
              },
          };
        default:
          return _value(key, value);
      }
    }),
  };

  Json attributes(Json props) => _map(
    props,
    (key, value) => key == 'appliedTokens'
        ? _plain(_tokens(asJson(value)))
        : _value(key, value),
  );

  /// The images in use with their content.
  List<Json> imagesFrom(PenpotDocument document) => [
    for (final MapEntry(key: id, value: json) in images.entries)
      if (document.entries[document.mediaToObject[id]] case final bytes?)
        {
          ...image(json)!,
          '~:data':
              'data:${json['mtype'] ?? 'image/png'};base64,'
              '${base64Encode(bytes)}',
        },
  ];

  /// Boolean shapes from old files have their outline elsewhere.
  static Json _withOutline(Shape shape) =>
      shape.type == ShapeType.boolean && shape.json['content'] == null
      ? {...shape.json, 'content': shape.pathData!.toJson()}
      : shape.json;

  /// [json] with keywords instead of text as keys, without empty things.
  static Json _map(
    Json json,
    Object? Function(String key, Object value) write,
  ) {
    final result = <String, dynamic>{};
    for (final MapEntry(:key, :value) in json.entries) {
      if (value == null) continue;
      final written = write(key, value as Object);
      if (written != null) result[transitKey(key)] = written;
    }
    return result;
  }

  static Object? _uuidOf(Object value) =>
      value is String && _uuid.hasMatch(value) ? '~u$value' : null;

  Object? _value(String key, Object value) {
    if (_ids.contains(key)) {
      return value is List
          ? [for (final id in value) ?_uuidOf(id as Object)]
          : _uuidOf(value);
    }
    switch (key) {
      case 'touched':
        return {
          '~#set': [for (final group in asStringList(value)) '~:$group'],
        };
      case 'points':
        return [for (final point in asJsonList(value)) _record('point', point)];
      case 'overlayPosition':
        return _record('point', asJson(value));
      case 'selrect':
        return _record('rect', asJson(value));
      case 'transform' || 'transformInverse':
        return _record('matrix', asJson(value));
      case 'fills':
        return _paints(value, 'fill', _fillKeys);
      case 'strokes':
        return _paints(value, 'stroke', _strokeKeys);
      case 'shadow':
        return [
          for (final shadow in asJsonList(value))
            {
              // Penpot asks for these three even if they are empty.
              '~:id': null,
              '~:hidden': false,
              '~:spread': 0,
              ..._map(shadow, _value),
            },
        ];
      case 'gradient' || 'fillColorGradient' || 'strokeColorGradient':
        final gradient = _only(asJson(value), _gradientKeys);
        return gradient == null ? null : _map(gradient, _value);
      case 'image' || 'metadata' || 'fillImage' || 'strokeImage':
        final json = asJson(value);
        if (json != null) images['${json['id']}'] = json;
        return image(json);
      case 'layoutGridCells':
        return {
          for (final MapEntry(key: id, value: cell)
              in (asJson(value) ?? const {}).entries)
            if (_uuidOf(id) case final id?)
              if (asJson(cell) case final json?) '$id': _map(json, _value),
        };
    }
    return switch (value) {
      String() => _keywords.contains(key) ? '~:$value' : transitText(value),
      List() => [
        for (final item in value)
          if (item != null) _value(key, item as Object),
      ],
      Map() => _map(asJson(value)!, _value),
      num() when value < 0 && _positive.contains(key) => 0,
      _ => value,
    };
  }

  static Json? _record(String tag, Json? json) => json == null
      ? null
      : {'~#$tag': _map(json, (key, value) => asDouble(value) ?? 0)};

  static Json? _only(Json? json, Set<String> keys) => json == null
      ? null
      : {
          for (final MapEntry(:key, :value) in json.entries)
            if (keys.contains(key)) key: value,
        };

  /// The crop of an image is called `transform` too, but is not a matrix.
  static Json? image(Json? json) {
    final known = _only(json, _imageKeys);
    if (known == null || _uuidOf('${known['id']}') == null) return null;
    return _map(
      known,
      (key, value) => switch (value) {
        String() => key == 'id' ? '~u$value' : transitText(value),
        Map() => _map(asJson(value)!, (_, number) => number),
        _ => value,
      },
    );
  }

  /// Fills or strokes. In Penpot each has exactly one color, one gradient or
  /// one image. If old files contain more, what is visible counts.
  List<Json> _paints(Object value, String prefix, Set<String> keys) {
    final result = <Json>[];
    for (final paint in asJsonList(value)) {
      final known = _only(paint, keys)!
        ..removeWhere((_, value) => value == null);
      final sources = [
        '${prefix}Image',
        '${prefix}ColorGradient',
        '${prefix}Color',
      ];
      final source = sources.where(known.containsKey).firstOrNull;
      if (source == null) continue;
      for (final other in sources) {
        if (other != source) known.remove(other);
      }
      if (const {'none', 'svg'}.contains(known['strokeStyle'])) {
        known['strokeStyle'] = 'solid';
      }
      result.add(_map(known, _value));
    }
    return result;
  }

  /// Font values that Penpot wants as text, even for numbers.
  static const Set<String> _fontKeys = {
    'fontFamily',
    'fontSize',
    'fontStyle',
    'fontWeight',
    'direction',
    'textDecoration',
    'textTransform',
  };

  Json? _text(Json? node) {
    if (node == null) return null;
    // The color used to be directly on the text.
    final hasFills = asJsonList(node['fills']).isNotEmpty;
    final old = _only(node, _fillKeys)!;
    final json = {
      for (final MapEntry(:key, :value) in node.entries)
        if (!_fillKeys.contains(key)) key: value,
      if (!hasFills && old.isNotEmpty) 'fills': [old],
    };
    return _map(json, (key, value) {
      if (key == 'children') {
        return [for (final child in asJsonList(value)) ?_text(child)];
      }
      if (key == 'fills') return _value(key, value);
      if (key != 'id' && _ids.contains(key)) return _uuidOf(value);
      if (!_fontKeys.contains(key)) return _plain(value);
      final text = '$value';
      return text.trim().isEmpty ? null : transitText(text);
    });
  }

  static Object? _svgNode(Object? node) {
    final json = asJson(node);
    if (json == null) return node is String ? transitText(node) : null;
    return _map(
      json,
      (key, value) => switch (key) {
        'tag' => '~:$value',
        'content' =>
          value is List
              ? [for (final child in value) ?_svgNode(child)]
              : transitText('$value'),
        _ => _plain(value),
      },
    );
  }

  static Object? _plain(Object? value) => switch (value) {
    null => null,
    String() => transitText(value),
    List() => [for (final item in value) ?_plain(item)],
    Map() => _map(asJson(value)!, (_, value) => _plain(value)),
    _ => value,
  };

  /// In new files, the stroke width has one token per side.
  static Json? _tokens(Json? tokens) {
    final width = tokens?['strokeWidth'];
    if (width == null) return tokens;
    return {
      for (final side in const ['Top', 'Right', 'Bottom', 'Left'])
        'strokeWidth$side': width,
      ...tokens!,
    }..remove('strokeWidth');
  }
}
