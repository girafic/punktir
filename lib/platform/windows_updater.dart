import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data' show BytesBuilder;
import 'dart:ui' show AppExitResponse, AppExitType;

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:path_provider/path_provider.dart';

import '../format/ed25519.dart';
import '../l10n/l10n.dart';
import 'update_check.dart' show isNewerVersion;
import 'update_feed.dart';
import 'updater.dart';

/// Windows: loads the installer, checks it and starts it when the last window
/// has closed. That only works if the app has been installed with it, not for
/// the ZIP.
///
/// Every window is a process of its own. A locked file says that one of them is
/// loading, the others wait and find it there. The counterparts are
/// `windows/runner/updates.cpp` and `windows/installer/punktir.iss`.
class WindowsUpdater extends Updater {
  WindowsUpdater({
    required this.current,
    String key = updateKey,
    Uri? feed,
    Future<Directory> Function()? folder,
    Future<void> Function(String program, List<String> arguments)? run,
    Future<AppExitResponse> Function()? quit,
  }) : _key = base64Decode(key),
       _feed = feed ?? updateFeed,
       _cache = folder ?? getApplicationCacheDirectory,
       _run = run ?? _runDetached,
       _quit = quit ?? _quitApp;

  static const MethodChannel channel = MethodChannel('punktir/update');

  /// Version of this app.
  final String current;
  final Uint8List _key;
  final Uri _feed;
  final Future<Directory> Function() _cache;
  final Future<void> Function(String program, List<String> arguments) _run;
  final Future<AppExitResponse> Function() _quit;

  static Future<void> _runDetached(String program, List<String> arguments) =>
      Process.start(program, arguments, mode: ProcessStartMode.detached);

  static Future<AppExitResponse> _quitApp() =>
      ServicesBinding.instance.exitApplication(AppExitType.cancelable);

  /// Windows then asks for an administrator, and that would be strange after
  /// the app has closed.
  bool _isForEveryone = false;

  @override
  bool get installsOnQuit => !_isForEveryone;

  @override
  Future<void> start() async {
    if (_key.isEmpty) return;
    channel.setMethodCallHandler((call) async {
      // Another window restarts the app.
      if (call.method == 'restart') await _close();
    });
    final owner = await _invoke<String>('installed');
    if (owner == null) return;
    _isForEveryone = owner == 'everyone';
    enable();
    try {
      final folder = await _folder;
      if (!folder.existsSync()) return;
      final file = await _alone(null, () => _stored(folder));
      if (file != null) _isHere(file);
    } on Exception catch (error) {
      debugPrint('Update: $error');
    }
  }

  static Future<T?> _invoke<T>(String method) async {
    try {
      return await channel.invokeMethod<T>(method);
    } on MissingPluginException {
      return null;
    }
  }

  // --- Loading ----------------------------------------------------------------

  /// The current attempt. `null` after canceling.
  Object? _attempt;
  HttpClient? _client;

  Future<Directory> get _folder async =>
      Directory('${(await _cache()).path}/updates');

  static File _listIn(Directory folder) => File('${folder.path}/appcast.xml');

  static File _setupIn(Directory folder, UpdateFile file) =>
      File('${folder.path}/punktir-${file.version}-setup.exe');

  void _isHere(UpdateFile file) =>
      show(UpdateState(UpdateStep.ready, version: file.version));

  @override
  Future<void> fetch(String version, {bool isQuiet = false}) async {
    if (!isAble ||
        state.step != UpdateStep.none && state.step != UpdateStep.failed) {
      return;
    }
    final attempt = _attempt = Object();
    show(UpdateState(UpdateStep.loading, version: version));
    try {
      final folder = await _folder;
      await folder.create(recursive: true);
      final file = await _alone(
        attempt,
        () async =>
            await _stored(folder, atLeast: version) ??
            await _load(folder, attempt),
      );
      if (identical(attempt, _attempt)) _isHere(file);
    } on Exception catch (error) {
      debugPrint('Update: $error');
      if (!identical(attempt, _attempt)) return;
      show(
        isQuiet
            ? UpdateState.none
            : UpdateState(
                UpdateStep.failed,
                version: version,
                problem: switch (error) {
                  FormatException(:final message) => message,
                  _ => tr('GitHub cannot be reached.'),
                },
              ),
      );
    }
  }

  /// Runs [action] as soon as no other window does. Without an [attempt], it
  /// does not wait for them.
  Future<T> _alone<T>(Object? attempt, Future<T> Function() action) async {
    final lock = await File(
      '${(await _folder).path}/lock',
    ).open(mode: FileMode.append);
    try {
      while (true) {
        try {
          await lock.lock();
          break;
        } on FileSystemException {
          if (attempt == null) rethrow;
          await Future<void>.delayed(const Duration(seconds: 1));
          if (!identical(attempt, _attempt)) rethrow;
        }
      }
      return await action();
    } finally {
      await lock.close();
    }
  }

  /// What has been loaded before. Deletes what nobody needs any more.
  Future<UpdateFile?> _stored(Directory folder, {String? atLeast}) async {
    final list = _listIn(folder);
    if (list.existsSync()) {
      try {
        final file = _read(await list.readAsBytes());
        if ((atLeast == null || !isNewerVersion(atLeast, file.version)) &&
            await _isGenuine(_setupIn(folder, file), file)) {
          return file;
        }
      } on FormatException {
        // Installed already, or damaged.
      }
    }
    for (final file in folder.listSync().whereType<File>()) {
      if (!file.path.endsWith('lock')) await file.delete();
    }
    return null;
  }

  UpdateFile _read(Uint8List list) {
    final UpdateFile? file;
    try {
      file = UpdateFile.read(list, key: _key, system: 'windows');
    } on FormatException catch (error) {
      debugPrint('Update: $error');
      throw FormatException(tr('The signature is not right.'));
    }
    if (file == null || !isNewerVersion(file.version, current)) {
      throw FormatException(tr('This release has nothing for your system.'));
    }
    return file;
  }

  Future<bool> _isGenuine(File setup, UpdateFile file) async =>
      setup.existsSync() &&
      await setup.length() == file.size &&
      await compute(_isSigned, (setup.path, _key, file.signature));

  static bool _isSigned((String, Uint8List, Uint8List) values) {
    final (path, key, signature) = values;
    return isSignedWith(key, File(path).readAsBytesSync(), signature);
  }

  static const Duration _patience = Duration(seconds: 30);

  Future<UpdateFile> _load(Directory folder, Object attempt) async {
    final client = _client = HttpClient()
      ..connectionTimeout = _patience
      ..userAgent = 'Punktir';
    // Someone may have canceled while it was waiting for another window.
    if (!identical(attempt, _attempt)) throw const HttpException('Canceled');
    try {
      Future<HttpClientResponse> get(Uri url) async {
        final request = await client.getUrl(url);
        final response = await request.close().timeout(_patience);
        if (response.statusCode != HttpStatus.ok) {
          throw response.statusCode == HttpStatus.notFound
              ? FormatException(tr('This release has nothing for your system.'))
              : HttpException('${response.statusCode}', uri: url);
        }
        return response;
      }

      final list = BytesBuilder(copy: false);
      await (await get(_feed)).timeout(_patience).forEach(list.add);
      final bytes = list.takeBytes();
      final file = _read(bytes);
      final part = File('${_setupIn(folder, file).path}.part');
      final sink = part.openWrite();
      var size = 0;
      try {
        final setup = await get(_feed.resolveUri(file.url));
        await for (final chunk in setup.timeout(_patience)) {
          sink.add(chunk);
          size += chunk.length;
          if (size > file.size) break;
          _tell(attempt, file, size);
        }
      } finally {
        await sink.close();
      }
      if (!await _isGenuine(part, file)) {
        await part.delete();
        throw FormatException(tr('The signature is not right.'));
      }
      await part.rename(_setupIn(folder, file).path);
      // Last, it says that everything is there.
      await _listIn(folder).writeAsBytes(bytes, flush: true);
      return file;
    } finally {
      client.close(force: true);
    }
  }

  /// In steps of a hundredth, that is as much as anyone sees.
  void _tell(Object attempt, UpdateFile file, int size) {
    if (!identical(attempt, _attempt)) return;
    show(
      UpdateState(
        UpdateStep.loading,
        version: file.version,
        progress: (size * 100 / file.size).floor() / 100,
      ),
    );
  }

  @override
  void cancel() {
    switch (state.step) {
      case UpdateStep.loading:
        _attempt = null;
        _client?.close(force: true);
        show(UpdateState.none);
      case UpdateStep.restarting:
        show(UpdateState(UpdateStep.ready, version: state.version));
      case UpdateStep.none || UpdateStep.ready || UpdateStep.failed:
    }
  }

  // --- Installing -------------------------------------------------------------

  Future<int> _countOthers() async => await _invoke<int>('others') ?? 0;

  /// The other windows go first, and only then this one asks about its own
  /// files. So there is always one left that knows about the update.
  @override
  Future<void> restart() async {
    if (state.step != UpdateStep.ready) return;
    show(UpdateState(UpdateStep.restarting, version: state.version));
    if (await _countOthers() > 0) {
      await _invoke<void>('closeOthers');
      while (await _countOthers() > 0) {
        await Future<void>.delayed(const Duration(milliseconds: 250));
        if (state.step != UpdateStep.restarting) return;
      }
    }
    await _close();
  }

  Future<void> _close() async {
    final before = state;
    // The tabs of this window come back too.
    show(UpdateState(UpdateStep.restarting, version: before.version));
    if (await _quit() == AppExitResponse.exit) return;
    show(
      before.step == UpdateStep.restarting
          ? UpdateState(UpdateStep.ready, version: before.version)
          : before,
    );
  }

  @override
  Future<void> leave() async {
    final isRestart = state.step == UpdateStep.restarting;
    if (!isRestart && (state.step != UpdateStep.ready || !installsOnQuit)) {
      return;
    }
    try {
      // The last one does it.
      if (await _countOthers() > 0) return;
      final folder = await _folder;
      // It may have been there for days.
      final file = await _alone(null, () => _stored(folder));
      if (file == null) return;
      await _run(_setupIn(folder, file).path, [
        // With a restart, its window shows that something is going on.
        if (isRestart) '/SILENT' else '/VERYSILENT',
        '/SUPPRESSMSGBOXES',
        '/NORESTART',
        '/NOCANCEL',
        if (_isForEveryone) '/ALLUSERS' else '/CURRENTUSER',
        // It waits for the app to end, and opens this one again.
        '/UPDATE=${Platform.resolvedExecutable}',
        if (isRestart) '/OPEN=yes',
      ]);
    } on Exception catch (error) {
      // The next start finds it again.
      debugPrint('Update: $error');
    }
  }
}
