import 'package:flutter/widgets.dart';

import '../editor/editor_controller.dart';
import '../editor/library_files.dart';
import '../l10n/l10n.dart';
import 'controls.dart';
import 'dialogs.dart';
import 'theme.dart';

/// Libraries of the open file: add from a `.penpot` file, update and remove.
Future<void> showLibraries(
  BuildContext context, {
  required EditorController controller,
  required Future<String?> Function(String? id) onPick,
}) => showPpPopover<void>(
  context,
  barrier: const Color(0x99000000),
  builder: (context) => ListenableBuilder(
    listenable: controller,
    builder: (context, _) => _LibraryDialog(
      libraries: controller.document == null
          ? const []
          : controller.libraries.linked,
      onPick: onPick,
      onRemove: (library) => controller.libraries.remove(library.id),
    ),
  ),
);

class _LibraryDialog extends StatefulWidget {
  const _LibraryDialog({
    required this.libraries,
    required this.onPick,
    required this.onRemove,
  });

  final List<LinkedLibrary> libraries;

  /// Asks for a file, with an ID only for the new version of it. Returns what
  /// became of it.
  final Future<String?> Function(String? id) onPick;

  /// Returns why it was not possible.
  final String? Function(LinkedLibrary library) onRemove;

  @override
  State<_LibraryDialog> createState() => _LibraryDialogState();
}

class _LibraryDialogState extends State<_LibraryDialog> {
  /// What happened last. The message at the bottom of the window would be
  /// behind the dialog.
  String? _notice;

  Future<void> _pick(String? id) async {
    final notice = await widget.onPick(id);
    if (mounted && notice != null) setState(() => _notice = notice);
  }

  static String _summary(LinkedLibrary library) {
    String? count(int number, String one, String many) =>
        number == 0 ? null : '$number ${number == 1 ? one : many}';
    final parts = [
      count(library.components, tr('component'), tr('components')),
      count(library.colors, tr('color'), tr('colors')),
      count(library.typographies, tr('typography'), tr('typographies')),
    ].nonNulls;
    return parts.isEmpty ? tr('Still empty') : parts.join(', ');
  }

  @override
  Widget build(BuildContext context) {
    final type = PpTheme.of(context).type;
    final libraries = widget.libraries;
    return PpDialog(
      title: tr('Libraries'),
      text:
          _notice ??
          (libraries.isEmpty
              ? tr(
                  'Use components, colors and typographies of other files. In '
                  'Penpot this is called “Download Penpot file”, any .penpot '
                  'file works here.',
                )
              : tr(
                  'To update, choose the new version of the file. Everything '
                  'that uses it follows, your own changes stay.',
                )),
      width: 480,
      actions: [
        PpButton(label: tr('Done'), onTap: () => Navigator.of(context).pop()),
        PpButton(
          label: tr('Add library'),
          primary: true,
          onTap: () => _pick(null),
        ),
      ],
      child: libraries.isEmpty
          ? null
          : SingleChildScrollView(
              child: Column(
                spacing: Sp.xs,
                children: [
                  for (final library in libraries)
                    Row(
                      children: [
                        Expanded(
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              Text(
                                library.name,
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                                style: type.bodySmall,
                              ),
                              Text(
                                _summary(library),
                                style: type.bodySmallMuted,
                              ),
                            ],
                          ),
                        ),
                        PpIconButton(
                          icon: 'reload',
                          label: tr('Update “{0}”', [library.name]),
                          onTap: () => _pick(library.id),
                        ),
                        PpIconButton(
                          icon: 'remove',
                          label: tr('Remove “{0}”', [library.name]),
                          onTap: () => setState(
                            () => _notice = widget.onRemove(library),
                          ),
                        ),
                      ],
                    ),
                ],
              ),
            ),
    );
  }
}
