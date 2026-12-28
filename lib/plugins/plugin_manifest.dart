import 'dart:convert';

import '../format/json_utils.dart';
import '../l10n/l10n.dart';

/// What a plugin says about itself, after `parse-manifest` in Penpot.
class PluginManifest {
  const PluginManifest({
    required this.id,
    required this.url,
    required this.version,
    required this.name,
    required this.host,
    required this.code,
    required this.permissions,
    this.description = '',
    this.icon = '',
  });

  /// Reads [source], which was at [url]. If the plugin existed already, it
  /// keeps its identifier from [known], its data is stored under it.
  ///
  /// Throws a [PluginProblem] if it does not fit.
  factory PluginManifest.parse(
    Uri url,
    String source, {
    required String Function() newId,
    Iterable<PluginManifest> known = const [],
  }) {
    final Object? json;
    try {
      json = jsonDecode(source);
    } on FormatException {
      throw PluginProblem.invalid;
    }
    final map = asJson(json);
    final version = map?['version'] ?? 1;
    final name = map?['name'];
    final code = map?['code'];
    final description = map?['description'] ?? '';
    final icon = map?['icon'] ?? '';
    final permissions = map?['permissions'] ?? const <Object>[];
    if (name is! String ||
        name.trim().isEmpty ||
        name.length > 500 ||
        code is! String ||
        code.length > 500 ||
        description is! String ||
        description.length > 4096 ||
        icon is! String ||
        icon.length > 500 ||
        version is! int ||
        (version != 1 && version != 2) ||
        permissions is! List ||
        !permissions.every(_known.contains)) {
      throw PluginProblem.invalid;
    }
    final granted = {
      for (final permission in permissions) ...[
        '$permission',
        // Whoever may write may read too.
        if ('$permission'.endsWith(':write'))
          '$permission'.replaceFirst(':write', ':read'),
      ],
    };
    if (map?['scope'] == 'global' || granted.any(_global.contains)) {
      throw PluginProblem.global;
    }
    // Version 1 counts from the root of the server, version 2 from the folder.
    final host = version == 1 ? url.resolve('/') : url.resolve('.');
    final old = known
        .where((other) => other.name == name && other.host == host)
        .firstOrNull;
    return PluginManifest(
      id: old?.id ?? newId(),
      url: url,
      version: version,
      name: name,
      description: description,
      host: host,
      code: code,
      icon: icon,
      permissions: granted,
    );
  }

  static PluginManifest? fromJson(Json json) {
    final url = Uri.tryParse('${json['url']}');
    final host = Uri.tryParse('${json['host']}');
    if (url == null || host == null || json['id'] is! String) return null;
    return PluginManifest(
      id: '${json['id']}',
      url: url,
      version: doubleOr(json['version'], 1).toInt(),
      name: '${json['name']}',
      description: '${json['description'] ?? ''}',
      host: host,
      code: '${json['code']}',
      icon: '${json['icon'] ?? ''}',
      permissions: {...asStringList(json['permissions'])},
    );
  }

  static const Set<String> _global = {
    'allow:global',
    'manage:projects',
    'manage:teams',
    'manage:delete',
  };

  static const Set<String> _known = {
    'content:read',
    'content:write',
    'library:read',
    'library:write',
    'comment:read',
    'comment:write',
    'clipboard:read',
    'clipboard:write',
    'user:read',
    'allow:downloads',
    'allow:localstorage',
    ..._global,
  };

  final String id;
  final Uri url;
  final int version;
  final String name;
  final String description;

  /// From where code, icon and window can be found.
  final Uri host;
  final String code;
  final String icon;
  final Set<String> permissions;

  bool may(String permission) => permissions.contains(permission);

  /// Whether it can change something in the file.
  bool get edits => may('content:write') || may('library:write');

  Uri get codeUrl => host.resolve(code);
  Uri? get iconUrl => icon.isEmpty ? null : host.resolve(icon);

  Json toJson() => {
    'id': id,
    'url': '$url',
    'version': version,
    'name': name,
    'description': description,
    'host': '$host',
    'code': code,
    'icon': icon,
    'permissions': [...permissions]..sort(),
  };

  /// Whether [other] says the same.
  bool isSame(PluginManifest other) => sameJson(toJson(), other.toJson());

  /// Address for the window. [url] may be incomplete, the appearance of the app
  /// is added as `theme`.
  Uri windowUrl(String url, {required String theme}) {
    final target = host.resolve(url);
    final query = {'theme': theme, ...target.queryParameters};
    if (version == 1) return target.replace(queryParameters: query);
    final bare = Uri(
      scheme: target.scheme,
      userInfo: target.userInfo,
      host: target.host,
      port: target.port,
      path: target.path,
    );
    return Uri.parse('$bare#/?${Uri(queryParameters: query).query}');
  }

  /// Address for what someone enters. If the file is missing at the end,
  /// `manifest.json` is meant.
  static Uri? addressOf(String text) {
    final typed = text.trim();
    final uri = Uri.tryParse(typed);
    if (uri == null ||
        !(uri.isScheme('http') || uri.isScheme('https')) ||
        uri.host.isEmpty) {
      return null;
    }
    if (uri.path.endsWith('.json')) return uri;
    final path = uri.path.endsWith('/') ? uri.path : '${uri.path}/';
    return uri.replace(path: '${path}manifest.json');
  }
}

/// Why it does not work with a plugin, in Penpot's words.
enum PluginProblem implements Exception {
  url("The plugin doesn't exist or the URL is not correct."),
  invalid('The plugin manifest is incorrect.'),
  global(
    'This plugin wants to work outside a file, that is not possible here.',
  ),
  unreachable('The plugin cannot be reached right now.');

  const PluginProblem(this._message);

  final String _message;
  String get message => tr(_message);
}
