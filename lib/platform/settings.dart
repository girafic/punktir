import 'dart:convert';
import 'dart:io';
import 'dart:ui' show Offset;

import 'package:flutter/foundation.dart';
import 'package:path_provider/path_provider.dart';

import '../format/json_utils.dart';
import '../l10n/l10n.dart';
import 'desktop_window.dart';
import 'key_map.dart';

/// Order as when switching in Penpot.
enum ThemeChoice {
  dark('Switch to light theme'),
  light('Switch to system theme'),
  system('Switch to dark theme');

  const ThemeChoice(this._switchLabel);

  /// Label for the step to the next one.
  final String _switchLabel;
  String get switchLabel => tr(_switchLabel);

  ThemeChoice get next => values[(index + 1) % values.length];
}

/// Settings that survive a restart, the same as in Penpot. They are in the data
/// folder of the app as `settings.json`.
class AppSettings extends ChangeNotifier {
  /// Without [file] they only apply until the app closes.
  AppSettings({Future<File> Function()? file}) : _file = file;

  factory AppSettings.stored() => AppSettings(
    file: () async =>
        File('${(await getApplicationSupportDirectory()).path}/settings.json'),
  );

  final Future<File> Function()? _file;
  Json _values = const {};

  /// What the file says, as far as this window knows.
  String _written = '';
  Future<void> _saving = Future.value();

  ThemeChoice get theme =>
      ThemeChoice.values.asNameMap()[_values['theme']] ?? ThemeChoice.dark;
  set theme(ThemeChoice value) => _put('theme', value.name);

  /// Language of the interface, `null` follows the system.
  AppLanguage? get language => AppLanguage.of(_values['language'] as String?);
  set language(AppLanguage? value) => _put('language', value?.code);

  /// The arrow keys move by this much, [nudgeBig] with Shift.
  double get nudgeSmall => _length('nudgeSmall', 1);
  set nudgeSmall(double value) => _put('nudgeSmall', value);

  double get nudgeBig => _length('nudgeBig', 10);
  set nudgeBig(double value) => _put('nudgeBig', value);

  bool get rulers => _values['rulers'] != false;
  set rulers(bool value) => _put('rulers', value);

  bool get boardNames => _values['boardNames'] != false;
  set boardNames(bool value) => _put('boardNames', value);

  /// Whether comments are visible while editing too.
  bool get comments => _values['comments'] != false;
  set comments(bool value) => _put('comments', value);

  /// Whether files on the server are saved by themselves.
  bool get autoSave => _values['autoSave'] != false;
  set autoSave(bool value) => _put('autoSave', value);

  /// Whether files from the server stay on this device, see `OfflineFiles`.
  bool get keepsOffline => _values['offline'] != false;
  set keepsOffline(bool value) => _put('offline', value);

  bool get hidesResolved => _values['hidesResolved'] == true;
  set hidesResolved(bool value) => _put('hidesResolved', value);

  /// Whether the dashboard shows files as a list instead of tiles.
  bool get listsFiles => _values['listsFiles'] == true;
  set listsFiles(bool value) => _put('listsFiles', value);

  /// Whether the dashboard suggests inviting people to a team.
  bool get teamHero => _values['teamHero'] != false;
  set teamHero(bool value) => _put('teamHero', value);

  /// Panel at the bottom edge, `null` without one.
  String? get palette => _values['palette'] as String?;
  set palette(String? value) => _put('palette', value);

  /// Whether a pen was ever used on this device. From then on, a finger only
  /// moves the canvas as long as [fingersPan] says so.
  bool get penSeen => _values['penSeen'] == true;
  set penSeen(bool value) => _put('penSeen', value);

  bool get fingersPan => _values['fingersPan'] != false;
  set fingersPan(bool value) => _put('fingersPan', value);

  /// Where the middle of the touch bar is, as a part of the window from 0 to 1.
  /// `null` until someone moves it.
  Offset? get touchBarPlace => switch (_values['touchBarPlace']) {
    [final num x, final num y] => Offset(x.toDouble(), y.toDouble()),
    _ => null,
  };
  set touchBarPlace(Offset? value) =>
      _put('touchBarPlace', value == null ? null : [value.dx, value.dy]);

  bool get touchBarUpright => _values['touchBarUpright'] == true;
  set touchBarUpright(bool value) => _put('touchBarUpright', value);

  /// Whether the app looks for a newer version now and then. The rest is what
  /// came out, see `UpdateCheck`.
  bool get looksForUpdates => _values['updates'] != false;
  set looksForUpdates(bool value) => _put('updates', value);

  /// Whether newer versions install themselves, see `Updater`.
  bool get installsUpdates => _values['installsUpdates'] == true;
  set installsUpdates(bool value) => _put('installsUpdates', value);

  DateTime? get lookedForUpdates => switch (_values['lookedForUpdates']) {
    final String time => DateTime.tryParse(time),
    _ => null,
  };
  set lookedForUpdates(DateTime? value) =>
      _put('lookedForUpdates', value?.toUtc().toIso8601String());

  String? get latestVersion => switch (_values['latestVersion']) {
    final String version => version,
    _ => null,
  };
  set latestVersion(String? value) => _put('latestVersion', value);

  String? get skippedVersion => switch (_values['skippedVersion']) {
    final String version => version,
    _ => null,
  };
  set skippedVersion(String? value) => _put('skippedVersion', value);

  /// The version whose news someone has seen, see `showNews`.
  String? get seenVersion => switch (_values['seenVersion']) {
    final String version => version,
    _ => null,
  };
  set seenVersion(String? value) => _put('seenVersion', value);

  /// Whether the app has never run here before. Other versions leave at least
  /// one of these behind.
  static Future<bool> isFirstStart({Directory? folder}) async {
    final data = folder ?? await getApplicationSupportDirectory();
    return ![
      for (final name in const [
        'settings.json',
        'recent-files.json',
        'penpot-server.json',
        'plugins.json',
        'fonts',
        'kept-tabs',
      ])
        FileSystemEntity.typeSync('${data.path}/$name'),
    ].any((type) => type != FileSystemEntityType.notFound);
  }

  /// Recently chosen colors, the latest first.
  List<String> get recentColors => [
    if (_values['recentColors'] case final List<Object?> colors)
      ...colors.whereType<String>(),
  ];
  set recentColors(List<String> value) {
    if (!listEquals(value, recentColors)) _put('recentColors', value);
  }

  /// Own keyboard shortcuts.
  KeyMap get keys => _keys ??= KeyMap.fromJson(_values['shortcuts']);
  KeyMap? _keys;
  set keys(KeyMap value) {
    if (value == keys) return;
    _keys = value;
    _put('shortcuts', value.toJson());
  }

  double _length(String key, double fallback) {
    final value = asDouble(_values[key]);
    return value == null || !value.isFinite || value <= 0 ? fallback : value;
  }

  void _put(String key, Object? value) {
    if (_values[key] == value) return;
    _values = {..._values, key: value};
    notifyListeners();
    _save();
  }

  Future<void> load() async {
    if (_file == null) return;
    try {
      final file = await _file();
      // It does not exist yet at the first start.
      if (!file.existsSync()) return;
      final text = await file.readAsString();
      final json = asJson(jsonDecode(text));
      if (json == null) return;
      _written = text;
      _values = {...json, ..._values};
      _keys = null;
      notifyListeners();
    } on Object catch (error) {
      // A broken file should not lock anyone out.
      debugPrint('Settings: $error');
    }
  }

  /// Takes over what another window has changed.
  Future<void> follow() async {
    if (_file == null) return;
    try {
      await _saving;
      final text = await (await _file()).readAsString();
      if (text == _written) return;
      final json = asJson(jsonDecode(text));
      if (json == null) return;
      _written = text;
      _values = json;
      _keys = null;
      notifyListeners();
    } on Object catch (error) {
      debugPrint('Settings: $error');
    }
  }

  /// Writes one after the other, otherwise the older state could win in the
  /// end.
  void _save() {
    final target = _file;
    if (target == null) return;
    _saving = _saving.then((_) async {
      try {
        final file = await target();
        await file.create(recursive: true);
        final text = _written = jsonEncode(_values);
        await file.writeAsString(text, flush: true);
        DesktopWindow.wrote('settings.json');
      } on Object catch (error) {
        debugPrint('Settings: $error');
      }
    });
  }

  /// Done as soon as everything has been written.
  @visibleForTesting
  Future<void> get saved => _saving;
}
