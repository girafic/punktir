import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';

import '../format/json_utils.dart';
import '../l10n/l10n.dart';

/// On Apple devices it is Cmd, otherwise Ctrl.
bool get usesCmdKey =>
    defaultTargetPlatform == TargetPlatform.macOS ||
    defaultTargetPlatform == TargetPlatform.iOS;

/// Modifier keys that are pressed. Cmd and Ctrl count the same.
typedef Modifiers = ({bool command, bool alt, bool shift});

Modifiers get pressedModifiers {
  final keyboard = HardwareKeyboard.instance;
  return (
    command: keyboard.isMetaPressed || keyboard.isControlPressed,
    alt: keyboard.isAltPressed,
    shift: keyboard.isShiftPressed,
  );
}

/// A key with its modifiers that can trigger something.
@immutable
class KeyCombo {
  const KeyCombo(
    this.key, {
    this.command = false,
    this.alt = false,
    this.shift = false,
  });

  /// Label: A to Z, 0 to 9, F1 to F12, an arrow or one of the characters in
  /// [_signs].
  final String key;
  final bool command;
  final bool alt;
  final bool shift;

  static const Map<String, (LogicalKeyboardKey, PhysicalKeyboardKey)> _signs = {
    '↑': (LogicalKeyboardKey.arrowUp, PhysicalKeyboardKey.arrowUp),
    '↓': (LogicalKeyboardKey.arrowDown, PhysicalKeyboardKey.arrowDown),
    '←': (LogicalKeyboardKey.arrowLeft, PhysicalKeyboardKey.arrowLeft),
    '→': (LogicalKeyboardKey.arrowRight, PhysicalKeyboardKey.arrowRight),
    ',': (LogicalKeyboardKey.comma, PhysicalKeyboardKey.comma),
    '.': (LogicalKeyboardKey.period, PhysicalKeyboardKey.period),
    "'": (LogicalKeyboardKey.quoteSingle, PhysicalKeyboardKey.quote),
    r'\': (LogicalKeyboardKey.backslash, PhysicalKeyboardKey.backslash),
  };

  static final RegExp _plain = RegExp(r'^([A-Z0-9]|F([1-9]|1[0-2]))$');

  static bool _isKey(String key) =>
      _plain.hasMatch(key) || _signs.containsKey(key);

  static bool _isLetter(String key) =>
      key.length == 1 && key.compareTo('A') >= 0 && key.compareTo('Z') <= 0;

  /// Reads a shortcut as it appears in the menu, for example “⌥⌘⇧V” or “Ctrl
  /// Alt ⇧V”. `null` for everything that is not a single key.
  static KeyCombo? parse(String keys) {
    var rest = keys;
    bool take(List<String> names) {
      for (final name in names) {
        if (!rest.contains(name)) continue;
        rest = rest.replaceFirst(name, '');
        return true;
      }
      return false;
    }

    final command = take(['⌘', 'Ctrl ', tr('Ctrl ')]);
    final alt = take(const ['⌥', 'Alt ']);
    final shift = take(const ['⇧']);
    return _isKey(rest)
        ? KeyCombo(rest, command: command, alt: alt, shift: shift)
        : null;
  }

  /// Counterpart of [id].
  static KeyCombo? fromId(String id) {
    final parts = id.split('+');
    final key = parts.removeLast().toUpperCase();
    return _isKey(key)
        ? KeyCombo(
            key,
            command: parts.contains('cmd'),
            alt: parts.contains('alt'),
            shift: parts.contains('shift'),
          )
        : null;
  }

  /// The key that was pressed. `null` for keys that cannot be assigned.
  static KeyCombo? of(KeyEvent event, Modifiers pressed) {
    final key = _labelOf(event, pressed);
    return key == null
        ? null
        : KeyCombo(
            key,
            command: pressed.command,
            alt: pressed.alt,
            shift: pressed.shift,
          );
  }

  static String? _labelOf(KeyEvent event, Modifiers pressed) {
    final logical = event.logicalKey;
    final hid = event.physicalKey.usbHidUsage;
    // Alt changes the character on the Mac, then the physical key counts. For
    // digits it is Shift.
    if (pressed.alt && hid >= 0x70004 && hid <= 0x7001D) {
      return String.fromCharCode(0x41 + hid - 0x70004);
    }
    if (hid >= 0x7001E && hid <= 0x70027) return '${(hid - 0x7001E + 1) % 10}';
    final label = logical.keyLabel.toUpperCase();
    if (_plain.hasMatch(label)) return label;
    // The same exceptions for German keyboards as when triggering.
    if (event.physicalKey == PhysicalKeyboardKey.comma) return ',';
    if (event.physicalKey == PhysicalKeyboardKey.period) return '.';
    if (logical == LogicalKeyboardKey.numberSign) return "'";
    if (event.character == r'\') return r'\';
    for (final MapEntry(key: sign, value: (key, _)) in _signs.entries) {
      if (key == logical) return sign;
    }
    return null;
  }

  Modifiers get modifiers => (command: command, alt: alt, shift: shift);

  (LogicalKeyboardKey, PhysicalKeyboardKey) get _keys {
    if (_signs[key] case final sign?) return sign;
    if (_isLetter(key)) {
      final index = key.codeUnitAt(0) - 0x41;
      return (
        LogicalKeyboardKey(0x61 + index),
        PhysicalKeyboardKey(0x70004 + index),
      );
    }
    if (key.length > 1) {
      final index = int.parse(key.substring(1)) - 1;
      return (
        LogicalKeyboardKey(LogicalKeyboardKey.f1.keyId + index),
        PhysicalKeyboardKey(PhysicalKeyboardKey.f1.usbHidUsage + index),
      );
    }
    final digit = int.parse(key);
    return (
      LogicalKeyboardKey(LogicalKeyboardKey.digit0.keyId + digit),
      PhysicalKeyboardKey(digit == 0 ? 0x70027 : 0x7001E + digit - 1),
    );
  }

  SingleActivator get activator => SingleActivator(
    _keys.$1,
    meta: command && usesCmdKey,
    control: command && !usesCmdKey,
    alt: alt,
    shift: shift,
  );

  /// [event], as if this shortcut had been pressed.
  KeyEvent _instead(KeyEvent event) {
    final (logical, physical) = _keys;
    final character = key.length == 1 && !command && !alt
        ? (shift ? key : key.toLowerCase())
        : null;
    return event is KeyRepeatEvent
        ? KeyRepeatEvent(
            physicalKey: physical,
            logicalKey: logical,
            character: character,
            timeStamp: event.timeStamp,
          )
        : KeyDownEvent(
            physicalKey: physical,
            logicalKey: logical,
            character: character,
            timeStamp: event.timeStamp,
          );
  }

  /// For remembering, the same on every system.
  String get id => [
    if (command) 'cmd',
    if (alt) 'alt',
    if (shift) 'shift',
    key.toLowerCase(),
  ].join('+');

  /// As in the menu, see [parse].
  @override
  String toString() => usesCmdKey
      ? '${alt ? '⌥' : ''}${command ? '⌘' : ''}${shift ? '⇧' : ''}$key'
      : '${command ? tr('Ctrl ') : ''}${alt ? 'Alt ' : ''}'
            '${shift ? '⇧' : ''}$key';

  /// Why this shortcut cannot be assigned.
  String? get blocker {
    final bare = !command && !alt && !shift;
    if (bare && (key == 'G' || key == 'Z' || int.tryParse(key) != null)) {
      return tr('This key already has a fixed function.');
    }
    if (_signs.containsKey(key) && !command && '↑↓←→'.contains(key)) {
      return tr('The arrow keys move the selection.');
    }
    if (usesCmdKey && command && !shift && !alt && 'QHW'.contains(key)) {
      return tr('This shortcut belongs to macOS.');
    }
    if (command && !alt && (shift ? 'N' : 'TW').contains(key)) {
      return tr('This shortcut is for tabs and windows.');
    }
    return null;
  }

  @override
  bool operator ==(Object other) =>
      other is KeyCombo &&
      key == other.key &&
      command == other.command &&
      alt == other.alt &&
      shift == other.shift;

  @override
  int get hashCode => Object.hash(key, command, alt, shift);
}

/// Own keyboard shortcuts. An action here is the shortcut that it has by
/// default.
@immutable
class KeyMap {
  const KeyMap([this.changed = const {}]);

  factory KeyMap.fromJson(Object? json) {
    final result = <KeyCombo, KeyCombo?>{};
    for (final MapEntry(:key, :value) in (asJson(json) ?? const {}).entries) {
      final action = KeyCombo.fromId(key);
      if (action == null) continue;
      result[action] = value is String ? KeyCombo.fromId(value) : null;
    }
    return KeyMap(result);
  }

  /// Action → own shortcut, `null` means turned off.
  final Map<KeyCombo, KeyCombo?> changed;

  Json toJson() => {
    for (final MapEntry(:key, :value) in changed.entries) key.id: value?.id,
  };

  /// What triggers [action] now.
  KeyCombo? keysOf(KeyCombo action) =>
      changed.containsKey(action) ? changed[action] : action;

  /// Which action [pressed] triggers.
  KeyCombo? actionOf(KeyCombo pressed) {
    for (final MapEntry(:key, :value) in changed.entries) {
      if (value == pressed) return key;
    }
    return changed.containsKey(pressed) ? null : pressed;
  }

  /// Assigns [keys] to [action]. Whichever of [actions] had it before loses it.
  KeyMap bind(KeyCombo action, KeyCombo? keys, Iterable<KeyCombo> actions) =>
      KeyMap({
        for (final other in {...changed.keys, ...actions})
          if (other != action)
            if (keys != null && keysOf(other) == keys)
              other: null
            else if (changed.containsKey(other))
              other: changed[other],
        if (keys != action) action: keys,
      });

  /// Shortcut [keys] from a menu, the way it applies now.
  String shown(String keys) {
    if (changed.isEmpty) return keys;
    final action = KeyCombo.parse(keys);
    return action == null || !changed.containsKey(action)
        ? keys
        : changed[action]?.toString() ?? '';
  }

  /// Translates a key press into the one that the action has by default. `null`
  /// if it no longer means anything.
  (KeyEvent, Modifiers)? translate(KeyEvent event, Modifiers pressed) {
    if (changed.isEmpty) return (event, pressed);
    final combo = KeyCombo.of(event, pressed);
    if (combo == null) return (event, pressed);
    final action = actionOf(combo);
    if (action == combo) return (event, pressed);
    return action == null ? null : (action._instead(event), action.modifiers);
  }

  @override
  bool operator ==(Object other) =>
      other is KeyMap && mapEquals(changed, other.changed);

  @override
  int get hashCode => Object.hashAllUnordered(changed.keys);
}
