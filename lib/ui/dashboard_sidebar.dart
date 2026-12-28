import 'dart:async';
import 'dart:math' as math;
import 'dart:typed_data';

import 'package:flutter/gestures.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/widgets.dart';

import '../l10n/l10n.dart';
import '../online/comments.dart';
import '../online/dashboard.dart';
import '../online/dashboard_desk.dart';
import 'canvas_menu.dart';
import 'comments.dart';
import 'controls.dart';
import 'dashboard_files.dart';
import 'dashboard_menus.dart';
import 'dashboard_team.dart';
import 'dialogs.dart';
import 'theme.dart';
import 'workspace_header.dart';

/// Left sidebar of the dashboard, after `sidebar.cljs`: team, search, projects,
/// sources and pinned ones, the account and its notifications at the bottom.
/// The files on the device are not in Penpot.
class DashSidebar extends StatelessWidget {
  const DashSidebar({super.key, required this.desk, required this.menus});

  final DashboardDesk desk;
  final DashboardMenus menus;

  @override
  Widget build(BuildContext context) {
    final PpTheme(:colors, :type) = PpTheme.of(context);
    final section = desk.section;
    final drafts = desk.visibleProjects
        .where((project) => project.isDefault)
        .firstOrNull;
    final pinned = desk.pinned;
    final isAccount = desk.isConnected && section.isAboutAccount;
    Widget heading(String text) => Padding(
      padding: const EdgeInsets.fromLTRB(Sp.xxl, Sp.xxl, Sp.s, Sp.s),
      child: PpHeadline(text),
    );
    return Container(
      decoration: BoxDecoration(
        color: colors.backgroundPrimary,
        border: Border(right: BorderSide(color: colors.backgroundQuaternary)),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          if (desk.isConnected && !isAccount)
            _TeamSwitch(desk: desk, menus: menus),
          Expanded(
            child: ListView(
              padding: EdgeInsets.only(
                top: desk.isConnected && !isAccount ? 0 : Sp.m,
                bottom: Sp.l,
              ),
              children: [
                if (isAccount) ...[
                  _NavItem(
                    label: tr('Dashboard'),
                    icon: 'arrow-left',
                    isActive: false,
                    onTap: () => desk.go(DashSection.projects),
                  ),
                  const SizedBox(height: Sp.xxl),
                  for (final (page, label) in [
                    (DashSection.profile, tr('Profile')),
                    (DashSection.password, tr('Password')),
                    (DashSection.notifications, tr('Notifications')),
                    (DashSection.options, tr('Settings')),
                    (DashSection.accessKeys, tr('Integrations')),
                  ])
                    _NavItem(
                      label: label,
                      isActive: section == page,
                      onTap: () => desk.go(page),
                    ),
                  heading(tr('Offline')),
                ] else if (desk.isConnected) ...[
                  _Search(desk: desk),
                  const SizedBox(height: Sp.xxl),
                  _NavItem(
                    label: tr('Projects'),
                    isActive:
                        section == DashSection.projects ||
                        section == DashSection.deleted,
                    onTap: () => desk.go(DashSection.projects),
                  ),
                  if (drafts != null)
                    DashDropZone(
                      desk: desk,
                      project: drafts,
                      builder: (context, isOver) => _NavItem(
                        label: tr('Drafts'),
                        isActive: desk.isInDrafts,
                        isOver: isOver,
                        onTap: () => menus.openProject(drafts),
                      ),
                    ),
                  heading(tr('Sources')),
                  _NavItem(
                    label: tr('Fonts'),
                    isActive: section == DashSection.fonts,
                    onTap: () => desk.go(DashSection.fonts),
                  ),
                  _NavItem(
                    label: trIn('shared', 'Libraries'),
                    isActive: section == DashSection.libraries,
                    onTap: () => desk.go(DashSection.libraries),
                  ),
                  heading(tr('Pinned Projects')),
                  for (final project in pinned) _pinned(context, project),
                  if (pinned.isEmpty)
                    Padding(
                      padding: const EdgeInsets.all(Sp.m),
                      child: Row(
                        spacing: 10,
                        children: [
                          const Padding(
                            padding: EdgeInsets.only(left: 10),
                            child: PpIcon.small('pin'),
                          ),
                          Expanded(
                            child: Text(
                              tr('Pinned projects will appear here'),
                              style: type.bodySmallMuted,
                            ),
                          ),
                        ],
                      ),
                    ),
                  heading(tr('Offline')),
                ],
                _NavItem(
                  label: tr('On this device'),
                  isActive: section == DashSection.device,
                  onTap: () => desk.go(DashSection.device),
                ),
                if (!desk.isConnected)
                  _NavItem(
                    label: tr('Settings'),
                    isActive: section == DashSection.options,
                    onTap: () => desk.go(DashSection.options),
                  ),
              ],
            ),
          ),
          Container(
            padding: const EdgeInsets.symmetric(
              horizontal: Sp.l,
              vertical: Sp.m,
            ),
            decoration: BoxDecoration(
              color: colors.backgroundTertiary,
              border: Border(top: BorderSide(color: colors.backgroundQuaternary)),
            ),
            child: desk.isConnected
                ? _Account(desk: desk, menus: menus)
                : Column(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    spacing: Sp.s,
                    children: [
                      if (desk.problem case final problem?)
                        Text(problem, style: type.bodySmallMuted),
                      if (desk.problem != null)
                        PpButton(
                          label: tr('Try again'),
                          onTap: desk.isStarting ? null : desk.restore,
                        ),
                      // The login of one can be over, the others go on.
                      if (desk.accounts.length > 1)
                        Builder(
                          builder: (anchor) => PpButton(
                            label: tr('Switch account'),
                            onTap: desk.isStarting
                                ? null
                                : () => unawaited(
                                    _showAbove(
                                      anchor,
                                      anchor.findRenderObject()! as RenderBox,
                                      menus.accountChoices(),
                                    ),
                                  ),
                          ),
                        ),
                      PpButton(
                        label: desk.isStarting
                            ? tr('Signing in…')
                            : tr('Sign in to Penpot'),
                        primary: true,
                        onTap: desk.isStarting ? null : menus.actions.logIn,
                      ),
                    ],
                  ),
          ),
        ],
      ),
    );
  }

  Widget _pinned(BuildContext context, DashProject project) {
    // On its own page, the title is the field.
    if (desk.editing == project.id && desk.project == null) {
      return Padding(
        padding: const EdgeInsets.fromLTRB(Sp.l, Sp.xxs, Sp.s, Sp.xxs),
        child: DashNameField(desk: desk, project: project),
      );
    }
    return DashDropZone(
      desk: desk,
      project: project,
      builder: (context, isOver) => _NavItem(
        label: project.name,
        isActive: desk.project?.id == project.id,
        isOver: isOver,
        onTap: () => menus.openProject(project),
        onMenu: desk.canEdit
            ? (at) => unawaited(
                showPpMenu(context, at, menus.forProject(context, project)),
              )
            : null,
      ),
    );
  }
}

/// Accepts dragged files and puts them into [project], also from outside the
/// app, see [projectAt].
class DashDropZone extends StatelessWidget {
  const DashDropZone({
    super.key,
    required this.desk,
    required this.project,
    required this.builder,
  });

  final DashboardDesk desk;
  final DashProject project;
  final Widget Function(BuildContext context, bool isOver) builder;

  /// The project that is visible at [global], if any.
  static DashProject? projectAt(BuildContext context, Offset global) {
    final result = HitTestResult();
    WidgetsBinding.instance.hitTestInView(
      result,
      global,
      View.of(context).viewId,
    );
    for (final entry in result.path) {
      if (entry.target case RenderMetaData(:final DashProject metaData)) {
        return metaData;
      }
    }
    return null;
  }

  @override
  Widget build(BuildContext context) => MetaData(
    metaData: project,
    child: DragTarget<DashDrag>(
      onWillAcceptWithDetails: (details) =>
          desk.canEdit && details.data.file.projectId != project.id,
      onAcceptWithDetails: (details) => unawaited(
        desk.moveFiles(desk.withSelection(details.data.file), project),
      ),
      builder: (context, candidates, _) =>
          builder(context, candidates.isNotEmpty),
    ),
  );
}

class DashNameField extends StatelessWidget {
  const DashNameField({super.key, required this.desk, required this.project});

  final DashboardDesk desk;
  final DashProject project;

  @override
  Widget build(BuildContext context) => PpTextField(
    value: project.name,
    autofocus: true,
    onSubmitted: (text) =>
        unawaited(desk.renameProject(project, text.trim())),
    onDone: () => desk.editing = null,
  );
}

// --- Team --------------------------------------------------------------------

/// The open team with a menu for switching and one for managing it, after
/// `organization_team_switch.cljs`.
class _TeamSwitch extends StatelessWidget {
  const _TeamSwitch({required this.desk, required this.menus});

  final DashboardDesk desk;
  final DashboardMenus menus;

  static const double _height = 64;

  void _open(BuildContext anchor) {
    final button = anchor.findRenderObject()! as RenderBox;
    final corner = button.localToGlobal(Offset.zero);
    unawaited(
      showPpPopover<void>(
        anchor,
        builder: (context) => _TeamMenu(
          at: corner + const Offset(0, _height + Sp.xs),
          desk: desk,
          onCreate: () => unawaited(menus.createTeam(anchor)),
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final PpTheme(:colors, :type) = PpTheme.of(context);
    final team = desk.team;
    final hasOptions = team != null && !team.isDefault;
    Widget surface({
      required String label,
      required BorderRadius radius,
      required ValueChanged<BuildContext> onTap,
      required Widget Function(bool hovered) child,
    }) => Semantics(
      button: true,
      label: label,
      child: Builder(
        builder: (anchor) => Hover(
          builder: (context, hovered) => GestureDetector(
            behavior: HitTestBehavior.opaque,
            onTap: () => onTap(anchor),
            child: DecoratedBox(
              decoration: BoxDecoration(
                color: hovered
                    ? colors.backgroundQuaternary
                    : colors.backgroundTertiary,
                borderRadius: radius,
              ),
              child: child(hovered),
            ),
          ),
        ),
      ),
    );
    const left = Radius.circular(8);
    return Container(
      height: _height + 2 * Sp.s,
      padding: const EdgeInsets.all(Sp.s),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        spacing: Sp.xxs,
        children: [
          Expanded(
            child: surface(
              label: tr('Switch team'),
              radius: BorderRadius.horizontal(
                left: left,
                right: hasOptions ? Radius.zero : left,
              ),
              onTap: _open,
              child: (_) => Padding(
                padding: const EdgeInsets.only(left: Sp.l, right: Sp.m),
                child: Row(
                  spacing: Sp.s,
                  children: [
                    _TeamPicture(desk: desk, team: team, size: 32),
                    Expanded(
                      child: Text(
                        team?.title ?? '…',
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: type.bodyLarge,
                      ),
                    ),
                  ],
                ),
              ),
            ),
          ),
          if (hasOptions)
            SizedBox(
              width: 40,
              child: surface(
                label: tr('Team management'),
                radius: const BorderRadius.horizontal(right: left),
                onTap: (anchor) =>
                    openMenuBelow(anchor, menus.forTeam(anchor, team)),
                child: (hovered) => Center(
                  child: PpIcon(
                    'menu',
                    color: hovered ? colors.accentPrimary : null,
                  ),
                ),
              ),
            ),
        ],
      ),
    );
  }
}

/// Picture of a team, for the own projects an icon.
class _TeamPicture extends StatelessWidget {
  const _TeamPicture({
    required this.desk,
    required this.team,
    required this.size,
  });

  final DashboardDesk desk;
  final DashTeam? team;
  final double size;

  @override
  Widget build(BuildContext context) {
    final team = this.team;
    return team == null || team.isDefault
        ? SizedBox.square(
            dimension: size,
            child: const Center(child: PpIcon.sized('files', 20)),
          )
        : DashPhoto(
            desk: desk,
            name: team.name,
            photoId: team.photoId,
            size: size,
          );
  }
}

/// All teams with their pictures, the own projects come last.
class _TeamMenu extends StatelessWidget {
  const _TeamMenu({
    required this.at,
    required this.desk,
    required this.onCreate,
  });

  final Offset at;
  final DashboardDesk desk;
  final VoidCallback onCreate;

  @override
  Widget build(BuildContext context) {
    final PpTheme(:colors, :type) = PpTheme.of(context);
    Widget line() => Container(
      height: 1,
      margin: const EdgeInsets.only(bottom: Sp.xxs),
      color: colors.backgroundQuaternary,
    );
    Widget item(
      String label, {
      required Widget Function(bool hovered) lead,
      required VoidCallback onTap,
      bool isCurrent = false,
    }) => Semantics(
      button: true,
      selected: isCurrent,
      child: Hover(
        builder: (context, hovered) => GestureDetector(
          behavior: HitTestBehavior.opaque,
          onTap: () {
            Navigator.of(context).pop();
            onTap();
          },
          child: Container(
            height: 40,
            margin: const EdgeInsets.only(bottom: Sp.xxs),
            padding: const EdgeInsets.only(left: Sp.m, right: Sp.s),
            decoration: BoxDecoration(
              color: hovered ? colors.backgroundQuaternary : null,
              borderRadius: BorderRadius.circular(8),
            ),
            child: Row(
              spacing: Sp.s,
              children: [
                lead(hovered),
                Expanded(
                  child: Text(
                    label,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: hovered || isCurrent
                        ? type.bodySmall
                        : type.bodySmallMuted,
                  ),
                ),
                if (isCurrent) const PpIcon.small('tick'),
              ],
            ),
          ),
        ),
      ),
    );
    Widget row(DashTeam team) => item(
      team.title,
      lead: (_) => _TeamPicture(desk: desk, team: team, size: 24),
      onTap: () => desk.chooseTeam(team),
      isCurrent: team.id == desk.team?.id,
    );
    final listed = desk.teams.where((team) => !team.isDefault).toList();
    final own = desk.teams.where((team) => team.isDefault);
    return Stack(
      children: [
        Positioned(
          left: at.dx,
          top: at.dy,
          child: Container(
            width: 287,
            constraints: BoxConstraints(
              maxHeight: math.min(
                520,
                math.max(160, MediaQuery.sizeOf(context).height - at.dy - Sp.s),
              ),
            ),
            padding: const EdgeInsets.all(Sp.s),
            decoration: BoxDecoration(
              color: colors.backgroundTertiary,
              borderRadius: BorderRadius.circular(8),
              border: Border.all(color: colors.backgroundQuaternary, width: 2),
              boxShadow: [BoxShadow(color: colors.shadowDark, blurRadius: 12)],
            ),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Flexible(
                  child: ListView(
                    shrinkWrap: true,
                    padding: EdgeInsets.zero,
                    children: [
                      Padding(
                        padding: const EdgeInsets.fromLTRB(Sp.m, Sp.s, 6, 8),
                        child: PpHeadline(tr('Teams')),
                      ),
                      ...listed.map(row),
                    ],
                  ),
                ),
                if (listed.isNotEmpty) line(),
                ...own.map(row),
                line(),
                item(
                  tr('Create new team'),
                  lead: (hovered) => Container(
                    width: 24,
                    height: 24,
                    decoration: BoxDecoration(
                      shape: BoxShape.circle,
                      color: hovered
                          ? colors.accentPrimary
                          : colors.backgroundSecondary,
                    ),
                    child: Center(
                      child: PpIcon(
                        'add',
                        color: hovered ? colors.backgroundSecondary : null,
                      ),
                    ),
                  ),
                  onTap: onCreate,
                ),
              ],
            ),
          ),
        ),
      ],
    );
  }
}

// --- Search ------------------------------------------------------------------

class _Search extends StatelessWidget {
  const _Search({required this.desk});

  final DashboardDesk desk;

  @override
  Widget build(BuildContext context) => Padding(
    padding: const EdgeInsets.symmetric(horizontal: Sp.l),
    child: PpTextField(
      value: desk.term,
      hint: tr('Search…'),
      height: 40,
      style: PpTheme.of(context).type.titleSmall,
      onChanged: desk.search,
      onSubmitted: desk.search,
      suffix: desk.term.isEmpty
          ? const SizedBox(width: 32, child: Center(child: PpIcon('search')))
          : PpIconButton(
              icon: 'delete-text',
              label: tr('Clear search'),
              onTap: () => desk.search(''),
            ),
    ),
  );
}

// --- Account -----------------------------------------------------------------

/// Opens a menu above [box].
Future<void> _showAbove(
  BuildContext anchor,
  RenderBox box,
  List<MenuEntry> entries,
) {
  final gaps = entries.where((entry) => entry.gap).length;
  final height = 32.0 * entries.length + Sp.m * gaps;
  return showPpMenu(
    anchor,
    box.localToGlobal(Offset(0, Sp.xs - height)),
    entries,
  );
}

/// The account with its menu, beside it the notifications.
class _Account extends StatelessWidget {
  const _Account({required this.desk, required this.menus});

  final DashboardDesk desk;
  final DashboardMenus menus;

  void _openNews(BuildContext anchor) {
    final box = anchor.findRenderObject()! as RenderBox;
    // As wide as the sidebar, right above the account.
    final bottom = box.localToGlobal(Offset.zero).dy - Sp.m - Sp.xs;
    unawaited(
      showPpPopover<void>(
        anchor,
        builder: (context) => _News(
          desk: desk,
          bottom: bottom,
          onOpen: menus.actions.openThread,
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final PpTheme(:colors, :type) = PpTheme.of(context);
    return Row(
      children: [
        Expanded(
          child: Semantics(
            button: true,
            label: tr('Account'),
            child: Builder(
              builder: (anchor) => Hover(
                builder: (context, hovered) => GestureDetector(
                  behavior: HitTestBehavior.opaque,
                  onTap: () {
                    final box = anchor.findRenderObject()! as RenderBox;
                    unawaited(_showAbove(anchor, box, menus.forAccount()));
                  },
                  child: Row(
                    spacing: Sp.s,
                    children: [
                      DashPhoto(
                        desk: desk,
                        name: desk.account,
                        photoId: desk.profile?.photoId,
                        size: 40,
                      ),
                      Expanded(
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.stretch,
                          children: [
                            Text(
                              desk.account,
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: type.titleSmall,
                            ),
                            Text(
                              desk.client?.server.host ?? '',
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: type.bodySmallMuted,
                            ),
                          ],
                        ),
                      ),
                    ],
                  ),
                ),
              ),
            ),
          ),
        ),
        Builder(
          builder: (anchor) => Stack(
            children: [
              PpIconButton(
                icon: 'comments',
                label: tr('View notifications'),
                onTap: () => _openNews(anchor),
              ),
              if (desk.news.isNotEmpty)
                Positioned(
                  top: 6,
                  right: 6,
                  child: IgnorePointer(
                    child: Container(
                      width: 8,
                      height: 8,
                      decoration: BoxDecoration(
                        shape: BoxShape.circle,
                        color: colors.foregroundError,
                        border: Border.all(
                          color: colors.backgroundTertiary,
                          width: 2,
                          strokeAlign: BorderSide.strokeAlignOutside,
                        ),
                      ),
                    ),
                  ),
                ),
            ],
          ),
        ),
      ],
    );
  }
}

/// Threads of the team that have something new, `comments.cljs` of the
/// dashboard.
class _News extends StatelessWidget {
  const _News({
    required this.desk,
    required this.bottom,
    required this.onOpen,
  });

  final DashboardDesk desk;

  /// Where it ends on the screen.
  final double bottom;
  final ValueChanged<CommentThread> onOpen;

  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: desk,
    builder: (context, _) {
      final PpTheme(:colors, :type) = PpTheme.of(context);
      final screen = MediaQuery.sizeOf(context);
      final threads = desk.news;
      return Stack(
        children: [
          Positioned(
            left: 0,
            bottom: screen.height - bottom,
            width: kPanelWidth,
            height: (screen.height * 0.4).clamp(200, 480),
            child: DecoratedBox(
              decoration: BoxDecoration(
                color: colors.backgroundTertiary,
                borderRadius: BorderRadius.circular(8),
                boxShadow: [
                  BoxShadow(color: colors.shadowDark, blurRadius: 12),
                ],
              ),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  Container(
                    height: 40,
                    padding: const EdgeInsets.symmetric(horizontal: Sp.m),
                    child: Row(
                      spacing: Sp.xs,
                      children: [
                        Expanded(child: PpHeadline(tr('Notifications'))),
                        if (threads.isNotEmpty)
                          PpIconButton(
                            icon: 'tick',
                            label: tr('Mark all as read'),
                            onTap: () => unawaited(desk.readAll()),
                          ),
                        PpIconButton(
                          icon: 'close',
                          label: tr('Close'),
                          onTap: () => Navigator.of(context).pop(),
                        ),
                      ],
                    ),
                  ),
                  Expanded(
                    child: threads.isEmpty
                        ? Padding(
                            padding: const EdgeInsets.all(Sp.xxl),
                            child: Column(
                              spacing: Sp.xxl,
                              children: [
                                const PpIcon.sized('comments', 32),
                                Text(
                                  tr(
                                    "You're all caught up! New comment "
                                    'notifications will appear here.',
                                  ),
                                  textAlign: TextAlign.center,
                                  style: type.bodySmallMuted,
                                ),
                              ],
                            ),
                          )
                        : ListView(
                            padding: EdgeInsets.zero,
                            children: [
                              for (final thread in threads)
                                _thread(context, thread),
                            ],
                          ),
                  ),
                ],
              ),
            ),
          ),
        ],
      );
    },
  );

  Widget _thread(BuildContext context, CommentThread thread) {
    final PpTheme(:colors, :type) = PpTheme.of(context);
    return Semantics(
      button: true,
      child: Hover(
        builder: (context, hovered) => GestureDetector(
          behavior: HitTestBehavior.opaque,
          onTap: () {
            Navigator.of(context).pop();
            onOpen(thread);
          },
          child: Container(
            padding: const EdgeInsets.all(Sp.l),
            decoration: BoxDecoration(
              color: hovered ? colors.backgroundQuaternary : null,
              border: Border(
                bottom: BorderSide(color: colors.backgroundQuaternary),
              ),
            ),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              spacing: Sp.s,
              children: [
                Row(
                  spacing: Sp.xs,
                  children: [
                    const PpIcon('comments'),
                    Expanded(
                      child: Text(
                        '#${thread.number} ${thread.fileName}, '
                        '${thread.pageName}',
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: type.bodySmallMuted,
                      ),
                    ),
                  ],
                ),
                ThreadSummary(photos: _Photos(desk), thread: thread),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

class _Photos implements PersonPhotos {
  const _Photos(this.desk);

  final DashboardDesk desk;

  @override
  Future<Uint8List?> photoOf(CommentPerson person) =>
      switch (person.photoId) {
        final id? => desk.photoOf(id),
        null => Future.value(),
      };
}

// --- Entries -----------------------------------------------------------------

class _NavItem extends StatelessWidget {
  const _NavItem({
    required this.label,
    required this.isActive,
    required this.onTap,
    this.icon,
    this.isOver = false,
    this.onMenu,
  });

  final String label;
  final String? icon;
  final bool isActive;

  /// A dragged file is hovering above it.
  final bool isOver;
  final VoidCallback onTap;
  final ValueChanged<Offset>? onMenu;

  @override
  Widget build(BuildContext context) {
    final PpTheme(:colors, :type) = PpTheme.of(context);
    return Semantics(
      button: true,
      selected: isActive,
      child: Hover(
        builder: (context, hovered) => GestureDetector(
          behavior: HitTestBehavior.opaque,
          onTap: onTap,
          onSecondaryTapUp: onMenu == null
              ? null
              : (details) => onMenu!(details.globalPosition),
          child: Container(
            padding: const EdgeInsets.fromLTRB(Sp.xxl, Sp.s, Sp.s, Sp.s),
            color: isActive || isOver
                ? colors.backgroundQuaternary
                : hovered
                ? colors.backgroundSecondary
                : null,
            child: Row(
              spacing: Sp.s,
              children: [
                if (icon case final icon?)
                  PpIcon.small(
                    icon,
                    color: hovered ? colors.accentPrimary : null,
                  ),
                Expanded(
                  child: Text(
                    label,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: type.titleSmall.copyWith(
                      height: 1.5,
                      color: isActive || hovered || isOver
                          ? colors.accentPrimary
                          : null,
                    ),
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}
