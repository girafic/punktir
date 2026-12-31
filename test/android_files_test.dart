import 'dart:async';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:punktir/editor/editor_controller.dart';
import 'package:punktir/main.dart';
import 'package:punktir/platform/documents.dart';
import 'package:punktir/platform/recent_files.dart';
import 'package:punktir/platform/settings.dart';
import 'package:punktir/ui/viewport.dart';

/// Files that other apps on Android open with this one. The locations look like
/// those from `DocumentBridge.kt`.
const String _device =
    'content://com.android.externalstorage.documents/document/'
    'primary%3ADownload%2FHome.penpot#/Download/Home.penpot';
const String _download =
    'content://media/external/downloads/33#/Home.penpot.zip';
const String _mail = 'content://com.example.mail/attachment/0.1#/0.1';
const String _other = 'content://media/external/downloads/34#/Photos.zip';

void main() {
  final demo = File('assets/demo.penpot').readAsBytesSync();
  late Map<String, Uint8List> files;
  late List<MethodCall> calls;
  late Directory folder;
  late RecentFiles recent;
  late AppSettings settings;
  late EditorController controller;

  setUp(() {
    folder = Directory.systemTemp.createTempSync('pp-android-');
    files = {
      _device: demo,
      _download: demo,
      _mail: demo,
      _other: Uint8List.fromList([80, 75, 5, 6, ...Uint8List(18)]),
    };
    calls = [];
    recent = RecentFiles(file: () async => File('${folder.path}/recent.json'));
    settings = AppSettings();
    controller = EditorController();
  });
  tearDown(() {
    recent.dispose();
    settings.dispose();
    controller.dispose();
    folder.deleteSync(recursive: true);
  });

  /// Starts the app because someone has opened [early] elsewhere.
  Future<void> start(WidgetTester tester, [List<String> early = const []]) {
    tester.view
      ..physicalSize = const Size(1280, 800)
      ..devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    final messenger = tester.binding.defaultBinaryMessenger
      ..setMockMethodCallHandler(Documents.channel, (call) async {
        calls.add(call);
        switch (call.method) {
          case 'ready':
            return early;
          case 'read':
            return files[call.arguments] ??
                (throw PlatformException(code: 'gone', message: 'Gone'));
          case 'lasts':
            return call.arguments != _mail;
          case 'write':
            // As it is with an attachment.
            throw PlatformException(code: 'failed', message: 'Read only');
          case 'save':
            return null;
          case 'pick':
            return const <String>[];
        }
        throw MissingPluginException();
      });
    addTearDown(
      () => messenger.setMockMethodCallHandler(Documents.channel, null),
    );
    return tester.pumpWidget(
      EditorApp(controller: controller, recent: recent, settings: settings),
    );
  }

  Future<void> until(WidgetTester tester, bool Function() isDone) async {
    for (var i = 0; i < 200 && !isDone(); i++) {
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 20)),
      );
      await tester.pump(const Duration(milliseconds: 20));
    }
    expect(isDone(), isTrue);
    await tester.pumpAndSettle();
  }

  Future<void> open(WidgetTester tester, List<String> locations) =>
      tester.binding.defaultBinaryMessenger.handlePlatformMessage(
        Documents.channel.name,
        Documents.channel.codec.encodeMethodCall(
          MethodCall('files', locations),
        ),
        (_) {},
      );

  bool isOpen() =>
      controller.document != null &&
      find.byType(EditorViewport).evaluate().isNotEmpty;

  final onAndroid = TargetPlatformVariant.only(TargetPlatform.android);

  for (final (name, location) in [
    ('a file on the device', _device),
    ('a download that Android calls a ZIP', _download),
    ('an attachment without a name', _mail),
  ]) {
    testWidgets('$name starts the app', (tester) async {
      await start(tester, [location]);
      await until(tester, isOpen);
      expect(controller.document!.name, 'Demo');
      final read = calls.where((call) => call.method == 'read');
      expect(read.single.arguments, location);
      // What is gone after a restart does not get into the list.
      expect(recent.paths, [if (location != _mail) location]);
    }, variant: onAndroid);
  }

  testWidgets('a running app opens it too, and only once', (tester) async {
    await start(tester);
    await until(tester, () => calls.any((call) => call.method == 'ready'));
    expect(controller.document, isNull);
    await open(tester, [_device]);
    await until(tester, isOpen);
    await open(tester, [_device]);
    await tester.pumpAndSettle();
    expect(calls.where((call) => call.method == 'read'), hasLength(1));
  }, variant: onAndroid);

  testWidgets('another ZIP says what is wrong with it', (tester) async {
    await start(tester, [_other]);
    final text = find.textContaining('Not a .penpot');
    await until(tester, () => text.evaluate().isNotEmpty);
    expect(controller.document, isNull);
    expect(recent.paths, isEmpty);
  }, variant: onAndroid);

  testWidgets('an attachment gets a place when it is saved', (tester) async {
    await start(tester, [_mail]);
    await until(tester, isOpen);
    controller
      ..select([controller.page!.root.children.first])
      ..deleteSelection();
    await tester.pumpAndSettle();
    await tester.sendKeyDownEvent(LogicalKeyboardKey.controlLeft);
    await tester.sendKeyEvent(LogicalKeyboardKey.keyS);
    await tester.sendKeyUpEvent(LogicalKeyboardKey.controlLeft);
    await until(tester, () => calls.any((call) => call.method == 'save'));
    final save = calls.singleWhere((call) => call.method == 'save');
    expect((save.arguments as Map)['name'], 'Demo.penpot');
    expect(controller.isDirty, isTrue);
    await tester.pump(const Duration(seconds: 10));
  }, variant: onAndroid);
}
