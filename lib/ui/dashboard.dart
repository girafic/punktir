import 'dart:async';

import 'package:flutter/widgets.dart';

import '../l10n/l10n.dart';
import '../online/dashboard.dart';
import '../online/dashboard_desk.dart';
import '../platform/font_store.dart';
import '../platform/links.dart';
import '../platform/offline_files.dart';
import '../platform/settings.dart';
import 'controls.dart';
import 'dashboard_account.dart';
import 'dashboard_files.dart';
import 'dashboard_fonts.dart';
import 'dashboard_menus.dart';
import 'dashboard_sidebar.dart';
import 'dashboard_team.dart';
import 'dialogs.dart';
import 'loader.dart';
import 'team_dialogs.dart';
import 'theme.dart';

/// What is visible as long as no file is open: projects and files from the
/// server as in Penpot's dashboard, and the files on the device.
class Dashboard extends StatefulWidget {
  const Dashboard({
    super.key,
    required this.desk,
    required this.settings,
    this.fonts,
    required this.actions,
    required this.device,
    required this.kept,
    this.offline,
  });

  final DashboardDesk desk;
  final AppSettings settings;
  final FontStore? fonts;
  final DashboardActions actions;

  /// The page “On this device”.
  final WidgetBuilder device;

  /// What there is without the server.
  final WidgetBuilder kept;
  final OfflineFiles? offline;

  @override
  State<Dashboard> createState() => _DashboardState();
}

class _DashboardState extends State<Dashboard> {
  /// In narrow windows the sidebar lies above the page.
  bool _showMenu = false;

  DashboardDesk get _desk => widget.desk;
  late DashboardMenus _menus = DashboardMenus(_desk, widget.actions);

  DashSection? _last;

  @override
  void didUpdateWidget(Dashboard old) {
    super.didUpdateWidget(old);
    _menus = DashboardMenus(_desk, widget.actions);
  }

  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: Listenable.merge([_desk, widget.settings]),
    builder: (context, _) => LayoutBuilder(
      builder: (context, constraints) {
        final isNarrow = constraints.maxWidth < 700;
        if (_last != _desk.section) _showMenu = false;
        _last = _desk.section;
        final sidebar = SizedBox(
          width: kPanelWidth,
          child: DashSidebar(desk: _desk, menus: _menus),
        );
        final page = _page(context, isNarrow: isNarrow);
        if (!isNarrow) {
          return Row(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              sidebar,
              Expanded(child: page),
            ],
          );
        }
        return Stack(
          fit: StackFit.expand,
          children: [
            page,
            if (_showMenu) ...[
              GestureDetector(
                onTap: () => setState(() => _showMenu = false),
                child: const ColoredBox(color: Color(0x99000000)),
              ),
              Align(alignment: Alignment.centerLeft, child: sidebar),
            ],
          ],
        );
      },
    ),
  );

  Widget _page(BuildContext context, {required bool isNarrow}) {
    final project = _desk.project;
    final (title, actions) = switch (_desk.section) {
      DashSection.device => (tr('On this device'), const <Widget>[]),
      DashSection.projects || DashSection.deleted => (
        _desk.section == DashSection.projects &&
                (_desk.team?.isDefault ?? false)
            ? tr('Personal Projects')
            : tr('Projects'),
        [
          _layoutChoice(),
          if (_desk.canEdit && _desk.section == DashSection.projects)
            PpButton(label: tr('+ New project'), onTap: _desk.createProject),
        ],
      ),
      DashSection.project => (
        project?.title ?? '',
        [
          _layoutChoice(),
          if (_desk.canEdit && project != null)
            PpButton(
              label: tr('+ New File'),
              onTap: () => widget.actions.create(project),
            ),
          if (project != null && !project.isDefault)
            _PinButton(desk: _desk, project: project),
          if (_desk.canEdit && project != null)
            DashMenuButton(
              label: tr('Project options'),
              menu: () => _menus.forProject(context, project),
            ),
        ],
      ),
      DashSection.fonts => (tr('Fonts'), const <Widget>[]),
      DashSection.libraries => (trIn('shared', 'Libraries'), const <Widget>[]),
      DashSection.search => (tr('Search results'), const <Widget>[]),
      DashSection.members => (tr('Members'), _teamActions(context)),
      DashSection.invitations => (tr('Invitations'), _teamActions(context)),
      DashSection.webhooks => (tr('Webhooks'), const <Widget>[]),
      DashSection.settings => (tr('Settings'), const <Widget>[]),
      DashSection.options when !_desk.isConnected => (
        tr('Settings'),
        const <Widget>[],
      ),
      DashSection.profile ||
      DashSection.password ||
      DashSection.notifications ||
      DashSection.options ||
      DashSection.accessKeys => (tr('Your account'), const <Widget>[]),
    };
    final tabs = _desk.section.isAboutTeam ? _teamTabs() : null;
    final colors = PpTheme.of(context).colors;
    return ColoredBox(
      color: colors.backgroundPrimary,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Container(
            constraints: const BoxConstraints(minHeight: 64),
            padding: const EdgeInsets.symmetric(
              horizontal: Sp.l,
              vertical: Sp.s,
            ),
            child: Row(
              spacing: Sp.m,
              children: [
                if (isNarrow)
                  PpIconButton(
                    icon: 'menu',
                    label: tr('Expand sidebar'),
                    onTap: () => setState(() => _showMenu = true),
                  ),
                Expanded(child: _title(context, title, project)),
                if (tabs != null && !isNarrow) ...[
                  tabs,
                  Expanded(
                    child: Align(
                      alignment: Alignment.centerRight,
                      child: actions.firstOrNull,
                    ),
                  ),
                ] else
                  ...actions,
              ],
            ),
          ),
          if (tabs != null && isNarrow)
            SingleChildScrollView(
              scrollDirection: Axis.horizontal,
              child: tabs,
            ),
          Container(height: 1, color: colors.backgroundQuaternary),
          Expanded(
            child: GestureDetector(
              behavior: HitTestBehavior.translucent,
              onTap: _desk.clearSelection,
              child: _desk.section == DashSection.device
                  ? widget.device(context)
                  : _content(context),
            ),
          ),
        ],
      ),
    );
  }

  /// Tabs of the pages about the team.
  Widget _teamTabs() => Row(
    mainAxisSize: MainAxisSize.min,
    children: [
      for (final (section, label) in [
        (DashSection.members, tr('Members')),
        if (_desk.team?.isAdmin ?? false)
          (DashSection.invitations, tr('Invitations')),
        (DashSection.webhooks, tr('Webhooks')),
        (DashSection.settings, tr('Settings')),
      ])
        _HeaderTab(
          label: label,
          isActive: _desk.section == section,
          onTap: () => _desk.go(section),
        ),
    ],
  );

  /// Without open invitations, the button is on the page about them.
  List<Widget> _teamActions(BuildContext context) => [
    if ((_desk.team?.isAdmin ?? false) &&
        (_desk.invitations?.isNotEmpty ?? false))
      PpButton(label: tr('Invite people'), onTap: () => _menus.invite(context)),
  ];

  Widget _title(BuildContext context, String title, DashProject? project) {
    final type = PpTheme.of(context).type;
    final isEditable = project != null && !project.isDefault && _desk.canEdit;
    if (isEditable && _desk.editing == project.id) {
      return DashNameField(desk: _desk, project: project);
    }
    return GestureDetector(
      onDoubleTap: isEditable ? () => _desk.editing = project.id : null,
      child: Text(
        title,
        maxLines: 1,
        overflow: TextOverflow.ellipsis,
        style: type.bodyLarge.copyWith(fontSize: 24, height: 1.2),
      ),
    );
  }

  Widget _layoutChoice() => PpIconChoice(
    options: [
      ('list', 'view-as-list', tr('List view')),
      ('grid', 'view-as-icons', tr('Grid view')),
    ],
    value: widget.settings.listsFiles ? 'list' : 'grid',
    onChanged: (value) => widget.settings.listsFiles = value == 'list',
  );

  Widget _content(BuildContext context) {
    final type = PpTheme.of(context).type;
    final problem = _desk.problem;
    // The settings apply to the app and need no server.
    if (problem != null && _desk.section != DashSection.options) {
      return Center(
        child: SingleChildScrollView(
          padding: const EdgeInsets.all(Sp.l),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            spacing: Sp.l,
            children: [
              Text(
                problem,
                textAlign: TextAlign.center,
                style: type.titleSmall,
              ),
              PpButton(label: tr('Try again'), onTap: _desk.refresh),
              if (_desk.isUnreachable) widget.kept(context),
            ],
          ),
        ),
      );
    }
    return LayoutBuilder(
      builder: (context, constraints) {
        // The same margin stays on the right and left as in Penpot.
        final width = constraints.maxWidth - 2 * Sp.xs;
        return switch (_desk.section) {
          DashSection.device => const SizedBox.shrink(),
          DashSection.fonts => DashFonts(desk: _desk, menus: _menus),
          DashSection.projects => _projects(context, TileFit.of(width)),
          DashSection.deleted => _trash(context, TileFit.of(width)),
          DashSection.project => _files(
            context,
            _desk.project == null ? null : _desk.filesIn(_desk.project!.id),
            TileFit.of(width),
            empty: () => _emptyProject(context, TileFit.of(width)),
          ),
          DashSection.libraries => _files(
            context,
            _desk.libraries,
            TileFit.of(width, item: 350),
            isLibrary: true,
            empty: () => _noLibraries(context),
          ),
          DashSection.search => switch (_desk.term.trim()) {
            '' => _Placeholder.search(tr('Type to search results')),
            final term when _desk.found == null => _Placeholder.search(
              tr('Searching for “{0}“…', [term]),
            ),
            final term => _files(
              context,
              _desk.found,
              TileFit.of(width),
              isFound: true,
              empty: () =>
                  _Placeholder.search(tr('No matches found for “{0}“', [term])),
            ),
          },
          DashSection.members ||
          DashSection.invitations ||
          DashSection.webhooks ||
          DashSection.settings => DashTeamPage(desk: _desk, menus: _menus),
          DashSection.profile ||
          DashSection.password ||
          DashSection.notifications ||
          DashSection.options ||
          DashSection.accessKeys => DashAccountPage(
            desk: _desk,
            settings: widget.settings,
            fonts: widget.fonts,
            offline: widget.offline,
            menus: _menus,
          ),
        };
      },
    );
  }

  Widget _loading(BuildContext context) => Padding(
    padding: const EdgeInsets.all(32),
    child: Column(
      spacing: 32,
      children: [
        const PpLoader(width: 32),
        Text(
          tr('Loading your files …'),
          textAlign: TextAlign.center,
          style: PpTheme.of(context).type.titleSmall.copyWith(
            color: PpTheme.of(context).colors.foregroundSecondary,
          ),
        ),
      ],
    ),
  );

  Widget _noLibraries(BuildContext context) => Column(
    crossAxisAlignment: CrossAxisAlignment.stretch,
    children: [
      _Placeholder(
        title: tr('No libraries yet.'),
        text: _desk.canEdit
            ? tr(
                'Libraries added to the project will appear here. Try sharing '
                'your files or add from the libraries and templates of Penpot.',
              )
            : tr('Libraries added to the project will appear here.'),
      ),
      if (_desk.canEdit)
        Center(
          child: PpButton(
            label: tr('Libraries & Templates'),
            onTap: () => unawaited(openLink(_templates)),
          ),
        ),
    ],
  );

  static const String _templates =
      'https://penpot.app/penpothub/libraries-templates';

  bool get _isList => widget.settings.listsFiles;

  DashTile _tile(
    DashFile file,
    TileFit fit, {
    bool isLibrary = false,
    bool isFound = false,
  }) => DashTile(
    key: ValueKey(file.id),
    desk: _desk,
    menus: _menus,
    file: file,
    fit: fit,
    isRow: _isList && !isLibrary && !isFound,
    isLibrary: isLibrary,
  );

  /// All [files], row by row.
  Widget _files(
    BuildContext context,
    List<DashFile>? files,
    TileFit fit, {
    required Widget Function() empty,
    bool isLibrary = false,
    bool isFound = false,
  }) {
    if (files == null) return _loading(context);
    if (files.isEmpty) return empty();
    const margin = EdgeInsets.fromLTRB(Sp.xl, 0, Sp.xl, Sp.l);
    if (_isList && !isLibrary && !isFound) {
      return ListView.separated(
        padding: margin,
        itemCount: files.length,
        separatorBuilder: (_, _) => const SizedBox(height: Sp.s),
        itemBuilder: (_, index) => _tile(files[index], fit),
      );
    }
    return ListView.builder(
      padding: margin,
      itemCount: (files.length / fit.perRow).ceil(),
      itemBuilder: (_, index) => Padding(
        padding: const EdgeInsets.symmetric(vertical: Sp.m),
        child: _line([
          for (final file in files.skip(index * fit.perRow).take(fit.perRow))
            _tile(file, fit, isLibrary: isLibrary, isFound: isFound),
        ]),
      ),
    );
  }

  Widget _line(List<Widget> tiles) => Row(
    crossAxisAlignment: CrossAxisAlignment.start,
    spacing: Sp.xxl,
    children: tiles,
  );

  // --- Projects -------------------------------------------------------------

  /// “Recent” and “Deleted”.
  Widget _tabs() => Padding(
    padding: const EdgeInsets.fromLTRB(Sp.l, Sp.s, Sp.l, 0),
    child: Row(
      children: [
        for (final (section, label) in [
          (DashSection.projects, tr('Recent')),
          (DashSection.deleted, tr('Deleted')),
        ])
          _Tab(
            label: label,
            isActive: _desk.section == section,
            onTap: () => _desk.go(section),
          ),
      ],
    ),
  );

  Widget _projects(BuildContext context, TileFit fit) {
    final projects = _desk.visibleProjects;
    if (_desk.projects == null) return _loading(context);
    return ListView.builder(
      padding: const EdgeInsets.only(bottom: Sp.xxl),
      itemCount: projects.length + 1,
      itemBuilder: (context, index) {
        if (index == 0) {
          return Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              if (widget.settings.teamHero &&
                  (_desk.team?.isAdmin ?? false) &&
                  !_desk.team!.isDefault)
                _TeamHero(
                  onMembers: () => _desk.go(DashSection.members),
                  onInvite: () => unawaited(
                    _menus.invite(context, origin: InviteOrigin.hero),
                  ),
                  onClose: () => widget.settings.teamHero = false,
                ),
              // Whoever may not change anything has no trash either.
              if (_desk.canEdit) _tabs(),
            ],
          );
        }
        final project = projects[index - 1];
        final files = _desk.filesIn(project.id);
        final shown = files?.take(fit.perRow).toList();
        // What is dragged there gets a place in front.
        List<Widget> tiles(bool isOver, Widget Function() place) => [
          if (isOver) place(),
          for (final file in shown!.take(fit.perRow - (isOver ? 1 : 0)))
            _tile(file, fit),
        ];
        return _ProjectRow(
          key: ValueKey(project.id),
          desk: _desk,
          menus: _menus,
          project: project,
          hasMore: project.count > fit.perRow,
          builder: (context, isOver) =>
              shown == null || shown.isEmpty && project.count > 0
              ? _loading(context)
              : shown.isEmpty && !isOver
              ? _emptyLine(context, project, fit)
              : _isList
              ? Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  spacing: Sp.s,
                  children: tiles(isOver, () => const _DropPlace(height: 48)),
                )
              : _line(
                  tiles(
                    isOver,
                    () =>
                        _DropPlace(width: fit.width + Sp.m, height: fit.height),
                  ),
                ),
        );
      },
    );
  }

  Widget _emptyProject(BuildContext context, TileFit fit) => Align(
    alignment: Alignment.topLeft,
    child: Padding(
      padding: const EdgeInsets.symmetric(horizontal: Sp.xl, vertical: Sp.m),
      child: _emptyLine(context, _desk.project!, fit),
    ),
  );

  /// Instead of the files. The very first time there is more than a plus.
  Widget _emptyLine(BuildContext context, DashProject project, TileFit fit) {
    if (!_desk.canEdit) {
      return _Placeholder(
        title: project.isDefault ? tr('No drafts yet.') : tr('No files yet.'),
        text: project.isDefault
            ? tr('Once a team member creates a draft, it appears here.')
            : tr(
                'Once a project member creates a file, it will be displayed '
                'here.',
              ),
      );
    }
    final hasOthers =
        _desk.visibleProjects.any((other) => !other.isDefault) ||
        _desk.visibleProjects.any((other) => other.count > 0);
    if (hasOthers) {
      return Align(
        alignment: Alignment.centerLeft,
        child: _NewFileTile(
          fit: fit,
          onTap: () => widget.actions.create(project),
        ),
      );
    }
    return IntrinsicHeight(
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        spacing: Sp.l,
        children: [
          for (final (title, text, action) in [
            (
              tr('Create new file'),
              tr('Start with an empty page'),
              () => widget.actions.create(project),
            ),
            (
              tr('Import a file'),
              tr('A .penpot file from this device'),
              () => widget.actions.import(project),
            ),
            (
              tr('Libraries & Templates'),
              tr('View at Penpot in the browser'),
              () => unawaited(openLink(_templates)),
            ),
          ])
            Expanded(
              child: _StartCard(title: title, text: text, onTap: action),
            ),
        ],
      ),
    );
  }

  // --- Trash ----------------------------------------------------------------

  Widget _trash(BuildContext context, TileFit fit) {
    final type = PpTheme.of(context).type;
    final files = _desk.deleted;
    if (files == null) return _loading(context);
    final projects = [
      for (final project in _desk.projects ?? const <DashProject>[])
        if (files.any((file) => file.projectId == project.id)) project,
    ];
    if (projects.isEmpty) {
      return ListView(
        children: [
          _tabs(),
          _Placeholder(
            title: tr(
              'The trash is empty. Deleted files and projects appear here.',
            ),
          ),
        ],
      );
    }
    return ListView(
      padding: const EdgeInsets.only(bottom: Sp.xxl),
      children: [
        _tabs(),
        Padding(
          padding: const EdgeInsets.fromLTRB(Sp.xxl, Sp.l, Sp.xxl, 0),
          child: Wrap(
            alignment: WrapAlignment.spaceBetween,
            crossAxisAlignment: WrapCrossAlignment.center,
            spacing: Sp.l,
            runSpacing: Sp.m,
            children: [
              ConstrainedBox(
                constraints: const BoxConstraints(maxWidth: 560),
                child: Text(
                  tr(
                    'Deleted files stay in the trash for a while, after that '
                    'they are gone for good. Until then you can restore them '
                    'from their menu.',
                  ),
                  style: type.bodySmallMuted.copyWith(fontSize: 14),
                ),
              ),
              if (_desk.canEdit)
                Row(
                  mainAxisSize: MainAxisSize.min,
                  spacing: Sp.s,
                  children: [
                    PpButton(
                      label: tr('Restore All'),
                      onTap: () => _menus.restoreAll(context, files),
                    ),
                    PpButton(
                      label: tr('Clear trash'),
                      danger: true,
                      onTap: () => _menus.purge(context, files, isAll: true),
                    ),
                  ],
                ),
            ],
          ),
        ),
        for (final project in projects)
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: Sp.xl),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Container(
                  height: kControlHeight,
                  margin: const EdgeInsets.fromLTRB(Sp.xs, Sp.l, 0, Sp.s),
                  child: Row(
                    spacing: Sp.m,
                    children: [
                      Flexible(
                        child: Text(
                          project.title,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: type.bodyLarge,
                        ),
                      ),
                      // Only a deleted project can come back as a whole.
                      if (project.isDeleted && _desk.canEdit)
                        DashMenuButton(
                          label: tr('Options for “{0}”', [project.title]),
                          menu: () => _menus.forDeleted(context, project),
                        ),
                    ],
                  ),
                ),
                Wrap(
                  spacing: Sp.xxl,
                  runSpacing: _isList ? Sp.s : Sp.xxl,
                  children: [
                    for (final file in files)
                      if (file.projectId == project.id) _tile(file, fit),
                  ],
                ),
              ],
            ),
          ),
      ],
    );
  }
}

/// Header of a project with its latest files below. Accepts files that someone
/// drags onto it.
class _ProjectRow extends StatelessWidget {
  const _ProjectRow({
    super.key,
    required this.desk,
    required this.menus,
    required this.project,
    required this.hasMore,
    required this.builder,
  });

  final DashboardDesk desk;
  final DashboardMenus menus;
  final DashProject project;

  /// Not all files fit into the row.
  final bool hasMore;
  final Widget Function(BuildContext context, bool isOver) builder;

  void _open() => menus.openProject(project);

  @override
  Widget build(BuildContext context) {
    final PpTheme(:colors, :type) = PpTheme.of(context);
    final muted = type.bodySmallMuted.copyWith(fontSize: 14);
    final time = project.modified;
    final info = [
      DashboardMenus.filesOf(project.count),
      if (time != null) L10n.ago(time),
    ].join(', ');
    return DashDropZone(
      desk: desk,
      project: project,
      builder: (context, isOver) => Hover(
        cursor: MouseCursor.defer,
        builder: (context, hovered) => Container(
          margin: const EdgeInsets.only(top: Sp.l, bottom: Sp.s),
          padding: const EdgeInsets.symmetric(horizontal: Sp.xl),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              SizedBox(
                height: 40,
                child: Row(
                  spacing: Sp.m,
                  children: [
                    Expanded(
                      child: Row(
                        spacing: Sp.m,
                        children: [
                          const SizedBox(width: Sp.xs),
                          Flexible(
                            child: desk.editing == project.id
                                ? SizedBox(
                                    width: 320,
                                    child: DashNameField(
                                      desk: desk,
                                      project: project,
                                    ),
                                  )
                                : Hover(
                                    builder: (_, _) => GestureDetector(
                                      onTap: _open,
                                      onSecondaryTapUp: desk.canEdit
                                          ? (details) => unawaited(
                                              showPpMenu(
                                                context,
                                                details.globalPosition,
                                                menus.forProject(
                                                  context,
                                                  project,
                                                ),
                                              ),
                                            )
                                          : null,
                                      child: Text(
                                        project.title,
                                        maxLines: 1,
                                        overflow: TextOverflow.ellipsis,
                                        style: type.bodyLarge,
                                      ),
                                    ),
                                  ),
                          ),
                          Flexible(
                            child: Text(
                              info,
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: muted,
                            ),
                          ),
                          Opacity(
                            opacity:
                                hovered || project.isPinned || isTouchDevice
                                ? 1
                                : 0,
                            child: Row(
                              mainAxisSize: MainAxisSize.min,
                              children: [
                                if (!project.isDefault)
                                  _PinButton(desk: desk, project: project),
                                if (desk.canEdit) ...[
                                  PpIconButton(
                                    icon: 'add',
                                    label: tr('New file in “{0}”', [
                                      project.title,
                                    ]),
                                    onTap: () => menus.actions.create(project),
                                  ),
                                  DashMenuButton(
                                    label: tr('Options for “{0}”', [
                                      project.title,
                                    ]),
                                    menu: () =>
                                        menus.forProject(context, project),
                                  ),
                                ],
                              ],
                            ),
                          ),
                        ],
                      ),
                    ),
                    if (hasMore)
                      Hover(
                        builder: (context, hovered) => GestureDetector(
                          behavior: HitTestBehavior.opaque,
                          onTap: _open,
                          child: Row(
                            mainAxisSize: MainAxisSize.min,
                            spacing: Sp.s,
                            children: [
                              Text(
                                tr('Show all files'),
                                style: hovered
                                    ? muted.copyWith(
                                        color: colors.accentPrimary,
                                      )
                                    : muted,
                              ),
                              PpIcon(
                                'arrow-right',
                                color: hovered ? colors.accentPrimary : null,
                              ),
                            ],
                          ),
                        ),
                      ),
                  ],
                ),
              ),
              const SizedBox(height: Sp.m),
              builder(context, isOver),
            ],
          ),
        ),
      ),
    );
  }
}

class _PinButton extends StatelessWidget {
  const _PinButton({required this.desk, required this.project});

  final DashboardDesk desk;
  final DashProject project;

  @override
  Widget build(BuildContext context) => PpIconButton(
    icon: 'pin',
    label: project.isPinned
        ? tr('Unpin “{0}”', [project.title])
        : tr('Pin “{0}”', [project.title]),
    active: project.isPinned,
    onTap: () => desk.pin(project),
  );
}

class _Tab extends StatelessWidget {
  const _Tab({
    required this.label,
    required this.isActive,
    required this.onTap,
  });

  final String label;
  final bool isActive;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final PpTheme(:colors, :type) = PpTheme.of(context);
    return Hover(
      builder: (context, hovered) => GestureDetector(
        behavior: HitTestBehavior.opaque,
        onTap: onTap,
        child: Container(
          padding: const EdgeInsets.all(Sp.s),
          decoration: BoxDecoration(
            border: Border(
              bottom: BorderSide(
                color: isActive
                    ? colors.foregroundPrimary
                    : const Color(0x00000000),
              ),
            ),
          ),
          child: Text(
            label,
            style: type.titleSmall.copyWith(
              color: isActive || hovered ? null : colors.foregroundSecondary,
            ),
          ),
        ),
      ),
    );
  }
}

/// Tab in the middle of the header, `dashboard-header-link` in Penpot.
class _HeaderTab extends StatelessWidget {
  const _HeaderTab({
    required this.label,
    required this.isActive,
    required this.onTap,
  });

  final String label;
  final bool isActive;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final PpTheme(:colors, :type) = PpTheme.of(context);
    return Semantics(
      selected: isActive,
      child: Hover(
        builder: (context, hovered) => GestureDetector(
          behavior: HitTestBehavior.opaque,
          onTap: onTap,
          child: Container(
            height: 40,
            alignment: Alignment.center,
            padding: const EdgeInsets.symmetric(horizontal: Sp.xxl),
            child: Text(
              label,
              maxLines: 1,
              style: type.bodyLarge.copyWith(
                color: isActive || hovered ? null : colors.foregroundSecondary,
              ),
            ),
          ),
        ),
      ),
    );
  }
}

/// Is there where there is nothing to show.
class _Placeholder extends StatelessWidget {
  const _Placeholder({required this.title, this.text}) : isSearch = false;

  const _Placeholder.search(this.title) : text = null, isSearch = true;

  final String title;
  final String? text;

  /// With a magnifying glass above it.
  final bool isSearch;

  @override
  Widget build(BuildContext context) {
    final type = PpTheme.of(context).type;
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 32, vertical: 48),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        spacing: isSearch ? Sp.m : Sp.s,
        children: [
          if (isSearch) const PpIcon.sized('search', 32),
          Text(
            title,
            textAlign: TextAlign.center,
            style: isSearch
                ? type.bodyLarge.copyWith(
                    color: PpTheme.of(context).colors.foregroundSecondary,
                  )
                : type.bodyLarge,
          ),
          if (text case final text?)
            Text(
              text,
              textAlign: TextAlign.center,
              style: type.bodySmallMuted.copyWith(fontSize: 14),
            ),
        ],
      ),
    );
  }
}

/// Suggests inviting people as long as nobody closes it, `team-hero*`.
class _TeamHero extends StatelessWidget {
  const _TeamHero({
    required this.onMembers,
    required this.onInvite,
    required this.onClose,
  });

  final VoidCallback onMembers;
  final VoidCallback onInvite;
  final VoidCallback onClose;

  @override
  Widget build(BuildContext context) {
    final PpTheme(:colors, :type) = PpTheme.of(context);
    return Container(
      margin: const EdgeInsets.all(Sp.l),
      padding: const EdgeInsets.all(Sp.s),
      decoration: BoxDecoration(
        color: colors.backgroundTertiary,
        borderRadius: BorderRadius.circular(8),
      ),
      child: Stack(
        children: [
          Padding(
            padding: const EdgeInsets.all(Sp.xl),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  tr('Team up!'),
                  style: type.bodyLarge.copyWith(fontSize: 24),
                ),
                const SizedBox(height: Sp.s),
                Text(
                  tr(
                    'Penpot is meant for teams. Invite members to work '
                    'together on projects and files',
                  ),
                  style: type.bodyLarge.copyWith(
                    color: colors.foregroundSecondary,
                  ),
                ),
                Hover(
                  builder: (_, _) => GestureDetector(
                    onTap: onMembers,
                    child: Text(
                      tr('Team management'),
                      style: type.bodyLarge.copyWith(
                        color: colors.accentPrimary,
                      ),
                    ),
                  ),
                ),
                const SizedBox(height: Sp.s),
                PpButton(
                  label: tr('Invite members'),
                  primary: true,
                  onTap: onInvite,
                ),
              ],
            ),
          ),
          Positioned(
            top: Sp.m,
            right: Sp.m,
            child: PpIconButton(
              icon: 'close',
              label: tr('Close'),
              onTap: onClose,
            ),
          ),
        ],
      ),
    );
  }
}

/// Where a dragged file will be.
class _DropPlace extends StatelessWidget {
  const _DropPlace({required this.height, this.width});

  final double? width;
  final double height;

  @override
  Widget build(BuildContext context) => Container(
    width: width,
    height: height,
    margin: width == null ? null : const EdgeInsets.only(top: 6),
    decoration: BoxDecoration(
      borderRadius: BorderRadius.circular(4),
      border: Border.all(
        color: PpTheme.of(context).colors.accentPrimary,
        width: 4,
      ),
    ),
  );
}

class _NewFileTile extends StatelessWidget {
  const _NewFileTile({required this.fit, required this.onTap});

  final TileFit fit;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final PpTheme(:colors, :type) = PpTheme.of(context);
    return Semantics(
      button: true,
      label: tr('Create new file'),
      child: Hover(
        builder: (context, hovered) => GestureDetector(
          onTap: onTap,
          child: Container(
            width: fit.width,
            height: fit.height,
            margin: const EdgeInsets.all(Sp.s),
            decoration: BoxDecoration(
              color: hovered
                  ? colors.backgroundQuaternary
                  : colors.backgroundTertiary,
              borderRadius: BorderRadius.circular(8),
              border: Border.all(
                color: hovered
                    ? colors.accentTertiary
                    : const Color(0x00000000),
                width: 2,
              ),
            ),
            child: Center(
              child: hovered
                  ? Text(
                      tr('Create new file'),
                      style: type.titleSmall.copyWith(
                        color: colors.accentPrimary,
                      ),
                    )
                  : const PpIcon('add'),
            ),
          ),
        ),
      ),
    );
  }
}

class _StartCard extends StatelessWidget {
  const _StartCard({
    required this.title,
    required this.text,
    required this.onTap,
  });

  final String title;
  final String text;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final PpTheme(:colors, :type) = PpTheme.of(context);
    return Hover(
      builder: (context, hovered) => GestureDetector(
        onTap: onTap,
        child: Container(
          padding: const EdgeInsets.all(Sp.m),
          decoration: BoxDecoration(
            color: hovered ? colors.accentPrimary : colors.backgroundTertiary,
            borderRadius: BorderRadius.circular(8),
            border: Border.all(color: colors.backgroundQuaternary, width: 2),
          ),
          child: Column(
            mainAxisAlignment: MainAxisAlignment.center,
            spacing: Sp.xs,
            children: [
              Text(
                title,
                textAlign: TextAlign.center,
                style: type.bodySmall.copyWith(
                  color: hovered ? colors.backgroundSecondary : null,
                ),
              ),
              Text(
                text,
                textAlign: TextAlign.center,
                style: type.bodySmallMuted.copyWith(
                  color: hovered ? colors.backgroundSecondary : null,
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}
