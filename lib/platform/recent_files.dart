import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:path_provider/path_provider.dart';

import '../format/json_utils.dart';
import 'desktop_window.dart';
import 'documents.dart';

/// Recently opened and saved files, the latest first. The list is in the data
/// folder of the app.
class RecentFiles extends ChangeNotifier {
  RecentFiles({Future<File> Function()? file}) : _file = file ?? _standard;

  static const int limit = 10;

  final Future<File> Function() _file;

  /// For every location, the permission from macOS or iOS to read the file after
  /// a restart too, see [DesktopWindow.permitFor] and [Documents.permitFor].
  /// Empty on other systems.
  Map<String, String> _entries = const {};
  Future<void> _saving = Future.value();
  bool _isDisposed = false;

  static Future<File> _standard() async => File(
    '${(await getApplicationSupportDirectory()).path}/recent-files.json',
  );

  Iterable<String> get paths => _entries.keys;

  /// The name of the file, with its folder if it is in the list twice.
  String labelOf(String path) {
    final parts = path.split(RegExp(r'[/\\]'));
    final twins = paths.where(
      (p) => p.split(RegExp(r'[/\\]')).last == parts.last,
    );
    final folder = parts.length > 1 ? parts[parts.length - 2] : '';
    // On Android the address of the file is in front, it says nothing.
    return twins.length > 1 && folder.isNotEmpty && !folder.endsWith('#')
        ? '${parts.last} – $folder'
        : parts.last;
  }

  Future<void> load() async {
    try {
      final file = await _file();
      // At the first start.
      if (!file.existsSync()) return;
      final json = jsonDecode(await file.readAsString());
      if (json is! List) return;
      _set({
        // What was opened in the meantime stays in front.
        ..._entries,
        for (final entry in json)
          if (asJson(entry) case {'path': final String path})
            if (!_entries.containsKey(path))
              path: '${asJson(entry)!['permit'] ?? ''}',
      });
    } on Exception catch (error) {
      debugPrint('Recent files: $error');
    }
  }

  /// Takes over what another window has changed.
  Future<void> follow() async {
    try {
      await _saving;
      final json = jsonDecode(await (await _file()).readAsString());
      if (json is! List) return;
      final entries = {
        for (final entry in json)
          if (asJson(entry) case {'path': final String path})
            path: '${asJson(entry)!['permit'] ?? ''}',
      };
      if (!listEquals([...entries.keys], [..._entries.keys])) _set(entries);
    } on Exception catch (error) {
      debugPrint('Recent files: $error');
    }
  }

  Future<void> add(String path) async {
    if (Documents.isSupported && !await Documents.lasts(path)) return;
    _set({path: _entries[path] ?? '', ..._without(path)});
    final permit = Documents.isSupported
        ? await Documents.permitFor(path)
        : await DesktopWindow.permitFor(path);
    if (permit != null && _entries.containsKey(path)) {
      _set({
        for (final MapEntry(:key, :value) in _entries.entries)
          key: key == path ? base64Encode(permit) : value,
      });
    }
    await _save();
  }

  Future<void> remove(String path) {
    _set(_without(path));
    return _save();
  }

  Future<void> clear() async {
    _set(const {});
    await DesktopWindow.forgetFiles();
    await _save();
  }

  /// Where the file is now. macOS and iOS find it even if it was renamed or
  /// moved in the meantime.
  Future<String> locate(String path) async {
    final permit = _entries[path] ?? '';
    if (permit.isEmpty) return path;
    final bookmark = base64Decode(permit);
    return await (Documents.isSupported
            ? Documents.usePermit(bookmark)
            : DesktopWindow.usePermit(bookmark)) ??
        path;
  }

  Map<String, String> _without(String path) => {
    for (final MapEntry(:key, :value) in _entries.entries)
      if (key != path) key: value,
  };

  void _set(Map<String, String> entries) {
    if (_isDisposed) return;
    _entries = Map.fromEntries(entries.entries.take(limit));
    notifyListeners();
  }

  /// Writes one after the other, otherwise the older list could win in the end.
  Future<void> _save() => _saving = _saving.then((_) async {
    try {
      final file = await _file();
      await file.create(recursive: true);
      await file.writeAsString(
        jsonEncode([
          for (final MapEntry(:key, :value) in _entries.entries)
            {'path': key, if (value.isNotEmpty) 'permit': value},
        ]),
        flush: true,
      );
      DesktopWindow.wrote('recent-files.json');
    } on Exception catch (error) {
      // Everything else still works without the list.
      debugPrint('Recent files: $error');
    }
  });

  @override
  void dispose() {
    _isDisposed = true;
    super.dispose();
  }
}
