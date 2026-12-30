import 'dart:async';
import 'dart:io';

import 'package:flutter/widgets.dart';

import '../l10n/l10n.dart';
import '../platform/links.dart';
import '../platform/update_check.dart';
import 'controls.dart';
import 'dialogs.dart';
import 'news.dart';
import 'theme.dart';

/// Makes [UpdateCheck] known to the interface. Without it nothing about updates
/// shows up.
class UpdateScope extends InheritedNotifier<UpdateCheck> {
  const UpdateScope({super.key, required super.notifier, required super.child});

  static UpdateCheck? of(BuildContext context) =>
      context.dependOnInheritedWidgetOfExactType<UpdateScope>()?.notifier;
}

void _download() => unawaited(openLink('${UpdateCheck.page}'));

/// Says in the dashboard that there is a newer version.
class UpdateNote extends StatelessWidget {
  const UpdateNote({super.key});

  @override
  Widget build(BuildContext context) {
    final updates = UpdateScope.of(context);
    if (updates == null || !updates.isNews) return const SizedBox.shrink();
    final PpTheme(:colors, :type) = PpTheme.of(context);
    return Container(
      margin: const EdgeInsets.all(Sp.m),
      padding: const EdgeInsets.all(Sp.m),
      decoration: BoxDecoration(
        border: Border.all(color: colors.backgroundQuaternary),
        borderRadius: BorderRadius.circular(8),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        spacing: Sp.s,
        children: [
          Row(
            children: [
              Expanded(
                child: Text(
                  tr('{0} is available', ['$kAppName ${updates.newer}']),
                  style: type.bodySmall,
                ),
              ),
              PpIconButton(
                icon: 'close',
                label: tr('Skip this version'),
                onTap: updates.skip,
                small: true,
              ),
            ],
          ),
          PpButton(label: tr('Download'), onTap: _download),
        ],
      ),
    );
  }
}

/// Looks for a newer version and says what came out, for the menu.
Future<void> lookForUpdates(BuildContext context) async {
  final updates = UpdateScope.of(context);
  if (updates == null) return;
  String? problem;
  if (updates.newer == null) {
    try {
      await updates.look();
    } on IOException {
      problem = tr('GitHub cannot be reached.');
    }
  }
  if (!context.mounted) return;
  final newer = updates.newer;
  if (newer == null) {
    return showPpPopover<void>(
      context,
      barrier: const Color(0x99000000),
      builder: (context) => PpDialog.fitted(
        title: tr('Updates'),
        text:
            problem ??
            tr('{0} is the latest version.', ['$kAppName ${updates.current}']),
        actions: [
          PpButton(
            label: 'OK',
            primary: true,
            onTap: () => Navigator.of(context).pop(),
          ),
        ],
      ),
    );
  }
  final agreed = await askToAgree(
    context,
    title: tr('{0} is available', ['$kAppName $newer']),
    text: tr(
      'You have version {0}. The page of the new version opens in the browser, '
      'there you can read what is new and download it.',
      [updates.current],
    ),
    label: tr('Download'),
    cancel: tr('Later'),
  );
  if (agreed) _download();
}

/// Part of the settings.
class UpdateField extends StatefulWidget {
  const UpdateField({super.key, required this.updates});

  final UpdateCheck updates;

  @override
  State<UpdateField> createState() => _UpdateFieldState();
}

class _UpdateFieldState extends State<UpdateField> {
  bool _isBusy = false;

  /// What came out, only after pressing the button.
  String? _result;

  Future<void> _look() async {
    final updates = widget.updates;
    setState(() => _isBusy = true);
    String result;
    try {
      await updates.look();
      result = tr('{0} is the latest version.', [
        '$kAppName ${updates.current}',
      ]);
    } on IOException {
      result = tr('GitHub cannot be reached.');
    }
    if (!mounted) return;
    setState(() {
      _isBusy = false;
      _result = result;
    });
  }

  @override
  Widget build(BuildContext context) {
    final type = PpTheme.of(context).type;
    final updates = widget.updates;
    final newer = updates.newer;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      mainAxisSize: MainAxisSize.min,
      spacing: Sp.s,
      children: [
        Text(
          newer != null
              ? tr('{0} is available', ['$kAppName $newer'])
              : _result ?? '$kAppName ${updates.current}',
          style: type.bodySmall,
        ),
        newer != null
            ? PpButton(label: tr('Download'), primary: true, onTap: _download)
            : PpButton(
                label: _isBusy ? tr('Looking…') : tr('Check for updates'),
                onTap: _isBusy ? null : () => unawaited(_look()),
              ),
        PpButton(
          label: tr('Release notes'),
          onTap: () => unawaited(showNews(context)),
        ),
        PpCheck(
          label: tr('Look for a new version once a day'),
          value: updates.settings.looksForUpdates,
          onChanged: (value) => updates.settings.looksForUpdates = value,
        ),
        Text(
          tr(
            'The app asks GitHub for the latest version. GitHub learns your IP '
            'address, but nothing about you or your files.',
          ),
          style: type.bodySmallMuted,
        ),
      ],
    );
  }
}
