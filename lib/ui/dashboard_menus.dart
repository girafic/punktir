import 'package:flutter/widgets.dart';

import '../l10n/l10n.dart';
import '../online/account.dart';
import '../online/accounts.dart';
import '../online/comments.dart';
import '../online/dashboard.dart';
import '../online/dashboard_desk.dart';
import '../online/team_fonts.dart';
import '../online/teams.dart';
import '../online/webhooks.dart';
import '../platform/key_map.dart';
import '../platform/links.dart';
import 'account_dialogs.dart';
import 'canvas_menu.dart';
import 'dashboard_webhooks.dart';
import 'dialogs.dart';
import 'team_dialogs.dart';

/// Whether a click goes to a new tab, as in browsers.
bool get opensTab => pressedModifiers.command;

/// What the shell does for the dashboard.
class DashboardActions {
  const DashboardActions({
    required this.open,
    required this.openInTab,
    required this.openProject,
    required this.openThread,
    required this.create,
    required this.import,
    required this.download,
    required this.addFonts,
    required this.downloadFont,
    required this.choosePhoto,
    required this.chooseAccountPhoto,
    required this.logIn,
    required this.addAccount,
    required this.useAccount,
  });

  final ValueChanged<DashFile> open;

  /// Both go to a new tab.
  final ValueChanged<DashFile> openInTab;
  final ValueChanged<DashProject> openProject;

  /// Opens the file with the thread.
  final ValueChanged<CommentThread> openThread;

  /// Creates a file in a project and opens it.
  final ValueChanged<DashProject> create;
  final ValueChanged<DashProject> import;
  final ValueChanged<List<DashFile>> download;

  /// Lets the user choose font files.
  final VoidCallback addFonts;
  final ValueChanged<TeamFont> downloadFont;

  /// Lets the user choose a picture for the team.
  final ValueChanged<DashTeam> choosePhoto;

  /// The same for the account.
  final VoidCallback chooseAccountPhoto;
  final VoidCallback logIn;

  /// Logs in to one more account.
  final VoidCallback addAccount;

  /// Goes on with another account in this tab.
  final ValueChanged<PenpotAccount> useAccount;
}

/// Menus and confirmations for files and projects, after `file_menu.cljs` and
/// `project_menu.cljs`.
class DashboardMenus {
  const DashboardMenus(this.desk, this.actions);

  final DashboardDesk desk;
  final DashboardActions actions;

  void openProject(DashProject project) => opensTab
      ? actions.openProject(project)
      : desk.go(DashSection.project, projectId: project.id);

  static String filesOf(int count) =>
      count == 1 ? tr('1 file') : tr('{0} files', [count]);

  List<MenuEntry> forFiles(BuildContext context, List<DashFile> files) {
    final isTrash = desk.section == DashSection.deleted;
    if (files.isEmpty) return const [];
    if (isTrash) return _forTrash(context, files);
    final canEdit = desk.canEdit;
    // The search finds files from all projects, it stays there when opening
    // one.
    final isSearch = desk.section == DashSection.search;
    final isLibraries = desk.section == DashSection.libraries;
    final file = files.first;
    final number = files.length;
    final isMany = number > 1;
    final targets = _targets(context, files);
    return [
      if (!isMany)
        MenuEntry(
          tr('Open file in a new tab'),
          () => actions.openInTab(file),
        ),
      if (canEdit && !isSearch && !isMany)
        MenuEntry(tr('Rename'), () => desk.editing = file.id),
      if (canEdit && !isSearch)
        MenuEntry(
          isMany ? tr('Duplicate {0} files', [number]) : tr('Duplicate'),
          () => desk.duplicateFiles(files),
        ),
      if (canEdit && !isSearch && !isLibraries && targets.isNotEmpty)
        MenuEntry.group(
          isMany ? tr('Move {0} files to', [number]) : tr('Move to'),
          targets,
        ),
      if (canEdit && !isSearch && !isMany)
        if (file.isShared)
          MenuEntry(tr('Unpublish Library'), () => _unpublish(context, files))
        else
          MenuEntry(
            tr('Add as Shared Library'),
            () => _publish(context, file),
          ),
      MenuEntry(
        isMany
            ? tr('Download {0} Penpot files (.penpot)', [number])
            : tr('Download Penpot file (.penpot)'),
        () => actions.download(files),
        gap: !isMany,
      ),
      if (canEdit && isMany && files.any((file) => file.isShared))
        MenuEntry(
          tr('Unpublish {0} files', [number]),
          () => _unpublish(context, files),
        ),
      if (canEdit && !isSearch && !isLibraries)
        MenuEntry(
          isMany ? tr('Delete {0} files', [number]) : tr('Delete'),
          () => _delete(context, files),
          gap: true,
        ),
    ];
  }

  /// First the projects of the team, then those of the others.
  List<MenuEntry> _targets(BuildContext context, List<DashFile> files) {
    final from = {for (final file in files) file.projectId};
    final own = <MenuEntry>[];
    final others = <String, List<MenuEntry>>{};
    for (final project in desk.everywhere) {
      if (from.contains(project.id)) continue;
      final isOwn = project.teamId == desk.team?.id;
      final list = isOwn ? own : others.putIfAbsent(project.team, () => []);
      list.add(
        MenuEntry(
          project.title,
          () => _move(context, files, project, leavesTeam: !isOwn),
        ),
      );
    }
    return [
      ...own,
      if (others.isNotEmpty)
        MenuEntry.group(tr('Move to other team'), [
          for (final MapEntry(:key, :value) in others.entries)
            MenuEntry.group(key, value),
        ], gap: own.isNotEmpty),
    ];
  }

  Future<void> _move(
    BuildContext context,
    List<DashFile> files,
    DashProject project, {
    required bool leavesTeam,
  }) async {
    final shared = [
      for (final file in files)
        if (file.isShared) file,
    ];
    if (leavesTeam && shared.isNotEmpty) {
      final many = shared.length > 1;
      final agrees = await _askAboutLibraries(
        context,
        shared,
        title: many ? tr('Move libraries') : tr('Move library'),
        text: many
            ? tr('Are you sure you want to move these libraries?')
            : tr('Are you sure you want to move this library?'),
        label: tr('Move'),
      );
      if (!agrees) return;
    }
    await desk.moveFiles(files, project);
  }

  /// Confirmation that says where the libraries are used.
  Future<bool> _askAboutLibraries(
    BuildContext context,
    List<DashFile> files, {
    required String title,
    required String text,
    required String label,
  }) async {
    final users = await desk.usersOf(files);
    if (!context.mounted) return false;
    final many = files.length > 1;
    return askToAgree(
      context,
      title: title,
      text: users.isEmpty
          ? tr(
              '{0} {1} not activated in any file.',
              [text, many ? tr('They are') : tr('It is')],
            )
          : tr(
              '{0} {1} activated here: {2}.',
              [text, many ? tr('They are') : tr('It is'), users.join(', ')],
            ),
      label: label,
      isDanger: true,
    );
  }

  Future<void> _publish(BuildContext context, DashFile file) async {
    final agrees = await askToAgree(
      context,
      title: tr('Add as Shared Library'),
      text:
          tr(
            'Components, colors and typographies from “{0}” can then be used '
            'in the other files of the team.',
            [file.name],
          ),
      label: tr('Add'),
    );
    if (agrees) await desk.share([file], isShared: true);
  }

  Future<void> _unpublish(BuildContext context, List<DashFile> files) async {
    final shared = [
      for (final file in files)
        if (file.isShared) file,
    ];
    final many = shared.length > 1;
    final agrees = await _askAboutLibraries(
      context,
      shared,
      title: many
          ? tr('Unpublish libraries')
          : tr('Unpublish Library'),
      text: many
          ? tr('Are you sure you want to unpublish these libraries?')
          : tr('Are you sure you want to unpublish this library?'),
      label: tr('Unpublish'),
    );
    if (agrees) await desk.share(shared, isShared: false);
  }

  Future<void> _delete(BuildContext context, List<DashFile> files) async {
    final many = files.length > 1;
    final title = many
        ? tr('Delete {0} files', [files.length])
        : tr('Delete file');
    final text = many
        ? tr('Are you sure you want to delete {0} files?', [files.length])
        : tr('Are you sure you want to delete “{0}”?', [files.single.name]);
    final shared = [
      for (final file in files)
        if (file.isShared) file,
    ];
    final agrees = shared.isEmpty
        ? await askToAgree(
            context,
            title: title,
            text: tr(
              '{0} You can get this back under “Deleted” for a while.',
              [text],
            ),
            label: tr('Delete'),
            isDanger: true,
          )
        : await _askAboutLibraries(
            context,
            shared,
            title: title,
            text: shared.length == files.length
                ? text
                : tr(
                    '{0} This includes libraries: {1}.',
                    [text, shared.map((file) => file.name).join(', ')],
                  ),
            label: tr('Delete'),
          );
    if (agrees) await desk.deleteFiles(files);
  }

  // --- Trash ----------------------------------------------------------------

  List<MenuEntry> _forTrash(BuildContext context, List<DashFile> files) => [
    MenuEntry(
      files.length == 1 ? tr('Restore file') : tr('Restore files'),
      () => desk.restoreFiles(files),
    ),
    MenuEntry(
      files.length == 1 ? tr('Delete file') : tr('Delete files'),
      () => purge(context, files),
    ),
  ];

  /// For a project in the trash.
  List<MenuEntry> forDeleted(BuildContext context, DashProject project) => [
    MenuEntry(tr('Restore project'), () async {
      final agrees = await askToAgree(
        context,
        title: tr('Restore Project'),
        text: tr(
          "You're going to restore {0} project and all the files contained in "
          'it.',
          [project.name],
        ),
        label: tr('Continue'),
      );
      if (agrees) await desk.restoreProject(project);
    }),
    MenuEntry(tr('Delete project'), () async {
      final agrees = await askToAgree(
        context,
        title: tr('Delete forever'),
        text: tr(
          'Are you sure you want to delete {0} forever? This cannot be undone.',
          [tr('“{0}”', [project.name])],
        ),
        label: tr('Delete forever'),
        isDanger: true,
      );
      if (agrees) await desk.purgeProject(project);
    }),
  ];

  Future<void> restoreAll(BuildContext context, List<DashFile> files) async {
    final agrees = await askToAgree(
      context,
      title: tr('Restore all projects and files'),
      text:
          tr(
            "You're going to restore all your projects and files. This may "
            'take a while.',
          ),
      label: tr('Continue'),
    );
    if (agrees) await desk.restoreFiles(files);
  }

  Future<void> purge(
    BuildContext context,
    List<DashFile> files, {
    bool isAll = false,
  }) async {
    final what = isAll
        ? tr('all projects and files')
        : files.length == 1
        ? tr('“{0}”', [files.single.name])
        : tr('{0} files', [files.length]);
    final agrees = await askToAgree(
      context,
      title: tr('Delete forever'),
      text:
          tr(
            'Are you sure you want to delete {0} forever? This cannot be '
            'undone.',
            [what],
          ),
      label: tr('Delete forever'),
      isDanger: true,
    );
    if (agrees) await desk.purgeFiles(files);
  }

  // --- Projects -------------------------------------------------------------

  List<MenuEntry> forProject(BuildContext context, DashProject project) => [
    if (!project.isDefault) ...[
      MenuEntry(tr('Rename'), () => desk.editing = project.id),
      MenuEntry(tr('Duplicate'), () => desk.duplicateProject(project)),
      MenuEntry(
        project.isPinned ? tr('Unpin') : tr('Pin'),
        () => desk.pin(project),
      ),
      if (desk.teams.length > 1)
        MenuEntry.group(tr('Move to'), [
          for (final team in desk.teams)
            if (team.id != project.teamId && team.canEdit)
              MenuEntry(team.title, () => desk.moveProject(project, team)),
        ]),
    ],
    MenuEntry(tr('Import Penpot files'), () => actions.import(project)),
    if (!project.isDefault)
      MenuEntry(
        tr('Delete'),
        () => _deleteProject(context, project),
        gap: true,
      ),
  ];

  Future<void> _deleteProject(BuildContext context, DashProject project) async {
    final agrees = await askToAgree(
      context,
      title: tr('Delete project'),
      text:
          tr(
            'Are you sure you want to delete the project “{0}” with all files '
            'in it?',
            [project.name],
          ),
      label: tr('Delete project'),
      isDanger: true,
    );
    if (agrees) await desk.deleteProject(project);
  }

  // --- Fonts ----------------------------------------------------------------

  List<MenuEntry> forFont(BuildContext context, TeamFont font) => [
    MenuEntry(tr('Edit'), () => desk.editing = font.id),
    MenuEntry(tr('Download'), () => actions.downloadFont(font)),
    MenuEntry(tr('Delete'), () => _deleteFont(context, font)),
  ];

  Future<void> _deleteFont(BuildContext context, TeamFont font) async {
    final agrees = await askToAgree(
      context,
      title: tr('Deleting font'),
      text: tr(
        'Are you sure you want to delete this font? It will not load if is '
        'used in a file.',
      ),
      label: tr('Delete'),
      isDanger: true,
    );
    if (agrees) await desk.deleteFont(font);
  }

  Future<void> deleteCut(
    BuildContext context,
    TeamFont font,
    TeamFontCut cut,
  ) async {
    final agrees = await askToAgree(
      context,
      title: tr('Deleting font style'),
      text: tr(
        'Are you sure you want to delete this font style? It will not load if '
        'is used in a file.',
      ),
      label: tr('Delete'),
      isDanger: true,
    );
    if (agrees) await desk.deleteFontCut(font, cut);
  }

  // --- Team and account -----------------------------------------------------

  /// What belongs to [team], `options-dropdown*` in Penpot. The personal
  /// projects have none of it.
  List<MenuEntry> forTeam(BuildContext context, DashTeam team) => [
    MenuEntry(tr('Members'), () => desk.go(DashSection.members)),
    if (team.isAdmin)
      MenuEntry(tr('Invitations'), () => desk.go(DashSection.invitations)),
    MenuEntry(tr('Webhooks'), () => desk.go(DashSection.webhooks)),
    MenuEntry(tr('Settings'), () => desk.go(DashSection.settings)),
    ...MenuEntry.block([
      if (team.isAdmin)
        MenuEntry(tr('Rename'), () => _renameTeam(context, team)),
      MenuEntry(tr('Leave team'), () => leaveTeam(context, team)),
      if (team.isOwner)
        MenuEntry(tr('Delete team'), () => _deleteTeam(context, team)),
    ]),
  ];

  Future<void> createTeam(BuildContext context) async {
    final name = await askForTeamName(context, title: tr('Create new team'));
    if (name != null) await desk.createTeam(name);
  }

  Future<void> _renameTeam(BuildContext context, DashTeam team) async {
    final name = await askForTeamName(
      context,
      title: tr('Rename team'),
      name: team.name,
    );
    if (name != null && name != team.name) await desk.renameTeam(team, name);
  }

  Future<void> _deleteTeam(BuildContext context, DashTeam team) async {
    final agrees = await askToAgree(
      context,
      title: tr('Deleting team'),
      text: tr(
        'Are you sure you want to delete this team? All projects and files '
        'associated with team will be permanently deleted.',
      ),
      label: tr('Delete team'),
      isDanger: true,
    );
    if (agrees) await desk.deleteTeam(team);
  }

  /// Whoever owns the team has to hand it over first. If nobody else is in it,
  /// only deleting remains.
  Future<void> leaveTeam(BuildContext context, DashTeam team) async {
    final members = await desk.membersNow(team);
    if (members.isEmpty || !context.mounted) return;
    if (members.length == 1) {
      final agrees = await askToAgree(
        context,
        title: tr('Leaving team'),
        text:
            '${tr('Are you sure you want to leave the {0} team?', [team.name])}'
            '\n\n'
            '${tr("As you're the only member of this team, the team will be "
                'deleted along with its projects and files.')}',
        label: tr('Leave team'),
        isDanger: true,
      );
      if (agrees) await desk.deleteTeam(team);
      return;
    }
    if (team.isOwner) {
      final heir = await askForHeir(
        context,
        members: [
          for (final member in members)
            if (member.id != desk.me) member,
        ],
      );
      if (heir != null) await desk.leaveTeam(team, heir: heir.id);
      return;
    }
    final agrees = await askToAgree(
      context,
      title: tr('Leaving team'),
      text: tr('Are you sure you want to leave this team?'),
      label: tr('Leave team'),
      isDanger: true,
    );
    if (agrees) await desk.leaveTeam(team);
  }

  // --- Members and invitations ----------------------------------------------

  /// Empty if nothing can be changed about the role.
  List<MenuEntry> forRole(BuildContext context, TeamMember member) {
    final team = desk.team;
    if (team == null || !team.isAdmin || member.role == TeamRole.owner) {
      return const [];
    }
    return [
      for (final role in TeamRole.values)
        if (role != TeamRole.owner)
          MenuEntry(
            role.label,
            () => desk.setRole(member, role),
            checked: role == member.role,
          )
        else if (team.isOwner)
          MenuEntry(role.label, () => _promote(context, member)),
    ];
  }

  Future<void> _promote(BuildContext context, TeamMember member) async {
    final agrees = await askToAgree(
      context,
      title: tr('New team owner'),
      text:
          '${tr(
            'You are the current owner of this team. Are you sure you want to '
            'make {0} the new owner of the team?',
            [member.name],
          )}\n\n'
          '${tr(
            'If you transfer the ownership, you will change your role to '
            'Admin, losing some permissions over this team.',
          )}',
      label: tr('Transfer ownership'),
    );
    if (agrees) await desk.setRole(member, TeamRole.owner);
  }

  List<MenuEntry> forMember(BuildContext context, TeamMember member) {
    final team = desk.team;
    if (team == null) return const [];
    return [
      if (member.id == desk.me)
        MenuEntry(tr('Leave team'), () => leaveTeam(context, team))
      else if (team.isAdmin && (member.role != TeamRole.owner || team.isOwner))
        MenuEntry(tr('Remove member'), () => _removeMember(context, member)),
    ];
  }

  Future<void> _removeMember(BuildContext context, TeamMember member) async {
    final agrees = await askToAgree(
      context,
      title: tr('Delete team member'),
      text: tr('Are you sure you want to delete this member from the team?'),
      label: tr('Delete member'),
      isDanger: true,
    );
    if (agrees) await desk.removeMember(member);
  }

  Future<void> invite(
    BuildContext context, {
    InviteOrigin origin = InviteOrigin.team,
  }) async {
    final team = desk.team;
    if (team == null) return;
    // Whoever is a member already does not get an invitation.
    final members = await desk.membersNow(team);
    if (members.isEmpty || !context.mounted) return;
    final wish = await askWhomToInvite(
      context,
      members: members,
      origin: origin,
    );
    if (wish != null) await desk.invite(wish.emails, wish.role);
  }

  static String _listed(List<TeamInvitation> invitations) => [
    for (final open in invitations) '- ${open.email} (${open.role.label})',
  ].join('\n');

  Future<void> inviteAgain(
    BuildContext context,
    List<TeamInvitation> invitations,
  ) async {
    final agrees = await askToAgree(
      context,
      title: tr('Resend invitations'),
      text:
          "${tr("You're going to resend the invitations to:")}\n"
          '${_listed(invitations)}',
      label: tr('Resend'),
    );
    if (agrees) await desk.inviteAgain(invitations);
  }

  Future<void> withdraw(
    BuildContext context,
    List<TeamInvitation> invitations,
  ) async {
    final agrees = await askToAgree(
      context,
      title: tr('Delete invitations'),
      text:
          "${tr("You're going to delete the invitations to:")}\n"
          '${_listed(invitations)}',
      label: tr('Continue'),
    );
    if (agrees) await desk.withdraw(invitations);
  }

  // --- Account --------------------------------------------------------------

  Future<void> deletePhoto(BuildContext context) async {
    final agrees = await askToAgree(
      context,
      title: tr('Delete profile photo'),
      text: tr('Are you sure you want to delete your profile photo?'),
      label: tr('Delete'),
      isDanger: true,
    );
    if (agrees) await desk.deleteAccountPhoto();
  }

  Future<void> changeEmail(BuildContext context, String email) async {
    final next = await askForEmail(context, email: email);
    if (next != null) await desk.changeEmail(next);
  }

  Future<void> deleteAccount(BuildContext context) async {
    final agrees = await askToAgree(
      context,
      title: tr('Are you sure you want to delete your account?'),
      text: tr(
        'By removing your account you’ll lose all your current projects and '
        'archives.',
      ),
      cancel: tr('Cancel and keep my account'),
      label: tr('Yes, delete my account'),
      isDanger: true,
    );
    if (agrees) await desk.deleteAccount();
  }

  Future<void> editWebhook(BuildContext context, [Webhook? webhook]) =>
      askForWebhook(context, desk, webhook);

  Future<void> deleteWebhook(BuildContext context, Webhook webhook) async {
    final agrees = await askToAgree(
      context,
      title: tr('Deleting webhook'),
      text: tr('Are you sure you want to delete this webhook?'),
      label: tr('Delete webhook'),
      isDanger: true,
    );
    if (agrees) await desk.deleteWebhook(webhook);
  }

  Future<void> createKey(BuildContext context) async {
    final wish = await askForAccessKey(context);
    if (wish == null) return;
    final token = await desk.createAccessKey(wish.name, days: wish.days);
    if (token == null || token.isEmpty || !context.mounted) return;
    await showAccessKey(
      context,
      token: token,
      expires: switch (wish.days) {
        null => null,
        final days? => DateTime.now().add(Duration(days: days)),
      },
    );
  }

  Future<void> deleteKey(BuildContext context, AccessKey key) async {
    final agrees = await askToAgree(
      context,
      title: trIn('access', 'Delete token'),
      text: tr('Are you sure you want to delete this token?'),
      label: trIn('access', 'Delete token'),
      isDanger: true,
    );
    if (agrees) await desk.deleteAccessKey(key);
  }

  /// Penpot also has one about itself there. In a browser one reloads the page,
  /// here the menu does it.
  /// The accounts to choose from. Penpot only knows one per browser.
  List<MenuEntry> accountChoices() => [
    for (final account in desk.accounts)
      MenuEntry.choice(
        desk.labelOf(account),
        () => actions.useAccount(account),
        checked: desk.isCurrent(account),
      ),
  ];

  List<MenuEntry> forAccount() => [
    if (desk.accounts.length > 1) ...accountChoices(),
    MenuEntry(tr('Add account'), actions.addAccount),
    MenuEntry(
      tr('Your account'),
      () => desk.go(DashSection.profile),
      gap: true,
    ),
    MenuEntry(tr('Reload'), desk.reload),
    MenuEntry.group(tr('Help & Learning'), [
      for (final (label, address) in [
        (tr('Help Center'), 'https://help.penpot.app'),
        (tr('Learning Center'), 'https://penpot.app/learning-center'),
        (tr('Penpot hub'), 'https://penpot.app/penpothub'),
      ])
        MenuEntry(label, () => openLink(address)),
    ], gap: true),
    MenuEntry.group(tr('Community & Contributions'), [
      for (final (label, address) in [
        (tr('Github repository'), 'https://github.com/penpot/penpot'),
        (tr('Community'), 'https://community.penpot.app'),
      ])
        MenuEntry(label, () => openLink(address)),
    ]),
    MenuEntry(tr('Logout'), desk.logOut, gap: true),
  ];
}
