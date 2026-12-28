import 'package:flutter/widgets.dart';

import '../format/token_files.dart';
import '../l10n/l10n.dart';
import '../model/tokens.dart';
import '../platform/file_gateway.dart';
import 'code_view.dart';
import 'controls.dart';
import 'dialogs.dart';
import 'theme.dart';

enum TokenSource { files, folder }

/// Explains the import and asks where the tokens come from. `null` when
/// canceled.
Future<TokenSource?> askForTokenSource(BuildContext context) =>
    showPpPopover<TokenSource>(
      context,
      barrier: const Color(0x99000000),
      builder: (context) {
        final theme = PpTheme.of(context);
        void close([TokenSource? source]) => Navigator.of(context).pop(source);
        return PpDialog(
          title: tr('Import tokens'),
          text:
              tr(
                'A JSON file, several at once or a ZIP. With several files, '
                'the file names including their folder are the names of the '
                'sets. From a .penpot file, its tokens are imported.',
              ),
          width: 460,
          actions: [
            PpButton(label: tr('Cancel'), onTap: close),
            if (FileGateway.canOpenFolders)
              PpButton(
                label: tr('Choose folder'),
                onTap: () => close(TokenSource.folder),
              ),
            PpButton(
              label: tr('Choose files'),
              primary: true,
              onTap: () => close(TokenSource.files),
            ),
          ],
          child: Container(
            padding: const EdgeInsets.all(Sp.m),
            decoration: BoxDecoration(
              color: theme.colors.backgroundTertiary,
              borderRadius: BorderRadius.circular(8),
            ),
            child: Text(
              tr(
                'Importing tokens will override all your current tokens, sets '
                'and themes.',
              ),
              style: theme.type.bodySmall,
            ),
          ),
        );
      },
    );

/// Shows what was left behind by the import.
Future<void> showSkippedTokens(
  BuildContext context,
  Map<String, List<String>> skipped,
) => showPpPopover<void>(
  context,
  barrier: const Color(0x99000000),
  builder: (context) {
    final theme = PpTheme.of(context);
    return PpDialog(
      title: tr('Some tokens are missing'),
      text:
          tr('The rest has been imported. These could not be imported:'),
      width: 460,
      actions: [
        PpButton(
          label: tr('Close'),
          primary: true,
          onTap: () => Navigator.of(context).pop(),
        ),
      ],
      child: ConstrainedBox(
        constraints: const BoxConstraints(maxHeight: 320),
        child: ListView(
          shrinkWrap: true,
          children: [
            for (final MapEntry(key: reason, value: names)
                in skipped.entries) ...[
              Text('$reason (${names.length})', style: theme.type.bodySmall),
              const SizedBox(height: Sp.xxs),
              Text(
                [
                  ...names.take(20),
                  if (names.length > 20) tr(
                    '… and {0} more',
                    [names.length - 20],
                  ),
                ].join('\n'),
                style: theme.type.bodySmallMuted,
              ),
              const SizedBox(height: Sp.m),
            ],
          ],
        ),
      ),
    );
  },
);

/// Shows what the export writes. `true` for one file, `false` for several in a
/// ZIP, `null` when canceled.
Future<bool?> askForTokenExport(BuildContext context, TokenLibrary library) =>
    showPpPopover<bool>(
      context,
      barrier: const Color(0x99000000),
      builder: (_) => _ExportDialog(library: library),
    );

class _ExportDialog extends StatefulWidget {
  const _ExportDialog({required this.library});

  final TokenLibrary library;

  @override
  State<_ExportDialog> createState() => _ExportDialogState();
}

class _ExportDialogState extends State<_ExportDialog> {
  bool _asOne = true;
  late final String _json = tokenFileOf(widget.library);

  @override
  Widget build(BuildContext context) {
    final theme = PpTheme.of(context);
    void close([bool? asOne]) => Navigator.of(context).pop(asOne);
    return PpDialog(
      title: tr('Export tokens'),
      width: 560,
      actions: [
        PpButton(label: tr('Cancel'), onTap: close),
        PpButton(
          label: tr('Export'),
          primary: true,
          onTap: () => close(_asOne),
        ),
      ],
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          PpTabs(
            tabs: [(true, tr('One file')), (false, tr('Multiple files'))],
            value: _asOne,
            onChanged: (value) => setState(() => _asOne = value),
          ),
          const SizedBox(height: Sp.m),
          Flexible(
            child: Container(
              height: 360,
              clipBehavior: Clip.antiAlias,
              decoration: BoxDecoration(
                color: theme.colors.backgroundTertiary,
                borderRadius: BorderRadius.circular(8),
              ),
              child: _asOne
                  ? CodeView(code: _json, language: CodeLanguage.json)
                  : ListView(
                      padding: const EdgeInsets.all(Sp.m),
                      children: [
                        for (final name in widget.library.files.keys)
                          Padding(
                            padding: const EdgeInsets.symmetric(
                              vertical: Sp.xs,
                            ),
                            child: Row(
                              children: [
                                const PpIcon('document'),
                                const SizedBox(width: Sp.s),
                                Expanded(
                                  child: Text(
                                    name,
                                    maxLines: 1,
                                    overflow: TextOverflow.ellipsis,
                                    style: theme.type.bodySmall,
                                  ),
                                ),
                              ],
                            ),
                          ),
                      ],
                    ),
            ),
          ),
        ],
      ),
    );
  }
}
