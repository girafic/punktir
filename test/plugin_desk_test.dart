import 'dart:convert';
import 'dart:io';

import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:punktir/editor/editor_controller.dart';
import 'package:punktir/editor/shape_factory.dart';
import 'package:punktir/format/document_edit.dart';
import 'package:punktir/plugins/plugin_desk.dart';
import 'package:punktir/plugins/plugin_shelf.dart';
import 'package:punktir/plugins/plugin_manifest.dart';
import 'package:punktir/plugins/plugin_network.dart';
import 'package:punktir/plugins/plugin_session.dart';
import 'package:punktir/ui/controls.dart';
import 'package:punktir/ui/plugins.dart';
import 'package:punktir/ui/theme.dart';

import 'plugin_host.dart';

Finder _caps(String text) => find.text(text.toUpperCase());

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late EditorController editor;
  late Directory folder;
  late Map<String, Object> manifest;
  late List<String> notices;
  late List<PluginManifest> asked;
  var agrees = true;
  var canEdit = true;

  Future<WebAnswer> send(WebAsk ask) async {
    final body = switch (ask.uri.path) {
      '/lorem/manifest.json' => jsonEncode(manifest),
      '/broken/manifest.json' => '{"name": "Broken"}',
      '/plugin.js' => "penpot.ui.open('Lorem', '/index.html');",
      _ => null,
    };
    return (
      status: body == null ? 404 : 200,
      reason: '',
      uri: ask.uri,
      headers: const <String, String>{},
      body: utf8.encode(body ?? ''),
    );
  }

  PluginDesk desk() => PluginDesk(
    editor: editor,
    host: FakePluginHost(editor),
    onNotice: notices.add,
    mayUpdate: (plugin) async {
      asked.add(plugin);
      return agrees;
    },
    mayEdit: () => canEdit,
    send: send,
    shelf: PluginShelf(
      file: () async => File('${folder.path}/plugins.json'),
    ),
    prelude: () async => File('assets/plugins/penpot.js').readAsStringSync(),
  );

  setUp(() {
    editor = EditorController()..open(blankDocument('Test', newId));
    folder = Directory.systemTemp.createTempSync('plugins');
    notices = [];
    asked = [];
    agrees = canEdit = true;
    manifest = {
      'name': 'Lorem Ipsum',
      'description': 'Fills texts with dummy text.',
      'code': '/plugin.js',
      'icon': '/icon.png',
      'permissions': ['content:write', 'user:read'],
    };
  });

  tearDown(() {
    editor.dispose();
    folder.deleteSync(recursive: true);
  });

  group('Manifest', () {
    test('the address may end without a file', () {
      String? of(String text) => PluginManifest.addressOf(text)?.toString();
      expect(of('https://a.test/x'), 'https://a.test/x/manifest.json');
      expect(of(' https://a.test/ '), 'https://a.test/manifest.json');
      expect(of('https://a.test/y.json'), 'https://a.test/y.json');
      expect(of('a.test'), isNull);
      expect(of('file:///etc/passwd'), isNull);
    });

    test('whoever may write may read too', () async {
      final plugin = await desk().find('https://plugin.test/lorem');
      expect(plugin.permissions, {
        'content:write',
        'content:read',
        'user:read',
      });
      expect('${plugin.codeUrl}', 'https://plugin.test/plugin.js');
      expect(
        '${plugin.windowUrl('/index.html?a=1', theme: 'light')}',
        'https://plugin.test/index.html?theme=light&a=1',
      );
    });

    test('reports what is wrong', () async {
      Future<void> fails(String url, PluginProblem problem) =>
          expectLater(desk().find(url), throwsA(problem));
      await fails('nowhere', PluginProblem.url);
      await fails('https://plugin.test/gone', PluginProblem.url);
      await fails('https://plugin.test/broken', PluginProblem.invalid);
      manifest['permissions'] = ['manage:teams'];
      await fails('https://plugin.test/lorem', PluginProblem.global);
    });
  });

  group('List', () {
    test('stays across a restart', () async {
      final first = desk();
      first.install(await first.find('https://plugin.test/lorem'));
      await first.shelf.saved;
      final second = desk();
      await second.load();
      expect(second.installed.single.isSame(first.installed.single), isTrue);
      // Installed once more it is the same one, and not a second one.
      final again = await second.find('https://plugin.test/lorem');
      second.install(again);
      expect(again.id, first.installed.single.id);
      expect(second.installed, hasLength(1));
      second.remove(again);
      await second.shelf.saved;
      final third = desk();
      await third.load();
      expect(third.installed, isEmpty);
    });

    test('a changed plugin asks first', () async {
      final plugins = desk();
      plugins.install(await plugins.find('https://plugin.test/lorem'));
      manifest['permissions'] = ['content:write', 'comment:write'];
      agrees = false;
      await plugins.open(plugins.installed.single);
      expect(asked.single.may('comment:write'), isTrue);
      expect(plugins.installed.single.may('comment:write'), isFalse);
      expect(plugins.session, isNull);
      expect(notices, isEmpty);
    });

    test('without write permission it stays closed', () async {
      final plugins = desk();
      plugins.install(await plugins.find('https://plugin.test/lorem'));
      canEdit = false;
      await plugins.open(plugins.installed.single);
      expect(notices.single, contains('be an editor'));
      expect(plugins.session, isNull);
    });
  });

  group('Dialog', () {
    Future<void> show(WidgetTester tester, Widget child) async {
      tester.view
        ..physicalSize = const Size(1000, 800)
        ..devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      await tester.pumpWidget(
        PpTheme(
          colors: PpColors.dark,
          child: WidgetsApp(
            color: const Color(0xFF000000),
            debugShowCheckedModeBanner: false,
            pageRouteBuilder: <T>(settings, builder) => PageRouteBuilder<T>(
              settings: settings,
              pageBuilder: (context, _, _) => builder(context),
            ),
            home: child,
          ),
        ),
      );
    }

    testWidgets('installs after the consent', (tester) async {
      final plugins = desk();
      await show(
        tester,
        Center(
          child: SizedBox(
            width: 424,
            height: 380,
            child: PluginManager(desk: plugins),
          ),
        ),
      );
      expect(find.text('No plugins installed yet'), findsOneWidget);
      await tester.enterText(find.byType(EditableText), 'https://a.test/gone');
      await tester.tap(_caps('Install'));
      await tester.pumpAndSettle();
      expect(find.text(PluginProblem.url.message), findsOneWidget);

      await tester.enterText(
        find.byType(EditableText),
        'https://plugin.test/lorem',
      );
      await tester.pump();
      expect(find.text(PluginProblem.url.message), findsNothing);
      await tester.tap(_caps('Install'));
      await tester.pumpAndSettle();
      expect(
        find.text('Read and modify the content of the open file.'),
        findsOneWidget,
      );
      expect(find.text('Read the content of the open file.'), findsNothing);
      await tester.tap(_caps('Cancel'));
      await tester.pumpAndSettle();
      expect(plugins.installed, isEmpty);

      await tester.tap(_caps('Install'));
      await tester.pumpAndSettle();
      await tester.tap(_caps('Allow'));
      await tester.pumpAndSettle();
      expect(plugins.installed.single.name, 'Lorem Ipsum');
      expect(find.text('Fills texts with dummy text.'), findsOneWidget);
      expect(find.text('LI'), findsOneWidget);

      await tester.tap(
        find.byWidgetPredicate(
          (widget) =>
              widget is PpIconButton && widget.label == 'Remove plugin',
        ),
      );
      await tester.pumpAndSettle();
      await tester.tap(_caps('OK'));
      await tester.pumpAndSettle();
      expect(plugins.installed, isEmpty);
    });

    testWidgets('the window can be dragged and closed', (tester) async {
      final session = _WindowSession(editor);
      await show(tester, PluginWindowLayer(session: session));
      Rect frame() => tester.getRect(
        find
            .ancestor(of: find.text('Lorem'), matching: find.byType(Positioned))
            .last,
      );
      final start = tester.getCenter(find.text('Lorem'));
      expect(start.dx, greaterThan(1000 - 335 - 290));
      await tester.dragFrom(start, const Offset(-120, 60));
      await tester.pump();
      expect(
        tester.getCenter(find.text('Lorem')),
        within(distance: 1, from: start + const Offset(-120, 60)),
      );
      expect(frame().size, const Size(335, 590));
      await tester.dragFrom(
        frame().bottomRight - const Offset(5, 5),
        const Offset(60, 40),
      );
      await tester.pump();
      expect(frame().size, const Size(395, 630));
      expect(session.shownSize, const Size(395, 630));
      await tester.tap(
        find.byWidgetPredicate(
          (widget) => widget is PpIconButton && widget.label == 'Close',
        ),
      );
      await tester.pump();
      expect(find.text('Lorem'), findsNothing);
    });
  });
}

/// A plugin with an open window but without code behind it.
class _WindowSession extends PluginSession {
  _WindowSession(EditorController editor)
    : super(
        manifest: PluginManifest(
          id: 'a',
          url: Uri.parse('https://plugin.test/manifest.json'),
          version: 1,
          name: 'Lorem',
          host: Uri.parse('https://plugin.test/'),
          code: 'plugin.js',
          permissions: const {},
        ),
        editor: editor,
        host: FakePluginHost(editor),
        prelude: '',
        onClosed: () {},
      );

  @override
  PluginWindow? get window => isClosed
      ? null
      : _window ??= PluginWindow(
          title: 'Lorem',
          url: Uri.parse('https://plugin.test/'),
          size: PluginWindow.standard,
          isHidden: false,
        );
  PluginWindow? _window;
}
