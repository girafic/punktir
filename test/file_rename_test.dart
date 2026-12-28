import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:punktir/editor/editor_controller.dart';
import 'package:punktir/editor/shape_factory.dart';
import 'package:punktir/format/json_utils.dart';
import 'package:punktir/format/penpot_package.dart';
import 'package:punktir/model/document.dart';
import 'package:punktir/model/shape.dart';
import 'package:punktir/online/file_rename.dart';
import 'package:punktir/online/penpot_client.dart';
import 'package:punktir/online/remote_file.dart';

const _project = RemoteProject(
  id: 'p1',
  name: 'Drafts',
  team: 'Studio',
  teamId: 't1',
);

/// Hands out new identifiers for file and images when importing, like Penpot.
class _ImportServer {
  final Map<String, String> given = {};
  final List<(String, Json)> asks = [];
  late Uint8List file;
  late String fileId;

  /// Older servers do not name the identifiers.
  bool isSilent = false;
  int revn = 0;

  late final client = PenpotClient(
    server: Uri.parse('https://a.example/'),
    token: 'secret',
    send: send,
  );

  List<String> get commands => [for (final (command, _) in asks) command];

  Future<void> import(PenpotDocument document) async {
    fileId = given[document.mainFileId] = newId();
    for (final path in document.entries.keys) {
      if (path.contains('/media/') && path.endsWith('.json')) {
        given[path.split('/').last.split('.').first] = newId();
      }
    }
    file = await PenpotPackage.write(FileRename(given).document(document));
    revn = doubleOr(
      document.jsonOf('files/${document.mainFileId}.json')?['revn'],
      0,
    ).toInt();
  }

  Future<HttpAnswer> send(HttpAsk ask) async {
    final command = ask.uri.pathSegments.last;
    if (ask.method == 'GET') return HttpAnswer(200, file);
    if (command == 'import-binfile') {
      asks.add((command, const {}));
      return HttpAnswer(
        200,
        utf8.encode(
          isSilent
              ? 'event: end\ndata: {"~:ok":true}\n\n'
              : 'event: end\ndata: {"~:file-ids":["~u$fileId"],'
                    '"~:resolution":{}}\n\n',
        ),
      );
    }
    final body = asJson(jsonDecode(utf8.decode(ask.body!)))!;
    asks.add((command, body));
    return switch (command) {
      'export-binfile' => HttpAnswer(
        200,
        utf8.encode(
          'event: end\ndata: "https://a.example/assets/by-id/$fileId"\n\n',
        ),
      ),
      'get-project-files' => HttpAnswer(
        200,
        utf8.encode(
          jsonEncode([
            {'id': newId(), 'name': 'Other', 'revn': 7, 'vern': 0},
            {'id': fileId, 'name': 'Demo', 'revn': revn, 'vern': 0},
          ]),
        ),
      ),
      'update-file' => HttpAnswer(
        200,
        utf8.encode('{"revn": ${revn++}, "lagged": []}'),
      ),
      _ => HttpAnswer(200, utf8.encode('{}')),
    };
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  final bytes = File('assets/demo.penpot').readAsBytesSync();
  late EditorController editor;

  setUp(() => editor = EditorController()..open(PenpotPackage.decode(bytes)));
  tearDown(() => editor.dispose());

  Shape star() =>
      editor.page!.objects.values.firstWhere((shape) => shape.name == 'Star');

  void move() {
    editor
      ..select([star().id])
      ..nudgeSelection(const Offset(40, 0))
      ..select(const []);
  }

  test('only renames the files, everything else stays the same object', () {
    final before = editor.document!;
    final id = before.mainFileId;
    final next = newId();
    final rename = FileRename({id: next});
    final after = rename.document(before);
    expect(after.mainFileId, next);
    expect(after.pages.map((page) => page.fileId).toSet(), {next});
    expect(after.entries.keys.where((path) => path.contains(id)), isEmpty);
    expect(after.jsonOf('files/$next.json')!['id'], next);
    expect(after.jsonOf('manifest.json').toString(), isNot(contains(id)));
    final page = before.pages.first;
    expect(identical(after.pages.first[star().id], page[star().id]), isTrue);
    // Several states share their pages.
    final stand = rename.stand((
      pages: before.pages,
      page: page,
      entries: const {},
    ));
    expect(identical(stand.page, after.pages.first), isTrue);
    expect(identical(stand.pages.last, after.pages.last), isTrue);
  });

  Future<ContinuedUpload?> upload(_ImportServer server) async {
    final document = editor.document!;
    await server.import(document);
    final ids = await server.client.upload(
      projectId: _project.id,
      name: document.name,
      bytes: await PenpotPackage.write(document),
    );
    return RemoteDocument.follow(
      client: server.client,
      project: _project,
      uploaded: document,
      ids: ids,
    );
  }

  test('after uploading it continues there, with the history', () async {
    final server = _ImportServer();
    final x = star().bounds.left;
    move();
    final result = (await upload(server))!;
    // What was added in the meantime is not up there yet.
    editor.addPage();
    editor.selectPage(0);
    final open = editor.page!.id;
    editor.takeOver(result.merge(editor.document!), result.carry);
    final document = editor.document!;
    final remote = result.remote;
    expect(document.mainFileId, server.fileId);
    expect(editor.page!.id, open);
    expect(document.pages, hasLength(3));
    expect(document.pages.map((page) => page.fileId).toSet(), {server.fileId});
    expect(remote.file.id, server.fileId);
    expect(remote.changesIn(document).blockers, isEmpty);
    expect(remote.changesIn(document).changes.first['type'], 'add-page');

    // Back to the beginning: the star is again where it was before uploading.
    expect(star().bounds.left, closeTo(x + 40, 0.01));
    editor
      ..undo()
      ..undo();
    expect(editor.document!.pages, hasLength(2));
    expect(star().bounds.left, closeTo(x, 0.01));
    final changes = remote.changesIn(editor.document!).changes;
    expect(changes.single['type'], 'mod-obj');
    expect(changes.single['id'], star().id);

    // The file has just come from here, it needs no version before that.
    expect(remote.hasBackup, isTrue);
    await remote.save(editor.document!);
    expect(server.commands, isNot(contains('create-file-snapshot')));
    final (_, sent) = server.asks.lastWhere((ask) => ask.$1 == 'update-file');
    expect(sent['id'], server.fileId);
    editor.redo();
    expect(star().bounds.left, closeTo(x + 40, 0.01));
  });

  test('without a change there is nothing to save afterwards', () async {
    final server = _ImportServer();
    final result = (await upload(server))!;
    editor.takeOver(result.merge(editor.document!), result.carry);
    expect(result.remote.differs(editor.document!), isFalse);
    // Images have different names there, but they are visible anyway.
    final media = editor.document!.mediaToObject;
    final used = RegExp('"(?:id|mediaId)":"([0-9a-f-]{36})"');
    for (final page in editor.document!.pages) {
      for (final shape in page.objects.values) {
        final image = shape.json['metadata'] ?? shape.json['fills'];
        for (final match in used.allMatches(jsonEncode(image))) {
          expect(media, contains(match[1]), reason: shape.name);
        }
      }
    }
  });

  test(
    'if the server names no identifiers, everything stays as it was',
    () async {
      final server = _ImportServer()..isSilent = true;
      expect(await upload(server), isNull);
    },
  );
}
