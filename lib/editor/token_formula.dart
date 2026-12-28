import 'dart:math' as math;

import '../l10n/l10n.dart';
import '../model/color_space.dart';
import '../model/css_color.dart';
import '../model/tokens.dart';

/// Resolves the value of a token: `{base} * 2`, `round({base} / 3)` or
/// `lighten({brand}, 0.2)`. Rules and functions are those of Tokenscript, which
/// Penpot uses for this: https://github.com/penpot/tokenscript-interpreter
///
/// The result is a [Quantity], a [FormulaColor], or `null` if [text] is no
/// formula. [valueOf] provides the value of a reference, besides these two also
/// as text.
Object? evaluateTokenFormula(
  String text,
  Object Function(String name) valueOf,
) {
  final parser = _Formula(text, valueOf);
  try {
    final value = parser.sum();
    if (!parser.atEnd) return null;
    return value is Quantity && parser.worked ? value.rounded : value;
  } on _Unreadable {
    return null;
  }
}

/// The formula is readable, but nothing comes out of it.
class TokenFormulaError implements Exception {
  const TokenFormulaError(this.message);

  final String message;
}

class _Unreadable implements Exception {
  const _Unreadable();
}

/// Font size that `rem` refers to.
const double _remBase = 16;

/// Number with its unit. One without a unit counts as pixels in the end.
class Quantity {
  const Quantity(this.value, [this.unit]);

  final double value;
  final String? unit;

  bool get isPercent => unit == '%';
  bool get isLength => unit == 'px' || unit == 'rem';

  double get inPixels => unit == 'rem' ? value * _remBase : value;

  Quantity get rounded => Quantity((value * 1e4).round() / 1e4, unit);

  @override
  String toString() {
    final text = value.toStringAsFixed(8).replaceFirst(RegExp(r'\.?0+$'), '');
    return '$text${unit ?? ''}';
  }
}

/// Color during calculation. It may go beyond sRGB and is only limited and
/// rounded at the end, otherwise nested functions would give a different result
/// than in Penpot.
class FormulaColor {
  const FormulaColor.rgb(ColorTriple rgb, [this.alpha = 1])
    : _rgb = rgb,
      _lch = null;

  const FormulaColor.oklch(ColorTriple lch, [this.alpha = 1])
    : _rgb = null,
      _lch = lch;

  final ColorTriple? _rgb;
  final ColorTriple? _lch;
  final double alpha;

  ColorTriple get rgb => _rgb ?? rgbOfOklab(oklab);
  ColorTriple get oklab => _lch != null ? oklabOfOklch(_lch) : oklabOf(_rgb!);
  ColorTriple get oklch => _lch ?? oklchOf(oklabOf(_rgb!));

  /// In whole color levels, as after `.to.rgb()`.
  FormulaColor get stepped {
    double step(double part) =>
        part.isFinite ? (part * 255).round().clamp(0, 255) / 255 : 0;
    final (r, g, b) = rgb;
    return FormulaColor.rgb((step(r), step(g), step(b)), alpha);
  }

  FormulaColor withAlpha(double alpha) => switch (_lch) {
    final lch? => FormulaColor.oklch(lch, alpha),
    null => FormulaColor.rgb(_rgb!, alpha),
  };

  CssColor get css {
    final (r, g, b) = stepped.rgb;
    return cssColorOf(r, g, b, alpha);
  }

  @override
  String toString() => cssColorText(css.hex, css.opacity);
}

/// Reads and calculates in one go, from left to right.
class _Formula {
  _Formula(this.source, this.valueOf);

  final String source;
  final Object Function(String name) valueOf;
  int _pos = 0;

  /// Whether something was calculated. A number that is just there stays
  /// unrounded.
  bool worked = false;

  /// Whether a slash currently separates the opacity, as in `rgb(255 0 0 /
  /// 50%)`, instead of dividing.
  bool _slashEnds = false;

  static final _spaces = RegExp(r'\s*');
  static final _number = RegExp(r'\d+\.?\d*|\.\d+');
  static final _unit = RegExp('%|[a-zA-Z]+');
  static final _word = RegExp('[a-zA-Z_][a-zA-Z0-9_-]*');
  static final _hex = RegExp('#[0-9a-fA-F]+');
  static final _convert = RegExp(r'\.to\.([a-zA-Z0-9]+)\(\s*\)');

  static const _units = {
    'px', 'rem', '%', 'em', 'deg', 'rad', 'turn', 'vw', 'vh', 'pt', 'cm', //
    'mm', 'in', 's', 'ms', 'fr',
  };

  bool get atEnd {
    _match(_spaces);
    return _pos == source.length;
  }

  Match? _match(Pattern pattern) {
    final match = pattern.matchAsPrefix(source, _pos);
    if (match != null) _pos = match.end;
    return match;
  }

  bool _take(String char) {
    final start = _pos;
    _match(_spaces);
    if (source.startsWith(char, _pos)) {
      _pos += char.length;
      return true;
    }
    _pos = start;
    return false;
  }

  // --- Calculating ----------------------------------------------------------

  Object sum() {
    var left = _product();
    while (true) {
      final plus = _take('+');
      if (!plus && !_take('-')) return left;
      final right = _quantity(_product());
      left = _added(_quantity(left), plus ? right : _negative(right));
    }
  }

  Object _product() {
    var left = _power();
    while (true) {
      final times = _take('*');
      if (!times && (_slashEnds || !_take('/'))) return left;
      final right = _quantity(_power());
      left = _scaled(_quantity(left), right, divide: !times);
    }
  }

  Object _power() {
    var left = _signed();
    while (_take('^')) {
      final base = _quantity(left);
      final exponent = _quantity(_signed());
      if (base.unit != null && exponent.unit != null) {
        throw TokenFormulaError(
          tr('The exponent has no unit, for example 2px ^ 3.'),
        );
      }
      left = _finite(
        math.pow(base.value, exponent.value).toDouble(),
        base.unit ?? exponent.unit,
      );
    }
    return left;
  }

  Object _signed() {
    if (_take('-')) return _negative(_quantity(_signed()));
    if (_take('+')) return _quantity(_signed());
    var value = _single();
    for (
      var match = _match(_convert);
      match != null;
      match = _match(_convert)
    ) {
      value = _converted(value, match[1]!.toLowerCase());
    }
    return value;
  }

  Quantity _quantity(Object value) => value is Quantity
      ? value
      : throw TokenFormulaError(tr('Colors cannot be used in calculations.'));

  static Quantity _negative(Quantity it) => Quantity(-it.value, it.unit);

  Quantity _finite(double value, String? unit) {
    worked = true;
    return value.isFinite
        ? Quantity(value, unit)
        : throw TokenFormulaError(tr('The result is not a number.'));
  }

  /// Percentages refer to the other side: `200px + 10%` is 220.
  Quantity _added(Quantity a, Quantity b) {
    if (a.isPercent != b.isPercent) {
      final (share, whole) = a.isPercent ? (a, b) : (b, a);
      return _finite(whole.value + share.value / 100 * whole.value, whole.unit);
    }
    final (left, right, unit) = _alike(a, b);
    return _finite(left + right, unit);
  }

  Quantity _scaled(Quantity a, Quantity b, {required bool divide}) {
    if (divide && b.value == 0) throw _byZero;
    double result(double x, double y) => divide ? x / y : x * y;
    if (a.isPercent != b.isPercent) {
      return a.isPercent
          ? _finite(result(a.value / 100, b.value), b.unit)
          : _finite(result(a.value, b.value / 100), a.unit);
    }
    final (left, right, unit) = _alike(a, b);
    return _finite(result(left, right), unit);
  }

  static TokenFormulaError get _byZero => TokenFormulaError(
    tr('Division by zero is not possible.'),
  );

  /// Both values in the same unit. A number without a unit takes that of the
  /// other.
  static (double, double, String?) _alike(Quantity a, Quantity b) {
    if (a.unit == b.unit || a.unit == null || b.unit == null) {
      return (a.value, b.value, a.unit ?? b.unit);
    }
    if (a.isLength && b.isLength) return (a.inPixels, b.inPixels, 'px');
    throw TokenFormulaError(
      tr('{0} and {1} cannot be combined.', [a.unit, b.unit]),
    );
  }

  // --- Single values --------------------------------------------------------

  Object _single() {
    _match(_spaces);
    if (_match(_number) case final match?) {
      final number = Quantity(double.parse(match[0]!));
      return _withUnit(number, required: true);
    }
    if (_match(tokenReference) case final match?) {
      return _withUnit(_referred(match[1]!.trim()));
    }
    if (_match(_hex) case final match?) return _colorNamed(match[0]!);
    if (_match('(') != null) {
      final outer = _slashEnds;
      _slashEnds = false;
      final value = sum();
      _slashEnds = outer;
      if (!_take(')')) throw const _Unreadable();
      return _withUnit(value);
    }
    final start = _pos;
    final word = _match(_word)?[0]?.toLowerCase();
    if (word == null) throw const _Unreadable();
    return _match('(') == null ? _colorNamed(word) : _called(word, start);
  }

  /// Attaches the unit that follows directly. With [required], no other word
  /// may be there, `2P` is no number.
  Object _withUnit(Object value, {bool required = false}) {
    final start = _pos;
    final unit = _match(_unit)?[0]?.toLowerCase();
    if (unit == null) return value;
    if (_units.contains(unit) && value is Quantity) {
      return Quantity(unit == 'px' ? value.inPixels : value.value, unit);
    }
    if (required) throw const _Unreadable();
    _pos = start;
    return value;
  }

  Object _referred(String name) => switch (valueOf(name)) {
    final Quantity value => value,
    final FormulaColor color => color,
    final String text =>
      evaluateTokenFormula(text, valueOf) ?? (throw const _Unreadable()),
    _ => throw TokenFormulaError(
      tr('“{0}” does not fit into a formula.', [name]),
    ),
  };

  static FormulaColor _colorNamed(String text) {
    final color = readCssColor(text);
    if (color == null) throw const _Unreadable();
    return FormulaColor.rgb((color.r, color.g, color.b), color.a);
  }

  static FormulaColor _converted(Object value, String space) {
    if (value is! FormulaColor) {
      throw TokenFormulaError(tr('.to only works with colors.'));
    }
    return switch (space) {
      'hex' || 'rgb' => value.stepped,
      'srgb' || 'hsl' || 'hsv' || 'hwb' => value,
      'oklab' || 'oklch' || 'lab' || 'lch' => value,
      _ => throw TokenFormulaError(
        tr('The color space “{0}” is not available here.', [space]),
      ),
    };
  }

  // --- Functions ------------------------------------------------------------

  Object _called(String name, int start) {
    worked = true;
    if (_cssColors.contains(name)) return _cssColor(name, start);
    final arguments = _arguments();
    if (_colorFunctions[name] case final function?) {
      return function(_Arguments(name, arguments));
    }
    final numbers = [for (final value in arguments) _quantity(value)];
    if (name == 'sum') {
      if (numbers.length < 2) throw _tooFew(name);
      return numbers.reduce(_added);
    }
    final function = _mathFunctions[name];
    if (function == null) {
      throw TokenFormulaError(
        tr('The function “{0}()” is not available here.', [name]),
      );
    }
    if (numbers.length < function.least) throw _tooFew(name);
    if (function.divides && numbers[1].value == 0) throw _byZero;
    final value = function.of([for (final number in numbers) number.value]);
    if (!value.isFinite) {
      throw TokenFormulaError(
        tr('“{0}()” does not work with this number.', [name]),
      );
    }
    final units = switch (function.unit) {
      _Unit.none => const <String>[],
      _Unit.first => [?numbers.first.unit],
      _Unit.any => [for (final number in numbers) ?number.unit],
    };
    return Quantity(value, units.firstOrNull);
  }

  static TokenFormulaError _tooFew(String name) =>
      TokenFormulaError(tr('“{0}()” is missing a value.', [name]));

  List<Object> _arguments() {
    final outer = _slashEnds;
    _slashEnds = false;
    final values = <Object>[];
    if (!_take(')')) {
      do {
        values.add(sum());
      } while (_take(','));
      if (!_take(')')) throw const _Unreadable();
    }
    _slashEnds = outer;
    return values;
  }

  static const _cssColors = {
    'rgb', 'rgba', 'hsl', 'hsla', 'hwb', 'lab', 'lch', 'oklab', 'oklch', //
    'color',
  };

  /// `rgb()` and the other colors from CSS. Besides their notations, a color
  /// with a new opacity works too, `rgba({brand}, 0.5)`.
  FormulaColor _cssColor(String name, int start) {
    final inside = _pos;
    // Without references and formulas, the part that knows CSS reads it.
    final end = source.indexOf(')', inside);
    if (end < 0) throw const _Unreadable();
    final plain = source.substring(start, end + 1);
    if (!(plain.contains('/') && plain.contains(','))) {
      if (readCssColor(plain) case final color? when name != 'oklch') {
        _pos = end + 1;
        return FormulaColor.rgb((color.r, color.g, color.b), color.a);
      }
    }
    final parts = _cssParts();
    if (parts.isEmpty) throw _tooFew(name);
    if (parts.first case final FormulaColor color) {
      final hsl = name.startsWith('hsl');
      return (hsl ? color : color.stepped).withAlpha(
        parts.length > 1 ? _alpha(parts[1]) : color.alpha,
      );
    }
    final numbers = [for (final part in parts) _quantity(part)];
    if (numbers.length < 3) throw _tooFew(name);
    final alpha = numbers.length > 3 ? _alpha(numbers[3]) : 1.0;
    final [a, b, c, ...] = numbers;
    if (name == 'oklch' && !b.isPercent) {
      final light = a.isPercent ? a.value / 100 : a.value;
      return FormulaColor.oklch((light, b.value, c.value), alpha);
    }
    final color = readCssColor('$name($a $b $c)');
    if (color == null) throw const _Unreadable();
    return FormulaColor.rgb((color.r, color.g, color.b), alpha);
  }

  double _alpha(Object part) {
    final value = _quantity(part);
    final share = value.isPercent ? value.value / 100 : value.value;
    return share.clamp(0.0, 1.0);
  }

  /// Values up to the bracket, separated by commas, spaces, or by a slash
  /// before the opacity.
  List<Object> _cssParts() {
    final outer = _slashEnds;
    final values = <Object>[];
    _slashEnds = !_hasComma();
    while (!_take(')')) {
      values.add(_slashEnds ? _signed() : sum());
      if (!_take(',')) _take('/');
    }
    _slashEnds = outer;
    return values;
  }

  /// Whether a comma comes before the closing bracket that does not belong to
  /// an inner call.
  bool _hasComma() {
    var depth = 0;
    for (var i = _pos; i < source.length; i++) {
      switch (source[i]) {
        case '(':
          depth++;
        case ')':
          if (depth-- == 0) return false;
        case ',' when depth == 0:
          return true;
      }
    }
    return false;
  }
}

/// Values of a color function.
class _Arguments {
  const _Arguments(this.name, this.values);

  final String name;
  final List<Object> values;

  FormulaColor color(int index) => switch (values.elementAtOrNull(index)) {
    final FormulaColor color => color,
    null => throw _Formula._tooFew(name),
    _ => throw TokenFormulaError(tr('“{0}()” needs a color here.', [name])),
  };

  /// Fraction from 0 to 1. Penpot does not accept percentages here.
  double amount(int index, double fallback) =>
      switch (values.elementAtOrNull(index)) {
        null => fallback,
        Quantity(unit: null, :final value) => value,
        final Quantity it when it.isPercent => throw TokenFormulaError(
          tr(
            'The amount in “{0}()” has no percent sign, for example {1} '
            'instead of {2}.',
            [name, Quantity(it.value / 100), it],
          ),
        ),
        _ => throw TokenFormulaError(
          tr('The amount in “{0}()” is a number from 0 to 1.', [name]),
        ),
      };
}

/// All except `rgb()` and its relatives give an opaque color, even if the
/// original one is translucent. This is how Penpot does it.
final Map<String, FormulaColor Function(_Arguments)> _colorFunctions = {
  'lighten': (it) {
    final (l, a, b) = it.color(0).oklab;
    final light = l + (1 - l) * it.amount(1, 0.25);
    return FormulaColor.oklch(oklchOf((light > 1 ? 1 : light, a, b)));
  },
  'darken': (it) {
    final (l, a, b) = it.color(0).oklab;
    final light = l * (1 - it.amount(1, 0.25));
    return FormulaColor.oklch(oklchOf((light < 0 ? 0 : light, a, b)));
  },
  'saturate': (it) {
    final (l, c, h) = it.color(0).oklch;
    final chroma = c * (1 + it.amount(1, 0.25));
    return FormulaColor.oklch((l, chroma > 0.4 ? 0.4 : chroma, h));
  },
  'desaturate': (it) {
    final (l, c, h) = it.color(0).oklch;
    final chroma = c * (1 - it.amount(1, 0.25));
    return FormulaColor.oklch((l, chroma < 0 ? 0 : chroma, h));
  },
  'mix': _mixed,
  'invert': (it) {
    final (r, g, b) = it.color(0).stepped.rgb;
    return FormulaColor.rgb((1 - r, 1 - g, 1 - b));
  },
};

/// Mixes in OKLCH, the hue on the shorter way. White, gray and black have no
/// hue, but count here with the one that happens to come out of the conversion.
/// Penpot calculates the same way.
FormulaColor _mixed(_Arguments it) {
  final (l1, c1, h1) = it.color(0).oklch;
  final (l2, c2, h2) = it.color(1).oklch;
  final amount = it.amount(2, 0.5);
  var turn = h2 - h1;
  if (turn > 180) turn -= 360;
  if (turn < -180) turn += 360;
  var hue = h1 + turn * amount;
  if (hue < 0) hue += 360;
  if (hue >= 360) hue -= 360;
  return FormulaColor.oklch((
    l1 + (l2 - l1) * amount,
    c1 + (c2 - c1) * amount,
    hue,
  ));
}

/// Which unit the result gets: none, that of the first value or the first one
/// that occurs.
enum _Unit { none, first, any }

class _MathFunction {
  const _MathFunction(
    this.of, {
    this.least = 1,
    this.unit = _Unit.first,
    this.divides = false,
  });

  final double Function(List<double> values) of;

  /// How many values are needed at least.
  final int least;
  final _Unit unit;

  /// Whether the second value is a divisor.
  final bool divides;
}

double _log(num value) => value > 0 ? math.log(value) : double.nan;

double _rounded(double value) => (value + 0.5).floorToDouble();

final Map<String, _MathFunction> _mathFunctions = {
  for (final MapEntry(key: name, value: of) in _ofOne.entries)
    name: _MathFunction((v) => of(v[0])),
  'log': _MathFunction((v) => _log(v[0]) / (v.length > 1 ? _log(v[1]) : 1)),
  'round_to': _MathFunction((v) {
    final factor = math.pow(10, v.length > 1 ? v[1] : 0);
    return _rounded(v[0] * factor) / factor;
  }),
  'pow': _MathFunction((v) => math.pow(v[0], v[1]).toDouble(), least: 2),
  'mod': _MathFunction(
    (v) => (v[0].remainder(v[1]) + v[1]).remainder(v[1]),
    least: 2,
    divides: true,
  ),
  'remainder': _MathFunction(
    (v) => v[0].remainder(v[1]),
    least: 2,
    divides: true,
  ),
  'min': _MathFunction((v) => v.reduce(math.min), unit: _Unit.any),
  'max': _MathFunction((v) => v.reduce(math.max), unit: _Unit.any),
  'average': _MathFunction(
    (v) => v.reduce((a, b) => a + b) / v.length,
    unit: _Unit.any,
  ),
  'hypot': _MathFunction(
    (v) => math.sqrt(v.fold(0, (sum, x) => sum + x * x)),
    unit: _Unit.any,
  ),
  'sign': _MathFunction((v) => v[0].sign, unit: _Unit.none),
  'atan2': _MathFunction(
    (v) => math.atan2(v[0], v[1]),
    least: 2,
    unit: _Unit.none,
  ),
  'pi': _MathFunction((_) => math.pi, least: 0, unit: _Unit.none),
};

final Map<String, double Function(double)> _ofOne = {
  'round': _rounded,
  'abs': (x) => x.abs(),
  'sqrt': math.sqrt,
  'floor': (x) => x.floorToDouble(),
  'ceil': (x) => x.ceilToDouble(),
  'trunc': (x) => x.truncateToDouble(),
  'cbrt': (x) {
    final root = x.sign * math.pow(x.abs(), 1 / 3);
    // The power narrowly misses whole roots.
    final whole = root.roundToDouble();
    return whole * whole * whole == x ? whole : root;
  },
  'exp': math.exp,
  'expm1': (x) => math.exp(x) - 1,
  'ln': _log,
  'log10': (x) => _log(x) / math.ln10,
  'log2': (x) => _log(x) / math.ln2,
  'log1p': (x) => _log(1 + x),
  'sin': math.sin,
  'cos': math.cos,
  'tan': math.tan,
  'asin': math.asin,
  'acos': math.acos,
  'atan': math.atan,
  'sinh': (x) => (math.exp(x) - math.exp(-x)) / 2,
  'cosh': (x) => (math.exp(x) + math.exp(-x)) / 2,
  'tanh': (x) => 1 - 2 / (math.exp(2 * x) + 1),
  'asinh': (x) => _log(x + math.sqrt(x * x + 1)),
  'acosh': (x) => x < 1 ? double.nan : _log(x + math.sqrt(x * x - 1)),
  'atanh': (x) => 0.5 * _log((1 + x) / (1 - x)),
};
