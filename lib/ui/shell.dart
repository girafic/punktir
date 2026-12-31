import 'dart:async';
import 'dart:convert';
import 'dart:io' show FileSystemException, PathNotFoundException;
import 'dart:math' as math;

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';

import '../editor/arrange.dart';
import '../editor/editor_controller.dart';
import '../editor/fonts.dart';
import '../editor/grid_editor.dart';
import '../editor/image_crop.dart';
import '../editor/layer_search.dart';
import '../editor/layout_edit.dart';
import '../editor/library_editor.dart';
import '../editor/shape_factory.dart';
import '../editor/structure.dart';
import '../editor/svg_import.dart';
import '../editor/text_edit.dart';
import '../format/document_edit.dart';
import '../format/html_text.dart';
import '../format/penpot_clipboard.dart';
import '../format/penpot_package.dart';
import '../format/svg_document.dart';
import '../format/token_files.dart';
import '../geometry/combine.dart';
import '../l10n/l10n.dart';
import '../mcp/editor_tools.dart';
import '../mcp/mcp_server.dart';
import '../mcp/protocol.dart';
import '../model/document.dart';
import '../model/guide.dart';
import '../model/interaction.dart';
import '../model/library.dart';
import '../model/path_data.dart';
import '../model/shape.dart';
import '../online/comment_desk.dart';
import '../online/comments.dart';
import '../online/connection.dart';
import '../online/dashboard.dart';
import '../online/dashboard_desk.dart';
import '../online/imports.dart';
import '../online/library_desk.dart';
import '../online/live_room.dart';
import '../online/live_sync.dart';
import '../online/penpot_client.dart';
import '../online/remote_file.dart';
import '../online/team_fonts.dart';
import '../online/teams.dart';
import '../online/thumbnails.dart';
import '../online/version_desk.dart';
import '../online/versions.dart';
import '../platform/documents.dart';
import '../platform/file_gateway.dart';
import '../platform/font_sources.dart';
import '../platform/font_store.dart';
import '../platform/image_clipboard.dart';
import '../platform/key_map.dart';
import '../platform/linked_images.dart';
import '../platform/links.dart';
import '../platform/offline_files.dart';
import '../platform/recent_files.dart';
import '../platform/settings.dart';
import '../platform/text_clipboard.dart';
import '../plugins/editor_host.dart';
import '../plugins/plugin_desk.dart';
import '../plugins/plugin_shelf.dart';
import '../render/canvas_renderer.dart';
import '../render/dart_ui_renderer.dart';
import '../render/font_requests.dart';
import '../render/image_store.dart';
import '../render/shape_painter.dart';
import '../spec/css.dart';
import '../spec/export_files.dart';
import '../spec/media_url.dart';
import '../spec/svg_export.dart';
import '../spec/web_fonts.dart';
import 'arrange_bar.dart';
import 'canvas_menu.dart';
import 'canvas_scrollbars.dart';
import 'color_picker.dart';
import 'comments.dart';
import 'component_section.dart';
import 'connect_panel.dart';
import 'controls.dart';
import 'dashboard.dart';
import 'dashboard_menus.dart';
import 'dashboard_sidebar.dart';
import 'design_panel.dart';
import 'dialogs.dart';
import 'export_dialog.dart';
import 'font_dialog.dart';
import 'grid_overlay.dart';
import 'guide_overlay.dart';
import 'history_panel.dart';
import 'import_dialog.dart';
import 'inspect_panel.dart';
import 'layers_panel.dart';
import 'live.dart';
import 'library_dialog.dart';
import 'library_panel.dart';
import 'loader.dart';
import 'native_menu.dart';
import 'news.dart';
import 'offline_list.dart';
import 'palette_bar.dart';
import 'plugins.dart';
import 'prototype_panel.dart';
import 'prototype_viewer.dart';
import 'recent_colors.dart';
import 'rulers.dart';
import 'scale_panel.dart';
import 'server_dialog.dart';
import 'share_dialog.dart';
import 'shared_libraries.dart';
import 'shortcuts_dialog.dart';
import 'team_dialogs.dart';
import 'text_editor.dart';
import 'text_keys.dart';
import 'theme.dart';
import 'token_files_dialog.dart';
import 'token_panel.dart';
import 'tab_pack.dart';
import 'tabs.dart';
import 'tool_palette.dart';
import 'tooltip.dart';
import 'touch_bar.dart';
import 'updates.dart';
import 'version_viewer.dart';
import 'versions_panel.dart';
import 'viewport.dart';
import 'workspace_header.dart';

/// Content of a tab: the dashboard, an editor with a file or the prototype of
/// one.
class EditorShell extends StatefulWidget {
  const EditorShell({
    super.key,
    required this.settings,
    required this.tab,
    required this.window,
    required this.connection,
    required this.restores,
    this.controller,
    this.recent,
    this.server,
    this.plugins,
    this.fonts,
    this.offline,
  });

  final AppSettings settings;
  final EditorTab tab;
  final TabWindow window;
  final PenpotConnection connection;

  /// Logs in right away if the app has remembered something.
  final bool restores;

  /// Only for tests, otherwise every tab creates its own.
  final EditorController? controller;

  /// Recently used files. On tablets none keeps its location.
  final RecentFiles? recent;

  /// Connection for AI tools, only on the desktop.
  final McpServer? server;

  /// Installed plugins. `null` where the app cannot run them.
  final PluginShelf? plugins;

  /// Loads missing fonts. Without it, only the bundled and installed ones are
  /// there.
  final FontStore? fonts;

  /// Files from the server that are on this device. Without it, there is always
  /// a connection needed.
  final OfflineFiles? offline;

  @override
  State<EditorShell> createState() => _EditorShellState();
}

class _EditorShellState extends State<EditorShell> implements TabView {
  late final EditorController _controller =
      widget.controller ?? EditorController();
  final CanvasRenderer _renderer = DartUiRenderer(measures: true);
  final FocusNode _canvasFocus = FocusNode(debugLabel: 'Canvas');
  final GlobalKey<EditorViewportState> _viewport = GlobalKey();
  late final LayerSearch _search = LayerSearch(
    _controller,
    onReveal: () => afterFrame(() => _viewport.currentState?.showSelection()),
  );

  McpServer? get _server => widget.server;
  bool _showConnect = false;

  PenpotConnection get _online => widget.connection;
  TabDesk get _tabs => widget.window.desk;

  /// Projects and files, as long as none is open.
  late final DashboardDesk _dash = DashboardDesk(
    _online,
    onNotice: (text) {
      if (mounted) _notify(text);
    },
    draw: _drawThumbnail,
    onFonts: (fonts) async => widget.fonts?.addTeam(fonts),
  );

  /// Whether the role in the team of the open file allows changes.
  bool _mayEdit = true;

  /// As in Penpot, nothing changes by hand while someone inspects the design.
  void _syncRights() {
    final teamId = _remoteFile?.file.teamId;
    if (teamId == null) {
      _mayEdit = true;
    } else if (_dash.team case final team? when team.id == teamId) {
      _mayEdit = team.canEdit;
    }
    _offlineCopy?.mayEdit = _mayEdit;
    _controller
      ..mayEdit = _mayEdit
      ..isReadOnly = _rightTab == _RightTab.inspect;
  }

  /// Someone has changed what the account may do.
  void _onRight(LiveRight right) {
    if (!mounted) return;
    switch (right) {
      case LiveRole(:final role):
        _notify(switch (role) {
          TeamRole.viewer => tr('You are now a viewer on this team.'),
          TeamRole.editor => tr('You are now an editor on this team.'),
          TeamRole.admin => tr('You are now an admin on this team.'),
          TeamRole.owner => tr('You are now owner on this team.'),
        });
        if (_remoteFile case final remote?) {
          _dash.takeRole(remote.file.teamId, role);
        }
        _showRightTab(_RightTab.design);
      case LiveRemoval(:final team):
        final teamId = _remoteFile?.file.teamId;
        unawaited(_offlineCopy?.drop());
        _leave();
        if (teamId != null) _dash.leftTeam(teamId);
        _notify(tr('You are not part of the team “{0}“ anymore.', [team]));
      case LiveDeletion():
        unawaited(_offlineCopy?.drop());
        _leave();
    }
  }

  /// Back to the dashboard, the file is gone.
  void _leave() {
    _controller
      ..stopTextEditing()
      ..cancelInteraction();
    _close();
    _dash.go(DashSection.projects);
  }

  /// What is running right now. Something else has to wait for it.
  Object? _work;
  bool get _busy => _work != null;

  /// File that is being opened, the loading screen shows it.
  _Opening? _opening;

  /// Where the open file comes from is above its name. `null` for this device.
  String? _origin;

  /// The open file on the server. Missing if it does not come from there.
  RemoteDocument? get _remote => _remoteFile;
  RemoteDocument? _remoteFile;
  set _remote(RemoteDocument? value) {
    _remoteFile = value;
    _owner = value == null ? null : _online.current?.id;
    _copyTimer?.cancel();
    _offlineCopy = value == null
        ? null
        : widget.offline?.copyOf(
            value,
            account: _online.current,
            origin: _origin,
          );
    if (_offlineCopy != null) {
      _copyTimer = Timer.periodic(const Duration(minutes: 1), (_) {
        if (_controller.isInteracting) return;
        if (DateTime.now().isAfter(_copyAgain)) unawaited(_refreshCopy());
      });
    }
    _syncRights();
    _comments.attach(value);
    _sync.attach(value);
    _libraries.attach(value);
    _versions.attach(value);
    unawaited(_useTeamFonts(value));
    if (value == null && _controller.tool == EditorTool.comment) {
      _controller.tool = EditorTool.select;
    }
    _pollComments(on: value != null);
    _syncTab();
  }

  /// The open file on this device. `null` if nothing of it is to stay here.
  OfflineCopy? _offlineCopy;
  Timer? _copyTimer;

  /// The account that the open file belongs to.
  String? _owner;

  /// Large files take a while. Writing them should not take up more than a
  /// small part of the time.
  DateTime _copyAgain = DateTime(0);

  /// Brings [_offlineCopy] up to date with the server.
  Future<void> _refreshCopy({Uint8List? bytes}) async {
    final copy = _offlineCopy;
    if (copy == null || !copy.isBehind) return;
    copy.pageId = _controller.page?.id;
    final watch = Stopwatch()..start();
    try {
      await copy.write(
        mine: _controller.isDirty ? _controller.document : null,
        bytes: bytes,
      );
    } on Object catch (error) {
      debugPrint('Offline file: $error');
    }
    _copyAgain = DateTime.now().add(watch.elapsed * 60);
  }

  /// There are no changes any more that the server does not have.
  void _settleCopy() => unawaited(
    _offlineCopy?.settle().catchError(
      (Object error) => debugPrint('Offline file: $error'),
    ),
  );

  /// Keeps unsaved changes on this device until the server is there again.
  /// `false` if that is not possible.
  Future<bool> _keepChanges({bool isClosed = false}) async {
    final copy = _offlineCopy;
    final document = _controller.document;
    if (copy == null || document == null) return false;
    copy.pageId = _controller.page?.id;
    try {
      await copy.write(mine: document, isClosed: isClosed);
    } on Object catch (error) {
      debugPrint('Offline file: $error');
      return false;
    }
    _notify(
      tr(
        'The server cannot be reached. Your changes to “{0}” stay on this '
        'device and go there as soon as it is back.',
        [document.name],
      ),
    );
    return true;
  }

  /// The server cannot be reached any more, or again.
  void _onLine() {
    if (!mounted) return;
    if (_sync.isOffline) {
      return _notify(
        _offlineCopy == null
            ? tr('The server cannot be reached. Are you connected?')
            : tr(
                'You are offline. Go on working, your changes stay on this '
                'device until the server is back.',
              ),
      );
    }
    _notify(
      _sync.willSave
          ? tr('The server is back. Your changes are being sent.')
          : tr('The server is back.'),
    );
    unawaited(_useTeamFonts(_remoteFile));
    unawaited(_comments.poll());
    _libraries.checkSoon();
  }

  late final CommentDesk _comments = CommentDesk(_controller, onError: _notify)
    ..hidesResolved = _settings.hidesResolved;

  bool get _isCommenting =>
      _controller.tool == EditorTool.comment && _comments.isAvailable;

  /// Penpot does not report comments by itself.
  Timer? _commentTimer;

  void _pollComments({required bool on}) {
    _commentTimer?.cancel();
    _commentTimer = on
        ? Timer.periodic(
            const Duration(seconds: 15),
            (_) => unawaited(_comments.poll()),
          )
        : null;
  }

  /// Take over changes of others and save own ones.
  late final LiveSync _sync =
      LiveSync(
          _controller,
          onNotice: _notify,
          onSaved: (before, after) {
            _settleCopy();
            unawaited(_comments.follow(before, after));
            _libraries.saved();
          },
          onLoaded: () {
            unawaited(widget.fonts?.collect(_controller.document!));
            _libraries.checkSoon();
            if (_plugins?.session != null) _sync.loadPluginData().ignore();
          },
          onLibrary: () => _libraries.checkSoon(),
          onQuestion: (libraries) async {
            final agrees = await _mayChange(libraries);
            if (!agrees && mounted) {
              _notify(
                tr(
                  'Saving continues once you undo the change to the library '
                  'or confirm the saving.',
                ),
              );
            }
            return agrees;
          },
          isBusy: () => _busy,
          onRight: _onRight,
          onLine: _onLine,
        )
        ..savesItself = _settings.autoSave
        ..addListener(_onSync);

  /// Libraries of the file on the server.
  late final LibraryDesk _libraries = LibraryDesk(_controller, _sync)
    ..addListener(_onSync);

  /// Versions of the file on the server.
  late final VersionDesk _versions = VersionDesk(
    _sync,
    onNotice: _notify,
    onSave: _persist,
  );

  /// Plugins. `null` where the app cannot run them.
  late final PluginDesk? _plugins = widget.plugins != null
      ? PluginDesk(
          editor: _controller,
          shelf: widget.plugins!,
          host: EditorPluginHost(
            editor: _controller,
            renderer: _renderer,
            comments: _comments,
            sync: _sync,
            libraries: _libraries,
            versions: _versions,
            remoteOf: () => _remoteFile,
            isDark: () => _colors.isDark,
            canvasOf: () {
              final box = _viewport.currentContext?.findRenderObject();
              return box is RenderBox && box.hasSize ? box.size : null;
            },
            ready: _awaitFonts,
            onSave: _persist,
            onPlay: _play,
          ),
          onNotice: (text) {
            if (mounted) _notify(text);
          },
          mayUpdate: (plugin) async =>
              mounted && await askToAllow(context, plugin, isUpdate: true),
          mayEdit: () => _mayEdit,
        )
      : null;

  /// File that the plugin runs in, and whether it was saved last time.
  late String? _pluginFile = _controller.document?.mainFileId;
  bool _wasDirty = false;

  /// A plugin belongs to the file in which someone opened it.
  void _syncPlugins() {
    final file = _controller.document?.mainFileId;
    if (file != _pluginFile) {
      _pluginFile = file;
      _plugins?.close();
    }
    final isDirty = _controller.isDirty;
    if (_wasDirty && !isDirty) _plugins?.session?.emit('contentsave');
    _wasDirty = isDirty;
  }

  void _managePlugins() => unawaited(showPlugins(context, _plugins!));

  void _onSync() {
    if (mounted) setState(() {});
  }

  /// Where “Save” writes without asking. `null` as long as the file has no
  /// location yet, and always on tablets.
  String? _path;

  RecentFiles? get _recent => widget.recent;

  bool _showLeft = true;
  bool _showRight = true;

  /// In a window as wide as a phone, the right sidebar covers the canvas. With
  /// a finger it only comes there when someone has asked for it.
  bool _asksForRight = false;

  /// The history takes the place of the right tabs, as in Penpot.
  bool _showHistory = false;

  /// For a file on the server, its versions come first there.
  bool _showVersions = true;
  double _leftWidth = kPanelWidth;
  double _rightWidth = kPanelWidth;
  _LeftTab _leftTab = _LeftTab.layers;
  _RightTab _rightTab = _RightTab.design;
  String? _message;

  /// Position of the open menu on the canvas.
  Offset? _menuAt;

  /// Guide that the menu is about.
  Guide? _menuGuide;

  /// Cell, column or row that the menu applies to.
  GridHit? _menuGrid;
  Timer? _messageTimer;

  /// Whether [_message] stays until what is running is done.
  bool _isProgress = false;

  AppSettings get _settings => widget.settings;

  @override
  void initState() {
    super.initState();
    widget.tab.view = this;
    final start = widget.tab.start;
    if (start is ViewStart) {
      _view(start);
    } else if (start.name case final name?) {
      _opening = _Opening(name, start.place);
    }
    if (!_settings.rulers) _controller.toggleView(ViewFlag.rulers);
    if (!_settings.boardNames) _controller.toggleView(ViewFlag.boardNames);
    _palette = PaletteKind.values.asNameMap()[_settings.palette];
    _settings.addListener(_onSettings);
    RecentColors.instance.addListener(_onRecentColors);
    _controller
      ..addListener(_syncRenderer)
      ..addListener(_syncComments)
      ..addListener(_syncPlugins)
      ..addListener(_syncTab)
      ..shownAsset.addListener(_onShownAsset);
    _dash
      ..addListener(_syncTab)
      ..addListener(_syncRights);
    _online.addListener(_onLogin);
    _syncRenderer();
    final catalog = _loadFonts();
    _fontSource = widget.fonts?.source;
    widget.fonts
      ?..fetchTeam = _fetchFont
      ..servers = _servers
      ..start(catalog)
      ..addListener(_onFonts);
    if (widget.restores) unawaited(_dash.restore());
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      _isBuilt = true;
      _syncTab();
      // The dashboard is there already, it only has to go somewhere else.
      final isDone =
          start is ViewStart || start is DashboardStart && start.teamId == null;
      if (!isDone) begin(start);
    });
  }

  // --- Tabs ---------------------------------------------------------------

  /// The prototype that the tab shows instead of the editor.
  ViewStart? _viewed;

  void _view(ViewStart start) {
    _viewed = start;
    _origin = start.origin;
    _controller.open(start.document);
    final index = start.document.pages.indexWhere(
      (page) => page.id == start.pageId,
    );
    if (index >= 0) _controller.selectPage(index);
    _comments.attach(start.remote);
    _pollComments(on: start.remote != null);
  }

  @override
  void begin(TabStart start) => start is ViewStart
      ? setState(() => _view(start))
      : unawaited(
          _guard(() => _begin(start)).whenComplete(() {
            // It did not even get to loading.
            if (!mounted || _busy || _opening == null) return;
            setState(() => _opening = null);
            _syncTab();
          }),
        );

  Future<void> _begin(TabStart start) async {
    switch (start) {
      case DashboardStart(:final teamId, :final projectId):
        if (teamId != null) _dash.startAt(teamId, projectId: projectId);
      case NewFileStart():
        _show(blankDocument(tr('New File'), newId));
      case DemoStart():
        final data = await rootBundle.load('assets/demo.penpot');
        await _load(
          tr('Demo'),
          () => data.buffer.asUint8List(data.offsetInBytes, data.lengthInBytes),
          origin: tr('Demo'),
        );
      case DeviceFileStart(:final file):
        await _load(file.name, () => file.bytes, path: file.path);
      case ServerFileStart():
        await _openShared(start);
      case PackedStart(:final pack, :final isRescued):
        await _unpack(pack, isRescued: isRescued);
        if (isRescued && mounted && _controller.isDirty) {
          _notify(
            tr(
              'The app was not closed properly. Your unsaved changes are back.',
            ),
          );
        }
      case ViewStart():
        break;
    }
  }

  /// Goes on with a tab from another window, or from before a crash.
  Future<void> _unpack(TabPack pack, {bool isRescued = false}) async {
    final file = pack.file;
    final bytes = pack.bytes;
    if (bytes == null) {
      if (file != null) {
        await _dash.restore();
        return _openShared(
          ServerFileStart(
            file,
            origin: pack.origin,
            pageId: pack.pageId,
            account: pack.account,
          ),
        );
      }
      if (pack.path case final path?) {
        // The access from before the restart is gone.
        final file = await FileGateway.openAt(
          await _recent?.locate(path) ?? path,
        );
        if (!mounted) return;
        if (await _load(file.name, () => file.bytes, path: file.path)) {
          _showPage(pack.pageId);
        }
        return;
      }
      if (pack.teamId case final teamId?) {
        await _dash.restore();
        _dash.startAt(teamId, projectId: pack.projectId);
      }
      return;
    }
    final document = await PenpotPackage.read(bytes);
    if (!mounted) return;
    if (pack.isViewer) {
      if (file != null) await _dash.restore();
      final client = _online.client;
      if (!mounted) return;
      setState(() {
        _opening = null;
        _view(
          ViewStart(
            document: document,
            pageId: pack.pageId ?? '',
            boardId: pack.boardId,
            origin: pack.origin,
            remote: file == null || client == null
                ? null
                : RemoteDocument(
                    client: client,
                    file: file.remote,
                    document: document,
                  ),
          ),
        );
      });
      return _syncTab();
    }
    var path = pack.path;
    if (path != null && (isRescued || Documents.isSupported)) {
      // The access from before the restart is gone.
      path = await _recent?.locate(path) ?? path;
      if (!mounted) return;
    }
    _show(document, origin: pack.origin, path: path);
    if (pack.isEdited) _controller.openEdited(document);
    _showPage(pack.pageId);
    setState(() => _opening = null);
    _syncTab();
  }

  void _showPage(String? id) {
    final index = _controller.document?.pages.indexWhere(
      (page) => page.id == id,
    );
    if (index != null && index > 0) _controller.selectPage(index);
  }

  @override
  Future<TabPack?> pack() async {
    if (_busy) return null;
    PpTextField.commitActive();
    _controller.stopTextEditing();
    final document = _controller.document;
    if (document == null) {
      return TabPack(
        teamId: _dash.team?.id,
        projectId: _dash.project?.id,
        account: _online.current?.id,
      );
    }
    final viewed = _viewed;
    final remote = viewed == null ? _remoteFile : viewed.remote;
    final file = remote == null ? null : DashFile.of(remote.file);
    // The server has everything once it is saved there.
    if (viewed == null && file != null) {
      try {
        if (!await _handOver()) return null;
      } on ServerUnreachable catch (error) {
        _notify(error.message);
        return null;
      }
      return TabPack(
        title: document.name,
        origin: _origin,
        file: file,
        pageId: _controller.page?.id,
        account: _online.current?.id,
      );
    }
    return TabPack(
      title: document.name,
      path: _path,
      origin: _origin,
      account: _online.current?.id,
      bytes: await PenpotPackage.write(document),
      isEdited: viewed == null && _controller.isDirty,
      pageId: _controller.page?.id,
      boardId: viewed?.boardId,
      isViewer: viewed != null,
      file: file,
    );
  }

  @override
  Future<TabPack?> packUnsaved() async {
    final document = _controller.document;
    if (document == null || _viewed != null || !_controller.isDirty) {
      return null;
    }
    final remote = _remoteFile;
    if (remote != null && _offlineCopy != null) {
      final copy = _offlineCopy!..pageId = _controller.page?.id;
      try {
        await copy.write(mine: document);
        return TabPack(
          title: document.name,
          origin: _origin,
          isEdited: true,
          file: DashFile.of(remote.file),
          pageId: copy.pageId,
          account: _online.current?.id,
        );
      } on Object catch (error) {
        debugPrint('Offline file: $error');
      }
    }
    // Without its server, a file from there goes on as a copy on the device.
    return TabPack(
      title: document.name,
      path: _path,
      origin: _remote == null ? _origin : null,
      bytes: await PenpotPackage.write(document),
      isEdited: true,
      pageId: _controller.page?.id,
      account: _online.current?.id,
    );
  }

  @override
  TabPack? packPlace() {
    final document = _controller.document;
    final file = _remoteFile?.file;
    if (document == null || _viewed != null || file == null && _path == null) {
      return null;
    }
    return TabPack(
      title: document.name,
      path: file == null ? _path : null,
      origin: file == null ? null : _origin,
      file: file == null ? null : DashFile.of(file),
      pageId: _controller.page?.id,
      account: _online.current?.id,
      isPlace: true,
    );
  }

  @override
  Object? get unsaved =>
      _viewed == null && _controller.isDirty ? _controller.document : null;

  @override
  bool get savesItself =>
      _remote != null && _sync.savesItself && !_sync.isOffline;

  @override
  void tell(String text) {
    if (mounted) _notify(text);
  }

  @override
  Future<void> keepCopy() => _refreshCopy();

  /// Shows [start] here if the tab has no file yet, otherwise in a new one.
  /// What is open already only comes to the front.
  Future<void> _goTo(TabStart start) async {
    if (_tabs.at(start.place) case final tab?) {
      _tabs.select(tab);
      if (start is ViewStart || start is ServerFileStart && start.hasGoal) {
        tab.view?.begin(start);
      }
      return;
    }
    // Every window has its own viewer.
    if (start is! ViewStart &&
        (await widget.window.showElsewhere(start.place) || !mounted)) {
      return;
    }
    if (_controller.document == null) return _begin(start);
    _tabs.open(start, from: widget.tab);
  }

  /// Name for the bar as long as no file is open.
  String get _dashTitle => switch (_dash.section) {
    DashSection.project => _dash.project?.title ?? tr('Projects'),
    DashSection.projects => tr('Projects'),
    DashSection.device => tr('On this device'),
    DashSection.libraries => tr('Libraries'),
    DashSection.fonts => tr('Fonts'),
    _ => tr('Dashboard'),
  };

  /// The window cannot take anything while it builds the tab.
  bool _isBuilt = false;

  void _syncTab() {
    if (!mounted || !_isBuilt) return;
    final file = _controller.document?.name ?? _opening?.name;
    widget.tab.show(
      file: file,
      title: file ?? _dashTitle,
      // The viewer only has a copy, nobody saves that.
      isEdited: _viewed == null && _controller.isDirty,
      place:
          _viewed?.place ??
          (_opening != null
              ? _opening!.place
              : _remoteFile != null
              ? ServerFileStart.placeOf(
                  _remoteFile!.file.id,
                  _online.current?.id,
                )
              : _path != null
              ? DeviceFileStart.placeOf(_path!)
              : null),
    );
  }

  /// What had the keyboard when another tab came to the front.
  FocusNode? _focused;

  @override
  void rest() {
    final focused = FocusManager.instance.primaryFocus;
    final context = focused?.context;
    _focused =
        context != null &&
            context.mounted &&
            identical(TabScope.tabOf(context), widget.tab)
        ? focused
        : null;
    PpTextField.commitActive();
    _controller
      ..stopTextEditing()
      ..cancelInteraction();
  }

  @override
  void wake() {
    final focused = _focused;
    _focused = null;
    if (focused != null &&
        (focused.context?.mounted ?? false) &&
        focused.canRequestFocus) {
      focused.requestFocus();
    } else if (_isFront && _viewed == null) {
      _canvasFocus.requestFocus();
    }
  }

  @override
  void release() => _renderer.release();

  @override
  void shed({required bool isSeen}) =>
      isSeen ? _renderer.trim() : _renderer.release(images: true);

  @override
  Future<bool> mayClose() async => _viewed != null || await _mayClose();

  /// The fonts of all tabs come from here, so it can be one from a team of
  /// another account.
  /// The server of this tab comes first.
  Set<PenpotClient> get _clients => {
    ?_online.client,
    for (final account in _online.accounts.all) account.client,
  };

  Set<Uri> _servers() => {for (final client in _clients) client.server};

  Future<Uint8List> _fetchFont(String fileId) async {
    PenpotServerException? problem;
    for (final client in _clients) {
      try {
        return await client.asset(fileId);
      } on PenpotServerException catch (error) {
        problem ??= error;
      }
    }
    throw problem ?? ServerUnreachable();
  }

  void _onSettings() {
    // The settings are only read shortly after the start.
    final saved = _settings.recentColors;
    if (saved.isNotEmpty && RecentColors.instance.value.isEmpty) {
      RecentColors.instance.value = saved;
    }
    setState(() {});
  }

  void _onRecentColors() =>
      _settings.recentColors = RecentColors.instance.value;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final colors = PpTheme.of(context).colors;
    final isOther = !identical(colors, _shownColors);
    _shownColors = colors;
    _colors = colors;
    if (isOther) {
      _plugins?.session?.emit(
        'themechange',
        () => colors.isDark ? 'dark' : 'light',
      );
    }
    _isFront = ModalRoute.isCurrentOf(context) ?? true;
  }

  late PpColors _colors;
  PpColors? _shownColors;

  /// No dialog lies above it.
  bool _isFront = true;

  late final EditorTools _tools = EditorTools(
    _controller,
    render: (page, area, {shapeId, required scale}) async {
      final shapes = shapeId == null
          ? page.root.children.map((id) => page[id]).nonNulls
          : [?page[shapeId]];
      await _awaitFonts(page, shapes);
      return _renderer.renderPng(page, area, shapeId: shapeId, scale: scale);
    },
    onChange: (text) {
      if (mounted) _notify(text);
    },
  );

  @override
  List<McpTool> get tools => _tools.tools;

  /// A comment that was started belongs to its tool.
  void _syncComments() {
    // In the prototype viewer, one comments without a tool.
    if (_isFront &&
        _controller.tool != EditorTool.comment &&
        _comments.draft != null) {
      _comments.close();
    }
  }

  void _syncRenderer() {
    final document = _controller.document;
    if (document != null) _renderer.attach(document);
  }

  @override
  void dispose() {
    _messageTimer?.cancel();
    _commentTimer?.cancel();
    _copyTimer?.cancel();
    _online.removeListener(_onLogin);
    _plugins?.dispose();
    _versions.dispose();
    _dash
      ..removeListener(_syncTab)
      ..dispose();
    _libraries
      ..removeListener(_onSync)
      ..dispose();
    _sync
      ..removeListener(_onSync)
      ..dispose();
    if (identical(widget.tab.view, this)) widget.tab.view = null;
    _settings.removeListener(_onSettings);
    RecentColors.instance.removeListener(_onRecentColors);
    _controller
      ..removeListener(_syncRenderer)
      ..removeListener(_syncComments)
      ..removeListener(_syncPlugins)
      ..removeListener(_syncTab)
      ..shownAsset.removeListener(_onShownAsset);
    _comments.dispose();
    if (widget.controller == null) _controller.dispose();
    widget.fonts?.removeListener(_onFonts);
    _search.dispose();
    _renderer.dispose();
    _canvasFocus.dispose();
    super.dispose();
  }

  // --- Files --------------------------------------------------------------

  void _notify(String text) {
    _messageTimer?.cancel();
    setState(() {
      _message = text;
      _isProgress = false;
    });
    _messageTimer = Timer(const Duration(seconds: 5), () {
      if (mounted) setState(() => _message = null);
    });
  }

  /// Like [_notify], but [text] stays until what is running is done.
  void _progress(String text) {
    _notify(text);
    if (!_busy) return;
    _messageTimer?.cancel();
    setState(() => _isProgress = true);
  }

  void _endProgress() {
    if (!mounted || !_isProgress) return;
    setState(() {
      _message = null;
      _isProgress = false;
    });
  }

  Future<void> _guard(Future<void> Function() action) async {
    if (_busy) return;
    final work = Object();
    setState(() => _work = work);
    // Nobody waits for it any more after canceling.
    void report(String text) {
      if (mounted && identical(work, _work)) _notify(text);
    }

    try {
      await action();
    } on PenpotFormatException catch (error) {
      report(error.message);
    } on PenpotServerException catch (error) {
      report(error.message);
    } on Object catch (error, stack) {
      debugPrintStack(stackTrace: stack, label: '$error');
      report(tr('This did not work: {0}', [error]));
    } finally {
      if (mounted && identical(work, _work)) {
        _endProgress();
        setState(() => _work = null);
      }
    }
  }

  void _cancelOpening() {
    final place = _opening?.place;
    setState(() {
      _opening = null;
      _work = null;
    });
    // A tab that was only there for this file.
    if (_controller.document == null &&
        place != null &&
        place == widget.tab.start.place) {
      _tabs.remove(widget.tab);
    }
    _syncTab();
  }

  Future<void> _open() => _guard(() async {
    final file = await FileGateway.open();
    if (file != null) await _goTo(DeviceFileStart(file));
  });

  Future<void> _openRecent(String path) => _guard(() async {
    final recent = _recent!;
    final now = await recent.locate(path);
    if (_tabs.showAt(DeviceFileStart.placeOf(now))) return;
    final OpenedFile file;
    try {
      file = await FileGateway.openAt(now);
    } on FileSystemException catch (error) {
      final name = recent.labelOf(path);
      await recent.remove(path);
      return _notify(
        error is PathNotFoundException
            ? tr('“{0}” is no longer there.', [name])
            : tr(
                '“{0}” can no longer be opened this way. Use “Open file” '
                'instead.',
                [name],
              ),
      );
    }
    if (now != path) await recent.remove(path);
    await _goTo(DeviceFileStart(OpenedFile(file.name, file.bytes, path: now)));
  });

  static const List<String> _graphicEndings = [
    '.png',
    '.jpg',
    '.jpeg',
    '.gif',
    '.webp',
    '.svg',
  ];

  /// What [_openAll] is working on. Someone may click a file more than twice.
  final Set<String> _arriving = {};

  Future<void> _openAll(
    Iterable<String> paths,
    FutureOr<void> Function(TabStart start) open,
  ) async {
    for (final path in paths) {
      if (_tabs.showAt(DeviceFileStart.placeOf(path)) || !_arriving.add(path)) {
        continue;
      }
      try {
        final start = DeviceFileStart(await FileGateway.openAt(path));
        if (mounted) await open(start);
      } on FileSystemException catch (error) {
        // The others can still open.
        if (mounted) _notify(tr('This did not work: {0}', [error]));
      } finally {
        _arriving.remove(path);
      }
    }
  }

  /// Files from the system: open Penpot files, put images and SVG at the
  /// position [at] in the window.
  @override
  void receive(List<String> paths, Offset? at) {
    bool ends(String path, List<String> endings) =>
        endings.any(path.toLowerCase().endsWith);
    final design = paths.where(
      (path) =>
          ends(path, const ['.penpot']) ||
          // Apps on tablets do not always tell the name, and a download can end
          // in .zip there. Reading it shows what it is.
          at == null && Documents.isSupported && !ends(path, _graphicEndings),
    );
    // Dragged onto a project or its page, it gets in there.
    final project = at == null || _controller.document != null
        ? null
        : DashDropZone.projectAt(context, at) ?? _dash.project;
    if (design.isNotEmpty && project != null && _dash.canEdit) {
      unawaited(
        _guard(
          () async => _import(project, [
            for (final path in design) await FileGateway.openAt(path),
          ]),
        ),
      );
      return;
    }
    if (design.isNotEmpty) {
      // This tab may still be loading something, and nothing must get lost.
      // Files from the system then get tabs of their own right away.
      unawaited(
        _busy
            ? _openAll(design, (start) => _tabs.open(start, from: widget.tab))
            : _guard(() => _openAll(design, _goTo)),
      );
      return;
    }
    final graphics = paths.where((path) => ends(path, _graphicEndings));
    if (graphics.isEmpty) {
      // The command line can contain switches too.
      if (at != null) {
        _notify(tr('.penpot files, images and SVG work here.'));
      }
      return;
    }
    if (_controller.document == null) {
      return _notify(tr('Open a file first, then you can drop images.'));
    }
    unawaited(
      _guard(() async => _place(await FileGateway.graphicsAt(graphics), at)),
    );
  }

  /// Puts [files] at the position [at] in the window, otherwise in the middle.
  void _place(
    ({List<ImageAsset> images, List<SvgFile> svgs}) files, [
    Offset? at,
  ]) {
    final viewport = _viewport.currentState;
    final box = _viewport.currentContext?.findRenderObject() as RenderBox?;
    if (viewport == null || box == null || _controller.isReadOnly) return;
    final local = at == null ? null : box.globalToLocal(at);
    final center = local != null && box.size.contains(local)
        ? viewport.toWorld(local)
        : viewport.visibleRect.center;
    _controller.insertImages(files.images, center);
    for (final svg in files.svgs) {
      _run(() => _controller.insertSvg(svg, center));
    }
    _canvasFocus.requestFocus();
  }

  // --- Penpot server ------------------------------------------------------

  /// Main menu at the top left, structured like the one in Penpot.
  List<MenuEntry> _mainMenu() {
    const command = MenuEntry.command;
    return [
      MenuEntry.group(tr('File'), _fileMenu()),
      MenuEntry.group(tr('Edit'), [
        MenuEntry(tr('Select all'), _selectAll, keys: command('A')),
        ..._searchEntries(),
        if (_mayEdit) ..._undoEntries(),
      ]),
      MenuEntry.group(tr('View'), _viewEntries()),
      MenuEntry.group(tr('Preferences'), [
        _scaleEntry(),
        ..._snapEntries(),
        ..._profileEntries(),
      ]),
      if (_plugins != null) MenuEntry.group(tr('Plugins'), _pluginMenu()),
      MenuEntry.group(tr('Help & info'), _helpMenu()),
      if (_server != null)
        MenuEntry(
          tr('MCP server'),
          () => setState(() => _showConnect = !_showConnect),
          gap: true,
        ),
    ];
  }

  List<MenuEntry> _viewEntries() {
    const command = MenuEntry.command;
    return [
      MenuEntry(
        _showRulers ? tr('Hide rulers') : tr('Show rulers'),
        _toggleRulers,
        keys: command('⇧R'),
      ),
      MenuEntry(
        _showGuides ? tr('Hide guides') : tr('Show guides'),
        _toggleGuides,
        keys: command("'"),
      ),
      MenuEntry(
        _controller.shows(ViewFlag.lockedGuides)
            ? tr('Unlock guides')
            : tr('Lock guides'),
        () => _controller.toggleView(ViewFlag.lockedGuides),
      ),
      MenuEntry(
        _settings.comments ? tr('Hide comments') : tr('Show comments'),
        _toggleCommentVisibility,
        keys: command('⇧C'),
      ),
      if (!_controller.isReadOnly)
        for (final (kind, show, hide, key) in [
          (
            PaletteKind.colors,
            tr('Show color palette'),
            tr('Hide color palette'),
            'P',
          ),
          (
            PaletteKind.typographies,
            tr('Show fonts palette'),
            tr('Hide fonts palette'),
            'T',
          ),
        ])
          MenuEntry(
            _palette == kind && !_hidesPalettes ? hide : show,
            () => _togglePalette(kind),
            keys: MenuEntry.option(key),
          ),
      MenuEntry(
        _controller.shows(ViewFlag.boardNames)
            ? tr('Hide board names')
            : tr('Show board names'),
        _toggleBoardNames,
      ),
      MenuEntry(
        _controller.shows(ViewFlag.pixelGrid)
            ? tr('Hide pixel grid')
            : tr('Show pixel grid'),
        () => _controller.toggleView(ViewFlag.pixelGrid),
        keys: '⇧,',
      ),
      _interfaceEntry(),
    ];
  }

  MenuEntry _scaleEntry() => MenuEntry(
    _controller.scalesContent
        ? tr('Disable proportional scale')
        : tr('Enable proportional scale'),
    _toggleScaling,
    keys: 'K',
  );

  List<MenuEntry> _profileEntries() => [
    MenuEntry(
      tr('Nudge amount'),
      () => unawaited(askForNudge(context, _settings)),
      gap: true,
    ),
    MenuEntry(
      tr('Language'),
      () => unawaited(askForLanguage(context, _settings)),
    ),
    MenuEntry(
      _settings.theme.switchLabel,
      _toggleTheme,
      keys: MenuEntry.option('M'),
    ),
  ];

  List<MenuEntry> _snapEntries() {
    const command = MenuEntry.command;
    return [
      _snapEntry(
        ViewFlag.snapToRulerGuides,
        tr('Snap to ruler guides'),
        tr('Disable snap to ruler guides'),
        command('⇧G'),
      ),
      _snapEntry(
        ViewFlag.snapToGuides,
        tr('Snap to guides'),
        tr('Disable snap to guides'),
        command("⇧'"),
      ),
      _snapEntry(
        ViewFlag.alignment,
        tr('Enable dynamic alignment'),
        tr('Disable dynamic alignment'),
        command(r'\'),
      ),
      _snapEntry(
        ViewFlag.snapToPixels,
        tr('Enable snap to pixel'),
        tr('Disable snap to pixel'),
        ',',
      ),
    ];
  }

  MenuEntry _snapEntry(ViewFlag flag, String on, String off, String keys) =>
      MenuEntry(
        _controller.shows(flag) ? off : on,
        () => _controller.toggleView(flag),
        keys: keys,
      );

  List<MenuEntry> _zoomMenu() {
    final viewport = _viewport.currentState;
    return [
      MenuEntry(tr('Zoom in'), () => viewport?.zoomBy(1.3), keys: '+'),
      MenuEntry(tr('Zoom out'), () => viewport?.zoomBy(1 / 1.3), keys: '-'),
      MenuEntry(tr('Reset zoom'), () => viewport?.zoomTo(1), keys: '⇧0'),
      MenuEntry(tr('Zoom to fit all'), () => viewport?.zoomToFit(), keys: '⇧1'),
      MenuEntry(
        tr('Zoom to selected'),
        () => viewport?.zoomToSelection(),
        keys: '⇧2',
        enabled: _controller.selection.isNotEmpty,
      ),
    ];
  }

  /// The same as a menu below the number in the header.
  List<MenuEntry> _zoomPanel() => [
    MenuEntry.bar(
      tr('Zoom'),
      (context) => ZoomBar(
        listenable: _controller.camera,
        zoom: () => _controller.camera.value.zoom,
        onZoom: (factor) => _viewport.currentState?.zoomBy(factor),
        onReset: () => _viewport.currentState?.zoomTo(1),
      ),
    ),
    ..._zoomMenu().skip(3),
  ];

  void _toggleRulers() {
    _controller.toggleView(ViewFlag.rulers);
    _settings.rulers = _showRulers;
  }

  void _toggleBoardNames() {
    _controller.toggleView(ViewFlag.boardNames);
    _settings.boardNames = _controller.shows(ViewFlag.boardNames);
  }

  void _toggleTheme() => _settings.theme = _settings.theme.next;

  void _toggleGuides() => _controller.toggleView(ViewFlag.guides);

  bool get _showRulers => _controller.shows(ViewFlag.rulers);

  bool get _showGuides => _controller.shows(ViewFlag.guides);

  void _togglePanels() => setState(() {
    final show = !_showLeft && !_showRight;
    _showLeft = show;
    _showRight = show;
  });

  // --- Dashboard ------------------------------------------------------------

  /// Shows the projects on the server, after logging in if necessary.
  Future<void> _openRemote() => _guard(() async {
    if (!await logIn(context, _online)) return;
    if (_controller.document != null) {
      _tabs.open(const DashboardStart(), from: widget.tab);
      return;
    }
    if (_dash.section != DashSection.projects) _dash.go(DashSection.projects);
  });

  /// Closes the file, like the logo in Penpot.
  Future<void> _toDashboard() => _guard(() async {
    final isRemote = _remoteFile != null && _dash.isConnected;
    if (!await _mayClose()) return;
    _close();
    _dash.go(isRemote ? DashSection.projects : DashSection.device);
  });

  /// Shows the dashboard in a tab of its own, with the files of a project if
  /// given.
  void _openProject(String? projectId) => _tabs.open(
    DashboardStart(teamId: _remoteFile?.file.teamId, projectId: projectId),
    from: widget.tab,
  );

  /// Like [_mayLeave]. What is saved by itself anyway goes to the server
  /// without asking.
  Future<bool> _mayClose() async {
    PpTextField.commitActive();
    _controller.stopTextEditing();
    if (!_controller.isDirty ||
        !_sync.savesItself ||
        !(_remoteFile?.isAgreed ?? false)) {
      if (!await _mayLeave()) return false;
    } else {
      try {
        if (!await _handOver(isClosed: true)) return false;
      } on ServerUnreachable {
        // Nothing can be kept here, so someone has to decide.
        if (!await _mayLeave()) return false;
      }
    }
    // Someone may want to go on with it on the way.
    if (!_controller.isDirty) unawaited(_refreshCopy());
    return true;
  }

  /// Brings unsaved changes to the server, or to a place on this device where
  /// they wait for it. `false` if that was not wanted.
  Future<bool> _handOver({bool isClosed = false}) async {
    final remote = _remoteFile;
    if (remote == null) return false;
    PpTextField.commitActive();
    _controller.stopTextEditing();
    if (!_controller.isDirty) return true;
    if (_sync.isOffline && await _keepChanges(isClosed: isClosed)) return true;
    try {
      // Saved as a copy, it is a different file.
      return await _updateRemote(remote) && identical(remote, _remoteFile);
    } on ServerUnreachable {
      if (await _keepChanges(isClosed: isClosed)) return true;
      rethrow;
    } on PenpotServerException catch (error) {
      _notify(error.message);
      return false;
    }
  }

  /// Someone has logged in again, or out.
  void _onLogin() {
    final remote = _remoteFile;
    final account = _online.current;
    if (remote == null || _owner == null) return;
    if (account?.id != _owner) {
      // Nothing of it stays here, see `OfflineFiles.forget`.
      _offlineCopy = null;
      return;
    }
    _offlineCopy ??= widget.offline?.copyOf(
      remote,
      account: account,
      origin: _origin,
    );
    _sync.renew(account!.client);
  }

  void _close() {
    _search.close();
    _origin = null;
    _remote = null;
    _path = null;
    _controller.close();
    _showRightTab(_RightTab.design);
    _syncTab();
  }

  /// Picture for a team or the account.
  Future<void> _choosePhoto(
    Future<void> Function(Uint8List bytes, String type) use,
  ) => _guard(() async {
    final images = await FileGateway.openImages(multiple: false);
    if (images.isEmpty) return;
    final image = images.single;
    // Penpot does not accept more in this place.
    if (!const {'image/png', 'image/jpeg'}.contains(image.mimeType)) {
      throw PenpotFormatException(tr('Only a PNG or JPEG image works here.'));
    }
    await use(image.bytes, image.mimeType);
  });

  late final DashboardActions _dashActions = DashboardActions(
    open: (file) => _guard(() => _goTo(_startOf(file))),
    openInTab: (file) {
      final start = _startOf(file);
      if (!_tabs.showAt(start.place)) _tabs.open(start, from: widget.tab);
    },
    openProject: (project) => _tabs.open(
      DashboardStart(teamId: _dash.team?.id, projectId: project.id),
      from: widget.tab,
    ),
    openThread: (thread) => _guard(
      () => _goTo(
        ServerFileStart(
          DashFile(
            id: thread.fileId,
            name: thread.fileName,
            projectId: thread.projectId,
            teamId: thread.teamId,
            modified: null,
            revision: (revn: 0, vern: 0),
            isShared: false,
          ),
          origin: _dash.nameOf(thread.projectId),
          pageId: thread.pageId,
          thread: thread,
          account: _online.current?.id,
        ),
      ),
    ),
    create: (project) => _guard(() async {
      final file = await _dash.createFile(project);
      if (file != null) await _goTo(_startOf(file));
    }),
    import: (project) =>
        _guard(() async => _import(project, await FileGateway.openPackages())),
    download: (files) => _guard(() async {
      for (final file in files) {
        _progress(tr('Loading “{0}”…', [file.name]));
        final bytes = await _online.client!.download(file.id);
        _endProgress();
        final path = await FileGateway.save(file.name, bytes);
        if (path == null) return;
        _notify(tr('Saved: {0}', [FileGateway.shown(path)]));
      }
    }),
    addFonts: () => _guard(() async {
      _dash.addFonts([
        for (final file in await FileGateway.openFonts())
          (file.name, file.bytes),
      ]);
    }),
    downloadFont: (font) => _guard(() async {
      final file = await _online.client!.teamFontFile(font);
      final path = await FileGateway.saveAs(file.name, file.bytes);
      if (path != null) _notify(tr('Saved: {0}', [FileGateway.shown(path)]));
    }),
    choosePhoto: (team) =>
        _choosePhoto((bytes, type) => _dash.setTeamPhoto(team, bytes, type)),
    chooseAccountPhoto: () => _choosePhoto(_dash.setAccountPhoto),
    logIn: () => _guard(() => logIn(context, _online)),
    addAccount: () => _guard(() => addAccount(context, _online)),
    useAccount: (account) => _guard(() async {
      try {
        await _online.switchTo(account);
      } on ServerUnreachable {
        rethrow;
      } on PenpotServerException catch (error) {
        // Its login is over. The rest is known already.
        if (!mounted) return;
        await addAccount(
          context,
          _online,
          again: account,
          reason: error.message,
        );
      }
    }),
  );

  Future<void> _import(DashProject project, List<OpenedFile> files) async {
    if (files.isEmpty || !mounted) return;
    final ending = RegExp(r'\.(penpot|zip)$', caseSensitive: false);
    await showImportDialog(
      context,
      desk: _dash,
      project: project,
      packages: [
        for (final file in files)
          ImportPackage(file.name.replaceFirst(ending, ''), file.bytes),
      ],
    );
  }

  ServerFileStart _startOf(DashFile file) => ServerFileStart(
    file,
    origin: _dash.nameOf(file.projectId),
    account: _online.current?.id,
  );

  Future<void> _openShared(ServerFileStart start) async {
    final file = start.file;
    if (_remoteFile?.file.id == file.id) return _showGoal(start);
    await widget.offline?.load();
    if (!mounted) return;
    final kept = widget.offline?.find(
      start.account ?? _online.current?.id,
      file.id,
    );
    if (_online.client == null && kept != null) {
      await _online.goOn(kept.account);
      if (!mounted) return;
    }
    final client = _online.client;
    if (client == null) {
      return _notify(
        tr('Please sign in again first, with “Open from server”.'),
      );
    }
    final project = start.origin ?? _dash.nameOf(file.projectId);
    // The dashboard knows what one may do in the team of the file.
    if (_dash.team?.id != file.teamId) _dash.startAt(file.teamId);
    // What the server does not have yet goes on where it was.
    if (kept != null && kept.hasChanges && await _openKept(start, kept)) return;
    if (!mounted) return;
    var now = file;
    Uint8List? bytes;
    final bool isOpen;
    try {
      isOpen = await _load(file.name, () async {
        // The list can be a while old, but the state in it has to be right.
        final fresh = await client.filesOf(file.projectId, teamId: file.teamId);
        now = fresh.where((other) => other.id == file.id).firstOrNull ?? file;
        return bytes = await client.download(file.id);
      }, origin: project ?? client.server.host);
    } on ServerUnreachable {
      if (kept == null ||
          !mounted ||
          !await _openKept(start, kept, isOffline: true)) {
        rethrow;
      }
      return;
    }
    if (!isOpen) return;
    if (_controller.document case final document? when mounted) {
      _remote = RemoteDocument(
        client: client,
        file: now.remote,
        document: document,
      );
      unawaited(_refreshCopy(bytes: bytes));
      setState(() => _message = null);
      _showPage(start.pageId);
      _showGoal(start);
    }
  }

  /// Opens the copy [kept] on this device, with [isOffline] because the server
  /// cannot be reached. `false` if it is broken.
  Future<bool> _openKept(
    ServerFileStart start,
    OfflineFile kept, {
    bool isOffline = false,
  }) async {
    final offline = widget.offline;
    final client = _online.client;
    if (offline == null || client == null) return false;
    OfflineContent? content;
    final isOpen = await _loadDocument(kept.name, (_) async {
      content = await offline.read(kept);
      return content?.mine ?? content?.stand.base;
    }, origin: start.origin ?? kept.origin ?? client.server.host);
    if (!mounted) return true;
    final found = content;
    if (found == null) return false;
    // Someone has canceled that.
    if (!isOpen) return true;
    final OfflineContent(:stand, :mine) = found;
    if (mine != null) _controller.openEdited(mine);
    // Offline, the dashboard does not know what one may do in the team.
    _mayEdit = kept.mayEdit;
    _remote = RemoteDocument.kept(
      client: client,
      file: kept.file.remote,
      stand: stand,
    );
    _offlineCopy?.resume(kept, found);
    // From now on, this tab sends the changes.
    if (mine != null && kept.isClosed) {
      unawaited(
        _offlineCopy
            ?.write(mine: mine)
            .catchError((Object error) => debugPrint('Offline file: $error')),
      );
    }
    _sync.resume(isOffline: isOffline);
    if (!isOffline) setState(() => _message = null);
    _showPage(start.pageId ?? kept.pageId);
    _showGoal(start);
    return true;
  }

  void _showGoal(ServerFileStart start) {
    if (start.thread case final thread?) {
      if (!_isCommenting) _toggleComments();
      return _showComment(thread);
    }
    _showComponent(start);
  }

  void _showComponent(ServerFileStart start) {
    final id = start.componentId;
    if (id == null) return;
    final item = _controller.library.components
        .where((item) => item.id == id)
        .firstOrNull;
    if (item == null) return;
    _controller.showMainOf(item);
    afterFrame(() => _viewport.currentState?.zoomToSelection());
  }

  /// Opens the library [fileId] from the server in a tab of its own, as in
  /// Penpot. Its pages in this document are a copy. `false` if the team does
  /// not have it any more.
  Future<bool> _openLibraryFile(String fileId, {String? componentId}) async {
    final remote = _remoteFile;
    if (remote == null) return false;
    try {
      final files = await remote.client.librariesIn(remote.file.teamId);
      final file = files.where((file) => file.id == fileId).firstOrNull;
      if (file == null || !mounted) return false;
      await _goTo(
        ServerFileStart(
          file,
          origin: _dash.nameOf(file.projectId),
          componentId: componentId,
          account: _online.current?.id,
        ),
      );
      return true;
    } on PenpotServerException catch (error) {
      debugPrint('Library: ${error.message}');
      return false;
    }
  }

  /// Draws a thumbnail, twice as fine as the tiles are wide.
  Future<Uint8List?> _drawThumbnail(ThumbnailSource source) async {
    final (:document, :area) = source;
    final page = document.pages.single;
    await _awaitFonts(page, page.root.children.map((id) => page[id]).nonNulls);
    final renderer = DartUiRenderer()..attach(document);
    try {
      return await renderer.renderPng(page, area, scale: 504 / area.width);
    } finally {
      renderer.dispose();
    }
  }

  /// Transfers the changes to the opened file on the server. If that is not
  /// possible, the way through a new one remains. `false` when canceled.
  Future<bool> _updateRemote(
    RemoteDocument remote, {
    bool isConfirmed = false,
  }) async {
    final document = _controller.document!;
    final client = _online.client;
    if (client == null || client.server != remote.client.server) {
      _notify(tr('Please sign in again first, with “Open from server”.'));
      return false;
    }
    remote.client = client;
    final name = document.name;
    if (!remote.differs(document)) {
      _controller.markSaved();
      _settleCopy();
      _notify(tr('“{0}” is up to date on the server.', [name]));
      return true;
    }
    final blockers = remote.blockersIn(document);
    if (blockers.isNotEmpty) {
      return _offerCopy(
        tr('Only possible as a new file'),
        tr(
          'You have also changed: {0}. The editor cannot change this in a '
          'file on the server yet.',
          [blockers.join(', ')],
        ),
      );
    }
    if (!remote.isAgreed && !isConfirmed) {
      final choice = await askAboutRemote(
        context,
        title: tr('Change the file on the server?'),
        text: RemoteDocument.question(name),
        update: tr('Change file'),
      );
      if (choice == null) return false;
      if (choice == RemoteChoice.copy) return _uploadCopy();
    }
    final approved = _controller.libraries.approved;
    final asked = remote.librariesIn(document).difference(approved);
    if (asked.isNotEmpty) {
      if (!await _mayChange(asked)) return false;
      approved.addAll(asked);
    }
    final before = remote.base;
    try {
      await remote.save(document, onProgress: _progress, approved: approved);
    } on RemoteConflict {
      if (!_sync.savesItself) return _mergeAndUpdate(remote);
      await _sync.reload();
      return _updateRemote(remote, isConfirmed: true);
    } on RemoteRejection catch (error) {
      return _offerCopy(tr('Rejected by the server'), error.message);
    } on ServerUnreachable {
      // Once it is back, nobody has to be asked again.
      remote.agree();
      rethrow;
    }
    _settleCopy();
    unawaited(_comments.follow(before, document));
    _libraries.saved();
    // What was changed in the meantime is not up there yet.
    if (identical(_controller.document, document)) _controller.markSaved();
    _notify(tr('“{0}” has been saved on the server.', [name]));
    _sync.saved();
    return true;
  }

  /// Brings unsaved changes to the server before it is about the whole file
  /// there. `false` if that was not possible or not wanted.
  Future<bool> _persist() async {
    final remote = _remoteFile;
    if (remote == null) return false;
    PpTextField.commitActive();
    _controller.stopTextEditing();
    if (!_controller.isDirty) return true;
    try {
      // Saved as a copy, it is a different file.
      return await _updateRemote(remote) && identical(remote, _remoteFile);
    } on PenpotServerException catch (error) {
      _notify(error.message);
      return false;
    }
  }

  void _previewVersion(FileVersion version) {
    _controller
      ..stopTextEditing()
      ..cancelInteraction();
    unawaited(
      Navigator.of(context).push<void>(
        PageRouteBuilder(
          transitionDuration: Duration.zero,
          reverseTransitionDuration: Duration.zero,
          pageBuilder: (context, _, _) => VersionViewer(
            desk: _versions,
            people: _comments,
            version: version,
            origin: _origin ?? tr('On this device'),
            pageId: _controller.page?.id,
            showRulers: _showRulers,
            onOpened: (document) => unawaited(widget.fonts?.collect(document)),
            onRestore: (version) => _restoreVersion(version, viewer: context),
            onClose: () => Navigator.of(context).pop(),
          ),
        ),
      ),
    );
  }

  /// Asks and restores [version] of the file. [viewer] may be showing it right
  /// now.
  Future<void> _restoreVersion(
    FileVersion version, {
    BuildContext? viewer,
  }) async {
    final agreed = await askToAgree(
      viewer ?? context,
      title: tr('Restore version'),
      text: tr(
        'Do you want to restore “{0}”? This applies to everyone who works '
        'on the file. Its current state is kept as an autosaved version.',
        [version.title],
      ),
      label: tr('Restore'),
    );
    if (!agreed || !mounted) return;
    if (viewer != null && viewer.mounted) Navigator.of(viewer).pop();
    await _guard(() async {
      _progress(tr('Restoring “{0}”…', [version.title]));
      if (!await _versions.restore(version) || !mounted) return;
      setState(() => _showHistory = false);
      _notify(tr('“{0}” has been restored.', [version.title]));
    });
  }

  /// Asks whether changes to the shared libraries [ids] may go to the server.
  Future<bool> _mayChange(Set<String> ids) async {
    final document = _controller.document;
    if (!mounted || document == null) return false;
    final names = [
      for (final id in ids) tr('“{0}”', [document.fileName(id)]),
    ];
    return askToAgree(
      context,
      title: ids.length == 1
          ? tr('Change shared library?')
          : tr('Change shared libraries?'),
      text: tr(
        'You have also changed {0}. This may affect other files that use '
        '{1}. Before that, the version “{2}” is created there.',
        [
          names.join(', '),
          ids.length == 1 ? tr('this library') : tr('these libraries'),
          RemoteDocument.versionLabel,
        ],
      ),
      label: tr('Save'),
    );
  }

  /// There is a different state by now. Asks whether both should be merged and
  /// then saves.
  Future<bool> _mergeAndUpdate(RemoteDocument remote) async {
    if (!mounted) return false;
    final choice = await askAboutRemote(
      context,
      title: tr('Changed on the server'),
      text: tr(
        'Somebody else has saved “{0}” in the meantime. The editor can '
        'take over these changes and save yours with them. If both of you '
        'changed the same thing, your version applies.',
        [_controller.document!.name],
      ),
      update: tr('Merge'),
    );
    if (choice == null) return false;
    if (choice == RemoteChoice.copy) return _uploadCopy();
    await _sync.reload();
    return _updateRemote(remote, isConfirmed: true);
  }

  Future<void> _takeNews() => _guard(() async {
    PpTextField.commitActive();
    _controller.stopTextEditing();
    await _sync.reload();
    _notify(tr('The new state from the server has been applied.'));
  });

  void _toggleAutoSave() {
    final savesItself = _settings.autoSave = !_settings.autoSave;
    _sync.savesItself = savesItself;
    _notify(
      savesItself
          ? tr(
              'The editor saves files on the server by itself once you have '
              'confirmed it one time.',
            )
          : tr('The editor now only saves files on the server on request.'),
    );
  }

  Future<bool> _offerCopy(String title, String text) async {
    if (!mounted) return false;
    final choice = await askAboutRemote(
      context,
      title: title,
      text: text,
      update: null,
    );
    return choice == RemoteChoice.copy && await _uploadCopy();
  }

  Future<void> _saveRemote() => _guard(_uploadCopy);

  /// Stores the open document as a new file on the server. `false` when
  /// canceled.
  Future<bool> _uploadCopy() async {
    PpTextField.commitActive();
    _controller.stopTextEditing();
    final document = _controller.document!;
    final files = {for (final page in document.pages) page.fileId};
    final project = await pickRemoteProject(
      context,
      _online,
      name: document.name,
      libraries: files.length - 1,
    );
    if (project == null) return false;
    _progress(tr('Uploading “{0}”…', [document.name]));
    final client = _online.client!;
    final ids = await client.upload(
      projectId: project.id,
      name: document.name,
      bytes: await PenpotPackage.write(document),
    );
    // What was changed in the meantime is not up there yet.
    if (identical(_controller.document, document)) _controller.markSaved();
    if (_isLeaving) return true;
    final follows = await _followUpload(client, project, document, ids);
    _notify(
      tr('“{0}” is now in “{1}”.{2}', [
        document.name,
        project.name,
        follows ? tr(' From now on it is saved there.') : '',
      ]),
    );
    return true;
  }

  /// Continues in the new file after uploading, with the history. Otherwise the
  /// next save would go to the device again.
  Future<bool> _followUpload(
    PenpotClient client,
    RemoteProject project,
    PenpotDocument document,
    List<String> ids,
  ) async {
    ContinuedUpload? upload;
    try {
      upload = await RemoteDocument.follow(
        client: client,
        project: project,
        uploaded: document,
        ids: ids,
      );
    } on Object catch (error) {
      // It is up there anyway.
      debugPrint('After uploading: $error');
    }
    if (!mounted) return false;
    if (upload == null) {
      _origin = project.name;
      _remote = null;
      return false;
    }
    PpTextField.commitActive();
    _controller.stopTextEditing();
    _origin = project.name;
    _path = null;
    _controller.takeOver(upload.merge(_controller.document!), upload.carry);
    _remote = upload.remote;
    return true;
  }

  Future<void> _create() => _guard(() => _goTo(const NewFileStart()));

  /// Afterwards the file is closed, it is no longer worthwhile to continue in
  /// it.
  bool _isLeaving = false;

  /// Whether the open file may go. Asks if something has not been saved.
  Future<bool> _mayLeave() async {
    if (!_controller.isDirty) return true;
    switch (await askAboutUnsaved(context, _controller.document!.name)) {
      case UnsavedChoice.save:
        _isLeaving = true;
        try {
          return await _write();
        } on PenpotServerException catch (error) {
          _notify(error.message);
          return false;
        } finally {
          _isLeaving = false;
        }
      case UnsavedChoice.discard:
        _settleCopy();
        return true;
      case null:
        return false;
    }
  }

  Future<void> _insertImages() => _guard(() async {
    _place(await FileGateway.openGraphics());
  });

  /// Every chosen image becomes a component in the middle.
  Future<void> _addComponents() => _guard(() async {
    final files = await FileGateway.openGraphics();
    final center = _viewport.currentState?.visibleRect.center;
    if (center == null) return;
    _controller.addComponents(files.images, files.svgs, center);
    _canvasFocus.requestFocus();
  });

  void _openLibrary(String fileId) => unawaited(
    _guard(() async {
      if (!await _openLibraryFile(fileId)) _showLibraryPage(fileId);
    }),
  );

  /// The pages of a library are in the same document too.
  void _showLibraryPage(String fileId) {
    final index = _controller.document?.pages.indexWhere(
      (page) => page.fileId == fileId,
    );
    if (index == null || index < 0) return;
    setState(() => _controller.selectPage(index));
  }

  /// On the server, libraries come from the team, otherwise from files.
  Future<void> _manageLibraries() => _remote == null
      ? _manageLocalLibraries()
      : _manageShared(LibraryTab.file);

  Future<void> _manageShared(LibraryTab tab) async {
    PpTextField.commitActive();
    _controller.stopTextEditing();
    await showSharedLibraries(
      context,
      controller: _controller,
      renderer: _renderer,
      desk: _libraries,
      tab: tab,
    );
  }

  Future<void> _manageLocalLibraries() => showLibraries(
    context,
    controller: _controller,
    onPick: (id) async {
      try {
        final file = await FileGateway.open();
        if (file == null) return null;
        final library = await PenpotPackage.read(file.bytes);
        return _controller.libraries.add(library, expected: id);
      } on PenpotFormatException catch (error) {
        return error.message;
      } on FileSystemException catch (error) {
        return tr('The file cannot be read: {0}', [error.message]);
      }
    },
  );

  /// Names and styles of the Google Fonts that Penpot offers.
  Future<FontCatalog> _loadFonts() async {
    final catalog = FontCatalog.parse(
      await rootBundle.loadString('assets/gfonts.txt'),
    );
    if (mounted) {
      final FontCatalog(:teamId, :team) = _controller.fonts;
      _controller.fonts = catalog
          .withTeam(teamId, team)
          .withDevice(widget.fonts?.device ?? const []);
    }
    return catalog;
  }

  /// Offers the fonts of the team that the open file belongs to.
  Future<void> _useTeamFonts(RemoteDocument? remote) async {
    void offer(List<TeamFont> fonts) =>
        _controller.fonts = _controller.fonts.withTeam(remote?.file.teamId, [
          for (final font in fonts) font.asFamily,
        ]);
    // Until they are here, those of another team are no use.
    if (remote?.file.teamId != _controller.fonts.teamId) offer(const []);
    if (remote == null) return;
    List<TeamFont> fonts;
    try {
      fonts = await remote.client.teamFonts(remote.file.teamId);
      if (identical(remote, _remoteFile)) _offlineCopy?.fonts = fonts;
    } on PenpotServerException catch (error) {
      // Without those from last time, the canvas shows fallback fonts, and the
      // list what is missing.
      debugPrint('Team fonts: ${error.message}');
      fonts = identical(remote, _remoteFile)
          ? _offlineCopy?.fonts ?? const []
          : [];
    }
    if (!mounted || !identical(remote, _remoteFile)) return;
    offer(fonts);
    final store = widget.fonts;
    if (store == null || fonts.isEmpty) return setState(() {});
    await store.addTeam(fonts);
    if (_controller.document case final document? when mounted) {
      await store.collect(document);
    }
  }

  /// Fonts were added, or it is certain that they are missing.
  void _onFonts() {
    if (!mounted) return;
    if (FontRequests.loading.isEmpty) _controller.refitTexts();
    final store = widget.fonts;
    if (store != null && !identical(store.device, _deviceFonts)) {
      _deviceFonts = store.device;
      _controller.fonts = _controller.fonts.withDevice(store.device);
    }
    setState(() {});
    // With another source there may be what was missing.
    if (store == null || store.source == _fontSource) return;
    _fontSource = store.source;
    if (_controller.document case final document?) {
      unawaited(store.collect(document));
    }
  }

  FontSource? _fontSource;
  List<FontFamily>? _deviceFonts;

  Future<void> _manageFonts() {
    final store = widget.fonts!;
    return showFonts(
      context,
      store: store,
      fonts: _controller.fonts.usedIn(_controller.document!),
      onPick: (family) async {
        try {
          final files = await FileGateway.openFonts();
          if (files.isEmpty) return null;
          final names = await store.addOwn([
            for (final file in files) file.bytes,
          ], family: family);
          return tr('Added: {0}.', [names.join(', ')]);
        } on PenpotFormatException catch (error) {
          return error.message;
        } on FileSystemException catch (error) {
          return tr('The file cannot be read: {0}', [error.message]);
        }
      },
    );
  }

  /// Before an output, waits for the fonts of [shapes] and everything in them.
  Future<void> _awaitFonts(PenpotPage page, Iterable<Shape> shapes) async =>
      widget.fonts?.ready(visibleIn(page, shapes));

  Future<void> _openDemo() => _guard(() => _goTo(const DemoStart()));

  /// Opens what [read] gets and shows the loading screen for [name] meanwhile.
  /// `false` if that was canceled, what still arrives is dropped then.
  Future<bool> _load(
    String name,
    FutureOr<Uint8List> Function() read, {
    String? origin,
    String? path,
  }) => _loadDocument(
    name,
    (isOver) async {
      final bytes = await read();
      return isOver() ? null : PenpotPackage.read(bytes);
    },
    origin: origin,
    path: path,
  );

  /// The same for a document. Without one, nothing opens.
  Future<bool> _loadDocument(
    String name,
    Future<PenpotDocument?> Function(bool Function() isOver) read, {
    String? origin,
    String? path,
  }) async {
    final opening = _Opening(
      name,
      path == null ? widget.tab.start.place : DeviceFileStart.placeOf(path),
    );
    setState(() => _opening = opening);
    _syncTab();
    bool isOver() => !mounted || !identical(opening, _opening);
    try {
      final document = await read(isOver);
      if (document == null || isOver()) return false;
      _show(document, origin: origin, path: path);
      return true;
    } on Object {
      // Nobody waits for it any more.
      if (isOver()) return false;
      rethrow;
    } finally {
      if (!isOver()) {
        setState(() => _opening = null);
        _syncTab();
      }
    }
  }

  void _show(PenpotDocument document, {String? origin, String? path}) {
    _origin = origin;
    _remote = null;
    _path = path;
    _search.close();
    _controller.open(document);
    if (path != null) unawaited(_recent?.add(path));
    unawaited(widget.fonts?.collect(document));
    if (TabScope.isActiveOf(context)) _canvasFocus.requestFocus();
    _syncTab();
  }

  Future<void> _save() => _guard(_write);

  Future<void> _saveAs() => _guard(() => _write(elsewhere: true));

  /// Writes to the opened file, on the server too. Without one, or with
  /// [elsewhere], a dialog asks for the location. `false` if it was canceled.
  Future<bool> _write({bool elsewhere = false}) async {
    PpTextField.commitActive();
    _controller.stopTextEditing();
    final document = _controller.document;
    if (document == null) return false;
    final remote = _remote;
    if (remote != null && !elsewhere) {
      try {
        return await _updateRemote(remote);
      } on ServerUnreachable {
        if (!await _keepChanges(isClosed: _isLeaving)) rethrow;
        _sync.owe();
        return true;
      }
    }
    final bytes = await PenpotPackage.write(document);
    var path = elsewhere ? null : _path;
    if (path != null) {
      try {
        await FileGateway.write(path, bytes);
      } on FileSystemException {
        // The folder is gone or locked, so it has to be another location.
        path = null;
      }
    }
    path ??= await FileGateway.save(document.name, bytes);
    if (path == null) return false;
    // A file from the server stays at home there, there is a copy on the
    // device.
    if (remote != null) {
      _notify(tr('Copy saved: {0}', [FileGateway.shown(path)]));
      return true;
    }
    if (FileGateway.keepsPlaces) {
      _path = path;
      unawaited(_recent?.add(path));
    }
    _controller.markSaved();
    _syncTab();
    _notify(tr('Saved: {0}', [FileGateway.shown(path)]));
    return true;
  }

  /// Exports the selection the way it is set up on it. If this results in more
  /// than one file of several elements, a dialog asks first which ones it
  /// should be.
  Future<void> _exportSelection() {
    final shapes = _controller.selectedShapes;
    final items = _exportsOf(shapes);
    return shapes.length > 1 && items.length > 1
        ? _exportMany()
        : _export(items);
  }

  static List<ExportItem> _exportsOf(Iterable<Shape> shapes) => [
    for (final shape in shapes)
      for (final spec in ExportSpec.of(shape)) (shape: shape, spec: spec),
  ];

  /// Everything from the selection that has an export set up, without a
  /// selection everything on the page.
  Future<void> _exportMany() async {
    final page = _controller.page;
    if (page == null) return;
    PpTextField.commitActive();
    final selected = _controller.selectedShapes;
    final items = await askWhatToExport(
      context,
      title: tr('Export selection'),
      items: _exportsOf(
        selected.isEmpty ? page.subtreeOf(page.root.id) : selected,
      ),
      preview: (shape) => _previewOf(page, shape),
    );
    if (items != null) await _export(items);
  }

  Future<Uint8List> _previewOf(PenpotPage page, Shape shape) {
    final shown = pageForExport(page, shape);
    final area = ShapePainter.boundsForExport(shown, shown[shape.id]!);
    return _renderer.renderPng(
      shown,
      area,
      shapeId: shape.id,
      scale: math.min(2, 64 / math.max(area.longestSide, 1)),
    );
  }

  /// Several files come as a ZIP.
  Future<void> _export(List<ExportItem> items) => _guard(() async {
    final document = _controller.document;
    final page = _controller.page;
    if (document == null || page == null) return;
    await _awaitFonts(page, {for (final item in items) item.shape});
    final files = <(String, Uint8List)>[];
    final skipped = <String>{};
    for (final (:shape, :spec) in items) {
      final export = spec!;
      if (!export.isSupported) {
        skipped.add(export.label);
        continue;
      }
      if (export.type == 'pdf') _progress(tr('Writing PDF…'));
      files.add((
        '${shape.name}${export.suffix}.${export.extension}',
        await exportShape(document, page, shape, export, renderer: _renderer),
      ));
    }
    final missing = skipped.isEmpty
        ? ''
        : tr(' This app cannot write {0}.', [skipped.join(tr(' and '))]);
    _endProgress();
    if (files.isEmpty) return _notify(tr('Nothing exported.{0}', [missing]));
    final path = files.length == 1
        ? await FileGateway.save(
            files.single.$1,
            files.single.$2,
            kind: FileKind.values.firstWhere(
              (kind) => files.single.$1.endsWith('.${kind.extension}'),
            ),
          )
        : await FileGateway.save(
            document.name,
            zipOf(files),
            kind: FileKind.zip,
          );
    if (path != null) {
      _notify(tr('Saved: {0}.{1}', [FileGateway.shown(path), missing]));
    }
  });

  Future<void> _importTokens() async {
    final source = await askForTokenSource(context);
    if (source == null) return;
    await _guard(() async {
      final files = source == TokenSource.folder
          ? await FileGateway.openTokenFolder()
          : await FileGateway.openTokens();
      if (files.isEmpty) return;
      final read = readTokenFiles(files, newId: newId);
      if (_controller.tokens.replaceWith(read) case final reason?) {
        return _notify(reason);
      }
      final sets = read.library.sets.length;
      _notify(
        tr('{0} {1} imported in {2} {3}.', [
          read.count,
          read.count == 1 ? tr('token') : tr('tokens'),
          sets,
          sets == 1 ? tr('set') : tr('sets'),
        ]),
      );
      if (read.skipped.isNotEmpty && mounted) {
        await showSkippedTokens(context, read.skipped);
      }
    });
  }

  Future<void> _exportTokens() async {
    final library = _controller.tokens.library;
    final asOne = await askForTokenExport(context, library);
    if (asOne == null) return;
    await _guard(() async {
      final path = await FileGateway.save(
        'tokens',
        asOne ? utf8.encode(tokenFileOf(library)) : tokenZipOf(library),
        kind: asOne ? FileKind.json : FileKind.zip,
      );
      if (path != null) _notify(tr('Saved: {0}.', [FileGateway.shown(path)]));
    });
  }

  /// Visible boards of the page into a PDF, the topmost of the layer list
  /// first. If some are selected, only those. A dialog lets the user deselect
  /// some.
  Future<void> _exportBoards() async {
    final page = _controller.page!;
    final all = _boards;
    final selected = [
      for (final board in all)
        if (_controller.selection.contains(board.id)) board,
    ];
    final items = await askWhatToExport(
      context,
      title: tr('Export as PDF'),
      items: [
        for (final board in selected.isEmpty ? all : selected)
          (shape: board, spec: null),
      ],
      preview: (shape) => _previewOf(page, shape),
    );
    if (items == null) return;
    await _guard(() async {
      final document = _controller.document!;
      final boards = [for (final item in items) item.shape];
      _progress(tr('Writing PDF…'));
      await _awaitFonts(page, boards);
      final bytes = await exportPdf(
        document,
        page,
        boards,
        title: document.name,
        renderer: _renderer,
      );
      _endProgress();
      final path = await FileGateway.save(
        document.name,
        bytes,
        kind: FileKind.pdf,
      );
      if (path != null) _notify(tr('Saved: {0}.', [FileGateway.shown(path)]));
    });
  }

  /// Link to the open page in Penpot, or to the selected boards.
  Future<void> _copyLink() async {
    final page = _controller.page;
    final remote = _remote;
    if (page == null) return;
    if (remote == null) {
      return _notify(tr('Links only exist for files from the Penpot server.'));
    }
    final boards = [
      for (final shape in _controller.selectedShapes)
        if (shape.type == ShapeType.frame) shape.id,
    ];
    await Clipboard.setData(
      ClipboardData(text: '${remote.address(page.id, boards)}'),
    );
    _notify(tr('Link copied.'));
  }

  List<Shape> get _boards {
    final page = _controller.page;
    return [
      for (final id in page?.root.children.reversed ?? const <String>[])
        if (page![id] case final shape?
            when shape.type == ShapeType.frame && !shape.hidden)
          shape,
    ];
  }

  /// Puts the selection on the clipboard as code.
  void _copyCode({required bool svg, bool nested = false}) {
    final document = _controller.document!;
    var page = _controller.page!;
    final ids = [for (final shape in _controller.selectedShapes) shape.id];
    for (final id in ids) {
      page = pageForExport(page, page[id]!);
    }
    final shapes = [for (final id in ids) page[id]!];
    String url(String id) => mediaUrl(document, id, embed: true) ?? '';
    final text = svg
        ? SvgExport(
            page,
            imageUrl: (id) => mediaUrl(document, id, embed: true),
          ).write(shapes)
        : CssWriter.sheet(page, shapes, imageUrl: url, nested: nested);
    unawaited(Clipboard.setData(ClipboardData(text: text)));
    _notify(svg ? tr('SVG copied.') : tr('CSS copied.'));
  }

  /// Runs an action and shows what it could not do.
  void _run(String? Function() action) {
    final notice = action();
    if (notice != null) _notify(notice);
  }

  void _delete() => _run(
    _controller.paths.canEditNodes
        ? _controller.paths.deleteNodes
        : _controller.deleteSelection,
  );

  void _copy() {
    if (_controller.paths.canCopy) {
      _controller.paths.copy();
      return _shareNodes();
    }
    _run(_controller.copySelection);
    _shareClipboard();
  }

  void _shareNodes() {
    final text = _controller.paths.clipboardText;
    if (text != null) unawaited(Clipboard.setData(ClipboardData(text: text)));
  }

  void _cut() {
    if (_controller.isReadOnly) return;
    if (_controller.paths.canCopy) {
      _run(_controller.paths.cut);
      return _shareNodes();
    }
    _run(_controller.cutSelection);
    _shareClipboard();
  }

  /// Puts the shapes on the clipboard of the system so that Penpot in the
  /// browser can paste them. When pasting here, this also shows whether
  /// something was copied elsewhere in the meantime.
  void _shareClipboard() {
    final text = _controller.clipboardText;
    if (text == null) return;
    unawaited(Clipboard.setData(ClipboardData(text: text)));
    if (!_controller.clipboardFitsPenpot) {
      _notify(
        tr(
          'Copied. This is too large for Penpot in the browser, but it can be '
          'pasted here.',
        ),
      );
    }
  }

  /// Points get into the path that is being edited, otherwise they become a new
  /// one.
  void _pasteNodes(PathData content, Offset at) {
    if (_controller.paths.shape != null) {
      _controller.paths.paste(content, at: at);
    } else {
      _controller.paths.insertAsShape(content, at);
    }
  }

  void _duplicate() {
    if (!_controller.paths.canEditNodes) {
      return _run(_controller.duplicateSelection);
    }
    // The distance stays equally visible at every magnification.
    final step = 10 / (_viewport.currentState?.zoom ?? 1);
    _controller.paths.duplicate(Offset(step, step));
  }

  void _copyProps() {
    if (!_controller.canCopyProps) return;
    _controller.copyProps();
    _shareClipboard();
  }

  /// Transfers copied properties, also those from Penpot in the browser.
  Future<void> _pasteProps() => _guard(() async {
    final text = (await Clipboard.getData(Clipboard.kTextPlain))?.text ?? '';
    if (mounted) _applyProps(text);
  });

  void _applyProps(String text) {
    if (_controller.canPasteProps &&
        (text.isEmpty || text == _controller.clipboardText)) {
      _run(_controller.pasteProps);
    } else if (isPenpotProps(text)) {
      final (:document, :page, :id) = readPenpotProps(text);
      _run(() => _controller.pastePropsFrom(document, page, id));
    }
  }

  /// Only the words of the selected texts, for other programs.
  void _copyText() {
    final text = _controller.selectedWords;
    unawaited(Clipboard.setData(ClipboardData(text: text)));
    _notify(tr('Text copied.'));
  }

  /// Puts the selected layer on the clipboard as an image, twice as large as in
  /// Penpot.
  Future<void> _copyAsImage() => _guard(() async {
    final document = _controller.document;
    final page = _controller.page;
    final shape = _controller.selectedShapes.singleOrNull;
    if (document == null || page == null || shape == null) return;
    await _awaitFonts(page, [shape]);
    final copied = await ImageClipboard.write(
      await exportShape(
        document,
        page,
        shape,
        ExportSpec.initial.patched(const {'scale': 2}),
        renderer: _renderer,
      ),
    );
    _notify(
      copied ? tr('Image copied.') : tr('The image could not be copied.'),
    );
  });

  /// Picks up a color from the canvas for the selection. The color picker stays
  /// open afterwards, as with `picker-for-selected-shape` in Penpot.
  void _pickColor() {
    final box = _viewport.currentContext?.findRenderObject() as RenderBox?;
    if (box == null) return;
    if (_controller.selection.isEmpty) {
      return _notify(tr('First select what should get the color.'));
    }
    String? color;
    var opacity = 1.0;
    void paint(String? gesture) => _run(
      () => _controller.applyPaletteColor(
        hex: color,
        opacity: opacity,
        mergeKey: gesture,
      ),
    );
    unawaited(
      showBeside(
        context,
        (context) => ColorPicker(
          color: const Color(0xFF000000),
          palette: _controller.palette,
          picking: true,
          onColor: (hex, {gesture}) {
            color = hex;
            paint(gesture);
          },
          onOpacity: (value, {gesture}) {
            opacity = value;
            if (color != null) paint(gesture);
          },
          onLibrary: (item, fileId) => _run(
            () => _controller.applyPaletteColor(item: item, fileId: fileId),
          ),
        ),
        at: box.localToGlobal(Offset(box.size.width, 0)),
      ),
    );
  }

  /// Own shapes, from another file too, or what was copied in Penpot in the
  /// browser. Otherwise from other programs: SVG as shapes and every other text
  /// as a new text layer.
  ///
  /// Text that was copied inside a text of Penpot keeps its styles. With [plain]
  /// only the words come: SVG stays text. Copied layers take the place of the
  /// selected ones, as with the same shortcut in Penpot.
  Future<void> _paste({Offset? at, bool plain = false}) => _guard(() async {
    final viewport = _viewport.currentState;
    if (viewport == null || _controller.isReadOnly) return;
    final point = at ?? viewport.pastePoint;
    final visible = viewport.visibleRect;
    final (:text, :html) = await TextClipboard.read();
    final image = text.isEmpty ? await ImageClipboard.read() : null;
    final asset = image == null ? null : await readImage(tr('Image'), image);
    if (!mounted) return;
    if (asset != null) {
      _controller.insertImages([asset], point ?? visible.center);
    } else if (isPenpotNodes(text)) {
      _pasteNodes(readPenpotNodes(text), point ?? visible.center);
    } else if (_controller.canPasteProps &&
            (text.isEmpty || text == _controller.clipboardText) ||
        isPenpotProps(text)) {
      _applyProps(text);
    } else if (_controller.canPaste &&
        (text.isEmpty || text == _controller.clipboardText)) {
      _run(
        () => _controller.paste(at: point, visible: visible, replace: plain),
      );
    } else if (isPenpotClipboard(text)) {
      final (:document, :page, :ids) = readPenpotClipboard(text);
      _run(
        () => _controller.pasteFrom(
          document,
          page,
          ids,
          point,
          visible,
          replace: plain,
        ),
      );
    } else if (!plain && SvgDocument.looksLike(text)) {
      final svg = await SvgFile.read(
        text,
        name: 'SVG',
        decode: readImage,
        load: loadLinkedImage,
      );
      if (!mounted) return;
      _run(() => _controller.insertSvg(svg, point ?? visible.center));
    } else {
      final styled = _controller.styledTextIn(html: html);
      _controller.pasteText(
        styled == null ? textOfHtml(html) ?? text : plainContent(styled),
        at: point,
        visible: visible,
        styled: plain ? null : styled,
      );
    }
  });

  void _combine(BoolKind kind) =>
      _run(() => _controller.combineSelection(kind));

  // --- Components ---------------------------------------------------------

  void _insertComponent(LibraryItem item, {Offset? at}) {
    final viewport = _viewport.currentState;
    if (viewport == null) return;
    _run(
      () => _controller.insertComponent(
        item,
        at: at == null ? null : viewport.toWorld(at),
        visible: viewport.visibleRect,
      ),
    );
    _canvasFocus.requestFocus();
  }

  void _dropComponent(DragTargetDetails<AssetDrag> details) {
    final box = _viewport.currentContext?.findRenderObject() as RenderBox?;
    if (box != null) {
      _insertComponent(
        details.data.item,
        at: box.globalToLocal(details.offset),
      );
    }
  }

  /// Shapes become a component, that becomes a set, and there another variant,
  /// as with the same shortcut in Penpot.
  void _createComponent() {
    final variants = _controller.variants;
    if (variants.canCreate) {
      variants.create();
    } else if (variants.canAdd) {
      variants.add();
    } else {
      _run(_controller.createComponentFromSelection);
    }
  }

  /// Switches to the main component and brings it into view.
  /// In another file of the server, it opens in its own tab.
  Future<void> _showMain([LibraryItem? item]) async {
    final main = item == null
        ? _controller.mainOfSelection
        : _controller.mainOf(item);
    final file = main?.page.fileId;
    if (file != null && file != _controller.document?.mainFileId) {
      var isOpen = false;
      await _guard(() async {
        isOpen = await _openLibraryFile(
          file,
          componentId: main!.shape.json['componentId'] as String?,
        );
      });
      if (isOpen || !mounted) return;
    }
    item == null ? _controller.showMain() : _controller.showMainOf(item);
    afterFrame(() => _viewport.currentState?.zoomToSelection());
  }

  void _openRight() {
    _showRight = _asksForRight = true;
    // Narrow windows only show one sidebar.
    if (MediaQuery.sizeOf(context).width < 900) _showLeft = false;
  }

  void _toggleComments() {
    if (_controller.document == null) return;
    if (!_comments.isAvailable) {
      return _notify(
        tr('Comments only exist in files from the Penpot server.'),
      );
    }
    final on = _controller.tool != EditorTool.comment;
    _controller.tool = on ? EditorTool.comment : EditorTool.select;
    if (_isCommenting) setState(_openRight);
    _canvasFocus.requestFocus();
  }

  void _toggleCommentVisibility() {
    _settings.comments = !_settings.comments;
    _notify(
      _settings.comments
          ? tr('Comments are visible.')
          : tr('Comments are hidden.'),
    );
  }

  void _showPointer(Offset at) {
    final page = _controller.page;
    if (page == null) return;
    _sync.room?.movePointer(page, at, _controller.camera.value.zoom);
  }

  /// Click while commenting. First closes what is open.
  void _placeComment(Offset at) {
    _canvasFocus.requestFocus();
    final isOpen = _comments.open != null || _comments.expanded.isNotEmpty;
    isOpen ? _comments.close() : _comments.startDraft(at);
  }

  /// Brings a thread from the list into view and opens it.
  void _showComment(CommentThread thread) {
    final index = _controller.document!.pages.indexWhere(
      (page) => page.id == thread.pageId,
    );
    if (index < 0) {
      return _notify(tr('This page does not exist here any more.'));
    }
    _controller.selectPage(index);
    // A different page first fits itself in the next frame.
    afterFrame(() {
      final page = _controller.page;
      if (!mounted || page == null) return;
      _viewport.currentState?.showComment(_comments.placeOn(page, thread));
      unawaited(_comments.show(thread));
    });
  }

  /// Makes the open file a library for the team, or takes that back.
  Future<void> _toggleShared() async {
    final isShared = _libraries.isShared;
    try {
      final agreed = isShared
          ? await askToUnpublish(context, _libraries)
          : await askToAgree(
              context,
              title: tr('Add as Shared Library'),
              text: tr(
                'Components, colors and typographies from “{0}” can then be '
                'used in the other files of the team.',
                [_controller.document!.name],
              ),
              label: tr('Add'),
            );
      if (agreed) await _libraries.share(isShared: !isShared);
    } on PenpotServerException catch (error) {
      _notify(error.message);
    }
  }

  void _showVersionHistory() {
    _showVersions = true;
    if (!_showHistory || !_showRight) return _toggleHistory();
    setState(() {});
  }

  void _pinVersion() {
    _showVersionHistory();
    unawaited(_versions.create());
  }

  void _toggleHistory() {
    if (_controller.document == null || _controller.isReadOnly) return;
    if (_isCommenting) {
      _comments.close();
      _controller.tool = EditorTool.select;
    }
    setState(() {
      // Behind a hidden sidebar, the history cannot be seen either.
      _showHistory = !(_showHistory && _showRight);
      if (_showHistory) _openRight();
    });
  }

  /// The annotation is written in the design tab.
  void _annotate() {
    setState(_openRight);
    _showRightTab(_RightTab.design);
    _controller.annotations.create();
  }

  void _toggleGrid() => _run(() => _controller.toggleLayout(LayoutKind.grid));

  void _undo() {
    if (_controller.isReadOnly) return;
    PpTextField.commitActive();
    _controller.undo();
  }

  void _redo() {
    if (_controller.isReadOnly) return;
    PpTextField.commitActive();
    _controller.redo();
  }

  // --- Keyboard -----------------------------------------------------------

  Map<ShortcutActivator, VoidCallback> get _shortcuts {
    const command = MenuEntry.command;
    return {
      for (final (keys, action) in [
        (command('N'), _create),
        (command('O'), _open),
        (command('S'), _save),
        if (FileGateway.keepsPlaces || _remote != null)
          (command('⇧S'), _saveAs),
        (command('Z'), _undo),
        (command('⇧Z'), _redo),
        (command('Y'), _redo),
        (command('F'), () => _toggleSearch(replaces: false)),
        (replaceKeys, () => _toggleSearch(replaces: true)),
        (historyKeys, _toggleHistory),
      ])
        if (_settings.keys.keysOf(KeyCombo.parse(keys)!) case final now?)
          now.activator: action,
    };
  }

  static bool get _isMac => defaultTargetPlatform == TargetPlatform.macOS;

  void _toggleSearch({required bool replaces}) {
    if (_controller.document == null) return;
    setState(() {
      _showsShortcuts = false;
      _showLeft = true;
      _leftTab = _LeftTab.layers;
      // Narrow windows only show one sidebar.
      if (MediaQuery.sizeOf(context).width < 900) _showRight = false;
    });
    _search.toggle(replaces: replaces);
    if (!_search.isOpen) _canvasFocus.requestFocus();
  }

  bool _showsShortcuts = false;

  /// In an open file they are in the left sidebar, as in Penpot.
  void _toggleShortcuts() {
    if (_controller.document == null || _viewed != null) {
      return unawaited(showShortcuts(context, _settings));
    }
    setState(() {
      _showsShortcuts = !(_showsShortcuts && _showLeft);
      if (!_showsShortcuts) return;
      _showLeft = true;
      // Narrow windows only show one sidebar.
      if (MediaQuery.sizeOf(context).width < 900) _showRight = false;
    });
    if (!_showsShortcuts) _canvasFocus.requestFocus();
  }

  PaletteKind? _palette;
  bool _hidesPalettes = false;

  void _togglePalette(PaletteKind kind) {
    _hidesPalettes = false;
    _setPalette(_palette == kind ? null : kind);
  }

  void _setPalette(PaletteKind? kind) {
    setState(() => _palette = kind);
    _settings.palette = kind?.name;
  }

  /// Keys that only apply on the canvas and not in text fields.
  ///
  /// The canvas focus also encloses the panels. Without the check, the space
  /// key would be swallowed when typing in a text field.
  KeyEventResult _onCanvasKey(FocusNode node, KeyEvent event) {
    if (!node.hasPrimaryFocus) return KeyEventResult.ignored;
    // Goes to the next tab of the window.
    if (event.logicalKey == LogicalKeyboardKey.tab &&
        HardwareKeyboard.instance.isControlPressed) {
      return KeyEventResult.ignored;
    }
    // Without “handled”, macOS beeps while the space key is held.
    if (event.logicalKey == LogicalKeyboardKey.space) {
      return KeyEventResult.handled;
    }
    if (event is KeyUpEvent) return KeyEventResult.ignored;
    final pressed = pressedModifiers;
    // On a path, the keys have a fixed meaning of their own.
    if (!pressed.command && _onPathKey(event, pressed)) {
      return KeyEventResult.handled;
    }
    final meant = _settings.keys.translate(event, pressed);
    if (meant == null) return KeyEventResult.handled;
    final (key, modifiers) = meant;
    return _controller.isReadOnly && !_onlyLooks(key, modifiers)
        ? KeyEventResult.ignored
        : _onKey(key, modifiers);
  }

  /// Whether a shortcut changes nothing in the file. In Penpot, those are the
  /// ones without `emit-when-no-readonly`.
  bool _onlyLooks(KeyEvent event, Modifiers keyboard) {
    final physical = event.physicalKey;
    final key = event.logicalKey;
    if (keyboard.command) {
      return switch (physical) {
        PhysicalKeyboardKey.keyC || PhysicalKeyboardKey.keyF => true,
        PhysicalKeyboardKey.keyP => keyboard.alt,
        _ when keyboard.alt => false,
        _ when keyboard.shift => {
          LogicalKeyboardKey.keyR,
          LogicalKeyboardKey.keyG,
          LogicalKeyboardKey.keyE,
          LogicalKeyboardKey.quoteSingle,
          LogicalKeyboardKey.numberSign,
        }.contains(key),
        _ => {
          LogicalKeyboardKey.keyA,
          LogicalKeyboardKey.quoteSingle,
          LogicalKeyboardKey.numberSign,
          LogicalKeyboardKey.backslash,
        }.contains(key),
      };
    }
    if (keyboard.alt) {
      return {
            PhysicalKeyboardKey.keyL,
            PhysicalKeyboardKey.keyI,
            PhysicalKeyboardKey.keyM,
          }.contains(physical) ||
          keyboard.shift && physical == PhysicalKeyboardKey.keyC;
    }
    return _chordAt != null ||
        const {'?', '+', '-', r'\'}.contains(event.character) ||
        {
          LogicalKeyboardKey.escape,
          LogicalKeyboardKey.tab,
          LogicalKeyboardKey.backslash,
        }.contains(key) ||
        physical == PhysicalKeyboardKey.comma ||
        (keyboard.shift
            ? {
                PhysicalKeyboardKey.digit0,
                PhysicalKeyboardKey.digit1,
                PhysicalKeyboardKey.digit2,
              }.contains(physical)
            : {
                LogicalKeyboardKey.keyG,
                LogicalKeyboardKey.keyC,
                LogicalKeyboardKey.keyF,
              }.contains(key));
  }

  /// From here on the default shortcuts apply, own ones are translated already.
  KeyEventResult _onKey(KeyEvent event, Modifiers keyboard) {
    if (onTextStyleKey(_controller, event, keyboard, _notify)) {
      return KeyEventResult.handled;
    }
    if (keyboard.command) return _onCommandKey(event, keyboard);
    if (_controller.crop.isActive &&
        !_controller.isInteracting &&
        (event.logicalKey == LogicalKeyboardKey.escape ||
            event.logicalKey == LogicalKeyboardKey.enter)) {
      if (event is KeyDownEvent) _controller.crop.stop();
      return KeyEventResult.handled;
    }
    if (_controller.grids.isActive &&
        !_controller.isInteracting &&
        _menuAt == null &&
        (event.logicalKey == LogicalKeyboardKey.escape ||
            event.logicalKey == LogicalKeyboardKey.enter ||
            event.logicalKey == LogicalKeyboardKey.keyV)) {
      if (event is KeyDownEvent) _controller.grids.stop();
      return KeyEventResult.handled;
    }
    if (keyboard.alt) {
      // Physical keys, Alt changes the character on the Mac.
      final VoidCallback? action = switch (event.physicalKey) {
        PhysicalKeyboardKey.keyP => () => _togglePalette(PaletteKind.colors),
        PhysicalKeyboardKey.keyT => () => _togglePalette(
          PaletteKind.typographies,
        ),
        PhysicalKeyboardKey.keyL => () => _showLeftTab(_LeftTab.layers),
        PhysicalKeyboardKey.keyI => () => _showLeftTab(_LeftTab.assets),
        PhysicalKeyboardKey.keyN => _rename,
        PhysicalKeyboardKey.keyQ => _controller.clearHistory,
        PhysicalKeyboardKey.keyM => _toggleTheme,
        PhysicalKeyboardKey.keyC when keyboard.shift => _copyLink,
        _ => null,
      };
      if (action != null) {
        if (event is KeyDownEvent) action();
        return KeyEventResult.handled;
      }
    } else if (event is KeyDownEvent && _onChord(event, keyboard)) {
      return KeyEventResult.handled;
    }

    final step = keyboard.shift ? _settings.nudgeBig : _settings.nudgeSmall;
    final nudge = switch (event.logicalKey) {
      LogicalKeyboardKey.arrowLeft => Offset(-step, 0),
      LogicalKeyboardKey.arrowRight => Offset(step, 0),
      LogicalKeyboardKey.arrowUp => Offset(0, -step),
      LogicalKeyboardKey.arrowDown => Offset(0, step),
      _ => null,
    };
    if (event.character == '?') {
      if (event is KeyDownEvent) _toggleShortcuts();
      return KeyEventResult.handled;
    }
    if (nudge != null) {
      final paths = _controller.paths;
      if (paths.canEditNodes) {
        paths.nudge(nudge);
      } else if (_controller.crop.isActive) {
        _controller.crop.nudge(nudge);
      } else {
        _controller.nudgeSelection(nudge);
      }
      return KeyEventResult.handled;
    }

    if (event.logicalKey == LogicalKeyboardKey.escape) {
      if (_menuAt != null) {
        setState(() => _menuAt = null);
        return KeyEventResult.handled;
      }
      if (_comments.close()) return KeyEventResult.handled;
      // The selection stays, as in Penpot.
      if (_controller.scalesContent) {
        _controller
          ..cancelInteraction()
          ..scalesContent = false;
        return KeyEventResult.handled;
      }
      final drawing = _controller.tool != EditorTool.select;
      // First clear the selection, then close the history.
      if (_showHistory &&
          _showRight &&
          !drawing &&
          !_controller.isInteracting &&
          _controller.selection.isEmpty) {
        setState(() => _showHistory = false);
        return KeyEventResult.handled;
      }
      _controller
        ..cancelInteraction()
        ..tool = EditorTool.select
        ..prototype.cancel();
      if (!drawing) _controller.select(const []);
      return KeyEventResult.handled;
    }

    if (event.logicalKey == LogicalKeyboardKey.enter) {
      keyboard.shift
          ? _controller.leaveSelection()
          : _controller.enterSelection();
      return KeyEventResult.handled;
    }

    if (event.logicalKey == LogicalKeyboardKey.delete ||
        event.logicalKey == LogicalKeyboardKey.backspace) {
      // The guide under the pointer comes first, as in Penpot.
      final guides = _controller.guides;
      if (guides.hovered.value case final hovered?) {
        guides.hovered.value = null;
        guides.remove(hovered);
      } else {
        _delete();
      }
      return KeyEventResult.handled;
    }

    if (event.logicalKey == LogicalKeyboardKey.tab &&
        _controller.selection.isNotEmpty &&
        !_controller.paths.isActive) {
      _controller.selectSibling(back: keyboard.shift);
      return KeyEventResult.handled;
    }

    if (event is KeyDownEvent && !keyboard.shift && !keyboard.alt) {
      final digit = int.tryParse(event.character ?? '');
      if (digit != null &&
          _controller.selection.isNotEmpty &&
          !_controller.paths.isActive) {
        _controller.pressOpacity(digit, event.timeStamp);
        return KeyEventResult.handled;
      }
      if (event.logicalKey == LogicalKeyboardKey.keyI) {
        _pickColor();
        return KeyEventResult.handled;
      }
      if (event.logicalKey == LogicalKeyboardKey.keyF) {
        _toggleFocus();
        return KeyEventResult.handled;
      }
      if (event.logicalKey == LogicalKeyboardKey.keyK) {
        _toggleScaling();
        return KeyEventResult.handled;
      }
      if (event.logicalKey == LogicalKeyboardKey.keyA) {
        _controller.tool = EditorTool.board;
        return KeyEventResult.handled;
      }
      for (final tool in EditorTool.values) {
        if (event.logicalKey.keyLabel.toUpperCase() == tool.key) {
          if (tool == EditorTool.comment) {
            _toggleComments();
          } else {
            _controller.tool = tool;
          }
          return KeyEventResult.handled;
        }
      }
    }

    final zoom = switch (event.character) {
      '+' => 1.3,
      '-' => 1 / 1.3,
      _ => null,
    };
    if (zoom != null) {
      _viewport.currentState?.zoomBy(zoom);
      return KeyEventResult.handled;
    }

    // The physical key: with Shift it types “;” or “<” depending on the layout.
    if (event.physicalKey == PhysicalKeyboardKey.comma && !keyboard.alt) {
      if (event is KeyDownEvent) {
        _controller.toggleView(
          keyboard.shift ? ViewFlag.pixelGrid : ViewFlag.snapToPixels,
        );
      }
      return KeyEventResult.handled;
    }

    // On German keyboards, the backslash needs a modifier key.
    if (event.logicalKey == LogicalKeyboardKey.backslash ||
        event.character == r'\') {
      if (event is KeyDownEvent) _togglePanels();
      return KeyEventResult.handled;
    }

    if (event.logicalKey == LogicalKeyboardKey.keyA && keyboard.shift) {
      if (event is KeyDownEvent) _run(_controller.toggleLayout);
      return KeyEventResult.handled;
    }

    // Physical keys: otherwise Alt+A types an “å” on the Mac.
    if (event is KeyDownEvent && keyboard.alt && !keyboard.shift) {
      final edge = switch (event.physicalKey) {
        PhysicalKeyboardKey.keyA => AlignEdge.left,
        PhysicalKeyboardKey.keyH => AlignEdge.center,
        PhysicalKeyboardKey.keyD => AlignEdge.right,
        PhysicalKeyboardKey.keyW => AlignEdge.top,
        PhysicalKeyboardKey.keyV => AlignEdge.middle,
        PhysicalKeyboardKey.keyS => AlignEdge.bottom,
        _ => null,
      };
      if (edge != null) {
        if (_controller.canAlign) _controller.alignSelection(edge);
        return KeyEventResult.handled;
      }
    }

    if (event is KeyDownEvent &&
        keyboard.shift &&
        event.logicalKey == LogicalKeyboardKey.keyC) {
      _controller.tool = EditorTool.curve;
      return KeyEventResult.handled;
    }
    if (event is KeyDownEvent &&
        keyboard.shift &&
        event.logicalKey == LogicalKeyboardKey.keyL) {
      _controller.tool = EditorTool.arrow;
      return KeyEventResult.handled;
    }
    if (event is KeyDownEvent &&
        keyboard.shift &&
        event.logicalKey == LogicalKeyboardKey.keyK) {
      unawaited(_insertImages());
      return KeyEventResult.handled;
    }
    if (event is KeyDownEvent &&
        keyboard.shift &&
        event.logicalKey == LogicalKeyboardKey.keyT) {
      _controller.toggleThumbnail();
      return KeyEventResult.handled;
    }

    if (event is KeyDownEvent && keyboard.shift) {
      final bool? horizontal = switch (event.logicalKey) {
        LogicalKeyboardKey.keyH => true,
        LogicalKeyboardKey.keyV => false,
        _ => null,
      };
      if (horizontal != null) {
        _controller.flipSelection(horizontal: horizontal);
        return KeyEventResult.handled;
      }
    }

    if (event.logicalKey == LogicalKeyboardKey.keyG && keyboard.shift) {
      _run(_controller.ungroupSelection);
      return KeyEventResult.handled;
    }

    // Physical keys: Shift+1 gives a different character depending on the
    // keyboard layout. The shortcuts themselves are those of Penpot.
    if (keyboard.shift) {
      final viewport = _viewport.currentState;
      switch (event.physicalKey) {
        case PhysicalKeyboardKey.digit0:
          viewport?.zoomTo(1);
          return KeyEventResult.handled;
        case PhysicalKeyboardKey.digit1:
          viewport?.zoomToFit();
          return KeyEventResult.handled;
        case PhysicalKeyboardKey.digit2:
          viewport?.zoomToSelection();
          return KeyEventResult.handled;
      }
    }
    return KeyEventResult.ignored;
  }

  /// When G was pressed. With a second key after it, one goes to another place.
  DateTime? _chordAt;

  bool _onChord(KeyDownEvent event, Modifiers keyboard) {
    final at = _chordAt;
    _chordAt = null;
    if (keyboard.shift) return false;
    if (event.logicalKey == LogicalKeyboardKey.keyG) {
      _chordAt = DateTime.now();
      return true;
    }
    if (at == null ||
        DateTime.now().difference(at) > const Duration(seconds: 1)) {
      return false;
    }
    switch (event.logicalKey) {
      case LogicalKeyboardKey.keyV:
        _play();
      case LogicalKeyboardKey.keyI:
        _play(null, ViewSection.inspect);
      case LogicalKeyboardKey.keyC:
        _play(null, ViewSection.comments);
      case LogicalKeyboardKey.keyD:
        unawaited(_toDashboard());
      default:
        return false;
    }
    return true;
  }

  void _showLeftTab(_LeftTab tab) => setState(() {
    _showsShortcuts = false;
    _showLeft = true;
    _leftTab = tab;
    // Narrow windows only show one sidebar.
    if (MediaQuery.sizeOf(context).width < 900) _showRight = false;
  });

  /// The sidebar looks for the entry itself then.
  void _onShownAsset() {
    if (_controller.shownAsset.value != null) _showLeftTab(_LeftTab.assets);
  }

  /// Edits the name in the layer list, it has to be visible for that.
  void _rename() {
    final only = _controller.selectedShapes.singleOrNull;
    if (only == null) return;
    _showLeftTab(_LeftTab.layers);
    _controller.renaming = only.id;
  }

  /// Keys when drawing and editing paths, the same as in Penpot. `true` if the
  /// key was meant for that.
  bool _onPathKey(KeyEvent event, Modifiers keyboard) {
    final paths = _controller.paths;
    final key = event.logicalKey;
    if (key == LogicalKeyboardKey.escape || key == LogicalKeyboardKey.enter) {
      if (event is! KeyDownEvent || !paths.leave()) return false;
      if (!paths.isActive) _controller.tool = EditorTool.select;
      return true;
    }
    if (!paths.isActive || keyboard.alt) return false;
    if (keyboard.shift) {
      final VoidCallback? action = switch (key) {
        LogicalKeyboardKey.keyH => () => paths.flip(horizontal: true),
        LogicalKeyboardKey.keyV => () => paths.flip(horizontal: false),
        LogicalKeyboardKey.delete || LogicalKeyboardKey.backspace => () => _run(
          () => paths.deleteNodes(tears: true),
        ),
        _ => null,
      };
      if (action == null) return false;
      if (event is KeyDownEvent) action();
      return true;
    }
    final VoidCallback? action = switch (key) {
      LogicalKeyboardKey.keyX => paths.toCorners,
      LogicalKeyboardKey.keyC => paths.toCurves,
      LogicalKeyboardKey.keyJ => paths.join,
      LogicalKeyboardKey.keyK => paths.separate,
      LogicalKeyboardKey.keyM => () => _controller.tool = EditorTool.select,
      _ => null,
    };
    if (action == null) return false;
    if (event is KeyDownEvent) action();
    return true;
  }

  /// Shortcuts with Cmd/Ctrl. In text fields C, X and V belong to the text, so
  /// they are not in [_shortcuts].
  KeyEventResult _onCommandKey(KeyEvent event, Modifiers keyboard) {
    final shift = keyboard.shift;
    if (keyboard.alt) {
      // Physical keys, Alt changes the character on the Mac.
      final props = switch (event.physicalKey) {
        PhysicalKeyboardKey.keyF when _isMac => () => _toggleSearch(
          replaces: true,
        ),
        PhysicalKeyboardKey.keyC => _copyProps,
        PhysicalKeyboardKey.keyV when !shift => _pasteProps,
        PhysicalKeyboardKey.keyG => () => _run(_controller.boardFromSelection),
        PhysicalKeyboardKey.keyP
            when _plugins != null && _controller.document != null =>
          _managePlugins,
        PhysicalKeyboardKey.keyH when shift => () => _distribute(
          horizontal: true,
        ),
        PhysicalKeyboardKey.keyV when shift => () => _distribute(
          horizontal: false,
        ),
        _ => null,
      };
      if (props != null) {
        if (event is KeyDownEvent) props();
        return KeyEventResult.handled;
      }
      final kind = switch (event.physicalKey) {
        PhysicalKeyboardKey.keyU => BoolKind.union,
        PhysicalKeyboardKey.keyD => BoolKind.difference,
        PhysicalKeyboardKey.keyI => BoolKind.intersection,
        PhysicalKeyboardKey.keyE => BoolKind.exclude,
        _ => null,
      };
      if (kind == null) return KeyEventResult.ignored;
      if (event is KeyDownEvent && _controller.canCombine) _combine(kind);
      return KeyEventResult.handled;
    }
    final VoidCallback? action = switch (event.logicalKey) {
      LogicalKeyboardKey.keyA when !shift => _selectAll,
      LogicalKeyboardKey.keyJ when _controller.paths.isActive && !shift =>
        _controller.paths.merge,
      LogicalKeyboardKey.quoteSingle || LogicalKeyboardKey.numberSign
          when _controller.paths.isActive && !shift =>
        _controller.paths.toggleSnapping,
      LogicalKeyboardKey.keyA when _controller.paths.isActive && shift =>
        () => _controller.paths.select(const {}),
      LogicalKeyboardKey.keyD when !shift => _duplicate,
      LogicalKeyboardKey.keyR when shift => _toggleRulers,
      // On German keyboards the character is above the hash sign.
      LogicalKeyboardKey.quoteSingle || LogicalKeyboardKey.numberSign =>
        shift
            ? () => _controller.toggleView(ViewFlag.snapToGuides)
            : _toggleGuides,
      LogicalKeyboardKey.backslash => () => _controller.toggleView(
        ViewFlag.alignment,
      ),
      LogicalKeyboardKey.keyG when shift => () => _controller.toggleView(
        ViewFlag.snapToRulerGuides,
      ),
      LogicalKeyboardKey.keyC when !shift => _copy,
      LogicalKeyboardKey.keyC => _toggleCommentVisibility,
      LogicalKeyboardKey.keyX when !shift => _cut,
      LogicalKeyboardKey.keyV => () => _paste(plain: shift),
      LogicalKeyboardKey.keyG when !shift => () => _run(
        _controller.groupSelection,
      ),
      LogicalKeyboardKey.keyK when shift => _controller.detachSelection,
      LogicalKeyboardKey.keyK => _createComponent,
      LogicalKeyboardKey.keyA when shift => _toggleGrid,
      LogicalKeyboardKey.keyM when shift => _controller.unmaskSelection,
      LogicalKeyboardKey.keyH when shift => _toggleHidden,
      LogicalKeyboardKey.keyL when shift => _toggleBlocked,
      LogicalKeyboardKey.keyE when shift => _exportMany,
      LogicalKeyboardKey.keyM => () => _run(_controller.maskSelection),
      _ => null,
    };
    if (action != null) {
      // Held keys repeat, otherwise dozens of copies would be created.
      if (event is KeyDownEvent) action();
      return KeyEventResult.handled;
    }

    // Arrow up or down changes the layer order, with Shift all the way to the
    // front or back.
    final order = switch (event.logicalKey) {
      LogicalKeyboardKey.arrowUp =>
        shift ? StackOrder.front : StackOrder.forward,
      LogicalKeyboardKey.arrowDown =>
        shift ? StackOrder.back : StackOrder.backward,
      _ => null,
    };
    if (order == null) return KeyEventResult.ignored;
    _controller.reorderSelection(order);
    return KeyEventResult.handled;
  }

  // --- Menu ---------------------------------------------------------------

  /// Menu on a column or row, `grid-track-context-menu*` in Penpot.
  List<MenuEntry> _trackEntries(TrackRef track) {
    final grids = _controller.grids;
    final (:index, :column) = track;
    void insert(int at) =>
        _run(() => grids.addTrack(column: column, index: at));
    // One always remains.
    final removable = grids.tracks(column: column).length > 1;
    return [
      MenuEntry(
        column ? tr('Duplicate column') : tr('Duplicate row'),
        () => _run(() => grids.duplicateTrack(track)),
      ),
      MenuEntry(
        column ? tr('Add 1 column to the left') : tr('Add 1 row above'),
        () => insert(index),
      ),
      MenuEntry(
        column ? tr('Add 1 column to the right') : tr('Add 1 row below'),
        () => insert(index + 1),
      ),
      MenuEntry(
        column ? tr('Delete column') : tr('Delete row'),
        () => _run(() => grids.removeTrack(track)),
        enabled: removable,
      ),
      MenuEntry(
        column ? tr('Delete column and shapes') : tr('Delete row and shapes'),
        () => _run(() => grids.removeTrack(track, withShapes: true)),
        enabled: removable,
      ),
    ];
  }

  /// Menu on selected cells, `grid-cells-context-menu*` in Penpot.
  List<MenuEntry> _cellEntries() {
    final grids = _controller.grids;
    final isArea = grids.formsArea;
    return [
      if (grids.selection.length > 1)
        MenuEntry(tr('Merge cells'), () => _run(grids.merge), enabled: isArea)
      else
        MenuEntry(tr('Create area'), () => _run(grids.createArea)),
      MenuEntry(
        tr('Create board'),
        () => _run(grids.createBoard),
        enabled: isArea,
      ),
      MenuEntry(
        tr('Copy rows'),
        () => grids.copyTracks(column: false),
        enabled: grids.completes(column: false),
      ),
      MenuEntry(
        tr('Copy columns'),
        () => grids.copyTracks(column: true),
        enabled: grids.completes(column: true),
      ),
      MenuEntry(
        tr('Paste'),
        () => _run(grids.pasteTracks),
        enabled: grids.canPasteTracks,
      ),
    ];
  }

  /// Entries and order as in Penpot's `context_menu.cljs`.
  /// Everything below the mouse, also what is covered. One layer alone needs no
  /// list.
  MenuEntry? _layersEntry(Offset at) {
    final layers = _viewport.currentState?.layersAt(at) ?? const [];
    if (layers.length < 2) return null;
    return MenuEntry.group(tr('Select layer'), [
      for (final layer in layers)
        MenuEntry.layer(
          layer.name,
          () => _controller.select([layer.id]),
          icon: layerIcon(layer),
          checked: _controller.selection.contains(layer.id),
          onPoint: (on) =>
              _viewport.currentState?.highlight(on ? layer.id : null),
        ),
    ], gap: true);
  }

  /// Menu at the position [at] of the canvas, without it for the layer list.
  List<MenuEntry> _menuEntries(Offset? at) {
    const command = MenuEntry.command;
    final world = at == null ? null : _viewport.currentState?.toWorld(at);
    if (at == null) {
      _menuGuide = null;
      _menuGrid = null;
    }
    if (_controller.isReadOnly) {
      return [_interfaceEntry(), if (_controller.focus.isActive) _focusEntry()];
    }
    if (_menuGuide case final guide?) {
      return [
        MenuEntry.colors(
          tr('Change color'),
          Guide.palette,
          selected: guide.color,
          onColor: (hex) => _controller.guides.recolor(guide.id, hex),
        ),
        MenuEntry(
          tr('Remove guide'),
          () => _controller.guides.remove(guide.id),
          gap: true,
        ),
      ];
    }
    switch (_menuGrid) {
      case TrackHeadHit(:final track):
        return _trackEntries(track);
      case CellHit() || CellSideHit():
        return _cellEntries();
      default:
        break;
    }
    final paste = MenuEntry(
      tr('Paste'),
      () => _paste(at: world),
      keys: command('V'),
    );
    if (_controller.selection.isEmpty) {
      return [
        paste,
        // The others have a shortcut for it.
        if (isTouchDevice) _plainPasteEntry(at: world),
        _interfaceEntry(),
        if (_controller.focus.isActive) _focusEntry(),
      ];
    }
    const block = MenuEntry.block;
    // What is not possible right now is missing here. In the menu bar it is
    // gray.
    const usable = MenuEntry.usable;
    final only = _controller.selectedShapes.singleOrNull;
    final isBoard = only?.type == ShapeType.frame;
    final combines = usable(_combineEntries());
    return [
      MenuEntry(tr('Copy'), _copy, keys: command('C')),
      if (_remote != null) _linkEntry(),
      MenuEntry(tr('Cut'), _cut, keys: command('X')),
      paste,
      MenuEntry(tr('Duplicate'), _duplicate, keys: command('D')),
      MenuEntry.group(tr('Copy/Paste as…'), [
        ...usable(_copyAsEntries()),
        ...block([
          ...usable([_copyTextEntry(), ..._propsEntries()]),
          _plainPasteEntry(at: world),
        ]),
      ]),
      ...block([?(at == null ? null : _layersEntry(at)), ..._orderEntries()]),
      ...block(usable(_flipEntries())),
      ...block(usable([_thumbnailEntry()])),
      ...block([
        ...usable([_renameEntry()]),
        ...usable(_groupEntries()),
      ]),
      _focusEntry(gap: true),
      if (only != null && !isBoard)
        MenuEntry(tr('Edit'), _controller.enterSelection, keys: '↵'),
      // “Edit” crops an image.
      ...usable([..._imageEntries().skip(1), ..._flattenEntries()]),
      if (combines.isNotEmpty)
        MenuEntry.group(tr('Path'), [
          ...combines,
          if (only?.type == ShapeType.boolean)
            ...block(usable(_flattenEntries().take(1).toList())),
        ]),
      ..._visibilityEntries(),
      if (isBoard && _controller.prototype.isActive) _flowEntry(only!),
      ...block(usable(_layoutEntries())),
      ...block(usable(_componentMenu())),
      if (_controller.guides.selectionHasGuides)
        MenuEntry(
          tr('Clear board guides'),
          _controller.guides.removeFromSelection,
          gap: true,
        ),
      MenuEntry(tr('Delete'), _delete, keys: '⌫', gap: true),
    ];
  }

  MenuEntry _flowEntry(Shape board) {
    final prototype = _controller.prototype;
    final flow = prototype.flowFrom(board.id);
    return flow == null
        ? MenuEntry(tr('Flow start'), () => prototype.addFlow(board.id))
        : MenuEntry(
            tr('Delete flow start'),
            () => prototype.removeFlow(flow.id),
          );
  }

  MenuEntry _interfaceEntry() =>
      MenuEntry(tr('Show / Hide UI'), _togglePanels, keys: r'\');

  MenuEntry _linkEntry() => MenuEntry(
    tr('Copy link'),
    _copyLink,
    keys: MenuEntry.option('⇧C'),
    enabled: _remote != null,
  );

  MenuEntry _focusEntry({bool gap = false}) => MenuEntry(
    _controller.focus.isActive ? tr('Focus off') : tr('Focus on'),
    _toggleFocus,
    keys: 'F',
    gap: gap,
    enabled: _controller.focus.isActive || _controller.selection.isNotEmpty,
  );

  void _toggleScaling() =>
      _controller.scalesContent = !_controller.scalesContent;

  void _distribute({required bool horizontal}) {
    if (_controller.canDistribute) {
      _controller.distributeSelection(horizontal: horizontal);
    }
  }

  void _toggleHidden() {
    final shapes = _controller.selectedShapes;
    _controller.setAllHidden(shapes, !shapes.every((s) => s.hidden));
  }

  void _toggleBlocked() {
    final shapes = _controller.selectedShapes;
    _controller.setAllBlocked(shapes, !shapes.every((s) => s.blocked));
  }

  List<MenuEntry> _visibilityEntries() {
    final shapes = _controller.selectedShapes;
    final any = shapes.isNotEmpty;
    return [
      MenuEntry(
        any && shapes.every((s) => s.hidden) ? tr('Show') : tr('Hide'),
        _toggleHidden,
        keys: MenuEntry.command('⇧H'),
        enabled: any,
      ),
      MenuEntry(
        any && shapes.every((s) => s.blocked) ? tr('Unlock') : tr('Lock'),
        _toggleBlocked,
        keys: MenuEntry.command('⇧L'),
        enabled: any,
      ),
    ];
  }

  MenuEntry _renameEntry() => MenuEntry(
    tr('Rename'),
    _rename,
    keys: MenuEntry.option('N'),
    enabled: _controller.selection.length == 1,
  );

  MenuEntry _thumbnailEntry() => MenuEntry(
    _controller.isThumbnail ?? false
        ? tr('Remove thumbnail')
        : tr('Set as thumbnail'),
    _controller.toggleThumbnail,
    keys: '⇧T',
    enabled: _controller.isThumbnail != null,
  );

  void _toggleFocus() =>
      _controller.focus.toggle(zoom: _viewport.currentState?.zoomToSelection);

  // The following sections are in the menu on the canvas and, on the Mac, in
  // the menu bar.

  /// With copied layers, it replaces the selected one.
  MenuEntry _plainPasteEntry({Offset? at, VoidCallback? onTap}) => MenuEntry(
    _controller.canPaste && _controller.selection.length == 1
        ? tr('Paste to replace')
        : tr('Paste without formatting'),
    onTap ?? () => _paste(at: at, plain: true),
    keys: MenuEntry.command('⇧V'),
  );

  List<MenuEntry> _orderEntries() {
    const command = MenuEntry.command;
    final any = _controller.selection.isNotEmpty;
    return [
      for (final (label, order, keys) in [
        (tr('Bring forward'), StackOrder.forward, '↑'),
        (tr('Bring to front'), StackOrder.front, '⇧↑'),
        (tr('Send backward'), StackOrder.backward, '↓'),
        (tr('Send to back'), StackOrder.back, '⇧↓'),
      ])
        MenuEntry(
          label,
          () => _controller.reorderSelection(order),
          keys: command(keys),
          enabled: any,
        ),
    ];
  }

  List<MenuEntry> _flipEntries() => [
    MenuEntry(
      tr('Flip vertical'),
      () => _controller.flipSelection(horizontal: false),
      keys: '⇧V',
      enabled: _controller.canRotateSelection,
    ),
    MenuEntry(
      tr('Flip horizontal'),
      () => _controller.flipSelection(horizontal: true),
      keys: '⇧H',
      enabled: _controller.canRotateSelection,
    ),
  ];

  List<MenuEntry> _groupEntries() => [
    MenuEntry(
      tr('Ungroup'),
      () => _run(_controller.ungroupSelection),
      keys: '⇧G',
      enabled: _controller.canUngroup,
    ),
    MenuEntry(
      tr('Group'),
      () => _run(_controller.groupSelection),
      keys: MenuEntry.command('G'),
      enabled: _controller.selection.isNotEmpty,
    ),
    MenuEntry(
      tr('Mask'),
      () => _run(_controller.maskSelection),
      keys: MenuEntry.command('M'),
      enabled: _controller.canMask,
    ),
    MenuEntry(
      tr('Unmask'),
      _controller.unmaskSelection,
      keys: MenuEntry.command('⇧M'),
      enabled: _controller.canUnmask,
    ),
    MenuEntry(
      tr('Selection to board'),
      () => _run(_controller.boardFromSelection),
      keys: MenuEntry.command('G', alt: true),
      enabled: _controller.selection.isNotEmpty,
    ),
  ];

  List<MenuEntry> _imageEntries() {
    final only = _controller.selectedShapes.singleOrNull;
    final crops = only != null && ImageCropper.canCrop(only);
    return [
      MenuEntry(
        tr('Crop image'),
        () => _controller.crop.start(only!.id),
        keys: '↵',
        enabled: crops,
      ),
      MenuEntry(
        tr('Reset crop'),
        () => _controller.crop.reset(only!),
        enabled: crops && ImageCropper.isCropped(only),
      ),
    ];
  }

  List<MenuEntry> _combineEntries() {
    final combines = _controller.canCombine;
    return [
      for (final (index, kind) in BoolKind.values.indexed)
        MenuEntry(
          CombineBar.labelOf(kind),
          () => _combine(kind),
          keys: MenuEntry.command('UDIE'[index], alt: true),
          enabled: combines,
        ),
    ];
  }

  List<MenuEntry> _flattenEntries() => [
    MenuEntry(
      tr('Flatten'),
      () => _run(_controller.flattenSelection),
      enabled: _controller.canFlatten,
    ),
    MenuEntry(
      tr('Stroke to path'),
      () => _run(_controller.outlineStrokes),
      enabled: _controller.canOutlineStrokes,
    ),
  ];

  List<MenuEntry> _layoutEntries() {
    final adds = _controller.canAddLayout;
    return [
      MenuEntry(
        tr('Add flex layout'),
        () => _run(_controller.toggleLayout),
        keys: '⇧A',
        enabled: adds,
      ),
      MenuEntry(
        tr('Add grid layout'),
        _toggleGrid,
        keys: MenuEntry.command('⇧A'),
        enabled: adds,
      ),
      if (_controller.selectedShapes.every((shape) => shape.isGrid) &&
          _controller.canRemoveLayout)
        MenuEntry(
          tr('Remove grid layout'),
          _toggleGrid,
          keys: MenuEntry.command('⇧A'),
        )
      else
        MenuEntry(
          tr('Remove flex layout'),
          () => _run(_controller.toggleLayout),
          keys: '⇧A',
          enabled: _controller.canRemoveLayout,
        ),
    ];
  }

  List<MenuEntry> _componentMenu() {
    final variants = _controller.variants;
    final keys = MenuEntry.command('K');
    final creates = _controller.canCreateComponent;
    return [
      MenuEntry(
        tr('Create component'),
        _createComponent,
        keys: keys,
        enabled: creates,
      ),
      if (creates && _controller.selection.length > 1)
        MenuEntry(
          tr('Create multiple components'),
          () =>
              _run(() => _controller.createComponentFromSelection(each: true)),
        ),
      if (variants.canCreate)
        MenuEntry(tr('Create variant'), variants.create, keys: keys),
      if (variants.canAdd)
        MenuEntry(tr('Create variant'), variants.add, keys: keys),
      if (variants.canCombine)
        MenuEntry(tr('Combine as variants'), variants.combine),
      ...componentEntries(
        context,
        _controller,
        onNotice: _notify,
        onShowMain: _showMain,
        onAnnotate: _annotate,
      ),
    ];
  }

  List<MenuEntry> _exportEntries() {
    final any = _controller.selection.isNotEmpty;
    return [
      for (final (label, patch) in [
        (tr('Export as PNG'), {'scale': 2}),
        (tr('Export as SVG'), {'type': 'svg'}),
        (tr('Export as PDF'), {'type': 'pdf'}),
      ])
        MenuEntry(
          label,
          () => _export([
            for (final shape in _controller.selectedShapes)
              (shape: shape, spec: ExportSpec.initial.patched(patch)),
          ]),
          enabled: any,
        ),
    ];
  }

  List<MenuEntry> _propsEntries() => [
    MenuEntry(
      tr('Copy properties'),
      _copyProps,
      keys: MenuEntry.command('C', alt: true),
      enabled: _controller.canCopyProps,
    ),
    MenuEntry(
      tr('Paste properties'),
      _pasteProps,
      keys: MenuEntry.command('V', alt: true),
      enabled: _controller.selection.isNotEmpty,
    ),
  ];

  List<MenuEntry> _copyAsEntries() {
    final any = _controller.selection.isNotEmpty;
    return [
      MenuEntry(tr('Copy as CSS'), () => _copyCode(svg: false), enabled: any),
      MenuEntry(
        tr('Copy as CSS (nested layers)'),
        () => _copyCode(svg: false, nested: true),
        enabled: any,
      ),
      MenuEntry(tr('Copy as SVG'), () => _copyCode(svg: true), enabled: any),
      MenuEntry(
        tr('Copy as image'),
        _copyAsImage,
        enabled:
            _controller.selectedShapes.singleOrNull?.type == ShapeType.frame,
      ),
    ];
  }

  MenuEntry _copyTextEntry() => MenuEntry(
    tr('Copy as text'),
    _copyText,
    enabled: _controller.hasSelectedWords,
  );

  // --- Menu bar on macOS --------------------------------------------------

  /// What the menu bar shows: everything the program can do. What is not
  /// possible right now is grayed out. “Window” and what else macOS can do
  /// itself is added in [NativeMenu].
  List<MenuEntry> _nativeMenu() {
    final open = _controller.document != null && _viewed == null;
    final menus = [
      MenuEntry.group(kAppName, [
        MenuEntry(
          tr('MCP server'),
          () => setState(() => _showConnect = !_showConnect),
          enabled: open && _server != null,
        ),
        ..._profileEntries(),
      ]),
      MenuEntry.group(tr('File'), _fileMenu()),
      if (open) ...[
        MenuEntry.group(tr('Edit'), _editMenu()),
        for (final menu in [
          MenuEntry.group(tr('Object'), _objectMenu()),
          MenuEntry.group(tr('Text'), _textMenu()),
        ])
          _controller.isReadOnly ? menu.underDialog : menu,
        MenuEntry.group(tr('View'), _viewMenu()),
        if (_plugins != null) MenuEntry.group(tr('Plugins'), _pluginMenu()),
      ],
      MenuEntry.group(tr('Help'), _helpMenu()),
    ];
    return _isFront && _viewed == null
        ? menus
        : [for (final menu in menus) menu.underDialog];
  }

  List<MenuEntry> _fileMenu() {
    const command = MenuEntry.command;
    final open = _controller.document != null;
    return [
      if (open) MenuEntry(tr('Go to dashboard'), _toDashboard),
      ...MenuEntry.block(widget.window.fileMenu()),
      MenuEntry(tr('New File'), _create, keys: command('N'), gap: true),
      MenuEntry(tr('Open file'), _open, keys: command('O')),
      if (_recent case final recent?)
        MenuEntry.group(tr('Recent files'), [
          for (final path in recent.paths)
            MenuEntry(recent.labelOf(path), () => _openRecent(path)),
          MenuEntry(
            tr('Clear list'),
            recent.clear,
            enabled: recent.paths.isNotEmpty,
            gap: true,
          ),
        ]),
      if (open) ...[
        MenuEntry(tr('Save'), _save, keys: command('S'), gap: true),
        if (_remote != null)
          MenuEntry(
            tr('Save automatically'),
            _toggleAutoSave,
            checked: _settings.autoSave,
          ),
        if (_remote != null)
          MenuEntry(
            tr('Save a copy on this device'),
            _saveAs,
            keys: command('⇧S'),
          )
        else if (FileGateway.keepsPlaces)
          MenuEntry(tr('Save as'), _saveAs, keys: command('⇧S')),
        if (_remoteFile != null && _mayEdit)
          MenuEntry(
            _libraries.isShared
                ? tr('Unpublish Library')
                : tr('Add as Shared Library'),
            () => unawaited(_toggleShared()),
            gap: true,
          ),
        if (_versions.isAvailable && _mayEdit) ...[
          MenuEntry(tr('Pin this version'), _pinVersion, gap: true),
          MenuEntry(
            tr('Version history'),
            _showVersionHistory,
            keys: historyKeys,
          ),
        ],
        if (!_controller.isReadOnly)
          MenuEntry(tr('Insert image'), _insertImages, keys: '⇧K', gap: true),
        MenuEntry(tr('Libraries'), _manageLibraries),
        if (widget.fonts != null) MenuEntry(tr('Fonts'), _manageFonts),
        MenuEntry(tr('Export'), _exportMany, keys: command('⇧E'), gap: true),
        MenuEntry.group(tr('Export selection'), _exportEntries()),
        MenuEntry(
          tr('Export boards as PDF'),
          _exportBoards,
          enabled: _boards.isNotEmpty,
        ),
      ],
      MenuEntry(tr('Open from server'), _openRemote, gap: true),
      if (open)
        MenuEntry(
          _remote == null
              ? tr('Save on the server')
              : tr('Save as a new file on the server'),
          _saveRemote,
        ),
    ];
  }

  List<MenuEntry> _undoEntries() => [
    MenuEntry(
      tr('Undo'),
      _undo,
      keys: MenuEntry.command('Z'),
      enabled: _controller.canUndo,
    ),
    MenuEntry(
      tr('Redo'),
      _redo,
      keys: MenuEntry.command('⇧Z'),
      enabled: _controller.canRedo,
    ),
  ];

  List<MenuEntry> _searchEntries() => [
    MenuEntry(
      trIn('menu', 'Find'),
      () => _toggleSearch(replaces: false),
      keys: MenuEntry.command('F'),
    ),
    MenuEntry(
      tr('Find and Replace'),
      () => _toggleSearch(replaces: true),
      keys: replaceKeys,
    ),
  ];

  List<MenuEntry> _editMenu() {
    const command = MenuEntry.command;
    const cause = SelectionChangedCause.toolbar;
    final any = _controller.selection.isNotEmpty;
    return [
      ..._undoEntries(),
      MenuEntry(
        tr('Cut'),
        () => _onText(const CopySelectionTextIntent.cut(cause), _cut),
        keys: command('X'),
        gap: true,
        inDialogs: true,
      ),
      MenuEntry(
        tr('Copy'),
        () => _onText(CopySelectionTextIntent.copy, _copy),
        keys: command('C'),
        inDialogs: true,
      ),
      MenuEntry(
        tr('Paste'),
        () => _onText(const PasteTextIntent(cause), _paste),
        keys: command('V'),
        inDialogs: true,
      ),
      _plainPasteEntry(
        onTap: () => _onText(
          const PastePlainIntent(cause),
          () => _paste(plain: true),
          instead: const PasteTextIntent(cause),
        ),
      ),
      MenuEntry(tr('Duplicate'), _duplicate, keys: command('D'), enabled: any),
      MenuEntry(
        tr('Delete'),
        () => _onText(const DeleteCharacterIntent(forward: false), _delete),
        inDialogs: true,
      ),
      MenuEntry(
        tr('Select all'),
        () => _onText(const SelectAllTextIntent(cause), _selectAll),
        keys: command('A'),
        gap: true,
        inDialogs: true,
      ),
      MenuEntry(
        tr('Clear selection'),
        () => _controller.select(const []),
        enabled: any,
      ),
      MenuEntry(
        tr('Select next layer'),
        _controller.selectSibling,
        enabled: any,
      ),
      MenuEntry(
        tr('Select previous layer'),
        () => _controller.selectSibling(back: true),
        enabled: any,
      ),
      ...MenuEntry.block(_searchEntries()),
      ...MenuEntry.block(_propsEntries()),
      ..._copyAsEntries(),
      _copyTextEntry(),
      _linkEntry(),
    ];
  }

  List<MenuEntry> _objectMenu() {
    final aligns = _controller.canAlign;
    final distributes = _controller.canDistribute;
    return [
      ..._groupEntries(),
      MenuEntry.group(tr('Arrange'), _orderEntries(), gap: true),
      MenuEntry.group(tr('Align'), [
        for (final edge in AlignEdge.values)
          MenuEntry(
            edge.label,
            () => _controller.alignSelection(edge),
            enabled: aligns,
            gap: edge == AlignEdge.top,
          ),
        for (final horizontal in const [true, false])
          MenuEntry(
            horizontal
                ? tr('Distribute horizontally')
                : tr('Distribute vertically'),
            () => _distribute(horizontal: horizontal),
            keys: MenuEntry.command(horizontal ? '⇧H' : '⇧V', alt: true),
            enabled: distributes,
            gap: horizontal,
          ),
      ]),
      ..._flipEntries(),
      MenuEntry.group(tr('Path'), [
        ..._combineEntries(),
        ...MenuEntry.block(_flattenEntries()),
      ], gap: true),
      MenuEntry.group(tr('Image'), _imageEntries()),
      MenuEntry.group(tr('Layout'), _layoutEntries()),
      MenuEntry.group(tr('Component'), _componentMenu()),
      ...MenuEntry.block([_renameEntry(), _thumbnailEntry()]),
      ...MenuEntry.block(_visibilityEntries()),
    ];
  }

  List<MenuEntry> _textMenu() {
    final texts = _controller.selectedTexts;
    final styles = _controller.textStyles;
    final any = texts.isNotEmpty;
    final values = commonTextAttrs(_controller.selectedContents);
    MenuEntry choice(
      String label,
      String key,
      String value, {
      String off = '',
      String keys = '',
      bool gap = false,
    }) {
      final active = values[key] == value;
      return MenuEntry(
        label,
        () => _controller.formatText(label, {
          key: active && off.isNotEmpty ? off : value,
        }),
        keys: keys,
        enabled: any,
        checked: active,
        gap: gap,
      );
    }

    return [
      MenuEntry(
        tr('Bold'),
        () => _run(styles.toggleBold),
        keys: MenuEntry.command('B'),
        enabled: any,
        checked: styles.isBold,
      ),
      MenuEntry(
        tr('Italic'),
        () => _run(styles.toggleItalic),
        keys: MenuEntry.command('I'),
        enabled: any,
        checked: styles.isItalic,
      ),
      choice(
        tr('Underline'),
        'textDecoration',
        'underline',
        off: 'none',
        keys: MenuEntry.command('U'),
      ),
      choice(
        tr('Strikethrough'),
        'textDecoration',
        'line-through',
        off: 'none',
        keys: MenuEntry.option('⇧5'),
      ),
      choice(tr('Align left'), 'textAlign', 'left', gap: true),
      choice(tr('Align center'), 'textAlign', 'center'),
      choice(tr('Align right'), 'textAlign', 'right'),
      choice(tr('Justify'), 'textAlign', 'justify'),
      for (final (label, grow) in [
        (tr('Fixed'), 'fixed'),
        (tr('Auto width'), 'auto-width'),
        (tr('Auto height'), 'auto-height'),
      ])
        MenuEntry(
          label,
          () => _controller.setGrowType(grow),
          enabled: any,
          checked:
              any &&
              texts.every((s) => (s.json['growType'] ?? 'fixed') == grow),
          gap: grow == 'fixed',
        ),
    ];
  }

  List<MenuEntry> _viewMenu() => [
    ..._viewEntries(),
    MenuEntry(
      _showHistory ? tr('Hide history') : tr('Show history'),
      _toggleHistory,
      keys: historyKeys,
      gap: true,
    ),
    _focusEntry(),
    ...MenuEntry.block(_zoomMenu()),
    ...MenuEntry.block([_scaleEntry(), ..._snapEntries()]),
    MenuEntry(tr('Play prototype'), _play, gap: true),
  ];

  List<MenuEntry> _pluginMenu() => [
    MenuEntry(tr('Plugins manager'), _managePlugins, keys: pluginKeys),
    for (final (index, plugin) in _plugins!.installed.indexed)
      MenuEntry(
        plugin.name,
        () => unawaited(_plugins.open(plugin)),
        gap: index == 0,
      ),
  ];

  List<MenuEntry> _helpMenu() => [
    for (final (label, address) in [
      (tr('Help Center'), 'https://help.penpot.app/'),
      (tr('Community'), 'https://community.penpot.app/'),
      (tr('Tutorials'), 'https://www.youtube.com/c/Penpot'),
      (tr('Libraries & Templates'), 'https://penpot.app/libraries-templates'),
    ])
      MenuEntry(label, () => unawaited(openLink(address))),
    MenuEntry(tr('Keyboard shortcuts'), _toggleShortcuts, keys: '?', gap: true),
    MenuEntry(tr('Show demo'), _openDemo),
    MenuEntry(
      tr('Release notes'),
      () => unawaited(showNews(context)),
      gap: true,
    ),
    if (UpdateScope.of(context) case final updates?)
      MenuEntry(
        updates.newer == null
            ? tr('Check for updates')
            : tr('{0} is available', ['$kAppName ${updates.newer}']),
        () => unawaited(lookForUpdates(context)),
      ),
  ];

  /// In a text field a command applies to the text in it, otherwise to the
  /// selection. Fields that do not know [intent] get [instead].
  void _onText(Intent intent, VoidCallback otherwise, {Intent? instead}) {
    final focus = FocusManager.instance.primaryFocus?.context;
    final field = focus?.findAncestorStateOfType<EditableTextState>();
    if (focus != null && field != null) {
      final isKnown = Actions.maybeFind(focus, intent: intent) != null;
      Actions.maybeInvoke(focus, isKnown ? intent : instead ?? intent);
    } else if (_isFront) {
      otherwise();
    }
  }

  void _selectAll() => _controller.paths.isActive
      ? _controller.paths.selectAll()
      : _controller.selectAll();

  // --- Structure ----------------------------------------------------------

  @override
  Widget build(BuildContext context) {
    final colors = PpTheme.of(context).colors;
    MenuEntry.keyMap = _settings.keys;
    if (_viewed case final viewed?) return _viewer(context, viewed);
    return CallbackShortcuts(
      bindings: _shortcuts,
      child: Focus(
        focusNode: _canvasFocus,
        autofocus: true,
        onKeyEvent: _onCanvasKey,
        child: ColoredBox(
          color: colors.backgroundPrimary,
          child: SafeArea(
            // The canvas stays where it is when the on-screen keyboard comes.
            maintainBottomViewPadding: true,
            child: ListenableBuilder(
              listenable: Listenable.merge([
                _controller,
                _recent,
                _search,
                _plugins,
              ]),
              builder: (context, _) => NativeMenu(
                name: kAppName,
                entries: _nativeMenu,
                window: widget.window.windowMenu,
                isActive: TabScope.isActiveOf(context),
                child: LayoutBuilder(
                  builder: (context, constraints) {
                    // Narrow windows and tablets in portrait only show one
                    // sidebar, on the phone it lies above the canvas.
                    final narrow = constraints.maxWidth < 900;
                    final tiny = constraints.maxWidth < 640;
                    final hasDocument = _controller.document != null;
                    final left =
                        hasDocument && _showLeft && !(narrow && _showRight);
                    final right =
                        hasDocument &&
                        _showRight &&
                        (!tiny ||
                            _asksForRight ||
                            !isTouchDevice && _controller.selection.isNotEmpty);
                    final leftWidth = !left || tiny
                        ? 0.0
                        : narrow
                        ? kPanelWidth
                        : _leftWidth;
                    final rightWidth = !right || tiny
                        ? 0.0
                        : narrow
                        ? kPanelWidth
                        : _rightWidth;
                    return Stack(
                      fit: StackFit.expand,
                      children: [
                        Row(
                          crossAxisAlignment: CrossAxisAlignment.stretch,
                          children: [
                            if (left && !tiny)
                              _leftPanel(context, narrow: narrow),
                            Expanded(
                              child: _workspace(
                                context,
                                left: left,
                                right: right,
                                narrow: narrow,
                              ),
                            ),
                            if (right && !tiny)
                              _rightPanel(context, narrow: narrow),
                          ],
                        ),
                        if (left && tiny)
                          Positioned(
                            top: 0,
                            left: 0,
                            bottom: 0,
                            child: _leftPanel(context, narrow: true),
                          ),
                        if (right && tiny)
                          Positioned(
                            top: 0,
                            right: 0,
                            bottom: 0,
                            child: _rightPanel(context, narrow: true),
                          ),
                        if (isTouchDevice && hasDocument)
                          Positioned.fill(
                            // It would cover the menu of the canvas.
                            child: Offstage(
                              offstage: _menuAt != null,
                              child: _touchBar(
                                constraints.biggest,
                                left: leftWidth,
                                right: rightWidth,
                                panels: narrow
                                    ? (left: left, right: right)
                                    : null,
                              ),
                            ),
                          ),
                        if (_news() case final news?)
                          _toast(
                            context,
                            news,
                            left: leftWidth,
                            right: rightWidth,
                          ),
                        if (_plugins?.session case final session?)
                          Positioned.fill(
                            child: PluginWindowLayer(session: session),
                          ),
                        if (_opening case final opening?)
                          Positioned.fill(
                            child: LoadingScreen(
                              name: opening.name,
                              onCancel: _cancelOpening,
                            ),
                          ),
                      ],
                    );
                  },
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }

  /// Whether the palette and its buttons are at the lower edge of the canvas.
  bool get _hasPalettes =>
      MediaQuery.sizeOf(context).width >= 640 && !_controller.isReadOnly;

  /// The keys for devices without a keyboard. [left] and [right] are the widths
  /// of the sidebars beside the canvas.
  Widget _touchBar(
    Size size, {
    required double left,
    required double right,
    required ({bool left, bool right})? panels,
  }) {
    final hasPalette = _hasPalettes && !_hidesPalettes;
    return TouchBar(
      controller: _controller,
      settings: _settings,
      canvas: Rect.fromLTRB(left, 0, size.width - right, size.height),
      onUndo: _undo,
      onRedo: _redo,
      onDelete: _delete,
      onInterface: _togglePanels,
      panels: panels,
      onPanel: ({required left}) => setState(() {
        if (left) {
          _showLeft = !(panels?.left ?? false);
          _showRight = false;
        } else {
          _showRight = !(panels?.right ?? false);
          _asksForRight = true;
          _showLeft = false;
        }
      }),
      palette: hasPalette && _palette != null ? PaletteBar.height + Sp.s : 0,
      corner: hasPalette && _palette == null
          ? Size(
              PaletteBar.closedWidth + (_showRulers ? Rulers.extent : 0),
              PaletteBar.height + Sp.xs,
            )
          : Size.zero,
    );
  }

  /// Whether the touch bar is in its place at the lower edge.
  bool get _hasBarBelow =>
      isTouchDevice &&
      _controller.document != null &&
      _settings.touchBarPlace == null &&
      !_settings.touchBarUpright;

  /// Whether the touch bar needs the whole width of the canvas, with nothing
  /// beside it.
  bool _fillsWithBar(BuildContext context, {required bool left}) {
    final width = MediaQuery.sizeOf(context).width;
    return _hasBarBelow &&
        width - (left && width >= 640 ? kPanelWidth : 0) < 760;
  }

  /// The canvas and what floats above it.
  Widget _workspace(
    BuildContext context, {
    required bool left,
    required bool right,
    required bool narrow,
  }) => Stack(
    fit: StackFit.expand,
    children: [
      _canvas(context),
      if (_controller.document != null) ...[
        if (!left)
          Positioned(
            top: 48,
            left: Sp.m,
            child: RevealButton(
              icon: 'arrow-right',
              label: tr('Show left sidebar'),
              onTap: () => setState(() {
                _showLeft = true;
                if (narrow) _showRight = false;
              }),
            ),
          ),
        if (!right && (isTouchDevice || !_showRight))
          Positioned(
            top: 48,
            right: Sp.m,
            child: RevealButton(
              icon: 'arrow-left',
              label: tr('Show right sidebar'),
              onTap: () => setState(() {
                _showRight = _asksForRight = true;
                if (narrow) _showLeft = false;
              }),
            ),
          ),
        // Saving can be reached without the sidebar too.
        if (!right)
          Positioned(
            right: Sp.m,
            bottom:
                (_palette == null || _hidesPalettes
                    ? Sp.m
                    : Sp.m + PaletteBar.height + Sp.m) +
                (_fillsWithBar(context, left: left)
                    ? TouchBar.height + Sp.m
                    : 0),
            child: Container(
              padding: const EdgeInsets.all(Sp.xs),
              decoration: BoxDecoration(
                color: PpTheme.of(context).colors.backgroundPrimary,
                borderRadius: BorderRadius.circular(8),
              ),
              child: Row(
                mainAxisSize: MainAxisSize.min,
                spacing: Sp.m,
                children: _actions(),
              ),
            ),
          ),
      ],
      if (_server case final server? when _showConnect)
        Positioned(
          top: Rulers.extent + Sp.s,
          left: Sp.s,
          right: Sp.s,
          child: Align(
            alignment: Alignment.topRight,
            child: ConnectPanel(
              server: server,
              onNotice: _notify,
              onClose: () => setState(() => _showConnect = false),
            ),
          ),
        ),
    ],
  );

  /// What is to be said right now, `null` nothing.
  Widget? _news() => _message != null
      ? _note(_message!)
      : _sync.isBehind
      ? _serverNews()
      : _libraries.updates.isNotEmpty
      ? _libraryNews()
      : null;

  Widget _note(String text) {
    final line = Text(text, style: _toastStyle);
    if (!_isProgress) return line;
    return Row(
      mainAxisSize: MainAxisSize.min,
      spacing: Sp.m,
      children: [
        const PpLoader(width: 40),
        Flexible(child: line),
      ],
    );
  }

  TextStyle get _toastStyle => PpTheme.of(context).type.bodySmall;

  /// Only if something did not arrive by itself.
  Widget _serverNews() => Row(
    mainAxisSize: MainAxisSize.min,
    spacing: Sp.m,
    children: [
      Flexible(
        child: Text(
          tr('Somebody has changed this file on the server.'),
          style: _toastStyle,
        ),
      ),
      PpButton(label: tr('Update'), primary: true, onTap: _takeNews),
    ],
  );

  /// Like `notify-sync-file` in Penpot.
  Widget _libraryNews() => Row(
    mainAxisSize: MainAxisSize.min,
    spacing: Sp.s,
    children: [
      Flexible(
        child: Text(
          tr('There are updates in shared libraries'),
          style: _toastStyle,
        ),
      ),
      PpButton(
        label: tr('More info'),
        onTap: () => _manageShared(LibraryTab.updates),
      ),
      PpButton(label: tr('Dismiss'), onTap: _libraries.ignore),
      PpButton(
        label: tr('Update'),
        primary: true,
        onTap: () {
          _controller.stopTextEditing();
          _libraries.update();
        },
      ),
    ],
  );

  void _showRightTab(_RightTab tab) {
    setState(() {
      _rightTab = tab;
      _showHistory = false;
    });
    _controller.prototype.isActive = tab == _RightTab.prototype;
    _syncRights();
  }

  /// Opens the viewer in a tab of its own, at [boardId] or, if not given, at
  /// the board of the selection. It shows the file as it is now.
  void _play([
    String? boardId,
    ViewSection section = ViewSection.interactions,
  ]) {
    final page = _controller.page;
    if (page == null) return;
    _controller
      ..stopTextEditing()
      ..cancelInteraction();
    final selected = _controller.selection.firstOrNull;
    final board =
        [
              if (page[selected ?? ''] case final shape?) ...[
                shape,
                ...page.ancestorsOf(shape.id),
              ],
            ]
            .where((shape) => shape.type == ShapeType.frame && !shape.isRoot)
            .lastOrNull;
    unawaited(
      _goTo(
        ViewStart(
          document: _controller.document!,
          pageId: page.id,
          boardId: boardId ?? board?.id ?? flowsOf(page).firstOrNull?.board,
          remote: _remoteFile,
          origin: _origin,
          section: section,
        ),
      ),
    );
  }

  Widget _viewer(BuildContext context, ViewStart viewed) => NativeMenu(
    name: kAppName,
    entries: _nativeMenu,
    window: widget.window.windowMenu,
    isActive: TabScope.isActiveOf(context),
    child: Stack(
      fit: StackFit.expand,
      children: [
        PrototypeViewer(
          key: ObjectKey(viewed),
          controller: _controller,
          renderer: _renderer,
          boardId: viewed.boardId,
          section: viewed.section,
          onUrl: (url) => unawaited(openLink(url)),
          onExport: _exportSelection,
          origin: viewed.origin,
          onHome: () {
            _tabs.open(const DashboardStart(), from: widget.tab);
            unawaited(widget.window.close(widget.tab));
          },
          onClose: () => unawaited(widget.window.close(widget.tab)),
          onShare: viewed.remote == null
              ? null
              : () => unawaited(_share(context, _controller.page!.id)),
          comments: !_comments.isAvailable
              ? null
              : (desk: _comments, onHidesResolved: _hideResolved),
        ),
        if (_message case final message?) _toast(context, _note(message)),
      ],
    ),
  );

  void _hideResolved(bool value) =>
      _comments.hidesResolved = _settings.hidesResolved = value;

  /// Opens the share links in the viewer [viewer]. They show what is on the
  /// server.
  Future<void> _share(BuildContext viewer, String pageId) async {
    final viewed = _viewed?.remote;
    final isSaved = viewed == null
        ? await _persist()
        : !viewed.differs(_controller.document!);
    final remote = viewed ?? _remoteFile;
    if (remote == null || !viewer.mounted) return;
    await showShareDialog(
      viewer,
      remote: remote,
      pageId: pageId,
      isSaved: isSaved,
    );
  }

  /// Whether people can be invited to the team of the file. Penpot only shows
  /// that to its admins, and not in the team that everyone has for themselves.
  bool get _mayInvite {
    final team = _dash.team;
    return team != null &&
        !team.isDefault &&
        team.isAdmin &&
        team.id == _remoteFile?.file.teamId;
  }

  /// Buttons at the top right.
  List<Widget> _actions() => [
    CommentButton(
      controller: _controller,
      desk: _comments,
      onTap: _toggleComments,
    ),
    if (!_controller.isReadOnly)
      PpIconButton(
        icon: 'history',
        label: tr('History'),
        width: Sp.xxl,
        active: _showHistory && _showRight,
        onTap: _toggleHistory,
      ),
    if (_mayInvite)
      PpIconButton(
        icon: 'share',
        label: tr('Share'),
        width: Sp.xxl,
        onTap: () => unawaited(
          DashboardMenus(
            _dash,
            _dashActions,
          ).invite(context, origin: InviteOrigin.workspace),
        ),
      ),
    PpIconButton(
      icon: 'play',
      label: tr('View mode ({0})', ['G V']),
      width: Sp.xxl,
      onTap: _play,
    ),
    PpIconButton(
      icon: 'download',
      label: tr('Save'),
      width: Sp.xxl,
      onTap: _busy ? null : _save,
    ),
  ];

  Widget _canvas(BuildContext context) => _controller.document == null
      ? Dashboard(
          desk: _dash,
          settings: _settings,
          fonts: widget.fonts,
          actions: _dashActions,
          device: _deviceFiles,
          kept: (_) => _offlineList() ?? const SizedBox.shrink(),
          offline: widget.offline,
        )
      : Stack(
          fit: StackFit.expand,
          children: [
            ClipRect(
              child: DragTarget<AssetDrag>(
                onWillAcceptWithDetails: (details) =>
                    details.data.kind == AssetKind.components &&
                    !_controller.isReadOnly,
                onAcceptWithDetails: _dropComponent,
                builder: (context, _, _) => EditorViewport(
                  key: _viewport,
                  controller: _controller,
                  renderer: _renderer,
                  focusNode: _canvasFocus,
                  onPlay: _play,
                  onPress: _comments.close,
                  onComment: _placeComment,
                  onPointer: _showPointer,
                  onUndo: _undo,
                  onRedo: _redo,
                  onPen: () => _settings.penSeen = true,
                  fingersPan: _settings.penSeen && _settings.fingersPan,
                  inspecting: _controller.isReadOnly,
                  onMenu: (at, {guide, grid}) => setState(() {
                    _menuGuide = guide;
                    _menuGrid = grid;
                    _menuAt = at;
                  }),
                  onNotice: _notify,
                ),
              ),
            ),
            CanvasScrollbars(controller: _controller),
            Rulers(controller: _controller, visible: _showRulers),
            GuideLayer(controller: _controller),
            if (_comments.isAvailable && (_settings.comments || _isCommenting))
              Positioned(
                left: _showRulers ? Rulers.extent : 0,
                top: _showRulers ? Rulers.extent : 0,
                right: 0,
                bottom: 0,
                child: CommentLayer(
                  controller: _controller,
                  desk: _comments,
                  origin: _showRulers
                      ? const Offset(Rulers.extent, Rulers.extent)
                      : Offset.zero,
                  onDone: _canvasFocus.requestFocus,
                ),
              ),
            if (_sync.room case final room?)
              Positioned.fill(
                child: LiveCursors(
                  controller: _controller,
                  room: room,
                  desk: _comments,
                ),
              ),
            Positioned(
              top: _showRulers ? 28 : Sp.s,
              left: 0,
              right: 0,
              child: Center(
                child: !_controller.isReadOnly
                    ? TipsBelow(
                        child: ToolPalette(
                          controller: _controller,
                          onImage: _insertImages,
                          onNotice: _notify,
                          onPlugins: _plugins == null ? null : _managePlugins,
                          mcp: _server,
                        ),
                      )
                    : _controller.mayEdit
                    ? Padding(
                        padding: const EdgeInsets.only(top: 6),
                        child: FittedBox(
                          fit: BoxFit.scaleDown,
                          child: ViewOnlyBar(
                            onDone: () => _showRightTab(_RightTab.design),
                          ),
                        ),
                      )
                    : null,
              ),
            ),
            if (_hasPalettes)
              Positioned(
                left: _hidesPalettes ? 0 : (_showRulers ? 22 : 0) + Sp.xs,
                right: _palette == null || _hidesPalettes ? null : Sp.xs,
                bottom: Sp.xs,
                child: PaletteBar(
                  controller: _controller,
                  kind: _hidesPalettes ? null : _palette,
                  collapsed: _hidesPalettes,
                  onKind: _setPalette,
                  onCollapse: () =>
                      setState(() => _hidesPalettes = !_hidesPalettes),
                  onNotice: _notify,
                ),
              ),
            if (_menuAt case final at?)
              Positioned.fill(
                child: CanvasMenu(
                  at: at,
                  entries: _menuEntries(at),
                  onClose: () {
                    _viewport.currentState?.highlight(null);
                    setState(() => _menuAt = null);
                  },
                ),
              ),
          ],
        );

  Widget _leftPanel(BuildContext context, {required bool narrow}) => _panel(
    context,
    width: narrow ? kPanelWidth : _leftWidth,
    edge: narrow
        ? null
        : Positioned(
            top: 0,
            right: 0,
            bottom: 0,
            child: ResizeEdge(
              onDrag: (dx) => setState(
                () => _leftWidth = (_leftWidth + dx).clamp(
                  kPanelWidth,
                  kLeftPanelMax,
                ),
              ),
            ),
          ),
    children: [
      FileHeader(
        controller: _controller,
        origin: _origin ?? tr('On this device'),
        isShared: _libraries.isShared,
        isOffline: _sync.isOffline,
        menu: _mainMenu,
        onBack: _toDashboard,
        onDashboardTab: () => _openProject(null),
        onOrigin: switch (_remoteFile?.file.projectId) {
          final project? => () => _openProject(project),
          null => null,
        },
      ),
      if (_showsShortcuts)
        Expanded(
          child: ShortcutPanel(settings: _settings, onClose: _toggleShortcuts),
        )
      else
        ..._leftTabs(context),
    ],
  );

  List<Widget> _leftTabs(BuildContext context) => [
    PpTabs<_LeftTab>(
      tabs: [for (final tab in _LeftTab.values) (tab, tab.label)],
      value: _leftTab,
      onChanged: (tab) => setState(() => _leftTab = tab),
      leading: PpIconButton(
        icon: 'arrow-left',
        label: tr('Hide left sidebar'),
        width: Sp.xxl,
        small: true,
        onTap: () => setState(() => _showLeft = false),
      ),
    ),
    Expanded(
      child: switch (_leftTab) {
        _LeftTab.layers => LayersTab(
          controller: _controller,
          search: _search,
          onNotice: _notify,
          onMenu: (at) =>
              unawaited(showPpMenu(context, at, _menuEntries(null))),
          onZoom: () => _viewport.currentState?.zoomToSelection(),
        ),
        _LeftTab.assets => LibraryPanel(
          controller: _controller,
          renderer: _renderer,
          onInsert: _insertComponent,
          onShow: _showMain,
          onNotice: _notify,
          onManage: _manageLibraries,
          onAddImages: _controller.isReadOnly ? null : _addComponents,
          onOpenLibrary: _openLibrary,
        ),
        _LeftTab.tokens => TokenPanel(
          controller: _controller,
          onNotice: _notify,
          onImport: _importTokens,
          onExport: _exportTokens,
          onManage: _manageLibraries,
          onOpenLibrary: _openLibrary,
        ),
      },
    ),
  ];

  Widget _rightPanel(BuildContext context, {required bool narrow}) => _panel(
    context,
    width: narrow ? kPanelWidth : _rightWidth,
    edge: narrow
        ? null
        : Positioned(
            top: 0,
            left: 0,
            bottom: 0,
            child: ResizeEdge(
              onDrag: (dx) => setState(
                () => _rightWidth = (_rightWidth - dx).clamp(
                  kPanelWidth,
                  kRightPanelMax,
                ),
              ),
            ),
          ),
    children: [
      ActionsHeader(
        controller: _controller,
        zoomMenu: _zoomPanel,
        people: switch (_sync.room) {
          final room? => LivePeople(room: room, desk: _comments),
          null => null,
        },
        actions: _actions(),
      ),
      if (_isCommenting) ...[
        PpTabs<bool>(
          tabs: [(true, tr('Comments'))],
          value: true,
          onChanged: (_) {},
          trailing: PpIconButton(
            icon: 'close',
            label: tr('Close comments'),
            onTap: _toggleComments,
          ),
        ),
        Expanded(
          child: CommentPanel(
            controller: _controller,
            desk: _comments,
            onOpen: _showComment,
            onHidesResolved: _hideResolved,
          ),
        ),
      ] else if (_showHistory && !_controller.isReadOnly) ...[
        PpTabs<bool>(
          tabs: [
            if (_versions.isAvailable) (true, tr('History')),
            (false, _versions.isAvailable ? tr('Actions') : tr('History')),
          ],
          value: _versions.isAvailable && _showVersions,
          onChanged: (value) => setState(() => _showVersions = value),
          trailing: PpIconButton(
            icon: 'close',
            label: tr('Close history'),
            onTap: _toggleHistory,
          ),
        ),
        Expanded(
          child: _versions.isAvailable && _showVersions
              ? VersionsPanel(
                  desk: _versions,
                  people: _comments,
                  onPreview: _previewVersion,
                  onRestore: _restoreVersion,
                )
              : HistoryPanel(controller: _controller),
        ),
      ] else if (_controller.scalesContent) ...[
        PpTabs<bool>(
          tabs: [(true, tr('Scale'))],
          value: true,
          onChanged: (_) {},
          trailing: PpIconButton(
            icon: 'close',
            label: tr('Stop scaling'),
            onTap: () => _controller.scalesContent = false,
          ),
        ),
        Expanded(child: ScalePanel(controller: _controller)),
      ] else if (!_controller.mayEdit)
        Expanded(child: _inspectPanel())
      else ...[
        PpTabs<_RightTab>(
          tabs: [for (final tab in _RightTab.values) (tab, tab.label)],
          value: _rightTab,
          onChanged: _showRightTab,
          trailing: narrow
              ? PpIconButton(
                  icon: 'arrow-right',
                  label: tr('Hide right sidebar'),
                  width: Sp.xxl,
                  small: true,
                  onTap: () => setState(() => _showLeft = _showRight = false),
                )
              : null,
        ),
        Expanded(
          child: switch (_rightTab) {
            _RightTab.design => DesignPanel(
              controller: _controller,
              renderer: _renderer,
              onNotice: _notify,
              onExport: _exportSelection,
            ),
            _RightTab.prototype => PrototypePanel(
              controller: _controller,
              onPlay: _play,
              onNotice: _notify,
            ),
            _RightTab.inspect => _inspectPanel(),
          },
        ),
      ],
    ],
  );

  Widget _inspectPanel() => InspectPanel(
    controller: _controller,
    onExport: _exportSelection,
    onWiden: () => setState(
      () => _rightWidth = _rightWidth > kPanelWidth * 1.5
          ? kPanelWidth
          : kRightPanelMax * 0.8,
    ),
  );

  Widget _panel(
    BuildContext context, {
    required double width,
    required Widget? edge,
    required List<Widget> children,
  }) => Container(
    width: width,
    color: PpTheme.of(context).colors.backgroundPrimary,
    child: Stack(
      children: [
        Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: children,
        ),
        ?edge,
      ],
    ),
  );

  /// Page “On this device” in the dashboard.
  Widget _deviceFiles(BuildContext context) {
    final theme = PpTheme.of(context);
    final list = _offlineList();
    return Center(
      child: SingleChildScrollView(
        padding: const EdgeInsets.all(Sp.l),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            // Bug reports ask for the version.
            Text('$kAppName $kAppVersion', style: theme.type.bodyLarge),
            const SizedBox(height: Sp.s),
            Text(
              _busy
                  ? tr('Loading file…')
                  : tr('Opens and saves .penpot files, offline too.'),
              style: theme.type.bodySmallMuted,
            ),
            const SizedBox(height: Sp.xl),
            Wrap(
              alignment: WrapAlignment.center,
              spacing: Sp.s,
              runSpacing: Sp.s,
              children: [
                for (final (index, (label, action)) in [
                  (tr('Open file'), _open),
                  (tr('New File'), _create),
                  (tr('Show demo'), _openDemo),
                ].indexed)
                  IntrinsicWidth(
                    child: PpButton(
                      label: label,
                      primary: index == 0,
                      onTap: _busy ? null : action,
                    ),
                  ),
              ],
            ),
            if (_recent case final recent? when recent.paths.isNotEmpty) ...[
              const SizedBox(height: Sp.xxl),
              Text(tr('Recent files'), style: theme.type.bodySmallMuted),
              const SizedBox(height: Sp.xs),
              for (final path in recent.paths.take(5))
                Hover(
                  builder: (context, hovered) => GestureDetector(
                    behavior: HitTestBehavior.opaque,
                    onTap: _busy ? null : () => _openRecent(path),
                    child: Container(
                      constraints: const BoxConstraints(maxWidth: 400),
                      padding: const EdgeInsets.symmetric(
                        horizontal: Sp.s,
                        vertical: Sp.xs,
                      ),
                      decoration: BoxDecoration(
                        color: hovered ? theme.colors.backgroundTertiary : null,
                        borderRadius: BorderRadius.circular(8),
                      ),
                      child: Text(
                        recent.labelOf(path),
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: theme.type.bodySmall,
                      ),
                    ),
                  ),
                ),
            ],
            if (list != null) ...[const SizedBox(height: Sp.xxl), list],
          ],
        ),
      ),
    );
  }

  /// Files from the server that open without it too. `null` without any.
  Widget? _offlineList() => switch (widget.offline) {
    final offline? => OfflineList(
      files: offline,
      accounts: _online.accounts,
      onOpen: _busy
          ? null
          : (kept) => _guard(() async {
              final start = ServerFileStart(
                kept.file,
                origin: kept.origin,
                account: kept.account,
              );
              final current = _online.current?.id;
              // Every tab works with one account.
              if (current != null && current != kept.account) {
                if (!_tabs.showAt(start.place)) {
                  _tabs.open(start, from: widget.tab);
                }
                return;
              }
              await _goTo(start);
            }),
    ),
    null => null,
  };

  Widget _toast(
    BuildContext context,
    Widget child, {
    double left = 0,
    double right = 0,
  }) {
    final theme = PpTheme.of(context);
    // Above the touch bar.
    final hasBar = _hasBarBelow;
    return Positioned(
      left: left + Sp.xxl,
      right: right + Sp.xxl,
      bottom:
          Sp.xxl +
          (hasBar ? TouchBar.height : 0) +
          (hasBar && _hasPalettes && !_hidesPalettes ? PaletteBar.height : 0),
      child: Center(
        child: Container(
          constraints: const BoxConstraints(maxWidth: 560),
          padding: const EdgeInsets.all(Sp.m),
          decoration: BoxDecoration(
            color: theme.colors.backgroundTertiary,
            borderRadius: BorderRadius.circular(8),
            border: Border.all(color: theme.colors.accentDefault),
          ),
          child: child,
        ),
      ),
    );
  }
}

/// A file on its way. The object itself tells whether it is still the one that
/// is wanted.
class _Opening {
  _Opening(this.name, this.place);

  final String name;

  /// See [TabStart.place].
  final String? place;
}

/// Tabs of the left sidebar.
enum _RightTab {
  design('Design'),
  prototype('Prototype'),
  inspect('Inspect');

  const _RightTab(this._label);

  final String _label;
  String get label => tr(_label);
}

enum _LeftTab {
  layers('Layers'),
  assets('Assets'),
  tokens('Tokens');

  const _LeftTab(this._label);

  final String _label;
  String get label => tr(_label);
}
