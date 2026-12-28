import 'package:flutter_test/flutter_test.dart';
import 'package:punktir/editor/expression.dart';

void main() {
  test('calculates with operator precedence, brackets and commas', () {
    expect(evaluateExpression('100 + 20 * 2'), 140);
    expect(evaluateExpression('(100+20)/2'), 60);
    expect(evaluateExpression('-12,5'), -12.5);
  });

  test('rejects nonsense', () {
    for (final input in ['', 'abc', '1+', '1/0', '(2', '2)']) {
      expect(evaluateExpression(input), isNull, reason: input);
    }
  });

  test('formats without needless zeros', () {
    expect(formatNumber(12), '12');
    expect(formatNumber(100), '100');
    expect(formatNumber(12.5), '12.5');
    expect(formatNumber(-0.001), '0');
  });
}
