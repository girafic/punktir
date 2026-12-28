import 'dart:async';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';

typedef OtherWindow = ({int id, String title});

/// How iPadOS remembers a window: its own [id], those of all [known] windows,
/// also of closed ones that it can bring back, and the folder with the [tab]
/// that it begins with.
typedef WindowIdentity = ({String id, Set<String> known, String? tab});

/// The tabs of a window while iPadOS drags one of them. Elsewhere Flutter does
/// that itself.
abstract interface class TabDrags {
  /// Someone holds the tab at [index].
  void liftTab(int index);

  /// They have let go of it again at the same spot.
  void showTabMenu(Offset at);

  /// It is above its own bar, [x] from the left edge.
  void moveTab(double x);

  /// It goes to the window [to], also after the end: a new window only appears
  /// then. Returns whether it has arrived there.
  Future<bool> sendTab(int to, double? x);

  /// Nobody holds it any more.
  void endTab();
}

/// The window on the desktop: title, color of the title bar and files that the
/// system hands in. On the iPad only what windows have to know of each other,
/// the rest is in `Documents`.
///
/// The counterpart is in the launcher of every platform:
/// `macos/Runner/MainFlutterWindow.swift`, `windows/runner/flutter_window.cpp`,
/// `linux/runner/my_application.cc` and `ios/Runner/EditorWindows.swift`.
class DesktopWindow {
  DesktopWindow({
    required this.onFiles,
    required this.mayClose,
    required this.onShow,
    required this.onTab,
    required this.tabs,
  });

  static const MethodChannel channel = MethodChannel('punktir/desktop');

  /// Double click, “Open with” or dropped on the window, then with the position
  /// in it.
  final void Function(List<String> paths, Offset? at) onFiles;

  /// Whether the window may close. On the Mac, the launcher asks every window
  /// before the app quits.
  final Future<bool> Function() mayClose;

  /// Another window wants to open what is already open here at this place.
  final ValueChanged<String> onShow;

  /// Another window gives away the tab in [folder]. With [x], it has been
  /// dropped there on the bar. Returns whether it is here now.
  final Future<bool> Function(String folder, double? x) onTab;

  final TabDrags tabs;

  Map<String, Object?> _shown = const {};

  static bool get isSupported =>
      !kIsWeb &&
      switch (defaultTargetPlatform) {
        TargetPlatform.macOS ||
        TargetPlatform.windows ||
        TargetPlatform.linux => true,
        _ => false,
      };

  /// Whether there can be more than one.
  static bool get hasMany => isSupported || _isPad;

  /// Tells which window of the iPad this is. `null` elsewhere.
  static Future<WindowIdentity?> identify() async {
    if (!_isPad) return null;
    final values = await _invoke<Map<Object?, Object?>>('start');
    if (values case {
      'session': final String id,
      'sessions': final List<Object?> known,
    }) {
      return (
        id: id,
        known: {for (final other in known) '$other'},
        tab: values['tab'] as String?,
      );
    }
    return null;
  }

  /// Files arrive from here on. [arguments] are those from the command line.
  Future<void> start(List<String> arguments) async {
    channel.setMethodCallHandler((call) async {
      switch (call.method) {
        case 'files':
          _receive(call.arguments);
        case 'fullscreen':
          isFull.value = call.arguments == true;
        case 'key':
          isKey.value = call.arguments == true;
        case 'others':
          _setOthers(call.arguments);
        case 'tabOver':
          tabOver.value = (call.arguments as num?)?.toDouble();
        case 'takeTab':
          tabOver.value = null;
          final values = call.arguments as Map<Object?, Object?>;
          return onTab('${values['tab']}', (values['x'] as num?)?.toDouble());
        case 'liftTab':
          tabs.liftTab(call.arguments as int);
        case 'tabMenu':
          final at = call.arguments as Map<Object?, Object?>;
          tabs.showTabMenu(Offset(at['x']! as double, at['y']! as double));
        case 'moveTab':
          tabs.moveTab(call.arguments as double);
        case 'sendTab':
          final values = call.arguments as Map<Object?, Object?>;
          return tabs.sendTab(values['to']! as int, values['x'] as double?);
        case 'endTab':
          tabs.endTab();
        case 'show':
          onShow('${call.arguments}');
        case 'mayClose':
          return mayClose();
        case 'wrote':
          onWrote?.call('${call.arguments}');
        case 'menu':
          onMenu?.call('${call.arguments}');
      }
      return null;
    });
    if (arguments.isNotEmpty) onFiles(arguments, null);
    final waiting = await _invoke<List<Object?>>('ready');
    waiting?.forEach(_receive);
  }

  void stop() => channel.setMethodCallHandler(null);

  void _receive(Object? files) {
    if (files is! Map) return;
    final paths = files['paths'];
    if (paths is! List) return;
    final x = files['x'];
    final y = files['y'];
    onFiles([
      for (final path in paths) '$path',
    ], x is num && y is num ? Offset(x.toDouble(), y.toDouble()) : null);
  }

  /// Brings the window up to date. macOS shows [edited] as a dot in the red
  /// button.
  void show({
    required String title,
    required bool edited,
    required bool dark,
    required Color background,
    List<String> places = const [],
  }) {
    final next = {
      'title': title,
      'edited': edited,
      'dark': dark,
      'background': background.toARGB32(),
      if (_knowsOthers) 'places': places.join('\n'),
    };
    if (mapEquals(next, _shown)) return;
    _shown = next;
    unawaited(_invoke<void>('window', next));
  }

  /// Whether the window fills the whole screen.
  static final ValueNotifier<bool> isFull = ValueNotifier(false);

  static Future<void> fill({required bool on}) async {
    isFull.value = on;
    await _invoke<void>('fullscreen', on);
  }

  /// Whether this is the window that someone works in. On the Mac, it has the
  /// menu bar. Windows of other apps do not count.
  static final ValueNotifier<bool> isKey = ValueNotifier(true);

  /// The other windows of the app. Only the Mac and the iPad know them.
  static final ValueNotifier<List<OtherWindow>> others = ValueNotifier(
    const [],
  );
  static bool get hasOthers => others.value.isNotEmpty;

  static void _setOthers(Object? list) {
    final next = [
      if (list is List)
        for (final entry in list)
          if (entry case {'id': final int id, 'title': final String title})
            (id: id, title: title),
    ];
    if (!listEquals(next, others.value)) others.value = next;
  }

  /// Whether a tab can be dragged from one window to another.
  static bool get dragsTabs => _isMac || _isPad;

  /// Whether the system drags them, and not Flutter. See [TabDrags].
  static bool get hasTabDrags => _isPad;

  /// Where the tabs are on the screen, so that the iPad knows which one is below
  /// the finger. `null` without a bar.
  static void setTabBar(Map<String, Object?>? bar) {
    if (hasTabDrags) unawaited(_invoke<void>('tabBar', bar));
  }

  /// Someone works in this window, and the menu bar follows. On the iPad,
  /// several can be active at the same time.
  static void comeFront() {
    if (_isPad && hasOthers) unawaited(_invoke<void>('front'));
  }

  /// Shows [menus] in the menu bar of the iPad, [onMenu] gets the `id` of the
  /// chosen entry. The Mac has something of its own from Flutter.
  static void setMenus(List<Map<String, Object?>> menus) {
    if (_isPad) unawaited(_invoke<void>('menus', menus));
  }

  static ValueChanged<String>? onMenu;

  /// Tells the other windows that a file in the data folder has changed. On the
  /// desktop they see it themselves, see `SharedFolder`.
  static void wrote(String name) {
    if (_isPad) unawaited(_invoke<void>('wrote', name));
  }

  static ValueChanged<String>? onWrote;

  /// Where a tab from another window is above the bar of this one right now,
  /// from the left edge.
  static final ValueNotifier<double?> tabOver = ValueNotifier(null);

  /// A tab called [title] is being dragged outside of its bar. The system draws
  /// it at the pointer, and the window below shows where it would land. With
  /// `null` it is back.
  static void dragTab(String? title) {
    if (_isMac) unawaited(_invoke<void>('dragTab', title));
  }

  /// Someone has let go of it. Returns whether another window takes it,
  /// [giveTab] then goes there.
  static Future<bool> dropTab() async =>
      _isMac && (await _invoke<bool>('dropTab') ?? false);

  /// Gives the tab in [folder] to the window [to], or to the one that it has
  /// been dropped on. With [x], it goes to that place on the bar there. `false`
  /// if it did not arrive.
  static Future<bool> giveTab(String folder, {int? to, double? x}) async =>
      _knowsOthers &&
      (await _invoke<bool>('giveTab', {'tab': folder, 'to': ?to, 'x': ?x}) ??
          false);

  /// Closes this window without asking. Another one has everything.
  static Future<void> leave() async {
    if (_knowsOthers) await _invoke<void>('leave');
  }

  /// Opens another window, with the tab from the folder [tab] if given. If
  /// [atPointer], it appears where the pointer is. `false` if it did not work.
  ///
  /// On the Mac and the iPad, all windows belong to one app and each has an
  /// engine of its own. Elsewhere, the program simply starts once more.
  static Future<bool> openAnother({String? tab, bool atPointer = false}) async {
    if (_knowsOthers) {
      return await _invoke<bool>('newWindow', {
            'tab': ?tab,
            'atPointer': atPointer,
          }) ??
          false;
    }
    if (!isSupported) return false;
    try {
      await Process.start(Platform.resolvedExecutable, [
        if (tab != null) '--tab=$tab',
      ], mode: ProcessStartMode.detached);
      return true;
    } on ProcessException catch (error) {
      debugPrint('Window: $error');
      return false;
    }
  }

  /// Brings the window to the front that has [place] open. `false` if there is
  /// none.
  static Future<bool> showElsewhere(String place) async =>
      _knowsOthers && (await _invoke<bool>('showElsewhere', place) ?? false);

  /// Closes this window if there is another one. It asks about unsaved changes
  /// like the red button. Only on the Mac.
  static Future<void> closeSpare() async {
    if (_isMac) await _invoke<void>('closeSpare');
  }

  static bool get _isMac =>
      !kIsWeb && defaultTargetPlatform == TargetPlatform.macOS;
  static bool get _isPad =>
      !kIsWeb && defaultTargetPlatform == TargetPlatform.iOS;
  static bool get _knowsOthers => _isMac || _isPad;

  /// Bookmark of macOS for the file at [path]. Without it, the app may no
  /// longer reach it from its sandbox after a restart.
  static Future<Uint8List?> permitFor(String path) async =>
      _isMac ? await _invoke<Uint8List>('permit', path) : null;

  /// Resolves a bookmark and returns where the file is now.
  static Future<String?> usePermit(Uint8List permit) async =>
      _isMac ? await _invoke<String>('usePermit', permit) : null;

  /// Labels the entries of the menu bar that macOS brings along. The keys are
  /// their actions.
  static void nameMenus(Map<String, String> titles) {
    if (_isMac) unawaited(_invoke<void>('menuTitles', titles));
  }

  /// Also empties the list at the icon in the Dock.
  static Future<void> forgetFiles() async {
    if (_isMac) await _invoke<void>('forgetFiles');
  }

  static Future<T?> _invoke<T>(String method, [Object? arguments]) async {
    try {
      return await channel.invokeMethod<T>(method, arguments);
    } on MissingPluginException {
      // A launcher without a counterpart, for example a new one from `flutter
      // create`.
      return null;
    }
  }
}
