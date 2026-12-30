import 'dart:convert';
import 'dart:typed_data';

import '../format/json_utils.dart';
import '../format/transit.dart';
import '../l10n/l10n.dart';
import 'imports.dart';
import 'token_changes.dart';
import 'webhooks.dart';

/// Request to the server, without reference to an HTTP library.
class HttpAsk {
  const HttpAsk(this.method, this.uri, {this.headers = const {}, this.body});

  final String method;
  final Uri uri;
  final Map<String, String> headers;
  final Uint8List? body;
}

class HttpAnswer {
  const HttpAnswer(this.status, this.body, {this.cookies = const []});

  final int status;
  final Uint8List body;

  /// What the server sets as a cookie, each as `name=value`.
  final List<String> cookies;

  String get text => utf8.decode(body, allowMalformed: true);
}

typedef HttpSend = Future<HttpAnswer> Function(HttpAsk ask);

/// Open connection through which the server sends things by itself.
abstract interface class LiveChannel {
  /// Ends when the connection is closed.
  Stream<String> get messages;

  void send(String text);

  Future<void> close();
}

/// Opens such a connection.
typedef LiveOpen =
    Future<LiveChannel> Function(Uri uri, Map<String, String> headers);

/// Error with a text that can be shown to the user.
class PenpotServerException implements Exception {
  const PenpotServerException(this.message);

  final String message;

  @override
  String toString() => message;
}

/// Penpot has not answered. It can work later.
class ServerUnreachable extends PenpotServerException {
  ServerUnreachable([String? reason])
    : super(reason ?? tr('The server cannot be reached. Are you connected?'));
}

/// The server does not accept the login any more.
class LoginRefused extends PenpotServerException {
  const LoginRefused(super.message);
}

/// The file on the server is no longer the one the changes are based on.
class RemoteConflict extends PenpotServerException {
  RemoteConflict()
    : super(
        tr(
          'The file has been changed on the server in the meantime. '
          'Everything there stays as it is.',
        ),
      );
}

/// The editor cannot save something in the file this way, or the server does
/// not accept it. Trying again does not help.
class RemoteRefusal extends PenpotServerException {
  const RemoteRefusal(super.message);
}

/// The server has checked the changes and taken over none of them.
class RemoteRejection extends RemoteRefusal {
  RemoteRejection(String reason)
    : super(
        tr(
          'The server does not accept the changes ({0}). Everything there '
          'stays as it is.',
          [reason],
        ),
      );
}

/// State of a file. `revn` counts up with every save, `vern` changes when
/// someone restores an earlier version.
typedef FileRevision = ({int revn, int vern});

class RemoteProject {
  const RemoteProject({
    required this.id,
    required this.name,
    required this.team,
    required this.teamId,
  });

  final String id;
  final String name;
  final String team;
  final String teamId;
}

class RemoteFile {
  const RemoteFile({
    required this.id,
    required this.name,
    required this.projectId,
    required this.teamId,
    required this.modified,
    required this.revision,
  });

  final String id;
  final String name;
  final String projectId;
  final String teamId;
  final DateTime? modified;

  /// State at the time of listing.
  final FileRevision revision;
}

/// Shared file of a team that others can use as a library.
class SharedLibrary {
  const SharedLibrary({
    required this.id,
    required this.name,
    required this.components,
    required this.colors,
    required this.typographies,
    required this.tokens,
    required this.tokenSets,
    required this.tokenThemes,
    required this.uses,
  });

  final String id;
  final String name;
  final int components;
  final int colors;
  final int typographies;
  final int tokens;
  final int tokenSets;
  final int tokenThemes;

  /// Libraries that it uses itself.
  final Set<String> uses;
}

/// Library used by a file, the way the server keeps it.
class LibraryLink {
  const LibraryLink({
    required this.id,
    required this.name,
    required this.revision,
    required this.modified,
    required this.synced,
    required this.isIndirect,
  });

  final String id;
  final String name;
  final FileRevision revision;
  final DateTime? modified;

  /// When the file last took it over.
  final DateTime? synced;

  /// Only added through another library.
  final bool isIndirect;
}

/// Talks to a Penpot server, logged in with an access token or with a session
/// like the browser has.
///
/// Files come and go as `.penpot`, through the same commands as export and
/// import in Penpot. Both answer with an event stream whose last event carries
/// the result. Only [update] changes something in an existing file, with single
/// changes, the way Penpot saves itself.
class PenpotClient {
  PenpotClient({
    required this.server,
    required String token,
    required HttpSend send,
    this.isSession = false,
    this.open,
    this.onRenewed,
  }) : _token = token,
       _send = send;

  /// Logs in with email and password. Only the session is kept.
  static Future<PenpotClient> login({
    required Uri server,
    required String email,
    required String password,
    required HttpSend send,
    LiveOpen? open,
  }) async {
    final guest = PenpotClient(server: server, token: '', send: send);
    final answer = await guest._call(
      () => guest._post('login-with-password', {
        'email': email,
        'password': password,
      }),
    );
    if (answer.status >= 400) {
      final reason = _refusals.entries
          .where((entry) => answer.text.contains(entry.key))
          .firstOrNull;
      if (reason != null) throw PenpotServerException(reason.value);
    }
    guest._json(answer);
    final session = _sessionIn(answer.cookies);
    if (session == null) {
      throw PenpotServerException(tr('The server did not open a session.'));
    }
    return PenpotClient(
      server: server,
      token: session,
      send: send,
      isSession: true,
      open: open,
    );
  }

  static Map<String, String> get _refusals => {
    'wrong-credentials': tr('Email or password is incorrect.'),
    'account-without-password': tr(
      'This account has no password, you probably sign in with Google or '
      'GitHub. Use an access token instead.',
    ),
    'login-disabled': tr(
      'This server does not allow signing in with a password. Use an '
      'access token instead.',
    ),
    'profile-blocked': tr('This account is blocked.'),
    'account-locked': tr(
      'Too many failed attempts, the account is locked for a while.',
    ),
    'params-validation': tr('Please enter a valid email address.'),
  };

  /// Penpot calls the cookie `auth-token`, on own servers this can be changed.
  /// What starts with two underscores is set by Cloudflare.
  static String? _sessionIn(List<String> cookies) =>
      cookies.where((cookie) => cookie.startsWith('auth-token=')).firstOrNull ??
      cookies
          .where((cookie) => !cookie.startsWith('_') && !cookie.endsWith('='))
          .firstOrNull;

  /// Address without the path of the interface, for example
  /// `https://design.penpot.app/`.
  final Uri server;

  /// Access token or the cookie of the session.
  String get token => _token;
  String _token;
  final HttpSend _send;

  /// Whether the login is a session. Penpot only allows a live connection with
  /// that.
  final bool isSession;
  final LiveOpen? open;

  /// The server extends sessions and hands out a new cookie then.
  void Function(String token)? onRenewed;

  /// Another window has got a new one for the same login.
  void takeToken(String token) => _token = token;

  bool get isLive => isSession && open != null;

  /// Connection through which Penpot reports what others do in a file.
  /// [session] identifies this app, the same as when saving.
  Future<LiveChannel> connectLive(String session) => open!(
    server
        .resolve('ws/notifications')
        .replace(
          scheme: server.scheme == 'http' ? 'ws' : 'wss',
          queryParameters: {'session-id': session},
        ),
    {'cookie': _token},
  );

  /// Ends a session on the server too.
  Future<void> logout() async {
    if (isSession) await ask('logout');
  }

  /// Whether the server does not know today's address of the interface.
  bool _isOld = false;
  bool _isSettled = false;

  /// Checks an address that was entered.
  ///
  /// Without encryption it only works on this computer and in the home network,
  /// otherwise anybody along the way could read the token.
  static Uri parseServer(String input) {
    var text = input.trim();
    if (!text.contains('://')) text = 'https://$text';
    final uri = Uri.tryParse(text);
    if (uri == null ||
        uri.host.isEmpty ||
        !const ['http', 'https'].contains(uri.scheme)) {
      throw PenpotServerException(tr('This is not a server address.'));
    }
    if (uri.scheme == 'http' && !_isPrivate(uri.host)) {
      throw PenpotServerException(
        tr(
          'This address is not encrypted, the token could be read on the way. '
          'Please use https.',
        ),
      );
    }
    // When copied from the browser, the path of the interface is often still
    // attached.
    final path = uri.path.endsWith('/') ? uri.path : '${uri.path}/';
    return Uri(
      scheme: uri.scheme,
      host: uri.host,
      port: uri.hasPort ? uri.port : null,
      path: path,
    );
  }

  static bool _isPrivate(String host) {
    if (host == 'localhost' || host == '::1' || host.endsWith('.local')) {
      return true;
    }
    final parts = [for (final part in host.split('.')) int.tryParse(part)];
    if (parts.length != 4 || parts.contains(null)) return false;
    final a = parts[0]!;
    final b = parts[1]!;
    return a == 127 ||
        a == 10 ||
        (a == 192 && b == 168) ||
        (a == 172 && b >= 16 && b < 32);
  }

  /// `api/rpc/command` only exists for old programs any more. In front of
  /// design.penpot.app, Cloudflare stops everything there that is no browser.
  ///
  /// The header asks for JSON. With `?_fmt=json`, Penpot rejects commands that
  /// do not tolerate foreign values, such as uploading.
  Uri _endpoint(String command) => server.resolve(
    '${_isOld ? 'api/rpc/command' : 'api/main/methods'}/$command',
  );

  /// Sends a command. If a server does not know today's address, the old one is
  /// used from then on.
  Future<HttpAnswer> _call(HttpAsk Function() ask) async {
    final answer = await _send(ask());
    if (isSession) _renew(answer.cookies);
    // If only the file is missing, the answer says so.
    if (_isSettled ||
        answer.status != 404 ||
        answer.text.contains('not-found')) {
      _isSettled = true;
      return answer;
    }
    _isOld = true;
    final second = await _send(ask());
    _isSettled = _isOld = second.status >= 200 && second.status < 300;
    return _isOld ? second : answer;
  }

  void _renew(List<String> cookies) {
    final name = _token.split('=').first;
    for (final cookie in cookies) {
      if (cookie == _token ||
          cookie == '$name=' ||
          !cookie.startsWith('$name=')) {
        continue;
      }
      _token = cookie;
      onRenewed?.call(cookie);
    }
  }

  Map<String, String> get _headers => {
    if (isSession)
      'cookie': _token
    else if (_token.isNotEmpty)
      'authorization': tr('Token {0}', [_token]),
    'accept': 'application/json',
    'x-client': 'punktir',
  };

  // --- Reading ------------------------------------------------------------

  String get _expired => isSession
      ? tr('Your session has expired. Please sign in again.')
      : tr('The access token is not valid (any more).');

  /// Name of the account. Fails if the login is not valid.
  Future<String> account() async => (await whoAmI()).name;

  /// Whose login this is. Fails if it is not valid.
  Future<({String id, String name, String email})> whoAmI() async {
    final profile = asJson(await ask('get-profile')) ?? const {};
    // Without a valid login, an empty profile comes instead of an error.
    final id = '${profile['id'] ?? ''}';
    if (id.isEmpty || id.startsWith('00000000-0000-0000-0000')) {
      throw LoginRefused(_expired);
    }
    return (
      id: id,
      name: '${profile['fullname'] ?? profile['email'] ?? tr('Unknown')}',
      email: '${profile['email'] ?? ''}',
    );
  }

  /// Projects in which the account may write, across all teams.
  Future<List<RemoteProject>> projects() async => [
    for (final json in asJsonList(await ask('get-all-projects')))
      RemoteProject(
        id: '${json['id']}',
        name: json['isDefault'] == true
            ? tr('Drafts')
            : '${json['name'] ?? ''}',
        team: json['isDefaultTeam'] == true
            ? tr('Personal Projects')
            : '${json['teamName'] ?? ''}',
        teamId: '${json['teamId'] ?? ''}',
      ),
  ];

  Future<List<RemoteFile>> files(RemoteProject project) =>
      _filesIn(project.id, project.teamId);

  Future<List<RemoteFile>> _filesIn(String projectId, String teamId) async => [
    for (final json in asJsonList(
      await ask('get-project-files', {'projectId': projectId}),
    ))
      RemoteFile(
        id: '${json['id']}',
        name: '${json['name'] ?? tr('Untitled')}',
        projectId: projectId,
        teamId: teamId,
        modified: DateTime.tryParse('${json['modifiedAt']}'),
        revision: (
          revn: doubleOr(json['revn'], 0).toInt(),
          vern: doubleOr(json['vern'], 0).toInt(),
        ),
      ),
  ];

  /// Current state of [file] on the server.
  Future<FileRevision> revisionOf(RemoteFile file) async {
    for (final now in await _filesIn(file.projectId, file.teamId)) {
      if (now.id == file.id) return now.revision;
    }
    throw PenpotServerException(
      tr(
        'The file is no longer in its place on the server. It may have been '
        'deleted or moved to another project.',
      ),
    );
  }

  /// What Penpot sends along when logging in, so that pages come as a reference
  /// and not in full size.
  static const List<String> _features = [
    'fdata/objects-map',
    'fdata/pointer-map',
    'fdata/shape-data-type',
    'fdata/path-data',
    'components/v2',
    'styles/v2',
    'layout/grid',
    'plugins/runtime',
    'tokens/numeric-input',
    'design-tokens/v1',
    'text-editor/v2',
    'render-wasm/v1',
    'variants/v1',
  ];

  /// Identifiers of the design tokens of a file. They are only included in
  /// Transit, in JSON Penpot outputs the tokens as in the export.
  Future<RemoteTokens> tokensOf(String fileId) async {
    final data = asJson((await _fileInTransit(fileId))?['~:data']);
    if (data == null) {
      throw PenpotServerException(
        tr('The server does not provide the design tokens.'),
      );
    }
    return RemoteTokens.fromTransit(data['~:tokens-lib']);
  }

  /// What plugins have stored with the file itself. This is missing in every
  /// export too, although Penpot would accept it when importing.
  Future<Json> pluginDataOf(String fileId) async {
    // The names should stay as they are.
    String plain(Object? text) => '$text'.replaceFirst(RegExp('^~:?'), '');
    final data = asJson((await _fileInTransit(fileId))?['~:data']);
    return {
      for (final MapEntry(:key, :value)
          in (asJson(data?['~:plugin-data']) ?? const {}).entries)
        plain(key): {
          for (final MapEntry(:key, :value)
              in (asJson(value) ?? const {}).entries)
            plain(key): plain(value),
        },
    };
  }

  Future<Json?> _fileInTransit(String fileId) async =>
      asJson(_json(await _transit('get-file', {'id': fileId})));

  /// Asks for a file in Transit. Only then the server also names what is in no
  /// export.
  Future<HttpAnswer> _transit(String command, Json params) async {
    Future<HttpAnswer> ask(Json params) => _call(
      () => _post(
        command,
        params,
        query: 'transit_verbose',
        accept: 'application/transit+json',
      ),
    );
    final answer = await ask({...params, 'features': _features});
    // If the server can do more than we can, the file comes in one piece.
    return answer.text.contains('feature-not-supported') ? ask(params) : answer;
  }

  /// Everything that Penpot's viewer needs of a file, unread.
  Future<String> viewerInTransit(String fileId) async {
    final answer = await _transit('get-view-only-bundle', {'fileId': fileId});
    _check(answer);
    return answer.text;
  }

  /// The same for the version [id] of a file, unread.
  Future<String> versionInTransit(String fileId, String id) async {
    final answer = await _transit('get-file-snapshot', {
      'fileId': fileId,
      'id': id,
    });
    _check(answer);
    return answer.text;
  }

  /// The page from which the thumbnail of a file is made, unread.
  Future<String> thumbnailInTransit(String fileId) async {
    final answer = await _transit('get-file-data-for-thumbnail', {
      'fileId': fileId,
      'stripFramesWithThumbnails': false,
    });
    _check(answer);
    return answer.text;
  }

  // --- Libraries ----------------------------------------------------------

  /// All shared files of a team with shapes of some components, unread.
  Future<String> librariesInTransit(String teamId) async {
    final answer = await _transit('get-team-shared-files', {'teamId': teamId});
    _check(answer);
    return answer.text;
  }

  /// All shared files of a team.
  Future<List<SharedLibrary>> sharedLibraries(String teamId) async {
    int count(Object? value) =>
        doubleOr(value is Map ? value['count'] : value, 0).toInt();
    final result = <SharedLibrary>[];
    for (final json in asJsonList(
      await ask('get-team-shared-files', {'teamId': teamId}),
    )) {
      final summary = asJson(json['librarySummary']) ?? const {};
      result.add(
        SharedLibrary(
          id: '${json['id']}',
          name: '${json['name'] ?? tr('Untitled')}',
          components: count(summary['components']),
          colors: count(summary['colors']),
          typographies: count(summary['typographies']),
          tokens: count(summary['tokensCount']),
          tokenSets: count(summary['tokenSetsCount']),
          tokenThemes: count(summary['tokenThemesCount']),
          uses: asStringList(json['libraryFileIds']).toSet(),
        ),
      );
    }
    return result
      ..sort((a, b) => a.name.toLowerCase().compareTo(b.name.toLowerCase()));
  }

  /// Libraries of the file [fileId], including those of its libraries.
  Future<List<LibraryLink>> librariesOf(String fileId) async => [
    for (final json in asJsonList(
      await ask('get-file-libraries', {'fileId': fileId}),
    ))
      LibraryLink(
        id: '${json['id']}',
        name: '${json['name'] ?? tr('Untitled')}',
        revision: (
          revn: doubleOr(json['revn'], 0).toInt(),
          vern: doubleOr(json['vern'], 0).toInt(),
        ),
        modified: DateTime.tryParse('${json['modifiedAt']}'),
        synced: DateTime.tryParse('${json['syncedAt']}'),
        isIndirect: json['isIndirect'] == true,
      ),
  ];

  Future<void> linkLibrary(String fileId, String libraryId) async {
    final answer = await _call(
      () => _post('link-file-to-library', {
        'fileId': fileId,
        'libraryId': libraryId,
      }),
    );
    if (answer.text.contains('circular-library-reference')) {
      throw PenpotServerException(
        tr(
          'This library uses the open file itself. They cannot be linked in a '
          'circle.',
        ),
      );
    }
    _check(answer);
  }

  Future<void> unlinkLibrary(String fileId, String libraryId) => ask(
    'unlink-file-from-library',
    {'fileId': fileId, 'libraryId': libraryId},
  );

  /// Publishes a file as a library for the team or takes that back.
  Future<void> share(String fileId, {required bool isShared}) =>
      ask('set-file-shared', {'id': fileId, 'isShared': isShared});

  /// Names of the files that use [fileId] as a library.
  Future<List<String>> usersOf(String fileId) async => [
    for (final json in asJsonList(
      await ask('get-library-file-references', {'fileId': fileId}),
    ))
      '${json['name'] ?? tr('Untitled')}',
  ];

  /// Records that the file has the current state of the library.
  Future<void> markSynced(String fileId, String libraryId) => ask(
    'update-file-library-sync-status',
    {'fileId': fileId, 'libraryId': libraryId},
  );

  /// Updates from libraries up to [until] should no longer be offered to
  /// anyone.
  Future<void> ignoreUpdates(String fileId, DateTime until) async => _check(
    await _call(
      () => _post('ignore-file-library-sync-status', {
        'fileId': fileId,
        'date': until.toUtc().toIso8601String(),
      }),
    ),
  );

  /// Up to when updates should no longer be offered.
  Future<DateTime?> ignoredUntil(String fileId) async {
    final value = '${(await _fileInTransit(fileId))?['~:ignore-sync-until']}';
    final match = RegExp(r'^~[mt](.+)$').firstMatch(value);
    final text = match?[1] ?? value;
    final millis = int.tryParse(text);
    return millis == null
        ? DateTime.tryParse(text)
        : DateTime.fromMillisecondsSinceEpoch(millis, isUtc: true);
  }

  /// Address of a page in Penpot, with the boards [boardIds] in view.
  Uri workspace({
    required String teamId,
    required String fileId,
    required String pageId,
    Iterable<String> boardIds = const [],
  }) => server.replace(
    // Newer versions have a different notation, but understand this one.
    fragment: Uri(
      path: '/workspace',
      queryParameters: {
        'team-id': teamId,
        'file-id': fileId,
        'page-id': pageId,
        if (boardIds.isNotEmpty) 'board-id': boardIds,
      },
    ).toString(),
  );

  /// Downloads a file with its libraries as `.penpot`.
  Future<Uint8List> download(String fileId) async {
    final result = await _stream(
      () => _post('export-binfile', {
        'fileId': fileId,
        'includeLibraries': true,
        'embedAssets': false,
      }),
    );
    // The answer names a full address. Behind a proxy it is often a different
    // one than the one entered, and the token must not go to foreign addresses.
    // So only the ID counts.
    final match = RegExp(r'by-id\\?/([0-9a-fA-F-]{36})').firstMatch(result);
    if (match == null) {
      throw PenpotServerException(
        tr('The server does not name a file to download.'),
      );
    }
    final answer = await _send(
      HttpAsk(
        'GET',
        server.resolve('assets/by-id/${match[1]}'),
        headers: _headers,
      ),
    );
    _check(answer);
    return answer.body;
  }

  /// Loads an image, for example that of a profile.
  Future<Uint8List> asset(String id) => _asset('by-id/$id');

  /// Loads an image from a file.
  Future<Uint8List> image(String id) => _asset('by-file-media-id/$id');

  Future<Uint8List> _asset(String path) async {
    final answer = await _send(
      HttpAsk('GET', server.resolve('assets/$path'), headers: _headers),
    );
    _check(answer);
    return answer.body;
  }

  // --- Writing ------------------------------------------------------------

  /// The same as [import], returns only the identifiers.
  Future<List<String>> upload({
    required String projectId,
    required String name,
    required Uint8List bytes,
  }) async =>
      (await import(projectId: projectId, name: name, bytes: bytes)).ids;

  /// Creates [bytes] as a new file [name] in a project. The import in Penpot
  /// never replaces an existing file.
  Future<ImportResult> import({
    required String projectId,
    required String name,
    required Uint8List bytes,
  }) async {
    // Penpot accepts at most 250 characters.
    final result = await _stream(
      () => _form(
        'import-binfile',
        {'name': _short(name), 'project-id': projectId},
        part: 'file',
        fileName: 'import.penpot',
        type: 'application/zip',
        bytes: bytes,
      ),
    );
    try {
      return importResultFrom(readTransit(result));
    } on FormatException {
      return importResultFrom(null);
    }
  }

  /// Keeps the current state of a file as a version that one can go back to.
  /// Returns its identifier.
  Future<String?> createVersion(String fileId, String label) async {
    final answer = await ask('create-file-snapshot', {
      'fileId': fileId,
      'label': label,
    });
    return asJson(answer)?['id'] as String?;
  }

  Future<void> rename(String fileId, String name) =>
      ask('rename-file', {'id': fileId, 'name': _short(name)});

  /// Uploads an image for a file and returns the identifier under which it is
  /// there. The server does not allow one of our own.
  Future<String> uploadImage(
    String fileId, {
    required String name,
    required String type,
    required Uint8List bytes,
  }) async {
    final answer = _json(
      await _call(
        () => _form(
          'upload-file-media-object',
          {'file-id': fileId, 'is-local': 'true', 'name': _short(name)},
          part: 'content',
          fileName: 'image.${type.split('/').last.split('+').first}',
          type: type,
          bytes: bytes,
        ),
      ),
    );
    return switch (asJson(answer)?['id']) {
      final String id => id,
      _ => throw PenpotServerException(
        tr('The server did not accept the image.'),
      ),
    };
  }

  /// Applies [changes] to a file that was at the state [revision]. The server
  /// checks the result and takes over all or nothing.
  ///
  /// `revn` is the new number. `isShared` means that someone else has saved
  /// since then too. The server merges both, the new state is unknown here
  /// then.
  Future<({int revn, bool isShared})> update(
    String fileId, {
    required String session,
    required FileRevision revision,
    required List<Json> changes,
  }) async {
    final answer = await _call(
      () => _post('update-file', {
        'id': fileId,
        'sessionId': session,
        'revn': revision.revn,
        'vern': revision.vern,
        'changes': changes,
      }),
    );
    if (answer.status >= 400 &&
        RegExp('(?:revn|vern)-conflict').hasMatch(answer.text)) {
      throw RemoteConflict();
    }
    if (answer.status == 400) throw RemoteRejection(_reason(answer.text));
    final json = asJson(_json(answer)) ?? const {};
    if (json['rejected'] case final rejected?) {
      throw RemoteRejection(_reason(jsonEncode(rejected)));
    }
    return (
      revn: revision.revn + 1,
      isShared:
          json['revn'] != revision.revn ||
          asJsonList(json['lagged']).any((it) => it['sessionId'] != session),
    );
  }

  static String _short(String name) =>
      name.length > 250 ? name.substring(0, 250) : name;

  // --- Connection ---------------------------------------------------------

  HttpAsk _post(String command, Json params, {String? query, String? accept}) =>
      HttpAsk(
        'POST',
        _endpoint(command).replace(query: query),
        headers: {
          ..._headers,
          'accept': ?accept,
          'content-type': 'application/json',
        },
        body: utf8.encode(jsonEncode(params)),
      );

  /// Form with a file in it, the way a browser sends it.
  HttpAsk _form(
    String command,
    Map<String, String> fields, {
    required String part,
    required String fileName,
    required String type,
    required Uint8List bytes,
  }) {
    const boundary = 'punktir-7f3a9c51e0b24d68';
    final body = BytesBuilder(copy: false);
    void text(String value) => body.add(utf8.encode(value));
    for (final MapEntry(:key, :value) in fields.entries) {
      text(
        '--$boundary\r\nContent-Disposition: form-data; name="$key"\r\n'
        'Content-Type: text/plain; charset=utf-8\r\n\r\n$value\r\n',
      );
    }
    text(
      '--$boundary\r\nContent-Disposition: form-data; name="$part"; filename="$fileName"\r\n'
      'Content-Type: $type\r\n\r\n',
    );
    body.add(bytes);
    text('\r\n--$boundary--\r\n');
    return HttpAsk(
      'POST',
      _endpoint(command),
      headers: {
        ..._headers,
        'content-type': 'multipart/form-data; boundary=$boundary',
      },
      body: body.takeBytes(),
    );
  }

  /// Sends a file as a form.
  Future<void> submit(
    String command,
    Map<String, String> fields, {
    required String part,
    required String fileName,
    required String type,
    required Uint8List bytes,
  }) async => _check(
    await _call(
      () => _form(
        command,
        fields,
        part: part,
        fileName: fileName,
        type: type,
        bytes: bytes,
      ),
    ),
  );

  /// Sends a command and returns the answer as JSON.
  Future<Object?> ask(String command, [Json params = const {}]) async =>
      _json(await _call(() => _post(command, params)));

  Object? _json(HttpAnswer answer) {
    _check(answer);
    try {
      return answer.body.isEmpty ? null : jsonDecode(answer.text);
    } on FormatException {
      throw PenpotServerException(
        tr('There is no Penpot server at this address.'),
      );
    }
  }

  /// The same for commands that answer with an event stream.
  Future<void> streamed(String command, Json params) =>
      _stream(() => _post(command, params));

  /// Sends [bytes] in pieces and returns the identifier under which a further
  /// command uses them.
  Future<String> uploadInChunks(Uint8List bytes) async {
    const size = 10 * 1024 * 1024;
    final count = (bytes.length / size).ceil();
    final answer = asJson(
      await ask('create-upload-session', {'totalChunks': count}),
    );
    final session = '${answer?['sessionId']}';
    for (var i = 0; i < count; i++) {
      final end = (i + 1) * size;
      _check(
        await _call(
          () => _form(
            'upload-chunk',
            {'session-id': session, 'index': '$i'},
            part: 'content',
            fileName: 'chunk-$i',
            type: 'application/octet-stream',
            bytes: Uint8List.sublistView(
              bytes,
              i * size,
              end < bytes.length ? end : bytes.length,
            ),
          ),
        ),
      );
    }
    return session;
  }

  /// Sends [ask] and returns the data of the event `end`.
  Future<String> _stream(HttpAsk Function() ask) async {
    final answer = await _call(ask);
    _check(answer);
    for (final block in answer.text.replaceAll('\r\n', '\n').split('\n\n')) {
      String? event;
      final data = <String>[];
      for (final line in block.split('\n')) {
        if (line.startsWith('event:')) event = line.substring(6).trim();
        if (line.startsWith('data:')) data.add(line.substring(5).trim());
      }
      if (event == 'error') {
        throw PenpotServerException(_reason(data.join('\n')));
      }
      if (event == 'end') return data.join('\n');
    }
    throw PenpotServerException(
      tr('The connection was lost before the server was done.'),
    );
  }

  /// Page with which Cloudflare answers instead of the server.
  static final _wall = RegExp(
    'cloudflare|just a moment|challenge-platform',
    caseSensitive: false,
  );

  void _check(HttpAnswer answer) {
    final status = answer.status;
    if (status >= 200 && status < 300) return;
    final code = _codeOf(answer.text);
    if (code == 'weak-password') {
      throw PenpotServerException(_weakness(answer.text));
    }
    if (code == 'webhook-validation') {
      throw PenpotServerException(Webhook.reasonOf(_reason(answer.text)));
    }
    if (_reasons[code] case final reason?) throw PenpotServerException(reason);
    // What stands in front of Penpot says so while that one is being updated.
    if (status >= 502 && status <= 504) {
      throw ServerUnreachable(
        tr('Penpot is not available right now. Please try again later.'),
      );
    }
    if (status == 401 || status == 403 && !_wall.hasMatch(answer.text)) {
      throw LoginRefused(
        isSession ? _expired : tr('The server rejects the access token.'),
      );
    }
    throw PenpotServerException(switch (status) {
      403 => tr(
        'Cloudflare blocks the app before Penpot sees it. This has nothing '
        'to do with your login. Please try again a little later.',
      ),
      >= 300 && < 400 => tr(
        'The server redirects. Please enter exactly the address Penpot has '
        'in the browser.',
      ),
      404 => tr(
        'Not found. Is the address correct, and does the file still exist?',
      ),
      413 => tr('The file is too large for the server.'),
      429 => tr('Too many requests, please wait a moment.'),
      _ => tr('The server reports error {0}: {1}', [
        status,
        _reason(answer.text),
      ]),
    });
  }

  /// Errors that Penpot reports in its own words in the browser.
  static Map<String, String> get _reasons => {
    'insufficient-permissions': tr(
      'You do not have permission to do this in this team.',
    ),
    'not-allowed': tr('The server does not allow this account to do that.'),
    'profile-is-muted': tr(
      'Emails to your address bounce, so Penpot does not send any on your '
      'behalf either.',
    ),
    'member-is-muted': tr('Emails from Penpot to this person bounce.'),
    'email-has-permanent-bounces': tr(
      'One of the addresses cannot receive emails.',
    ),
    'email-has-complaints': tr(
      'One of the addresses has reported emails from Penpot as spam.',
    ),
    'email-domain-is-not-allowed': tr(
      'The server does not accept addresses of this domain.',
    ),
    'max-invitations-by-request': tr(
      'Penpot does not accept this many invitations at once.',
    ),
    'max-quote-reached': tr('A limit of the server has been reached.'),
    'cant-promote-to-owner': tr(
      'Only the current owner of the team can make someone else the owner.',
    ),
    'owner-cant-leave-team': tr(
      'The owner of the team has to hand it over before leaving.',
    ),
    'no-enough-members-for-leave': tr(
      'There is nobody else in the team. You can only delete it.',
    ),
    'member-does-not-exist': tr('This person is no longer in the team.'),
    'only-owner-can-delete-team': tr('Only the owner can delete the team.'),
    'old-password-not-match': tr('Old password is incorrect'),
    'email-as-password': tr("You can't use your email as password"),
    'email-already-exists': tr('This email address already has an account.'),
    'owner-teams-with-people': tr(
      "You can't delete your profile. Reassign your teams before proceed.",
    ),
    'webhooks-quote-reached': tr('A limit of the server has been reached.'),
  };

  /// What is missing in a password that the server considers too weak.
  static Map<String, String> get _weaknesses => {
    'too-short': tr('At least 8 characters'),
    'insufficient-digits': tr('a digit'),
    'insufficient-lowercase': tr('a lowercase letter'),
    'insufficient-uppercase': tr('an uppercase letter'),
    'insufficient-special': tr('a special character'),
  };

  static String _weakness(String body) {
    final missing = [
      for (final MapEntry(:key, :value) in _weaknesses.entries)
        if (body.contains('weak-password.$key')) value,
    ];
    return missing.isEmpty
        ? tr('The new password is too weak for the server.')
        : tr('The new password is missing: {0}.', [missing.join(', ')]);
  }

  static String? _codeOf(String body) =>
      RegExp('"(?:~:)?code"\\s*[:,]\\s*"(?:~:)?([^"]+)"').firstMatch(body)?[1];

  /// Hint from an error message, as JSON or in Transit.
  static String _reason(String body) {
    for (final key in const ['hint', 'explain', 'code']) {
      final match = RegExp(
        '"(?:~:)?$key"\\s*[:,]\\s*"(?:~:)?([^"]+)"',
      ).firstMatch(body);
      if (match != null) return match[1]!;
    }
    return tr('no further details');
  }
}
