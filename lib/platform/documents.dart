import 'dart:async';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';

/// Files on tablets, from the app “Files” and from other apps. They stay where
/// they are, for example in a cloud storage, so saving writes there too.
///
/// The counterparts are `ios/Runner/DocumentBridge.swift` and
/// `DocumentBridge.kt` on Android. There a location is an address that ends in
/// the name of the file.
abstract final class Documents {
  static const MethodChannel channel = MethodChannel('punktir/documents');

  /// How iOS calls the files of Penpot, see `ios/Runner/Info.plist`.
  static const String penpotType = 'app.penpot.file';
  static const String zipType = 'public.zip-archive';

  static bool get isSupported =>
      !kIsWeb &&
      (defaultTargetPlatform == TargetPlatform.iOS ||
          defaultTargetPlatform == TargetPlatform.android);

  /// Whether the system can hand a file to other apps, and choose images from
  /// the photos. Android has everything in the dialogs for files.
  static bool get canShare =>
      isSupported && defaultTargetPlatform == TargetPlatform.iOS;

  /// Height of the strip in which the buttons of the window lie, 0 as long as
  /// the app fills the screen.
  static final ValueNotifier<double> buttonsAbove = ValueNotifier(0);

  /// Where a finger was last, dialogs of the system open beside it.
  static Offset? touched;

  static Map<String, double> get _place => {
    if (touched case final at?) ...{'x': at.dx, 'y': at.dy},
  };

  /// Calls [onFiles] with what other apps hand over, also with what the app was
  /// started for. What has been dropped comes with its place in the window.
  static Future<void> start(
    void Function(List<String> paths, Offset? at) onFiles,
  ) async {
    void receive(Object? paths, [Offset? at]) {
      if (paths is List && (paths.isNotEmpty || at != null)) {
        onFiles([for (final path in paths) '$path'], at);
      }
    }

    channel.setMethodCallHandler((call) async {
      switch (call.method) {
        case 'files':
          receive(call.arguments);
        case 'dropped':
          final {'paths': paths, 'x': x as num, 'y': y as num} =
              call.arguments as Map;
          receive(paths, Offset(x.toDouble(), y.toDouble()));
        case 'buttons':
          buttonsAbove.value = (call.arguments as num).toDouble();
      }
    });
    receive(await _invoke<List<Object?>>('ready'));
  }

  static void stop() => channel.setMethodCallHandler(null);

  /// Lets someone choose files of these [types], empty when canceled.
  static Future<List<String>> pick(
    List<String> types, {
    bool multiple = false,
  }) async => [
    for (final path
        in await _invoke<List<Object?>>('pick', {
              'types': types,
              'multiple': multiple,
            }) ??
            const [])
      '$path',
  ];

  /// Lets someone choose images from the photos or from files of these [types],
  /// empty when canceled. What Penpot does not know comes as JPEG.
  static Future<List<String>> pickImages(
    List<String> types, {
    required bool multiple,
    required String photos,
    required String files,
    required String cancel,
  }) async => [
    for (final path
        in await _invoke<List<Object?>>('images', {
              'types': types,
              'multiple': multiple,
              'photos': photos,
              'files': files,
              'cancel': cancel,
              ..._place,
            }) ??
            const [])
      '$path',
  ];

  /// Asks where to put a new file. Returns its location, `null` when canceled.
  static Future<String?> save(String name, Uint8List bytes) =>
      _invoke<String>('save', {'name': name, 'bytes': bytes});

  /// Offers a file to other apps, to the photos or to devices nearby. `false`
  /// when canceled.
  static Future<bool> share(String name, Uint8List bytes) async =>
      await _invoke<bool>('share', {'name': name, 'bytes': bytes, ..._place}) ??
      false;

  static Future<Uint8List> read(String path) async =>
      await _invoke<Uint8List>('read', path, path) ??
      await File(path).readAsBytes();

  static Future<void> write(String path, Uint8List bytes) =>
      _invoke<void>('write', {'path': path, 'bytes': bytes}, path);

  /// Whether the app still reaches the file after a restart. On Android the
  /// other app decides that. An attachment, for example, is only there for now.
  static Future<bool> lasts(String path) async =>
      defaultTargetPlatform != TargetPlatform.android ||
      (await _invoke<bool>('lasts', path) ?? true);

  /// Bookmark with which the app reaches the file after a restart too.
  static Future<Uint8List?> permitFor(String path) =>
      _invoke<Uint8List>('permit', path);

  /// Resolves a bookmark and returns where the file is now.
  static Future<String?> usePermit(Uint8List permit) =>
      _invoke<String>('usePermit', permit);

  /// Whether the dialogs of the system are dark, `null` follows the iPad.
  static void look({required bool? dark}) {
    if (isSupported) unawaited(_invoke<void>('look', dark));
  }

  /// Runs [action] to its end, even if the app has left the screen by then.
  static Future<void> finish(Future<void> Function() action) async {
    if (!isSupported) return action();
    await _invoke<void>('work', true);
    try {
      await action();
    } finally {
      await _invoke<void>('work', false);
    }
  }

  static Future<T?> _invoke<T>(
    String method, [
    Object? arguments,
    String path = '',
  ]) async {
    try {
      return await channel.invokeMethod<T>(method, arguments);
    } on MissingPluginException {
      // A launcher without a counterpart.
      return null;
    } on PlatformException catch (error) {
      final reason = OSError(error.message ?? '');
      throw error.code == 'gone'
          ? PathNotFoundException(path, reason)
          : FileSystemException(error.message ?? '', path, reason);
    }
  }
}
