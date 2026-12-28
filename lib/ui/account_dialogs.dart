import 'dart:async';

import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';

import '../l10n/l10n.dart';
import '../online/teams.dart';
import 'controls.dart';
import 'dialogs.dart';
import 'theme.dart';

/// Asks for the new address, `change_email.cljs` in Penpot. `null` when
/// canceled.
Future<String?> askForEmail(BuildContext context, {required String email}) =>
    showPpPopover<String>(
      context,
      barrier: const Color(0x99000000),
      builder: (context) => _EmailDialog(email: email),
    );

class _EmailDialog extends StatefulWidget {
  const _EmailDialog({required this.email});

  final String email;

  @override
  State<_EmailDialog> createState() => _EmailDialogState();
}

class _EmailDialogState extends State<_EmailDialog> {
  String _first = '';
  String _second = '';

  String? get _next {
    final (:emails, :rest) = parseEmails(_first);
    final isSame = _first.trim().toLowerCase() == _second.trim().toLowerCase();
    return rest.isEmpty && emails.length == 1 && isSame ? emails.single : null;
  }

  void _finish() {
    if (_next case final next?) Navigator.of(context).pop(next);
  }

  @override
  Widget build(BuildContext context) => PpDialog(
    title: tr('Change your email'),
    actions: [
      PpButton(
        label: tr('Change email'),
        primary: true,
        onTap: _next == null ? null : _finish,
      ),
    ],
    child: Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      spacing: Sp.xs,
      children: [
        PpNote(
          tr(
            "We'll send you an email to your current email “{0}” to verify "
            'your identity.',
            [widget.email],
          ),
          kind: PpNoteKind.info,
        ),
        const SizedBox(height: Sp.l),
        Text(tr('New email'), style: PpTheme.of(context).type.bodySmall),
        PpTextField(
          value: _first,
          autofocus: true,
          onChanged: (text) => setState(() => _first = text),
          onSubmitted: (_) {},
          onEscape: () => Navigator.of(context).pop(),
        ),
        const SizedBox(height: Sp.l),
        Text(
          tr('Confirm new email'),
          style: PpTheme.of(context).type.bodySmall,
        ),
        PpTextField(
          value: _second,
          onChanged: (text) => setState(() => _second = text),
          onSubmitted: (_) {},
          onEnter: _finish,
          onEscape: () => Navigator.of(context).pop(),
        ),
      ],
    ),
  );
}

/// Asks for name and duration of an access token. `null` when canceled.
Future<({String name, int? days})?> askForAccessKey(BuildContext context) =>
    showPpPopover<({String name, int? days})>(
      context,
      barrier: const Color(0x99000000),
      builder: (context) => const _AccessKeyDialog(),
    );

class _AccessKeyDialog extends StatefulWidget {
  const _AccessKeyDialog();

  @override
  State<_AccessKeyDialog> createState() => _AccessKeyDialogState();
}

class _AccessKeyDialogState extends State<_AccessKeyDialog> {
  static String _span(int? days) => days == null
      ? tr('Never')
      : tr('{0} days', [days]);

  String _name = '';
  int? _days;

  bool get _isFine => _name.trim().isNotEmpty && _name.trim().length <= 250;

  void _finish() {
    if (_isFine) Navigator.of(context).pop((name: _name.trim(), days: _days));
  }

  @override
  Widget build(BuildContext context) {
    final label = PpTheme.of(context).type.bodySmall;
    return PpDialog(
      title: tr('Create access token'),
      actions: [
        PpButton(label: tr('Cancel'), onTap: () => Navigator.of(context).pop()),
        PpButton(
          label: tr('Create access token'),
          primary: true,
          onTap: _isFine ? _finish : null,
        ),
      ],
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        spacing: Sp.xs,
        children: [
          Text(tr('Name'), style: label),
          PpTextField(
            value: _name,
            hint: tr("The name can help to know what's the token for"),
            autofocus: true,
            onChanged: (text) => setState(() => _name = text),
            onSubmitted: (_) {},
            onEnter: _finish,
            onEscape: () => Navigator.of(context).pop(),
          ),
          const SizedBox(height: Sp.l),
          Text(tr('Expiration date'), style: label),
          PpSelect(
            label: tr('Expiration date'),
            value: _span(_days),
            options: () => [
              for (final days in const [null, 30, 60, 90, 180])
                PpOption('${days ?? ''}', _span(days)),
            ],
            onSelected: (option) =>
                setState(() => _days = int.tryParse(option.id)),
          ),
        ],
      ),
    );
  }
}

/// Shows a new access token, the only time.
Future<void> showAccessKey(
  BuildContext context, {
  required String token,
  required DateTime? expires,
}) => showPpPopover<void>(
  context,
  barrier: const Color(0x99000000),
  builder: (context) => _NewKeyDialog(token: token, expires: expires),
);

class _NewKeyDialog extends StatefulWidget {
  const _NewKeyDialog({required this.token, required this.expires});

  final String token;
  final DateTime? expires;

  @override
  State<_NewKeyDialog> createState() => _NewKeyDialogState();
}

class _NewKeyDialogState extends State<_NewKeyDialog> {
  bool _isCopied = false;

  Future<void> _copy() async {
    await Clipboard.setData(ClipboardData(text: widget.token));
    if (mounted) setState(() => _isCopied = true);
  }

  @override
  Widget build(BuildContext context) {
    final PpTheme(:colors, :type) = PpTheme.of(context);
    return PpDialog(
      title: tr('Access token created'),
      actions: [
        PpButton(label: tr('Close'), onTap: () => Navigator.of(context).pop()),
      ],
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        spacing: Sp.xs,
        children: [
          PpNote(
            tr(
              'This unique token is non-recuperable. If you lose it, you will '
              'need to create a new one.',
            ),
            kind: PpNoteKind.info,
          ),
          const SizedBox(height: Sp.l),
          Container(
            height: kControlHeight,
            decoration: BoxDecoration(
              color: colors.backgroundTertiary,
              borderRadius: BorderRadius.circular(8),
            ),
            child: Row(
              children: [
                const SizedBox(width: Sp.s),
                Expanded(
                  child: Text(
                    widget.token,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: type.bodySmall,
                  ),
                ),
                PpIconButton(
                  icon: _isCopied ? 'tick' : 'clipboard',
                  label: tr('Copy token'),
                  onTap: () => unawaited(_copy()),
                ),
              ],
            ),
          ),
          Text(
            switch (widget.expires) {
              null => tr('The token has no expiration date'),
              final day? => tr(
                'The token will expire on {0}',
                [L10n.shortDay(day)],
              ),
            },
            style: type.bodySmallMuted,
          ),
        ],
      ),
    );
  }
}
