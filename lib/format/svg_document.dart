import 'dart:math' as math;
import 'dart:ui';

import 'package:xml/xml.dart';

import '../l10n/l10n.dart';
import '../model/matrix2d.dart';
import 'penpot_package.dart';

/// Element of an SVG with the values on the element itself: attributes, plus
/// the rules from `<style>` and from its `style` attribute. Inherited ones are
/// only added when converting, because with `<use>` they depend on where it is
/// used.
class SvgElement {
  SvgElement(this.tag, this.values, this.parent);

  final String tag;
  final Map<String, String> values;
  final SvgElement? parent;

  /// Elements and texts in their order.
  final List<Object> content = [];

  Iterable<SvgElement> get children => content.whereType<SvgElement>();

  String? operator [](String key) => values[key];

  /// All elements inside, this one first.
  Iterable<SvgElement> get all sync* {
    yield this;
    for (final child in children) {
      yield* child.all;
    }
  }
}

/// SVG that has been read.
class SvgDocument {
  SvgDocument._(this.root, this.byId, this.viewBox);

  /// Throws a [PenpotFormatException] if [text] is no SVG.
  factory SvgDocument.parse(String text) {
    final XmlElement source;
    try {
      source = XmlDocument.parse(_withEntities(text.trim())).rootElement;
    } on Object {
      throw PenpotFormatException(tr('The SVG cannot be read.'));
    }
    if (source.localName != 'svg') {
      throw PenpotFormatException(tr('This is not an SVG.'));
    }
    final css = StringBuffer();
    for (final node in source.descendantElements) {
      if (node.localName == 'style' &&
          const {
            null,
            '',
            'text/css',
          }.contains(node.getAttribute('type')?.toLowerCase())) {
        css.writeln(node.innerText);
      }
    }
    final rules = _parseRules('$css');
    final byId = <String, SvgElement>{};

    SvgElement? read(XmlElement node, SvgElement? parent, int depth) {
      if (depth > 200) {
        throw PenpotFormatException(tr('The SVG is nested too deeply.'));
      }
      final space = node.namespaceUri ?? '';
      if (space.isNotEmpty && space != 'http://www.w3.org/2000/svg') {
        return null;
      }
      final attributes = <String, String>{};
      for (final attribute in node.attributes) {
        final name = attribute.qualifiedName;
        final value = attribute.value.trim();
        if (name == 'xlink:href') {
          attributes.putIfAbsent('href', () => value);
        } else {
          attributes[name] = value;
        }
      }
      // Rules can refer to the attributes, so the values from CSS are only
      // added next to them afterwards.
      final values = {...attributes};
      final element = SvgElement(node.localName, values, parent);
      final own = _declarations(attributes['style'] ?? '');
      final matching = [
        for (final rule in rules)
          if (rule.selector.matches(element)) rule.values,
        own,
      ];
      for (final important in const [false, true]) {
        for (final declarations in matching) {
          declarations.forEach((key, value) {
            if (value.important == important) values[key] = value.text;
          });
        }
      }
      for (final child in node.children) {
        if (child is XmlElement) {
          final inner = read(child, element, depth + 1);
          if (inner != null) element.content.add(inner);
        } else if (child is XmlText || child is XmlCDATA) {
          element.content.add(child.value ?? '');
        }
      }
      final id = attributes['id'];
      if (id != null) byId.putIfAbsent(id, () => element);
      return element;
    }

    final root = read(source, null, 0);
    if (root == null) {
      throw PenpotFormatException(tr('This is not an SVG.'));
    }
    return SvgDocument._(root, byId, viewBoxOf(root) ?? _sizeOf(root));
  }

  /// Fills in the entities from the head of the file, Illustrator creates some
  /// there. The length is limited because entities can contain others.
  static String _withEntities(String text) {
    final head = RegExp(r'<!DOCTYPE[^\[>]*\[([\s\S]*?)\]\s*>').firstMatch(text);
    if (head == null) return text;
    final entities = {
      for (final match in _entity.allMatches(head[1]!))
        match[1]!: match[2] ?? match[3]!,
    };
    var result = text.replaceRange(head.start, head.end, '');
    for (var round = 0; round < 3; round++) {
      final next = result.replaceAllMapped(
        RegExp(r'&([\w.:-]+);'),
        (match) => entities[match[1]] ?? match[0]!,
      );
      if (next == result || next.length > 20000000) break;
      result = next;
    }
    return result;
  }

  static final RegExp _entity = RegExp(
    r"""<!ENTITY\s+([\w.:-]+)\s+(?:"([^"]*)"|'([^']*)')\s*>""",
  );

  final SvgElement root;
  final Map<String, SvgElement> byId;

  /// Viewport shown by the SVG. As in Penpot, one unit in it becomes one unit
  /// in the document.
  final Rect viewBox;

  /// Whether [text] looks like an SVG, for example when pasting.
  static bool looksLike(String text) => _start.hasMatch(text);

  static final RegExp _start = RegExp(
    r'^\s*(<\?xml[^>]*>\s*)?(<!--[\s\S]*?-->\s*)*(<!DOCTYPE[^>\[]*(\[[^\]]*\])?[^>]*>\s*)?'
    r'(<!--[\s\S]*?-->\s*)*<svg[\s>]',
  );

  static Rect? viewBoxOf(SvgElement element) {
    final numbers = svgNumbers(element['viewBox'] ?? '');
    if (numbers case [
      final x,
      final y,
      final width,
      final height,
    ] when width > 0 && height > 0) {
      return Rect.fromLTWH(x, y, width, height);
    }
    return null;
  }

  static Rect _sizeOf(SvgElement root) {
    double side(String key) {
      final value = root[key];
      if (value == null || value.trim().endsWith('%')) return 100;
      return math.max(1, svgLength(value) ?? 100);
    }

    return Rect.fromLTWH(0, 0, side('width'), side('height'));
  }
}

// --- CSS --------------------------------------------------------------------

typedef _Declarations = Map<String, ({String text, bool important})>;

class _Rule {
  _Rule(this.selector, this.values);

  final _Selector selector;
  final _Declarations values;
}

/// Selector of name, `.class`, `#id` and `[attribute]`, connected by spaces and
/// `>`. It does not know anything else, such as `:hover`.
class _Selector {
  _Selector._(this._parts);

  static _Selector? parse(String source) {
    final parts = <({_Compound compound, bool direct})>[];
    var direct = false;
    for (final word
        in source.replaceAll('>', ' > ').trim().split(RegExp(r'\s+'))) {
      if (word == '>') {
        direct = true;
        continue;
      }
      final compound = _Compound.parse(word);
      if (compound == null) return null;
      parts.add((compound: compound, direct: direct));
      direct = false;
    }
    return parts.isEmpty || direct ? null : _Selector._(parts);
  }

  final List<({_Compound compound, bool direct})> _parts;

  int get weight => _parts.fold(0, (sum, part) => sum + part.compound.weight);

  bool matches(SvgElement element) => _matches(element, _parts.length - 1);

  bool _matches(SvgElement element, int at) {
    if (!_parts[at].compound.matches(element)) return false;
    if (at == 0) return true;
    for (var up = element.parent; up != null; up = up.parent) {
      if (_matches(up, at - 1)) return true;
      if (_parts[at].direct) return false;
    }
    return false;
  }
}

class _Compound {
  _Compound._(this.tag, this.conditions, this.weight);

  static _Compound? parse(String source) {
    final match = _whole.firstMatch(source);
    if (match == null || source.isEmpty) return null;
    final tag = match[1] == '*' ? null : match[1];
    var weight = tag == null ? 0 : 1;
    final conditions = <bool Function(SvgElement element)>[];
    for (final part in _condition.allMatches(match[2]!)) {
      final text = part[0]!;
      if (text.startsWith('#')) {
        weight += 10000;
        conditions.add((e) => e['id'] == text.substring(1));
      } else {
        weight += 100;
        conditions.add(
          text.startsWith('.')
              ? (e) => (e['class'] ?? '')
                    .split(RegExp(r'\s+'))
                    .contains(text.substring(1))
              : _attribute(text.substring(1, text.length - 1)),
        );
      }
    }
    return _Compound._(tag, conditions, weight);
  }

  final String? tag;
  final List<bool Function(SvgElement element)> conditions;
  final int weight;

  bool matches(SvgElement element) =>
      (tag == null || tag == element.tag) &&
      conditions.every((test) => test(element));

  static bool Function(SvgElement) _attribute(String source) {
    final match = _attributeTest.firstMatch(source);
    if (match == null) return (_) => false;
    final name = match[1]!;
    final wanted = match[3] ?? match[4] ?? match[5];
    return (element) {
      final value = element[name];
      if (value == null || wanted == null) return value != null;
      return switch (match[2]) {
        '=' => value == wanted,
        '^=' => value.startsWith(wanted),
        r'$=' => value.endsWith(wanted),
        '*=' => value.contains(wanted),
        '~=' => value.split(RegExp(r'\s+')).contains(wanted),
        '|=' => value == wanted || value.startsWith('$wanted-'),
        _ => false,
      };
    };
  }

  static final RegExp _whole = RegExp(
    r'^([A-Za-z][\w-]*|\*)?((?:[.#][\w-]+|\[[^\]]*\])*)$',
  );
  static final RegExp _condition = RegExp(r'[.#][\w-]+|\[[^\]]*\]');
  static final RegExp _attributeTest = RegExp(
    r"""^\s*([\w:-]+)\s*(?:([~|^$*]?=)\s*(?:"([^"]*)"|'([^']*)'|(\S+)))?\s*$""",
  );
}

/// Rules from `<style>`, the strongest last. Illustrator, Sketch and Inkscape
/// write their colors this way.
List<_Rule> _parseRules(String source) {
  final css = source.replaceAll(RegExp(r'/\*[\s\S]*?\*/'), '');
  final rules = <_Rule>[];
  var at = 0;
  while (true) {
    final open = css.indexOf('{', at);
    if (open < 0) break;
    var depth = 1;
    var end = open + 1;
    while (end < css.length && depth > 0) {
      if (css[end] == '{') depth++;
      if (css[end] == '}') depth--;
      end++;
    }
    // `@import …;` can still come before it.
    final head = css.substring(at, open);
    final selectors = head.substring(head.lastIndexOf(';') + 1).trim();
    at = end;
    // Rules in `@media` only apply under conditions.
    if (selectors.startsWith('@')) continue;
    final values = _declarations(
      css.substring(open + 1, depth == 0 ? end - 1 : end),
    );
    for (final part in selectors.split(',')) {
      final selector = _Selector.parse(part);
      if (selector != null) rules.add(_Rule(selector, values));
    }
  }
  // `sort` does not keep rules of the same strength in their order.
  final order = [for (final (i, rule) in rules.indexed) (i, rule)]
    ..sort((a, b) {
      final weight = a.$2.selector.weight.compareTo(b.$2.selector.weight);
      return weight != 0 ? weight : a.$1.compareTo(b.$1);
    });
  return [for (final (_, rule) in order) rule];
}

_Declarations _declarations(String source) => {
  for (final match in _declaration.allMatches(
    source.replaceAll(RegExp(r'/\*[\s\S]*?\*/'), ''),
  ))
    match[1]!: (
      text: match[2]!.replaceFirst(_important, '').trim(),
      important: _important.hasMatch(match[2]!),
    ),
};

final RegExp _important = RegExp(r'\s*!\s*important\s*$');

/// A semicolon in brackets or quotation marks belongs to the value.
final RegExp _declaration = RegExp(
  r'''([\w-]+)\s*:\s*((?:[^;("']|\([^)]*\)|"[^"]*"|'[^']*')+)''',
);

// --- Values -----------------------------------------------------------------

final RegExp _number = RegExp(r'[-+]?(?:\d+\.?\d*|\.\d+)(?:[eE][-+]?\d+)?');

List<double> svgNumbers(String text) => [
  for (final match in _number.allMatches(text)) ?double.tryParse(match[0]!),
];

final RegExp _length = RegExp(
  r'^\s*([-+]?(?:\d+\.?\d*|\.\d+)(?:[eE][-+]?\d+)?)\s*([a-zA-Z%]*)\s*$',
);

/// Length in pixels. Percentages refer to [whole], `em` to [fontSize].
double? svgLength(
  String? text, {
  double whole = 100,
  double fontSize = 16,
  double rootSize = 16,
}) {
  final match = _length.firstMatch(text ?? '');
  if (match == null) return null;
  final value = double.parse(match[1]!);
  return switch (match[2]!.toLowerCase()) {
    '' || 'px' => value,
    '%' => value * whole / 100,
    'em' => value * fontSize,
    'rem' => value * rootSize,
    'ex' => value * fontSize / 2,
    'pt' => value * 4 / 3,
    'pc' => value * 16,
    'in' => value * 96,
    'cm' => value * 96 / 2.54,
    'mm' => value * 96 / 25.4,
    _ => null,
  };
}

/// Reads `transform`, as an attribute and as CSS.
Matrix2D svgTransform(String? text) {
  var result = Matrix2D.identity;
  if (text == null) return result;
  for (final match in _call.allMatches(text)) {
    final v = svgNumbers(match[2]!);
    double at(int i, [double fallback = 0]) => i < v.length ? v[i] : fallback;
    final step = switch (match[1]) {
      _ when v.isEmpty => null,
      'matrix' when v.length == 6 => Matrix2D(
        v[0],
        v[1],
        v[2],
        v[3],
        v[4],
        v[5],
      ),
      'translate' => Matrix2D(1, 0, 0, 1, v[0], at(1)),
      'translateX' => Matrix2D(1, 0, 0, 1, v[0], 0),
      'translateY' => Matrix2D(1, 0, 0, 1, 0, v[0]),
      'scale' => Matrix2D(v[0], 0, 0, at(1, v[0]), 0, 0),
      'scaleX' => Matrix2D(v[0], 0, 0, 1, 0, 0),
      'scaleY' => Matrix2D(1, 0, 0, v[0], 0, 0),
      'rotate' => Matrix2D.rotation(v[0]).around(Offset(at(1), at(2))),
      'skewX' => Matrix2D(1, 0, math.tan(v[0] * math.pi / 180), 1, 0, 0),
      'skewY' => Matrix2D(1, math.tan(v[0] * math.pi / 180), 0, 1, 0, 0),
      _ => null,
    };
    if (step != null) result = result.multiply(step);
  }
  return result;
}

final RegExp _call = RegExp(r'(\w+)\s*\(([^)]*)\)');

/// ID from `url(#id)`, with quotation marks too, or from `#id`.
String? svgReference(String? text) => text == null
    ? null
    : _url.firstMatch(text)?[1]?.trim() ??
          (text.startsWith('#') ? text.substring(1) : null);

final RegExp _url = RegExp(r'''url\(\s*["']?\s*#([^"')]+)["']?\s*\)''');
