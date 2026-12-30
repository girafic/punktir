import 'dart:async';
import 'dart:convert';
import 'dart:typed_data';

import 'package:punktir/editor/shape_factory.dart';
import 'package:punktir/format/json_utils.dart';
import 'package:punktir/format/penpot_package.dart';
import 'package:punktir/format/transit.dart';
import 'package:punktir/model/document.dart';
import 'package:punktir/online/change_replay.dart';
import 'package:punktir/online/penpot_client.dart';

import 'dash_server.dart';

/// A change from JSON the way Penpot sends it to others.
Object? asTransit(Object? value) => switch (value) {
  final Map<dynamic, dynamic> map => {
    for (final MapEntry(:key, :value) in map.entries)
      // The server turns identifiers into keywords too when reading.
      transitKey('$key'): asTransit(value),
  },
  final List<dynamic> list => [for (final item in list) asTransit(item)],
  _ => value,
};

/// The short notation of Transit in which shapes stand on their own.
String compactTransit(Object? verbose) {
  final codes = <String, String>{};
  String text(String value, {bool isKey = false}) {
    if (value.length < 4 || !isKey && !value.startsWith(RegExp(r'~[:$#]'))) {
      return value;
    }
    if (codes[value] case final code?) return code;
    if (codes.length == 44 * 44) codes.clear();
    final (high, low) = (codes.length ~/ 44, codes.length % 44);
    codes[value] = String.fromCharCodes([
      0x5e,
      if (high > 0) high + 48,
      low + 48,
    ]);
    return value;
  }

  Object? visit(Object? node) => switch (node) {
    final String value => text(value),
    final List<dynamic> list => [for (final item in list) visit(item)],
    final Map<dynamic, dynamic> map
        when map.length == 1 && '${map.keys.single}'.startsWith('~#') =>
      [text('${map.keys.single}'), visit(map.values.single)],
    final Map<dynamic, dynamic> map => [
      '^ ',
      for (final MapEntry(:key, :value) in map.entries) ...[
        text('$key', isKey: true),
        visit(value),
      ],
    ],
    _ => node,
  };
  return jsonEncode(visit(verbose));
}

/// This is how Penpot hands out the content of a file.
Json inTransit(PenpotDocument document) {
  final id = document.mainFileId;
  final own = document.pages.where((page) => page.fileId == id);
  Json entriesIn(String folder) => {
    for (final path in document.entries.keys)
      if (path.startsWith('files/$id/$folder/'))
        '~u${path.split('/').last.split('.').first}': asTransit(
          document.jsonOf(path),
        ),
  };
  return {
    '~:id': '~u$id',
    '~:data': {
      '~:pages': [for (final page in own) '~u${page.id}'],
      '~:pages-index': {
        for (final page in own)
          '~u${page.id}': {
            ...asTransit(page.meta)! as Map<String, dynamic>,
            '~:objects': {
              '~#penpot/objects-map/v2': {
                for (final shape in page.objects.values)
                  '~u${shape.id}': compactTransit(asTransit(shape.json)),
              },
            },
          },
      },
      for (final folder in const ['components', 'colors', 'typographies'])
        '~:$folder': entriesIn(folder),
    },
  };
}

/// A Penpot with one file that passes changes on to everyone who has it open. A
/// shared library can be added.
class LiveServer {
  LiveServer(this.document, {this.library});

  static const String profile = 'aaaaaaaa-0000-4000-8000-000000000001';
  static const String ben = 'bbbbbbbb-0000-4000-8000-000000000002';
  static const String project = 'cccccccc-0000-4000-8000-000000000003';
  static const String team = 'dddddddd-0000-4000-8000-000000000004';

  PenpotDocument document;
  int revn = 0;
  int vern = 0;
  final List<String> commands = [];

  /// Nobody reaches the server.
  bool get isDown => _isDown;
  bool _isDown = false;
  set isDown(bool value) {
    _isDown = value;
    if (!value) return;
    for (final channel in [...channels.values]) {
      unawaited(channel.close());
    }
    channels.clear();
  }

  /// Versions of all files, the latest first.
  final List<Json> versions = [];
  final Map<String, PenpotDocument> _stands = {};

  /// The server keeps [document] or the library.
  Json keep({
    String? of,
    String label = 'internal/snapshot/1',
    String by = 'system',
    String? author,
    DateTime? at,
  }) {
    final id = newId();
    _stands[id] = library != null && of == libraryId ? library! : document;
    final Json version = {
      'id': id,
      'fileId': of ?? fileId,
      'label': label,
      'createdAt': (at ?? DateTime.now()).toUtc().toIso8601String(),
      'createdBy': by,
      'profileId': ?author,
    };
    versions.insert(0, version);
    return version;
  }

  /// Share links of the file.
  final List<Json> links = [];

  Json _version(Json body) => versions.firstWhere(
    (version) =>
        version['id'] == body['id'] && version['fileId'] == body['fileId'],
  );
  final Map<String, LiveServerChannel> channels = {};

  /// The server does not accept this many changes.
  int refusals = 0;

  String get fileId => document.mainFileId;

  /// Library in the same team.
  PenpotDocument? library;
  int libraryRevn = 0;
  bool isLinked = false;
  bool isShared = false;
  DateTime libraryModified = DateTime.utc(2026);
  DateTime? synced;
  DateTime? ignored;

  String get libraryId => library!.mainFileId;

  /// Someone saves in the library.
  void changeLibrary(List<Json> changes, {String from = 'other'}) {
    final sent = [for (final change in changes) asTransit(change)];
    library = ChangeReplay.run(library!, libraryId, sent);
    libraryRevn++;
    libraryModified = DateTime.now().toUtc();
    broadcast({
      '~:type': '~:library-change',
      '~:file-id': '~u$libraryId',
      '~:session-id': '~u$from',
      '~:profile-id': '~u$ben',
      '~:revn': libraryRevn,
      '~:vern': 0,
      '~:changes': {'~#list': sent},
    }, from: '');
  }

  Future<PenpotClient> client() => PenpotClient.login(
    server: Uri.parse('https://penpot.example/'),
    email: 'anna@b.example',
    password: 'secret',
    send: send,
    open: open,
  );

  Future<LiveChannel> open(Uri uri, Map<String, String> headers) async {
    if (isDown) throw ServerUnreachable();
    if (!'${headers['cookie']}'.startsWith('auth-token=')) {
      throw StateError('No session.');
    }
    final session = uri.queryParameters['session-id']!;
    return channels[session] = LiveServerChannel(this, session);
  }

  void broadcast(Json message, {required String from}) {
    for (final MapEntry(key: session, value: channel) in [
      ...channels.entries,
    ]) {
      if (session != from) channel.receive(message);
    }
  }

  /// Someone saves.
  void change(List<Json> changes, {required String from, int by = 1}) {
    final sent = [for (final change in changes) asTransit(change)];
    // The server knows that the library exists even without a link.
    final path = library == null ? null : 'files/$libraryId.json';
    final known = path == null
        ? document
        : document.copyWith(
            entries: {...document.entries, path: library!.entries[path]!},
          );
    final next = ChangeReplay.run(known, fileId, sent);
    if (next != null) {
      document = path == null
          ? next
          : next.copyWith(entries: {...next.entries}..remove(path));
    }
    revn += by;
    broadcast({
      '~:type': '~:file-change',
      '~:file-id': '~u$fileId',
      '~:session-id': '~u$from',
      '~:profile-id': '~u$profile',
      '~:revn': revn,
      '~:vern': vern,
      '~:changes': sent,
    }, from: from);
  }

  Future<HttpAnswer> send(HttpAsk ask) async {
    if (isDown) throw ServerUnreachable();
    if (ask.method == 'GET') {
      return HttpAnswer(200, packed ?? await PenpotPackage.write(_exported()));
    }
    final command = ask.uri.pathSegments.last;
    commands.add(command);
    final body = asJson(jsonDecode(utf8.decode(ask.body!)))!;
    HttpAnswer json(Object? value) =>
        HttpAnswer(200, utf8.encode(jsonEncode(value)));
    switch (command) {
      case 'login-with-password':
        if (body['password'] != 'secret') {
          return HttpAnswer(
            400,
            utf8.encode('{"type":"validation","code":"wrong-credentials"}'),
          );
        }
        return HttpAnswer(
          200,
          utf8.encode('{"id":"$profile"}'),
          cookies: const ['__cf_bm=abc', 'auth-token=session-1'],
        );
      case 'get-profile':
        return json({
          'id': profile,
          'fullname': 'Anna Sample',
          'email': 'anna@b.example',
        });
      case 'get-all-projects':
        return json([
          {'id': project, 'name': 'App', 'teamId': team, 'teamName': 'Team'},
        ]);
      case 'get-team-members':
        return json([
          {'id': profile, 'name': 'Anna Sample', 'email': 'anna@b.example'},
          {'id': ben, 'name': 'Ben Sample', 'email': 'ben@b.example'},
        ]);
      case 'get-comment-threads':
        return json(const <Object>[]);
      case 'get-project-files':
        return json([
          {'id': fileId, 'name': 'Demo', 'revn': revn, 'vern': vern},
        ]);
      case 'get-team-shared-files':
        return json([
          if (library case final library?)
            {
              'id': libraryId,
              'name': library.name,
              'librarySummary': {
                'components': {'count': 1, 'sample': const <Object>[]},
                'colors': {'count': 1},
                'typographies': {'count': 0},
              },
              'libraryFileIds': const <String>[],
            },
        ]);
      case 'get-file-libraries':
        return json([
          if (isLinked)
            {
              'id': libraryId,
              'name': library!.name,
              'revn': libraryRevn,
              'vern': 0,
              'modifiedAt': libraryModified.toIso8601String(),
              'syncedAt': synced?.toIso8601String(),
              'isIndirect': false,
            },
        ]);
      case 'link-file-to-library':
        isLinked = true;
        synced = DateTime.now().toUtc();
        return json(const <Object>[]);
      case 'unlink-file-from-library':
        isLinked = false;
        return HttpAnswer(204, Uint8List(0));
      case 'set-file-shared':
        isShared = body['isShared'] == true;
        return json({'id': fileId, 'isShared': isShared});
      case 'get-library-file-references':
        return json([
          {'id': 'x', 'name': 'Home page'},
        ]);
      case 'update-file-library-sync-status':
        synced = DateTime.now().toUtc();
        return json(const <String, dynamic>{});
      case 'ignore-file-library-sync-status':
        ignored = DateTime.parse('${body['date']}');
        return json(const <String, dynamic>{});
      case 'get-file':
        return json({
          '~:id': '~u$fileId',
          if (ignored case final ignored?)
            '~:ignore-sync-until': '~m${ignored.millisecondsSinceEpoch}',
        });
      case 'get-view-only-bundle':
        return HttpAnswer(
          200,
          utf8.encode(
            jsonEncode({
              '~:file': inTransit(document),
              '~:share-links': [
                for (final link in links)
                  {
                    '~:id': '~u${link['id']}',
                    '~:who-comment': link['whoComment'],
                    '~:who-inspect': link['whoInspect'],
                    '~:pages': {
                      '~#set': [
                        for (final id in link['pages'] as List) '~u$id',
                      ],
                    },
                  },
              ],
            }),
          ),
        );
      case 'create-share-link':
        final Json link = {...body, 'id': newId()};
        links.add(link);
        return json(link);
      case 'delete-share-link':
        links.removeWhere((link) => link['id'] == body['id']);
        return HttpAnswer(204, Uint8List(0));
      case 'create-file-snapshot':
        return json(
          keep(
            of: '${body['fileId']}',
            label: '${body['label']}',
            by: 'user',
            author: profile,
          ),
        );
      case 'get-file-snapshots':
        return json([
          for (final version in versions)
            if (version['fileId'] == body['fileId']) version,
        ]);
      case 'update-file-snapshot':
        final version = _version(body);
        version
          ..['label'] = body['label']
          ..['createdBy'] = 'user'
          ..['profileId'] ??= profile;
        return json(version);
      case 'delete-file-snapshot':
        versions.remove(_version(body));
        return HttpAnswer(204, Uint8List(0));
      case 'lock-file-snapshot':
        _version(body)['lockedBy'] = profile;
        return HttpAnswer(204, Uint8List(0));
      case 'unlock-file-snapshot':
        _version(body).remove('lockedBy');
        return HttpAnswer(204, Uint8List(0));
      case 'get-file-snapshot':
        final stand = _stands[_version(body)['id']]!;
        return HttpAnswer(200, utf8.encode(jsonEncode(inTransit(stand))));
      case 'restore-file-snapshot':
        final stand = _stands[_version(body)['id']]!;
        keep();
        document = stand;
        revn++;
        vern = 4711;
        if (packed != null) await pack();
        broadcast({
          '~:type': '~:file-restored',
          '~:file-id': '~u$fileId',
          '~:session-id': '~uother',
          '~:vern': vern,
        }, from: '');
        return HttpAnswer(204, Uint8List(0));
      case 'export-binfile':
        return HttpAnswer(
          200,
          utf8.encode(
            'event: end\ndata: "https://x.example/assets/by-id/$profile"\n\n',
          ),
        );
      case 'update-file':
        if (refusals > 0) {
          refusals--;
          return HttpAnswer(400, utf8.encode('{"code":"referential"}'));
        }
        final changes = asJsonList(body['changes']);
        final from = '${body['sessionId']}';
        final isLibrary = library != null && body['id'] == libraryId;
        final before = isLibrary ? libraryRevn : revn;
        if (isLibrary) {
          changeLibrary(changes, from: from);
        } else {
          change(changes, from: from);
        }
        return json({
          'revn': before,
          'lagged': [
            if (body['revn'] != before) {'sessionId': 'other'},
          ],
        });
      default:
        return json(
          singleFile(
                command,
                team: team,
                project: project,
                file: {
                  'id': fileId,
                  'name': 'Demo',
                  'revn': revn,
                  'vern': vern,
                },
              ) ??
              const <String, dynamic>{},
        );
    }
  }

  PenpotDocument _exported() {
    final path = 'files/$fileId.json';
    final file = {
      ...document.jsonOf(path)!,
      'revn': revn,
      'vern': vern,
      'isShared': isShared,
    };
    final manifest = document.jsonOf('manifest.json')!;
    final shelf = isLinked ? library : null;
    return PenpotDocument(
      name: document.name,
      pages: [...document.pages, ...?shelf?.pages],
      entries: {
        if (shelf != null) ...PenpotPackage.collectEntries(shelf),
        ...PenpotPackage.collectEntries(document),
        path: utf8.encode(jsonEncode(file)),
        if (shelf != null) ...{
          'files/$libraryId.json': utf8.encode(
            jsonEncode({
              ...shelf.jsonOf('files/$libraryId.json')!,
              'revn': libraryRevn,
              'isShared': true,
            }),
          ),
          'manifest.json': utf8.encode(
            jsonEncode({
              ...manifest,
              'files': [
                ...asJsonList(manifest['files']),
                ...asJsonList(shelf.jsonOf('manifest.json')!['files']),
              ],
              'relations': [
                [fileId, libraryId],
              ],
            }),
          ),
        },
      },
      mediaToObject: {...document.mediaToObject, ...?shelf?.mediaToObject},
    );
  }

  /// What the others learn about a window.
  Json hello(
    String session, {
    String type = 'join-file',
    String from = profile,
  }) => {
    '~:type': '~:$type',
    '~:file-id': '~u$fileId',
    '~:session-id': '~u$session',
    '~:profile-id': '~u$from',
  };

  /// The state as a file, if it cannot be packed while loading.
  Uint8List? packed;

  Future<void> pack() async => packed = await PenpotPackage.write(_exported());

  /// The last position that a window has reported as its cursor.
  Json? pointer;
}

class LiveServerChannel implements LiveChannel {
  LiveServerChannel(this._server, this._session);

  final LiveServer _server;
  final String _session;
  final StreamController<String> _messages = StreamController();
  bool _isOpen = false;

  void receive(Json message) {
    if (!_isOpen) return;
    _messages.add(jsonEncode(message));
    // This is how Penpot tells newcomers who is already there.
    if (const {
      '~:join-file',
      '~:leave-file',
      '~:disconnect',
    }.contains(message['~:type'])) {
      _server.broadcast(
        _server.hello(_session, type: 'presence'),
        from: _session,
      );
    }
  }

  @override
  Stream<String> get messages => _messages.stream;

  @override
  void send(String text) {
    final message = asJson(jsonDecode(text))!;
    switch (message['~:type']) {
      case '~:subscribe-file':
        _isOpen = true;
        _server.broadcast(_server.hello(_session), from: _session);
      case '~:unsubscribe-file':
        _isOpen = false;
        _server.broadcast(
          _server.hello(_session, type: 'leave-file'),
          from: _session,
        );
      case '~:pointer-update':
        _server.pointer = asJson(asJson(message['~:position'])?['~#point']);
        _server.broadcast({
          ...message,
          '~:session-id': '~u$_session',
          '~:profile-id': '~u${LiveServer.profile}',
        }, from: _session);
    }
  }

  @override
  Future<void> close() async {
    _server.channels.remove(_session);
    // Without a listener, `close` would never return.
    unawaited(_messages.close());
  }
}
