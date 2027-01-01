import 'dart:async';

import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';

import 'editor/editor_controller.dart';
import 'l10n/l10n.dart';
import 'online/accounts.dart';
import 'platform/desktop_window.dart';
import 'platform/font_store.dart';
import 'platform/offline_files.dart';
import 'platform/recent_files.dart';
import 'platform/server_access.dart';
import 'platform/settings.dart';
import 'platform/shared_folder.dart';
import 'platform/linux_packages.dart';
import 'platform/update_check.dart';
import 'platform/updater.dart';
import 'render/font_files.dart';
import 'ui/above_keyboard.dart';
import 'ui/controls.dart';
import 'ui/kept_tabs.dart';
import 'ui/tab_host.dart';
import 'ui/tab_pack.dart';
import 'ui/theme.dart';
import 'ui/updates.dart';
import 'ui/window_room.dart';

Future<void> main(List<String> arguments) async {
  WidgetsFlutterBinding.ensureInitialized();
  final (:files, :tab) = readArguments(arguments);
  final window = await DesktopWindow.identify();
  // Before the first frame, otherwise the dark theme flashes up.
  final settings = AppSettings.stored();
  final isFirst = await AppSettings.isFirstStart();
  await settings.load();
  // Nothing is new for someone who has just installed it.
  if (isFirst) settings.seenVersion = kAppVersion;
  await L10n.use(settings.language ?? AppLanguage.forSystem());
  // For the outlines of text. The interface does not need to wait for them.
  unawaited(FontFiles.load());
  runApp(
    EditorApp(
      files: files,
      pack: switch (tab ?? window?.tab) {
        final tab? => await TabPack.take(tab),
        null => null,
      },
      kept: !isTouchDevice
          ? KeptTabs.locked()
          : window == null
          ? KeptTabs()
          : KeptTabs(window: window.id, known: window.known),
      sharesFolder: SharedFolder.isSupported,
      showsNews: true,
      fonts: FontStore(),
      offline: OfflineFiles(isOn: () => settings.keepsOffline),
      settings: settings,
      updates: UpdateCheck.isSupported
          ? (UpdateCheck(
              settings,
              current: kAppVersion,
              updater: Updater.forSystem(current: kAppVersion),
              isManaged: isUpdatedBySystem(),
            )..start())
          : null,
      accounts: PenpotAccounts(
        send: sendOverNetwork,
        store: deviceLoginStore,
        open: openLiveChannel,
      ),
    ),
  );
}

class EditorApp extends StatefulWidget {
  const EditorApp({
    super.key,
    this.controller,
    this.accounts,
    this.recent,
    this.fonts,
    this.offline,
    this.settings,
    this.updates,
    this.files = const [],
    this.pack,
    this.kept,
    this.sharesFolder = false,
    this.showsNews = false,
  });

  final EditorController? controller;

  /// With them, the app logs in right away if it has remembered something.
  final PenpotAccounts? accounts;
  final RecentFiles? recent;
  final FontStore? fonts;

  /// Without them, files from the server need a connection.
  final OfflineFiles? offline;

  /// Without it the app remembers nothing.
  final AppSettings? settings;

  /// Without it the app does not look for newer versions.
  final UpdateCheck? updates;

  /// Files that Windows and Linux start the app with. macOS only reports them
  /// afterwards.
  final List<String> files;

  /// See the fields of [EditorTabs] with the same names.
  final TabPack? pack;
  final KeptTabs? kept;
  final bool sharesFolder;
  final bool showsNews;

  @override
  State<EditorApp> createState() => _EditorAppState();
}

class _EditorAppState extends State<EditorApp> {
  late final AppSettings _settings = widget.settings ?? AppSettings();
  AppLanguage? _language;

  @override
  void initState() {
    super.initState();
    _language = _settings.language;
    _settings.addListener(_speak);
  }

  @override
  void dispose() {
    _settings.removeListener(_speak);
    super.dispose();
  }

  /// Switches the language as soon as another one is chosen.
  Future<void> _speak() async {
    final chosen = _settings.language;
    if (chosen?.code == _language?.code) return;
    _language = chosen;
    await L10n.use(chosen ?? AppLanguage.forSystem());
    if (mounted) L10n.refresh();
  }

  static PpColors _colorsOf(BuildContext context, ThemeChoice theme) =>
      switch (theme) {
        ThemeChoice.dark => PpColors.dark,
        ThemeChoice.light => PpColors.light,
        ThemeChoice.system =>
          MediaQuery.platformBrightnessOf(context) == Brightness.light
              ? PpColors.light
              : PpColors.dark,
      };

  @override
  Widget build(BuildContext context) {
    return WidgetsApp(
      title: kAppName,
      color: PpColors.dark.accentPrimary,
      debugShowCheckedModeBanner: false,
      pageRouteBuilder: <T>(RouteSettings settings, WidgetBuilder builder) =>
          PageRouteBuilder<T>(
            settings: settings,
            pageBuilder: (context, animation, secondaryAnimation) =>
                builder(context),
          ),
      builder: (context, child) => ListenableBuilder(
        listenable: _settings,
        builder: (context, child) {
          final colors = _colorsOf(context, _settings.theme);
          return AnnotatedRegion(
            // The clock and the battery above it on tablets.
            value: colors.isDark
                ? SystemUiOverlayStyle.light
                : SystemUiOverlayStyle.dark,
            child: PpTheme(
              colors: colors,
              child: UpdateScope(notifier: widget.updates, child: child!),
            ),
          );
        },
        child: isTouchDevice
            ? WindowRoom(child: AboveKeyboard(child: child!))
            : child,
      ),
      home: EditorTabs(
        controller: widget.controller,
        accounts: widget.accounts,
        recent: widget.recent,
        fonts: widget.fonts,
        offline: widget.offline,
        files: widget.files,
        pack: widget.pack,
        kept: widget.kept,
        sharesFolder: widget.sharesFolder,
        showsNews: widget.showsNews,
        settings: _settings,
      ),
    );
  }
}
