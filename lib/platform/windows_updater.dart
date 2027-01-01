import 'dart:async';
import 'dart:io';
import 'dart:ui' show AppExitResponse, AppExitType;

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';

import 'file_updater.dart';
import 'updater.dart';

/// Windows: loads the installer, checks it and starts it when the last window
/// has closed. That only works if the app has been installed with it, not for
/// the ZIP. The counterparts are `windows/runner/updates.cpp` and
/// `windows/installer/punktir.iss`.
class WindowsUpdater extends FileUpdater {
  WindowsUpdater({
    required super.current,
    super.key,
    super.feed,
    super.folder,
    Future<void> Function(String program, List<String> arguments)? run,
    Future<AppExitResponse> Function()? quit,
  }) : _run = run ?? _runDetached,
       _quit = quit ?? _quitApp;

  static const MethodChannel channel = MethodChannel('punktir/update');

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
  String get system => 'windows';

  @override
  String get ending => 'setup.exe';

  @override
  Future<void> start() async {
    if (!hasKey) return;
    channel.setMethodCallHandler((call) async {
      // Another window restarts the app.
      if (call.method == 'restart') await _close();
    });
    final owner = await _invoke<String>('installed');
    if (owner == null) return;
    _isForEveryone = owner == 'everyone';
    enable();
    await find();
  }

  static Future<T?> _invoke<T>(String method) async {
    try {
      return await channel.invokeMethod<T>(method);
    } on MissingPluginException {
      return null;
    }
  }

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
      final file = await take();
      if (file == null) return;
      await _run(file.path, [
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
