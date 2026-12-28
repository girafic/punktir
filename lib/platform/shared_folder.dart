import 'dart:async';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:path_provider/path_provider.dart';

import 'desktop_window.dart';

/// Settings, login, plugins and recent files are in one folder for all windows,
/// but every window keeps them in its own memory. This tells when another
/// window has written one of them.
///
/// The iPad does not watch folders. There, the windows tell each other through
/// [DesktopWindow.wrote].
class SharedFolder {
  SharedFolder({Future<Directory> Function()? folder})
    : _folder = folder ?? getApplicationSupportDirectory;

  final Future<Directory> Function() _folder;
  final Map<String, Future<void> Function()> _readers = {};
  final Map<String, Timer> _timers = {};
  StreamSubscription<FileSystemEvent>? _events;
  bool _isDisposed = false;

  /// Writing takes several steps, and none of them alone is worth reading.
  static const Duration _rest = Duration(milliseconds: 200);

  static bool get isSupported => DesktopWindow.hasMany;

  /// Calls [read] when the file [name] has changed. The own window can be the
  /// reason too.
  void follow(String name, Future<void> Function() read) =>
      _readers[name] = read;

  Future<void> start() async {
    if (!DesktopWindow.isSupported) {
      DesktopWindow.onWrote = _onChange;
      return;
    }
    try {
      final folder = await _folder();
      await folder.create(recursive: true);
      if (_isDisposed) return;
      _events = folder.watch().listen(
        _onEvent,
        onError: (Object error) => debugPrint('Shared folder: $error'),
      );
    } on Object catch (error) {
      // Then the windows only agree after a restart.
      debugPrint('Shared folder: $error');
    }
  }

  void _onEvent(FileSystemEvent event) =>
      _onChange(event.path.split(RegExp(r'[/\\]')).last);

  void _onChange(String name) {
    final read = _readers[name];
    if (read == null) return;
    _timers[name]?.cancel();
    _timers[name] = Timer(_rest, () => unawaited(read()));
  }

  void dispose() {
    _isDisposed = true;
    if (DesktopWindow.onWrote == _onChange) DesktopWindow.onWrote = null;
    for (final timer in _timers.values) {
      timer.cancel();
    }
    unawaited(_events?.cancel());
  }
}
