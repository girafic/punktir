import 'dart:io';

import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:punktir/editor/editor_controller.dart';
import 'package:punktir/format/json_utils.dart';
import 'package:punktir/format/penpot_package.dart';
import 'package:punktir/model/document.dart';
import 'package:punktir/model/shape.dart';
import 'package:punktir/online/comment_desk.dart';
import 'package:punktir/online/comments.dart';
import 'package:punktir/online/penpot_client.dart';
import 'package:punktir/online/remote_file.dart';

import 'comment_server.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  group('Text', () {
    test('mentions and links', () {
      const content =
          'Hello @[Ben]($ben), see https://penpot.app/a?b=1. Thanks!';
      expect(CommentText.partsOf(content), [
        (text: 'Hello ', kind: null),
        (text: 'Ben', kind: CommentPartKind.mention),
        (text: ', see ', kind: null),
        (text: 'https://penpot.app/a?b=1', kind: CommentPartKind.link),
        (text: '. Thanks!', kind: null),
      ]);
      expect(CommentText.mentionsIn(content), [ben]);
      final (text, people) = CommentText.editable(content);
      expect(text, 'Hello @Ben, see https://penpot.app/a?b=1. Thanks!');
      expect(CommentText.encoded(text, people), content);
    });

    test('the longer name comes first, without names it stays text', () {
      expect(
        CommentText.encoded(' @Anna Sample and @Anna ', {
          'Anna': ben,
          'Anna Sample': anna,
        }),
        '@[Anna Sample]($anna) and @[Anna]($ben)',
      );
      expect(CommentText.encoded('a@b.example', const {}), 'a@b.example');
    });

    test('initials', () {
      String of(String name) => CommentPerson(id: '', name: name).initials;
      expect(of('Anna Maria Sample'), 'AM');
      expect(of('Ömer'), 'Ö');
      expect(of(''), '');
    });
  });

  group('Bubbles', () {
    CommentThread at(String id, double x) => CommentThread.fromJson({
      'id': id,
      'position': {'x': x, 'y': 0},
    });

    test('if they overlap, they become one', () {
      final threads = [at('a', 0), at('b', 20), at('c', 45), at('d', 300)];
      List<List<String>> ids(double zoom) => [
        for (final group in CommentDesk.grouped(
          threads,
          zoom,
          (thread) => thread.position,
        ))
          [for (final thread in group) thread.id],
      ];
      expect(ids(1), [
        ['a', 'b', 'c'],
        ['d'],
      ]);
      expect(ids(4), hasLength(4));
      expect(ids(0.1), hasLength(1));
    });

    test('fanned out, six lie inside and the rest further out', () {
      expect(CommentDesk.ringOffset(0).dy, closeTo(-44, 0.01));
      final places = [
        for (var i = 0; i < 18; i++) CommentDesk.ringOffset(i),
      ];
      expect(places.take(6).map((p) => p.distance.round()), everyElement(44));
      expect(places.skip(6).map((p) => p.distance.round()), everyElement(88));
      for (final (index, a) in places.indexed) {
        for (final b in places.skip(index + 1)) {
          expect((a - b).distance, greaterThan(32));
        }
      }
    });
  });

  group('Threads', () {
    late CommentServer server;
    late EditorController editor;
    late CommentDesk desk;
    late RemoteDocument remote;
    late List<String> errors;

    setUp(() async {
      server = CommentServer();
      errors = [];
      final start = PenpotPackage.decode(
        File('assets/demo.penpot').readAsBytesSync(),
      );
      server.fileId = start.mainFileId;
      editor = EditorController()..open(start);
      remote = RemoteDocument(
        client: PenpotClient(
          server: PenpotClient.parseServer('penpot.example'),
          token: 'secret',
          send: server.send,
        ),
        file: RemoteFile(
          id: start.mainFileId,
          name: 'Demo',
          projectId: 'p',
          teamId: 't',
          modified: null,
          revision: (revn: 1, vern: 0),
        ),
        document: start,
      );
      desk = CommentDesk(editor, onError: errors.add)..attach(remote);
      while (desk.me == null) {
        await Future<void>.delayed(Duration.zero);
      }
      await desk.refresh();
    });
    tearDown(() {
      expect(errors, isEmpty);
      desk.dispose();
      editor.dispose();
    });

    Shape named(String name) =>
        editor.page!.objects.values.firstWhere((s) => s.name == name);

    PenpotPage page() => editor.page!;

    /// Writes a comment at the position [at].
    Future<CommentThread> write(Offset at, [String text = 'Hello']) async {
      desk.startDraft(at);
      expect(await desk.submitDraft(text), isTrue);
      expect(desk.draft, isNull);
      return desk.open!;
    }

    List<String> commands() => [
      for (final (command, _) in server.asks) command,
    ];

    test('create, reply, edit, delete', () async {
      final board = named('Strokes');
      final thread = await write(
        board.selrect.center,
        'For @[Ben]($ben)',
      );
      expect(thread.boardId, board.id);
      expect(thread.mentions, {ben});
      expect(desk.commentsOf(thread).single.content, 'For @[Ben]($ben)');
      // Penpot now knows in the page too where it is.
      final change = asJsonList(
        server.asks.lastWhere((ask) => ask.$1 == 'update-file').$2['changes'],
      ).single;
      expect(change['type'], 'set-comment-thread-position');
      expect(change['commentThreadId'], thread.id);
      expect(change['frameId'], board.id);
      expect(await remote.hasNews(), isFalse);

      expect(await desk.reply(thread, 'reply'), isTrue);
      expect(desk.commentsOf(desk.open!), hasLength(2));
      expect(desk.open!.count, 2);
      final reply = desk.commentsOf(desk.open!).last;
      expect(await desk.edit(reply, 'Better'), isTrue);
      expect(desk.commentsOf(desk.open!).last.content, 'Better');
      expect(await desk.remove(desk.open!, reply), isTrue);
      expect(desk.commentsOf(desk.open!), hasLength(1));
      expect(await desk.removeThread(desk.open!), isTrue);
      expect(desk.open, isNull);
      expect(desk.visible, isEmpty);
    });

    test('filters and what has been read', () async {
      final first = await write(const Offset(5000, 5000));
      expect(first.boardId, kRootId);
      await write(const Offset(6000, 5000), 'Second for @[Anna]($anna)');
      server.threads[first.id]!
        ..['countUnreadComments'] = 1
        ..['participants'] = [ben];
      await desk.refresh();
      expect(desk.hasUnread, isTrue);
      expect(desk.visible, hasLength(2));
      desk.scope = CommentScope.yours;
      expect(desk.visible.single.id, isNot(first.id));
      desk.scope = CommentScope.mentions;
      expect(desk.visible.single.content, contains('Second'));
      desk
        ..scope = CommentScope.all
        ..hidesResolved = true;
      await desk.show(first);
      expect(desk.hasUnread, isFalse);
      expect(await desk.resolve(desk.open!, isResolved: true), isTrue);
      expect(desk.visible, hasLength(1));
      expect(desk.open, isNull);
    });

    test('moves with its board, on the server only when saving', () async {
      final board = named('Strokes');
      final at = board.selrect.topLeft + const Offset(30, 40);
      final thread = await write(at);
      editor
        ..select([board.id])
        ..moveSelectionBy(const Offset(100, 50));
      expect(desk.placeOn(page(), thread), at + const Offset(100, 50));
      // New comments in the moved board end up in the right place too.
      final second = await write(at + const Offset(120, 60));
      expect(second.position, at + const Offset(20, 10));
      expect(desk.placeOn(page(), second), at + const Offset(120, 60));

      server.asks.clear();
      final before = remote.base;
      await remote.save(editor.document!);
      await desk.follow(before, editor.document!);
      expect(
        commands().where((c) => c == 'update-comment-thread-position'),
        hasLength(2),
      );
      final now = desk.visible.firstWhere((t) => t.id == thread.id);
      expect(now.position, at + const Offset(100, 50));
      expect(desk.placeOn(page(), now), now.position);
      expect(await remote.hasNews(), isFalse);

      server.asks.clear();
      await desk.follow(remote.base, editor.document!);
      expect(server.asks, isEmpty);
    });

    test('rotates along but does not follow the size', () async {
      final board = named('Strokes');
      final corner = board.selrect.topLeft;
      final thread = await write(corner + const Offset(10, 10));
      editor
        ..select([board.id])
        ..updateSelected('Rotate', (shape) {
          final turned = shape.patched({
            'rotation': 90,
            'transform': {'a': 0, 'b': 1, 'c': -1, 'd': 0, 'e': 0, 'f': 0},
          });
          return turned;
        });
      final center = board.selrect.center;
      final from = corner + const Offset(10, 10) - center;
      final to = desk.placeOn(page(), thread) - center;
      expect(to.dx, closeTo(-from.dy, 0.01));
      expect(to.dy, closeTo(from.dx, 0.01));
    });

    test('if the board is gone, it belongs to the page', () async {
      final board = named('Strokes');
      final thread = await write(board.selrect.center);
      editor
        ..select([board.id])
        ..deleteSelection();
      final before = remote.base;
      await remote.save(editor.document!);
      await desk.follow(before, editor.document!);
      final now = desk.visible.single;
      expect(now.id, thread.id);
      expect(now.boardId, kRootId);
      expect(now.position, thread.position);
    });

    test('moving attaches it to the board below', () async {
      final thread = await write(const Offset(5000, 5000));
      final board = named('Text');
      expect(await desk.move(thread, board.selrect.center), isTrue);
      expect(desk.visible.single.boardId, board.id);
      expect(server.threads.values.single['frameId'], board.id);
    });

    test('a page that the server does not know', () async {
      editor.addPage();
      desk.startDraft(Offset.zero);
      expect(await desk.submitDraft('Hello'), isFalse);
      expect(errors.single, contains('save first'));
      errors.clear();
      expect(desk.draft, Offset.zero);
      expect(desk.close(), isTrue);
      expect(desk.close(), isFalse);
    });
  });
}
