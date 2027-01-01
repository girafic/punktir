import 'dart:async';

import 'package:flutter/services.dart';

import '../l10n/l10n.dart';
import 'file_updater.dart';
import 'updater.dart';

/// Android: loads the new version and hands it to the system, which asks
/// whether to install it. That ends the app, and nobody but the person in front
/// of it can open it again. The counterpart is `UpdateBridge.kt`.
///
/// The system only accepts it with the signature of the version that is there.
class AndroidUpdater extends FileUpdater {
  AndroidUpdater({
    required super.current,
    super.key,
    super.feed,
    super.folder,
  });

  static const MethodChannel channel = MethodChannel('punktir/update');

  @override
  bool get installsOnQuit => false;

  @override
  bool get comesBack => false;

  @override
  String get system => 'android';

  @override
  String get ending => 'android.apk';

  @override
  Future<void> start() async {
    // An app store brings its own updates.
    if (!hasKey || !(await _invoke<bool>('isAble') ?? false)) return;
    enable();
    await find();
  }

  static Future<T?> _invoke<T>(String method, [Object? arguments]) async {
    try {
      return await channel.invokeMethod<T>(method, arguments);
    } on MissingPluginException {
      return null;
    }
  }

  /// Whoever says no to the system can press the button again.
  @override
  Future<void> restart() async {
    if (state.step != UpdateStep.ready) return;
    final version = state.version;
    try {
      final file = await take();
      if (file != null) return await _invoke<void>('install', file.path);
      show(
        UpdateState(
          UpdateStep.failed,
          version: version,
          problem: tr('The signature is not right.'),
        ),
      );
    } on Exception catch (error) {
      show(
        UpdateState(
          UpdateStep.failed,
          version: version,
          problem: error is PlatformException ? error.message : '$error',
        ),
      );
    }
  }
}
