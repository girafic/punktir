import 'package:flutter_test/flutter_test.dart';
import 'package:punktir/model/svg_path.dart';

void main() {
  void expectBounds(
    String d,
    double left,
    double top,
    double right,
    double bottom,
  ) {
    final box = parseSvgPath(d).bounds;
    expect(box.left, closeTo(left, 0.001), reason: '$d left');
    expect(box.top, closeTo(top, 0.001), reason: '$d top');
    expect(box.right, closeTo(right, 0.001), reason: '$d right');
    expect(box.bottom, closeTo(bottom, 0.001), reason: '$d bottom');
  }

  test('reads absolute and relative commands', () {
    expectBounds('M10 20L30 40', 10, 20, 30, 40);
    expectBounds('m10,20 20,20', 10, 20, 30, 40);
    expectBounds('M10 20h20v20H10z', 10, 20, 30, 40);
    // Without separators, the way optimizers output it.
    expectBounds('M.5.5l1-1', 0.5, -0.5, 1.5, 0.5);
  });

  test('measures curves at their vertex and not at the handles', () {
    expectBounds('M0 0C0 40 100 40 100 0', 0, 0, 100, 30);
    expectBounds('M0 0Q50 40 100 0', 0, 0, 100, 20);
    // Mirrored handle: the second half hangs down.
    expectBounds('M0 0Q50 40 100 0T200 0', 0, -20, 200, 20);
    expectBounds('M0 0C0 40 100 40 100 0S200-40 200 0', 0, -30, 200, 30);
  });

  test('converts arcs to curves', () {
    expectBounds('M0 50A50 50 0 0 1 100 50', 0, 0, 100, 50);
    expectBounds('M0 50A50 50 0 0 0 100 50', 0, 50, 100, 100);
    // Radii that are too small grow until the arc reaches.
    expectBounds('M0 0a1 1 0 0 1 10 0', 0, -5, 10, 0);
    // Flags without spaces in between.
    expectBounds('M0 50A50 50 0 01100 50', 0, 0, 100, 50);
  });

  test('keeps everything before an error', () {
    for (final d in ['', 'L10 10', 'M10']) {
      expect(parseSvgPath(d).segments, isEmpty, reason: d);
    }
    expect(parseSvgPath('M0 0L10 10X5 5').segments, hasLength(2));
    expect(parseSvgPath('M0 0L10 10 20').segments, hasLength(2));
  });
}
