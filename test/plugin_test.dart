import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:punktir/editor/editor_controller.dart';
import 'package:punktir/editor/fonts.dart';
import 'package:punktir/editor/shape_factory.dart';
import 'package:punktir/format/document_edit.dart';
import 'package:punktir/format/json_utils.dart';
import 'package:punktir/model/document.dart';
import 'package:punktir/plugins/plugin_manifest.dart';
import 'package:punktir/plugins/plugin_network.dart';
import 'package:punktir/plugins/plugin_session.dart';

import 'plugin_host.dart';

const _everything = {
  'content:read',
  'content:write',
  'library:read',
  'library:write',
  'comment:read',
  'comment:write',
  'user:read',
  'allow:downloads',
  'allow:localstorage',
};

PluginManifest _manifest({int version = 1, Set<String>? permissions}) =>
    PluginManifest(
      id: 'aaaaaaaa-0000-4000-8000-000000000001',
      url: Uri.parse('https://plugin.test/manifest.json'),
      version: version,
      name: 'Check',
      host: Uri.parse('https://plugin.test/'),
      code: 'plugin.js',
      permissions: permissions ?? _everything,
    );

/// What the editor does differently from Penpot on purpose.
const _different = {
  // Here, a deleted layer is no longer selected for plugins either.
  'selection-accepts-a-removed-shape-currently-unvalidated',
  // Text in an SVG becomes a text and not a piece of SVG.
  'an-svg-import-contains-svg-raw-descendants',
};

/// Whether the native part is in this program. It is missing with `flutter
/// test`.
final bool _hasEngine = () {
  try {
    final session = _session(EditorController()..open(_blank()));
    final works = session.start('') == null;
    session.dispose();
    return works;
  } on Object {
    return false;
  }
}();

PenpotDocument _blank() => blankDocument('Test', newId);

PluginSession _session(
  EditorController editor, {
  PluginManifest? manifest,
  WebSend? send,
}) => PluginSession(
  manifest: manifest ?? _manifest(),
  editor: editor,
  host: FakePluginHost(editor),
  prelude: File('assets/plugins/penpot.js').readAsStringSync(),
  onClosed: () {},
  send: send ?? (_) => throw const SocketException('No network'),
);

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  group('Runtime', () {
    late EditorController editor;
    late PluginSession session;

    void start(String code, {PluginManifest? manifest, WebSend? send}) {
      session = _session(editor, manifest: manifest, send: send);
      expect(session.start(code), isNull, reason: '${session.log}');
    }

    List<String> said([String level = 'log']) => [
      for (final line in session.log)
        if (line.level == level) line.text,
    ];

    setUp(() => editor = EditorController()..open(_blank()));
    tearDown(() {
      session.dispose();
      editor.dispose();
    });

    test('creates layers, one run is one step', () {
      start('''
        const rect = penpot.createRectangle();
        rect.name = 'Box';
        rect.x = 40;
        rect.resize(120, 60);
        rect.fills = [{ fillColor: '#FF0000' }];
        rect.fills[0].fillOpacity = 0.5;
        console.log(rect.type, rect.x, rect.width, rect.fills[0].fillColor, rect.fills[0].fillOpacity);
      ''');
      expect(said(), ['rectangle 40 120 #ff0000 0.5']);
      final shape = editor.page!.root.children.map((id) => editor.page![id]!);
      expect(shape.single.name, 'Box');
      expect(editor.historyDepth, 1);
      editor.undo();
      expect(editor.page!.root.children, isEmpty);
    });

    test('nothing works without a permission', () {
      start('''
        try { penpot.createRectangle(); } catch (e) { console.log(e.message); }
        try { penpot.library; } catch (e) { console.log(e.message); }
        penpot.root.name = 'New';
        ''', manifest: _manifest(permissions: {'content:read'}));
      expect(said(), [
        'Permission content:write is not granted',
        'Permission library:read is not granted',
      ]);
      expect(
        said('error').single,
        contains("Plugin doesn't have 'content:write' permission"),
      );
      expect(editor.page!.root.children, isEmpty);
    });

    test('only version 2 throws invalid values', () {
      const code = '''
        const rect = penpot.createRectangle();
        try { rect.opacity = 7; console.log('continue'); } catch (e) { console.log(e.message); }
      ''';
      start(code);
      expect(said(), ['continue']);
      expect(
        said('error').single,
        contains('Value not valid: 7. Code: :opacity'),
      );
      session.dispose();
      start(code, manifest: _manifest(version: 2));
      expect(said().single, contains('Value not valid: 7. Code: :opacity'));
    });

    test('timers, promises and events', () async {
      start('''
        penpot.on('selectionchange', (ids) => console.log('selected', ids.length));
        const rect = penpot.createRectangle();
        penpot.on('shapechange', (shape) => console.log('changed', shape.name), { shapeId: rect.id });
        penpot.selection = [rect];
        let count = 0;
        const timer = setInterval(() => { if (++count === 3) { clearInterval(timer); console.log('done'); } }, 5);
        penpot.waitForLayoutUpdate().then(() => console.log('quiet'));
        setTimeout(() => { rect.name = 'New'; }, 30);
      ''');
      await Future<void>.delayed(const Duration(milliseconds: 150));
      expect(
        said(),
        containsAll(['quiet', 'selected 1', 'done', 'changed New']),
      );
      expect(said('error'), isEmpty);
    });

    test('an endless loop does not stop the app', () {
      session = _session(editor);
      final error = session.start('for (;;) {}');
      expect(error, contains('interrupted'));
      expect(session.isClosed, isTrue);
    }, timeout: const Timeout(Duration(minutes: 1)));

    test('messages to the window and back', () {
      start('''
        penpot.ui.open('Window', '?page=1', { width: 300, height: 400 });
        penpot.ui.onMessage((m) => console.log(m.text, m.bytes.length, m.when instanceof Date));
        penpot.ui.sendMessage({ number: 1, list: [undefined, new Set([1])] });
      ''');
      expect(
        '${session.window!.url}',
        'https://plugin.test/?theme=dark&page=1',
      );
      session.receive({
        r'$o': {
          'text': 'Hello',
          'bytes': {r'$b': 'AQID', 't': 'Uint8Array'},
          'when': {r'$d': 0},
        },
      });
      expect(said(), ['Hello 3 true']);
    });

    test('layers arrive in the window as copies', () async {
      start('''
        penpot.on('selectionchange', () => penpot.ui.sendMessage({ shapes: penpot.selection }));
        const board = penpot.createBoard();
        board.name = 'Card';
        board.fills = [{ fillColor: '#112233' }];
        const keys = Object.keys(board);
        console.log(keys.includes('fills'), keys.includes('children'), keys.includes('clone'), JSON.parse(JSON.stringify(board)).name);
        setTimeout(() => { penpot.selection = [board, board]; }, 0);
      ''');
      final sent = <Object?>[];
      session.messages.listen(sent.add);
      await Future<void>.delayed(const Duration(milliseconds: 60));
      expect(said(), ['true false false Card']);
      final shapes = asJson(asJson(sent.single)![r'$o'])!['shapes'];
      final board = asJson(asJsonList(asJson(shapes)![r'$a']).first[r'$o'])!;
      expect(board['name'], 'Card');
      final fill = asJsonList(asJson(board['fills'])![r'$a']).single;
      expect(asJson(fill[r'$o'])!['fillColor'], '#112233');
      expect(board.keys, isNot(contains('parent')));
    });

    test('what a foreign server does not release stays hidden', () async {
      final asked = <String>[];
      Future<WebAnswer> send(WebAsk ask) async {
        asked.add('${ask.method} ${ask.uri.host}');
        final isOpen = ask.uri.host == 'open.test';
        return (
          status: 200,
          reason: 'OK',
          uri: ask.uri,
          headers: {if (isOpen) 'access-control-allow-origin': '*'},
          body: utf8.encode('{"a":1}'),
        );
      }

      start('''
        const load = (url, options) => fetch(url, options).then((r) => r.json()).then((v) => console.log(url, v.a), (e) => console.log(url, 'no'));
        load('data.json');
        load('https://open.test/x');
        load('https://closed.test/x');
        load('https://closed.test/x', { method: 'DELETE' });
      ''', send: send);
      await Future<void>.delayed(const Duration(milliseconds: 50));
      expect(said()..sort(), [
        'data.json 1',
        'https://closed.test/x no',
        'https://closed.test/x no',
        'https://open.test/x 1',
      ]);
      expect(asked, isNot(contains('DELETE closed.test')));
    });

    test('values stay in the file', () {
      start('''
        const rect = penpot.createRectangle();
        rect.setPluginData('a', '1');
        penpot.currentFile.setSharedPluginData('space', 'b', '2');
        console.log(rect.getPluginData('a'), penpot.currentFile.getSharedPluginData('space', 'b'));
      ''');
      expect(said(), ['1 2']);
      final page = editor.page!;
      expect(page[page.root.children.single]!.json['pluginData'], {
        'plugin/${_manifest().id}': {'a': '1'},
      });
      expect(editor.document!.jsonOf('files/${page.fileId}/plugin-data.json'), {
        'shared/space': {'b': '2'},
      });
    });
  }, skip: !_hasEngine);

  test(
    "Penpot's own check",
    () async {
      final editor = EditorController()
        ..fonts = FontCatalog.parse(
          File('assets/gfonts.txt').readAsStringSync(),
        )
        ..open(_blank());
      final session = _session(editor);
      final setup = '''
      globalThis.__PLUGIN_SUITE_MOCKED__ = true;
      globalThis.penpotMgmt = {
        workspace: { status: 'ready', fileId: penpot.currentFile.id, teamId: 'team' },
        openFile: async () => {},
      };
    ''';
      final error = session.start(
        '$setup\n${File('test/plugins/suite.js').readAsStringSync()}',
      );
      expect(error, isNull, reason: '${session.log}');

      final failed = <String, String>{};
      var passed = 0;
      String? done;
      final watch = Stopwatch()..start();
      while (done == null && watch.elapsed < const Duration(minutes: 8)) {
        await Future<void>.delayed(const Duration(milliseconds: 200));
        for (final line in session.log) {
          final space = line.text.indexOf(' ');
          if (space < 0) continue;
          final body = line.text.substring(space + 1);
          switch (line.text.substring(0, space)) {
            case '__TEST_RESULT__':
              final result = asJson(jsonDecode(body))!;
              if (result['status'] == 'pass') {
                passed++;
              } else if (!_different.contains(result['id'])) {
                failed['${result['id']}'] = '${result['error']}';
              }
            case '__TEST_DONE__' || '__TEST_FATAL__':
              done = body;
          }
        }
        session.log.clear();
      }
      session.dispose();
      final report = [
        'passed: $passed, failed: ${failed.length}, $done',
        for (final MapEntry(:key, :value) in failed.entries)
          '$key\n    ${value.split('\n').first}',
      ].join('\n');
      // For looking it up, the output of a test is quickly cut off.
      File('plugin-suite.txt').writeAsStringSync(report);
      editor.dispose();
      expect(done, isNotNull, reason: report);
      expect(failed.keys, isEmpty, reason: report);
    },
    skip: !_hasEngine,
    timeout: const Timeout(Duration(minutes: 10)),
  );
}
