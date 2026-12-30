import 'dart:async';

import 'package:flutter/services.dart';

import 'updater.dart';

/// macOS: Sparkle does the work, an app in a sandbox cannot replace itself. All
/// windows are one process there, so there is one for all of them. The
/// counterpart is `macos/Runner/AppUpdater.swift`.
class MacUpdater extends Updater {
  static const MethodChannel channel = MethodChannel('punktir/update');

  @override
  bool get installsOnQuit => true;

  @override
  Future<void> start() async {
    channel.setMethodCallHandler((call) async {
      if (call.method == 'state') _take(call.arguments);
    });
    _take(await _invoke('start'));
  }

  /// `null` if this copy cannot replace itself, for example because there is no
  /// key.
  void _take(Object? values) {
    if (values is! Map) return;
    enable();
    show(
      UpdateState(
        UpdateStep.values.asNameMap()[values['step']] ?? UpdateStep.none,
        version: values['version'] as String?,
        progress: (values['progress'] as num?)?.toDouble(),
        problem: values['problem'] as String?,
      ),
    );
  }

  @override
  Future<void> fetch(String version, {bool isQuiet = false}) =>
      _invoke('fetch', {'version': version, 'isQuiet': isQuiet});

  @override
  void cancel() => unawaited(_invoke('cancel'));

  @override
  Future<void> restart() => _invoke('restart');

  @override
  void forget() => unawaited(_invoke('forget'));

  static Future<Object?> _invoke(String method, [Object? arguments]) async {
    try {
      return await channel.invokeMethod<Object?>(method, arguments);
    } on MissingPluginException {
      return null;
    }
  }
}
