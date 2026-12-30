import 'package:flutter/widgets.dart';

import '../l10n/l10n.dart';
import '../mcp/protocol.dart';
import '../model/document.dart';
import '../online/comments.dart';
import '../online/dashboard.dart';
import '../online/remote_file.dart';
import '../platform/file_gateway.dart';
import 'canvas_menu.dart';
import 'tab_pack.dart';

/// What a tab shows first. In the browser, that is the address in the link.
sealed class TabStart {
  const TabStart();

  /// Two tabs with the same place would show the same. `null` if it does not
  /// matter.
  String? get place => null;

  /// Name of the file while it is still loading.
  String? get name => null;

  /// Identifier of the account that it needs, see `PenpotAccount.id`. Without
  /// it, the tab goes on with the one of the tab that it was opened from.
  String? get account => null;
}

/// The dashboard, if given with a project of a team.
final class DashboardStart extends TabStart {
  const DashboardStart({this.teamId, this.projectId, this.account});

  @override
  final String? account;

  final String? teamId;
  final String? projectId;
}

/// A new, empty file.
final class NewFileStart extends TabStart {
  const NewFileStart();
}

/// The demo that comes with the app.
final class DemoStart extends TabStart {
  const DemoStart();
}

/// A file from this device.
final class DeviceFileStart extends TabStart {
  const DeviceFileStart(this.file);

  final OpenedFile file;

  static String placeOf(String path) => 'device:$path';

  @override
  String? get place => switch (file.path) {
    final path? => placeOf(path),
    null => null,
  };

  @override
  String get name => file.name;
}

/// A file from the server.
final class ServerFileStart extends TabStart {
  const ServerFileStart(
    this.file, {
    this.origin,
    this.pageId,
    this.componentId,
    this.thread,
    this.account,
  });

  final DashFile file;

  @override
  final String? account;

  /// Name of the project.
  final String? origin;

  /// Page that is to be open.
  final String? pageId;

  /// Main component that is to be selected.
  final String? componentId;

  /// Comments that are to be open.
  final CommentThread? thread;

  /// Whether there is more to show than the file.
  bool get hasGoal => componentId != null || thread != null;

  /// Several accounts can have access to the same file, with different rights.
  static String placeOf(String fileId, String? account) =>
      'server:${account ?? ''}/$fileId';

  @override
  String get place => placeOf(file.id, account);

  @override
  String get name => file.name;
}

/// What the viewer shows.
enum ViewSection {
  interactions('play', 'Interactions (G V)'),
  comments('comments', 'Comments (G C)'),
  inspect('code', 'Inspect (G I)');

  const ViewSection(this.icon, this._label);

  final String icon;
  final String _label;
  String get label => tr(_label);
}

/// The prototype of a file as it is right now. Penpot opens its view mode in a
/// tab of its own too, one per file.
final class ViewStart extends TabStart {
  const ViewStart({
    required this.document,
    required this.pageId,
    this.boardId,
    this.remote,
    this.origin,
    this.section = ViewSection.interactions,
  });

  final PenpotDocument document;
  final String pageId;

  /// What is open at first.
  final ViewSection section;
  final String? boardId;

  /// Where comments and share links belong to.
  final RemoteDocument? remote;
  final String? origin;

  static const String prefix = 'view:';

  @override
  String get place => '$prefix${document.mainFileId}';

  @override
  String get name => document.name;
}

/// A tab that another window has given away.
final class PackedStart extends TabStart {
  const PackedStart(this.pack, {this.isRescued = false});

  final TabPack pack;

  /// The app ended last time without asking about it.
  final bool isRescued;

  @override
  String? get place => pack.place;

  @override
  String? get name => pack.title;

  @override
  String? get account => pack.account;
}

/// What the window needs from the content of a tab.
abstract interface class TabView {
  /// Shows [start] in a tab that is already there.
  void begin(TabStart start);

  /// Files from the system, dropped at the position [at] in the window.
  void receive(List<String> paths, Offset? at);

  /// Whether the tab may go. Asks if something has not been saved.
  Future<bool> mayClose();

  /// Another tab comes to the front.
  void rest();

  /// This one is in front again.
  void wake();

  /// Has not been in front for a while, pictures can be drawn again later.
  void release();

  /// Memory runs out. Whatever can be read or drawn again goes, with [isSeen]
  /// only what is not on the screen.
  void shed({required bool isSeen});

  /// Everything that another window needs to go on with it. `null` if that is
  /// not possible or not wanted.
  Future<TabPack?> pack();

  /// What is not saved yet, without asking anything. `null` if there is
  /// nothing.
  Future<TabPack?> packUnsaved();

  /// Where the tab is, to come back to it after a restart. `null` if there is
  /// nothing to come back to.
  TabPack? packPlace();

  /// What is not saved yet, to see whether it has changed. `null` if there is
  /// nothing.
  Object? get unsaved;

  /// Whether that goes to a server by itself.
  bool get savesItself;

  /// Brings the copy of a file from the server up to date, see `OfflineFiles`.
  Future<void> keepCopy();

  /// Shows [text] for a moment.
  void tell(String text);

  List<McpTool> get tools;
}

/// One tab. Its content reports what the bar and the window show of it.
class EditorTab extends ChangeNotifier {
  EditorTab(this.start, {this.opener});

  final TabStart start;

  /// Closing it leads back to this one.
  EditorTab? opener;

  final GlobalKey<NavigatorState> navigator = GlobalKey();
  TabView? view;

  bool get isViewer => _place?.startsWith(ViewStart.prefix) ?? false;

  /// Name of the open file, `null` in the dashboard.
  String? get file => _file;
  late String? _file = start.name;

  String get title => _title;
  late String _title = start.name ?? '';

  bool get isEdited => _isEdited;
  bool _isEdited = false;

  String? get place => _place;
  late String? _place = start.place;

  /// Wants the whole window for itself.
  bool get isFull => _isFull;
  bool _isFull = false;

  set isFull(bool value) {
    if (value == _isFull) return;
    _isFull = value;
    notifyListeners();
  }

  void show({
    required String? file,
    required String title,
    required bool isEdited,
    required String? place,
  }) {
    if (file == _file &&
        title == _title &&
        isEdited == _isEdited &&
        place == _place) {
      return;
    }
    _file = file;
    _title = title;
    _isEdited = isEdited;
    _place = place;
    notifyListeners();
  }
}

/// The tabs of the window, in the order of the bar.
class TabDesk extends ChangeNotifier {
  TabDesk(EditorTab first) : _tabs = [first], _seen = [first] {
    first.addListener(notifyListeners);
  }

  List<EditorTab> get tabs => List.unmodifiable(_tabs);
  final List<EditorTab> _tabs;

  /// The latest one last.
  final List<EditorTab> _seen;

  EditorTab get active => _seen.last;

  /// The one that AI tools work in. A viewer only shows what is in another one.
  EditorTab get worked {
    final opener = active.opener;
    return active.isViewer && opener != null && _tabs.contains(opener)
        ? opener
        : active;
  }

  /// All that keep their pictures, the others have not been in front for long.
  static const int _warm = 3;
  Iterable<EditorTab> get cold =>
      _seen.take(_seen.length > _warm ? _seen.length - _warm : 0);

  /// Puts a tab beside [from] or to the place [at] and in front, or lets it
  /// load in the back.
  EditorTab open(
    TabStart start, {
    EditorTab? from,
    int? at,
    bool inBack = false,
  }) {
    final tab = EditorTab(start, opener: from)..addListener(notifyListeners);
    var index = from == null
        ? (at ?? _tabs.length).clamp(0, _tabs.length)
        : _tabs.indexOf(from) + 1;
    // After what has already been opened from there, like in a browser.
    while (from != null &&
        index < _tabs.length &&
        identical(_tabs[index].opener, from)) {
      index++;
    }
    _tabs.insert(index, tab);
    inBack ? _seen.insert(0, tab) : _seen.add(tab);
    notifyListeners();
    return tab;
  }

  /// The tab with [place], if there is one.
  EditorTab? at(String? place) => place == null
      ? null
      : _tabs.where((tab) => tab.place == place).firstOrNull;

  /// Goes to what is open already. `false` if there is no such tab.
  bool showAt(String? place) {
    final tab = at(place);
    if (tab == null) return false;
    select(tab);
    return true;
  }

  void select(EditorTab tab) {
    if (identical(tab, active) || !_tabs.contains(tab)) return;
    _seen
      ..remove(tab)
      ..add(tab);
    notifyListeners();
  }

  /// The next one or, with -1, the one before. After the last comes the first.
  void step(int by) =>
      select(_tabs[(_tabs.indexOf(active) + by) % _tabs.length]);

  void move(EditorTab tab, int index) {
    final from = _tabs.indexOf(tab);
    if (from < 0 || from == index) return;
    _tabs
      ..removeAt(from)
      ..insert(index.clamp(0, _tabs.length), tab);
    notifyListeners();
  }

  /// Takes a tab away without asking. The last one stays.
  void remove(EditorTab tab) {
    if (_tabs.length < 2 || !_tabs.contains(tab)) return;
    final index = _tabs.indexOf(tab);
    final wasActive = identical(tab, active);
    _tabs.removeAt(index);
    _seen.remove(tab);
    if (wasActive) {
      final opener = tab.opener;
      final next = opener != null && _tabs.contains(opener)
          ? opener
          : _tabs[index.clamp(0, _tabs.length - 1)];
      _seen
        ..remove(next)
        ..add(next);
    }
    for (final other in _tabs) {
      if (identical(other.opener, tab)) other.opener = null;
    }
    tab.removeListener(notifyListeners);
    notifyListeners();
  }

  @override
  void dispose() {
    for (final tab in _tabs) {
      tab
        ..removeListener(notifyListeners)
        ..dispose();
    }
    super.dispose();
  }
}

/// What the content of a tab can ask of the window around it.
abstract interface class TabWindow {
  TabDesk get desk;

  /// Asks about unsaved changes and closes [tab].
  Future<void> close(EditorTab tab);

  /// Whether something [place] is open in another window. That one comes to the
  /// front then.
  Future<bool> showElsewhere(String? place);

  /// Entries for tabs in the menu “File”.
  List<MenuEntry> fileMenu();

  /// The same for the menu “Window” on the Mac.
  List<MenuEntry> windowMenu();
}

/// Tells everything in a tab whether it is in front.
class TabScope extends InheritedWidget {
  const TabScope({
    super.key,
    required this.tab,
    required this.isActive,
    required super.child,
  });

  final EditorTab tab;
  final bool isActive;

  /// Also `true` where there are no tabs.
  static bool isActiveOf(BuildContext context) =>
      context.dependOnInheritedWidgetOfExactType<TabScope>()?.isActive ?? true;

  static EditorTab? tabOf(BuildContext context) =>
      context.getInheritedWidgetOfExactType<TabScope>()?.tab;

  @override
  bool updateShouldNotify(TabScope oldWidget) =>
      isActive != oldWidget.isActive || !identical(tab, oldWidget.tab);
}
