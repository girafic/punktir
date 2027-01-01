import 'dart:async';
import 'dart:io';

import 'package:flutter/widgets.dart';

import '../l10n/l10n.dart';
import '../platform/links.dart';
import '../platform/update_check.dart';
import '../platform/updater.dart';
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

  /// The same without following it.
  static UpdateCheck? peek(BuildContext context) =>
      context.getInheritedWidgetOfExactType<UpdateScope>()?.notifier;
}

void _download() => unawaited(openLink('${UpdateCheck.page}'));

typedef _Action = ({String label, VoidCallback run});

/// What there is to say about a newer version right now, and what someone can
/// do. The dashboard, the settings and the dialog show the same.
class _Offer {
  factory _Offer(UpdateCheck updates) {
    final UpdateCheck(:progress, :updater) = updates;
    final UpdateState(:step, :problem, progress: part) = progress;
    final name = '$kAppName ${progress.version ?? updates.newer ?? ''}'.trim();
    final download = (label: tr('Download'), run: _download);
    return switch (step) {
      UpdateStep.none => _Offer._(
        tr('{0} is available', [name]),
        text: updates.isManaged
            ? tr('Your system installs it together with its other updates.')
            : null,
        action: updates.canInstall
            ? (label: tr('Install'), run: updates.install)
            : updates.isManaged
            ? (label: tr('Release notes'), run: _download)
            : download,
        stop: (label: tr('Skip this version'), run: updates.skip),
      ),
      UpdateStep.loading => _Offer._(
        tr('Loading {0}…', [name]),
        part: part ?? 0,
        stop: (label: tr('Cancel'), run: updater!.cancel),
      ),
      UpdateStep.ready => _Offer._(
        tr('{0} is ready', [name]),
        text: updater!.installsOnQuit
            ? tr(
                'It installs as soon as you quit. If you restart now, your '
                'files open again.',
              )
            : updater.comesBack
            ? tr('It installs with a restart. Your files open again.')
            : tr(
                'Android asks whether to install it, and closes the app. What '
                'you have open is there again when you come back.',
              ),
        action: (
          label: updater.comesBack ? tr('Restart now') : tr('Install now'),
          run: () => unawaited(updater.restart()),
        ),
      ),
      UpdateStep.restarting => _Offer._(
        tr('Closing all windows…'),
        stop: (label: tr('Cancel'), run: updater!.cancel),
      ),
      UpdateStep.failed => _Offer._(
        tr('The update did not work.'),
        text: problem,
        action: download,
        stop: (label: tr('Close'), run: updater!.forget),
      ),
    };
  }

  const _Offer._(this.title, {this.text, this.part, this.action, this.stop});

  final String title;
  final String? text;

  /// How much of it is here, from 0 to 1.
  final double? part;
  final _Action? action;
  final _Action? stop;
}

class _Progress extends StatelessWidget {
  const _Progress(this.part);

  final double part;

  @override
  Widget build(BuildContext context) {
    final colors = PpTheme.of(context).colors;
    return Semantics(
      value: '${(part * 100).round()} %',
      child: Container(
        height: 4,
        clipBehavior: Clip.antiAlias,
        alignment: AlignmentDirectional.centerStart,
        decoration: BoxDecoration(
          color: colors.backgroundQuaternary,
          borderRadius: BorderRadius.circular(2),
        ),
        child: FractionallySizedBox(
          widthFactor: part.clamp(0, 1),
          heightFactor: 1,
          child: ColoredBox(color: colors.accentPrimary),
        ),
      ),
    );
  }
}

/// Says in the dashboard that there is a newer version.
class UpdateNote extends StatelessWidget {
  const UpdateNote({super.key});

  @override
  Widget build(BuildContext context) {
    final updates = UpdateScope.of(context);
    if (updates == null ||
        !updates.isNews && updates.progress.step == UpdateStep.none) {
      return const SizedBox.shrink();
    }
    final PpTheme(:colors, :type) = PpTheme.of(context);
    final offer = _Offer(updates);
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
              Expanded(child: Text(offer.title, style: type.bodySmall)),
              if (offer.stop case (:final label, :final run)?)
                PpIconButton(
                  icon: 'close',
                  label: label,
                  onTap: run,
                  small: true,
                ),
            ],
          ),
          if (offer.text case final text?)
            Text(text, style: type.bodySmallMuted),
          if (offer.part case final part?) _Progress(part),
          if (offer.action case (:final label, :final run)?)
            PpButton(label: label, onTap: run),
        ],
      ),
    );
  }
}

/// Looks for a newer version and says what came out, for the menu.
Future<void> lookForUpdates(BuildContext context) async {
  final updates = UpdateScope.peek(context);
  if (updates == null) return;
  String? problem;
  if (updates.newer == null && updates.progress.step == UpdateStep.none) {
    try {
      await updates.look();
    } on IOException {
      problem = tr('GitHub cannot be reached.');
    }
  }
  if (!context.mounted) return;
  if (updates.newer == null && updates.progress.step == UpdateStep.none) {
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
  if (updates.canInstall || updates.isManaged) {
    return showPpPopover<void>(
      context,
      barrier: const Color(0x99000000),
      builder: (context) => _UpdateDialog(updates),
    );
  }
  final agreed = await askToAgree(
    context,
    title: tr('{0} is available', ['$kAppName ${updates.newer}']),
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

/// Goes along with the update from the first question to the restart. Without
/// it, everything goes on too.
class _UpdateDialog extends StatelessWidget {
  const _UpdateDialog(this.updates);

  final UpdateCheck updates;

  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: updates,
    builder: (context, _) {
      final offer = _Offer(updates);
      void close() => Navigator.of(context).pop();
      return PpDialog(
        title: offer.title,
        text: switch (updates.progress.step) {
          UpdateStep.none when updates.isManaged => offer.text,
          UpdateStep.none => tr(
            'You have version {0}. You can go on working while the new one is '
            'loading.',
            [updates.current],
          ),
          _ => offer.text,
        },
        actions: [
          switch (updates.progress.step) {
            UpdateStep.loading || UpdateStep.restarting => PpButton(
              label: offer.stop!.label,
              onTap: offer.stop!.run,
            ),
            UpdateStep.failed => PpButton(
              label: offer.stop!.label,
              onTap: () {
                close();
                offer.stop!.run();
              },
            ),
            _ => PpButton(label: tr('Later'), onTap: close),
          },
          if (updates.progress.step == UpdateStep.loading)
            PpButton(label: tr('Go on working'), primary: true, onTap: close),
          if (offer.action case (:final label, :final run)?)
            PpButton(label: label, primary: true, onTap: run),
        ],
        child: offer.part == null ? null : _Progress(offer.part!),
      );
    },
  );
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
    final settings = updates.settings;
    final offer =
        updates.newer != null || updates.progress.step != UpdateStep.none
        ? _Offer(updates)
        : null;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      mainAxisSize: MainAxisSize.min,
      spacing: Sp.s,
      children: [
        Text(
          offer?.title ?? _result ?? '$kAppName ${updates.current}',
          style: type.bodySmall,
        ),
        if (offer?.text case final text?)
          Text(text, style: type.bodySmallMuted),
        if (offer?.part case final part?) _Progress(part),
        if (offer == null)
          PpButton(
            label: _isBusy ? tr('Looking…') : tr('Check for updates'),
            onTap: _isBusy ? null : () => unawaited(_look()),
          )
        else if (offer.action ?? offer.stop case (:final label, :final run)?)
          PpButton(label: label, primary: offer.action != null, onTap: run),
        PpButton(
          label: tr('Release notes'),
          onTap: () => unawaited(showNews(context)),
        ),
        PpCheck(
          label: tr('Look for a new version once a day'),
          value: settings.looksForUpdates,
          onChanged: (value) => settings.looksForUpdates = value,
        ),
        if (updates.canInstall && settings.looksForUpdates)
          PpCheck(
            label: updates.updater!.comesBack
                ? tr('Install new versions automatically')
                : tr('Load new versions automatically'),
            value: settings.installsUpdates,
            onChanged: (value) => settings.installsUpdates = value,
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
