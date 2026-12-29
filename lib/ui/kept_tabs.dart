import 'dart:async';
import 'dart:io';
import 'dart:math' as math;

import 'package:flutter/foundation.dart';
import 'package:path_provider/path_provider.dart';

import 'tab_pack.dart';

/// A tab that another window has left behind, and the place it is in now. With
/// [wasOpening], the app ended the last time it was opened.
typedef RescuedTab = ({String key, TabPack pack, bool wasOpening});

/// Unsaved work, in case the app ends without asking.
///
/// Tablets do that while it is not on the screen. Every window has a folder of
/// its own there, called like the window. If someone closes one with unsaved
/// work, iPadOS does not let the app ask. The next window that opens takes over
/// what it has left behind.
///
/// On the desktop it is for crashes and power failures, see [KeptTabs.locked].
class KeptTabs {
  KeptTabs({
    this.window = 'main',
    this.known = const {},
    Future<Directory> Function()? folder,
  }) : _support = folder ?? getApplicationSupportDirectory,
       _isOwnProcess = _never;

  /// For the desktop, where windows do not keep their name. A locked file beside
  /// the folders says that the window is still there. However the app ends, the
  /// system releases it. Every tab has a folder of its own, so that a large file
  /// is only written again when it has changed.
  KeptTabs.locked({
    String? window,
    Future<Directory> Function()? folder,
    bool Function(String window)? isOwnProcess,
  }) : window = window ?? '$pid-${math.Random().nextInt(1 << 32)}',
       known = const {},
       _support = folder ?? getApplicationSupportDirectory,
       _isOwnProcess = isOwnProcess ?? _sharesProcess;

  static bool _never(String window) => false;

  /// On the Mac all windows are one process, and a lock does not keep that one
  /// out. Even asking for it would release it.
  static bool _sharesProcess(String window) =>
      Platform.isMacOS && window.split('-').first == '$pid';

  final bool Function(String window) _isOwnProcess;

  final String window;

  /// All windows that the system can bring back.
  final Set<String> known;

  final Future<Directory> Function() _support;
  Future<void> _work = Future.value();

  static const String _name = 'kept-tabs';
  static const String _unfinished = '.new';

  Future<Directory> get _all async =>
      Directory('${(await _support()).path}/$_name');

  /// Replaces what is there with [packs].
  Future<void> keep(List<TabPack> packs) =>
      _work = _work.then((_) => _write(packs));

  Future<void> _write(List<TabPack> packs) async {
    try {
      final all = await _all;
      // First the new ones, so that there is always something.
      final fresh = Directory('${all.path}/$window$_unfinished');
      if (fresh.existsSync()) await fresh.delete(recursive: true);
      if (packs.isNotEmpty) await fresh.create(recursive: true);
      for (final (index, pack) in packs.indexed) {
        await pack.writeTo(Directory('${fresh.path}/$index'));
      }
      for (final folder in _foldersIn(all)) {
        if (_ownerOf(folder) == window) await folder.delete(recursive: true);
      }
      if (packs.isNotEmpty) {
        await fresh.rename('${all.path}/$window');
      } else if (all.existsSync() && all.listSync().isEmpty) {
        await all.delete();
      }
    } on FileSystemException catch (error) {
      debugPrint('Kept tabs: $error');
    }
  }

  /// What was there last time. It stays until the next [keep].
  Future<List<TabPack>> read() async {
    try {
      final all = await _all;
      for (final folder in _foldersIn(all)) {
        final owner = _ownerOf(folder);
        if (owner == window || known.contains(owner)) continue;
        try {
          await folder.rename('${all.path}/$window.${_nameOf(folder)}');
        } on FileSystemException {
          // Another window was faster.
        }
      }
      return [
        for (final folder in _foldersIn(all))
          if (_ownerOf(folder) == window)
            for (final tab in _foldersIn(folder)) ?await TabPack.read(tab),
      ];
    } on FileSystemException catch (error) {
      debugPrint('Kept tabs: $error');
      return const [];
    }
  }

  // --- Desktop ----------------------------------------------------------------

  static const String _mark = 'opening';

  RandomAccessFile? _lock;

  Future<void> _queue(Future<void> Function() step) =>
      _work = _work.then((_) async {
        try {
          await step();
        } on FileSystemException catch (error) {
          debugPrint('Kept tabs: $error');
        }
      });

  File _lockOf(Directory all, String window) =>
      File('${all.path}/$window.lock');

  /// `null` if someone else has it.
  static Future<RandomAccessFile?> _take(File file) async {
    final handle = await file.open(mode: FileMode.append);
    try {
      return await handle.lock();
    } on FileSystemException {
      await handle.close();
      return null;
    }
  }

  Future<Directory> _enter() async {
    final all = await _all;
    if (_lock == null) {
      await all.create(recursive: true);
      _lock = await _take(_lockOf(all, window));
    }
    return all;
  }

  /// Puts [pack] in the place [key].
  Future<void> put(String key, TabPack pack) => _queue(() async {
    final all = await _enter();
    final folder = Directory('${all.path}/$window.$key');
    final fresh = Directory('${folder.path}$_unfinished');
    if (fresh.existsSync()) await fresh.delete(recursive: true);
    await pack.writeTo(Directory('${fresh.path}/0'));
    // There is always something, even if the app ends right here.
    final old = Directory('${folder.path}.old');
    if (old.existsSync()) await old.delete(recursive: true);
    if (folder.existsSync()) await folder.rename(old.path);
    await fresh.rename(folder.path);
    if (old.existsSync()) await old.delete(recursive: true);
  });

  /// Empties the place [key].
  Future<void> drop(String key) => _queue(() async {
    final folder = Directory('${(await _all).path}/$window.$key');
    if (folder.existsSync()) await folder.delete(recursive: true);
  });

  /// The tab from [key] is open.
  Future<void> opened(String key) => _queue(() async {
    final mark = File('${(await _all).path}/$window.$key/$_mark');
    if (mark.existsSync()) await mark.delete();
  });

  /// The window closes, and nothing of it should come back but what is in the
  /// places [except].
  Future<void> clear({Set<String> except = const {}}) => _queue(() async {
    final all = await _all;
    if (!all.existsSync()) return;
    final stay = {for (final key in except) '$window.$key'};
    for (final folder in all.listSync().whereType<Directory>()) {
      if (_ownerOf(folder) == window && !stay.contains(_nameOf(folder))) {
        await folder.delete(recursive: true);
      }
    }
    if (_lock case final lock?) {
      _lock = null;
      await lock.close();
      await _lockOf(all, window).delete();
    }
    if (all.listSync().isEmpty) await all.delete();
  });

  /// Takes over what windows have left behind that are not there any more. It
  /// stays until [drop], in case the app ends once more.
  Future<List<RescuedTab>> rescue() async {
    final result = <RescuedTab>[];
    await _queue(() async {
      final all = await _all;
      if (!all.existsSync()) return;
      final folders = all.listSync().whereType<Directory>().toList()
        ..sort((a, b) => a.path.compareTo(b.path));
      for (final owner in {for (final folder in folders) _ownerOf(folder)}) {
        if (owner == window || _isOwnProcess(owner)) continue;
        final file = _lockOf(all, owner);
        final lock = await _take(file);
        // It is still there.
        if (lock == null) continue;
        try {
          await _enter();
          for (final folder in folders) {
            if (_ownerOf(folder) != owner) continue;
            final tab = Directory('${folder.path}/0');
            final pack = folder.path.endsWith(_unfinished) || !tab.existsSync()
                ? null
                : await TabPack.read(tab);
            if (pack == null) {
              await folder.delete(recursive: true);
              continue;
            }
            final mark = File('${folder.path}/$_mark');
            final wasOpening = mark.existsSync();
            if (!wasOpening) await mark.create();
            final key = 'rescued-${result.length}';
            await folder.rename('${all.path}/$window.$key');
            result.add((key: key, pack: pack, wasOpening: wasOpening));
          }
        } finally {
          await lock.close();
          if (file.existsSync()) await file.delete();
        }
      }
    });
    return result;
  }

  static List<Directory> _foldersIn(Directory folder) => !folder.existsSync()
      ? const []
      : (folder
            .listSync()
            .whereType<Directory>()
            .where((folder) => !folder.path.endsWith(_unfinished))
            .toList()
          ..sort((a, b) => a.path.compareTo(b.path)));

  static String _nameOf(Directory folder) =>
      folder.path.split(RegExp(r'[/\\]')).last;

  /// What a window has taken over is behind a dot.
  static String _ownerOf(Directory folder) => _nameOf(folder).split('.').first;
}
