import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';

enum HeldKey { shift, alt, command }

/// The modifier keys: those of a keyboard, and those that the touch bar holds
/// for devices without one.
///
/// Whatever the mouse or a finger does asks here and not [HardwareKeyboard].
class HeldKeys extends ChangeNotifier {
  HeldKeys._();

  static final HeldKeys instance = HeldKeys._();

  final Set<HeldKey> _held = {};

  /// Whether the touch bar holds [key].
  bool isHeld(HeldKey key) => _held.contains(key);

  /// Holds [key] until the next time.
  void toggle(HeldKey key) {
    if (!_held.remove(key)) _held.add(key);
    notifyListeners();
  }

  void release() {
    if (_held.isEmpty) return;
    _held.clear();
    notifyListeners();
  }

  static HardwareKeyboard get _keyboard => HardwareKeyboard.instance;

  bool get isShiftPressed => isHeld(HeldKey.shift) || _keyboard.isShiftPressed;
  bool get isAltPressed => isHeld(HeldKey.alt) || _keyboard.isAltPressed;

  /// Cmd and Ctrl count the same everywhere.
  bool get isCommandPressed =>
      isHeld(HeldKey.command) ||
      _keyboard.isMetaPressed ||
      _keyboard.isControlPressed;
}
