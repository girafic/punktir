import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math';
import 'dart:typed_data';

import 'package:flutter/foundation.dart';
import 'package:path_provider/path_provider.dart';

import '../l10n/l10n.dart';
import 'gate.dart';
import 'protocol.dart';

/// The port is fixed, so only one window at a time can have the connection.
class McpPortTaken implements Exception {
  const McpPortTaken();

  @override
  String toString() => tr('Another window or app already uses port {0}.', [
    McpServer.port,
  ]);
}

/// HTTP server for the Model Context Protocol, only on 127.0.0.1 and only as
/// long as someone turns it on.
class McpServer extends ChangeNotifier {
  McpServer(this.protocol);

  /// Fixed, so that a connection stays valid once it is set up.
  static const int port = 41414;
  static const int _maxBody = 16 * 1024 * 1024;

  final McpProtocol protocol;

  HttpServer? _http;
  String? _token;

  /// Requests one after the other, so that two changes do not overtake each
  /// other.
  Future<void> _queue = Future.value();

  static bool get isSupported =>
      !kIsWeb && (Platform.isMacOS || Platform.isWindows || Platform.isLinux);

  bool get isRunning => _http != null;

  /// Has been turned on since the program started, even if it is off now.
  bool get isInUse => _isInUse;
  bool _isInUse = false;

  String get url => 'http://127.0.0.1:$port/mcp';

  /// For setting it up in Claude Code. The name can be chosen freely there.
  String get command =>
      'claude mcp add --transport http editor $url --header "Authorization: Bearer $_token"';

  Future<void> start() async {
    if (_http != null) return;
    final token = _token ??= await _loadToken();
    final HttpServer http;
    try {
      http = await HttpServer.bind(InternetAddress.loopbackIPv4, port);
    } on SocketException {
      throw const McpPortTaken();
    }
    _http = http;
    _isInUse = true;
    final gate = McpGate(token: token);
    http.listen((request) {
      _queue = _queue.then((_) => _answer(gate, request));
    });
    notifyListeners();
  }

  Future<void> stop() async {
    final http = _http;
    if (http == null) return;
    _http = null;
    notifyListeners();
    await http.close(force: true);
  }

  /// New key, all connections that were set up lose access.
  Future<void> renewToken() async {
    final running = isRunning;
    await stop();
    _token = await _writeToken(_newToken());
    if (running) await start();
    notifyListeners();
  }

  Future<void> _answer(McpGate gate, HttpRequest request) async {
    final response = request.response;
    try {
      final headers = <String, String>{};
      request.headers.forEach(
        (name, values) => headers[name.toLowerCase()] = values.join(', '),
      );
      final reply =
          gate.check(
            method: request.method,
            path: request.uri.path,
            port: port,
            headers: headers,
          ) ??
          await _handle(headers, request);
      response.statusCode = reply.status;
      if (reply.status == HttpStatus.methodNotAllowed) {
        response.headers.set('Allow', 'POST');
      }
      if (reply.status == HttpStatus.unauthorized) {
        response.headers.set('WWW-Authenticate', 'Bearer');
      }
      if (reply.body case final body?) {
        response.headers.contentType = ContentType.json;
        response.add(utf8.encode(jsonEncode(body)));
      }
    } on Object catch (error, stack) {
      debugPrintStack(stackTrace: stack, label: 'MCP: $error');
      response.statusCode = HttpStatus.internalServerError;
    } finally {
      try {
        await response.close();
      } on Object {
        // The client has hung up, then there is nobody to notify.
      }
    }
  }

  Future<McpReply> _handle(
    Map<String, String> headers,
    HttpRequest request,
  ) async {
    final body = BytesBuilder(copy: false);
    await for (final chunk in request) {
      body.add(chunk);
      if (body.length > _maxBody) {
        return const McpReply(HttpStatus.requestEntityTooLarge);
      }
    }
    return protocol.handle(
      headers,
      utf8.decode(body.takeBytes(), allowMalformed: true),
    );
  }

  // --- Keys ---------------------------------------------------------------

  static Future<File> _tokenFile() async =>
      File('${(await getApplicationSupportDirectory()).path}/mcp-token');

  static Future<String> _loadToken() async {
    final file = await _tokenFile();
    if (await file.exists()) {
      final saved = (await file.readAsString()).trim();
      if (saved.length >= 32) return saved;
    }
    return _writeToken(_newToken());
  }

  static Future<String> _writeToken(String token) async {
    final file = await _tokenFile();
    await file.parent.create(recursive: true);
    await file.writeAsString(token, flush: true);
    // On multi-user systems nobody else should read it.
    if (!Platform.isWindows) await Process.run('chmod', ['600', file.path]);
    return token;
  }

  static String _newToken() {
    final random = Random.secure();
    return [
      for (var i = 0; i < 32; i++)
        random.nextInt(256).toRadixString(16).padLeft(2, '0'),
    ].join();
  }

  @override
  void dispose() {
    unawaited(stop());
    super.dispose();
  }
}
