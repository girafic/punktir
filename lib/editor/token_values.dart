import '../format/json_utils.dart';
import '../l10n/l10n.dart';
import '../model/css_color.dart';
import '../model/tokens.dart';
import 'token_formula.dart';

/// Resolves tokens: references such as `{base}`, formulas such as `{base} * 2`
/// and units. Corresponds to `tokens_resolution.cljs` in Penpot.

/// A token with its value, or with the reason why it has none.
///
/// Depending on the kind, the value is a number, a [CssColor], a text, a list
/// of font names, a [TokenFont], a list of [TokenShadow], or for typographies a
/// map of [typographyParts] and their values.
class ResolvedToken {
  const ResolvedToken(this.token, {this.value, this.error});

  final DesignToken token;
  final Object? value;
  final String? error;

  /// Value for display, without references.
  String get label => value == null ? '' : _label(value);
}

/// Style of a font.
typedef TokenFont = ({int weight, bool italic});

typedef TokenShadow = ({
  double x,
  double y,
  double blur,
  double spread,
  CssColor color,
  bool inset,
});

/// Resolves all [tokens]. The key is their name.
Map<String, ResolvedToken> resolveTokens(Map<String, DesignToken> tokens) {
  final resolver = _Resolver(tokens);
  return {
    for (final MapEntry(key: name, value: token) in tokens.entries)
      name: resolver.resolve(token),
  };
}

/// Resolves [token] the way it would be if it belonged to [tokens]. For the
/// preview while editing.
ResolvedToken resolveToken(
  Map<String, DesignToken> tokens,
  DesignToken token,
) => _Resolver({...tokens, token.name: token}).resolve(token);

/// Whether two resolved values amount to the same.
bool sameTokenValue(Object? a, Object? b) => sameJson(a, b);

class _TokenError implements Exception {
  const _TokenError(this.message);

  final String message;
}

class _Resolver {
  _Resolver(this.tokens);

  final Map<String, DesignToken> tokens;
  final Map<String, Object> _raw = {};
  final Set<String> _open = {};

  ResolvedToken resolve(DesignToken token) {
    try {
      final type = token.type;
      if (type == null) {
        throw _TokenError(
          tr('Type “{0}” cannot be applied.', [token.typeName]),
        );
      }
      return ResolvedToken(token, value: _typed(type, _rawOf(token.name)));
    } on _TokenError catch (error) {
      return ResolvedToken(token, error: error.message);
    }
  }

  // --- References and formulas ----------------------------------------------

  /// Value of [name] in which all references are replaced and formulas
  /// calculated.
  Object _rawOf(String name) {
    if (_raw[name] case final known?) return known;
    final token = tokens[name];
    if (token == null) {
      throw _TokenError(tr('There is no token “{0}”.', [name]));
    }
    if (!_open.add(name)) {
      throw _TokenError(tr('“{0}” refers to itself.', [name]));
    }
    try {
      return _raw[name] = _replaced(token.value, words: _areWords(token.type));
    } finally {
      _open.remove(name);
    }
  }

  /// For font names and keywords, `Black` is not a color, and brackets belong
  /// to the name.
  static bool _areWords(TokenType? type) => switch (type) {
    TokenType.fontFamily ||
    TokenType.fontWeight ||
    TokenType.textCase ||
    TokenType.textDecoration ||
    null => true,
    _ => false,
  };

  Object _replaced(Object? value, {required bool words}) => switch (value) {
    final String text => _text(text, words: words),
    final num number => Quantity(number.toDouble()),
    final bool flag => flag,
    final List<Object?> list => [
      for (final item in list) _replaced(item, words: words),
    ],
    final Map<Object?, Object?> map => <String, Object>{
      for (final MapEntry(:key, :value) in map.entries)
        if (value != null)
          '$key': _replaced(value, words: _areWords(TokenType.of(key))),
    },
    _ => throw _TokenError(tr('The value is missing.')),
  };

  Object _text(String text, {required bool words}) {
    final trimmed = text.trim();
    // A reference on its own can also stand for a list or a typography.
    if (tokenReference.matchAsPrefix(trimmed) case final match?
        when match.end == trimmed.length) {
      return _rawOf(match[1]!.trim());
    }
    try {
      final value = evaluateTokenFormula(trimmed, _rawOf);
      if (value != null && (value is Quantity || !words)) return value;
    } on TokenFormulaError catch (error) {
      if (!words) throw _TokenError(error.message);
    }
    return trimmed.replaceAllMapped(tokenReference, (match) {
      final name = match[1]!.trim();
      return switch (_rawOf(name)) {
        final Quantity number when number.isLength =>
          '${Quantity(number.inPixels)}',
        final Quantity number => '$number',
        final FormulaColor color => '$color',
        final String text => text,
        _ => throw _TokenError(
          tr('“{0}” does not fit into a formula.', [name]),
        ),
      };
    });
  }

  // --- Values by kind -------------------------------------------------------

  static Object _typed(TokenType type, Object raw) => switch (type) {
    TokenType.color => _color(raw),
    TokenType.opacity => _within(_share(raw), 0, 1),
    TokenType.strokeWidth => _within(_number(raw), 0, double.infinity),
    TokenType.typography => _typography(raw),
    TokenType.fontFamily => _families(raw),
    TokenType.fontWeight => _font(raw),
    TokenType.textCase => _word(raw, const [
      'none',
      'uppercase',
      'lowercase',
      'capitalize',
    ]),
    TokenType.textDecoration => _word(raw, const [
      'none',
      'underline',
      'strike-through',
    ]),
    TokenType.shadow => _shadows(raw),
    _ => _number(raw),
  };

  static Never _invalid(Object raw) =>
      throw _TokenError(
        tr('“{0}” does not fit.', [raw is String ? raw : _label(raw)]),
      );

  static double _number(Object raw) => switch (raw) {
    final Quantity it
        when (it.unit == null || it.isLength) && it.inPixels.abs() < 1e9 =>
      it.inPixels,
    _ => _invalid(raw),
  };

  static double _within(double value, double from, double to) =>
      value >= from && value <= to ? value : _invalid(value);

  static double _share(Object raw) =>
      raw is Quantity && raw.isPercent ? raw.value / 100 : _number(raw);

  static CssColor _color(Object raw) => switch (raw) {
    final FormulaColor color => color.css,
    final String text => parseCssColor(text) ?? _invalid(raw),
    _ => _invalid(raw),
  };

  static String _word(Object raw, List<String> allowed) {
    final word = '$raw'.trim().toLowerCase();
    return allowed.contains(word) ? word : _invalid(raw);
  }

  static List<String> _families(Object raw) {
    // A reference in a list often brings a list itself.
    Iterable<String> namesIn(Object? item) => switch (item) {
      final List<Object?> list => list.expand(namesIn),
      final String text => text.split(',').map((name) => name.trim()),
      _ => const [],
    };
    final names = [...namesIn(raw).where((name) => name.isNotEmpty)];
    return names.isEmpty ? _invalid(raw) : names;
  }

  static TokenFont _font(Object raw) {
    var text = '$raw'.trim().toLowerCase();
    final italic = text.endsWith('italic');
    if (italic) text = text.substring(0, text.length - 6).trim();
    // “italic” alone is the regular style, slanted.
    final weight = text.isEmpty ? 400 : _weights[text] ?? int.tryParse(text);
    return weight == null || !_weights.containsValue(weight)
        ? _invalid(raw)
        : (weight: weight, italic: italic);
  }

  static Map<String, Object> _typography(Object raw) {
    if (raw is! Map<String, Object>) _invalid(raw);
    final result = <String, Object>{};
    for (final MapEntry(key: part, value: aliases) in typographyParts.entries) {
      final value = [part, ...aliases].map((k) => raw[k]).nonNulls.firstOrNull;
      if (value == null || value == '') continue;
      result[part] = switch (part) {
        'fontFamilies' => _families(value),
        'fontWeights' => _font(value),
        'lineHeights' => value,
        'textCase' => _typed(TokenType.textCase, value),
        'textDecoration' => _typed(TokenType.textDecoration, value),
        _ => _number(value),
      };
    }
    if (result.isEmpty) throw _TokenError(tr('The value is missing.'));
    if (result['lineHeights'] case final height?) {
      final size = result['fontSizes'];
      if (height is! Quantity || !height.isLength) {
        result['lineHeights'] = _share(height);
      } else if (size is double && size > 0) {
        result['lineHeights'] = _number(height) / size;
      } else {
        throw _TokenError(
          tr('A line height in pixels needs a font size.'),
        );
      }
    }
    return result;
  }

  static const _zero = Quantity(0);

  static List<TokenShadow> _shadows(Object raw) {
    final items = raw is List ? raw : [raw];
    if (items.isEmpty) throw _TokenError(tr('The value is missing.'));
    return [
      for (final item in items)
        if (item is Map<String, Object>)
          (
            x: _number(item['offsetX'] ?? item['x'] ?? _zero),
            y: _number(item['offsetY'] ?? item['y'] ?? _zero),
            blur: _within(_number(item['blur'] ?? _zero), 0, double.infinity),
            spread: _number(item['spread'] ?? _zero),
            color: _color(item['color'] ?? '#000000'),
            inset: item['inset'] == true || item['type'] == 'innerShadow',
          )
        else
          _invalid(item as Object),
    ];
  }
}

/// Names for font styles, German ones too, as in Penpot.
const Map<String, int> _weights = {
  '100': 100, 'thin': 100, 'hairline': 100, //
  '200': 200, 'ultra light': 200, 'extralight': 200, 'extraleicht': 200,
  'extra-light': 200, 'ultra-light': 200, 'ultralight': 200, 'extra light': 200,
  '300': 300, 'light': 300, 'leicht': 300,
  '400': 400, 'book': 400, 'normal': 400, 'buch': 400, 'regular': 400,
  '500': 500, 'kräftig': 500, 'medium': 500, 'kraeftig': 500,
  '600': 600, 'demi-bold': 600, 'halbfett': 600, 'demibold': 600,
  'demi bold': 600, 'semibold': 600, 'semi bold': 600, 'semi-bold': 600,
  '700': 700, 'dreiviertelfett': 700, 'bold': 700,
  '800': 800, 'extrabold': 800, 'fett': 800, 'extra-bold': 800,
  'ultrabold': 800, 'ultra-bold': 800, 'extra bold': 800, 'ultra bold': 800,
  '900': 900, 'heavy': 900, 'black': 900, 'extrafett': 900,
  '950': 950, 'extra-black': 950, 'extra black': 950, 'ultra-black': 950,
  'ultra black': 950,
};

String _label(Object? value) => switch (value) {
  final double number => '${Quantity(number)}',
  (hex: final String hex, opacity: final double opacity) => cssColorText(
    hex,
    opacity,
  ),
  (weight: final int weight, italic: final bool italic) =>
    italic ? tr('{0} italic', [weight]) : '$weight',
  final List<TokenShadow> shadows => [
    for (final s in shadows)
      [
        if (s.inset) tr('inner'),
        for (final n in [s.x, s.y, s.blur, s.spread]) _label(n),
        _label(s.color),
      ].join(' '),
  ].join(', '),
  final List<Object?> list => list.map(_label).join(', '),
  final Map<Object?, Object?> map => map.values.map(_label).join(' · '),
  _ => '$value',
};
