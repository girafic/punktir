/// Checks and translates what a plugin sends, after `parser.cljs` and Penpot's
/// schemas. Everything invalid becomes [NotValid].
library;

import '../../editor/paint_edit.dart';
import '../../editor/shape_factory.dart';
import '../../format/json_utils.dart';
import 'wire.dart';

// --- Numbers and words ------------------------------------------------------

/// Largest number that Penpot allows in files, `max-safe-int`.
const double _safeNumber = 2147483647;

bool isSafeNumber(Object? value, {double min = -_safeNumber}) =>
    value is num && value.isFinite && value >= min && value <= _safeNumber;

bool isSafeInt(Object? value, {double min = -_safeNumber}) =>
    isSafeNumber(value, min: min) && (value! as num) % 1 == 0;

double needNumber(
  String code,
  Object? value, {
  double min = -_safeNumber,
  double max = _safeNumber,
}) => isSafeNumber(value, min: min) && (value! as num) <= max
    ? (value as num).toDouble()
    : throw NotValid(code, value);

/// Integer between [min] and [max], both included.
int needInt(
  String code,
  Object? value, {
  double min = -_safeNumber,
  num max = _safeNumber,
}) => isSafeInt(value, min: min) && (value! as num) <= max
    ? (value as num).toInt()
    : throw NotValid(code, value);

bool needBool(String code, Object? value) =>
    value is bool ? value : throw NotValid(code, value);

String needText(String code, Object? value) =>
    value is String ? value : throw NotValid(code, value);

String needOneOf(String code, Object? value, Set<String> allowed) =>
    value is String && allowed.contains(value)
    ? value
    : throw NotValid(code, value);

/// Integers without a decimal place, otherwise the file says `10.0`.
num plainNumber(num value) =>
    value is double && value % 1 == 0 && value.abs() < 1e15
    ? value.toInt()
    : value;

final RegExp _uuid = RegExp(
  r'^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$',
  caseSensitive: false,
);

bool isUuid(Object? value) => value is String && _uuid.hasMatch(value);

final RegExp _hexColor = RegExp(r'^#[0-9a-f]{6}$');

bool _isHex(Object? value) => value is String && _hexColor.hasMatch(value);

bool _isShare(Object? value) => value is num && value >= 0 && value <= 1;

/// Number as text, the way it is on texts, between [min] and [max].
String needTextNumber(String code, Object? value, double min, double max) {
  final text = describeValue(value ?? '').trim();
  final number = RegExp(r'^-?(?:[0-9]+(?:\.[0-9]*)?|\.[0-9]+)$').hasMatch(text)
      ? double.tryParse(text)
      : null;
  return number != null && number >= min && number <= max
      ? text
      : throw NotValid(code, value);
}

// --- Colors -----------------------------------------------------------------

Object? _lower(Object? value) => value is String ? value.toLowerCase() : value;

/// Only [keys] from [value], without gaps.
Json _pick(Json value, List<String> keys) => {
  for (final key in keys)
    if (value[key] case final item?)
      key: item is num ? plainNumber(item) : item,
};

Json parseGradient(String code, Object? value) {
  final source = asJson(value);
  if (source == null) throw NotValid(code, value);
  final result = {
    ..._pick(source, const [
      'type',
      'startX',
      'startY',
      'endX',
      'endY',
      'width',
    ]),
    'stops': [
      for (final stop in asJsonList(source['stops']))
        {
          ..._pick(stop, const ['color', 'opacity', 'offset']),
          'color': _lower(stop['color']),
        },
    ],
  };
  final stops = result['stops']! as List<Json>;
  final valid =
      const {'linear', 'radial'}.contains(result['type']) &&
      const [
        'startX',
        'startY',
        'endX',
        'endY',
        'width',
      ].every((key) => isSafeNumber(result[key])) &&
      stops.isNotEmpty &&
      stops.every(
        (stop) =>
            _isHex(stop['color']) &&
            _isShare(stop['offset']) &&
            (stop['opacity'] == null || _isShare(stop['opacity'])),
      );
  return valid ? result : throw NotValid(code, value);
}

Json parseImage(String code, Object? value) {
  final source = value is PluginRef && value.kind == 'image'
      ? value.data
      : asJson(value);
  if (source == null ||
      !isUuid(source['id']) ||
      !isSafeNumber(source['width']) ||
      !isSafeNumber(source['height'])) {
    throw NotValid(code, value);
  }
  return {
    'keepAspectRatio': true,
    ..._pick(source, const [
      'id',
      'name',
      'width',
      'height',
      'mtype',
      'keepAspectRatio',
    ]),
  };
}

/// The part of a fill or stroke that describes the color. Exactly one of color,
/// gradient and image must be there.
Json _parsePaint(String code, Json source, String prefix) {
  final gradient = source['${prefix}ColorGradient'];
  final image = source['${prefix}Image'];
  final color = _lower(source['${prefix}Color']);
  final opacity = source['${prefix}Opacity'];
  final refs = [
    for (final key in ['${prefix}ColorRefFile', '${prefix}ColorRefId'])
      if (source[key] case final ref? when ref != '') (key, ref),
  ];
  if ([gradient, image, color].nonNulls.length != 1 ||
      color != null && !_isHex(color) ||
      opacity != null && !_isShare(opacity) ||
      refs.any((ref) => !isUuid(ref.$2))) {
    throw NotValid(code, source);
  }
  return {
    '${prefix}Color': ?color,
    '${prefix}Opacity': plainNumber(opacity as num? ?? 1),
    if (gradient != null)
      '${prefix}ColorGradient': parseGradient(code, gradient),
    if (image != null) '${prefix}Image': parseImage(code, image),
    for (final (key, id) in refs) key: id,
  };
}

/// Penpot accepts at most this many fills per layer.
const int _mostFills = 8;

List<Json> parseFills(String code, Object? value) {
  if (value is! List ||
      value.length > _mostFills ||
      value.any((item) => item is! Map)) {
    throw NotValid(code, value);
  }
  return [
    for (final fill in asJsonList(value)) _parsePaint(code, fill, 'fill'),
  ];
}

const List<String> strokeSides = [
  'strokeWidthTop',
  'strokeWidthRight',
  'strokeWidthBottom',
  'strokeWidthLeft',
];

const Set<String> _strokeStyles = {'solid', 'dotted', 'dashed', 'mixed'};
const Set<String> _strokeAlignments = {'center', 'inner', 'outer'};
const Set<String> _strokeCaps = {
  'round',
  'square',
  'line-arrow',
  'triangle-arrow',
  'square-marker',
  'circle-marker',
  'diamond-marker',
};

const String perSideMessage =
    'Per-side stroke widths are only supported on rectangles and boards';

/// [allowsSides] says whether every side can have a width of its own.
List<Json> parseStrokes(
  String code,
  Object? value, {
  required bool allowsSides,
}) {
  if (value is! List || value.any((item) => item is! Map)) {
    throw NotValid(code, value);
  }
  return [
    for (final source in asJsonList(value))
      _parseStroke(code, source, allowsSides: allowsSides),
  ];
}

Json _parseStroke(String code, Json source, {required bool allowsSides}) {
  bool allowed(String key, Set<String> values) =>
      source[key] == null || values.contains(source[key]);
  if (![
        'strokeWidth',
        ...strokeSides,
      ].every((k) => source[k] == null || isSafeNumber(source[k], min: 0)) ||
      !allowed('strokeStyle', _strokeStyles) ||
      !allowed('strokeAlignment', _strokeAlignments) ||
      !allowed('strokeCapStart', _strokeCaps) ||
      !allowed('strokeCapEnd', _strokeCaps)) {
    throw NotValid(code, source);
  }
  var stroke = <String, dynamic>{
    ..._parsePaint(code, source, 'stroke'),
    'strokeStyle': source['strokeStyle'] ?? 'solid',
    'strokeAlignment': source['strokeAlignment'] ?? 'center',
    'strokeCapStart': ?source['strokeCapStart'],
    'strokeCapEnd': ?source['strokeCapEnd'],
  };
  final width = source['strokeWidth'] as num?;
  stroke = withStrokeWidth(stroke, (width ?? 1).toDouble());
  final own = {
    for (final side in strokeSides)
      if (source[side] case final num value) side: value.toDouble(),
  };
  if ({
        for (final side in strokeSides) own[side] ?? (width ?? 1).toDouble(),
      }.length ==
      1) {
    return withStrokeWidth(
      stroke,
      own[strokeSides.first] ?? (width ?? 1).toDouble(),
    );
  }
  if (!allowsSides) throw NotValid(code, perSideMessage);
  for (final MapEntry(key: side, :value) in own.entries) {
    stroke = withStrokeSide(stroke, side, value);
  }
  return stroke;
}

/// Color the way it is on shadows and guides.
Json parseColor(String code, Object? value) {
  final source = asJson(value);
  if (source == null) throw NotValid(code, value);
  final id = source['id'] ?? source['refId'];
  final file = source['fileId'] ?? source['refFile'];
  final color = _lower(source['color']);
  final opacity = source['opacity'];
  final kinds = [color, source['gradient'], source['image']].nonNulls;
  if (kinds.length != 1 ||
      color != null && !_isHex(color) ||
      opacity != null && !_isShare(opacity) ||
      id != null && id != '' && !isUuid(id) ||
      file != null && file != '' && !isUuid(file)) {
    throw NotValid(code, value);
  }
  return {
    'color': ?color,
    if (opacity is num) 'opacity': plainNumber(opacity),
    if (source['gradient'] case final gradient?)
      'gradient': parseGradient(code, gradient),
    if (source['image'] case final image?) 'image': parseImage(code, image),
    if (id != null && id != '') 'refId': id,
    if (file != null && file != '') 'refFile': file,
  };
}

/// Fill, stroke or color for a plugin. An image in it is an object there that
/// can fetch its content.
Json showPaint(Json paint) => {
  for (final MapEntry(:key, :value) in paint.entries)
    key: key == 'image' || key == 'fillImage' || key == 'strokeImage'
        ? imageRef(value)
        : value,
};

/// Image [value] the way it is on fills.
PluginRef? imageRef(Object? value) {
  final image = asJson(value);
  return image == null
      ? null
      : PluginRef('image', {'i': image['id'], ...image});
}

/// Color for a plugin. The references exist there under two names.
Json? showColor(Object? value) {
  final color = asJson(value);
  if (color == null) return null;
  final id = color['refId'] ?? color['id'];
  final file = color['refFile'] ?? color['fileId'];
  return {
    ...showPaint(color),
    'id': ?id,
    'fileId': ?file,
    'refId': ?id,
    'refFile': ?file,
  };
}

// --- Effects ----------------------------------------------------------------

List<Json> parseShadows(String code, Object? value) {
  if (value is! List) throw NotValid(code, value);
  return [for (final item in value) _parseShadow(code, item)];
}

Json _parseShadow(String code, Object? value) {
  final source = asJson(value);
  if (source == null) throw NotValid(code, value);
  final shadow = {
    'id': newId(),
    'style': 'drop-shadow',
    'offsetX': 4,
    'offsetY': 4,
    'blur': 4,
    'spread': 0,
    'hidden': false,
    ..._pick(source, const [
      'style',
      'offsetX',
      'offsetY',
      'blur',
      'spread',
      'hidden',
    ]),
    if (isUuid(source['id'])) 'id': source['id'],
    'color': source['color'] == null
        ? const {'color': '#000000', 'opacity': 0.2}
        : parseColor(code, source['color']),
  };
  final valid =
      const {'drop-shadow', 'inner-shadow'}.contains(shadow['style']) &&
      const [
        'offsetX',
        'offsetY',
        'spread',
      ].every((key) => isSafeNumber(shadow[key])) &&
      isSafeNumber(shadow['blur'], min: 0) &&
      shadow['hidden'] is bool;
  return valid ? shadow : throw NotValid(code, value);
}

Json parseBlur(String code, Object? value, {required String type}) {
  final source = asJson(value);
  if (source == null ||
      source['value'] != null && !isSafeNumber(source['value'], min: 0) ||
      source['hidden'] != null && source['hidden'] is! bool) {
    throw NotValid(code, value);
  }
  return {
    'id': isUuid(source['id']) ? source['id'] : newId(),
    'type': type,
    'value': plainNumber(source['value'] as num? ?? 4),
    'hidden': source['hidden'] ?? false,
  };
}

Json parseExport(String code, Object? value) {
  final source = asJson(value);
  final scale = source?['scale'] ?? 1;
  final suffix = source?['suffix'] ?? '';
  final skips = source?['skipChildren'] ?? false;
  if (source == null ||
      !const {'png', 'jpeg', 'webp', 'svg', 'pdf'}.contains(source['type']) ||
      !isSafeNumber(scale) ||
      (scale as num) <= 0 ||
      suffix is! String ||
      skips is! bool) {
    throw NotValid(code, value);
  }
  return {
    'type': source['type'],
    'scale': plainNumber(scale),
    'suffix': suffix,
    'skipChildren': skips,
  };
}

/// Guides of a board.
List<Json> parseBoardGuides(String code, Object? value) {
  if (value is! List) throw NotValid(code, value);
  return [for (final item in value) _parseBoardGuide(code, item)];
}

Json _parseBoardGuide(String code, Object? value) {
  final source = asJson(value);
  final params = asJson(source?['params']);
  final type = source?['type'];
  if (params == null ||
      source?['display'] is! bool ||
      !const {'column', 'row', 'square'}.contains(type)) {
    throw NotValid(code, value);
  }
  final square = type == 'square';
  final color = parseColor(code, params['color']);
  bool fits(String key, {double min = -_safeNumber}) =>
      params[key] == null || isSafeNumber(params[key], min: min);
  if (color['color'] == null ||
      !fits('size', min: square ? 0.01 : 1) ||
      !fits('margin') ||
      !fits('itemLength') ||
      !fits('gutter') ||
      params['type'] != null &&
          !const {
            'stretch',
            'left',
            'center',
            'right',
          }.contains(params['type'])) {
    throw NotValid(code, value);
  }
  return {
    'type': type,
    'display': source!['display'],
    'params': {
      'color': {'color': color['color'], 'opacity': color['opacity'] ?? 1},
      ..._pick(
        params,
        square
            ? const ['size']
            : const ['type', 'size', 'margin', 'itemLength', 'gutter'],
      ),
    },
  };
}

// --- Other ------------------------------------------------------------------

/// `padding-type-for` and `margin-type-for`: equal opposite sides mean simple.
String sidesType(Json sides, String prefix) {
  double of(int i) => doubleOr(sides['$prefix$i'], 0);
  bool same(double a, double b) => (a - b).abs() < 1e-5;
  return same(of(1), of(3)) && same(of(2), of(4)) ? 'simple' : 'multiple';
}

/// The path of a name in groups, `normalize-path-name`: without empty parts,
/// with exactly one space around every slash.
String? cleanPathName(Object? value) {
  if (value is! String || value.trim().endsWith('/')) return null;
  final parts = [
    for (final part in value.split('/'))
      if (part.trim() case final name when name.isNotEmpty) name,
  ];
  return parts.isEmpty ? null : parts.join(' / ');
}
