import 'dart:async';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:path_provider/path_provider.dart';

import 'tab_pack.dart';

/// Unsaved work, in case the system ends the app while it is not on the screen.
/// Tablets do that without asking.
///
/// Every window has a folder of its own, called like the window. If someone
/// closes one with unsaved work, iPadOS does not let the app ask. The next
/// window that opens takes over what it has left behind.
class KeptTabs {
  KeptTabs({
    this.window = 'main',
    this.known = const {},
    Future<Directory> Function()? folder,
  }) : _support = folder ?? getApplicationSupportDirectory;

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
