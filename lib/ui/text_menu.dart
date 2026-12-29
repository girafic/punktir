import 'package:flutter/widgets.dart';

import '../l10n/l10n.dart';
import 'canvas_menu.dart';

/// Menu of a text field, by right click or long press, after
/// `text-context-menu*` in Penpot. On tablets without a keyboard the only way
/// to paste something.
Widget ppTextMenu(
  BuildContext context,
  EditableTextState field, {
  void Function({required bool cuts})? onCopy,
  VoidCallback? onPaste,
}) {
  const command = MenuEntry.command;
  final anchors = field.contextMenuAnchors;
  VoidCallback? of(ContextMenuButtonType type) => field.contextMenuButtonItems
      .where((item) => item.type == type)
      .firstOrNull
      ?.onPressed;
  VoidCallback? copy(ContextMenuButtonType type, {required bool cuts}) {
    final action = of(type);
    return action == null || onCopy == null ? action : () => onCopy(cuts: cuts);
  }

  MenuEntry entry(String label, String keys, VoidCallback? action) =>
      MenuEntry(label, action ?? () {}, keys: keys, enabled: action != null);
  final hasText = field.textEditingValue.text.isNotEmpty;
  return CanvasMenu(
    at: anchors.secondaryAnchor ?? anchors.primaryAnchor,
    entries: [
      entry(
        tr('Cut'),
        command('X'),
        copy(ContextMenuButtonType.cut, cuts: true),
      ),
      entry(
        tr('Copy'),
        command('C'),
        copy(ContextMenuButtonType.copy, cuts: false),
      ),
      entry(
        tr('Paste'),
        command('V'),
        onPaste ?? of(ContextMenuButtonType.paste),
      ),
      // macOS has it in the menu bar, Flutter leaves it out there.
      MenuEntry(
        tr('Select all'),
        () => field.selectAll(SelectionChangedCause.toolbar),
        keys: command('A'),
        enabled: hasText,
        gap: true,
      ),
    ],
    onClose: field.hideToolbar,
  );
}
