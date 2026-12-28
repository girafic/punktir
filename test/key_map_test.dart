import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:punktir/platform/key_map.dart';
import 'package:punktir/ui/shortcuts_dialog.dart';

void main() {
  const duplicate = KeyCombo('D', command: true);
  const scale = KeyCombo('K');
  const actions = [duplicate, scale, KeyCombo('E')];
  const none = (command: false, alt: false, shift: false);
  const command = (command: true, alt: false, shift: false);

  KeyDownEvent press(LogicalKeyboardKey key, PhysicalKeyboardKey physical) =>
      KeyDownEvent(
        physicalKey: physical,
        logicalKey: key,
        timeStamp: Duration.zero,
      );

  group('KeyCombo', () {
    test('reads what the menus say, on both keyboards', () {
      for (final (apple, other, combo) in const [
        ('⌘D', 'Ctrl D', duplicate),
        (
          '⌥⌘⇧V',
          'Ctrl Alt ⇧V',
          KeyCombo('V', command: true, alt: true, shift: true),
        ),
        ('⌥N', 'Alt N', KeyCombo('N', alt: true)),
        ('⇧,', '⇧,', KeyCombo(',', shift: true)),
        ('⌘⇧↑', 'Ctrl ⇧↑', KeyCombo('↑', command: true, shift: true)),
        ('F5', 'F5', KeyCombo('F5')),
      ]) {
        expect(KeyCombo.parse(apple), combo);
        expect(KeyCombo.parse(other), combo);
        expect(KeyCombo.parse('$combo'), combo);
        expect(KeyCombo.fromId(combo.id), combo);
      }
      for (final keys in const [
        '0–9',
        'G V',
        'Arrows',
        'Space',
        'Esc',
        'Alt ',
        '?',
        '',
      ]) {
        expect(KeyCombo.parse(keys), isNull, reason: keys);
      }
    });

    test('recognizes pressed keys', () {
      // With Alt, the Mac types a different character, then the position
      // counts.
      expect(
        KeyCombo.of(
          press(const LogicalKeyboardKey(0xE5), PhysicalKeyboardKey.keyA),
          (command: false, alt: true, shift: false),
        ),
        const KeyCombo('A', alt: true),
      );
      // Z and Y are swapped on German keyboards.
      expect(
        KeyCombo.of(
          press(LogicalKeyboardKey.keyZ, PhysicalKeyboardKey.keyY),
          command,
        ),
        const KeyCombo('Z', command: true),
      );
      expect(
        KeyCombo.of(
          press(LogicalKeyboardKey.exclamation, PhysicalKeyboardKey.digit1),
          (command: false, alt: false, shift: true),
        ),
        const KeyCombo('1', shift: true),
      );
      expect(
        KeyCombo.of(
          press(LogicalKeyboardKey.escape, PhysicalKeyboardKey.escape),
          none,
        ),
        isNull,
      );
    });

    test('some keys stay what they are', () {
      expect(const KeyCombo('5').blocker, isNotNull);
      expect(const KeyCombo('G').blocker, isNotNull);
      expect(const KeyCombo('↑', shift: true).blocker, isNotNull);
      expect(const KeyCombo('↑', command: true).blocker, isNull);
      expect(const KeyCombo('J').blocker, isNull);
    });
  });

  group('KeyMap', () {
    test('a taken shortcut moves to the new action', () {
      final map = const KeyMap().bind(scale, duplicate, actions);
      expect(map.keysOf(scale), duplicate);
      expect(map.keysOf(duplicate), isNull);
      expect(map.actionOf(duplicate), scale);
      expect(map.actionOf(scale), isNull);
      expect(map.shown('$scale'), '$duplicate');
      expect(map.shown('$duplicate'), '');
      expect(map.shown('G V'), 'G V');

      // After a reset, the one has its own again, the other stays off until it
      // is reset too.
      final back = map.bind(scale, scale, actions);
      expect(back.keysOf(scale), scale);
      expect(back.keysOf(duplicate), isNull);
      expect(back.bind(duplicate, duplicate, actions), const KeyMap());
    });

    test('translates key presses', () {
      final map = const KeyMap().bind(duplicate, const KeyCombo('F6'), actions);
      final (event, keys) = map.translate(
        press(LogicalKeyboardKey.f6, PhysicalKeyboardKey.f6),
        none,
      )!;
      expect(event.logicalKey, LogicalKeyboardKey.keyD);
      expect(event.physicalKey, PhysicalKeyboardKey.keyD);
      expect(keys, command);
      expect(
        map.translate(
          press(LogicalKeyboardKey.keyD, PhysicalKeyboardKey.keyD),
          command,
        ),
        isNull,
      );
      final other = press(LogicalKeyboardKey.keyR, PhysicalKeyboardKey.keyR);
      expect(map.translate(other, none), (other, none));
    });
  });

  test('no shortcut appears twice in the overview', () {
    final seen = <KeyCombo, String>{};
    for (final MapEntry(key: title, value: entries)
        in shortcutGroups().entries) {
      if (const {'Edit paths', 'Tabs'}.contains(title)) continue;
      for (final (label, keys) in entries) {
        final combo = KeyCombo.parse(keys);
        if (combo == null) continue;
        expect(seen[combo], isNull, reason: '$label and ${seen[combo]}');
        seen[combo] = label;
      }
    }
  });
}
