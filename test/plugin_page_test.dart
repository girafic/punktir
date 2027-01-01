import 'dart:async';
import 'dart:convert';
import 'dart:ui' as ui;

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:punktir/editor/editor_controller.dart';
import 'package:punktir/platform/documents.dart';
import 'package:punktir/plugins/plugin_manifest.dart';
import 'package:punktir/plugins/plugin_session.dart';
import 'package:punktir/ui/above_keyboard.dart';
import 'package:punktir/ui/plugin_web_view.dart';
import 'package:punktir/ui/plugins.dart';
import 'package:punktir/ui/theme.dart';

import 'plugin_host.dart';

const TestVariant<TargetPlatform> _onTablets = TargetPlatformVariant({
  TargetPlatform.iOS,
  TargetPlatform.android,
});

/// The page of a plugin on tablets, where the system fits it into the app. What
/// is behind it is in `ios/Runner/PluginPage.swift` and `PluginPages.kt`.
void main() {
  late _Session session;
  late List<MethodCall> views;
  late List<MethodCall> files;
  late List<MethodCall> heard;

  Future<void> open(
    WidgetTester tester, {
    Set<String> permissions = const {},
  }) async {
    final messenger = tester.binding.defaultBinaryMessenger;
    views = [];
    files = [];
    heard = [];
    messenger
      ..setMockMethodCallHandler(SystemChannels.platform_views, (call) async {
        views.add(call);
        if (call.method == 'create' &&
            defaultTargetPlatform == TargetPlatform.android) {
          return 1;
        }
        return call.method == 'resize'
            ? {'width': 300.0, 'height': 300.0}
            : null;
      })
      ..setMockMethodCallHandler(Documents.channel, (call) async {
        files.add(call);
        return null;
      });
    tester.view
      ..physicalSize = const Size(1200, 800)
      ..devicePixelRatio = 1;
    final editor = EditorController();
    session = _Session(editor, permissions);
    addTearDown(() {
      session.dispose();
      editor.dispose();
      messenger
        ..setMockMethodCallHandler(SystemChannels.platform_views, null)
        ..setMockMethodCallHandler(Documents.channel, null);
      tester.view.reset();
    });
    await tester.pumpWidget(
      MediaQuery.fromView(
        view: tester.view,
        child: Directionality(
          textDirection: ui.TextDirection.ltr,
          child: PpTheme(
            colors: PpColors.dark,
            child: AboveKeyboard(
              child: Overlay(
                initialEntries: [
                  OverlayEntry(
                    builder: (_) => PluginWindowLayer(session: session),
                  ),
                ],
              ),
            ),
          ),
        ),
      ),
    );
    // The shell around the page comes from the assets.
    for (var i = 0; i < 50 && views.isEmpty; i++) {
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 20)),
      );
      await tester.pump();
    }
    await tester.pump();
  }

  int page() =>
      (views.firstWhere((call) => call.method == 'create').arguments
              as Map)['id']
          as int;

  MethodChannel channel() => MethodChannel('punktir/plugin_page/${page()}');

  /// What the system reports about the page.
  Future<void> tell(
    WidgetTester tester,
    String method, [
    Object? values,
  ]) async {
    await tester.binding.defaultBinaryMessenger.handlePlatformMessage(
      channel().name,
      const StandardMethodCodec().encodeMethodCall(MethodCall(method, values)),
      null,
    );
    await tester.pump();
  }

  void listen(WidgetTester tester) {
    final messenger = tester.binding.defaultBinaryMessenger;
    final name = channel();
    messenger.setMockMethodCallHandler(name, (call) async {
      heard.add(call);
      return null;
    });
    addTearDown(() => messenger.setMockMethodCallHandler(name, null));
  }

  testWidgets('the system fits it in', (tester) async {
    await open(tester);
    final call = views.firstWhere((call) => call.method == 'create');
    expect((call.arguments as Map)['viewType'], 'punktir/plugin_page');
    listen(tester);

    // What comes before the page is there waits for it.
    session.toPage('early');
    await tester.pump();
    expect(heard, isEmpty);
    await tell(tester, 'message', '{"t": "load"}');
    session.toPage({r'$n': 'NaN'});
    await tester.pump();
    expect(
      [for (final call in heard) (call.method, call.arguments)],
      [('receive', '"early"'), ('receive', r'{"$n":"NaN"}')],
    );
    await tell(tester, 'message', '{"t": "message", "v": "Hello"}');
    expect(session.fromPage, ['Hello']);
  }, variant: _onTablets);

  testWidgets('a tap beside it takes the keyboard back', (tester) async {
    await open(tester);
    listen(tester);
    final window = tester.getRect(find.text('Lorem'));
    await tester.tapAt(window.topLeft + const Offset(40, 200));
    await tester.pump();
    expect(heard, isEmpty);
    await tester.tapAt(const Offset(20, 700));
    await tester.pump();
    expect([for (final call in heard) call.method], ['keyboard']);
  }, variant: _onTablets);

  testWidgets('on the desktop there is nothing to take back', (tester) async {
    await open(tester);
    // Without an error, although nobody listens for taps.
    session.close();
    await tester.pump();
    expect(find.text('Lorem'), findsNothing);
  }, variant: TargetPlatformVariant.only(TargetPlatform.linux));

  testWidgets('it stays above the keyboard', (tester) async {
    await open(tester);
    Rect title() => tester.getRect(find.text('Lorem'));
    await tester.drag(find.text('Lorem'), const Offset(-200, 400));
    await tester.pump();
    final low = title();
    expect(low.top, greaterThan(400));
    tester.view.viewInsets = const FakeViewPadding(bottom: 350);
    await tester.pump();
    await tester.pump(const Duration(seconds: 1));
    final up = title();
    expect(up.left, low.left);
    expect(up.top, lessThan(low.top));
    final page = tester.getRect(find.byType(PluginWebView));
    expect(page.bottom, inInclusiveRange(430, 450));
    tester.view.viewInsets = FakeViewPadding.zero;
    await tester.pump();
    await tester.pump(const Duration(seconds: 1));
    expect(title(), low);
  }, variant: _onTablets);

  testWidgets('a download asks where to go', (tester) async {
    final bytes = utf8.encode('Grüße');
    await open(tester, permissions: {'allow:downloads'});
    if (defaultTargetPlatform == TargetPlatform.android) {
      // The page reads what it has made itself.
      await tell(
        tester,
        'message',
        jsonEncode({
          't': 'download',
          'name': 'a/b.txt',
          'v': base64Encode(bytes),
        }),
      );
      expect(files.single.method, 'save');
    } else {
      await tell(tester, 'download', {'name': 'a/b.txt', 'bytes': bytes});
      expect(files.single.method, 'share');
    }
    final Map<Object?, Object?> file = files.single.arguments as Map;
    expect(file['name'], 'a-b.txt');
    expect(file['bytes'], bytes);
  }, variant: _onTablets);

  testWidgets('without the permission there is none', (tester) async {
    await open(tester);
    await tell(tester, 'download', {'name': 'a.txt', 'bytes': Uint8List(1)});
    await tell(
      tester,
      'message',
      '{"t": "download", "name": "a", "v": "AA=="}',
    );
    expect(files, isEmpty);
  }, variant: _onTablets);

  testWidgets('the app uses the clipboard for the page', (tester) async {
    String? text;
    final messenger = tester.binding.defaultBinaryMessenger
      ..setMockMethodCallHandler(SystemChannels.platform, (call) async {
        if (call.method == 'Clipboard.setData') {
          text = (call.arguments as Map)['text'] as String;
        }
        return call.method == 'Clipboard.getData' ? {'text': text} : null;
      });
    addTearDown(
      () => messenger.setMockMethodCallHandler(SystemChannels.platform, null),
    );
    await open(tester, permissions: {'clipboard:read', 'clipboard:write'});
    listen(tester);
    await tell(tester, 'message', '{"t": "copy", "v": "Hello"}');
    expect(text, 'Hello');
    await tell(tester, 'message', '{"t": "paste"}');
    expect(heard.single.method, 'pasted');
    expect(heard.single.arguments, '"Hello"');
  }, variant: TargetPlatformVariant.only(TargetPlatform.android));

  testWidgets('without the permission it stays as it is', (tester) async {
    await open(tester);
    listen(tester);
    await tell(tester, 'message', '{"t": "copy", "v": "Hello"}');
    await tell(tester, 'message', '{"t": "paste"}');
    expect(heard.single.arguments, '""');
  }, variant: TargetPlatformVariant.only(TargetPlatform.android));

  testWidgets('the plugin ends with its page', (tester) async {
    await open(tester);
    await tell(tester, 'gone');
    expect(session.isClosed, isTrue);
    expect(session.failure, 'The system has ended its page.');
    await tester.pump();
    expect(find.text('Lorem'), findsNothing);
  }, variant: _onTablets);

  testWidgets('Android may have nothing to show pages with', (tester) async {
    await open(tester);
    await tell(tester, 'missing');
    expect(find.textContaining('Android System WebView'), findsOneWidget);
  }, variant: TargetPlatformVariant.only(TargetPlatform.android));
}

/// A plugin with an open window but without code behind it.
class _Session extends PluginSession {
  _Session(EditorController editor, Set<String> permissions)
    : super(
        manifest: PluginManifest(
          id: 'a',
          url: Uri.parse('https://plugin.test/manifest.json'),
          version: 2,
          name: 'Lorem',
          host: Uri.parse('https://plugin.test/'),
          code: 'plugin.js',
          permissions: permissions,
        ),
        editor: editor,
        host: FakePluginHost(editor),
        prelude: '',
        onClosed: () {},
      );

  final List<Object?> fromPage = [];

  @override
  void receive(Object? message) => fromPage.add(message);

  final StreamController<Object?> _out = StreamController.broadcast(sync: true);

  @override
  Stream<Object?> get messages => _out.stream;

  void toPage(Object? message) => _out.add(message);

  static final PluginWindow _lorem = PluginWindow(
    title: 'Lorem',
    url: Uri.parse('https://plugin.test/'),
    size: const Size(300, 380),
    isHidden: false,
  );

  @override
  PluginWindow? get window => isClosed ? null : _lorem;
}
