import 'dart:async';

import 'package:flutter/foundation.dart';

import '../format/json_utils.dart';
import '../format/penpot_package.dart' show PenpotFormatException;
import '../l10n/l10n.dart';
import 'account.dart';
import 'accounts.dart';
import 'comments.dart';
import 'connection.dart';
import 'dashboard.dart';
import 'imports.dart';
import 'penpot_client.dart';
import 'team_fonts.dart';
import 'teams.dart';
import 'thumbnails.dart';
import 'webhooks.dart';

/// Pages of the dashboard.
enum DashSection {
  /// Files on this device. Penpot does not have these.
  device,
  projects,
  project,
  fonts,
  libraries,
  search,
  deleted,
  members,
  invitations,
  webhooks,
  settings,
  profile,
  password,
  notifications,
  options,
  accessKeys;

  /// Pages about the team, with tabs for each other.
  bool get isAboutTeam => switch (this) {
    members || invitations || webhooks || settings => true,
    _ => false,
  };

  /// Pages about the own account. There is a different menu on the left there.
  bool get isAboutAccount => switch (this) {
    profile || password || notifications || options || accessKeys => true,
    _ => false,
  };
}

/// Projects and files on the server, after Penpot's `data/dashboard.cljs`.
class DashboardDesk extends ChangeNotifier {
  DashboardDesk(
    this._online, {
    required this.onNotice,
    this.draw,
    this.onFonts,
  }) {
    _online.addListener(_onConnection);
    _onConnection();
  }

  final PenpotConnection _online;
  final ValueChanged<String> onNotice;

  /// Draws a thumbnail if the server has none.
  final Future<Uint8List?> Function(ThumbnailSource source)? draw;

  /// Gets the fonts of the team as soon as they are known.
  final Future<void> Function(List<TeamFont> fonts)? onFonts;

  PenpotClient? get client => _online.client;
  String get account => _online.account;
  bool get isConnected => client != null;

  /// Everyone who is logged in, in a fixed order.
  List<PenpotAccount> get accounts => [..._online.accounts.all]
    ..sort(
      (a, b) => labelOf(a).toLowerCase().compareTo(labelOf(b).toLowerCase()),
    );

  String labelOf(PenpotAccount account) => _online.accounts.labelOf(account);

  bool isCurrent(PenpotAccount account) => identical(account, _online.current);

  PenpotClient? _known;

  void _onConnection() {
    if (identical(client, _known)) return;
    _known = client;
    _teams = const [];
    _team = null;
    _projects = null;
    _files = {};
    _libraries = _deleted = _found = null;
    _everywhere = null;
    _forgetFonts();
    _forgetPeople();
    _me = '';
    _news = const [];
    _newsTeam = null;
    _profile = null;
    _accessKeys = null;
    _uploads.clear();
    _thumbnails.clear();
    _clearSelection();
    if (client == null) {
      _section = DashSection.device;
      notifyListeners();
    } else {
      go(DashSection.projects);
    }
  }

  /// [restore] waits this long before trying again.
  static const Duration retryDelay = Duration(seconds: 15);
  Timer? _retryTimer;

  /// Logs in with remembered data, if there is any. Without a network it keeps
  /// trying until it works or someone logs in by hand.
  Future<void> restore() =>
      _starting ??= _restore().whenComplete(() => _starting = null);
  Future<void>? _starting;

  Future<void> _restore() async {
    _retryTimer?.cancel();
    if (_isStarting || _isDisposed || isConnected) return;
    _isStarting = true;
    notifyListeners();
    try {
      await _online.restore();
      _problem = null;
      _isUnreachable = false;
    } on ServerUnreachable catch (error) {
      _problem = error.message;
      _isUnreachable = true;
      if (!_isDisposed) _retryTimer = Timer(retryDelay, restore);
    } on PenpotServerException catch (error) {
      _problem = error.message;
      _isUnreachable = false;
    } on Object catch (error) {
      _problem = tr('This did not work: {0}', [error]);
      _isUnreachable = false;
    }
    _isStarting = false;
    notifyListeners();
  }

  Future<void> logOut() => _online.disconnect();

  /// Whether a remembered login is being checked.
  bool get isStarting => _isStarting;
  bool _isStarting = false;

  /// Why nothing could be loaded.
  String? get problem => _problem;
  String? _problem;

  /// Whether that is because the server does not answer.
  bool get isUnreachable => _isUnreachable;
  bool _isUnreachable = false;

  bool _isDisposed = false;

  @override
  void dispose() {
    _isDisposed = true;
    _searchTimer?.cancel();
    _retryTimer?.cancel();
    _online.removeListener(_onConnection);
    super.dispose();
  }

  @override
  void notifyListeners() {
    if (!_isDisposed) super.notifyListeners();
  }

  // --- Current place --------------------------------------------------------

  DashSection get section => _section;
  DashSection _section = DashSection.device;

  List<DashTeam> get teams => _teams;
  List<DashTeam> _teams = const [];

  DashTeam? get team => _team;
  DashTeam? _team;

  bool get canEdit => _team?.canEdit ?? false;

  /// The open project.
  DashProject? get project => _section == DashSection.project
      ? _projects?.where((project) => project.id == _projectId).firstOrNull
      : null;
  String? _projectId;

  bool get isInDrafts => project?.isDefault ?? false;

  String get term => _term;
  String _term = '';

  void go(DashSection section, {String? projectId}) {
    _section = section;
    _projectId = projectId ?? _projectId;
    _clearSelection();
    if (section != DashSection.search) _term = '';
    notifyListeners();
    unawaited(refresh());
  }

  /// Team that is wanted as soon as the teams are there.
  String? _wantedTeam;

  /// Begins in the team [teamId], with a project of it if given.
  void startAt(String teamId, {String? projectId}) {
    _wantedTeam = teamId;
    final team = _teams.where((team) => team.id == teamId).firstOrNull;
    if (team != null && team.id != _team?.id) chooseTeam(team);
    go(
      projectId == null ? DashSection.projects : DashSection.project,
      projectId: projectId,
    );
  }

  void chooseTeam(DashTeam team) {
    if (team.id == _team?.id) return go(DashSection.projects);
    _team = team;
    _projects = null;
    _files = {};
    _libraries = _deleted = _found = null;
    _forgetPeople();
    _news = const [];
    _uploads.clear();
    go(DashSection.projects);
  }

  Timer? _searchTimer;

  /// Searches the team as soon as nothing has been typed for a moment.
  void search(String term) {
    if (term == _term) return;
    _term = term;
    _found = null;
    _section = DashSection.search;
    _clearSelection();
    notifyListeners();
    _searchTimer?.cancel();
    _searchTimer = Timer(
      const Duration(milliseconds: 500),
      () => unawaited(refresh()),
    );
  }

  // --- What is there --------------------------------------------------------

  /// `null` as long as they have not been loaded.
  List<DashProject>? get projects => _projects;
  List<DashProject>? _projects;

  /// Per project the files that are loaded, the latest first.
  Map<String, List<DashFile>> _files = {};
  List<DashFile>? filesIn(String projectId) => _files[projectId];

  List<DashFile>? get libraries => _libraries;
  List<DashFile>? _libraries;

  List<DashFile>? get found => _found;
  List<DashFile>? _found;

  List<DashFile>? get deleted => _deleted;
  List<DashFile>? _deleted;

  /// Projects of all teams that something can be moved to.
  List<DashProject> get everywhere => _everywhere ?? const [];
  List<DashProject>? _everywhere;

  /// If they are missing, the menu just does not offer moving.
  Future<void> _loadEverywhere(PenpotClient client) async {
    try {
      final projects = await client.allProjects();
      if (!identical(client, this.client)) return;
      _everywhere = projects;
      notifyListeners();
    } on PenpotServerException catch (error) {
      debugPrint('Projects of all teams: $error');
    }
  }

  /// Name of a project, as far as it is known.
  String? nameOf(String projectId) => [
    ...?_projects,
    ...everywhere,
  ].where((project) => project.id == projectId).firstOrNull?.title;

  List<DashProject> get visibleProjects => [
    for (final project in _projects ?? const <DashProject>[])
      if (!project.isDeleted) project,
  ]..sort(_byTime);

  List<DashProject> get pinned => [
    for (final project in _projects ?? const <DashProject>[])
      if (project.isPinned && !project.isDefault && !project.isDeleted) project,
  ]..sort((a, b) => a.name.toLowerCase().compareTo(b.name.toLowerCase()));

  static int _byTime(DashProject a, DashProject b) =>
      (b.modified ?? DateTime(0)).compareTo(a.modified ?? DateTime(0));

  static List<DashFile> _newestFirst(Iterable<DashFile> files) => [...files]
    ..sort(
      (a, b) =>
          (b.modified ?? DateTime(0)).compareTo(a.modified ?? DateTime(0)),
    );

  int _turn = 0;

  /// Like [refresh], but asks for the teams again as well.
  Future<void> reload() {
    _teams = const [];
    _everywhere = null;
    return refresh();
  }

  /// Loads what the open page shows.
  Future<void> refresh() async {
    _searchTimer?.cancel();
    final client = this.client;
    if (client == null || _section == DashSection.device && _teams.isNotEmpty) {
      return;
    }
    final turn = ++_turn;
    // Someone can be elsewhere by now.
    bool isCurrent() => turn == _turn && identical(client, this.client);
    try {
      if (_teams.isEmpty) {
        final teams = await client.teams();
        if (!isCurrent()) return;
        _teams = [
          ...teams.where((team) => team.isDefault),
          ...teams.where((team) => !team.isDefault).toList()..sort(
            (a, b) => a.name.toLowerCase().compareTo(b.name.toLowerCase()),
          ),
        ];
        _team =
            _teams
                .where((team) => team.id == (_team?.id ?? _wantedTeam))
                .firstOrNull ??
            _teams.firstOrNull;
      }
      final team = _team;
      if (team == null) return;
      if (_fontsTeam != team.id || _section == DashSection.fonts) {
        _fontsReady = _loadFonts(client, team.id);
      }
      if (_newsTeam != team.id || _section == DashSection.projects) {
        _newsTeam = team.id;
        unawaited(_loadNews(client, team.id));
      }
      if (_profile == null) unawaited(_loadProfile(client));
      final projects = await client.projectsOf(team.id);
      if (!isCurrent()) return;
      _projects = projects;
      switch (_section) {
        case DashSection.device || DashSection.options:
          break;
        case DashSection.projects:
          final files = await client.recentFiles(team.id);
          if (!isCurrent()) return;
          _files = {
            for (final project in projects)
              project.id: _newestFirst(
                files.where((file) => file.projectId == project.id),
              ),
          };
        case DashSection.project:
          final open = project;
          if (open == null) {
            _section = DashSection.projects;
            unawaited(refresh());
            return;
          }
          final files = await client.filesOf(open.id, teamId: team.id);
          if (!isCurrent()) return;
          _files = {..._files, open.id: _newestFirst(files)};
        case DashSection.fonts:
          await _fontsReady;
          if (!isCurrent()) return;
          if (_fontsProblem case final problem?) throw problem;
        case DashSection.libraries:
          final files = await client.librariesIn(team.id);
          if (!isCurrent()) return;
          _libraries = _newestFirst(files);
          _samples = null;
        case DashSection.search:
          if (_term.trim().isEmpty) break;
          final files = await client.searchFiles(team.id, _term.trim());
          if (!isCurrent()) return;
          _found = files;
        case DashSection.deleted:
          final files = await client.deletedFiles(team.id);
          if (!isCurrent()) return;
          final now = DateTime.now();
          // If only the project is deleted, the deadline is not on the file.
          final ends = {
            for (final project in projects) project.id: project.deletedFrom,
          };
          _deleted = [
            for (final file in files)
              if (file.deletedFrom?.isAfter(now) ?? true)
                file.deletedFrom == null
                    ? file.copyWith(deletedFrom: ends[file.projectId])
                    : file,
          ];
        case DashSection.members:
          await _loadPeople(client, team, isCurrent);
          // Whether there are any decides about the button for inviting.
          await _loadInvitations(client, team, isCurrent);
        case DashSection.invitations:
          await _loadInvitations(client, team, isCurrent);
        case DashSection.webhooks:
          final webhooks = await client.webhooksOf(team.id);
          if (!isCurrent()) return;
          _webhooks = webhooks;
        case DashSection.settings:
          final stats = await client.teamStats(team.id);
          if (!isCurrent()) return;
          _stats = stats;
          await _loadPeople(client, team, isCurrent);
        case DashSection.profile ||
            DashSection.password ||
            DashSection.notifications:
          final profile = await client.profile();
          if (!isCurrent()) return;
          _profile = profile;
        case DashSection.accessKeys:
          final keys = await client.accessKeys();
          if (!isCurrent()) return;
          _accessKeys = keys;
      }
      if (!isCurrent()) return;
      _problem = null;
      _isUnreachable = false;
      if (_everywhere == null) unawaited(_loadEverywhere(client));
    } on PenpotServerException catch (error) {
      if (!isCurrent()) return;
      _problem = error.message;
      _isUnreachable = error is ServerUnreachable;
      if (_isUnreachable && !_isDisposed) {
        _retryTimer?.cancel();
        _retryTimer = Timer(retryDelay, () {
          if (isCurrent()) unawaited(refresh());
        });
      }
    }
    notifyListeners();
  }

  // --- Selection ------------------------------------------------------------

  Set<String> get selection => _selection;
  Set<String> _selection = const {};
  String? _selectedProject;

  /// Everything that is currently visible.
  List<DashFile> get _shown => switch (_section) {
    DashSection.device ||
    DashSection.fonts ||
    DashSection.members ||
    DashSection.invitations ||
    DashSection.webhooks ||
    DashSection.settings ||
    DashSection.profile ||
    DashSection.password ||
    DashSection.notifications ||
    DashSection.options ||
    DashSection.accessKeys => const [],
    DashSection.projects ||
    DashSection.project => [for (final files in _files.values) ...files],
    DashSection.libraries => _libraries ?? const [],
    DashSection.search => _found ?? const [],
    DashSection.deleted => _deleted ?? const [],
  };

  List<DashFile> get selected => [
    for (final file in _shown)
      if (_selection.contains(file.id)) file,
  ];

  /// With [toggle], [file] is added or dropped, but only in the same project.
  void select(DashFile file, {bool toggle = false}) {
    if (!toggle) {
      _selection = {file.id};
    } else if (_selection.contains(file.id)) {
      _selection = {..._selection}..remove(file.id);
    } else if (_selection.isEmpty || _selectedProject == file.projectId) {
      _selection = {..._selection, file.id};
    }
    _selectedProject = _selection.isEmpty ? null : file.projectId;
    notifyListeners();
  }

  /// What moves together with [file].
  List<DashFile> withSelection(DashFile file) =>
      _selection.contains(file.id) ? selected : [file];

  void clearSelection() {
    if (_selection.isEmpty) return;
    _clearSelection();
    notifyListeners();
  }

  void _clearSelection() {
    _selection = const {};
    _selectedProject = null;
    _editing = null;
  }

  /// File or project whose name is being changed.
  String? get editing => _editing;
  String? _editing;
  set editing(String? id) {
    if (id == _editing) return;
    _editing = id;
    notifyListeners();
  }

  // --- Changing -------------------------------------------------------------

  /// Does something on the server and reloads afterwards. [done] says that it
  /// worked.
  Future<bool> _run(
    Future<void> Function(PenpotClient client) action, {
    String? done,
  }) async {
    final client = this.client;
    if (client == null) return false;
    var isDone = true;
    try {
      await action(client);
      if (done != null) onNotice(done);
    } on PenpotServerException catch (error) {
      onNotice(error.message);
      isDone = false;
    }
    _everywhere = null;
    if (identical(client, this.client)) await refresh();
    return isDone;
  }

  void _patchProject(String id, DashProject Function(DashProject) change) {
    _projects = [
      for (final project in _projects ?? const <DashProject>[])
        project.id == id ? change(project) : project,
    ];
    notifyListeners();
  }

  void _patchFile(String id, DashFile Function(DashFile) change) {
    List<DashFile>? patched(List<DashFile>? files) => files == null
        ? null
        : [for (final file in files) file.id == id ? change(file) : file];
    _files = {
      for (final MapEntry(:key, :value) in _files.entries) key: patched(value)!,
    };
    _libraries = patched(_libraries);
    _found = patched(_found);
    notifyListeners();
  }

  Future<void> createProject() async {
    final team = _team;
    if (team == null) return;
    await _run((client) async {
      final project = await client.createProject(
        team.id,
        freshName(tr('New Project'), [
          for (final project in visibleProjects) project.name,
        ]),
      );
      _editing = project.id;
    });
  }

  Future<void> renameProject(DashProject project, String name) {
    _editing = null;
    if (name.isEmpty || name == project.name) {
      notifyListeners();
      return Future.value();
    }
    _patchProject(project.id, (project) => project.copyWith(name: name));
    return _run((client) => client.renameProject(project.id, name));
  }

  Future<void> pin(DashProject project) {
    final isPinned = !project.isPinned;
    _patchProject(
      project.id,
      (project) => project.copyWith(isPinned: isPinned),
    );
    return _run((client) => client.pinProject(project, isPinned: isPinned));
  }

  Future<void> duplicateProject(DashProject project) => _run((client) async {
    final copy = await client.duplicateProject(
      project.id,
      copyName(project.name, [for (final p in visibleProjects) p.name]),
    );
    _section = DashSection.project;
    _projectId = copy.id;
  }, done: tr('The project has been duplicated.'));

  Future<void> moveProject(DashProject project, DashTeam team) async {
    final isDone = await _run(
      (client) => client.moveProject(project.id, team.id),
      done: tr('The project is now in “{0}”.', [team.title]),
    );
    if (isDone) chooseTeam(team);
  }

  Future<void> deleteProject(DashProject project) => _run((client) async {
    await client.deleteProject(project.id);
    _section = DashSection.projects;
  }, done: tr('The project has been deleted.'));

  /// Creates a file. `null` if that was not possible.
  Future<DashFile?> createFile(DashProject project) async {
    DashFile? file;
    await _run((client) async {
      // The names in the project, not only those currently visible.
      final known = await client.filesOf(project.id, teamId: project.teamId);
      file = await client.createFile(
        project,
        freshName(tr('New File'), [for (final file in known) file.name]),
      );
    });
    return file;
  }

  /// Imports [package]. If it does not work, the reason is there afterwards.
  /// The server decides what the files are called, usually like in the package.
  Future<List<ImportedFile>> import(
    DashProject project,
    ImportPackage package,
  ) async {
    final client = this.client;
    if (client == null) return const [];
    try {
      final result = await client.import(
        projectId: project.id,
        name: package.name,
        bytes: package.bytes,
      );
      return result.files;
    } on PenpotServerException catch (error) {
      package.problem = error.message;
      return const [];
    } finally {
      _everywhere = null;
      if (identical(client, this.client)) unawaited(refresh());
    }
  }

  /// Links the libraries that someone has chosen for the imported files.
  Future<void> linkImported(List<({String fileId, String libraryId})> links) =>
      _run((client) async {
        for (final (:fileId, :libraryId) in links) {
          await client.linkLibrary(fileId, libraryId);
        }
      });

  Future<void> renameFile(DashFile file, String name) {
    _editing = null;
    if (name.isEmpty || name == file.name) {
      notifyListeners();
      return Future.value();
    }
    _patchFile(file.id, (file) => file.copyWith(name: name));
    return _run((client) => client.rename(file.id, name));
  }

  Future<void> duplicateFiles(List<DashFile> files) => _run(
    (client) async {
      final used = {for (final file in _shown) file.name};
      for (final file in files) {
        final name = copyName(file.name, used);
        used.add(name);
        await client.duplicateFile(file.id, name);
      }
    },
    done: files.length == 1
        ? tr('The file has been duplicated.')
        : tr('The files have been duplicated.'),
  );

  /// Puts [files] into another project, even one of another team.
  Future<void> moveFiles(List<DashFile> files, DashProject project) => _run(
    (client) async {
      await client.moveFiles({for (final file in files) file.id}, project.id);
      _clearSelection();
      if (project.teamId == _team?.id) return;
      _team =
          _teams.where((team) => team.id == project.teamId).firstOrNull ??
          _team;
      _projects = null;
      _files = {};
      _section = DashSection.project;
      _projectId = project.id;
    },
    done: tr('{0} now in “{1}”.', [
      files.length == 1
          ? tr('“{0}” is', [files.single.name])
          : tr('{0} files are', [files.length]),
      project.title,
    ]),
  );

  Future<void> deleteFiles(List<DashFile> files) => _run(
    (client) async {
      for (final file in files) {
        await client.deleteFile(file.id);
      }
      _clearSelection();
    },
    done: files.length == 1
        ? tr('The file has been deleted.')
        : tr('{0} files have been deleted.', [files.length]),
  );

  Future<void> share(List<DashFile> files, {required bool isShared}) =>
      _run((client) async {
        for (final file in files) {
          await client.share(file.id, isShared: isShared);
        }
      });

  Future<void> restoreFiles(List<DashFile> files) => _run(
    (client) async {
      await client.restoreFiles(_team!.id, {for (final file in files) file.id});
      _clearSelection();
    },
    done: files.length == 1
        ? tr('“{0}” has been restored.', [files.single.name])
        : tr('{0} files have been restored.', [files.length]),
  );

  /// Files that were deleted together with [project] or from it.
  List<DashFile> deletedIn(DashProject project) => [
    for (final file in _deleted ?? const <DashFile>[])
      if (file.projectId == project.id) file,
  ];

  /// A project comes back with its files.
  Future<void> restoreProject(DashProject project) => _run(
    (client) => client.restoreFiles(_team!.id, {
      for (final file in deletedIn(project)) file.id,
    }),
    done: tr('“{0}” has been restored.', [project.name]),
  );

  Future<void> purgeProject(DashProject project) => _run(
    (client) => client.purgeFiles(_team!.id, {
      for (final file in deletedIn(project)) file.id,
    }),
    done: tr('“{0}” has been deleted forever.', [project.name]),
  );

  Future<void> purgeFiles(List<DashFile> files) => _run(
    (client) async {
      await client.purgeFiles(_team!.id, {for (final file in files) file.id});
      _clearSelection();
    },
    done: files.length == 1
        ? tr('“{0}” has been deleted forever.', [files.single.name])
        : tr('{0} files have been deleted forever.', [files.length]),
  );

  /// Names of the files that use one of [files] as a library.
  Future<List<String>> usersOf(List<DashFile> files) async {
    final client = this.client;
    if (client == null) return const [];
    return {
      for (final file in files)
        if (file.isShared) ...await client.usersOf(file.id),
    }.toList();
  }

  // --- Comments -------------------------------------------------------------

  /// Threads of the team with something new, the latest first.
  List<CommentThread> get news => _news;
  List<CommentThread> _news = const [];

  /// The team that [news] is about.
  String? _newsTeam;

  Future<void> _loadNews(PenpotClient client, String teamId) async {
    try {
      final threads = await client.unreadThreads(teamId);
      if (!identical(client, this.client) || _team?.id != teamId) return;
      _news = threads..sort((a, b) => b.modified.compareTo(a.modified));
      notifyListeners();
    } on PenpotServerException catch (error) {
      debugPrint('Notifications: ${error.message}');
    }
  }

  Future<void> readAll() async {
    final team = _team;
    final client = this.client;
    if (team == null || client == null || _news.isEmpty) return;
    try {
      await client.markAllRead([for (final thread in _news) thread.id]);
      onNotice(tr('Marked all notifications as read'));
    } on PenpotServerException catch (error) {
      onNotice(error.message);
    }
    await _loadNews(client, team.id);
  }

  // --- Team -----------------------------------------------------------------

  /// `null` as long as they have not been loaded.
  List<TeamMember>? get members => _members;
  List<TeamMember>? _members;

  List<TeamInvitation>? get invitations => _invitations;
  List<TeamInvitation>? _invitations;

  List<Webhook>? get webhooks => _webhooks;
  List<Webhook>? _webhooks;

  TeamStats? get stats => _stats;
  TeamStats? _stats;

  /// Identifier of the own account.
  String get me => _me;
  String _me = '';

  /// Invitations that are checked.
  Set<String> get chosen => _chosen;
  final Set<String> _chosen = {};

  void choose(TeamInvitation invitation) {
    if (!_chosen.remove(invitation.email)) _chosen.add(invitation.email);
    notifyListeners();
  }

  void _forgetPeople() {
    _members = null;
    _invitations = null;
    _webhooks = null;
    _stats = null;
    _chosen.clear();
  }

  Future<void> _loadPeople(
    PenpotClient client,
    DashTeam team,
    bool Function() isCurrent,
  ) async {
    if (_me.isEmpty) {
      final me = asJson(await client.ask('get-profile'));
      if (!isCurrent()) return;
      _me = '${me?['id'] ?? ''}';
    }
    final members = await client.teamMembers(team.id);
    if (isCurrent()) _members = members;
  }

  Future<void> _loadInvitations(
    PenpotClient client,
    DashTeam team,
    bool Function() isCurrent,
  ) async {
    // Only those who may invite can see the list.
    final invitations = team.isAdmin
        ? await client.invitationsOf(team.id)
        : const <TeamInvitation>[];
    if (!isCurrent()) return;
    _invitations = invitations;
    _chosen.retainAll({for (final open in invitations) open.email});
  }

  /// Who is part of the team [team], on another page too.
  Future<List<TeamMember>> membersNow(DashTeam team) async {
    try {
      final client = this.client;
      if (client == null) return const [];
      await _loadPeople(client, team, () => _team?.id == team.id);
      return _members ?? const [];
    } on PenpotServerException catch (error) {
      onNotice(error.message);
      return const [];
    }
  }

  /// Penpot forbids `.`, `:` and `/`.
  static String? problemWithName(String name) => name.trim().isEmpty
      ? tr('The name is missing.')
      : name.length > 250
      ? tr('The name is too long.')
      : RegExp('[.:/]').hasMatch(name)
      ? tr('The name cannot contain dots, colons or slashes.')
      : null;

  /// Creates a team and opens it.
  Future<void> createTeam(String name) => _run((client) async {
    final team = await client.createTeam(name.trim());
    _teams = const [];
    _team = team;
    _projects = null;
    _files = {};
    _libraries = _deleted = _found = null;
    _forgetPeople();
    _section = DashSection.projects;
  });

  Future<void> renameTeam(DashTeam team, String name) => _run((client) async {
    await client.renameTeam(team.id, name.trim());
    _teams = const [];
  });

  Future<void> setTeamPhoto(DashTeam team, Uint8List bytes, String type) =>
      _run((client) async {
        await client.setTeamPhoto(team.id, bytes, type);
        _teams = const [];
      });

  /// Someone has given the account a different role in the team [id].
  void takeRole(String id, TeamRole role) {
    _teams = [
      for (final team in _teams) team.id == id ? team.withRole(role) : team,
    ];
    if (_team?.id == id) _team = _team!.withRole(role);
    notifyListeners();
  }

  /// Someone has removed the account from the team [id].
  void leftTeam(String id) {
    if (_team?.id == id) {
      _leftTeam();
    } else {
      _teams = const [];
    }
    unawaited(refresh());
  }

  void _leftTeam() {
    _teams = const [];
    _team = null;
    _projects = null;
    _files = {};
    _libraries = _deleted = _found = null;
    _forgetPeople();
    _section = DashSection.projects;
  }

  Future<void> deleteTeam(DashTeam team) => _run((client) async {
    await client.deleteTeam(team.id);
    _leftTeam();
  }, done: tr('The team “{0}” has been deleted.', [team.name]));

  /// [heir] gets the team if it belongs to the account.
  Future<void> leaveTeam(DashTeam team, {String? heir}) => _run((client) async {
    await client.leaveTeam(team.id, heir: heir);
    _leftTeam();
  }, done: tr('You are no longer in the team “{0}”.', [team.name]));

  Future<void> setRole(TeamMember member, TeamRole role) =>
      _run((client) async {
        if (role == member.role) return;
        await client.setRole(_team!.id, member.id, role);
        // This changes the own rights too.
        if (role == TeamRole.owner) _teams = const [];
      });

  Future<void> removeMember(TeamMember member) => _run(
    (client) => client.removeMember(_team!.id, member.id),
    done: tr('{0} is no longer in the team.', [member.name]),
  );

  /// Invites all [emails] with the same role. It leaves out members.
  Future<bool> invite(Set<String> emails, TeamRole role) {
    final known = {
      for (final member in _members ?? const <TeamMember>[])
        member.email.toLowerCase(),
    };
    final people = {
      for (final email in emails)
        if (!known.contains(email)) email: role,
    };
    if (people.isEmpty) return Future.value(false);
    return _run(
      (client) => client.invite(_team!.id, people),
      done: people.length == 1
          ? tr('Invitation sent successfully')
          : tr('{0} invitations have been sent.', [people.length]),
    );
  }

  /// Returns why the server does not take it, `null` if it does.
  Future<String?> saveWebhook(
    Webhook? old, {
    required String address,
    required String type,
    required bool isActive,
  }) async {
    try {
      await client?.saveWebhook(
        _team!.id,
        id: old?.id,
        address: address,
        type: type,
        isActive: isActive,
      );
    } on PenpotServerException catch (error) {
      return error.message;
    }
    onNotice(
      old == null
          ? tr('Webhook created successfully.')
          : tr('The webhook has been saved.'),
    );
    unawaited(refresh());
    return null;
  }

  Future<void> deleteWebhook(Webhook webhook) =>
      _run((client) => client.deleteWebhook(webhook.id));

  List<TeamInvitation> get chosenInvitations => [
    for (final open in _invitations ?? const <TeamInvitation>[])
      if (_chosen.contains(open.email)) open,
  ];

  Future<void> inviteAgain(List<TeamInvitation> invitations) => _run(
    (client) async {
      await client.invite(_team!.id, {
        for (final open in invitations) open.email: open.role,
      });
      _chosen.clear();
    },
    done: invitations.length == 1
        ? tr('The invitation has been sent again.')
        : tr('{0} invitations have been sent again.', [invitations.length]),
  );

  Future<void> withdraw(List<TeamInvitation> invitations) => _run(
    (client) async {
      for (final open in invitations) {
        await client.withdrawInvitation(_team!.id, open.email);
      }
      _chosen.clear();
    },
    done: invitations.length == 1
        ? tr('The invitation has been revoked.')
        : tr('{0} invitations have been revoked.', [invitations.length]),
  );

  Future<void> setInvitationRole(TeamInvitation invitation, TeamRole role) =>
      _run(
        (client) => client.setInvitationRole(_team!.id, invitation.email, role),
      );

  /// Address for accepting the invitation, `null` if the server does not hand
  /// it out.
  Future<String?> linkTo(TeamInvitation invitation) async {
    try {
      return await client?.invitationLink(_team!.id, invitation.email);
    } on PenpotServerException catch (error) {
      onNotice(error.message);
      return null;
    }
  }

  /// Picture of a member or team.
  Future<Uint8List?> photoOf(String id) {
    final client = this.client;
    if (client == null) return Future.value();
    return _thumbnails[id] ??= client
        .asset(id)
        .then<Uint8List?>((bytes) => bytes, onError: (Object _) => null);
  }

  // --- Account --------------------------------------------------------------

  /// The own account, `null` as long as it has not been loaded.
  AccountProfile? get profile => _profile;
  AccountProfile? _profile;

  /// For the picture in the sidebar.
  Future<void> _loadProfile(PenpotClient client) async {
    try {
      final profile = await client.profile();
      if (!identical(client, this.client)) return;
      _profile ??= profile;
      _me = profile.id;
      notifyListeners();
    } on PenpotServerException catch (error) {
      debugPrint('Account: ${error.message}');
    }
  }

  List<AccessKey>? get accessKeys => _accessKeys;
  List<AccessKey>? _accessKeys;

  /// Whether logged in with email and password. With an access token, the
  /// password cannot be changed.
  bool get hasSession => client?.isSession ?? false;

  Future<void> renameAccount(String name) async {
    if (name.trim().isEmpty) return;
    final isDone = await _run(
      (client) => client.renameAccount(name.trim()),
      done: tr('Your name has been saved.'),
    );
    if (isDone) _online.account = name.trim();
    notifyListeners();
  }

  Future<void> setAccountPhoto(Uint8List bytes, String type) =>
      _run((client) => client.setAccountPhoto(bytes, type));

  Future<void> deleteAccountPhoto() =>
      _run((client) => client.deleteAccountPhoto());

  /// Without the account, nothing is left to be connected to.
  Future<void> deleteAccount() async {
    try {
      await client?.deleteAccount();
    } on PenpotServerException catch (error) {
      return onNotice(error.message);
    }
    await logOut();
    onNotice(tr('Your account has been deleted.'));
  }

  Future<void> changeEmail(String email) => _run((client) async {
    final isDone = await client.changeEmail(email);
    onNotice(
      isDone
          ? tr('Your address is now {0}.', [email])
          : tr(
              'Penpot has sent an email to your current address. The new one '
              'only applies after you open the link in it.',
            ),
    );
  });

  Future<bool> changePassword({
    required String old,
    required String password,
  }) => _run(
    (client) => client.changePassword(old: old, password: password),
    done: tr('The new password applies from now on.'),
  );

  Future<void> setNotifications(AccountNotifications value) => _run(
    (client) => client.setNotifications(value),
    done: tr('The notification settings have been saved.'),
  );

  /// Returns the new token, the server does not name it a second time.
  Future<String?> createAccessKey(String name, {int? days}) async {
    String? token;
    await _run((client) async {
      token = await client.createAccessKey(name.trim(), days: days);
    });
    return token;
  }

  Future<void> deleteAccessKey(AccessKey key) => _run(
    (client) => client.deleteAccessKey(key.id),
    done: tr('The access token “{0}” is no longer valid.', [key.name]),
  );

  // --- Fonts ----------------------------------------------------------------

  /// Fonts of the team, `null` as long as they have not been loaded.
  List<TeamFont>? get fonts => _fonts;
  List<TeamFont>? _fonts;
  String? _fontsTeam;
  Future<void>? _fontsReady;
  PenpotServerException? _fontsProblem;

  void _forgetFonts() {
    _fonts = null;
    _fontsProblem = null;
    _fontsTeam = null;
    _fontsReady = null;
  }

  Future<void> _loadFonts(PenpotClient client, String teamId) async {
    if (_fontsTeam != teamId) _fonts = null;
    _fontsTeam = teamId;
    try {
      final fonts = await client.teamFonts(teamId);
      if (_fontsTeam != teamId || !identical(client, this.client)) return;
      _fonts = fonts;
      _fontsProblem = null;
      await onFonts?.call(fonts);
      notifyListeners();
    } on PenpotServerException catch (error) {
      // Only on the page for it is this worth a message.
      debugPrint('Team fonts: $error');
      _fontsProblem = error;
    }
  }

  /// Files that are still to be uploaded.
  List<FontUpload> get uploads => _uploads;
  final List<FontUpload> _uploads = [];

  /// Takes in font files for uploading.
  void addFonts(Iterable<(String name, Uint8List bytes)> files) {
    final broken = <String>[];
    for (final (name, bytes) in files) {
      try {
        final upload = FontUpload.parse(name, bytes);
        if (_uploads.any((other) => other.absorb(upload))) continue;
        _uploads.add(upload);
      } on PenpotFormatException {
        broken.add(name);
      }
    }
    if (broken.isNotEmpty) {
      onNotice(
        broken.length == 1
            ? tr('The font {0} cannot be read.', [broken.single])
            : tr('These fonts cannot be read: {0}.', [broken.join(', ')]),
      );
    }
    notifyListeners();
  }

  void renameUpload(FontUpload upload, String family) {
    if (family == upload.family) return;
    if (FontNames.isValid(family)) {
      upload.family = family;
    } else {
      onNotice(_invalidName);
    }
    notifyListeners();
  }

  static String get _invalidName => tr(
    'The font name can only contain letters, digits, spaces, hyphens, '
    'underscores and dots.',
  );

  /// All of them without [upload].
  void dismissUpload([FontUpload? upload]) {
    _uploads.removeWhere(
      (other) => !other.isUploading && (upload == null || other == upload),
    );
    notifyListeners();
  }

  /// Uploads one after the other. What goes wrong stays in the list.
  Future<void> uploadFonts(List<FontUpload> uploads) async {
    final client = this.client;
    final team = _team;
    if (client == null || team == null) return;
    for (final upload in uploads.toList()) {
      if (upload.isUploading || !_uploads.contains(upload)) continue;
      upload.isUploading = true;
      notifyListeners();
      // Styles of one family belong under one identifier.
      upload.fontId =
          _fonts
              ?.where((font) => font.family == upload.family)
              .firstOrNull
              ?.id ??
          upload.fontId;
      try {
        await client.addTeamFont(team.id, upload);
        _uploads.remove(upload);
        await _loadFonts(client, team.id);
      } on PenpotServerException catch (error) {
        onNotice(tr('“{0}” did not work: {1}', [upload.family, error.message]));
      } finally {
        upload.isUploading = false;
      }
      if (!identical(client, this.client)) return;
      notifyListeners();
    }
  }

  Future<void> renameFont(TeamFont font, String family) async {
    _editing = null;
    if (family.isEmpty || family == font.family) return notifyListeners();
    if (!FontNames.isValid(family)) {
      onNotice(_invalidName);
      return notifyListeners();
    }
    await _run((client) => client.renameTeamFont(_team!.id, font.id, family));
  }

  Future<void> deleteFont(TeamFont font) => _run(
    (client) => client.deleteTeamFont(_team!.id, font.id),
    done: tr('“{0}” has been deleted.', [font.family]),
  );

  Future<void> deleteFontCut(TeamFont font, TeamFontCut cut) => _run(
    (client) => client.deleteTeamFontCut(_team!.id, cut.id),
    done: tr('“{0} {1}” has been deleted.', [font.family, cut.label]),
  );

  // --- Thumbnails -----------------------------------------------------------

  final Map<String, Future<Uint8List?>> _thumbnails = {};

  /// Picture of [file], `null` if there is none. Penpot stores a drawn one on
  /// the server. Here it stays on the device: looking at something should not
  /// change anything there.
  Future<Uint8List?> thumbnailOf(DashFile file) {
    final client = this.client;
    if (client == null) return Future.value();
    final id = file.thumbnailId;
    if (id != null) {
      return _thumbnails[id] ??= client
          .asset(id)
          .then<Uint8List?>((bytes) => bytes, onError: (Object _) => null);
    }
    final (:revn, :vern) = file.revision;
    return _thumbnails['${file.id}/$revn/$vern'] ??= _draw(client, file.id);
  }

  /// Shapes of the components on the cards of the libraries.
  Future<Map<String, ThumbnailPage>>? _samples;

  /// Picture of a component on the card of [file].
  Future<Uint8List?> componentPicture(DashFile file, String id) {
    final client = this.client;
    if (client == null || id.isEmpty || draw == null) return Future.value();
    final samples = _samples ??= client.librarySamples(file.teamId);
    return _thumbnails['$id/${file.revision}'] ??= _drawn(client, () async {
      final content = (await samples)[id];
      return content == null ? null : client.withImages(content);
    });
  }

  /// At most two at a time, otherwise everything else stutters.
  final List<Completer<void>> _waiting = [];
  int _drawing = 0;

  Future<Uint8List?> _draw(PenpotClient client, String fileId) =>
      _drawn(client, () => client.thumbnailSource(fileId));

  Future<Uint8List?> _drawn(
    PenpotClient client,
    Future<ThumbnailSource?> Function() load,
  ) async {
    final draw = this.draw;
    if (draw == null) return null;
    if (_drawing == 2) {
      final turn = Completer<void>();
      _waiting.add(turn);
      await turn.future;
    } else {
      _drawing++;
    }
    try {
      // Without the fonts of the team, the picture would show a fallback font.
      await _fontsReady;
      if (_isDisposed || !identical(client, this.client)) return null;
      final source = await load();
      return source == null || _isDisposed ? null : await draw(source);
    } on Object catch (error) {
      debugPrint('Thumbnail: $error');
      return null;
    } finally {
      if (_waiting.isEmpty) {
        _drawing--;
      } else {
        _waiting.removeAt(0).complete();
      }
    }
  }
}
