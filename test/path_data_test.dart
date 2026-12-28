import 'package:flutter_test/flutter_test.dart';
import 'package:punktir/model/path_data.dart';

void main() {
  test('reads SVG strings including Java exponents', () {
    final data = PathData.parse('M1.5,-2.0L1.0E-5,3C1,2,3,4,5,6Z');
    expect(data.segments.map((s) => s.type), [
      SegmentType.move,
      SegmentType.line,
      SegmentType.curve,
      SegmentType.close,
    ]);
    expect(data.segments[1].x, 1e-5);
    expect(data.segments[2].c2y, 4);
    expect(data.isOpen, isFalse);
  });

  test('keeps the notation of the source', () {
    expect(PathData.parse('M0.5,0.5L1.5,1.5').toJson(), 'M0.5,0.5L1.5,1.5');
    final list = PathData.parse([
      {
        'command': 'move-to',
        'params': {'x': 1, 'y': 2},
      },
      {
        'command': 'line-to',
        'params': {'x': 3, 'y': 4},
      },
    ]);
    expect(list.toJson(), isA<List<Object?>>());
    expect(list.isOpen, isTrue);
  });

  test('unknown commands get noticed instead of disappearing', () {
    expect(() => PathData.parse('M0,0A1,1,0,0,1,2,2'), throwsFormatException);
  });
}
