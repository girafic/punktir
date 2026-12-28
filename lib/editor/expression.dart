/// Evaluates input in number fields: `+ - * /`, brackets, comma or point.
/// Unreadable input yields `null`.
double? evaluateExpression(String input) {
  final parser = _Parser(
    input.replaceAll(',', '.').replaceAll(RegExp(r'\s'), ''),
  );
  final value = parser.sum();
  return value != null && parser.done && value.isFinite ? value : null;
}

class _Parser {
  _Parser(this.source);

  static final _number = RegExp(r'\d+\.?\d*|\.\d+');

  final String source;
  int _pos = 0;

  bool get done => _pos == source.length;

  bool _take(String char) {
    if (_pos < source.length && source[_pos] == char) {
      _pos++;
      return true;
    }
    return false;
  }

  double? sum() {
    var left = _product();
    while (left != null) {
      final plus = _take('+');
      if (!plus && !_take('-')) return left;
      final right = _product();
      if (right == null) return null;
      left = plus ? left + right : left - right;
    }
    return null;
  }

  double? _product() {
    var left = _factor();
    while (left != null) {
      final times = _take('*');
      if (!times && !_take('/')) return left;
      final right = _factor();
      if (right == null) return null;
      left = times ? left * right : left / right;
    }
    return null;
  }

  double? _factor() {
    if (_take('-')) {
      final value = _factor();
      return value == null ? null : -value;
    }
    if (_take('+')) return _factor();
    if (_take('(')) {
      final value = sum();
      return _take(')') ? value : null;
    }
    final match = _number.matchAsPrefix(source, _pos);
    if (match == null) return null;
    _pos = match.end;
    return double.parse(match[0]!);
  }
}

/// Number without needless decimals, as in Penpot's sidebar.
String formatNumber(double value) {
  final text = value.toStringAsFixed(2);
  final trimmed = text.replaceFirst(RegExp(r'\.?0+$'), '');
  return trimmed == '-0' ? '0' : trimmed;
}
