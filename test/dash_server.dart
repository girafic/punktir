import 'dart:convert';
import 'dart:typed_data';

import 'package:punktir/editor/shape_factory.dart';
import 'package:punktir/format/json_utils.dart';
import 'package:punktir/online/penpot_client.dart';

/// What the dashboard wants to know from a server with a single file. `null`
/// for all other commands.
Object? singleFile(
  String command, {
  required String team,
  required String project,
  required Json file,
}) => switch (command) {
  'get-teams' => [
    {
      'id': team,
      'name': 'Team',
      'permissions': {'canEdit': true},
    },
  ],
  'get-projects' => [
    {'id': project, 'teamId': team, 'name': 'App', 'count': 1},
  ],
  'get-team-recent-files' => [
    {...file, 'projectId': project, 'teamId': team},
  ],
  _ => null,
};

/// A Penpot with two teams that manages projects and files like the real one.
/// It does not know the content of the files.
class DashServer {
  DashServer() {
    addProject('drafts', 'Drafts', team: own, isDefault: true);
    addProject('drafts-2', 'Drafts', team: studio, isDefault: true);
  }

  static const String own = 'own';
  static const String studio = 'studio';

  final List<Json> teams = [
    {
      'id': studio,
      'name': 'Studio',
      'isDefault': false,
      'permissions': {'canEdit': true},
    },
    {
      'id': own,
      'name': 'Default',
      'isDefault': true,
      'permissions': {'isOwner': true, 'canEdit': true},
    },
  ];
  final List<Json> projects = [];
  final List<Json> files = [];
  final List<(String, Json)> asks = [];

  /// Libraries that an imported file asks for and that are not clear.
  List<Json> missing = const [];

  /// Images that are under `assets/by-id/`.
  final Map<String, Uint8List> assets = {};

  /// Command that fails the next time.
  String? failing;

  /// Reason that the server names then.
  String reason = 'broken';
  List<String> details = const [];
  String? hint;

  /// Styles of team fonts the way the database keeps them.
  final List<Json> fonts = [];

  /// Comments that the account has not seen yet.
  final List<Json> threads = [];

  Json addThread(Json file, String content, {int number = 1}) {
    final Json thread = {
      'id': newId(),
      'seqn': number,
      'fileId': file['id'],
      'fileName': file['name'],
      'projectId': file['projectId'],
      'teamId': _teamOf(file),
      'pageId': 'page',
      'pageName': 'Page 1',
      'position': {'x': 10, 'y': 20},
      'content': content,
      'ownerId': 'ben',
      'ownerFullname': 'Ben Sample',
      'countComments': 1,
      'countUnreadComments': 1,
      'modifiedAt': _now,
    };
    threads.add(thread);
    return thread;
  }

  /// What was uploaded in pieces, per session.
  final Map<String, List<int>> uploads = {};

  Json addFont(
    String family,
    int weight, {
    String team = own,
    String? fontId,
    bool italic = false,
    String? name,
    String? file,
  }) {
    final Json font = {
      'id': newId(),
      'teamId': team,
      'fontId': fontId ?? family.toLowerCase(),
      'fontFamily': family,
      'fontWeight': weight,
      'fontStyle': italic ? 'italic' : 'normal',
      'variantName': ?name,
      'ttfFileId': file ?? 'file-$family-$weight',
    };
    fonts.add(font);
    return font;
  }

  /// Members per team. “me” is the account that is logged in.
  final Map<String, List<Json>> members = {};

  Json addMember(String id, String name, {String role = 'editor'}) {
    final Json member = {
      'id': id,
      'name': name,
      'email': '$id@penpot.example',
      'createdAt': _now,
      ..._rights(role),
    };
    (members[studio] ??= []).add(member);
    if (id == 'me') teams.first['permissions'] = _rights(role);
    return member;
  }

  static Json _rights(String role) => {
    'isOwner': role == 'owner',
    'isAdmin': role == 'owner' || role == 'admin',
    'canEdit': role != 'viewer',
  };

  /// The account that is logged in.
  final Json profile = {
    'id': 'me',
    'fullname': 'Anna Sample',
    'email': 'me@penpot.example',
  };
  String password = 'old password';

  /// Access tokens the way the list shows them.
  final List<Json> tokens = [
    {'id': 'mcp', 'name': 'MCP key', 'type': 'mcp', 'token': 'secret'},
  ];

  Object? _ownAccount(String command, Json body) {
    switch (command) {
      case 'get-profile':
        return profile;
      case 'update-profile':
        profile['fullname'] = body['fullname'];
      case 'delete-profile-photo':
        profile.remove('photoId');
      case 'delete-profile':
        profile.clear();
      case 'request-email-change':
        // This server sends no emails, the address is valid at once then.
        profile['email'] = body['email'];
        return {'changed': true};
      case 'update-profile-password':
        password = '${body['password']}';
      case 'update-profile-notifications':
        profile['props'] = {'notifications': body};
      case 'get-access-tokens':
        return tokens;
      case 'create-access-token':
        final hours = '${body['expiration'] ?? ''}'.replaceAll('h', '');
        final Json token = {
          'id': newId(),
          'name': body['name'],
          if (hours.isNotEmpty)
            'expiresAt': DateTime.now()
                .add(Duration(hours: int.parse(hours)))
                .toUtc()
                .toIso8601String(),
        };
        tokens.add(token);
        return {...token, 'token': 'new-token'};
      case 'delete-access-token':
        tokens.removeWhere((token) => token['id'] == body['id']);
      default:
        return null;
    }
    return const <String, Object?>{};
  }

  /// Webhooks of the studio.
  final List<Json> webhooks = [];

  /// Open invitations to the studio.
  final List<Json> invitations = [];

  Object? _people(String command, Json body) {
    final list = members['${body['teamId'] ?? body['id']}'] ?? [];
    Json member() =>
        list.firstWhere((member) => member['id'] == body['memberId']);
    bool isMeant(Json open) => open['email'] == body['email'];
    switch (command) {
      case 'get-team-members':
        return list;
      case 'get-team-invitations':
        return invitations;
      case 'get-webhooks':
        return webhooks;
      case 'create-webhook':
        webhooks.add({...body, 'id': newId(), 'profileId': 'me'});
      case 'update-webhook':
        webhooks.firstWhere((hook) => hook['id'] == body['id']).addAll(body);
      case 'delete-webhook':
        webhooks.removeWhere((hook) => hook['id'] == body['id']);
      case 'get-team-stats':
        return {
          'projects': projects
              .where((project) => project['teamId'] == body['teamId'])
              .length,
          'files': files
              .where((file) => _teamOf(file) == body['teamId'])
              .length,
        };
      case 'get-team-invitation-token':
        return {'token': 'a+b/${body['email']}'};
      case 'create-team':
        final Json team = {
          'id': newId(),
          'name': body['name'],
          'isDefault': false,
          'permissions': _rights('owner'),
        };
        teams.add(team);
        addProject(newId(), 'Drafts', team: '${team['id']}', isDefault: true);
        return team;
      case 'update-team':
        teams.firstWhere((team) => team['id'] == body['id'])['name'] =
            body['name'];
      case 'delete-team' || 'leave-team':
        teams.removeWhere((team) => team['id'] == body['id']);
        projects.removeWhere((project) => project['teamId'] == body['id']);
      case 'update-team-member-role':
        final role = '${body['role']}';
        if (role == 'owner') {
          for (final other in list) {
            if (other['isOwner'] == true) other.addAll(_rights('admin'));
          }
          teams.first['permissions'] = _rights('admin');
        }
        member().addAll(_rights(role));
      case 'delete-team-member':
        list.remove(member());
      case 'create-team-invitations':
        for (final open in asJsonList(body['invitations'])) {
          invitations
            ..removeWhere((other) => other['email'] == open['email'])
            ..add({...open, 'expired': false});
        }
        return {'total': invitations.length};
      case 'update-team-invitation-role':
        invitations.firstWhere(isMeant)['role'] = body['role'];
      case 'delete-team-invitation':
        invitations.removeWhere(isMeant);
      default:
        return null;
    }
    return const <String, Object?>{};
  }

  /// Library → names of the files that use it.
  final Map<String, List<String>> users = {};

  DateTime _clock = DateTime.now().toUtc().subtract(const Duration(days: 2));
  String get _now =>
      (_clock = _clock.add(const Duration(minutes: 1))).toIso8601String();

  /// Deleted things carry the time from which they are gone for good.
  static String get _soon => DateTime.now()
      .toUtc()
      .add(const Duration(days: 6, hours: 5))
      .toIso8601String();

  Json addProject(
    String id,
    String name, {
    String team = own,
    bool isDefault = false,
    bool isPinned = false,
  }) {
    final Json project = {
      'id': id,
      'teamId': team,
      'name': name,
      'isDefault': isDefault,
      'isPinned': isPinned,
      'modifiedAt': _now,
    };
    projects.add(project);
    return project;
  }

  Json addFile(
    String name, {
    String project = 'drafts',
    bool isShared = false,
    String? thumbnail,
    String? id,
  }) {
    final Json file = {
      'id': id ?? newId(),
      'projectId': project,
      'name': name,
      'revn': 1,
      'vern': 0,
      'isShared': isShared,
      'thumbnailId': ?thumbnail,
      'modifiedAt': _now,
    };
    files.add(file);
    return file;
  }

  Json project(String id) => projects.firstWhere((p) => p['id'] == id);
  Json file(String name) => files.firstWhere((file) => file['name'] == name);

  List<String> namesIn(String projectId) => [
    for (final file in files)
      if (file['projectId'] == projectId && file['deletedAt'] == null)
        '${file['name']}',
  ];

  String _teamOf(Json file) => '${project('${file['projectId']}')['teamId']}';

  Iterable<Json> _living(bool Function(Json file) test) => files.where(
    (file) =>
        file['deletedAt'] == null &&
        project('${file['projectId']}')['deletedAt'] == null &&
        test(file),
  );

  Json _shown(Json project) => {
    ...project,
    'count': _living((file) => file['projectId'] == project['id']).length,
  };

  Future<PenpotClient> client() async => PenpotClient(
    server: Uri.parse('https://penpot.example/'),
    token: 'secret',
    send: send,
  );

  static HttpAnswer _json(Object? value) =>
      HttpAnswer(200, utf8.encode(jsonEncode(value)));

  Future<HttpAnswer> send(HttpAsk ask) async {
    final command = ask.uri.pathSegments.last;
    if (ask.method == 'GET') {
      final bytes = assets[command];
      return HttpAnswer(bytes == null ? 404 : 200, bytes ?? Uint8List(0));
    }
    final isForm = '${ask.headers['content-type']}'.startsWith('multipart');
    if (isForm) {
      asks.add((command, const {}));
      final text = latin1.decode(ask.body!);
      String field(String name) =>
          RegExp('name="$name"[^]*?\r\n\r\n([^\r]*)').firstMatch(text)![1]!;
      if (command == 'upload-chunk') {
        final start =
            text.indexOf('\r\n\r\n', text.indexOf('name="content"')) + 4;
        final end = text.lastIndexOf('\r\n--');
        uploads[field('session-id')]!.addAll(ask.body!.sublist(start, end));
        return _json({'index': int.parse(field('index'))});
      }
      if (command == 'update-profile-photo') {
        profile['photoId'] = 'account-photo';
        return HttpAnswer(204, Uint8List(0));
      }
      if (command == 'update-team-photo') {
        teams.firstWhere((team) => team['id'] == field('team-id'))['photoId'] =
            'team-photo';
        return HttpAnswer(204, Uint8List(0));
      }
      final file = addFile(
        utf8.decode(latin1.encode(field('name'))),
        project: field('project-id'),
      );
      final answer = jsonEncode(
        missing.isEmpty
            ? [file['id']]
            : {
                'fileIds': [file['id']],
                'resolution': {
                  '${file['id']}': {
                    'id': file['id'],
                    'name': file['name'],
                    'done': [
                      {'id': 'old', 'name': 'Icons'},
                    ],
                    'pending': missing,
                  },
                },
              },
      );
      return HttpAnswer(200, utf8.encode('event: end\ndata: $answer\n\n'));
    }
    final body = asJson(jsonDecode(utf8.decode(ask.body!)))!;
    asks.add((command, body));
    if (command == failing) {
      failing = null;
      return HttpAnswer(
        400,
        utf8.encode(
          jsonEncode({'code': reason, 'hint': ?hint, 'details': details}),
        ),
      );
    }
    final id = '${body['id']}';
    final team = '${body['teamId']}';
    HttpAnswer done() => HttpAnswer(204, Uint8List(0));
    if (_people(command, body) ?? _ownAccount(command, body)
        case final answer?) {
      return _json(answer);
    }
    switch (command) {
      case 'get-teams':
        return _json(teams);
      case 'get-unread-comment-threads':
        return _json([
          for (final thread in threads)
            if (thread['teamId'] == team) thread,
        ]);
      case 'mark-all-threads-as-read':
        final seen = body['threads'] as List<Object?>;
        threads.removeWhere((thread) => seen.contains(thread['id']));
        return done();
      case 'get-projects':
        return _json([
          for (final project in projects)
            if (project['teamId'] == team) _shown(project),
        ]);
      case 'get-all-projects':
        return _json([
          for (final project in projects)
            if (project['deletedAt'] == null)
              {
                ...project,
                'teamName': teams.firstWhere(
                  (team) => team['id'] == project['teamId'],
                )['name'],
                'isDefaultTeam': project['teamId'] == own,
              },
        ]);
      case 'get-team-recent-files':
        return _json([..._living((file) => _teamOf(file) == team)]);
      case 'get-project-files':
        return _json([
          ..._living((file) => file['projectId'] == body['projectId']),
        ]);
      case 'get-team-shared-files':
        return _json([
          for (final file in _living(
            (file) => _teamOf(file) == team && file['isShared'] == true,
          ))
            {
              ...file,
              'librarySummary': {
                'components': {
                  'count': 3,
                  'sample': [
                    {'id': 'button', 'name': 'Button'},
                    {'id': 'field', 'name': 'Field'},
                  ],
                },
                'colors': {
                  'count': 1,
                  'sample': [
                    {'name': 'Brand', 'color': '#7b2ff7', 'opacity': 1},
                  ],
                },
                'typographies': {'count': 0, 'sample': <Object>[]},
              },
            },
        ]);
      case 'search-files':
        final words = '${body['searchTerm']}'.toLowerCase();
        return _json([
          for (final file in _living(
            (file) =>
                _teamOf(file) == team &&
                '${file['name']}'.toLowerCase().contains(words),
          ))
            {...file, 'mediaId': file['thumbnailId']}
              ..remove('thumbnailId')
              ..remove('vern'),
        ]);
      case 'get-team-deleted-files':
        return _json([
          for (final file in files)
            if (_teamOf(file) == team &&
                (file['deletedAt'] != null ||
                    project('${file['projectId']}')['deletedAt'] != null))
              {...file, 'willBeDeletedAt': file['deletedAt']},
        ]);
      case 'create-project':
        return _json(
          _shown(addProject(newId(), '${body['name']}', team: team)),
        );
      case 'rename-project':
        project(id)['name'] = body['name'];
        return done();
      case 'duplicate-project':
        final from = project('${body['projectId']}');
        final copy = addProject(
          newId(),
          '${body['name']}',
          team: '${from['teamId']}',
        );
        for (final file in [
          ..._living((file) => file['projectId'] == from['id']),
        ]) {
          addFile('${file['name']}', project: '${copy['id']}');
        }
        return _json(_shown(copy));
      case 'move-project':
        project('${body['projectId']}')['teamId'] = team;
        return done();
      case 'update-project-pin':
        project(id)['isPinned'] = body['isPinned'];
        return done();
      case 'delete-project':
        project(id)['deletedAt'] = _soon;
        return done();
      case 'create-file':
        return _json(
          addFile('${body['name']}', project: '${body['projectId']}'),
        );
      case 'rename-file':
        files.firstWhere((file) => file['id'] == id)['name'] = body['name'];
        return done();
      case 'duplicate-file':
        final from = files.firstWhere((file) => file['id'] == body['fileId']);
        return _json(
          addFile('${body['name']}', project: '${from['projectId']}'),
        );
      case 'move-files':
        for (final file in files) {
          if (asStringList(body['ids']).contains(file['id'])) {
            file['projectId'] = body['projectId'];
          }
        }
        return done();
      case 'delete-file':
        files.firstWhere((file) => file['id'] == id)['deletedAt'] = _soon;
        return done();
      case 'set-file-shared':
        files.firstWhere((file) => file['id'] == id)['isShared'] =
            body['isShared'];
        return done();
      case 'get-font-variants':
        return _json([
          for (final font in fonts)
            if (font['teamId'] == team) font,
        ]);
      case 'create-upload-session':
        final session = newId();
        uploads[session] = [];
        return _json({'sessionId': session});
      case 'create-font-variant':
        final file = newId();
        final sessions = asJson(body['uploads'])!;
        assets[file] = Uint8List.fromList(uploads[sessions.values.first]!);
        return _json(
          addFont(
            '${body['fontFamily']}',
            body['fontWeight'] as int,
            team: team,
            fontId: '${body['fontId']}',
            italic: body['fontStyle'] == 'italic',
            name: body['variantName'] as String?,
            file: file,
          ),
        );
      case 'update-font':
        for (final font in fonts) {
          if (font['fontId'] == id) font['fontFamily'] = body['name'];
        }
        return done();
      case 'delete-font':
        fonts.removeWhere((font) => font['fontId'] == id);
        return done();
      case 'link-file-to-library':
        return done();
      case 'download-font' || 'download-font-family':
        assets['download'] = Uint8List.fromList(utf8.encode(command));
        return _json({'id': 'download', 'name': 'House.zip'});
      case 'delete-font-variant':
        fonts.removeWhere((font) => font['id'] == id);
        return done();
      case 'get-library-file-references':
        return _json([
          for (final name in users[body['fileId']] ?? const <String>[])
            {'id': name, 'name': name},
        ]);
      case 'restore-deleted-team-files' || 'permanently-delete-team-files':
        final ids = asStringList(body['ids']);
        if (command.startsWith('perm')) {
          files.removeWhere((file) => ids.contains(file['id']));
        } else {
          for (final file in files) {
            if (!ids.contains(file['id'])) continue;
            file.remove('deletedAt');
            project('${file['projectId']}').remove('deletedAt');
          }
        }
        return HttpAnswer(200, utf8.encode('event: end\ndata: {}\n\n'));
      default:
        return HttpAnswer(404, utf8.encode('{"code":"not-found"}'));
    }
  }
}
