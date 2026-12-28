import 'dart:convert';

import '../format/json_utils.dart';

/// Content of a tool result: text or image.
typedef ToolContent = Json;

ToolContent textContent(String text) => {'type': 'text', 'text': text};

ToolContent imageContent(List<int> png) => {
  'type': 'image',
  'data': base64Encode(png),
  'mimeType': 'image/png',
};

/// Error that the model can read and fix with other values.
class ToolError implements Exception {
  const ToolError(this.message);

  final String message;

  @override
  String toString() => message;
}

class McpTool {
  const McpTool({
    required this.name,
    required this.title,
    required this.description,
    required this.properties,
    required this.run,
    this.required = const [],
    this.readOnly = false,
    this.destructive = false,
  });

  final String name;
  final String title;
  final String description;

  /// JSON schema per argument.
  final Json properties;
  final List<String> required;
  final bool readOnly;
  final bool destructive;
  final Future<List<ToolContent>> Function(Json arguments) run;

  Json toJson() => {
    'name': name,
    'title': title,
    'description': description,
    'inputSchema': {
      'type': 'object',
      'properties': properties,
      if (required.isNotEmpty) 'required': required,
      'additionalProperties': false,
    },
    'annotations': {
      'readOnlyHint': readOnly,
      if (!readOnly) 'destructiveHint': destructive,
      'openWorldHint': false,
    },
  };
}

/// Answer to the HTTP server. Without [body] it stays empty.
class McpReply {
  const McpReply(this.status, [this.body]);

  final int status;
  final Json? body;
}

/// Model Context Protocol, independent of the transport.
///
/// Speaks the sessionless version 2026-07-28 and, for older clients, the
/// versions with `initialize` too. The server does not hand out sessions in any
/// of them, so every answer only depends on its request.
class McpProtocol {
  McpProtocol({
    required this.serverName,
    required this.serverVersion,
    required this.instructions,
    required this.tools,
  });

  static const String modern = '2026-07-28';
  static const List<String> legacy = ['2025-11-25', '2025-06-18', '2025-03-26'];

  final String serverName;
  final String serverVersion;

  /// Hints for the model on how to use the tools.
  final String instructions;

  /// Asked with every request, they belong to the tab in front.
  final List<McpTool> Function() tools;

  static const String _meta = 'io.modelcontextprotocol/';

  Json get _serverInfo => {'name': serverName, 'version': serverVersion};

  /// Answers a POST. [headers] with names in lower case.
  Future<McpReply> handle(Map<String, String> headers, String body) async {
    final Object? message;
    try {
      message = jsonDecode(body);
    } on FormatException {
      return _error(400, null, -32700, 'Parse error');
    }
    final request = asJson(message);
    final method = request?['method'];
    if (request == null || request['jsonrpc'] != '2.0' || method is! String) {
      return _error(400, null, -32600, 'Invalid Request');
    }
    if (!request.containsKey('id')) return const McpReply(202);
    final Object? id = request['id'];
    if (id == null || (id is! String && id is! num)) {
      return _error(400, null, -32600, 'Invalid Request');
    }

    final params = asJson(request['params']) ?? const {};
    final meta = asJson(params['_meta']) ?? const {};
    final header = headers['mcp-protocol-version'];
    final declared = meta['${_meta}protocolVersion'];
    final isModern =
        declared != null || (header != null && !legacy.contains(header));
    if (!isModern) return _legacy(id, method, params);

    final problem = _checkModern(
      headers,
      method,
      params,
      meta,
      header,
      declared,
    );
    if (problem != null) {
      return _error(400, id, problem.code, problem.message, data: problem.data);
    }
    final Json result;
    switch (method) {
      case 'server/discover':
        result = {
          'supportedVersions': const [modern, ...legacy],
          'capabilities': const {'tools': <String, dynamic>{}},
          'instructions': instructions,
          'ttlMs': 0,
          'cacheScope': 'private',
        };
      case 'tools/list':
        result = {'tools': _list, 'ttlMs': 0, 'cacheScope': 'private'};
      case 'tools/call':
        final outcome = await _call(params);
        if (outcome == null) {
          return _error(400, id, -32602, 'Unknown tool: ${params['name']}');
        }
        result = outcome;
      default:
        return _error(404, id, -32601, 'Method not found: $method');
    }
    return McpReply(200, {
      'jsonrpc': '2.0',
      'id': id,
      'result': {
        'resultType': 'complete',
        ...result,
        '_meta': {'${_meta}serverInfo': _serverInfo},
      },
    });
  }

  /// Headers and body have to say the same, otherwise the request is not valid.
  ({int code, String message, Json? data})? _checkModern(
    Map<String, String> headers,
    String method,
    Json params,
    Json meta,
    String? header,
    Object? declared,
  ) {
    const mismatch = -32020;
    if (header == null) {
      return (
        code: mismatch,
        message: 'Missing header: MCP-Protocol-Version',
        data: null,
      );
    }
    if (declared != null && declared != header) {
      return (
        code: mismatch,
        message:
            'Header mismatch: MCP-Protocol-Version is $header, body says $declared',
        data: null,
      );
    }
    if (header != modern) {
      return (
        code: -32022,
        message: 'Unsupported protocol version',
        data: {
          'supported': const [modern, ...legacy],
          'requested': header,
        },
      );
    }
    if (headers['mcp-method'] != method) {
      return (
        code: mismatch,
        message:
            'Header mismatch: Mcp-Method is ${headers['mcp-method']}, body says $method',
        data: null,
      );
    }
    if (method == 'tools/call') {
      final name = _decoded(headers['mcp-name']);
      if (name != params['name']) {
        return (
          code: mismatch,
          message:
              'Header mismatch: Mcp-Name is $name, body says ${params['name']}',
          data: null,
        );
      }
    }
    if (declared == null || meta['${_meta}clientCapabilities'] is! Map) {
      return (
        code: -32602,
        message: 'Missing request metadata in params._meta',
        data: null,
      );
    }
    return null;
  }

  /// Values that cannot be printed are in the header as `=?base64?…?=`.
  static String? _decoded(String? header) {
    if (header == null ||
        !header.startsWith('=?base64?') ||
        !header.endsWith('?=')) {
      return header;
    }
    try {
      return utf8.decode(base64Decode(header.substring(9, header.length - 2)));
    } on FormatException {
      return null;
    }
  }

  Future<McpReply> _legacy(Object id, String method, Json params) async {
    final Json result;
    switch (method) {
      case 'initialize':
        final wanted = params['protocolVersion'];
        result = {
          'protocolVersion': legacy.contains(wanted) ? wanted : legacy.first,
          'capabilities': const {'tools': <String, dynamic>{}},
          'serverInfo': _serverInfo,
          'instructions': instructions,
        };
      case 'ping':
        result = const {};
      case 'tools/list':
        result = {'tools': _list};
      case 'tools/call':
        final outcome = await _call(params);
        if (outcome == null) {
          return _error(200, id, -32602, 'Unknown tool: ${params['name']}');
        }
        result = outcome;
      default:
        return _error(200, id, -32601, 'Method not found: $method');
    }
    return McpReply(200, {'jsonrpc': '2.0', 'id': id, 'result': result});
  }

  List<Json> get _list => [for (final tool in tools()) tool.toJson()];

  /// `null` if the tool does not exist.
  Future<Json?> _call(Json params) async {
    final tool = tools()
        .where((tool) => tool.name == params['name'])
        .firstOrNull;
    if (tool == null) return null;
    final arguments = asJson(params['arguments']) ?? const {};
    try {
      final unknown = arguments.keys.where(
        (key) => !tool.properties.containsKey(key),
      );
      if (unknown.isNotEmpty) {
        throw ToolError(
          'Unknown argument: ${unknown.join(', ')}. Allowed: ${tool.properties.keys.join(', ')}.',
        );
      }
      final missing = tool.required.where((key) => arguments[key] == null);
      if (missing.isNotEmpty) {
        throw ToolError('Missing argument: ${missing.join(', ')}.');
      }
      return {'content': await tool.run(arguments), 'isError': false};
    } on ToolError catch (error) {
      return {
        'content': [textContent(error.message)],
        'isError': true,
      };
    } on Object catch (error) {
      // The state before is restored, the model can try it differently.
      return {
        'content': [textContent('Internal error: $error')],
        'isError': true,
      };
    }
  }

  static McpReply _error(
    int status,
    Object? id,
    int code,
    String message, {
    Json? data,
  }) => McpReply(status, {
    'jsonrpc': '2.0',
    'id': ?id,
    'error': {'code': code, 'message': message, 'data': ?data},
  });
}
