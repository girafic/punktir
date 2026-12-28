import 'dart:io';
import 'dart:ui';

import 'package:flutter_test/flutter_test.dart';
import 'package:punktir/editor/editor_controller.dart';
import 'package:punktir/editor/layout_edit.dart';
import 'package:punktir/editor/shape_factory.dart';
import 'package:punktir/editor/structure.dart';
import 'package:punktir/format/json_utils.dart';
import 'package:punktir/format/penpot_package.dart';
import 'package:punktir/model/document.dart';
import 'package:punktir/model/shape.dart';
import 'package:punktir/online/change_replay.dart';
import 'package:punktir/online/file_changes.dart';
import 'package:punktir/online/live_sync.dart';
import 'package:punktir/online/penpot_client.dart';
import 'package:punktir/online/remote_file.dart';

import 'live_server.dart';
import 'plugin_data.dart';

/// A window with the file from the server.
class _Desk {
  _Desk(this.editor, this.remote, this.sync, this.notices);

  static Future<_Desk> open(LiveServer server) async {
    final client = await server.client();
    final file = (await client.files(
      const RemoteProject(
        id: LiveServer.project,
        name: 'Drafts',
        team: 'Personal Projects',
        teamId: LiveServer.team,
      ),
    )).single;
    final document = await PenpotPackage.read(await client.download(file.id));
    final editor = EditorController()..open(document);
    final remote = RemoteDocument(
      client: client,
      file: file,
      document: document,
    );
    final notices = <String>[];
    final sync = LiveSync(
      editor,
      onNotice: notices.add,
      onSaved: (_, _) {},
      onLoaded: () {},
      onLibrary: () {},
      onQuestion: (_) async => true,
      isBusy: () => false,
    )..attach(remote);
    addTearDown(() {
      sync.dispose();
      editor.dispose();
    });
    await _settle();
    return _Desk(editor, remote, sync, notices);
  }

  final EditorController editor;
  final RemoteDocument remote;
  final LiveSync sync;
  final List<String> notices;

  Shape named(String name) =>
      editor.page!.objects.values.firstWhere((shape) => shape.name == name);

  /// The user confirms the first save.
  Future<void> confirm() async {
    await remote.save(editor.document!);
    editor.markSaved();
    sync.saved();
    await _settle();
  }

  void move(String name, Offset by) => editor
    ..select([named(name).id])
    ..nudgeSelection(by);
}

/// Lets run what is pending.
Future<void> _settle([int milliseconds = 60]) =>
    Future<void>.delayed(Duration(milliseconds: milliseconds));

/// The editor waits this long before saving, plus some room.
Future<void> _saved() => _settle(900);

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  final bytes = File('assets/demo.penpot').readAsBytesSync();

  group('Applying changes one by one', () {
    late EditorController editor;
    late PenpotDocument before;

    setUp(() {
      editor = EditorController()..open(PenpotPackage.decode(bytes));
      before = editor.document!;
    });
    tearDown(() => editor.dispose());

    String idOf(String name) => editor.page!.objects.values
        .firstWhere((shape) => shape.name == name)
        .id;

    /// The same result as in the editor that made the changes.
    void expectSame() {
      final after = editor.document!;
      final id = before.mainFileId;
      final changes = FileChanges.between(before, after, id);
      expect(changes.isEmpty, isFalse);
      final result = ChangeReplay.run(before, id, [
        for (final change in changes.changes) asTransit(change),
      ]);
      expect(result, isNotNull);
      final rest = FileChanges.between(result!, after, id);
      expect(rest.changes, isEmpty);
      expect(
        [for (final page in result.pages) page.id],
        [for (final page in after.pages) page.id],
      );
    }

    test('move, draw, delete', () {
      editor
        ..select([idOf('Star')])
        ..nudgeSelection(const Offset(30, 10))
        ..tool = EditorTool.rect
        ..beginDrawing(const Offset(700, 0))
        ..drawTo(const Offset(780, 40))
        ..finishDrawing(dragged: true)
        ..select([idOf('Mask')])
        ..deleteSelection();
      expectSame();
    });

    test('data of plugins', () {
      addOneOfEach(editor, idOf('Strokes'));
      before = editor.document!;
      keepPluginData(editor, idOf('Strokes'), 'one');
      expectSame();
      before = editor.document!;
      keepPluginData(editor, idOf('Strokes'), null);
      expectSame();
    });

    test('group, reorder, move elsewhere', () {
      editor
        ..select([idOf('Star'), idOf('Rotated')])
        ..groupSelection()
        ..select([idOf('Corner radii')])
        ..reorderSelection(StackOrder.values.last)
        ..reorderSelection(StackOrder.values.first);
      expectSame();
    });

    test('layout and pages', () {
      editor
        ..select([idOf('Strokes')])
        ..toggleLayout()
        ..select([idOf('Text')])
        ..toggleLayout(LayoutKind.grid)
        ..addPage()
        ..selectPage(0)
        ..setPageBackground('#112233');
      expectSame();
    });

    test('what the editor cannot apply one by one needs the whole file', () {
      editor.select([idOf('Strokes')]);
      expect(editor.createComponentFromSelection(), isNull);
      final id = before.mainFileId;
      expect(
        ChangeReplay.run(before, id, [
          for (final change in FileChanges.between(
            before,
            editor.document!,
            id,
          ).changes)
            asTransit(change),
        ]),
        isNull,
      );
      // An image that nobody knows here yet.
      final star = before.pages.first.objects.values.firstWhere(
        (shape) => shape.name == 'Star',
      );
      expect(
        ChangeReplay.run(before, id, [
          {
            '~:type': '~:mod-obj',
            '~:page-id': '~u${before.pages.first.id}',
            '~:id': '~u${star.id}',
            '~:operations': [
              {
                '~:type': '~:set',
                '~:attr': '~:fills',
                '~:val': [
                  {
                    '~:fill-opacity': 1,
                    '~:fill-image': {'~:id': '~u${newId()}'},
                  },
                ],
              },
            ],
          },
        ]),
        isNull,
      );
    });

    test('values in Transit, the way the browser sends them', () {
      final page = before.pages.first;
      final star = page.objects.values.firstWhere(
        (shape) => shape.name == 'Star',
      );
      final result = ChangeReplay.run(before, before.mainFileId, [
        {
          '~:type': '~:mod-obj',
          '~:page-id': '~u${page.id}',
          '~:id': '~u${star.id}',
          '~:operations': [
            {
              '~:type': '~:set',
              '~:attr': '~:selrect',
              '~:val': {
                '~#rect': {'~:x': 1, '~:y': 2, '~:width': 3, '~:height': 4},
              },
            },
            {'~:type': '~:set', '~:attr': '~:shadow', '~:val': null},
            {
              '~:type': '~:set',
              '~:attr': '~:blend-mode',
              '~:val': '~:multiply',
            },
          ],
        },
      ])!;
      final json = result.pages.first[star.id]!.json;
      expect(json['selrect'], {'x': 1, 'y': 2, 'width': 3, 'height': 4});
      expect(json, isNot(contains('shadow')));
      expect(json['blendMode'], 'multiply');
      // Not part of a copy, so no deviation either.
      expect(json, isNot(contains('touched')));
    });
  });

  group('Two windows', () {
    late LiveServer server;

    setUp(() => server = LiveServer(PenpotPackage.decode(bytes)));

    test('see each other and the cursors', () async {
      final a = await _Desk.open(server);
      final b = await _Desk.open(server);
      await _settle();
      expect(a.sync.room!.people, hasLength(2));
      expect(b.sync.room!.people, hasLength(2));
      expect(a.sync.room!.people.first.profileId, isNull);
      expect({
        for (final person in a.sync.room!.people) person.color,
      }, hasLength(2));

      final page = b.editor.page!;
      b.sync.room!.movePointer(page, const Offset(12, 34), 2);
      await _settle();
      final pointer = a.sync.room!.pointersOn(page.id).single;
      expect(pointer.point, const Offset(12, 34));
      expect(a.sync.room!.pointersOn('other'), isEmpty);
      expect(b.sync.room!.pointersOn(page.id), isEmpty);

      b.sync.attach(null);
      await _settle();
      expect(a.sync.room!.people, hasLength(1));
      expect(a.sync.room!.pointersOn(page.id), isEmpty);
    });

    test('changes appear by themselves', () async {
      final a = await _Desk.open(server);
      final b = await _Desk.open(server);
      // Before the confirmation everything stays here.
      a.move('Star', const Offset(25, 0));
      await _saved();
      expect(server.revn, 0);
      expect(a.editor.isDirty, isTrue);

      await a.confirm();
      final x = a.named('Star').bounds.left;
      expect(b.named('Star').bounds.left, closeTo(x, 0.01));
      expect(b.editor.isDirty, isFalse);

      // Afterwards it works by itself, in both directions.
      a.move('Star', const Offset(5, 0));
      await _saved();
      expect(a.editor.isDirty, isFalse);
      expect(b.named('Star').bounds.left, closeTo(x + 5, 0.01));
      b.move('Title', const Offset(0, 3));
      await b.confirm();
      b.move('Title', const Offset(0, 4));
      final y = b.named('Title').bounds.top;
      await _saved();
      expect(a.named('Title').bounds.top, closeTo(y, 0.01));

      // The file was only loaded when opening it.
      expect(
        server.commands.where((command) => command == 'export-binfile'),
        hasLength(2),
      );
      // Undo only takes back own changes.
      a.editor.undo();
      await _saved();
      expect(b.named('Star').bounds.left, closeTo(x, 0.01));
      expect(b.named('Title').bounds.top, closeTo(y, 0.01));
    });

    test('own changes that are not saved yet stay', () async {
      final a = await _Desk.open(server);
      final b = await _Desk.open(server);
      b.move('Rotated', const Offset(0, 11));
      final y = b.named('Rotated').bounds.top;
      a.move('Star', const Offset(25, 0));
      await a.confirm();
      expect(
        b.named('Star').bounds.left,
        closeTo(a.named('Star').bounds.left, 0.01),
      );
      expect(b.named('Rotated').bounds.top, closeTo(y, 0.01));
      expect(b.editor.isDirty, isTrue);
    });

    test('in the middle of dragging, changes of others wait', () async {
      final a = await _Desk.open(server);
      final b = await _Desk.open(server);
      final x = b.named('Star').bounds.left;
      b.editor
        ..select([b.named('Rotated').id])
        ..beginInteraction();
      a.move('Star', const Offset(25, 0));
      await a.confirm();
      expect(b.named('Star').bounds.left, closeTo(x, 0.01));
      b.editor.cancelInteraction();
      await _settle(400);
      expect(b.named('Star').bounds.left, closeTo(x + 25, 0.01));
    });

    test('what was missed or is unknown comes with the whole file', () async {
      final a = await _Desk.open(server);
      final id = a.named('Star').id;
      final page = a.editor.page!.id;
      Json rename(String name) => {
        'type': 'mod-obj',
        'pageId': page,
        'id': id,
        'operations': [
          {
            'type': 'assign',
            'value': {'name': name},
          },
        ],
      };
      // A state is missing in between.
      server.change([rename('Comet')], from: 'other', by: 2);
      await _settle(400);
      expect(a.editor.page![id]!.name, 'Comet');
      server.change([
        rename('Sun'),
        {'type': 'add-color'},
      ], from: 'other');
      await _settle(400);
      // The simulated server does not know `add-color` either, its state
      // stayed.
      expect(
        server.commands.where((command) => command == 'export-binfile'),
        hasLength(3),
      );
      expect(a.sync.isBehind, isFalse);
    });

    test('the editor reports a rejection once', () async {
      final a = await _Desk.open(server);
      a.move('Star', const Offset(1, 0));
      await a.confirm();
      server.refusals = 2;
      a.move('Star', const Offset(1, 0));
      await _saved();
      a.move('Star', const Offset(1, 0));
      await _saved();
      expect(a.notices, hasLength(1));
      expect(a.editor.isDirty, isTrue);
      a.move('Star', const Offset(1, 0));
      await _saved();
      expect(a.editor.isDirty, isFalse);
      // Turned off, it stays with saving by hand.
      a.sync.savesItself = false;
      a.move('Star', const Offset(1, 0));
      await _saved();
      expect(a.editor.isDirty, isTrue);
    });
  });

  group('Login with a password', () {
    late LiveServer server;

    setUp(() => server = LiveServer(PenpotPackage.decode(bytes)));

    test('keeps the session, not the password', () async {
      final client = await server.client();
      expect(client.isSession, isTrue);
      expect(client.token, 'auth-token=session-1');
      expect(client.isLive, isTrue);
    });

    test('names the reason if it does not work', () async {
      await expectLater(
        PenpotClient.login(
          server: Uri.parse('https://penpot.example/'),
          email: 'anna@b.example',
          password: 'wrong',
          send: server.send,
        ),
        throwsA(
          isA<PenpotServerException>().having(
            (error) => error.message,
            'Text',
            contains('password is incorrect'),
          ),
        ),
      );
    });

    test('takes over an extended session', () async {
      final sent = <String?>[];
      final client = PenpotClient(
        server: Uri.parse('https://penpot.example/'),
        token: 'auth-token=alt',
        isSession: true,
        send: (ask) async {
          sent.add(ask.headers['cookie']);
          final answer = await server.send(ask);
          return HttpAnswer(
            answer.status,
            answer.body,
            cookies: const ['auth-token=new'],
          );
        },
      );
      final renewed = <String>[];
      client.onRenewed = renewed.add;
      await client.account();
      await client.account();
      expect(sent, ['auth-token=alt', 'auth-token=new']);
      expect(renewed, ['auth-token=new']);
    });
  });
}
