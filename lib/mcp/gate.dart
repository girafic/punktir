import 'protocol.dart';

/// Checks whether a request may reach the protocol at all.
///
/// The server only listens on this computer. But every web page in the browser
/// gets there too, so host, origin and a key count.
class McpGate {
  const McpGate({required this.token, this.path = '/mcp'});

  final String token;
  final String path;

  /// Answer if the request may not go on, otherwise `null`. [headers] with
  /// names in lower case.
  McpReply? check({
    required String method,
    required String path,
    required int port,
    required Map<String, String> headers,
  }) {
    // If a foreign name points to 127.0.0.1, it is found here.
    if (!_isLocal(headers['host'], port)) return _refused(403, 'Unknown host');
    final origin = headers['origin'];
    if (origin != null) {
      final uri = Uri.tryParse(origin);
      if (uri == null || !_names.contains(uri.host)) {
        return _refused(403, 'Origin not allowed');
      }
    }
    if (path != this.path) return _refused(404, 'Not found');
    if (!_same(headers['authorization'], 'Bearer $token')) {
      return _refused(401, 'Missing or wrong token');
    }
    // There are no streams and sessions, so no GET and DELETE either.
    if (method != 'POST') return _refused(405, 'Method not allowed');
    if (!(headers['content-type'] ?? '').startsWith('application/json')) {
      return _refused(415, 'Content-Type must be application/json');
    }
    return null;
  }

  static const Set<String> _names = {'127.0.0.1', 'localhost', '[::1]', '::1'};

  static bool _isLocal(String? host, int port) =>
      host != null && _names.any((name) => host == '$name:$port');

  /// Takes the same time no matter how much of it is right already.
  static bool _same(String? given, String expected) {
    if (given == null || given.length != expected.length) return false;
    var difference = 0;
    for (var i = 0; i < expected.length; i++) {
      difference |= given.codeUnitAt(i) ^ expected.codeUnitAt(i);
    }
    return difference == 0;
  }

  static McpReply _refused(int status, String message) => McpReply(status, {
    'jsonrpc': '2.0',
    'error': {'code': -32000, 'message': message},
  });
}
