import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';

import '../editor/editor_controller.dart';
import '../platform/key_map.dart';

/// Applies [event] if it is a shortcut for the style of the selected texts,
/// `text/shortcuts.cljs` in Penpot. They also work while typing.
bool onTextStyleKey(
  EditorController controller,
  KeyEvent event,
  Modifiers pressed,
  ValueChanged<String> onNotice,
) {
  final styles = controller.textStyles;
  if (event is KeyUpEvent || !styles.isPossible) return false;
  void run(String? Function() toggle) {
    if (toggle() case final notice?) onNotice(notice);
  }

  // Physical keys where Shift or Alt types something else.
  final VoidCallback? action = switch (pressed) {
    (command: true, alt: false, shift: false) => switch (event.logicalKey) {
      LogicalKeyboardKey.keyB => () => run(styles.toggleBold),
      LogicalKeyboardKey.keyI => () => run(styles.toggleItalic),
      LogicalKeyboardKey.keyU => () => styles.toggleLine('underline'),
      _ => null,
    },
    (command: true, alt: false, shift: true) => switch (event.physicalKey) {
      PhysicalKeyboardKey.period => () => styles.resize(1),
      PhysicalKeyboardKey.comma => () => styles.resize(-1),
      _ => null,
    },
    (command: false, alt: true, shift: true)
        when event.physicalKey == PhysicalKeyboardKey.digit5 =>
      () => styles.toggleLine('line-through'),
    _ => null,
  };
  if (action == null) return false;
  // Only the size goes on while a key is held.
  if (event is KeyDownEvent || pressed.shift && pressed.command) action();
  return true;
}
