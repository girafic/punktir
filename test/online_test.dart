import 'dart:convert';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:punktir/online/accounts.dart';
import 'package:punktir/online/connection.dart';
import 'package:punktir/online/penpot_client.dart';

const _token = 'secret-token';
const _object = '0f9e1c2a-1111-4222-8333-444455556666';

/// Answers like a Penpot server and remembers every request.
class _FakeServer {
  final List<HttpAsk> asks = [];
  final Map<String, HttpAnswer> answers = {};

  Future<HttpAnswer> send(HttpAsk ask) async {
    asks.add(ask);
    return answers[ask.uri.pathSegments.last] ?? _answer('{}', status: 404);
  }

  PenpotClient get client => PenpotClient(
    server: PenpotClient.parseServer('penpot.example'),
    token: _token,
    send: send,
  );
}

class _MemoryStore implements LoginStore {
  List<ServerLogin> logins = const [];

  @override
  Future<List<ServerLogin>> read() async => logins;

  @override
  Future<void> write(List<ServerLogin> logins) async => this.logins = logins;
}

HttpAnswer _answer(String text, {int status = 200}) =>
    HttpAnswer(status, utf8.encode(text));

Matcher _fails(String part) => throwsA(
  isA<PenpotServerException>().having(
    (e) => e.message,
    'message',
    contains(part),
  ),
);

void main() {
  group('Address', () {
    test('adds https and the slash, keeps a subfolder', () {
      expect(
        '${PenpotClient.parseServer(' design.penpot.app ')}',
        'https://design.penpot.app/',
      );
      expect(
        '${PenpotClient.parseServer('https://company.example/penpot')}',
        'https://company.example/penpot/',
      );
      expect(
        '${PenpotClient.parseServer('https://design.penpot.app/#/workspace?a=1')}',
        'https://design.penpot.app/',
      );
    });

    test('without encryption only in the own network', () {
      for (final host in [
        'localhost:9001',
        '192.168.1.5:9001',
        '10.0.0.2',
        '172.20.0.1',
        'nas.local',
      ]) {
        expect(
          PenpotClient.parseServer('http://$host').scheme,
          'http',
          reason: host,
        );
      }
      for (final host in [
        'design.penpot.app',
        '172.32.0.1',
        '11.0.0.1',
        '10.evil.example',
      ]) {
        expect(
          () => PenpotClient.parseServer('http://$host'),
          _fails('not encrypted'),
          reason: host,
        );
      }
      expect(
        () => PenpotClient.parseServer('ftp://a.example'),
        _fails('not a server address'),
      );
      expect(() => PenpotClient.parseServer('  '), _fails('not a server address'));
    });
  });

  group('Reading', () {
    test('logs in with the token and asks for JSON', () async {
      final server = _FakeServer()
        ..answers['get-profile'] = _answer(
          '{"id": "$_object", "fullname": "Ada"}',
        );
      expect(await server.client.account(), 'Ada');
      final ask = server.asks.single;
      expect(ask.method, 'POST');
      expect(
        '${ask.uri}',
        'https://penpot.example/api/main/methods/get-profile',
      );
      expect(ask.headers['authorization'], 'Token $_token');
      expect('${ask.uri}', isNot(contains(_token)));
    });

    test('an empty profile means: invalid token', () async {
      final server = _FakeServer()
        ..answers['get-profile'] = _answer(
          '{"id": "00000000-0000-0000-0000-000000000000"}',
        );
      await expectLater(server.client.account(), _fails('is not valid'));
      server.answers['get-profile'] = _answer('', status: 401);
      await expectLater(server.client.account(), _fails('rejects'));
      server.answers['get-profile'] = _answer('<html>');
      await expectLater(server.client.account(), _fails('no Penpot server'));
      server.answers['get-profile'] = _answer('', status: 301);
      await expectLater(server.client.account(), _fails('redirects'));
    });

    test('older servers use the old address', () async {
      final paths = <String>[];
      final client = PenpotClient(
        server: PenpotClient.parseServer('penpot.example'),
        token: _token,
        send: (ask) async {
          paths.add(ask.uri.path);
          return ask.uri.path.startsWith('/api/rpc/')
              ? _answer('{"id": "$_object", "fullname": "Ada"}')
              : _answer('', status: 404);
        },
      );
      expect(await client.account(), 'Ada');
      expect(await client.account(), 'Ada');
      expect(paths, [
        '/api/main/methods/get-profile',
        '/api/rpc/command/get-profile',
        '/api/rpc/command/get-profile',
      ]);
    });

    test('Cloudflare in front of the server has nothing to do with the token', () async {
      final server = _FakeServer()
        ..answers['get-profile'] = _answer(
          '<!DOCTYPE html><title>Just a moment...</title>',
          status: 403,
        );
      await expectLater(server.client.account(), _fails('Cloudflare'));
      server.answers['get-profile'] = _answer('', status: 403);
      await expectLater(server.client.account(), _fails('rejects'));
      // Something missing is not an old server.
      server
        ..asks.clear()
        ..answers['get-all-projects'] = _answer(
          '{"type": "not-found"}',
          status: 404,
        );
      await expectLater(server.client.projects(), _fails('Not found'));
      expect(server.asks, hasLength(1));
    });

    test('projects and files', () async {
      final server = _FakeServer()
        ..answers['get-all-projects'] = _answer(
          '[{"id": "p1", "name": "Drafts", "isDefault": true, "teamName": "Default", "isDefaultTeam": true},'
          '{"id": "p2", "name": "App", "isDefault": false, "teamName": "Studio", "teamId": "t1", "isDefaultTeam": false}]',
        )
        ..answers['get-project-files'] = _answer(
          '[{"id": "f1", "name": "Start", "modifiedAt": "2026-12-01T10:00:00Z"}]',
        );
      final projects = await server.client.projects();
      expect(
        [for (final p in projects) '${p.team}/${p.name}'],
        ['Personal Projects/Drafts', 'Studio/App'],
      );
      final files = await server.client.files(projects.last);
      expect(files.single.name, 'Start');
      expect(files.single.teamId, 't1');
      final link = server.client.workspace(
        teamId: 't1',
        fileId: 'f1',
        pageId: 's1',
        boardIds: ['b1', 'b2'],
      );
      expect(
        '$link',
        endsWith(
          '/#/workspace?team-id=t1&file-id=f1&page-id=s1&board-id=b1&board-id=b2',
        ),
      );
      expect(files.single.modified?.year, 2026);
      expect(jsonDecode(utf8.decode(server.asks.last.body!)), {
        'projectId': 'p2',
      });
    });

    test(
      'downloads a file, the token only goes to the entered server',
      () async {
        for (final data in [
          r'"https:\/\/other.example\/assets\/by-id\/'
              '$_object"',
          '"https://other.example/assets/by-id/$_object"',
          '["~#uri","https://other.example/assets/by-id/$_object"]',
        ]) {
          final server = _FakeServer()
            ..answers['export-binfile'] = _answer(
              'event: progress\ndata: {"section":"file"}\n\nevent: end\ndata: $data\n\n',
            )
            ..answers[_object] = HttpAnswer(
              200,
              Uint8List.fromList([80, 75, 3, 4]),
            );
          expect(await server.client.download('f1'), [80, 75, 3, 4]);
          expect(
            '${server.asks.last.uri}',
            'https://penpot.example/assets/by-id/$_object',
          );
          expect(server.asks.map((a) => a.uri.host).toSet(), {
            'penpot.example',
          });
        }
      },
    );

    test('errors in the event stream', () async {
      final server = _FakeServer()
        ..answers['export-binfile'] = _answer(
          'event: error\ndata: {"type":"validation","code":"x-y","hint":"too '
          'large"}\n\n',
        );
      await expectLater(server.client.download('f1'), _fails('too large'));
      server.answers['export-binfile'] = _answer(
        'event: error\ndata: ["^ ","~:type","~:validation","~:code","~:not-found"]\n\n',
      );
      await expectLater(server.client.download('f1'), _fails('not-found'));
      server.answers['export-binfile'] = _answer(
        'event: progress\ndata: 1\n\n',
      );
      await expectLater(server.client.download('f1'), _fails('was lost'));
    });
  });

  test('uploads a file as a form', () async {
    final server = _FakeServer()
      ..answers['import-binfile'] = _answer(
        'event: end\ndata: {"fileIds":["f9"]}\n\n',
      );
    final bytes = Uint8List.fromList([80, 75, 13, 10, 45, 45, 0, 255]);
    await server.client.upload(
      projectId: 'p2',
      name: 'Büro "new"',
      bytes: bytes,
    );
    final ask = server.asks.single;
    final boundary = ask.headers['content-type']!.split('boundary=').last;
    final body = latin1.decode(ask.body!);
    expect(body, startsWith('--$boundary\r\n'));
    expect(body, endsWith('\r\n--$boundary--\r\n'));
    expect(body, contains('name="project-id"'));
    expect(body, contains('\r\n\r\n${latin1.decode(bytes)}\r\n--$boundary--'));
    expect(
      utf8.decode(ask.body!, allowMalformed: true),
      contains('\r\n\r\nBüro "new"\r\n'),
    );
  });

  group('Connection', () {
    test('only remembers the login on request', () async {
      final server = _FakeServer()
        ..answers['get-profile'] = _answer(
          '{"id": "$_object", "fullname": "Ada"}',
        );
      final store = _MemoryStore();
      final connection = PenpotConnection(
        PenpotAccounts(send: server.send, store: store),
      );
      await connection.connect('penpot.example', ' $_token ', remember: false);
      expect(connection.account, 'Ada');
      expect(store.logins, isEmpty);

      await connection.connect('penpot.example', _token, remember: true);
      expect(store.logins.single, (
        server: 'https://penpot.example/',
        token: _token,
        isSession: false,
        id: 'https://penpot.example/#$_object',
        name: 'Ada',
        email: '',
      ));

      final later = PenpotConnection(
        PenpotAccounts(send: server.send, store: store),
      );
      await later.restore();
      expect(later.client, isNotNull);
      await later.disconnect();
      expect(later.client, isNull);
      expect(store.logins, isEmpty);
      await later.restore();
      expect(later.client, isNull);
    });

    test('a wrong token does not log in and is not remembered', () async {
      final server = _FakeServer()
        ..answers['get-profile'] = _answer('', status: 401);
      final store = _MemoryStore();
      final connection = PenpotConnection(
        PenpotAccounts(send: server.send, store: store),
      );
      await expectLater(
        connection.connect('penpot.example', _token, remember: true),
        _fails('rejects'),
      );
      expect(connection.client, isNull);
      expect(store.logins, isEmpty);
      await expectLater(
        connection.connect('penpot.example', '  ', remember: true),
        _fails('enter'),
      );
    });
  });
}
