import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';

import '../l10n/l10n.dart';
import '../online/dashboard_desk.dart';
import '../online/teams.dart';
import 'controls.dart';
import 'dialogs.dart';
import 'theme.dart';

/// Asks for the name of a team, `team_form.cljs` in Penpot. `null` when
/// canceled.
Future<String?> askForTeamName(
  BuildContext context, {
  required String title,
  String name = '',
}) => showPpPopover<String>(
  context,
  barrier: const Color(0x99000000),
  builder: (context) => _TeamNameDialog(title: title, name: name),
);

class _TeamNameDialog extends StatefulWidget {
  const _TeamNameDialog({required this.title, required this.name});

  final String title;
  final String name;

  @override
  State<_TeamNameDialog> createState() => _TeamNameDialogState();
}

class _TeamNameDialogState extends State<_TeamNameDialog> {
  late String _name = widget.name;

  String? get _problem => DashboardDesk.problemWithName(_name);

  void _finish() {
    if (_problem == null) Navigator.of(context).pop(_name.trim());
  }

  @override
  Widget build(BuildContext context) => PpDialog(
    title: widget.title,
    actions: [
      PpButton(
        label: widget.name.isEmpty ? tr('Create new team') : tr('Update team'),
        primary: true,
        onTap: _problem == null ? _finish : null,
      ),
    ],
    child: Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      spacing: Sp.xs,
      children: [
        Text(
          tr('Enter new team name'),
          style: PpTheme.of(context).type.bodySmall,
        ),
        PpTextField(
          value: _name,
          hint: 'E.g. Design',
          autofocus: true,
          onChanged: (text) => setState(() => _name = text),
          onSubmitted: (text) => _name = text,
          onEnter: _finish,
          onEscape: () => Navigator.of(context).pop(),
        ),
        if (_name.trim().isNotEmpty)
          if (_problem case final problem?)
            Text(problem, style: PpTheme.of(context).type.bodySmallMuted),
      ],
    ),
  );
}

/// Asks who the team belongs to afterwards, `change_owner.cljs` in Penpot.
Future<TeamMember?> askForHeir(
  BuildContext context, {
  required List<TeamMember> members,
}) {
  TeamMember? heir;
  return showPpPopover<TeamMember>(
    context,
    barrier: const Color(0x99000000),
    builder: (context) => StatefulBuilder(
      builder: (context, setState) => PpDialog(
        title: tr('Before you leave'),
        text: tr(
          'You are the owner of this team. Please select another member to '
          'promote to owner before you leave.',
        ),
        actions: [
          PpButton(
            label: tr('Cancel'),
            onTap: () => Navigator.of(context).pop(),
          ),
          PpButton(
            label: tr('Promote and leave'),
            danger: true,
            onTap: heir == null ? null : () => Navigator.of(context).pop(heir),
          ),
        ],
        child: PpSelect(
          label: tr('Member'),
          value: heir?.name ?? tr('Select a member to promote'),
          selected: heir?.id ?? '',
          options: () => [
            for (final member in members) PpOption(member.id, member.name),
          ],
          onSelected: (option) => setState(
            () => heir = members.firstWhere((m) => m.id == option.id),
          ),
        ),
      ),
    ),
  );
}

/// Where the panel for inviting comes from. It is at the top right then, below
/// what opened it.
enum InviteOrigin {
  team(top: 72, right: Sp.m),
  hero(top: 216, right: Sp.xxxl),
  workspace(top: 40, right: Sp.m);

  const InviteOrigin({required this.top, required this.right});

  final double top;
  final double right;
}

/// Asks whom to invite and with which role. `null` when canceled.
Future<({Set<String> emails, TeamRole role})?> askWhomToInvite(
  BuildContext context, {
  required List<TeamMember> members,
  required InviteOrigin origin,
}) => showPpPopover<({Set<String> emails, TeamRole role})>(
  context,
  builder: (context) => _InvitePanel(members: members, origin: origin),
);

class _InvitePanel extends StatefulWidget {
  const _InvitePanel({required this.members, required this.origin});

  final List<TeamMember> members;
  final InviteOrigin origin;

  @override
  State<_InvitePanel> createState() => _InvitePanelState();
}

class _InvitePanelState extends State<_InvitePanel> {
  TeamRole _role = TeamRole.editor;

  /// What is still being typed.
  String _text = '';

  /// Addresses that are done, as chips below the field.
  final Set<String> _emails = {};

  late final Set<String> _known = {
    for (final member in widget.members) member.email.toLowerCase(),
  };

  /// A comma or a space completes an address, a paste can bring several.
  void _onChanged(String text) => setState(() {
    _text = text;
    if (RegExp(r'[,;\s]').hasMatch(text)) _complete();
  });

  void _complete() {
    final (:emails, rest: _) = parseEmails(_text);
    if (emails.isEmpty) return;
    _emails.addAll(emails);
    _text = '';
  }

  @override
  Widget build(BuildContext context) {
    final PpTheme(:colors, :type) = PpTheme.of(context);
    final (emails: typed, :rest) = parseEmails(_text);
    final wanted = {..._emails, if (rest.isEmpty) ...typed};
    final guests = wanted.difference(_known);
    final origin = widget.origin;
    return SafeArea(
      child: Align(
        alignment: Alignment.topRight,
        child: Container(
          width: 400,
          margin: EdgeInsets.fromLTRB(Sp.m, origin.top, origin.right, Sp.m),
          padding: const EdgeInsets.all(Sp.xxxl),
          decoration: BoxDecoration(
            color: colors.backgroundPrimary,
            borderRadius: BorderRadius.circular(8),
            border: Border.all(color: colors.backgroundQuaternary, width: 2),
            boxShadow: const [
              BoxShadow(color: Color(0x4D000000), blurRadius: 8),
            ],
          ),
          child: SingleChildScrollView(
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.stretch,
              spacing: Sp.xl,
              children: [
                Text(
                  tr('Invite members to the team').toUpperCase(),
                  semanticsLabel: tr('Invite members to the team'),
                  style: type.bodyLarge,
                ),
                if (origin == InviteOrigin.workspace)
                  Text(
                    tr(
                      'You can invite members to the team so they can access '
                      'to this file and all of the team files.',
                    ),
                    style: type.bodyLarge,
                  ),
                if (guests.length < wanted.length)
                  PpNote(
                    tr(
                      "Some members are already on the team. We'll invite the "
                      'rest.',
                    ),
                    kind: PpNoteKind.warning,
                  ),
                Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  spacing: Sp.s,
                  children: [
                    Text(tr('Invite with the role:'), style: type.bodyMedium),
                    PpSelect(
                      label: tr('Role'),
                      value: _role.label,
                      selected: _role.name,
                      options: () => [
                        for (final role in const [
                          TeamRole.viewer,
                          TeamRole.editor,
                          TeamRole.admin,
                        ])
                          PpOption(role.name, role.label),
                      ],
                      onSelected: (option) =>
                          setState(() => _role = TeamRole.of(option.id)),
                    ),
                    CallbackShortcuts(
                      bindings: {
                        if (_text.isEmpty && _emails.isNotEmpty)
                          const SingleActivator(
                            LogicalKeyboardKey.backspace,
                          ): () => setState(
                            () => _emails.remove(_emails.last),
                          ),
                      },
                      child: PpTextField(
                        value: _text,
                        hint: tr('Emails, comma separated'),
                        autofocus: true,
                        onChanged: _onChanged,
                        onSubmitted: (_) {},
                        onEnter: () => setState(_complete),
                        onEscape: () => Navigator.of(context).pop(),
                      ),
                    ),
                    if (_emails.isNotEmpty)
                      Wrap(
                        spacing: Sp.xs,
                        runSpacing: Sp.xs,
                        children: [for (final email in _emails) _chip(email)],
                      ),
                  ],
                ),
                Align(
                  alignment: Alignment.centerRight,
                  child: PpButton(
                    label: tr('Send invitation'),
                    primary: true,
                    onTap: guests.isEmpty
                        ? null
                        : () => Navigator.of(
                            context,
                          ).pop((emails: guests, role: _role)),
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }

  Widget _chip(String email) {
    final PpTheme(:colors, :type) = PpTheme.of(context);
    return Container(
      height: 24,
      padding: const EdgeInsets.only(left: Sp.s),
      decoration: BoxDecoration(
        color: colors.backgroundTertiary,
        borderRadius: BorderRadius.circular(6),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        spacing: Sp.xs,
        children: [
          Flexible(
            child: Text(
              email,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: type.bodySmall,
            ),
          ),
          PpIconButton(
            icon: 'close',
            label: tr('Remove {0}', [email]),
            width: 24,
            small: true,
            onTap: () => setState(() => _emails.remove(email)),
          ),
        ],
      ),
    );
  }
}
