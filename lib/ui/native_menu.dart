import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';

import '../l10n/l10n.dart';
import '../platform/desktop_window.dart';
import '../platform/key_map.dart';
import 'canvas_menu.dart';

/// Menu bar at the top of the screen on the Mac and the iPad. It does not exist
/// on other systems.
class NativeMenu extends StatefulWidget {
  const NativeMenu({
    super.key,
    required this.name,
    required this.entries,
    required this.child,
    this.window = _none,
    this.isActive = true,
  });

  static List<MenuEntry> _none() => const [];

  /// Name of the app. Entries under this name get into the menu of the app,
  /// macOS writes its bold title itself.
  final String name;

  /// Builds the menus, the last one is the help. Asked again with every choice,
  /// so that always the current action runs.
  final List<MenuEntry> Function() entries;

  /// More for the menu “Window”, below what macOS has there.
  final List<MenuEntry> Function() window;

  /// Every tab has its menus, but only the one in front shows them.
  final bool isActive;
  final Widget child;

  static bool get isSupported => !kIsWeb && usesCmdKey;

  static bool get _isPad => defaultTargetPlatform == TargetPlatform.iOS;

  static final RegExp _keys = RegExp(r'^([⌘⌥⇧]*⌘[⌘⌥⇧]*)([A-Z↑↓])$');

  /// The shortcut for [keys], for example “⌥⌘C”. `null` without Cmd, because
  /// the menu bar would catch that while typing too, and for characters that
  /// are elsewhere depending on the keyboard.
  ///
  /// With Cmd, text field and canvas get the key first. Only what they cannot
  /// use gets to the menu bar.
  static SingleActivator? shortcutOf(String keys) {
    final match = _keys.firstMatch(keys);
    if (match == null) return null;
    final modifiers = match[1]!;
    final key = match[2]!;
    return SingleActivator(
      switch (key) {
        '↑' => LogicalKeyboardKey.arrowUp,
        '↓' => LogicalKeyboardKey.arrowDown,
        _ => LogicalKeyboardKey(key.toLowerCase().codeUnitAt(0)),
      },
      meta: true,
      alt: modifiers.contains('⌥'),
      shift: modifiers.contains('⇧'),
    );
  }

  @override
  State<NativeMenu> createState() => _NativeMenuState();
}

class _NativeMenuState extends State<NativeMenu> {
  /// It has to be quiet for this long until the menu bar follows. While
  /// dragging on the canvas, something changes with every frame otherwise.
  static const Duration _rest = Duration(milliseconds: 120);

  String _signature = '';
  Timer? _timer;

  @override
  void initState() {
    super.initState();
    if (!NativeMenu.isSupported) return;
    DesktopWindow.isKey.addListener(_onKey);
    if (_isShown) _refresh();
  }

  /// All windows share one menu bar.
  bool get _isShown => widget.isActive && DesktopWindow.isKey.value;

  void _onKey() {
    _signature = '';
    if (_isShown) _refresh();
  }

  @override
  void didUpdateWidget(NativeMenu oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (!NativeMenu.isSupported) return;
    _timer?.cancel();
    if (!_isShown) {
      _signature = '';
      return;
    }
    // From another tab, the whole bar changes.
    if (!oldWidget.isActive) return _refresh();
    _timer = Timer(_rest, _refresh);
  }

  @override
  void dispose() {
    _timer?.cancel();
    // The menus stay, the next tab has already sent its own.
    DesktopWindow.isKey.removeListener(_onKey);
    if (DesktopWindow.onMenu == _choose) DesktopWindow.onMenu = null;
    super.dispose();
  }

  /// Sends the menus if something has changed. Not with a [PlatformMenuBar]:
  /// with every change of the tab, the canvas would have to move into it.
  void _refresh() {
    final entries = widget.entries();
    final window = widget.window();
    final signature = [
      L10n.language.code,
      ...entries.map(_sign),
      '/',
      ...window.map(_sign),
    ].join();
    if (signature == _signature) return;
    _signature = signature;
    final own = entries.indexWhere((entry) => entry.label == widget.name);
    if (NativeMenu._isPad) return _sendToPad(entries, own, window);
    _nameProvided();
    final menus = [
      for (final (index, entry) in entries.indexed)
        if (index != own)
          PlatformMenu(
            label: entry.label,
            menus: _items(entry.children, [index], widget.entries),
          ),
    ];
    WidgetsBinding.instance.platformMenuDelegate.setMenus([
      _appMenu(
        own < 0
            ? const []
            : _items(entries[own].children, [own], widget.entries),
      ),
      ...menus.take(menus.length - 1),
      _windowMenu(window),
      menus.last,
    ]);
  }

  @override
  Widget build(BuildContext context) => widget.child;

  static String _sign(MenuEntry entry) => [
    entry.label,
    entry.shownKeys,
    entry.enabled,
    entry.checked,
    entry.gap,
    '(',
    ...entry.children.map(_sign),
    ')',
  ].join('|');

  /// Otherwise the entries of macOS have the names from the launcher.
  void _nameProvided() => DesktopWindow.nameMenus({
    'orderFrontStandardAboutPanel:': tr('About {0}', [widget.name]),
    'hide:': tr('Hide {0}', [widget.name]),
    'hideOtherApplications:': tr('Hide Others'),
    'unhideAllApplications:': tr('Show All'),
    'terminate:': tr('Quit {0}', [widget.name]),
    'performMiniaturize:': tr('Minimize'),
    'performZoom:': trIn('window', 'Zoom'),
    'toggleFullScreen:': tr('Full screen'),
    'arrangeInFront:': tr('Bring All to Front'),
  });

  PlatformMenu _appMenu(List<PlatformMenuItem> own) => PlatformMenu(
    label: widget.name,
    menus: [
      _provided(const [PlatformProvidedMenuItemType.about]),
      ...own,
      _provided(const [
        PlatformProvidedMenuItemType.hide,
        PlatformProvidedMenuItemType.hideOtherApplications,
        PlatformProvidedMenuItemType.showAllApplications,
      ]),
      _provided(const [PlatformProvidedMenuItemType.quit]),
    ],
  );

  PlatformMenu _windowMenu(List<MenuEntry> own) => PlatformMenu(
    label: tr('Window'),
    menus: [
      _provided(const [
        PlatformProvidedMenuItemType.minimizeWindow,
        PlatformProvidedMenuItemType.zoomWindow,
        PlatformProvidedMenuItemType.toggleFullScreen,
      ]),
      _provided(const [PlatformProvidedMenuItemType.arrangeWindowsInFront]),
      ..._items(own, const [], widget.window),
    ],
  );

  static PlatformMenuItemGroup _provided(
    List<PlatformProvidedMenuItemType> types,
  ) => PlatformMenuItemGroup(
    members: [
      for (final type in types)
        if (PlatformProvidedMenuItem.hasMenu(type))
          PlatformProvidedMenuItem(type: type),
    ],
  );

  /// The [entries] at [path] in [source], separated by a line at every gap.
  List<PlatformMenuItem> _items(
    List<MenuEntry> entries,
    List<int> path,
    List<MenuEntry> Function() source,
  ) {
    final groups = <List<PlatformMenuItem>>[[]];
    for (final (index, child) in entries.indexed) {
      final own = [...path, index];
      if (child.gap && groups.last.isNotEmpty) groups.add([]);
      groups.last.add(
        child.children.isNotEmpty
            ? PlatformMenu(
                label: child.label,
                menus: _items(child.children, own, source),
              )
            : PlatformMenuItem(
                // Flutter has no check mark here.
                label: child.checked ? '✓ ${child.label}' : child.label,
                shortcut: NativeMenu.shortcutOf(child.shownKeys),
                onSelected: child.enabled
                    ? () => _run(source(), own, child.label)
                    : null,
              ),
      );
    }
    return [
      for (final group in groups)
        if (group.isNotEmpty) PlatformMenuItemGroup(members: group),
    ];
  }

  // --- iPad -----------------------------------------------------------------

  /// Everything in the menu bar by the `id` that comes back when someone has
  /// chosen it.
  final Map<String, ({MenuEntry entry, List<int> path, bool isWindow})> _sent =
      {};

  void _sendToPad(List<MenuEntry> entries, int own, List<MenuEntry> window) {
    _sent.clear();
    DesktopWindow.onMenu = _choose;
    Map<String, Object?> menu(int index, String kind) => {
      'label': entries[index].label,
      'kind': kind,
      'items': _described(entries[index].children, [index]),
    };
    DesktopWindow.setMenus([
      if (own >= 0) menu(own, 'app'),
      for (var index = 0; index < entries.length - 1; index++)
        if (index != own) menu(index, ''),
      {
        'label': tr('Window'),
        'kind': 'window',
        'items': _described(window, const [], isWindow: true),
      },
      if (entries.length - 1 != own) menu(entries.length - 1, 'help'),
    ]);
  }

  List<Map<String, Object?>> _described(
    List<MenuEntry> entries,
    List<int> path, {
    bool isWindow = false,
  }) => [
    for (final (index, entry) in entries.indexed)
      if ([...path, index] case final own)
        {
          'label': entry.label,
          'gap': entry.gap,
          if (entry.children.isNotEmpty)
            'items': _described(entry.children, own, isWindow: isWindow)
          else ...{
            'id': _idOf(entry, own, isWindow: isWindow),
            'on': entry.enabled,
            'checked': entry.checked,
            if (NativeMenu.shortcutOf(entry.shownKeys) case final keys?) ...{
              'key': entry.shownKeys.characters.last,
              'shift': keys.shift,
              'alt': keys.alt,
            },
          },
        },
  ];

  String _idOf(MenuEntry entry, List<int> path, {required bool isWindow}) {
    final id = '${isWindow ? 'window' : 'app'}/${path.join('/')}';
    _sent[id] = (entry: entry, path: path, isWindow: isWindow);
    return id;
  }

  void _choose(String id) {
    final chosen = _sent[id];
    if (chosen == null || !mounted) return;
    final (:entry, :path, :isWindow) = chosen;
    // By key it can come here twice: the interface has already seen a key that
    // is still down.
    final key = NativeMenu.shortcutOf(entry.shownKeys)?.trigger;
    if (key != null &&
        HardwareKeyboard.instance.logicalKeysPressed.contains(key)) {
      return;
    }
    // With Cmd still down, it was a key. Unlike macOS, iPadOS asks the menu bar
    // first, and text fields would never see their own shortcuts.
    if (key != null &&
        HardwareKeyboard.instance.isMetaPressed &&
        _offer(key)) {
      return;
    }
    _run(isWindow ? widget.window() : widget.entries(), path, entry.label);
  }

  /// Offers [key] to what has the focus, the way Flutter does it. Returns
  /// whether something there has used it.
  static bool _offer(LogicalKeyboardKey key) {
    final focus = FocusManager.instance.primaryFocus;
    if (focus == null) return false;
    final letter = key.keyId - LogicalKeyboardKey.keyA.keyId;
    final event = KeyDownEvent(
      physicalKey: key == LogicalKeyboardKey.arrowUp
          ? PhysicalKeyboardKey.arrowUp
          : key == LogicalKeyboardKey.arrowDown
          ? PhysicalKeyboardKey.arrowDown
          : PhysicalKeyboardKey(PhysicalKeyboardKey.keyA.usbHidUsage + letter),
      logicalKey: key,
      timeStamp: Duration.zero,
    );
    for (final node in [focus, ...focus.ancestors]) {
      switch (node.onKeyEvent?.call(node, event)) {
        case KeyEventResult.handled:
          return true;
        case KeyEventResult.skipRemainingHandlers:
          return false;
        case KeyEventResult.ignored || null:
      }
    }
    return false;
  }

  /// Runs the entry at [path] if the same one is still there.
  void _run(List<MenuEntry> entries, List<int> path, String label) {
    for (final index in path.take(path.length - 1)) {
      if (index >= entries.length) return;
      entries = entries[index].children;
    }
    if (path.last >= entries.length) return;
    final entry = entries[path.last];
    if (entry.label == label && entry.enabled) entry.onTap?.call();
  }
}
