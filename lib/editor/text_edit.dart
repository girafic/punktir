import 'dart:math' as math;

import '../format/json_utils.dart';
import '../model/shape.dart';
import '../render/font_requests.dart';
import '../render/text_layout.dart';
import 'shape_factory.dart';

/// Plain text of a text shape, paragraphs separated by line breaks.
String plainText(Shape shape) => plainContent(asJson(shape.json['content']));

/// Like [plainText], directly from the text tree.
String plainContent(Json? content) => _plain(_paragraphsOf(content));

/// Adjusts texts that determine their own size. The top left corner stays.
Shape fitText(Shape shape) {
  if (shape.type != ShapeType.text) return shape;
  final growType = shape.json['growType'];
  if (growType != 'auto-width' && growType != 'auto-height') return shape;
  final content = shape.json['content'];
  // Ask for all of them, not only up to the first one missing.
  final missing = FontRequests.cutsIn(content).map(FontRequests.want).toList();
  if (missing.contains(true)) {
    FontRequests.provisional[shape.id] = content;
  } else {
    FontRequests.provisional.remove(shape.id);
  }
  final size = TextLayout.measure(shape);
  if (size == shape.selrect.size) return shape;
  return shape.withLocalRect(
    shape.selrect.topLeft & size,
    growType: growType as String,
  );
}

/// Replaces the text in [content] and keeps the styles.
///
/// Start and end are compared, only the middle is exchanged. While typing, this
/// is exactly the position at the cursor. New text takes the style of the
/// character before it, at the start of a paragraph that of the previous first
/// character.
Json editContent(Json content, String text) {
  final old = _paragraphsOf(content);
  final before = _plain(old);
  if (text == before) return content;

  final shorter = math.min(before.length, text.length);
  var head = 0;
  while (head < shorter && before.codeUnitAt(head) == text.codeUnitAt(head)) {
    head++;
  }
  // Do not cut in the middle of an emoji.
  if (_splitsPair(before, head) || _splitsPair(text, head)) head--;
  var tail = 0;
  while (tail < shorter - head &&
      before.codeUnitAt(before.length - 1 - tail) ==
          text.codeUnitAt(text.length - 1 - tail)) {
    tail++;
  }
  if (_splitsPair(before, before.length - tail) ||
      _splitsPair(text, text.length - tail)) {
    tail--;
  }

  return _replaceRange(
    content,
    old,
    head,
    before.length - tail,
    text.substring(head, text.length - tail),
    _styleAt(old, head),
  );
}

/// Replaces every hit of [pattern] in [content]. The new text takes the style
/// of the first replaced character. Without a hit, [content] itself comes back.
Json replaceInContent(Json content, RegExp pattern, String replacement) {
  var next = content;
  final matches = pattern.allMatches(plainContent(content)).toList();
  // From the end, so the positions before are still right.
  for (final match in matches.reversed) {
    if (match.start == match.end) continue;
    final old = _paragraphsOf(next);
    next = _replaceRange(
      next,
      old,
      match.start,
      match.end,
      replacement,
      _styleAt(old, match.start + 1),
    );
  }
  return next;
}

/// Puts [pasted], a text tree with its own styles, in the place of the
/// characters from [start] to [end].
///
/// As in Penpot, the first paragraph keeps the attributes of the one it goes
/// into. The others bring their own.
Json pasteContent(Json content, int start, int end, Json pasted) {
  final old = _paragraphsOf(content);
  return _build(
    content,
    _join(
      _join(_slice(old, 0, start), _paragraphsOf(pasted)),
      _slice(old, end, _plain(old).length),
    ),
    _styleAt(old, start),
  );
}

/// Several text trees below each other, in the first one.
Json joinContents(List<Json> contents) => _build(contents.first, [
  for (final content in contents) ..._paragraphsOf(content),
], defaultTextAttrs);

/// Name of a text layer as long as nobody gives it one of its own.
String layerNameOf(String text) =>
    text.length > 280 ? text.substring(0, 280) : text;

/// Puts [text] with [style] in the place of the characters from [start] to
/// [end].
Json _replaceRange(
  Json content,
  List<_Paragraph> old,
  int start,
  int end,
  String text,
  Json style,
) {
  final left = _slice(old, 0, start);
  final right = _slice(old, end, _plain(old).length);
  final inserted = text.split('\n');

  // If nothing is left on the left and in between, the paragraph belongs
  // entirely to the rest.
  final attrs =
      left.last.isEmpty &&
          inserted.length == 1 &&
          inserted.first.isEmpty &&
          !right.first.isEmpty
      ? right.first.attrs
      : left.last.attrs;
  final middle = [
    for (final line in inserted) _Paragraph(attrs, [_Run(style, line)]),
  ];
  final next = _join(_join(left, middle, attrs: attrs), right);
  return _build(content, next, style);
}

// --- Styles ------------------------------------------------------------------

/// Attributes on paragraphs, `paragraph-attrs` in Penpot.
const Set<String> paragraphAttrs = {
  'textAlign',
  'textDirection',
  'listStyleType',
};

/// Attributes on paragraphs and text spans, `text-node-attrs` in Penpot.
const Set<String> textNodeAttrs = {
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
  ..._legacyFill,
};

/// This is how a color used to be directly on the node.
const Set<String> _legacyFill = {
  'fillColor',
  'fillOpacity',
  'fillColorGradient',
  'fillColorRefId',
  'fillColorRefFile',
};

/// Sets [attrs] in the places of the text tree where Penpot expects them.
/// `null` removes a value.
///
/// [range] is a selection in the plain text. Paragraph attributes apply to
/// every paragraph it touches, font attributes only to the selected characters.
/// If nothing is selected, they apply to the whole text.
Json formatContent(Json content, Json attrs, {({int start, int end})? range}) {
  final all = _paragraphsOf(content);
  final length = _plain(all).length;
  final start = range == null ? 0 : range.start.clamp(0, length);
  final end = range == null ? length : range.end.clamp(start, length);
  final fills = attrs.containsKey('fills');
  final onParagraph = {
    for (final MapEntry(:key, :value) in attrs.entries)
      if (paragraphAttrs.contains(key)) key: value,
  };
  final onText = {
    for (final MapEntry(:key, :value) in attrs.entries)
      if (textNodeAttrs.contains(key)) key: value,
    // Otherwise an old color would take precedence over the new one.
    if (fills)
      for (final key in _legacyFill) key: null,
  };
  _Paragraph styled(_Paragraph p, {required bool whole}) => _Paragraph(
    _patched(p.attrs, {...onParagraph, if (whole) ...onText}),
    [for (final run in p.runs) _Run(_patched(run.attrs, onText), run.text)],
  );
  final root = {
    ...content,
    if (attrs.containsKey('verticalAlign'))
      'verticalAlign': attrs['verticalAlign'],
  };

  if (start == 0 && end == length) {
    return _build(root, [
      for (final p in all) styled(p, whole: true),
    ], _patched(const {}, onText));
  }
  // Without a selection, the cursor is only in one paragraph.
  final base = start == end
      ? [
          for (final p in all)
            _Paragraph(_patched(p.attrs, onText), [
              for (final run in p.runs)
                _Run(_patched(run.attrs, onText), run.text),
            ]),
        ]
      : all;
  final middle = _slice(base, start, end);
  final next = _join(
    _join(_slice(base, 0, start), [
      for (final p in middle) start == end ? p : styled(p, whole: false),
    ]),
    _slice(base, end, length),
  );
  // Paragraphs are set after putting everything together, the first and the
  // last are usually only partly selected.
  var offset = 0;
  final result = <_Paragraph>[];
  for (final p in next) {
    final touched = offset <= end && offset + p.length >= start;
    result.add(
      touched ? _Paragraph(_patched(p.attrs, onParagraph), p.runs) : p,
    );
    offset += p.length + 1;
  }
  return _build(root, result, _styleAt(base, start));
}

/// Applies [update] to every paragraph and every text span.
Json mapTextNodes(Json content, Json Function(Json node) update) => {
  ...content,
  'children': [
    for (final set in asJsonList(content['children']))
      {
        ...set,
        'children': [
          for (final paragraph in asJsonList(set['children']))
            update({
              ...paragraph,
              'children': [
                for (final leaf in asJsonList(paragraph['children']))
                  update(leaf),
              ],
            }),
        ],
      },
  ],
};

/// Replace the fills of a node, including the single color of old files.
Json withNodeFills(Json node, List<Json> Function(List<Json> fills) update) =>
    _patched(node, {
      for (final key in _legacyFill) key: null,
      'fills': update(_fillsOf(node) ?? const []),
    });

/// Part of the text tree. If [start] equals [end], it contains an empty span
/// with the style at this position.
Json sliceContent(Json content, int start, int end) {
  final all = _paragraphsOf(content);
  final length = _plain(all).length;
  final from = start.clamp(0, length);
  return _build(
    content,
    _slice(all, from, end.clamp(from, length)),
    _styleAt(all, from),
  );
}

Json _patched(Json source, Json attrs) {
  final next = {...source, ...attrs};
  attrs.forEach((key, value) {
    if (value == null) next.remove(key);
  });
  return next;
}

/// Values that are the same in all [contents]. If a key is missing, they are
/// mixed. Numbers are in it as `double`, everything else as in the file.
Json commonTextAttrs(Iterable<Json> contents) {
  final common = CommonTextAttrs();
  contents.forEach(common.add);
  return common.result;
}

/// The same for texts that come one after the other.
class CommonTextAttrs {
  final Json result = <String, dynamic>{};
  final Set<String> _mixed = {};

  void _add(String key, Object? value) {
    if (_mixed.contains(key)) return;
    if (!result.containsKey(key)) {
      result[key] = value;
    } else if (result[key] != value) {
      _mixed.add(key);
      result.remove(key);
    }
  }

  void add(Json content) {
    _add('verticalAlign', _filled(content['verticalAlign']) ?? 'top');
    for (final paragraph in _paragraphsOf(content)) {
      for (final key in const ['textAlign', 'textDirection']) {
        _add(key, _filled(paragraph.attrs[key]) ?? defaultTextAttrs[key]);
      }
      _add(
        'listStyleType',
        _filled(paragraph.attrs['listStyleType']) ?? 'none',
      );
      // An empty paragraph beside text should not make the display mixed.
      for (final run
          in paragraph.runs.isEmpty ? const [_Run({}, '')] : paragraph.runs) {
        for (final key in _shownAttrs) {
          final value =
              _filled(run.attrs[key]) ??
              _filled(paragraph.attrs[key]) ??
              defaultTextAttrs[key];
          _add(key, _numericAttrs.contains(key) ? doubleOr(value, 0) : value);
        }
      }
    }
  }
}

/// Fills that the whole text has in common, `null` if they differ.
List<Json>? commonTextFills(Json? content) {
  List<Json>? result;
  for (final paragraph in _paragraphsOf(content)) {
    for (final run
        in paragraph.runs.isEmpty ? const [_Run({}, '')] : paragraph.runs) {
      final fills =
          _fillsOf(run.attrs) ??
          _fillsOf(paragraph.attrs) ??
          _fillsOf(defaultTextAttrs)!;
      if (result == null) {
        result = fills;
      } else if (!sameJson(result, fills)) {
        return null;
      }
    }
  }
  return result ?? _fillsOf(defaultTextAttrs);
}

/// Fills of the first span.
List<Json> firstTextFills(Json? content) {
  final paragraph = _paragraphsOf(content).firstOrNull;
  return _fillsOf(paragraph?.runs.firstOrNull?.attrs ?? const {}) ??
      _fillsOf(paragraph?.attrs ?? const {}) ??
      _fillsOf(defaultTextAttrs)!;
}

List<Json>? _fillsOf(Json attrs) {
  // Old files carry exactly one color directly on the node.
  if (_legacyFill.any((key) => _filled(attrs[key]) != null)) {
    return [
      {
        for (final key in _legacyFill)
          if (attrs[key] != null) key: attrs[key],
      },
    ];
  }
  return attrs['fills'] is List ? asJsonList(attrs['fills']) : null;
}

const Set<String> _numericAttrs = {'fontSize', 'lineHeight', 'letterSpacing'};

const List<String> _shownAttrs = [
  'typographyRefId',
  'typographyRefFile',
  'fontId',
  'fontFamily',
  'fontVariantId',
  'fontWeight',
  'fontStyle',
  'fontSize',
  'lineHeight',
  'letterSpacing',
  'textDecoration',
  'textTransform',
];

/// Empty texts count like missing values.
Object? _filled(Object? value) => value == '' ? null : value;

/// Difference between two text trees, like `get-diff-type` and `get-diff-attrs`
/// in Penpot. `groups` are the names for `touched`, `attrs` the changed font
/// attributes.
({Set<String> groups, Set<String> attrs}) contentDiff(
  Json? before,
  Json? after,
) {
  final groups = <String>{};
  final attrs = <String>{};
  void compare(Json a, Json b) {
    for (final key in textNodeAttrs) {
      if (_sameStyle(key, a[key], b[key])) continue;
      groups.add('text-content-attribute');
      attrs.add(key);
    }
    if ((a['text'] ?? '') != (b['text'] ?? '')) groups.add('text-content-text');
    final x = asJsonList(a['children']);
    final y = asJsonList(b['children']);
    if (x.length != y.length) {
      groups.add('text-content-structure');
      return;
    }
    for (final (i, child) in x.indexed) {
      compare(child, y[i]);
    }
  }

  compare(before ?? const {}, after ?? const {});
  if (!groups.contains('text-content-structure')) {
    return (groups: groups, attrs: attrs);
  }
  // The spans no longer match. Then it counts whether other values occur
  // overall.
  Set<String> values(Json? content, String key) => {
    for (final paragraph in _paragraphsOf(content))
      for (final run in paragraph.runs)
        '${_normal(key, _filled(run.attrs[key]) ?? paragraph.attrs[key])}',
  };
  bool sameValues(Set<String> a, Set<String> b) =>
      a.length == b.length && a.containsAll(b);
  return (
    groups: groups,
    attrs: {
      for (final key in textNodeAttrs)
        if (!sameValues(values(before, key), values(after, key))) key,
    },
  );
}

/// Missing values, empty texts and the default count as equal.
Object? _normal(String key, Object? value) {
  final filled = _filled(value);
  if (_numericAttrs.contains(key)) {
    return doubleOr(
      filled,
      doubleOr(defaultTextAttrs[key], 0),
    ).toStringAsFixed(3);
  }
  if (filled == null || (filled is List && filled.isEmpty)) {
    return defaultTextAttrs[key];
  }
  return filled;
}

bool _sameStyle(String key, Object? a, Object? b) {
  final x = _normal(key, a);
  final y = _normal(key, b);
  return x == y || (x is List && y is List && '$x' == '$y');
}

/// New text tree for [shape]. For component copies, what has changed is in
/// `touched` afterwards.
Shape withContent(Shape shape, Json content) {
  final diff = contentDiff(asJson(shape.json['content']), content);
  var next = shape.patched(
    {'content': content},
    // The measured lines no longer fit. Without them, Penpot measures again.
    remove: const ['positionData'],
    touch: 'content-group',
  );
  for (final group in diff.groups) {
    next = next.patched(const {}, touch: group);
  }
  return next;
}

/// Number as it appears in text attributes: as text, without needless zeros.
String textNumber(double value) => numberText(value);

// --- Text tree ---------------------------------------------------------------

class _Run {
  const _Run(this.attrs, this.text);

  final Json attrs;
  final String text;
}

class _Paragraph {
  const _Paragraph(this.attrs, this.runs);

  final Json attrs;
  final List<_Run> runs;

  int get length => runs.fold(0, (sum, run) => sum + run.text.length);
  bool get isEmpty => length == 0;
}

List<_Paragraph> _paragraphsOf(Json? content) {
  final result = [
    for (final set in asJsonList(content?['children']))
      for (final paragraph in asJsonList(set['children']))
        _Paragraph(paragraph, [
          for (final leaf in asJsonList(paragraph['children']))
            _Run(leaf, leaf['text'] as String? ?? ''),
        ]),
  ];
  return result.isEmpty ? const [_Paragraph({}, [])] : result;
}

String _plain(List<_Paragraph> paragraphs) =>
    paragraphs.map((p) => p.runs.map((run) => run.text).join()).join('\n');

bool _splitsPair(String text, int at) =>
    at > 0 &&
    at < text.length &&
    (text.codeUnitAt(at - 1) & 0xFC00) == 0xD800 &&
    (text.codeUnitAt(at) & 0xFC00) == 0xDC00;

/// Part by position in the plain text. Always contains at least one paragraph,
/// an empty one if need be.
List<_Paragraph> _slice(List<_Paragraph> source, int start, int end) {
  final result = <_Paragraph>[];
  var offset = 0;
  for (final paragraph in source) {
    final from = offset;
    final to = offset + paragraph.length;
    offset = to + 1;
    if (to < start || from > end) continue;
    var at = from;
    final runs = <_Run>[];
    for (final run in paragraph.runs) {
      final a = math.max(start, at) - at;
      final b = math.min(end, at + run.text.length) - at;
      // The empty span of an empty paragraph carries its style.
      if (b > a || paragraph.isEmpty) {
        runs.add(_Run(run.attrs, run.text.substring(a, b)));
      }
      at += run.text.length;
    }
    result.add(_Paragraph(paragraph.attrs, runs));
  }
  return result;
}

/// Appends [b] to [a]. The last paragraph on the left and the first on the
/// right become one, with the attributes of the left one.
List<_Paragraph> _join(List<_Paragraph> a, List<_Paragraph> b, {Json? attrs}) =>
    [
      ...a.take(a.length - 1),
      _Paragraph(attrs ?? a.last.attrs, [...a.last.runs, ...b.first.runs]),
      ...b.skip(1),
    ];

Json _styleAt(List<_Paragraph> source, int position) {
  var offset = 0;
  for (final paragraph in source) {
    final end = offset + paragraph.length;
    if (position <= end) {
      var at = offset;
      for (final run in paragraph.runs) {
        at += run.text.length;
        // At a boundary, `<=` takes the left span, except at the very start.
        if (position <= at && (run.text.isNotEmpty || paragraph.isEmpty)) {
          return run.attrs;
        }
      }
      return paragraph.runs.lastOrNull?.attrs ?? const {};
    }
    offset = end + 1;
  }
  return const {};
}

Json _build(Json content, List<_Paragraph> paragraphs, Json fallback) {
  final sets = asJsonList(content['children']);
  return {
    ...content,
    'type': 'root',
    'children': [
      {
        ...?sets.firstOrNull,
        'type': 'paragraph-set',
        'children': [
          for (final paragraph in paragraphs)
            {
              ...paragraph.attrs,
              'type': 'paragraph',
              'children': [
                for (final run in _merged(paragraph.runs, fallback))
                  {...run.attrs, 'text': run.text},
              ],
            },
        ],
      },
    ],
  };
}

/// Combines neighbors of the same origin. An empty paragraph keeps an empty
/// span, its style depends on it.
List<_Run> _merged(List<_Run> runs, Json fallback) {
  final result = <_Run>[];
  for (final run in runs) {
    if (run.text.isEmpty) continue;
    final last = result.lastOrNull;
    if (last != null && identical(last.attrs, run.attrs)) {
      result[result.length - 1] = _Run(run.attrs, last.text + run.text);
    } else {
      result.add(run);
    }
  }
  return result.isEmpty
      ? [_Run(runs.firstOrNull?.attrs ?? fallback, '')]
      : result;
}
