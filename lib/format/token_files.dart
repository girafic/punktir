import 'dart:convert';
import 'dart:typed_data';

import 'package:archive/archive.dart';

import '../l10n/l10n.dart';
import '../model/color_space.dart';
import '../model/tokens.dart';
import 'json_utils.dart';
import 'penpot_package.dart';
import 'token_store.dart';

/// Tokens from one or several JSON files and what was left out.
class TokenImport {
  const TokenImport(this.library, this.skipped);

  final TokenLibrary library;

  /// Reason → tokens that are missing because of it.
  final Map<String, List<String>> skipped;

  int get count => library.sets.fold(0, (sum, set) => sum + set.tokens.length);
}

/// JSON files in a ZIP by their path.
Map<String, String> tokenFilesIn(Uint8List zip) {
  final Archive archive;
  try {
    archive = ZipDecoder().decodeBytes(zip);
  } on Object {
    throw PenpotFormatException(tr('The ZIP archive cannot be read.'));
  }
  // A Penpot file is a ZIP too, full of JSON about pages and shapes.
  if (archive.findFile('manifest.json') != null) return _tokensInPenpot(zip);
  final files = {
    for (final file in archive.files)
      if (file.isFile && _isTokenFile(file.name))
        file.name: utf8.decode(file.content, allowMalformed: true),
  };
  if (files.isEmpty) {
    throw PenpotFormatException(
      tr('There are no JSON files in the ZIP archive.'),
    );
  }
  return files;
}

Map<String, String> _tokensInPenpot(Uint8List bytes) {
  final document = PenpotPackage.decode(bytes);
  for (final id in {for (final page in document.pages) page.fileId}) {
    final library = TokenStore(document, id).library;
    if (!library.isEmpty) return {'tokens.json': tokenFileOf(library)};
  }
  throw PenpotFormatException(
    tr('There are no design tokens in this Penpot file.'),
  );
}

/// Next to every file in a ZIP, macOS puts a second one with data for itself.
bool _isTokenFile(String path) =>
    path.toLowerCase().endsWith('.json') &&
    !path.startsWith('__MACOSX/') &&
    !path.split('/').last.startsWith('.');

/// Reads design tokens from [files], the content of JSON files by path.
///
/// The same versions as in Penpot are understood: DTCG, the older files of
/// Tokens Studio without `$`, everything in one file or one per set. Throws a
/// [PenpotFormatException] if there are no tokens in it.
TokenImport readTokenFiles(
  Map<String, String> files, {
  required String Function() newId,
}) {
  final reader = _Reader(newId);
  final paths = _named([
    for (final path in files.keys)
      if (_isTokenFile(path)) path,
  ]);
  final documents = <String, Object?>{};
  for (final MapEntry(key: path, value: name) in paths.entries) {
    try {
      documents[name] = jsonDecode(files[path]!.replaceFirst('\uFEFF', ''));
    } on FormatException {
      if (paths.length == 1) {
        throw PenpotFormatException(tr('“{0}” is not valid JSON.', [path]));
      }
      reader.skip(tr('Not valid JSON'), path);
    }
  }
  final Json json;
  if (documents.length != 1) {
    json = reader.sets(documents);
  } else {
    final MapEntry(key: name, value: content) = documents.entries.single;
    final single = asJson(content) ?? const {};
    json = single.containsKey(r'$themes') || single.containsKey(r'$metadata')
        ? reader.sets(single)
        : reader.sets({name: content});
  }
  final result = TokenImport(TokenLibrary(json), reader.skipped);
  if (result.count == 0 && result.library.themes.isEmpty) {
    final reasons = reader.skipped.keys.join(', ');
    throw PenpotFormatException(
      tr(
        'No tokens, sets or themes were found in this file.{0}',
        [reasons.isEmpty ? '' : ' ($reasons)'],
      ),
    );
  }
  return result;
}

/// Path → name of the set. If all files are in the same folder, that one does
/// not count.
Map<String, String> _named(List<String> paths) {
  final parts = [for (final path in paths) path.split('/')];
  var common = 0;
  while (parts.isNotEmpty &&
      parts.every(
        (p) => p.length > common + 1 && p[common] == parts.first[common],
      )) {
    common++;
  }
  return {
    for (final (i, path) in paths.indexed)
      path: parts[i]
          .skip(common)
          .join('/')
          .replaceFirst(RegExp(r'\.json$', caseSensitive: false), ''),
  };
}

/// A token whose kind can still be missing.
typedef _Entry = ({Json node, Object value, String? type});

/// Corresponds to `tokenscript.document.read` and `document->tokens-lib` in
/// Penpot.
class _Reader {
  _Reader(this.newId);

  final String Function() newId;
  final Map<String, List<String>> skipped = {};

  void skip(String reason, String what) =>
      skipped.putIfAbsent(reason, () => []).add(what);

  /// [document] has the sets on the first level, plus `$themes` and
  /// `$metadata`. The same comes back in Penpot's notation.
  Json sets(Map<String, Object?> document) {
    final meta = asJson(document[r'$metadata']) ?? const {};
    final present = {
      for (final MapEntry(:key, :value) in document.entries)
        if (!key.startsWith(r'$')) key: ?asJson(value),
    };
    final order = {
      ..._names(meta['tokenSetOrder']).where(present.containsKey),
      ...present.keys,
    };
    final read = {
      for (final name in order)
        _setName(name): _tokensIn(
          present[name]!,
          order.length > 1 ? '${_setName(name)}: ' : '',
        ),
    };
    final types = <String, _Entry>{for (final tokens in read.values) ...tokens};
    final sets = {
      for (final MapEntry(:key, :value) in read.entries)
        key: TokenLibrary.treeOf(
          _written(value, types, read.length > 1 ? '$key: ' : ''),
        ),
    };
    final themes = _themes(document[r'$themes'], sets.keys.toSet());
    return {
      ...sets,
      r'$themes': themes,
      r'$metadata': _activation(meta, sets.keys.toList(), themes),
    };
  }

  /// Some files have an empty object instead of an empty list.
  static List<String> _names(Object? value) => [
    if (value is List)
      for (final item in value)
        if (item is String) item,
  ];

  static String _setName(String name) => [
    for (final part in name.split('/'))
      if (part.trim().isNotEmpty) part.trim(),
  ].join('/');

  // --- Tree -----------------------------------------------------------------

  /// DTCG wants `$value`, before that the fields were called `value` and
  /// `type`. But a group can also have tokens of that name.
  static bool _isToken(Json node) {
    if (node.containsKey(r'$value')) return true;
    if (node.containsKey(r'$ref') &&
        node.keys.every((key) => key.startsWith(r'$'))) {
      return true;
    }
    return node['type'] is String &&
        node.containsKey('value') &&
        !(asJson(node['value'])?.containsKey(r'$value') ?? false);
  }

  /// [prefix] names the set if there are several.
  Map<String, _Entry> _tokensIn(Json tree, String prefix) {
    final result = <String, _Entry>{};
    void add(String path, Json node, String? type) {
      final own = node[r'$type'] ?? node['type'];
      final Object? raw = node.containsKey(r'$value')
          ? node[r'$value']
          : node.containsKey(r'$ref')
          ? _pointed(node[r'$ref'])
          : node['value'];
      final kind = own is String ? own : type;
      final value = raw == null ? null : _value(TokenType.of(kind), raw);
      if (!TokenLibrary.isTokenName(path)) {
        return skip(
          tr('Characters that are not allowed in the name'),
          '$prefix$path',
        );
      }
      if (value == null) {
        return skip(tr('Value cannot be read'), '$prefix$path');
      }
      result[path] = (node: node, value: value, type: kind);
    }

    void visit(Json node, String path, String? type) {
      final own = node[r'$type'];
      final inherited = own is String ? own : type;
      for (final MapEntry(:key, :value) in node.entries) {
        final child = asJson(value);
        if (key == r'$root' && child != null && path.isNotEmpty) {
          add(path, child, inherited);
        }
        if (key.startsWith(r'$')) continue;
        final at = path.isEmpty ? key : '$path.$key';
        if (child == null) {
          skip(tr('Value cannot be read'), '$prefix$at');
        } else if (_isToken(child)) {
          add(at, child, inherited);
        } else {
          visit(child, at, inherited);
        }
      }
    }

    visit(_extended(tree, tree, const {}), '', null);
    return result;
  }

  /// Fills in what a group takes from another one with `$extends`. What it has
  /// itself takes precedence.
  static Json _extended(Json tree, Json node, Set<String> open) {
    final pointer = node[r'$extends'] ?? node[r'$ref'];
    final target = pointer is! String
        ? null
        : pointer.startsWith('#')
        ? _pointed(pointer)
        : pointer;
    final name = target?.replaceAll(RegExp('[{}]'), '').trim();
    var result = node;
    if (name != null && !open.contains(name)) {
      Object? base = tree;
      for (final part in name.split('.')) {
        base = asJson(base)?[part];
      }
      if (asJson(base) case final group? when !_isToken(group)) {
        result = _merged(_extended(tree, group, {...open, name}), node);
      }
    }
    return {
      for (final MapEntry(:key, :value) in result.entries)
        if (key != r'$extends')
          key: switch (asJson(value)) {
            final child? when !key.startsWith(r'$') && !_isToken(child) =>
              _extended(tree, child, open),
            _ => value,
          },
    };
  }

  static Json _merged(Json base, Json own) => {
    ...base,
    for (final MapEntry(:key, :value) in own.entries)
      key: switch ((asJson(base[key]), asJson(value))) {
        (final a?, final b?) when !_isToken(a) && !_isToken(b) => _merged(a, b),
        _ => value,
      },
  };

  /// `#/colors/blue` and `#/colors/blue/$value` mean `{colors.blue}`.
  static String? _pointed(Object? pointer) {
    if (pointer is! String) return null;
    final match = RegExp(r'^#/(.+?)(?:/\$value)?$').firstMatch(pointer);
    if (match == null) return null;
    final parts = [
      for (final part in match[1]!.split('/'))
        part.replaceAll('~1', '/').replaceAll('~0', '~'),
    ];
    return parts.any((p) => p.startsWith(r'$') || p.contains(RegExp('[.{}]')))
        ? null
        : '{${parts.join('.')}}';
  }

  // --- Values ---------------------------------------------------------------

  Object? _value(TokenType? type, Object raw) => switch (type) {
    TokenType.shadow => _shadows(raw),
    TokenType.typography => _typography(raw),
    TokenType.fontFamily => _families(raw),
    _ => _plain(raw),
  };

  /// Translates the objects from DTCG 2025.10: `{value: 16, unit: "px"}`
  /// becomes `16px`, a color with a color space becomes hex. `null` if
  /// something does not work.
  static Object? _plain(Object? raw) {
    if (raw is List) {
      final items = [for (final item in raw) _plain(item)];
      return items.contains(null) ? null : items;
    }
    final map = asJson(raw);
    if (map == null) return raw;
    if (map.containsKey(r'$ref')) return _pointed(map[r'$ref']);
    if (map.length == 2 && map['value'] is num && map['unit'] is String) {
      return '${numberText((map['value'] as num).toDouble(), digits: 6)}'
          '${map['unit']}';
    }
    if (map['colorSpace'] is String && map['components'] is List) {
      return _color(map);
    }
    final result = <String, Object>{};
    for (final MapEntry(:key, :value) in map.entries) {
      final read = _plain(value);
      if (read == null) return null;
      result[key] = read;
    }
    return result;
  }

  static String? _color(Json map) {
    final alpha = map['alpha'] ?? 1;
    if (alpha is! num || alpha < 0 || alpha > 1) return null;
    final components = map['components'] as List;
    // The hex value beside it is meant for programs that do not know the color
    // space.
    var color = parseHexColor(map['hex']);
    if (color == null &&
        components.length == 3 &&
        components.every((c) => c is num || c == 'none')) {
      final [a, b, c] = [
        for (final c in components) c is num ? c.toDouble() : 0.0,
      ];
      color = colorIn('${map['colorSpace']}', a, b, c);
    }
    if (color == null) return null;
    final hex = hexOf(color);
    return alpha == 1
        ? hex
        : '$hex${(alpha * 255).round().toRadixString(16).padLeft(2, '0')}';
  }

  /// Always as a list and with the names from DTCG.
  static Object? _shadows(Object raw) {
    if (raw is String) return raw;
    final result = <Object>[];
    for (final item in raw is List ? raw : [raw]) {
      final map = asJson(item);
      if (map == null) {
        if (item is! String) return null;
        result.add(item);
        continue;
      }
      if (map.containsKey(r'$ref')) {
        final reference = _pointed(map[r'$ref']);
        if (reference == null) return null;
        result.add(reference);
        continue;
      }
      final shadow = <String, Object>{};
      for (final (key, old) in const [
        ('offsetX', 'x'),
        ('offsetY', 'y'),
        ('blur', 'blur'),
        ('spread', 'spread'),
        ('color', 'color'),
      ]) {
        final value = map[key] ?? map[old];
        if (value == null) continue;
        final read = _plain(value);
        if (read == null) return null;
        shadow[key] = read;
      }
      final inset = map['inset'];
      shadow['inset'] = switch (inset) {
        true || 'true' => true,
        false || 'false' => false,
        _ => (map['type'] ?? map[r'$type']) == 'innerShadow',
      };
      result.add(shadow);
    }
    return result;
  }

  static Object? _typography(Object raw) {
    if (raw is String) return raw;
    final map = asJson(raw);
    if (map == null) return null;
    if (map.containsKey(r'$ref')) return _pointed(map[r'$ref']);
    final result = <String, Object>{};
    for (final MapEntry(key: part, value: aliases) in typographyParts.entries) {
      final value = [part, ...aliases].map((k) => map[k]).nonNulls.firstOrNull;
      if (value == null) continue;
      final read = part == 'fontFamilies' ? _families(value) : _plain(value);
      if (read == null) return null;
      result[part] = read;
    }
    return result;
  }

  static Object? _families(Object raw) {
    if (raw is! String) return _plain(raw);
    if (raw.contains('{')) return raw;
    return [
      for (final name in raw.split(','))
        if (name.trim().isNotEmpty)
          name.trim().replaceAll(RegExp('^["\']|["\']\$'), ''),
    ];
  }

  /// The tokens of a set the way Penpot writes them. Without a kind of its own,
  /// that of the token the value refers to counts.
  Map<String, Json> _written(
    Map<String, _Entry> tokens,
    Map<String, _Entry> all,
    String prefix,
  ) {
    String? typeOf(_Entry entry, Set<String> seen) {
      if (entry.type case final type?) return type;
      final value = entry.value;
      if (value is! String) return null;
      final match = tokenReference.matchAsPrefix(value.trim());
      if (match == null || match.end != value.trim().length) return null;
      final name = match[1]!.trim();
      final next = all[name];
      return next == null || !seen.add(name) ? null : typeOf(next, seen);
    }

    final result = <String, Json>{};
    for (final MapEntry(key: name, value: entry) in tokens.entries) {
      final where = '$prefix$name';
      final type = typeOf(entry, {name});
      if (type == null) {
        skip(tr('No type given'), where);
        continue;
      }
      final known = TokenType.knownName(type);
      if (known == null) {
        skip(tr('Type “{0}” does not exist in Penpot', [type]), where);
        continue;
      }
      // Only now the kind is certain, and the notation depends on it.
      final value = entry.type == null
          ? _value(TokenType.of(type), entry.value) ?? entry.value
          : entry.value;
      final node = entry.node;
      final description = node[r'$description'] ?? node['description'];
      result[name] = {
        r'$value': value,
        r'$type': known,
        r'$description': description is String ? description : '',
        for (final key in const [r'$extensions', r'$deprecated'])
          if (node[key] != null) key: node[key],
      };
    }
    return result;
  }

  // --- Themes ---------------------------------------------------------------

  List<Json> _themes(Object? value, Set<String> sets) => [
    for (final theme in asJsonList(value))
      if (theme['name'] case final String name when name.trim().isNotEmpty)
        {
          'id': theme['id'] is String ? theme['id'] : newId(),
          'name': name,
          'group': theme['group'] is String ? theme['group'] : '',
          'description': theme['description'] is String
              ? theme['description']
              : '',
          'isSource': (theme['isSource'] ?? theme['is-source']) == true,
          'selectedTokenSets': {
            for (final set in _selected(theme['selectedTokenSets']))
              if (sets.contains(set)) set: 'enabled',
          },
        },
  ];

  /// `{name: status}` or `[{id, status}]`.
  static Iterable<String> _selected(Object? value) sync* {
    if (asJson(value) case final map?) {
      for (final MapEntry(:key, :value) in map.entries) {
        if (value == 'enabled' || value == 'source') yield _setName(key);
      }
    }
    for (final item in asJsonList(value)) {
      if (item['status'] == 'enabled' || item['status'] == 'source') {
        yield _setName('${item['id']}');
      }
    }
  }

  /// If the file does not say what is active, the first theme of every group is
  /// active, or all sets if there are no themes. In Penpot nothing would be
  /// active then, and the import would look as if it had failed.
  static Json _activation(Json meta, List<String> sets, List<Json> themes) {
    final isSaid =
        meta.containsKey('activeThemes') || meta.containsKey('activeSets');
    final paths = {
      for (final theme in themes) '${theme['group']}/${theme['name']}': theme,
    };
    final active = <String, String>{};
    for (final path in isSaid ? _names(meta['activeThemes']) : paths.keys) {
      final theme = paths[path];
      if (theme == null) continue;
      final group = '${theme['group']}';
      // Only one of a group is active: the last one according to the file.
      if (isSaid || !active.containsKey(group)) active[group] = path;
    }
    return {
      'tokenSetOrder': sets,
      'activeThemes': active.values.toList(),
      'activeSets': active.isNotEmpty
          ? [
              for (final set in sets)
                if (active.values.any(
                  (path) => asJson(
                    paths[path]!['selectedTokenSets'],
                  )!.containsKey(set),
                ))
                  set,
            ]
          : isSaid
          ? [
              for (final set in _names(meta['activeSets']).map(_setName))
                if (sets.contains(set)) set,
            ]
          : themes.isEmpty
          ? sets
          : const <String>[],
    };
  }
}

/// [library] as readable JSON, everything in one file.
String tokenFileOf(TokenLibrary library) => _json(library.complete.json);

/// [library] as a ZIP with one file per set, plus themes and metadata.
Uint8List tokenZipOf(TokenLibrary library) {
  final archive = Archive();
  library.files.forEach((name, content) {
    archive.addFile(ArchiveFile.bytes(name, utf8.encode(_json(content))));
  });
  return ZipEncoder().encodeBytes(archive);
}

String _json(Object value) => const JsonEncoder.withIndent('  ').convert(value);
