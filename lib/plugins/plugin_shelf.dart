import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:path_provider/path_provider.dart';

import '../format/json_utils.dart';
import 'plugin_manifest.dart';

/// The installed plugins and what they store. All tabs have the same one, the
/// list is in the data folder of the app.
class PluginShelf extends ChangeNotifier {
  PluginShelf({Future<File> Function()? file}) : _file = file ?? _standard;

  final Future<File> Function() _file;

  static Future<File> _standard() async =>
      File('${(await getApplicationSupportDirectory()).path}/plugins.json');

  List<PluginManifest> _installed = const [];
  List<PluginManifest> get installed => _installed;

  /// What plugins store with `penpot.localStorage`.
  final Map<String, Map<String, String>> _storage = {};

  Future<void> _saving = Future.value();
  bool _isDisposed = false;

  Future<void> load() async {
    try {
      final file = await _file();
      if (!file.existsSync()) return;
      final json = asJson(jsonDecode(await file.readAsString()));
      if (_isDisposed) return;
      _installed = [
        ..._installed,
        for (final entry in asJsonList(json?['plugins']))
          if (PluginManifest.fromJson(entry) case final plugin?)
            if (!_installed.any((other) => other.id == plugin.id)) plugin,
      ];
      for (final MapEntry(:key, :value)
          in (asJson(json?['storage']) ?? const {}).entries) {
        _storage.putIfAbsent(
          key,
          () => {
            for (final item in (asJson(value) ?? const {}).entries)
              item.key: '${item.value}',
          },
        );
      }
      notifyListeners();
    } on Object catch (error) {
      debugPrint('Plugins: $error');
    }
  }

  /// Takes over what another window has changed.
  Future<void> follow() async {
    try {
      await _saving;
      final json = asJson(
        jsonDecode(await (await _file()).readAsString()),
      );
      if (json == null || _isDisposed) return;
      final before = jsonEncode([for (final it in _installed) it.toJson()]);
      if (jsonEncode(json['plugins']) == before) return;
      _installed = const [];
      _storage.clear();
      await load();
    } on Object catch (error) {
      debugPrint('Plugins: $error');
    }
  }

  void _save() {
    _saving = _saving.then((_) async {
      try {
        final file = await _file();
        await file.create(recursive: true);
        await file.writeAsString(
          jsonEncode({
            'plugins': [for (final plugin in _installed) plugin.toJson()],
            'storage': _storage,
          }),
          flush: true,
        );
      } on Object catch (error) {
        debugPrint('Plugins: $error');
      }
    });
  }

  /// Done as soon as everything has been written.
  @visibleForTesting
  Future<void> get saved => _saving;

  /// Adds a plugin at the front, or a new version in its place.
  void put(PluginManifest plugin) {
    final at = _installed.indexWhere((other) => other.id == plugin.id);
    _installed = at < 0
        ? [plugin, ..._installed]
        : [..._installed..[at] = plugin];
    notifyListeners();
    _save();
  }

  void remove(PluginManifest plugin) {
    _installed = [
      for (final other in _installed)
        if (other.id != plugin.id) other,
    ];
    _storage.remove(plugin.id);
    notifyListeners();
    _save();
  }

  Map<String, String> stored(PluginManifest plugin) =>
      _storage[plugin.id] ?? const {};

  void store(PluginManifest plugin, Map<String, String> values) {
    _storage[plugin.id] = values;
    _save();
  }

  @override
  void dispose() {
    _isDisposed = true;
    super.dispose();
  }
}
