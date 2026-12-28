import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';

import '../l10n/l10n.dart';
import '../online/dashboard_desk.dart';
import '../online/teams.dart';
import 'canvas_menu.dart';
import 'controls.dart';
import 'dashboard_files.dart';
import 'dashboard_menus.dart';
import 'dashboard_webhooks.dart';
import 'theme.dart';
import 'workspace_header.dart' show openMenuBelow;

/// Pages about the team: members, invitations, webhooks and settings, after
/// `ui/dashboard/team.cljs`.
class DashTeamPage extends StatelessWidget {
  const DashTeamPage({super.key, required this.desk, required this.menus});

  final DashboardDesk desk;
  final DashboardMenus menus;

  @override
  Widget build(BuildContext context) => switch (desk.section) {
    DashSection.members => _Members(desk: desk, menus: menus),
    DashSection.invitations => _Invitations(desk: desk, menus: menus),
    DashSection.webhooks => DashWebhooks(desk: desk, menus: menus),
    _ => _Settings(desk: desk, menus: menus),
  };
}

const double _pageWidth = 1000;

/// Page that gets at most as wide as in Penpot.
class _Sheet extends StatelessWidget {
  const _Sheet({required this.children});

  final List<Widget> children;

  @override
  Widget build(BuildContext context) => SingleChildScrollView(
    padding: const EdgeInsets.all(Sp.xl),
    child: Align(
      alignment: Alignment.topCenter,
      child: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: _pageWidth),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          spacing: Sp.l,
          children: children,
        ),
      ),
    ),
  );
}

/// Row of a table: 43 % on the left for the name, then the role, [end] on the
/// right.
class _Row extends StatelessWidget {
  const _Row({
    super.key,
    required this.name,
    required this.role,
    this.end = const [],
    this.isHeading = false,
  });

  final Widget name;
  final Widget role;
  final List<Widget> end;
  final bool isHeading;

  @override
  Widget build(BuildContext context) => Container(
    height: isHeading ? 40 : 64,
    padding: const EdgeInsets.symmetric(horizontal: Sp.l),
    decoration: isHeading
        ? null
        : BoxDecoration(
            color: PpTheme.of(context).colors.backgroundTertiary,
            borderRadius: BorderRadius.circular(8),
          ),
    child: Row(
      spacing: Sp.l,
      children: [
        Expanded(flex: 43, child: name),
        Expanded(
          flex: 57,
          child: Row(
            spacing: Sp.l,
            children: [
              Expanded(
                child: Align(alignment: Alignment.centerLeft, child: role),
              ),
              ...end,
            ],
          ),
        ),
      ],
    ),
  );
}

/// Round picture, with initials as a substitute.
class DashPhoto extends StatelessWidget {
  const DashPhoto({
    super.key,
    required this.desk,
    required this.name,
    required this.photoId,
    this.size = 32,
  });

  final DashboardDesk desk;
  final String name;
  final String? photoId;
  final double size;

  @override
  Widget build(BuildContext context) {
    final PpTheme(:colors, :type) = PpTheme.of(context);
    final letters = ExcludeSemantics(
      child: Center(
        child: Text(
          [
            for (final word in name.trim().split(RegExp(r'\s+')).take(2))
              if (word.isNotEmpty) word.characters.first.toUpperCase(),
          ].join(),
          style: type.bodySmall.copyWith(
            fontSize: size * 0.4,
            height: 1,
            color: colors.staticWhite,
          ),
        ),
      ),
    );
    return Container(
      width: size,
      height: size,
      clipBehavior: Clip.antiAlias,
      decoration: BoxDecoration(
        shape: BoxShape.circle,
        color: colors.staticBlack,
      ),
      child: switch (photoId) {
        null => letters,
        final id => FutureBuilder<Uint8List?>(
          future: desk.photoOf(id),
          builder: (context, photo) => switch (photo.data) {
            final bytes? => Image.memory(
              bytes,
              fit: BoxFit.cover,
              gaplessPlayback: true,
              errorBuilder: (_, _, _) => letters,
            ),
            null => letters,
          },
        ),
      },
    );
  }
}

/// Role with a dropdown, without [entries] read-only.
class _RoleBox extends StatelessWidget {
  const _RoleBox({required this.role, required this.name, this.entries});

  final TeamRole role;

  /// Who it is about, for screen readers.
  final String name;
  final List<MenuEntry> Function()? entries;

  @override
  Widget build(BuildContext context) {
    final PpTheme(:colors, :type) = PpTheme.of(context);
    final entries = this.entries;
    Widget box({required bool hovered}) => Container(
      width: 160,
      height: kControlHeight,
      padding: const EdgeInsets.symmetric(horizontal: Sp.s),
      decoration: BoxDecoration(
        color: colors.backgroundQuaternary,
        borderRadius: BorderRadius.circular(8),
      ),
      child: Row(
        children: [
          Expanded(
            child: Text(
              role.label,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: type.bodyMedium,
            ),
          ),
          if (entries != null)
            PpIcon.small(
              'arrow-down',
              color: hovered ? colors.accentPrimary : null,
            ),
        ],
      ),
    );
    if (entries == null) return box(hovered: false);
    return Semantics(
      button: true,
      label: tr('Role of {0}', [name]),
      child: Hover(
        builder: (anchor, hovered) => GestureDetector(
          behavior: HitTestBehavior.opaque,
          onTap: () => openMenuBelow(anchor, entries()),
          child: box(hovered: hovered),
        ),
      ),
    );
  }
}

Widget _heading(String text) => PpHeadline(text);

/// Framed [lines] in the place of a list, `empty-invitations` in Penpot.
Widget _frame(BuildContext context, List<String> lines, {Widget? button}) {
  final PpTheme(:colors, :type) = PpTheme.of(context);
  return Container(
    padding: const EdgeInsets.all(Sp.xxxl),
    decoration: BoxDecoration(
      border: Border.all(color: colors.backgroundQuaternary),
      borderRadius: BorderRadius.circular(8),
    ),
    child: Column(
      children: [
        ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 512),
          child: Text(
            lines.join('\n'),
            textAlign: TextAlign.center,
            style: type.bodyMedium.copyWith(color: colors.foregroundSecondary),
          ),
        ),
        if (button != null) ...[const SizedBox(height: Sp.l), button],
      ],
    ),
  );
}

Widget _wait(BuildContext context, String text) => Padding(
  padding: const EdgeInsets.all(32),
  child: Text(
    text,
    textAlign: TextAlign.center,
    style: PpTheme.of(context).type.titleSmall.copyWith(
      color: PpTheme.of(context).colors.foregroundSecondary,
    ),
  ),
);

class _Members extends StatelessWidget {
  const _Members({required this.desk, required this.menus});

  final DashboardDesk desk;
  final DashboardMenus menus;

  @override
  Widget build(BuildContext context) {
    final members = desk.members;
    if (members == null) return _wait(context, tr('Loading members…'));
    return _Sheet(
      children: [
        _Row(
          isHeading: true,
          name: _heading(tr('Member')),
          role: _heading(tr('Role')),
        ),
        for (final member in members) _member(context, member),
      ],
    );
  }

  Widget _member(BuildContext context, TeamMember member) {
    final type = PpTheme.of(context).type;
    final roles = menus.forRole(context, member);
    final options = menus.forMember(context, member);
    return _Row(
      key: ValueKey(member.id),
      name: Row(
        spacing: Sp.l,
        children: [
          DashPhoto(desk: desk, name: member.name, photoId: member.photoId),
          Expanded(
            child: Column(
              mainAxisAlignment: MainAxisAlignment.center,
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Text.rich(
                  TextSpan(
                    text: member.name,
                    children: [
                      if (member.id == desk.me)
                        TextSpan(
                          text: tr(' (you)'),
                          style: TextStyle(color: type.bodySmallMuted.color),
                        ),
                    ],
                  ),
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: type.bodyLarge,
                ),
                Text(
                  member.email,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: type.bodySmallMuted,
                ),
              ],
            ),
          ),
        ],
      ),
      role: _RoleBox(
        role: member.role,
        name: member.name,
        entries: roles.isEmpty ? null : () => roles,
      ),
      end: [
        if (options.isEmpty)
          const SizedBox(width: kControlHeight)
        else
          DashMenuButton(
            label: tr('Options for {0}', [member.name]),
            menu: () => options,
          ),
      ],
    );
  }
}

enum _Order { none, role, status }

class _Invitations extends StatefulWidget {
  const _Invitations({required this.desk, required this.menus});

  final DashboardDesk desk;
  final DashboardMenus menus;

  @override
  State<_Invitations> createState() => _InvitationsState();
}

class _InvitationsState extends State<_Invitations> {
  _Order _order = _Order.none;
  bool _isReversed = false;

  /// Invitation copied last, its button briefly shows a check mark.
  String? _copied;

  DashboardDesk get _desk => widget.desk;

  void _sortBy(_Order order) => setState(() {
    _isReversed = order == _order && !_isReversed;
    _order = order;
  });

  List<TeamInvitation> get _sorted {
    final list = [..._desk.invitations!];
    if (_order == _Order.none) return list;
    int rank(TeamInvitation open) => _order == _Order.role
        ? open.role.index
        : open.isExpired
        ? 1
        : 0;
    list.sort((a, b) {
      final first = rank(a).compareTo(rank(b));
      return first != 0 ? first : a.email.compareTo(b.email);
    });
    return _isReversed ? list.reversed.toList() : list;
  }

  Future<void> _copy(TeamInvitation invitation) async {
    final link = await _desk.linkTo(invitation);
    if (link == null) return;
    await Clipboard.setData(ClipboardData(text: link));
    if (!mounted) return;
    _desk.onNotice(tr('Invitation link copied'));
    setState(() => _copied = invitation.email);
    await Future<void>.delayed(const Duration(seconds: 1));
    if (mounted) setState(() => _copied = null);
  }

  @override
  Widget build(BuildContext context) {
    final PpTheme(:colors, :type) = PpTheme.of(context);
    if (!(_desk.team?.isAdmin ?? false)) {
      return _Sheet(
        children: [
          _frame(context, [
            tr(
              'You don’t have permission to invite people to join this team or '
              'to edit or delete invitations.',
            ),
          ]),
        ],
      );
    }
    final invitations = _desk.invitations;
    if (invitations == null) {
      return _wait(context, tr('Loading invitations…'));
    }
    final chosen = _desk.chosenInvitations;
    Widget sortable(String text, _Order order) => Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        _heading(text),
        Opacity(
          opacity: order == _order ? 1 : 0.5,
          child: PpIconButton(
            icon: 'arrow-down',
            quarterTurns: order == _order && _isReversed ? 2 : 0,
            small: true,
            label: tr('Sort by {0}', [text]),
            onTap: () => _sortBy(order),
          ),
        ),
      ],
    );
    return _Sheet(
      children: [
        if (chosen.isNotEmpty)
          Container(
            height: 40,
            margin: const EdgeInsets.only(bottom: 20),
            child: Row(
              mainAxisAlignment: MainAxisAlignment.end,
              spacing: Sp.l,
              children: [
                Flexible(
                  child: Text(
                    chosen.length == 1
                        ? tr('1 invitation selected')
                        : tr('{0} invitations selected', [chosen.length]),
                    style: type.bodyMedium.copyWith(
                      color: colors.foregroundSecondary,
                    ),
                  ),
                ),
                PpButton(
                  label: tr('Resend invitation'),
                  onTap: () => widget.menus.inviteAgain(context, chosen),
                ),
                PpIconButton(
                  icon: 'delete',
                  label: tr('Delete invitation'),
                  onTap: () => widget.menus.withdraw(context, chosen),
                ),
              ],
            ),
          ),
        _Row(
          isHeading: true,
          name: _heading(tr('Invitations')),
          role: sortable(tr('Role'), _Order.role),
          end: [
            SizedBox(
              width: 104 + Sp.l + kControlHeight,
              child: sortable(tr('Status'), _Order.status),
            ),
          ],
        ),
        if (invitations.isEmpty)
          _frame(
            context,
            [
              tr('No pending invitations.'),
              tr('Gather your people and build great things together.'),
            ],
            button: PpButton(
              label: tr('Invite people'),
              primary: true,
              onTap: () => widget.menus.invite(context),
            ),
          )
        else
          for (final invitation in _sorted) _invitation(context, invitation),
      ],
    );
  }

  Widget _invitation(BuildContext context, TeamInvitation invitation) {
    final PpTheme(:colors, :type) = PpTheme.of(context);
    final isOwner = _desk.team?.isOwner ?? false;
    final isExpired = invitation.isExpired;
    return _Row(
      key: ValueKey(invitation.email),
      name: Semantics(
        checked: _desk.chosen.contains(invitation.email),
        child: GestureDetector(
          behavior: HitTestBehavior.opaque,
          onTap: () => _desk.choose(invitation),
          child: Row(
            spacing: Sp.l,
            children: [
              PpTick(value: _desk.chosen.contains(invitation.email)),
              Expanded(
                child: Text(
                  invitation.email,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: type.bodyLarge,
                ),
              ),
            ],
          ),
        ),
      ),
      role: _RoleBox(
        role: invitation.role,
        name: invitation.email,
        entries: isExpired
            ? null
            : () => [
                for (final role in const [
                  TeamRole.admin,
                  TeamRole.editor,
                  TeamRole.viewer,
                ])
                  MenuEntry(
                    role.label,
                    () => _desk.setInvitationRole(invitation, role),
                    checked: role == invitation.role,
                  ),
              ],
      ),
      end: [
        SizedBox(
          width: 104,
          child: Align(
            alignment: Alignment.centerLeft,
            child: Container(
              height: kControlHeight,
              constraints: const BoxConstraints(minWidth: 80),
              padding: const EdgeInsets.symmetric(horizontal: Sp.xs),
              alignment: Alignment.center,
              decoration: BoxDecoration(
                color: isExpired
                    ? colors.backgroundWarning
                    : colors.backgroundPrimary,
                borderRadius: BorderRadius.circular(8),
                border: Border.all(
                  color: isExpired
                      ? colors.accentWarning
                      : colors.backgroundQuaternary,
                ),
              ),
              child: Text(
                isExpired ? tr('Expired') : tr('Pending'),
                maxLines: 1,
                style: type.titleSmall,
              ),
            ),
          ),
        ),
        // The server only gives the link for a future owner to the current one.
        if (invitation.role == TeamRole.owner && !isOwner)
          const SizedBox(width: kControlHeight)
        else
          PpIconButton(
            icon: _copied == invitation.email ? 'tick' : 'clipboard',
            label: tr('Copy link for {0}', [invitation.email]),
            onTap: () => unawaited(_copy(invitation)),
          ),
      ],
    );
  }
}

class _Settings extends StatelessWidget {
  const _Settings({required this.desk, required this.menus});

  final DashboardDesk desk;
  final DashboardMenus menus;

  @override
  Widget build(BuildContext context) {
    final PpTheme(:colors, :type) = PpTheme.of(context);
    final team = desk.team;
    final members = desk.members;
    final stats = desk.stats;
    if (team == null || members == null || stats == null) {
      return _wait(context, tr('Loading settings…'));
    }
    final text = type.bodyMedium;
    Widget line(Widget icon, String label) => Row(
      mainAxisSize: MainAxisSize.min,
      spacing: Sp.m,
      children: [
        SizedBox(
          width: Sp.xxxl,
          child: Center(child: icon),
        ),
        Flexible(child: Text(label, style: text)),
      ],
    );
    Widget block(String label, List<Widget> children) => Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      spacing: Sp.s,
      children: [_heading(label), ...children],
    );
    final owner = members
        .where((member) => member.role == TeamRole.owner)
        .firstOrNull;
    final photo = DashPhoto(
      desk: desk,
      name: team.title,
      photoId: team.photoId,
      size: 120,
    );
    return SingleChildScrollView(
      padding: const EdgeInsets.all(32),
      child: Align(
        alignment: Alignment.topCenter,
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 1000),
          // As a group in the middle, but aligned with each other.
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            spacing: Sp.xxl,
            children: [
              if (team.isAdmin)
                DashPhotoButton(
                  photo: photo,
                  label: tr('Change team photo'),
                  onTap: () => menus.actions.choosePhoto(team),
                )
              else
                photo,
              const SizedBox(height: Sp.s),
              block(tr('Team info'), [Text(team.title, style: text)]),
              block(tr('Team members'), [
                if (owner != null)
                  line(
                    DashPhoto(
                      desk: desk,
                      name: owner.name,
                      photoId: owner.photoId,
                    ),
                    tr('{0} (Owner)', [owner.name]),
                  ),
                line(
                  const PpIcon('user'),
                  members.length == 1
                      ? tr('1 member')
                      : tr('{0} members', [members.length]),
                ),
              ]),
              block(tr('Team projects'), [
                line(
                  const PpIcon('group'),
                  stats.projects == 1
                      ? tr('1 project')
                      : tr('{0} projects', [stats.projects]),
                ),
                line(
                  const PpIcon('document'),
                  DashboardMenus.filesOf(stats.files),
                ),
              ]),
            ],
          ),
        ),
      ),
    );
  }
}

/// Large round picture that a click replaces.
class DashPhotoButton extends StatelessWidget {
  const DashPhotoButton({
    super.key,
    required this.photo,
    required this.label,
    required this.onTap,
  });

  final DashPhoto photo;
  final String label;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final colors = PpTheme.of(context).colors;
    return Semantics(
      button: true,
      label: label,
      child: Hover(
        builder: (context, hovered) => GestureDetector(
          onTap: onTap,
          child: Stack(
            children: [
              photo,
              if (hovered)
                Container(
                  width: photo.size,
                  height: photo.size,
                  alignment: Alignment.center,
                  decoration: BoxDecoration(
                    shape: BoxShape.circle,
                    color: colors.accentPrimary,
                  ),
                  child: PpIcon('img', color: colors.foregroundPrimary),
                ),
            ],
          ),
        ),
      ),
    );
  }
}
