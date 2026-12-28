import 'dart:async';

import 'package:flutter/widgets.dart';

import '../l10n/l10n.dart';
import '../online/dashboard_desk.dart';
import '../online/webhooks.dart';
import 'canvas_menu.dart';
import 'controls.dart';
import 'dashboard_files.dart';
import 'dashboard_menus.dart';
import 'dialogs.dart';
import 'theme.dart';
import 'tooltip.dart';

/// Webhooks of the team, after `ui/dashboard/team.cljs`.
class DashWebhooks extends StatelessWidget {
  const DashWebhooks({super.key, required this.desk, required this.menus});

  final DashboardDesk desk;
  final DashboardMenus menus;

  @override
  Widget build(BuildContext context) {
    final PpTheme(:colors, :type) = PpTheme.of(context);
    final webhooks = desk.webhooks;
    final muted = type.bodyMedium.copyWith(color: colors.foregroundSecondary);
    return SingleChildScrollView(
      padding: const EdgeInsets.all(Sp.xl),
      child: Column(
        children: [
          const SizedBox(height: 80),
          ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 468),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              spacing: Sp.xxl,
              children: [
                Text(tr('Webhooks'), style: type.titleLarge),
                Text(
                  tr(
                    'Webhooks are a simple way to allow other websites and '
                    'apps to be notified when certain events happen at Penpot. '
                    'We’ll send a POST request to each of the URLs you '
                    'provide.',
                  ),
                  style: type.bodyLarge.copyWith(
                    color: colors.foregroundSecondary,
                  ),
                ),
                PpButton(
                  label: tr('Create webhook'),
                  primary: true,
                  onTap: () => menus.editWebhook(context),
                ),
              ],
            ),
          ),
          const SizedBox(height: 44),
          ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 1000),
            child: webhooks == null
                ? Text(tr('Loading webhooks…'), style: muted)
                : webhooks.isEmpty
                ? Container(
                    width: double.infinity,
                    height: 156,
                    alignment: Alignment.center,
                    decoration: BoxDecoration(
                      border: Border.all(color: colors.backgroundQuaternary),
                      borderRadius: BorderRadius.circular(8),
                    ),
                    child: Text(
                      '${tr('No webhooks created so far.')}\n'
                      '${tr('Press the button “Create webhook” to add one.')}',
                      textAlign: TextAlign.center,
                      style: muted,
                    ),
                  )
                : Column(
                    spacing: Sp.l,
                    children: [
                      for (final webhook in webhooks) _row(context, webhook),
                    ],
                  ),
          ),
        ],
      ),
    );
  }

  Widget _row(BuildContext context, Webhook webhook) {
    final PpTheme(:colors, :type) = PpTheme.of(context);
    final mayChange = desk.canEdit || webhook.creatorId == desk.me;
    return Container(
      height: 64,
      padding: const EdgeInsets.symmetric(horizontal: Sp.l),
      decoration: BoxDecoration(
        color: colors.backgroundTertiary,
        borderRadius: BorderRadius.circular(8),
      ),
      child: Row(
        spacing: Sp.l,
        children: [
          PpTooltip(
            message: webhook.lastDelivery,
            child: Semantics(
              label: webhook.lastDelivery,
              child: PpIcon(
                webhook.isFine ? 'msg-success' : 'msg-warning',
                color: webhook.isFine
                    ? colors.accentSuccess
                    : colors.accentWarning,
              ),
            ),
          ),
          Expanded(
            child: Text(
              webhook.address,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: type.bodyMedium,
            ),
          ),
          Text(
            webhook.isActive ? tr('Active') : tr('Inactive'),
            style: type.bodyMedium,
          ),
          if (mayChange)
            DashMenuButton(
              label: tr('Options for “{0}”', [webhook.address]),
              menu: () => [
                MenuEntry(
                  tr('Edit'),
                  () => menus.editWebhook(context, webhook),
                ),
                MenuEntry(
                  tr('Delete'),
                  () => menus.deleteWebhook(context, webhook),
                ),
              ],
            )
          else
            PpTooltip(
              message: tr(
                'You only can delete or modify webhooks created by you.',
              ),
              child: const SizedBox(
                width: kControlHeight,
                child: PpIcon('menu'),
              ),
            ),
        ],
      ),
    );
  }
}

/// Asks for a new webhook or changes [webhook]. The dialog stays open as long
/// as the server does not take it.
Future<void> askForWebhook(
  BuildContext context,
  DashboardDesk desk, [
  Webhook? webhook,
]) => showPpPopover<void>(
  context,
  barrier: const Color(0x99000000),
  builder: (context) => _WebhookDialog(desk: desk, webhook: webhook),
);

class _WebhookDialog extends StatefulWidget {
  const _WebhookDialog({required this.desk, required this.webhook});

  final DashboardDesk desk;
  final Webhook? webhook;

  @override
  State<_WebhookDialog> createState() => _WebhookDialogState();
}

class _WebhookDialogState extends State<_WebhookDialog> {
  late String _address = widget.webhook?.address ?? '';
  late String _type = widget.webhook?.type ?? Webhook.types.first;
  late bool _isActive = widget.webhook?.isActive ?? false;
  String? _problem;
  bool _isBusy = false;

  bool get _isReady =>
      !_isBusy &&
      _address.trim().startsWith(RegExp('https?://.')) &&
      Uri.tryParse(_address.trim()) != null;

  Future<void> _save() async {
    if (!_isReady) return;
    setState(() => _isBusy = true);
    final problem = await widget.desk.saveWebhook(
      widget.webhook,
      address: _address.trim(),
      type: _type,
      isActive: _isActive,
    );
    if (!mounted) return;
    if (problem == null) return Navigator.of(context).pop();
    setState(() {
      _problem = problem;
      _isBusy = false;
    });
  }

  @override
  Widget build(BuildContext context) {
    final type = PpTheme.of(context).type;
    final title = widget.webhook == null
        ? tr('Create webhook')
        : tr('Edit webhook');
    return PpDialog(
      title: title,
      actions: [
        PpButton(label: tr('Cancel'), onTap: () => Navigator.of(context).pop()),
        PpButton(
          label: title,
          primary: true,
          onTap: _isReady ? () => unawaited(_save()) : null,
        ),
      ],
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        spacing: Sp.xxl,
        children: [
          Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            spacing: Sp.xs,
            children: [
              Text(tr('Payload URL'), style: type.bodySmall),
              PpTextField(
                value: _address,
                hint: 'https://example.com/postreceive',
                autofocus: true,
                onChanged: (text) => setState(() {
                  _address = text;
                  _problem = null;
                }),
                onSubmitted: (_) {},
                onEnter: () => unawaited(_save()),
                onEscape: () => Navigator.of(context).pop(),
              ),
              if (_problem case final problem?)
                PpNote(problem, kind: PpNoteKind.error),
            ],
          ),
          Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            spacing: Sp.xs,
            children: [
              Text(tr('Content type'), style: type.bodySmall),
              PpSelect(
                label: tr('Content type'),
                value: _type,
                options: () => [
                  for (final type in Webhook.types) PpOption(type, type),
                ],
                onSelected: (option) => setState(() => _type = option.id),
              ),
            ],
          ),
          Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            spacing: Sp.xs,
            children: [
              PpCheck(
                label: tr('Is active'),
                value: _isActive,
                onChanged: (value) => setState(() => _isActive = value),
              ),
              Text(
                tr(
                  'When this hook is triggered event details will be delivered',
                ),
                style: type.bodySmallMuted,
              ),
            ],
          ),
        ],
      ),
    );
  }
}
