import '../editor/shape_factory.dart';
import '../format/json_utils.dart';
import '../format/token_store.dart';
import '../format/transit.dart';
import '../model/document.dart';
import '../model/tokens.dart';

/// Under which identifiers a server keeps the sets, themes and tokens of a
/// file.
///
/// A `.penpot` file only contains names. But Penpot refers to changes and to
/// what is active by the identifier.
class RemoteTokens {
  RemoteTokens({this.sets = const {}, this.themes = const {}});

  /// Reads `tokens-lib` from the answer to `get-file`, written as Transit.
  factory RemoteTokens.fromTransit(Object? raw) {
    final library = asJson(
      transitValue(
        raw,
        // Ordered maps come as a list of pairs.
        onTagged: (tag, value) => tag == 'ordered-map' && value is List
            ? {
                for (final pair in value)
                  if (pair is List && pair.length == 2) '${pair[0]}': pair[1],
              }
            : value,
      ),
    );
    final sets = <String, RemoteTokenSet>{};
    void visit(Json level) {
      for (final node in level.values) {
        final json = asJson(node);
        if (json == null) continue;
        // Folders are maps themselves, sets have an identifier.
        if (json['id'] is! String) {
          visit(json);
          continue;
        }
        sets['${json['name']}'] = RemoteTokenSet(
          '${json['id']}',
          tokens: {
            for (final token in (asJson(json['tokens']) ?? const {}).values)
              if (asJson(token) case final token?)
                '${token['name']}': '${token['id']}',
          },
        );
      }
    }

    visit(asJson(library?['sets']) ?? const {});
    return RemoteTokens(
      sets: sets,
      themes: {
        for (final group in (asJson(library?['themes']) ?? const {}).values)
          for (final theme in (asJson(group) ?? const {}).values)
            if (asJson(theme) case final theme? when theme['id'] != kRootId)
              '${theme['externalId']}': '${theme['id']}',
      },
    );
  }

  /// By name, in the order in which they apply.
  final Map<String, RemoteTokenSet> sets;

  /// Themes by the identifier in the `.penpot` file.
  final Map<String, String> themes;
}

class RemoteTokenSet {
  RemoteTokenSet(this.id, {this.tokens = const {}});

  final String id;

  /// Identifiers of the tokens by name.
  final Map<String, String> tokens;
}

/// What has changed in the design tokens, as changes for `update-file`.
class TokenChanges {
  TokenChanges(PenpotDocument before, PenpotDocument after, this.fileId)
    : _before = TokenStore(before, fileId),
      _after = TokenStore(after, fileId),
      _old = _own(before, fileId),
      _now = _own(after, fileId);

  static TokenLibrary _own(PenpotDocument document, String fileId) =>
      TokenLibrary(document.jsonOf('files/$fileId/tokens.json') ?? const {});

  final String fileId;
  final TokenStore _before;
  final TokenStore _after;

  /// The file's own tokens, even if those of a library currently apply.
  final TokenLibrary _old;
  final TokenLibrary _now;

  late final bool _hasNewTokens = !_old.hasSameTokens(_now);
  late final bool _hasNewSource = _before.sourceId != _after.sourceId;
  late final bool _hasNewStatus = !_sameStatus(
    _before.library.status,
    _after.library.status,
  );

  static bool _sameStatus(Json a, Json b) => a.keys.every((key) {
    final had = {...asStringList(a[key])};
    final has = {...asStringList(b[key])};
    return had.length == has.length && had.containsAll(has);
  });

  bool get isEmpty => !_hasNewTokens && !_hasNewSource && !_hasNewStatus;

  /// Files whose identifiers [run] needs.
  Set<String> get sources => {
    if (_hasNewTokens || _hasNewSource) fileId,
    if (!isEmpty) _after.sourceId,
  };

  List<Json> run(Map<String, RemoteTokens> remote) {
    if (isEmpty) return const [];
    final changes = <Json>[];
    final own = _Library(_old, _now, remote[fileId] ?? RemoteTokens());
    if (_hasNewTokens) changes.addAll(own.changes());
    final ids = _after.isOwn ? own : _idsOf(remote[_after.sourceId]);
    if (_hasNewSource) {
      changes.addAll([
        // Penpot keeps what was active of the own ones while others apply.
        if (_after.isOwn || _before.isOwn)
          {
            'type': 'set-own-tokens-status',
            ..._after.isOwn
                ? const {'themeIds': null, 'setIds': null}
                : own.idsOf(_now),
          },
        {
          'type': 'set-tokens-source',
          'fileId': fileId,
          'libraryId': _after.isOwn ? null : _after.sourceId,
        },
      ]);
    }
    if (_hasNewStatus || _hasNewSource || own.hasNewThemes) {
      changes.add({'type': 'set-tokens-status', ...ids.idsOf(_after.library)});
    }
    return changes;
  }

  _Library _idsOf(RemoteTokens? remote) {
    final library = TokenLibrary(const {});
    return _Library(library, library, remote ?? RemoteTokens());
  }
}

/// Brings the tokens [before] on the server to the state [now].
///
/// What was renamed keeps its identifier, other files that get their tokens
/// from here depend on it too.
class _Library {
  _Library(this.before, this.now, RemoteTokens remote)
    : _sets = {
        for (final MapEntry(:key, :value) in remote.sets.entries) key: value.id,
      },
      _tokens = {
        for (final MapEntry(:key, :value) in remote.sets.entries)
          key: value.tokens,
      },
      _themes = {...remote.themes} {
    remote.sets.keys.forEach(_order.add);
  }

  final TokenLibrary before;
  final TokenLibrary now;

  /// Identifiers by the respective current name, first the old ones, then the
  /// new ones.
  final Map<String, String> _sets;
  final Map<String, Map<String, String>> _tokens;
  final Map<String, String> _themes;
  final _SetTree _order = _SetTree();
  final List<Json> _changes = [];

  /// Whether a theme was added. If it has the name of a deleted one, only the
  /// identifier changes.
  bool hasNewThemes = false;

  void _add(String type, Json values) =>
      _changes.add({'type': type, ...values});

  /// Identifiers of what is active in [library].
  Json idsOf(TokenLibrary library) => {
    'themeIds': [for (final theme in library.activeThemes) ?_themes[theme.id]],
    'setIds': [for (final set in library.activeSets) ?_sets[set]],
  };

  List<Json> changes() {
    final renamed = _renameSets();
    for (final set in now.sets) {
      _fill(set, before[renamed[set.name] ?? set.name]);
    }
    _sort(_order.root, const []);
    _updateThemes();
    return _changes;
  }

  /// Removes, renames and creates. Returns new names → old ones.
  Map<String, String> _renameSets() {
    final old = [for (final set in before.sets) set.name];
    final all = [for (final set in now.sets) set.name];
    final renamed = _paired(
      gone: [
        for (final name in _sets.keys)
          if (!all.contains(name)) name,
      ],
      fresh: [
        for (final name in all)
          if (!_sets.containsKey(name)) name,
      ],
      isSame: (was, name) =>
          _sameTokens(before[was], now[name]) ||
          old.length == all.length && old.indexOf(was) == all.indexOf(name),
    );
    for (final name in [..._sets.keys]) {
      if (all.contains(name) || renamed.containsValue(name)) continue;
      _add('set-token-set', {'id': _sets.remove(name), 'attrs': null});
      _tokens.remove(name);
      _order.remove(name);
    }
    for (final MapEntry(key: name, value: was) in renamed.entries) {
      _add('move-token-set', {
        'fromPath': was.split('/'),
        'toPath': name.split('/'),
        'beforePath': null,
        'beforeGroup': false,
      });
      _sets[name] = _sets.remove(was)!;
      _tokens[name] = _tokens.remove(was)!;
      _order
        ..add(name)
        ..remove(was);
    }
    for (final name in all) {
      if (_sets.containsKey(name)) continue;
      final id = _sets[name] = newId();
      _tokens[name] = const {};
      _add('set-token-set', {
        'id': id,
        'attrs': {'id': id, 'name': name, 'description': ''},
      });
      _order.add(name);
    }
    return renamed;
  }

  static bool _sameTokens(TokenSet? a, TokenSet? b) =>
      a != null &&
      b != null &&
      a.tokens.length == b.tokens.length &&
      a.tokens.entries.every(
        (entry) => sameJson(entry.value.json, b.tokens[entry.key]?.json),
      );

  /// Assigns names that have disappeared to new ones.
  static Map<String, String> _paired({
    required List<String> gone,
    required List<String> fresh,
    required bool Function(String gone, String fresh) isSame,
  }) {
    final left = [...gone];
    final result = <String, String>{};
    for (final name in fresh) {
      final index = left.indexWhere((was) => isSame(was, name));
      if (index >= 0) result[name] = left.removeAt(index);
    }
    return result;
  }

  /// Syncs the tokens of a set, [old] is its previous state.
  void _fill(TokenSet set, TokenSet? old) {
    final setId = _sets[set.name]!;
    final known = {..._tokens[set.name]!};
    final had = old?.tokens ?? const <String, DesignToken>{};
    final names = set.tokens.keys.toList();
    final before = had.keys.toList();
    final renamed = _paired(
      gone: [
        for (final name in known.keys)
          if (!set.tokens.containsKey(name)) name,
      ],
      fresh: [
        for (final name in names)
          if (!known.containsKey(name)) name,
      ],
      isSame: (was, name) =>
          sameJson(had[was]?.value, set.tokens[name]!.value) ||
          before.length == names.length &&
              before.indexOf(was) == names.indexOf(name),
    );
    for (final MapEntry(key: name, value: id) in known.entries) {
      if (set.tokens.containsKey(name) || renamed.containsValue(name)) continue;
      _add('set-token', {'setId': setId, 'tokenId': id, 'attrs': null});
    }
    for (final MapEntry(key: name, value: token) in set.tokens.entries) {
      final was = had[renamed[name] ?? name];
      final id = known[renamed[name] ?? name];
      if (id != null &&
          was != null &&
          was.name == name &&
          was.typeName == token.typeName &&
          sameJson(was.json, token.json)) {
        continue;
      }
      final tokenId = id ?? newId();
      _add('set-token', {
        'setId': setId,
        'tokenId': tokenId,
        'attrs': {
          'id': tokenId,
          'name': name,
          'type': token.type?.fileName ?? token.typeName,
          'value': _valueOf(token),
          'description': token.description,
        },
      });
    }
  }

  void _updateThemes() {
    final old = {for (final theme in before.themes) theme.id: theme};
    final kept = {for (final theme in now.themes) theme.id};
    for (final id in [..._themes.keys]) {
      if (kept.contains(id)) continue;
      _add('set-token-theme', {'id': _themes.remove(id), 'attrs': null});
    }
    for (final theme in now.themes) {
      final known = _themes[theme.id];
      if (known != null && sameJson(old[theme.id]?.json, theme.json)) continue;
      final id = known ?? (_uuid.hasMatch(theme.id) ? theme.id : newId());
      if (known == null) hasNewThemes = true;
      _themes[theme.id] = id;
      _add('set-token-theme', {
        'id': id,
        'attrs': {
          'id': id,
          'name': theme.name,
          'group': theme.group,
          'description': theme.json['description'] ?? '',
          'isSource':
              (theme.json['isSource'] ?? theme.json['is-source']) == true,
          'externalId': theme.id,
          'sets': [
            for (final set in theme.sets)
              if (_sets.containsKey(set)) set,
          ],
        },
      });
    }
  }

  static final RegExp _uuid = RegExp(
    r'^[0-9a-f]{8}(-[0-9a-f]{4}){3}-[0-9a-f]{12}$',
    caseSensitive: false,
  );

  // --- Order ----------------------------------------------------------------

  /// Brings the sets and folders below [path] into the order of [now]. What
  /// comes first of a folder counts there.
  void _sort(_SetNode node, List<String> path) {
    final prefix = path.isEmpty ? '' : '${path.join('/')}/';
    final wanted = <_SetKey>{
      for (final set in now.sets)
        if (set.name.startsWith(prefix))
          _SetTree.pathOf(set.name.substring(prefix.length)).first,
    }.toList();
    final order = node.children.keys.toList();
    for (var i = wanted.length - 1; i >= 0; i--) {
      final key = wanted[i];
      final next = i + 1 < wanted.length ? wanted[i + 1] : null;
      final at = order.indexOf(key);
      if (next == null
          ? at == order.length - 1
          : at + 1 == order.indexOf(next)) {
        continue;
      }
      order.removeAt(at);
      order.insert(next == null ? order.length : order.indexOf(next), key);
      final own = [...path, key.name];
      _add(key.isGroup ? 'move-token-set-group' : 'move-token-set', {
        'fromPath': own,
        'toPath': own,
        'beforePath': next == null ? null : [...path, next.name],
        'beforeGroup': next?.isGroup ?? false,
      });
    }
    for (final MapEntry(:key, :value) in node.children.entries) {
      if (key.isGroup) _sort(value, [...path, key.name]);
    }
  }

  // --- Values ---------------------------------------------------------------

  /// Value the way Penpot keeps it internally. In the file, the parts of
  /// composite values have different names.
  static Object? _valueOf(DesignToken token) {
    final value = token.value;
    return switch (token.type) {
      TokenType.fontFamily => _families(value),
      TokenType.typography when value is Map => {
        for (final MapEntry(:key, value: part) in value.entries)
          // The value needs the name too.
          // ignore: use_null_aware_elements
          if (_typographyKeys['$key'] case final name?)
            name: name == 'fontFamily' ? _families(part) : part,
      },
      TokenType.shadow => switch (value) {
        final List<Object?> list => [for (final item in list) _shadow(item)],
        final Map<Object?, Object?> map => [_shadow(map)],
        _ => value,
      },
      _ => value,
    };
  }

  static const Map<String, String> _typographyKeys = {
    'fontFamilies': 'fontFamily',
    'fontFamily': 'fontFamily',
    'fontSizes': 'fontSize',
    'fontSize': 'fontSize',
    'fontWeights': 'fontWeight',
    'fontWeight': 'fontWeight',
    'lineHeights': 'lineHeight',
    'lineHeight': 'lineHeight',
    'letterSpacing': 'letterSpacing',
    'textCase': 'textCase',
    'textDecoration': 'textDecoration',
  };

  static Object? _families(Object? value) => value is String
      ? [
          for (final family in value.split(','))
            if (family.trim().isNotEmpty) family.trim(),
        ]
      : value;

  static Object? _shadow(Object? value) {
    final shadow = asJson(value);
    if (shadow == null) return value;
    return {
      'offsetX': ?(shadow['offsetX'] ?? shadow['x']),
      'offsetY': ?(shadow['offsetY'] ?? shadow['y']),
      for (final key in const ['blur', 'spread', 'color']) key: ?shadow[key],
      'inset': switch (shadow['inset']) {
        final bool inset => inset,
        final String text => text == 'true',
        _ => shadow['type'] == 'innerShadow',
      },
    };
  }
}

typedef _SetKey = ({String name, bool isGroup});

/// Sets of a folder in their order. A set and a folder may have the same name.
class _SetNode {
  final Map<_SetKey, _SetNode> children = {};
}

/// Tree of the sets the way Penpot keeps it: a folder is where its first set
/// went, and disappears with the last one.
class _SetTree {
  final _SetNode root = _SetNode();

  static List<_SetKey> pathOf(String name) {
    final parts = name.split('/');
    return [
      for (final (i, part) in parts.indexed)
        (name: part, isGroup: i < parts.length - 1),
    ];
  }

  void add(String name) {
    var node = root;
    for (final key in pathOf(name)) {
      node = node.children[key] ??= _SetNode();
    }
  }

  void remove(String name) {
    void visit(_SetNode node, List<_SetKey> path) {
      final child = node.children[path.first];
      if (child == null) return;
      if (path.length > 1) visit(child, path.sublist(1));
      if (child.children.isEmpty) node.children.remove(path.first);
    }

    visit(root, pathOf(name));
  }
}
