import 'dart:async';
import 'dart:ui' show AppExitResponse;

import 'package:flutter/gestures.dart' show kTouchSlop;
import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';

import '../editor/editor_controller.dart';
import '../l10n/l10n.dart';
import '../mcp/editor_tools.dart';
import '../mcp/mcp_server.dart';
import '../mcp/protocol.dart';
import '../online/accounts.dart';
import '../online/connection.dart';
import '../platform/desktop_window.dart';
import '../platform/documents.dart';
import '../platform/file_gateway.dart';
import '../platform/font_store.dart';
import '../platform/key_map.dart';
import '../platform/offline_files.dart';
import '../platform/recent_files.dart';
import '../platform/server_access.dart';
import '../platform/settings.dart';
import '../platform/shared_folder.dart';
import '../platform/update_check.dart';
import '../platform/updater.dart';
import '../plugins/plugin_desk.dart';
import '../plugins/plugin_shelf.dart';
import 'canvas_menu.dart';
import 'controls.dart';
import 'dialogs.dart';
import 'kept_tabs.dart';
import 'news.dart';
import 'shell.dart';
import 'tab_pack.dart';
import 'tabs.dart';
import 'theme.dart';
import 'unsaved_keeper.dart';
import 'updates.dart';

/// The content of the window: one editor or dashboard per tab, like Penpot in a
/// browser. As long as there is only one, no bar shows up.
///
/// What belongs to the app and not to a file is here and shared by all tabs:
/// the login, recent files, the connection for AI tools and the window itself.
class EditorTabs extends StatefulWidget {
  const EditorTabs({
    super.key,
    required this.settings,
    this.controller,
    this.accounts,
    this.recent,
    this.fonts,
    this.offline,
    this.files = const [],
    this.pack,
    this.kept,
    this.sharesFolder = false,
    this.showsNews = false,
  });

  final AppSettings settings;

  /// Unsaved work from last time.
  final KeptTabs? kept;

  /// Tab that this window takes over from another one.
  final TabPack? pack;

  /// Files that the app was started with.
  final List<String> files;

  /// Whether there can be other windows with the same data folder. Tests have
  /// their own files.
  final bool sharesFolder;

  /// Whether a window tells what is new after an update.
  final bool showsNews;

  /// With one, the app logs in right away if it has remembered something.
  final PenpotAccounts? accounts;

  /// Both only for tests, otherwise the app creates them itself. The editor is
  /// the one of the first tab.
  final EditorController? controller;
  final RecentFiles? recent;

  /// Loads missing fonts. Without it, only the bundled and installed ones are
  /// there.
  final FontStore? fonts;

  /// Files from the server that are on this device.
  final OfflineFiles? offline;

  @override
  State<EditorTabs> createState() => _EditorTabsState();
}

class _EditorTabsState extends State<EditorTabs>
    with WidgetsBindingObserver
    implements TabWindow, TabDrags {
  @override
  late final TabDesk desk = TabDesk(
    EditorTab(switch (widget.pack) {
      final pack? => PackedStart(pack),
      null => const DashboardStart(),
    }),
  );

  /// The one that the controller from outside belongs to.
  late final EditorTab _first;

  /// The one that was in front last time.
  late EditorTab _shown;

  late final PenpotAccounts _accounts =
      widget.accounts ??
      PenpotAccounts(
        send: sendOverNetwork,
        store: deviceLoginStore,
        open: openLiveChannel,
      );

  /// The account of every tab.
  final Map<EditorTab, PenpotConnection> _connections = {};

  PenpotConnection _connectionOf(EditorTab tab) =>
      _connections[tab] ??= PenpotConnection(
        _accounts,
        wanted: tab.start.account,
        current: tab.start.account == null
            ? _connections[tab.opener]?.current
            : null,
      );

  late final DesktopWindow? _window = DesktopWindow.hasMany
      ? DesktopWindow(
          onFiles: _receive,
          mayClose: () async => await _mayExit() == AppExitResponse.exit,
          onShow: desk.showAt,
          onTab: _take,
          tabs: this,
        )
      : null;

  /// Recently used files.
  late final RecentFiles? _recent = FileGateway.keepsPlaces
      ? widget.recent ?? RecentFiles()
      : null;

  /// Connection for AI tools. It only exists on the desktop, and it is off
  /// until someone turns it on. It works in the tab in front.
  late final McpServer? _server = McpServer.isSupported
      ? McpServer(
          McpProtocol(
            serverName: kAppName,
            serverVersion: kAppVersion,
            instructions: EditorTools.instructions,
            tools: () => desk.worked.view?.tools ?? const [],
          ),
        )
      : null;

  late final PluginShelf? _plugins = PluginDesk.isSupported
      ? PluginShelf()
      : null;

  late final UnsavedKeeper? _keeper = switch (widget.kept) {
    final kept? when DesktopWindow.isSupported => UnsavedKeeper(
      kept,
      () => desk.tabs,
    ),
    _ => null,
  };

  /// What other windows write there counts here too.
  SharedFolder? _folder;
  AppLifecycleListener? _lifecycle;
  bool _isLeaving = false;

  @override
  void initState() {
    super.initState();
    _first = _shown = desk.active;
    desk.addListener(_onTabs);
    WidgetsBinding.instance.addObserver(this);
    DesktopWindow.others.addListener(_onOthers);
    unawaited(_plugins?.load());
    if (widget.offline case final offline?) {
      _accounts.onRemoved = _onLogout;
      offline.start(_accounts, onSent: _onSent);
    }
    final loading = _recent?.load();
    if (widget.sharesFolder) {
      _folder = SharedFolder()
        ..follow('settings.json', widget.settings.follow)
        ..follow('recent-files.json', _recent!.follow)
        ..follow('penpot-server.json', _accounts.follow);
      if (_plugins case final plugins?) {
        _folder!.follow('plugins.json', plugins.follow);
      }
      if (widget.offline case final offline?) {
        _folder!.follow(OfflineFiles.mark, offline.follow);
      }
      unawaited(_folder!.start());
    }
    if (!DesktopWindow.isSupported) {
      _lifecycle = AppLifecycleListener(onHide: _keep);
      WidgetsBinding.instance.addPostFrameCallback((_) async {
        // Only that list knows how to reach files after a restart.
        await loading;
        await _goOn();
        _tellNews();
      });
      return;
    }
    _lifecycle = AppLifecycleListener(onExitRequested: _mayExit);
    WidgetsBinding.instance.addPostFrameCallback((_) async {
      if (_keeper case final keeper?) {
        // Files on the Mac can only be reached after that.
        await loading;
        await _rescue(keeper);
      }
      if (mounted) unawaited(_window?.start(widget.files));
      _tellNews();
    });
  }

  /// The changes from an earlier time are on the server now.
  void _onSent(OfflineFile file, Set<String> overruled) {
    final names = overruled.take(3).map((name) => tr('“{0}”', [name]));
    desk.active.view?.tell(
      [
        tr('The server has your changes to “{0}” now.', [file.name]),
        if (names.isNotEmpty)
          tr(
            'For {0}{1} your version applies, both of you had changed '
            'something there.',
            [
              names.join(', '),
              overruled.length > 3
                  ? tr(' and {0} more', [overruled.length - 3])
                  : '',
            ],
          ),
      ].join(' '),
    );
  }

  void _onLogout(PenpotAccount account) {
    final offline = widget.offline!;
    final left = [
      for (final file in offline.of([account]))
        if (file.hasChanges) tr('“{0}”', [file.name]),
    ];
    unawaited(offline.forget(account));
    if (left.isEmpty) return;
    desk.active.view?.tell(
      tr(
        'The server does not have your changes to {0} yet. They stay on this '
        'device until you sign in with this account again.',
        [left.join(', ')],
      ),
    );
  }

  /// Only once per version. Other windows learn about it from the settings.
  void _tellNews() {
    final context = desk.active.navigator.currentContext;
    if (!widget.showsNews || context == null || !context.mounted) return;
    final settings = widget.settings;
    final seen = settings.seenVersion;
    if (seen != null && !isNewerVersion(kAppVersion, seen)) return;
    settings.seenVersion = kAppVersion;
    final news = newsSince(seen);
    if (news.isNotEmpty) unawaited(showNews(context, news));
  }

  /// Desktop: opens what a crash has left behind, and what was open before an
  /// update.
  Future<void> _rescue(UnsavedKeeper keeper) async {
    for (final (:key, :pack, :wasOpening) in await keeper.rescue()) {
      if (pack.isPlace) {
        await keeper.forget(key);
        if (mounted) desk.open(PackedStart(pack));
        continue;
      }
      final context = desk.active.navigator.currentContext;
      if (!mounted || context == null || !context.mounted) return;
      if (wasOpening && !await _triesAgain(context, pack.title ?? '')) {
        await keeper.forget(key);
        if (pack.file case final file?) {
          await widget.offline?.discard(pack.account, file.id);
        }
        continue;
      }
      if (!mounted) return;
      keeper.adopt(desk.open(PackedStart(pack, isRescued: true)), key);
    }
    if (mounted) keeper.start();
  }

  /// The file itself may be the reason why the app has ended. Without asking, it
  /// would never start again.
  static Future<bool> _triesAgain(BuildContext context, String name) =>
      askToAgree(
        context,
        title: tr('Open unsaved changes?'),
        text: tr(
          'The app ended while it was opening your unsaved changes to “{0}”. '
          'You can try again or discard them. The last saved file stays as it '
          'is.',
          [name],
        ),
        label: tr('Try again'),
        cancel: tr('Discard'),
      );

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _syncWindow();
  }

  @override
  void dispose() {
    DesktopWindow.others.removeListener(_onOthers);
    WidgetsBinding.instance.removeObserver(this);
    _lifecycle?.dispose();
    _folder?.dispose();
    _window?.stop();
    if (Documents.isSupported) Documents.stop();
    _server?.dispose();
    _plugins?.dispose();
    _keeper?.dispose();
    widget.offline?.stop();
    desk
      ..removeListener(_onTabs)
      ..dispose();
    for (final connection in _connections.values) {
      connection.dispose();
    }
    if (widget.accounts == null) _accounts.dispose();
    if (widget.recent == null) _recent?.dispose();
    super.dispose();
  }

  /// Tablets: opens what was not saved last time, and what another app has
  /// handed over.
  Future<void> _goOn() async {
    for (final pack in await widget.kept?.read() ?? const <TabPack>[]) {
      if (!mounted) return;
      desk.open(PackedStart(pack));
    }
    if (!mounted || !Documents.isSupported) return;
    await _window?.start(const []);
    await Documents.start(_receive);
  }

  /// The app leaves the screen, and the system may end it there.
  void _keep() {
    final kept = widget.kept;
    if (kept == null || _hasLeft) return;
    unawaited(
      Documents.finish(() async {
        await kept.keep([
          for (final tab in desk.tabs) ?await tab.view?.packUnsaved(),
        ]);
        for (final tab in desk.tabs) {
          await tab.view?.keepCopy();
        }
      }),
    );
  }

  @override
  void didHaveMemoryPressure() {
    for (final tab in desk.tabs) {
      tab.view?.shed(isSeen: identical(tab, desk.active));
    }
  }

  /// The menus have more to offer then. On the Mac the bar is there even with a
  /// single tab, otherwise there would be nothing to drag it by.
  void _onOthers() => setState(() {});

  void _onTabs() {
    if (!mounted) return;
    final gone = [
      for (final tab in _connections.keys)
        if (!desk.tabs.contains(tab)) tab,
    ];
    if (gone.isNotEmpty) {
      // Their content still needs it until it is gone too.
      WidgetsBinding.instance.addPostFrameCallback((_) {
        for (final tab in gone) {
          _connections.remove(tab)?.dispose();
        }
      });
    }
    final before = _shown;
    _shown = desk.active;
    if (!identical(before, _shown)) {
      before.view?.rest();
      for (final tab in desk.cold) {
        tab.view?.release();
      }
      // Only then it can take the keyboard.
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) desk.active.view?.wake();
      });
    }
    setState(() {});
    _syncWindow();
  }

  bool? _isDark;
  bool _hasLook = false;

  void _syncWindow() {
    final colors = PpTheme.of(context).colors;
    final dark = widget.settings.theme == ThemeChoice.system
        ? null
        : colors.isDark;
    if (!_hasLook || dark != _isDark) {
      _hasLook = true;
      _isDark = dark;
      Documents.look(dark: dark);
    }
    final name = desk.active.title;
    _window?.show(
      title: name.isEmpty
          ? kAppName
          : usesCmdKey
          ? name
          : '$name – $kAppName',
      edited: desk.tabs.any((tab) => tab.isEdited),
      dark: colors.isDark,
      background: colors.backgroundPrimary,
      places: [for (final tab in desk.tabs) ?tab.place],
    );
  }

  /// Files from the system go to the tab in front. It opens another one if it
  /// has a file already.
  void _receive(List<String> paths, Offset? at) {
    if (desk.active.view case final view?) return view.receive(paths, at);
    // The tab has only just opened, it is there with the next frame.
    WidgetsBinding.instance
      ..addPostFrameCallback((_) {
        if (mounted) _receive(paths, at);
      })
      ..ensureVisualUpdate();
  }

  // --- Closing --------------------------------------------------------------

  @override
  Future<void> close(EditorTab tab) async {
    if (desk.tabs.length < 2) {
      // The last one stays, unless there is another window. A viewer without
      // its file makes room.
      if (!tab.isViewer) return _closeSpare(tab);
      desk.open(const DashboardStart());
    }
    if (await _mayClose(tab)) desk.remove(tab);
  }

  /// Closes the window with [tab], its last one, if there is another window. On
  /// the Mac it asks by itself.
  Future<void> _closeSpare(EditorTab tab) async {
    if (DesktopWindow.isSupported) return DesktopWindow.closeSpare();
    if (DesktopWindow.hasOthers && await _mayClose(tab)) await _leave();
  }

  bool _hasLeft = false;

  /// Closes the window without asking.
  Future<void> _leave() async {
    // Nothing of it should come back.
    _hasLeft = true;
    await (_keeper?.leave() ?? widget.kept?.keep(const []));
    await DesktopWindow.leave();
    // iPadOS has not closed it.
    _hasLeft = false;
  }

  Future<void> _closeOthers(EditorTab tab) async {
    for (final other in desk.tabs) {
      if (identical(other, tab)) continue;
      if (!await _mayClose(other)) return;
      desk.remove(other);
    }
    desk.select(tab);
  }

  /// The tab comes to the front if it has something to ask.
  Future<bool> _mayClose(EditorTab tab) async {
    final view = tab.view;
    if (view == null) return true;
    if (tab.isEdited && !identical(tab, desk.active)) {
      desk.select(tab);
      await WidgetsBinding.instance.endOfFrame;
    }
    return view.mayClose();
  }

  /// Asks about unsaved changes in all tabs before quitting, first in the one
  /// in front.
  Future<AppExitResponse> _mayExit() async {
    if (_isLeaving) return AppExitResponse.cancel;
    _isLeaving = true;
    final updater = UpdateScope.peek(context)?.updater;
    try {
      final first = desk.active;
      for (final tab in [
        first,
        ...desk.tabs.where((tab) => !identical(tab, first)),
      ]) {
        if (!await _mayClose(tab)) return AppExitResponse.cancel;
      }
      await _keeper?.leave(
        places: [
          if (updater?.state.step == UpdateStep.restarting)
            for (final tab in desk.tabs) ?tab.view?.packPlace(),
        ],
      );
      // Copies of large files can take a moment.
      await widget.offline?.idle.timeout(
        const Duration(seconds: 5),
        onTimeout: () {},
      );
      await updater?.leave();
      return AppExitResponse.exit;
    } on Object catch (error, stack) {
      debugPrintStack(stackTrace: stack, label: '$error');
      return AppExitResponse.cancel;
    } finally {
      _isLeaving = false;
    }
  }

  // --- Windows --------------------------------------------------------------

  @override
  Future<bool> showElsewhere(String? place) async =>
      place != null && await DesktopWindow.showElsewhere(place);

  void _openWindow() => unawaited(DesktopWindow.openAnother());

  bool get _canMove => DesktopWindow.hasMany && desk.tabs.length > 1;

  /// Gives [tab] to a new window. Its history stays behind.
  Future<void> _moveOut(EditorTab tab, {bool atPointer = false}) => !_canMove
      ? Future.value()
      : _send(
          tab,
          (folder) =>
              DesktopWindow.openAnother(tab: folder, atPointer: atPointer),
        );

  /// Returns whether [give] has brought it there.
  Future<bool> _send(
    EditorTab tab,
    Future<bool> Function(String folder) give,
  ) async {
    final pack = await tab.view?.pack();
    if (pack == null || !mounted) return false;
    if (!await give(await pack.write())) return false;
    if (!mounted) return true;
    // With its last tab, the window goes too.
    desk.tabs.length < 2 ? unawaited(_leave()) : desk.remove(tab);
    return true;
  }

  /// Someone has let go of [tab] outside of the bar.
  Future<void> _drop(EditorTab tab) async {
    await DesktopWindow.dropTab()
        ? await _send(tab, DesktopWindow.giveTab)
        : await _moveOut(tab, atPointer: true);
  }

  /// The tab that iPadOS drags, or has dragged last.
  EditorTab? _lifted;
  bool _isLifted = false;

  @override
  void liftTab(int index) => setState(() {
    _lifted = desk.tabs.elementAtOrNull(index);
    _isLifted = true;
  });

  @override
  void showTabMenu(Offset at) {
    if (_lifted case final tab? when desk.tabs.contains(tab)) {
      _openMenu(tab, at);
    }
  }

  @override
  void moveTab(double x) {
    if ((_lifted, _strip.currentState) case (final tab?, final strip?)) {
      desk.move(tab, strip.indexAt(x));
    }
  }

  @override
  Future<bool> sendTab(int to, double? x) async {
    final tab = _lifted;
    if (tab == null || !desk.tabs.contains(tab)) return false;
    final isThere = await _send(
      tab,
      (folder) => DesktopWindow.giveTab(folder, to: to, x: x),
    );
    // It does not have to stay in memory for this.
    if (isThere && identical(tab, _lifted)) _lifted = null;
    return isThere;
  }

  @override
  void endTab() => setState(() => _isLifted = false);

  final GlobalKey<_TabStripState> _strip = GlobalKey();

  /// Takes over the tab in [folder] from another window.
  Future<bool> _take(String folder, double? x) async {
    final at = x == null ? null : _strip.currentState?.placeAt(x);
    final pack = await TabPack.take(folder);
    if (pack == null || !mounted) return false;
    desk.open(PackedStart(pack), at: at);
    return true;
  }

  /// The other windows that [tab] can go to.
  List<MenuEntry> _otherWindows(EditorTab tab) {
    final others = DesktopWindow.others.value;
    return [
      if (others.isNotEmpty)
        MenuEntry.group(tr('Move tab to another window'), [
          for (final (:id, :title) in others)
            MenuEntry(
              title,
              () => unawaited(
                _send(tab, (folder) => DesktopWindow.giveTab(folder, to: id)),
              ),
            ),
        ]),
    ];
  }

  // --- Menus ----------------------------------------------------------------

  void _add() => desk.open(
    DashboardStart(account: _connectionOf(desk.active).current?.id),
  );

  void _closeActive() => unawaited(close(desk.active));

  @override
  List<MenuEntry> fileMenu() => [
    if (DesktopWindow.hasMany)
      MenuEntry(
        tr('New window'),
        _openWindow,
        keys: MenuEntry.command('⇧N'),
        inDialogs: true,
      ),
    MenuEntry(
      tr('New tab'),
      _add,
      keys: MenuEntry.command('T'),
      inDialogs: true,
    ),
    if (desk.tabs.length > 1 || DesktopWindow.hasOthers)
      MenuEntry(
        tr('Close tab'),
        _closeActive,
        keys: MenuEntry.command('W'),
        inDialogs: true,
      ),
  ];

  @override
  List<MenuEntry> windowMenu() {
    final tabs = desk.tabs;
    if (tabs.length < 2) return _otherWindows(desk.active);
    return [
      MenuEntry(tr('Show next tab'), () => desk.step(1), inDialogs: true),
      MenuEntry(tr('Show previous tab'), () => desk.step(-1), inDialogs: true),
      MenuEntry(
        tr('Move tab to a new window'),
        () => unawaited(_moveOut(desk.active)),
      ),
      ..._otherWindows(desk.active),
      for (final (index, tab) in tabs.indexed)
        MenuEntry(
          tab.title,
          () => desk.select(tab),
          checked: identical(tab, desk.active),
          gap: index == 0,
          inDialogs: true,
        ),
    ];
  }

  /// The same keys as in browsers. The canvas does not use them.
  late final Map<ShortcutActivator, VoidCallback> _shortcuts = {
    for (final (key, action) in [
      (LogicalKeyboardKey.keyT, _add),
      (LogicalKeyboardKey.keyW, _closeActive),
    ])
      SingleActivator(
        key,
        meta: usesCmdKey,
        control: !usesCmdKey,
        includeRepeats: false,
      ): action,
    if (DesktopWindow.hasMany)
      SingleActivator(
        LogicalKeyboardKey.keyN,
        meta: usesCmdKey,
        control: !usesCmdKey,
        shift: true,
        includeRepeats: false,
      ): _openWindow,
    const SingleActivator(LogicalKeyboardKey.tab, control: true): () =>
        desk.step(1),
    const SingleActivator(
      LogicalKeyboardKey.tab,
      control: true,
      shift: true,
    ): () =>
        desk.step(-1),
  };

  void _openMenu(EditorTab tab, Offset at) => unawaited(
    showPpMenu(context, at, [
      MenuEntry(tr('New tab'), _add, keys: MenuEntry.command('T')),
      if (_canMove)
        MenuEntry(
          tr('Move tab to a new window'),
          () => unawaited(_moveOut(tab)),
        ),
      ..._otherWindows(tab),
      MenuEntry(
        tr('Close tab'),
        () => unawaited(close(tab)),
        keys: MenuEntry.command('W'),
        gap: true,
      ),
      if (desk.tabs.length > 1)
        MenuEntry(tr('Close other tabs'), () => unawaited(_closeOthers(tab))),
    ]),
  );

  // --- Structure ------------------------------------------------------------

  @override
  Widget build(BuildContext context) {
    final media = MediaQuery.of(context);
    final active = desk.active;
    final hasBar =
        (desk.tabs.length > 1 ||
            DesktopWindow.hasOthers && DesktopWindow.dragsTabs) &&
        !active.isFull;
    final inset = EdgeInsets.only(top: hasBar ? TabStrip.height : 0);
    return CallbackShortcuts(
      bindings: _shortcuts,
      // Menus and dialogs of a tab count from the corner of the window. So the
      // tabs fill it and only keep free the space for the bar.
      child: Stack(
        fit: StackFit.expand,
        children: [
          MediaQuery(
            data: media.copyWith(
              padding: media.padding + inset,
              viewPadding: media.viewPadding + inset,
            ),
            child: Stack(
              fit: StackFit.expand,
              children: [
                for (final tab in desk.tabs)
                  _TabPage(
                    key: ObjectKey(tab),
                    tab: tab,
                    isActive: identical(tab, active),
                    builder: (context) => _content(tab),
                  ),
              ],
            ),
          ),
          if (hasBar)
            Positioned(
              top: media.padding.top,
              left: media.padding.left,
              right: media.padding.right,
              height: TabStrip.height,
              child: TabStrip(
                key: _strip,
                desk: desk,
                lifted: _isLifted ? _lifted : null,
                onAdd: _add,
                onClose: (tab) => unawaited(close(tab)),
                onMenu: _openMenu,
                onOut: _canMove || DesktopWindow.hasOthers
                    ? (tab) => unawaited(_drop(tab))
                    : null,
              ),
            ),
        ],
      ),
    );
  }

  Widget _content(EditorTab tab) => EditorShell(
    settings: widget.settings,
    tab: tab,
    window: this,
    connection: _connectionOf(tab),
    // Without given accounts, the app only asks for what it has remembered
    // when logging in. This way tests stay without a network.
    restores: widget.accounts != null,
    controller: identical(tab, _first) ? widget.controller : null,
    recent: _recent,
    server: _server,
    plugins: _plugins,
    fonts: widget.fonts,
    offline: widget.offline,
  );
}

/// A tab with a navigator of its own: its dialogs only cover this tab, the bar
/// stays usable.
class _TabPage extends StatelessWidget {
  const _TabPage({
    super.key,
    required this.tab,
    required this.isActive,
    required this.builder,
  });

  final EditorTab tab;
  final bool isActive;
  final WidgetBuilder builder;

  @override
  Widget build(BuildContext context) => TabScope(
    tab: tab,
    isActive: isActive,
    child: Offstage(
      offstage: !isActive,
      child: TickerMode(
        enabled: isActive,
        child: ExcludeFocus(
          excluding: !isActive,
          // The back button of Android first closes what is open in the tab.
          child: NavigatorPopHandler<Object>(
            enabled: isActive,
            onPopWithResult: (_) => tab.navigator.currentState?.maybePop(),
            child: Navigator(
              key: tab.navigator,
              onGenerateInitialRoutes: (_, _) => [
                PageRouteBuilder<void>(
                  transitionDuration: Duration.zero,
                  reverseTransitionDuration: Duration.zero,
                  pageBuilder: (context, _, _) => builder(context),
                ),
              ],
            ),
          ),
        ),
      ),
    ),
  );
}

/// The bar with the tabs, above the header of Penpot.
class TabStrip extends StatefulWidget {
  const TabStrip({
    super.key,
    required this.desk,
    required this.onAdd,
    required this.onClose,
    required this.onMenu,
    this.lifted,
    this.onOut,
  });

  static const double height = 40;
  static const double _minWidth = 96;
  static const double _maxWidth = 220;

  final TabDesk desk;
  final VoidCallback onAdd;
  final ValueChanged<EditorTab> onClose;
  final void Function(EditorTab tab, Offset at) onMenu;

  /// The system shows this one at the finger.
  final EditorTab? lifted;

  /// Someone has dragged a tab out of the bar.
  final ValueChanged<EditorTab>? onOut;

  @override
  State<TabStrip> createState() => _TabStripState();
}

class _TabStripState extends State<TabStrip> {
  final ScrollController _scroll = ScrollController();
  double _width = TabStrip._maxWidth;

  List<EditorTab> get _tabs => widget.desk.tabs;

  /// The place in the bar at [x], from the left edge of the window.
  int placeAt(double x) => _stepsTo(x).round().clamp(0, _tabs.length);

  /// The tab that is there.
  int indexAt(double x) => _stepsTo(x).floor().clamp(0, _tabs.length - 1);

  double _stepsTo(double x) => (x - _start) / (_width + Sp.xs);

  /// Left edge of the first tab, which may be scrolled out of sight.
  double get _start {
    final box = context.findRenderObject();
    final left = box is RenderBox ? box.localToGlobal(Offset.zero).dx : 0.0;
    return left + Sp.s - (_scroll.hasClients ? _scroll.offset : 0);
  }

  String? _told;
  bool _willTell = false;

  /// Tells the iPad where the tabs are, once they are in place.
  void _tell() {
    if (!DesktopWindow.hasTabDrags || _willTell) return;
    _willTell = true;
    WidgetsBinding.instance
      ..addPostFrameCallback((_) {
        _willTell = false;
        // With a tab from another window above it, nobody lifts one here.
        if (!mounted || DesktopWindow.tabOver.value != null) return;
        final box = context.findRenderObject()! as RenderBox;
        final corner = box.localToGlobal(Offset.zero);
        final start = _start;
        final from = corner.dx + Sp.s;
        final to = corner.dx + box.size.width - Sp.s - Sp.xs - kControlHeight;
        final colors = PpTheme.of(context).colors;
        double edge(int index, double more) =>
            (start + index * (_width + Sp.xs) + more).clamp(from, to);
        final bar = {
          'top': corner.dy,
          'bottom': corner.dy + box.size.height,
          'background': colors.backgroundQuaternary.toARGB32(),
          'foreground': colors.foregroundPrimary.toARGB32(),
          'tabs': [
            for (final (index, tab) in _tabs.indexed)
              {
                'title': tab.title,
                'left': edge(index, 0),
                'right': edge(index, _width),
              },
          ],
        };
        if ('$bar' == _told) return;
        _told = '$bar';
        DesktopWindow.setTabBar(bar);
      })
      ..ensureVisualUpdate();
  }

  @override
  void dispose() {
    DesktopWindow.setTabBar(null);
    _scroll.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => ValueListenableBuilder<double?>(
    valueListenable: DesktopWindow.tabOver,
    builder: (context, over, _) =>
        _bar(context, landing: over == null ? null : placeAt(over)),
  );

  /// At [landing], a tab from another window would arrive.
  Widget _bar(BuildContext context, {required int? landing}) {
    final TabStrip(:desk, :onAdd, :onClose, :onMenu, :onOut, :lifted) = widget;
    final colors = PpTheme.of(context).colors;
    final tabs = _tabs;
    final gap = Container(
      width: _width,
      height: kControlHeight,
      decoration: BoxDecoration(
        color: colors.backgroundTertiary,
        borderRadius: BorderRadius.circular(8),
        border: Border.all(color: colors.accentPrimary),
      ),
    );
    return DecoratedBox(
      decoration: BoxDecoration(
        color: colors.backgroundPrimary,
        border: Border(bottom: BorderSide(color: colors.backgroundQuaternary)),
      ),
      child: Padding(
        padding: const EdgeInsets.fromLTRB(Sp.s, Sp.xs, Sp.s, Sp.xs),
        child: LayoutBuilder(
          builder: (context, constraints) {
            const add = kControlHeight + Sp.xs;
            final width = _width =
                ((constraints.maxWidth - add) / tabs.length - Sp.xs).clamp(
                  TabStrip._minWidth,
                  TabStrip._maxWidth,
                );
            _tell();
            return Row(
              spacing: Sp.xs,
              children: [
                Flexible(
                  child: NotificationListener<ScrollEndNotification>(
                    onNotification: (_) {
                      _tell();
                      return false;
                    },
                    child: SingleChildScrollView(
                      controller: _scroll,
                      scrollDirection: Axis.horizontal,
                      child: Row(
                        spacing: Sp.xs,
                        children: [
                          for (final (index, tab) in tabs.indexed) ...[
                            if (index == landing) gap,
                            SizedBox(
                              key: ObjectKey(tab),
                              width: width,
                              child: _Chip(
                                desk: desk,
                                tab: tab,
                                index: index,
                                width: width,
                                isLifted: identical(tab, lifted),
                                onClose: () => onClose(tab),
                                onMenu: (at) => onMenu(tab, at),
                                onSlide: (x) => desk.move(tab, indexAt(x)),
                                onOut: switch (onOut) {
                                  final onOut? => () => onOut(tab),
                                  null => null,
                                },
                              ),
                            ),
                          ],
                          if (landing == tabs.length) gap,
                        ],
                      ),
                    ),
                  ),
                ),
                PpIconButton(icon: 'add', label: tr('New tab'), onTap: onAdd),
              ],
            );
          },
        ),
      ),
    );
  }
}

class _Chip extends StatefulWidget {
  const _Chip({
    required this.desk,
    required this.tab,
    required this.index,
    required this.width,
    required this.isLifted,
    required this.onClose,
    required this.onMenu,
    required this.onSlide,
    required this.onOut,
  });

  final TabDesk desk;
  final EditorTab tab;
  final int index;
  final double width;
  final bool isLifted;
  final VoidCallback onClose;
  final ValueChanged<Offset> onMenu;

  /// A finger holds the tab and is at this distance from the left edge of the
  /// window.
  final ValueChanged<double> onSlide;
  final VoidCallback? onOut;

  @override
  State<_Chip> createState() => _ChipState();
}

class _ChipState extends State<_Chip> {
  bool get _isActive => identical(widget.tab, widget.desk.active);
  bool _wasActive = false;

  /// The tab is being dragged and has left the bar.
  bool _isOut = false;

  void _onDrag(DragUpdateDetails details) {
    if (widget.onOut == null) return;
    final box = context.findRenderObject();
    if (box is! RenderBox || !box.attached) return;
    final top = box.localToGlobal(Offset.zero).dy;
    final at = details.globalPosition;
    final isOut =
        at.dx < 0 ||
        at.dx > MediaQuery.sizeOf(context).width ||
        at.dy < top - TabStrip.height ||
        at.dy > top + 2 * TabStrip.height;
    if (isOut || _isOut) DesktopWindow.dragTab(isOut ? widget.tab.title : null);
    _isOut = isOut;
  }

  void _onDragEnd() {
    if (_isOut) widget.onOut?.call();
    _isOut = false;
  }

  /// Whether a finger can move the tab along the bar. On the iPad, the system
  /// takes care of that.
  static bool get _holds => isTouchDevice && !DesktopWindow.hasTabDrags;
  bool _isHeld = false;
  bool _hasSlid = false;

  void _onHold(LongPressStartDetails details) => setState(() {
    _isHeld = true;
    _hasSlid = false;
  });

  void _onSlide(LongPressMoveUpdateDetails details) {
    if (details.localOffsetFromOrigin.dx.abs() > kTouchSlop) _hasSlid = true;
    if (_hasSlid) widget.onSlide(details.globalPosition.dx);
  }

  void _onLetGo(LongPressEndDetails details) {
    setState(() => _isHeld = false);
    if (!_hasSlid) widget.onMenu(details.globalPosition);
  }

  void _onHoldLost() {
    if (_isHeld) setState(() => _isHeld = false);
  }

  @override
  void initState() {
    super.initState();
    _reveal();
  }

  @override
  void didUpdateWidget(_Chip oldWidget) {
    super.didUpdateWidget(oldWidget);
    _reveal();
  }

  /// With many tabs, the one in front may be outside of the bar.
  void _reveal() {
    final isActive = _isActive;
    if (isActive == _wasActive) return;
    _wasActive = isActive;
    if (!isActive) return;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) unawaited(Scrollable.ensureVisible(context));
    });
  }

  @override
  Widget build(BuildContext context) => DragTarget<EditorTab>(
    onWillAcceptWithDetails: (details) => true,
    // They swap places as soon as the dragged one is above another.
    onMove: (details) => widget.desk.move(details.data, widget.index),
    builder: (context, _, _) => Draggable<EditorTab>(
      data: widget.tab,
      // Without a second window, it only moves along the bar.
      axis: widget.onOut == null ? Axis.horizontal : null,
      maxSimultaneousDrags: isTouchDevice ? 0 : 1,
      onDragUpdate: _onDrag,
      onDragEnd: (_) => _onDragEnd(),
      feedback: PpTheme(
        colors: PpTheme.of(context).colors,
        child: SizedBox(
          width: widget.width,
          height: kControlHeight,
          child: Opacity(opacity: 0.8, child: _face(context, hovered: true)),
        ),
      ),
      childWhenDragging: Opacity(
        opacity: 0.3,
        child: _face(context, hovered: false),
      ),
      child: Semantics(
        button: true,
        selected: _isActive,
        child: Hover(
          builder: (context, hovered) => GestureDetector(
            behavior: HitTestBehavior.opaque,
            onTap: () => widget.desk.select(widget.tab),
            onTertiaryTapUp: (_) => widget.onClose(),
            onSecondaryTapUp: (details) =>
                widget.onMenu(details.globalPosition),
            onLongPressStart: _holds ? _onHold : null,
            onLongPressMoveUpdate: _holds ? _onSlide : null,
            onLongPressEnd: _holds ? _onLetGo : null,
            onLongPressCancel: _holds ? _onHoldLost : null,
            child: Opacity(
              opacity: widget.isLifted || _isHeld ? 0.3 : 1,
              child: _face(context, hovered: hovered),
            ),
          ),
        ),
      ),
    ),
  );

  Widget _face(BuildContext context, {required bool hovered}) {
    final PpTheme(:colors, :type) = PpTheme.of(context);
    final tab = widget.tab;
    final color = _isActive
        ? colors.foregroundPrimary
        : colors.foregroundSecondary;
    return Container(
      padding: const EdgeInsets.only(left: Sp.s, right: Sp.xxs),
      decoration: BoxDecoration(
        color: _isActive
            ? colors.backgroundQuaternary
            : hovered
            ? colors.backgroundTertiary
            : null,
        borderRadius: BorderRadius.circular(8),
      ),
      child: Row(
        spacing: Sp.xs,
        children: [
          PpIcon.small(
            tab.isViewer
                ? 'play'
                : tab.file == null
                ? 'view-as-icons'
                : 'document',
            color: color,
          ),
          Expanded(
            child: Text(
              tab.title,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: type.bodySmall.copyWith(color: color),
            ),
          ),
          if (tab.isEdited && !hovered)
            Padding(
              padding: const EdgeInsets.all(Sp.s),
              child: Semantics(
                label: tr('Unsaved changes'),
                child: Container(
                  width: 8,
                  height: 8,
                  decoration: BoxDecoration(
                    color: colors.accentWarning,
                    shape: BoxShape.circle,
                  ),
                ),
              ),
            )
          else if (hovered || _isActive || isTouchDevice)
            PpIconButton(
              icon: 'close-small',
              label: tr('Close tab'),
              width: Sp.xxl,
              small: true,
              onTap: widget.onClose,
            ),
        ],
      ),
    );
  }
}
