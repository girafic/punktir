import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:punktir/editor/resize.dart';

/// The cases come from a literal port of Penpot's
/// `app.common.geom.shapes.constraints`, all 25 combinations, each with and
/// without rotation of container and child.
void main() {
  test('constraints calculate like Penpot', () {
    final cases =
        jsonDecode(File('test/constraints_fixture.json').readAsStringSync())
            as List;
    List<Offset> points(Object? value) => [
      for (final p in value! as List)
        Offset(((p as List)[0] as num).toDouble(), (p[1] as num).toDouble()),
    ];
    expect(cases, hasLength(100));
    for (final (index, item) in cases.indexed) {
      final c = item as Map;
      final child = points(c['child']);
      final result = constraintTransform(
        child: child,
        horizontal: AxisConstraint.values.byName(c['h'] as String),
        vertical: AxisConstraint.values.byName(c['v'] as String),
        before: points(c['before']),
        after: points(c['after']),
      );
      final expected = points(c['expected']);
      for (var i = 0; i < 4; i++) {
        expect(
          (result.page.apply(child[i]) - expected[i]).distance,
          lessThan(0.05),
          reason: 'case $index: ${c['h']}/${c['v']}, corner $i',
        );
      }
    }
  });
}
