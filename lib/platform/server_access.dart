import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:path_provider/path_provider.dart';

import '../format/json_utils.dart';
import '../l10n/l10n.dart';
import '../online/accounts.dart';
import '../online/penpot_client.dart';
import 'desktop_window.dart';

/// Sends requests with `dart:io`.
///
/// If the server redirects to another computer, for example to a file storage,
/// `HttpClient` leaves out the token.
Future<HttpAnswer> sendOverNetwork(HttpAsk ask) async {
  final client = HttpClient()..connectionTimeout = const Duration(seconds: 20);
  try {
    final request = await client.openUrl(ask.method, ask.uri);
    ask.headers.forEach(request.headers.set);
    if (ask.body case final body?) {
      request
        ..contentLength = body.length
        ..add(body);
    }
    final response = await request.close();
    final bytes = BytesBuilder(copy: false);
    await response.forEach(bytes.add);
    return HttpAnswer(
      response.statusCode,
      bytes.takeBytes(),
      cookies: [
        // `response.cookies` fails with values that do not follow the rules.
        for (final cookie in response.headers['set-cookie'] ?? const <String>[])
          cookie.split(';').first.trim(),
      ],
    );
  } on HandshakeException {
    // In a hotel or on a train, this comes until someone has signed in there.
    throw ServerUnreachable(tr("The server's certificate is not valid."));
  } on SocketException {
    throw ServerUnreachable();
  } on HttpException catch (error) {
    throw ServerUnreachable(
      tr('The connection was lost: {0}', [error.message]),
    );
  } finally {
    client.close();
  }
}

/// Opens a WebSocket.
Future<LiveChannel> openLiveChannel(
  Uri uri,
  Map<String, String> headers,
) async => _SocketChannel(
  await WebSocket.connect(
    '$uri',
    headers: headers,
  ).timeout(const Duration(seconds: 20)),
);

class _SocketChannel implements LiveChannel {
  _SocketChannel(this._socket);

  final WebSocket _socket;

  @override
  late final Stream<String> messages = _socket
      .where((message) => message is String)
      .cast<String>();

  @override
  void send(String text) {
    if (_socket.readyState == WebSocket.open) _socket.add(text);
  }

  @override
  Future<void> close() async {
    // If the other side does not answer, `dart:io` waits for a long time
    // otherwise.
    await _socket.close().timeout(
      const Duration(seconds: 2),
      onTimeout: () => null,
    );
  }
}

/// Where this device keeps logins.
LoginStore get deviceLoginStore =>
    !kIsWeb && defaultTargetPlatform == TargetPlatform.iOS
    ? const KeychainLoginStore()
    : const FileLoginStore();

/// Stores the logins in the keychain of the iPad. Its counterpart is in
/// `ios/Runner/AppDelegate.swift`.
///
/// The keychain outlives the app. So an empty file marks that they belong to
/// this installation, and whoever installs the app anew starts without them.
class KeychainLoginStore implements LoginStore {
  const KeychainLoginStore({Future<File> Function()? mark}) : _given = mark;

  static const MethodChannel channel = MethodChannel('punktir/keychain');

  final Future<File> Function()? _given;
  Future<File> _mark() => (_given ?? FileLoginStore._file)();

  @override
  Future<List<ServerLogin>?> read() async {
    if (!(await _mark()).existsSync()) return const [];
    try {
      final text = await channel.invokeMethod<String>('read');
      return text == null ? const [] : loginsFrom(jsonDecode(text));
    } on PlatformException catch (error) {
      // After a restart, before someone has unlocked the iPad.
      debugPrint('Keychain: ${error.message}');
      return null;
    } on FormatException {
      return null;
    }
  }

  @override
  Future<void> write(List<ServerLogin> logins) async {
    await channel.invokeMethod<void>(
      'write',
      logins.isEmpty ? null : jsonEncode(jsonOfLogins(logins)),
    );
    final mark = await _mark();
    if (logins.isEmpty) {
      if (mark.existsSync()) await mark.delete();
    } else {
      await mark.create(recursive: true);
      // Earlier versions had the logins in there.
      await mark.writeAsString('', flush: true);
    }
    DesktopWindow.wrote('penpot-server.json');
  }
}

/// Stores the logins as a file in the data folder of the app.
///
/// The one used last is at the top like the only one in earlier versions, the
/// rest is under `others`. This way both can read it.
class FileLoginStore implements LoginStore {
  const FileLoginStore();

  static Future<File> _file() async => File(
    '${(await getApplicationSupportDirectory()).path}/penpot-server.json',
  );

  @override
  Future<List<ServerLogin>?> read() async {
    final file = await _file();
    if (!await file.exists()) return const [];
    try {
      return loginsFrom(jsonDecode(await file.readAsString()));
    } on FormatException {
      return null;
    }
  }

  @override
  Future<void> write(List<ServerLogin> logins) async {
    final file = await _file();
    if (logins.isEmpty) {
      if (await file.exists()) await file.delete();
      return;
    }
    await file.create(recursive: true);
    // First the permissions, then the content: on multi-user systems, others
    // should not be able to read the token at any time.
    if (Platform.isMacOS || Platform.isLinux) {
      await Process.run('chmod', ['600', file.path]);
    }
    await file.writeAsString(jsonEncode(jsonOfLogins(logins)), flush: true);
  }
}

/// Reads what [jsonOfLogins] has written, or an earlier version.
List<ServerLogin> loginsFrom(Object? content) {
  final json = asJson(content);
  return [
    for (final entry in [?json, ...asJsonList(json?['others'])])
      if (entry case {
        'server': final String server,
        'token': final String token,
      })
        (
          server: server,
          token: token,
          isSession: entry['session'] == true,
          id: '${entry['id'] ?? ''}',
          name: '${entry['name'] ?? ''}',
          email: '${entry['email'] ?? ''}',
        ),
  ];
}

Json jsonOfLogins(List<ServerLogin> logins) {
  Json entry(ServerLogin login) => {
    'server': login.server,
    'token': login.token,
    if (login.isSession) 'session': true,
    if (login.id.isNotEmpty) 'id': login.id,
    if (login.name.isNotEmpty) 'name': login.name,
    if (login.email.isNotEmpty) 'email': login.email,
  };
  return {
    ...entry(logins.first),
    if (logins.length > 1)
      'others': [for (final login in logins.skip(1)) entry(login)],
  };
}
