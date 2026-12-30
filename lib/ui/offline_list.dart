import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/widgets.dart';

import '../l10n/l10n.dart';
import '../online/accounts.dart';
import '../platform/offline_files.dart';
import '../platform/settings.dart';
import 'canvas_menu.dart';
import 'controls.dart';
import 'dialogs.dart';
import 'theme.dart';
import 'tooltip.dart';

/// Files from the server that this device has as well. They open without a
/// connection too.
class OfflineList extends StatelessWidget {
  const OfflineList({
    super.key,
    required this.files,
    required this.accounts,
    required this.onOpen,
  });

  final OfflineFiles files;
  final PenpotAccounts accounts;
  final ValueChanged<OfflineFile>? onOpen;

  /// This many are shown, more only if they have changes.
  static const int _most = 6;

  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: Listenable.merge([files, accounts]),
    builder: (context, _) {
      final all = files.of(accounts.all);
      if (all.isEmpty) return const SizedBox.shrink();
      final changed = all.where((file) => file.hasChanges).length;
      var left = math.max(0, _most - changed);
      return Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          Text(
            tr('Available offline'),
            style: PpTheme.of(context).type.bodySmallMuted,
          ),
          const SizedBox(height: Sp.xs),
          for (final file in all)
            if (file.hasChanges || left-- > 0) _row(context, file),
        ],
      );
    },
  );

  Widget _row(BuildContext context, OfflineFile file) {
    final PpTheme(:colors, :type) = PpTheme.of(context);
    final onOpen = this.onOpen;
    return Semantics(
      button: true,
      child: Hover(
        builder: (context, hovered) => GestureDetector(
          behavior: HitTestBehavior.opaque,
          onTap: onOpen == null ? null : () => onOpen(file),
          onSecondaryTapUp: (details) =>
              _openMenu(context, file, details.globalPosition),
          onLongPressStart: (details) =>
              _openMenu(context, file, details.globalPosition),
          child: Container(
            constraints: const BoxConstraints(maxWidth: 400),
            padding: const EdgeInsets.symmetric(
              horizontal: Sp.s,
              vertical: Sp.xs,
            ),
            decoration: BoxDecoration(
              color: hovered ? colors.backgroundTertiary : null,
              borderRadius: BorderRadius.circular(8),
            ),
            child: Row(
              mainAxisSize: MainAxisSize.min,
              spacing: Sp.s,
              children: [
                Flexible(
                  child: Text(
                    file.name,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: type.bodySmall,
                  ),
                ),
                if (file.hasChanges)
                  PpTooltip(
                    message:
                        file.problem ??
                        tr(
                          'The server does not have your changes yet. They '
                          'are sent as soon as it can be reached.',
                        ),
                    child: Text(
                      file.problem == null
                          ? tr('Waiting for the server')
                          : tr('Not sent yet'),
                      style: type.bodySmall.copyWith(
                        color: colors.accentWarning,
                      ),
                    ),
                  )
                else
                  Text(L10n.ago(file.opened), style: type.bodySmallMuted),
              ],
            ),
          ),
        ),
      ),
    );
  }

  void _openMenu(BuildContext context, OfflineFile file, Offset at) =>
      unawaited(
        showPpMenu(context, at, [
          if (onOpen case final open?)
            MenuEntry(tr('Open file'), () => open(file)),
          MenuEntry(
            tr('Remove from this device'),
            () => unawaited(_remove(context, file)),
          ),
        ]),
      );

  Future<void> _remove(BuildContext context, OfflineFile file) async {
    if (file.hasChanges &&
        !await askToAgree(
          context,
          title: tr('Discard changes?'),
          text: tr(
            'The server does not have your changes to “{0}” yet. Without the '
            'copy on this device they are gone.',
            [file.name],
          ),
          label: tr('Discard'),
          isDanger: true,
        )) {
      return;
    }
    await files.remove(file);
  }
}

/// Whether files from the server stay on this device.
class OfflineField extends StatelessWidget {
  const OfflineField({super.key, required this.files, required this.settings});

  final OfflineFiles files;
  final AppSettings settings;

  static String _sizeOf(int bytes) => bytes < 1 << 20
      ? tr('{0} KB', [(bytes / 1024).ceil()])
      : tr('{0} MB', [(bytes / (1 << 20)).round()]);

  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: Listenable.merge([files, settings]),
    builder: (context, _) => Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      mainAxisSize: MainAxisSize.min,
      spacing: Sp.s,
      children: [
        PpCheck(
          label: tr('Keep files from the server on this device'),
          value: settings.keepsOffline,
          onChanged: (value) {
            settings.keepsOffline = value;
            if (!value) unawaited(files.clear());
          },
        ),
        Text(
          [
            tr(
              'The {0} files you opened last also open without a connection. '
              'What you change meanwhile waits here until the server is back.',
              [OfflineFiles.limit],
            ),
            if (files.all.isNotEmpty)
              tr('They take up {0} right now.', [_sizeOf(files.size)]),
          ].join(' '),
          style: PpTheme.of(context).type.bodySmallMuted,
        ),
      ],
    ),
  );
}
