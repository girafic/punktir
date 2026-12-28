import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

/// A request the way a plugin makes it with `fetch`.
typedef WebAsk = ({
  String method,
  Uri uri,
  Map<String, String> headers,
  List<int>? body,
});

typedef WebAnswer = ({
  int status,
  String reason,
  Uri uri,
  Map<String, String> headers,
  Uint8List body,
});

/// Sends a request to the network, in tests it only pretends to.
typedef WebSend = Future<WebAnswer> Function(WebAsk ask);

/// No plugin accepts more than this at once.
const int _mostBytes = 64 << 20;

Future<WebAnswer> sendToWeb(WebAsk ask) async {
  final client = HttpClient()
    ..connectionTimeout = const Duration(seconds: 15)
    ..userAgent = null;
  try {
    final request = await client.openUrl(ask.method, ask.uri);
    request.followRedirects = ask.method == 'GET' || ask.method == 'HEAD';
    ask.headers.forEach(request.headers.set);
    if (ask.body case final body?) {
      request
        ..contentLength = body.length
        ..add(body);
    }
    final response = await request.close();
    final bytes = BytesBuilder(copy: false);
    await for (final part in response) {
      bytes.add(part);
      if (bytes.length > _mostBytes) {
        throw const HttpException('The response is too large');
      }
    }
    final headers = <String, String>{};
    response.headers.forEach(
      (name, values) => headers[name.toLowerCase()] = values.join(', '),
    );
    return (
      status: response.statusCode,
      reason: response.reasonPhrase,
      uri: response.redirects.isEmpty
          ? ask.uri
          : ask.uri.resolveUri(response.redirects.last.location),
      headers: headers,
      body: bytes.takeBytes(),
    );
  } finally {
    client.close(force: true);
  }
}

/// `fetch` for a plugin that comes from [host].
///
/// The rules of a browser apply: the plugin does not get to see what a foreign
/// server does not explicitly release for others. Otherwise it could look
/// around in the local network.
class PluginNetwork {
  const PluginNetwork(this.host, {this.send = sendToWeb});

  final Uri host;
  final WebSend send;

  static const Set<String> _simpleMethods = {'GET', 'HEAD', 'POST'};
  static const Set<String> _simpleHeaders = {
    'accept',
    'accept-language',
    'content-language',
  };
  static const Set<String> _simpleTypes = {
    'text/plain',
    'application/x-www-form-urlencoded',
    'multipart/form-data',
  };

  /// Headers that a browser does not let anyone set. Penpot never sends
  /// credentials along either.
  static const Set<String> _forbidden = {
    'authorization',
    'connection',
    'content-length',
    'cookie',
    'host',
    'origin',
    'referer',
    'te',
    'trailer',
    'transfer-encoding',
    'upgrade',
    'via',
  };

  Future<WebAnswer> fetch(
    String address, {
    required String method,
    required Map<String, String> headers,
    List<int>? body,
  }) async {
    final uri = host.resolve(address);
    if (!uri.isScheme('http') && !uri.isScheme('https')) {
      throw const FormatException('Failed to fetch');
    }
    final verb = method.toUpperCase();
    final kept = {
      for (final MapEntry(:key, :value) in headers.entries)
        if (key.toLowerCase() case final name
            when !_forbidden.contains(name) && !name.startsWith('sec-'))
          name: value,
    };
    final isForeign = uri.origin != host.origin;
    if (isForeign) {
      final type = kept['content-type']?.split(';').first.trim().toLowerCase();
      final unusual = [
        for (final name in kept.keys)
          if (!_simpleHeaders.contains(name) &&
              (name != 'content-type' || !_simpleTypes.contains(type)))
            name,
      ];
      if (!_simpleMethods.contains(verb) || unusual.isNotEmpty) {
        await _askFirst(uri, verb, unusual);
      }
    }
    final answer = await send((
      method: verb,
      uri: uri,
      headers: {...kept, if (isForeign || verb != 'GET') 'origin': host.origin},
      body: body,
    ));
    if (answer.uri.origin != host.origin) _needAllowed(answer);
    return answer;
  }

  /// Asks before an unusual request whether it is allowed.
  Future<void> _askFirst(Uri uri, String method, List<String> headers) async {
    final answer = await send((
      method: 'OPTIONS',
      uri: uri,
      headers: {
        'origin': host.origin,
        'access-control-request-method': method,
        if (headers.isNotEmpty)
          'access-control-request-headers': headers.join(','),
      },
      body: null,
    ));
    _needAllowed(answer);
    Set<String> listed(String name) => {
      for (final item in (answer.headers[name] ?? '').split(','))
        item.trim().toLowerCase(),
    };
    final methods = listed('access-control-allow-methods');
    final names = listed('access-control-allow-headers');
    if (answer.status < 200 ||
        answer.status > 299 ||
        !(_simpleMethods.contains(method) ||
            methods.contains('*') ||
            methods.contains(method.toLowerCase())) ||
        !(names.contains('*') || headers.every(names.contains))) {
      throw const FormatException('Failed to fetch');
    }
  }

  void _needAllowed(WebAnswer answer) {
    final allowed = answer.headers['access-control-allow-origin'];
    if (allowed != '*' && allowed != host.origin) {
      throw FormatException(
        "Failed to fetch: ${answer.uri.origin} doesn't allow requests from "
        '${host.origin}',
      );
    }
  }

  /// Loads a file that belongs to the plugin itself.
  Future<Uint8List> load(Uri uri) async {
    final answer = await send((
      method: 'GET',
      uri: uri,
      headers: const {},
      body: null,
    ));
    if (answer.status < 200 || answer.status > 299) {
      throw HttpException('${answer.status}', uri: uri);
    }
    return answer.body;
  }

  Future<String> loadText(Uri uri) async =>
      utf8.decode(await load(uri), allowMalformed: true);
}
