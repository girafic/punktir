import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:punktir/platform/key_map.dart';
import 'package:punktir/platform/settings.dart';

void main() {
  late Directory folder;
  File file() => File('${folder.path}/app/settings.json');
  AppSettings open() => AppSettings(file: () async => file());

  setUp(() => folder = Directory.systemTemp.createTempSync('settings'));
  tearDown(() => folder.deleteSync(recursive: true));

  test("without a file Penpot's defaults apply", () async {
    final settings = open();
    await settings.load();
    expect(settings.theme, ThemeChoice.dark);
    expect(settings.nudgeSmall, 1);
    expect(settings.nudgeBig, 10);
    expect(settings.rulers, isTrue);
    expect(settings.boardNames, isTrue);
    expect(settings.palette, isNull);
  });

  test('changes survive a restart', () async {
    final settings = open()
      ..theme = ThemeChoice.light
      ..nudgeBig = 8
      ..rulers = false
      ..palette = 'colors';
    await settings.saved;
    final next = open();
    await next.load();
    expect(next.theme, ThemeChoice.light);
    expect(next.nudgeBig, 8);
    expect(next.nudgeSmall, 1);
    expect(next.rulers, isFalse);
    expect(next.palette, 'colors');
  });

  test('a broken file does no harm', () async {
    file()
      ..createSync(recursive: true)
      ..writeAsStringSync('{"theme": 3, "nudgeSmall": -4, ');
    final settings = open();
    await settings.load();
    expect(settings.theme, ThemeChoice.dark);
    file().writeAsStringSync('{"theme": "colorful", "nudgeSmall": -4}');
    await settings.load();
    expect(settings.theme, ThemeChoice.dark);
    expect(settings.nudgeSmall, 1);
  });

  test('own shortcuts survive a restart', () async {
    const action = KeyCombo('D', command: true);
    const keys = KeyCombo('E', command: true, shift: true);
    final settings = open()..keys = const KeyMap().bind(action, keys, const []);
    await settings.saved;
    final next = open();
    await next.load();
    expect(next.keys.keysOf(action), keys);
    expect(next.keys, settings.keys);
  });

  test('the theme changes in turn', () {
    expect(ThemeChoice.dark.next, ThemeChoice.light);
    expect(ThemeChoice.light.next, ThemeChoice.system);
    expect(ThemeChoice.system.next, ThemeChoice.dark);
  });
}
