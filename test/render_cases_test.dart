import 'dart:io';

import 'package:flutter_test/flutter_test.dart';

import 'fonts.dart';
import 'render_cases.dart';

/// Stores the pictures that those from real computers can be compared with.
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test('comparison pictures', () async {
    await loadFonts();
    final cases = await renderCases('.');
    expect(cases.length, greaterThan(20));
    for (final MapEntry(key: name, value: bytes) in cases.entries) {
      File('build/shots/fall-$name.png')
        ..createSync(recursive: true)
        ..writeAsBytesSync(bytes);
    }
  });
}
