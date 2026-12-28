import '../format/json_utils.dart';
import '../l10n/l10n.dart';
import 'token_sets.dart';

/// Kinds of design tokens that Penpot can do something with.
enum TokenType {
  color('color', 'Color', 'Color'),
  spacing('spacing', 'Spacing', 'Spacing'),
  sizing('sizing', 'Size', 'Sizing'),
  dimension('dimension', 'Dimension', 'Dimensions'),
  borderRadius('borderRadius', 'Border Radius', 'Border Radius'),
  strokeWidth('borderWidth', 'Stroke width', 'Stroke Width'),
  opacity('opacity', 'Opacity', 'Opacity'),
  rotation('rotation', 'Rotation', 'Rotation'),
  number('number', 'Number', 'Number'),
  shadow('shadow', 'Shadow', 'Shadow'),
  typography('typography', 'Text style', 'Typography'),
  fontFamily('fontFamilies', 'Font family', 'Font Family'),
  fontSize('fontSizes', 'Font Size', 'Font Size'),
  fontWeight('fontWeights', 'Font Style', 'Font Weight'),
  letterSpacing('letterSpacing', 'Letter Spacing', 'Letter Spacing'),
  textCase('textCase', 'Text case', 'Text Case'),
  textDecoration('textDecoration', 'Text decoration', 'Text Decoration');

  const TokenType(this.fileName, this._label, this._plural);

  /// `$type` in the file.
  final String fileName;
  final String _label;
  String get label => tr(_label);
  final String _plural;
  String get plural => tr(_plural);

  /// Penpot sorts the kinds by these names.
  String get order => switch (this) {
    dimension => 'dimensions',
    strokeWidth => 'stroke-width',
    borderRadius => 'border-radius',
    fontFamily => 'font-family',
    fontSize => 'font-size',
    fontWeight => 'font-weight',
    letterSpacing => 'letter-spacing',
    textCase => 'text-case',
    textDecoration => 'text-decoration',
    _ => name,
  };

  String get icon => switch (this) {
    color => 'drop',
    spacing => 'padding-extended',
    sizing || dimension => 'expand',
    borderRadius => 'corner-radius',
    strokeWidth => 'stroke-size',
    opacity => 'percentage',
    rotation => 'rotation',
    number => 'number',
    shadow => 'drop-shadow',
    typography => 'text-typography',
    fontFamily => 'text-font-family',
    fontSize => 'text-font-size',
    fontWeight => 'text-font-weight',
    letterSpacing => 'text-letterspacing',
    textCase => 'text-mixed',
    textDecoration => 'text-underlined',
  };

  static const Map<String, TokenType> _aliases = {
    'strokeWidth': strokeWidth,
    'fontFamily': fontFamily,
    'fontSize': fontSize,
    'fontWeight': fontWeight,
    'boxShadow': shadow,
    'dimensions': dimension,
  };

  /// Kinds that Penpot keeps without being able to apply them.
  static const Set<String> _carried = {'boolean', 'string', 'other'};

  /// Name under which Penpot has the kind [name]. `null` if it does not have
  /// it.
  static String? knownName(Object? name) =>
      of(name)?.fileName ?? (_carried.contains(name) ? '$name' : null);

  /// `null` for kinds that Penpot only carries along, such as `boolean`.
  static TokenType? of(Object? name) {
    for (final type in values) {
      if (type.fileName == name) return type;
    }
    return _aliases[name];
  }
}

/// Parts of a typography in the notation of the file, and under which other
/// names they occur there.
const Map<String, List<String>> typographyParts = {
  'fontFamilies': ['fontFamily'],
  'fontSizes': ['fontSize'],
  'fontWeights': ['fontWeight'],
  'lineHeights': ['lineHeight'],
  'letterSpacing': [],
  'textCase': [],
  'textDecoration': [],
};

/// A token as it is in `tokens.json`: `{$type, $value, $description}`.
class DesignToken {
  const DesignToken({
    required this.set,
    required this.name,
    required this.typeName,
    required this.json,
  });

  /// Set that contains it.
  final String set;

  /// Name with dots, for example `color.primary.background`.
  final String name;

  /// `$type`, also inherited from a group.
  final String typeName;
  final Json json;

  TokenType? get type => TokenType.of(typeName);
  Object? get value => json[r'$value'];
  String get description => json[r'$description'] as String? ?? '';
}

class TokenSet {
  const TokenSet(this.name, this.tokens);

  /// Folders are separated by `/`.
  final String name;

  /// By name, in the order of the file.
  final Map<String, DesignToken> tokens;
}

/// Combination of sets. At most one of every group is active.
class TokenTheme {
  const TokenTheme(this.json);

  final Json json;

  String get id => '${json['id']}';
  String get name => json['name'] as String? ?? '';
  String get group => json['group'] as String? ?? '';

  /// This is how it appears under `activeThemes`.
  String get path => '$group/$name';

  Set<String> get sets => {
    for (final MapEntry(:key, :value)
        in (asJson(json['selectedTokenSets']) ?? const {}).entries)
      if (value != 'disabled') _normalSet(key),
  };
}

String _normalSet(String name) => [
  for (final part in name.split('/'))
    if (part.trim().isNotEmpty) part.trim(),
].join('/');

/// Tokens of a file. [json] is the content of `tokens.json`, everything else is
/// read from it. Changes return a new library and leave alone what the editor
/// does not know.
class TokenLibrary {
  TokenLibrary(this.json);

  final Json json;

  /// [tokens] by name as a tree, the way a set is in the file.
  static Json treeOf(Map<String, Json> tokens) {
    var tree = const <String, dynamic>{};
    for (final MapEntry(:key, :value) in tokens.entries) {
      final path = key.split('.');
      tree = _with(tree, path, value);
    }
    return tree;
  }

  static const String _themesKey = r'$themes';
  static const String _metaKey = r'$metadata';

  /// Token with the same name as the group it is in.
  static const String _rootKey = r'$root';

  Json get _meta => asJson(json[_metaKey]) ?? const {};

  /// Keys of the sets in the file, in the order in which they apply.
  late final List<String> _order = () {
    final all = [
      for (final MapEntry(:key, :value) in json.entries)
        if (!key.startsWith(r'$') && value is Map) key,
    ];
    final listed = {
      for (final name in asStringList(_meta['tokenSetOrder']))
        if (all.contains(name)) name,
    };
    final keys = {
      for (final key in listed.followedBy(all)) _normalSet(key): key,
    };
    return [
      for (final node in SetNode.treeOf(keys.keys))
        for (final set in node.sets) keys[set]!,
    ];
  }();

  /// Sets and the groups they are in.
  late final List<SetNode> setTree = SetNode.treeOf([
    for (final set in sets) set.name,
  ]);

  /// Sets, the last one takes precedence.
  late final List<TokenSet> sets = [
    for (final key in _order)
      TokenSet(_normalSet(key), _read(_normalSet(key), asJson(json[key])!)),
  ];

  TokenSet? operator [](String set) =>
      sets.where((s) => s.name == set).firstOrNull;

  bool get isEmpty => sets.isEmpty;

  late final List<TokenTheme> themes = [
    for (final theme in asJsonList(json[_themesKey]))
      if (theme['name'] is String && theme['name'] != '') TokenTheme(theme),
  ];

  /// Groups in the order of their first themes.
  List<String> get themeGroups => {for (final t in themes) t.group}.toList();

  late final Set<String> _activePaths = {
    ...asStringList(_meta['activeThemes']),
  };

  bool isThemeActive(TokenTheme theme) => _activePaths.contains(theme.path);

  Iterable<TokenTheme> get activeThemes => themes.where(isThemeActive);

  /// Sets whose tokens apply. Active themes determine them, without one they
  /// are listed in the file one by one.
  late final Set<String> activeSets = () {
    final names = {for (final set in sets) set.name};
    final active = activeThemes;
    return (active.isEmpty
            ? asStringList(_meta['activeSets']).map(_normalSet)
            : active.expand((t) => t.sets))
        .where(names.contains)
        .toSet();
  }();

  /// What currently applies. If a name is in several active sets, the later one
  /// wins.
  late final Map<String, DesignToken> active = {
    for (final set in sets)
      if (activeSets.contains(set.name)) ...set.tokens,
  };

  static Map<String, DesignToken> _read(String set, Json tree) {
    final result = <String, DesignToken>{};
    void visit(String path, Json node, String type) {
      final own = node[r'$type'] as String? ?? type;
      if (path.isNotEmpty && node.containsKey(r'$value')) {
        result[path] = DesignToken(
          set: set,
          name: path,
          typeName: own,
          json: node,
        );
        return;
      }
      for (final MapEntry(:key, :value) in node.entries) {
        if (key == _rootKey && path.isNotEmpty) {
          final child = asJson(value);
          if (child == null || !child.containsKey(r'$value')) continue;
          result[path] = DesignToken(
            set: set,
            name: path,
            typeName: child[r'$type'] as String? ?? own,
            json: child,
          );
        }
        if (key.startsWith(r'$')) continue;
        if (asJson(value) case final child?) {
          visit(path.isEmpty ? key : '$path.$key', child, own);
        }
      }
    }

    visit('', tree, 'other');
    return result;
  }

  // --- Checking -------------------------------------------------------------

  static final RegExp _tokenName = RegExp(
    r'^[a-zA-Z0-9_-][a-zA-Z0-9$_-]*(\.[a-zA-Z0-9$_-]+)*$',
  );

  static bool isTokenName(String name) => _tokenName.hasMatch(name);

  /// Why a token in [set] cannot be called [name], otherwise `null`. [old] is
  /// its name until now.
  String? tokenNameBlocker(String set, String name, {String? old}) {
    if (name.isEmpty) return tr('The name is missing.');
    if (!_tokenName.hasMatch(name)) {
      return tr(
        'Allowed are letters without accents, digits, - and _. Dots separate '
        'groups.',
      );
    }
    if (name == old) return null;
    if (this[set]?.tokens.containsKey(name) ?? false) {
      return tr('“{0}” already exists in this set.', [name]);
    }
    for (final other in sets) {
      if (other.tokens.containsKey(old) && other.tokens.containsKey(name)) {
        return tr('“{0}” already exists in the set “{1}”.', [name, other.name]);
      }
      for (final token in other.tokens.keys) {
        if (token == old) continue;
        // In the file, a token is a leaf in the tree and cannot be a group.
        // Penpot does not cope with that across sets either.
        if (token.startsWith('$name.') || name.startsWith('$token.')) {
          return tr('“{0}” and “{1}” exclude each other.', [name, token]);
        }
      }
    }
    return null;
  }

  /// [name] of a set without spaces and empty parts between the slashes.
  static String normalName(String name) => _normalSet(name);

  String? setNameBlocker(String name, {String? old}) {
    final normal = _normalSet(name);
    if (normal.isEmpty) return tr('The name is missing.');
    if (normal.startsWith(r'$')) return tr('The name must not start with \$.');
    if (normal != old && this[normal] != null) {
      return tr('A set with the same name already exists');
    }
    return null;
  }

  // --- Changing tokens ------------------------------------------------------

  /// `$type` under which the file has tokens of this kind. Older versions of
  /// Penpot use other names.
  String typeNameFor(TokenType type) {
    for (final set in sets) {
      for (final token in set.tokens.values) {
        if (token.type == type) return token.typeName;
      }
    }
    return type.fileName;
  }

  /// Why the tokens [names] (old name → new one) of [set] cannot be renamed, or
  /// with [copies] duplicated, otherwise `null`. Tokens of the same name in
  /// other sets are renamed along, unless [everywhere] is off.
  String? renameBlocker(
    String set,
    Map<String, String> names, {
    bool copies = false,
    bool everywhere = true,
  }) {
    final affected = [
      for (final other in sets)
        if (other.name == set || everywhere && !copies) other,
    ];
    // What moves away is no longer in the way of the others.
    var rest = this;
    if (!copies) {
      for (final other in affected) {
        for (final name in names.keys) {
          if (other.tokens.containsKey(name)) {
            rest = rest.withoutToken(other.name, name);
          }
        }
      }
    }
    for (final MapEntry(key: old, value: name) in names.entries) {
      for (final other in affected) {
        if (!other.tokens.containsKey(old)) continue;
        final blocker = rest.tokenNameBlocker(other.name, name);
        if (blocker != null) return blocker;
      }
    }
    return null;
  }

  /// Renames the tokens [names] (old name → new one) in one go. References to
  /// them and tokens of the same name in other sets follow, unless
  /// [everywhere] is off.
  TokenLibrary withRenamedTokens(
    String set,
    Map<String, String> names, {
    bool everywhere = true,
  }) {
    var next = this;
    for (final other in sets) {
      if (other.name != set && !everywhere) continue;
      final moved = {
        for (final MapEntry(:key, :value) in names.entries)
          if (other.tokens[key] case final token?) value: token,
      };
      for (final token in moved.values) {
        next = next.withoutToken(other.name, token.name);
      }
      next = next._withAll(other.name, moved);
    }
    return everywhere ? next._referring(names) : next;
  }

  /// Copies the tokens [names] of [set] under new names.
  TokenLibrary withCopiedTokens(String set, Map<String, String> names) =>
      _withAll(set, {
        for (final MapEntry(:key, :value) in names.entries)
          if (this[set]?.tokens[key] case final token?) value: token,
      });

  /// Puts [tokens] into [set] under these names. A token can have its kind from
  /// its old group.
  TokenLibrary _withAll(String set, Map<String, DesignToken> tokens) {
    var next = this;
    for (final MapEntry(key: name, value: token) in tokens.entries) {
      next = next._withTree(
        set,
        _with(next._treeOf(set), next._pathOf(set, name), {
          ...token.json,
          r'$type': token.typeName,
        }),
      );
    }
    return next;
  }

  /// Creates a token or replaces [old]. If it has a different name afterwards,
  /// the references to it and the tokens of the same name in all sets follow.
  /// Otherwise a theme that switches between them would no longer find one of
  /// them. Without [everywhere] only this one gets the new name.
  TokenLibrary withToken(
    String set, {
    required String name,
    required TokenType type,
    required Object value,
    String description = '',
    String? old,
    bool everywhere = true,
  }) {
    final previous = this[set]?.tokens[old ?? name];
    final leaf = {
      ...?previous?.json,
      r'$value': value,
      r'$type': previous?.type == type ? previous!.typeName : typeNameFor(type),
      r'$description': description,
    };
    if (old == null || old == name) {
      return _withTree(set, _with(_treeOf(set), _pathOf(set, name), leaf));
    }
    var next = this;
    for (final other in sets) {
      final token = other.tokens[old];
      if (token == null || !everywhere && other.name != set) continue;
      next = next._withTree(
        other.name,
        _with(
          _without(next._treeOf(other.name), next._pathOf(other.name, old)),
          name.split('.'),
          // The token can have its kind from its old group.
          other.name == set ? leaf : {...token.json, r'$type': token.typeName},
        ),
      );
    }
    return everywhere ? next._referring({old: name}) : next;
  }

  /// Other sets in which [name] exists.
  List<String> otherSetsWith(String set, String name) => [
    for (final other in sets)
      if (other.name != set && other.tokens.containsKey(name)) other.name,
  ];

  TokenLibrary withoutToken(String set, String name) =>
      _withTree(set, _without(_treeOf(set), _pathOf(set, name)));

  /// Rewrites references to renamed tokens.
  TokenLibrary _referring(Map<String, String> renames) {
    Object? update(Object? value) => switch (value) {
      final String text => text.replaceAllMapped(
        tokenReference,
        (m) => switch (renames[m[1]!.trim()]) {
          final name? => '{$name}',
          null => m[0]!,
        },
      ),
      final List<Object?> list => [for (final item in list) update(item)],
      final Map<Object?, Object?> map => {
        for (final MapEntry(:key, :value) in map.entries) '$key': update(value),
      },
      _ => value,
    };
    Json visit(Json node) => node.containsKey(r'$value')
        ? {...node, r'$value': update(node[r'$value'])}
        : {
            for (final MapEntry(:key, :value) in node.entries)
              key: (!key.startsWith(r'$') || key == _rootKey) && value is Map
                  ? visit(asJson(value)!)
                  : value,
          };
    return TokenLibrary({
      for (final MapEntry(:key, :value) in json.entries)
        key: !key.startsWith(r'$') && value is Map
            ? visit(asJson(value)!)
            : value,
    });
  }

  /// Key of a set in the file, it can have spaces around `/` there.
  String _keyOf(String set) =>
      _order.where((key) => _normalSet(key) == set).firstOrNull ?? set;

  Json _treeOf(String set) => asJson(json[_keyOf(set)]) ?? const {};

  TokenLibrary _withTree(String set, Json tree) =>
      TokenLibrary({...json, _keyOf(set): tree});

  /// Path to a token in the tree of its set.
  List<String> _pathOf(String set, String name) {
    final path = name.split('.');
    Object? node = _treeOf(set);
    for (final part in path) {
      node = asJson(node)?[part];
    }
    final isGroup = node is Map && !node.containsKey(r'$value');
    return isGroup && node.containsKey(_rootKey) ? [...path, _rootKey] : path;
  }

  /// If a token and a group have the same name, the token is in the group as
  /// `$root`.
  static Json _with(Json node, List<String> path, Json leaf) {
    final old = asJson(node[path.first]);
    final isToken = old != null && old.containsKey(r'$value');
    return {
      ...node,
      path.first: path.length > 1
          ? _with(
              isToken ? {_rootKey: old} : old ?? const {},
              path.sublist(1),
              leaf,
            )
          : old == null || isToken || old.keys.every((k) => k.startsWith(r'$'))
          ? leaf
          : {...old, _rootKey: leaf},
    };
  }

  /// Removes a leaf and groups that are empty afterwards.
  static Json _without(Json node, List<String> path) {
    final child = asJson(node[path.first]);
    if (child == null) return node;
    final rest = path.length == 1 ? null : _without(child, path.sublist(1));
    final empty =
        rest == null ||
        rest.keys.every((k) => k.startsWith(r'$') && k != _rootKey);
    return {
      for (final MapEntry(:key, :value) in node.entries)
        if (key != path.first) key: value else if (!empty) key: rest,
    };
  }

  // --- Changing sets --------------------------------------------------------

  /// New set at the end of its group. It applies at once, unless a theme
  /// determines what does or [active] is off.
  TokenLibrary withSet(
    String name, [
    Json tokens = const {},
    bool active = true,
  ]) {
    final normal = _normalSet(name);
    return TokenLibrary({...json, normal: tokens})._withMeta({
      'tokenSetOrder': [..._order, normal],
      'activeThemes': asStringList(_meta['activeThemes']),
      'activeSets': [...activeSets, if (active && activeThemes.isEmpty) normal],
    });
  }

  /// Copy of the set [name] under a name that is still free.
  TokenLibrary withCopiedSet(String name) =>
      withSet(freeName(name), _treeOf(name), false);

  /// Name for a copy: with “-copy” at the end, from the second one on with a
  /// number.
  String freeName(String set) {
    final names = {for (final set in sets) set.name};
    return copyName(set, names);
  }

  static String copyName(String name, Set<String> taken) {
    var copy = '$name-copy';
    for (var i = 2; taken.contains(copy); i++) {
      copy = '$name-copy-$i';
    }
    return copy;
  }

  TokenLibrary withoutSet(String name) => withoutSets({name});

  TokenLibrary withoutSets(Set<String> names) {
    final gone = {for (final name in names) _keyOf(name)};
    return TokenLibrary({
      for (final MapEntry(:key, :value) in json.entries)
        if (key == _themesKey)
          key: [
            for (final theme in asJsonList(value))
              _withThemeSets(theme, (set) => names.contains(set) ? null : set),
          ]
        else if (!gone.contains(key))
          key: value,
    })._withMeta({
      'tokenSetOrder': [
        for (final key in _order)
          if (!gone.contains(key)) key,
      ],
      'activeSets': [
        for (final set in activeSets)
          if (!names.contains(set)) set,
      ],
    });
  }

  TokenLibrary withRenamedSet(String old, String name) =>
      withRenamedSets({old: name});

  /// Renames sets, old name → new one.
  TokenLibrary withRenamedSets(Map<String, String> names) {
    final keys = {
      for (final MapEntry(:key, :value) in names.entries)
        _keyOf(key): _normalSet(value),
    };
    String renamed(String set) => switch (names[set]) {
      final name? => _normalSet(name),
      null => set,
    };
    return TokenLibrary({
      for (final MapEntry(:key, :value) in json.entries)
        if (key == _themesKey)
          key: [
            for (final theme in asJsonList(value))
              _withThemeSets(theme, renamed),
          ]
        else
          keys[key] ?? key: value,
    })._withMeta({
      'tokenSetOrder': [for (final key in _order) keys[key] ?? key],
      'activeSets': [for (final set in activeSets) renamed(set)],
    });
  }

  /// New names of the sets in [node] if its last part becomes [name] or it gets
  /// into the group [into].
  static Map<String, String> setRenames(
    SetNode node, {
    String? name,
    String? into,
  }) {
    final above = into ?? node.parent;
    final path = _normalSet('$above/${name ?? node.name}');
    return {
      for (final set in node.sets) set: path + set.substring(node.path.length),
    };
  }

  /// Why [node] cannot get into the group [into], otherwise `null`.
  String? moveBlocker(SetNode node, String into) {
    if (into == node.parent) return null;
    if (node.isGroup && '$into/'.startsWith('${node.path}/')) {
      return tr('Cannot drop a parent set to an own child path.');
    }
    final path = _normalSet('$into/${node.name}');
    return SetNode.find(setTree, path, group: node.isGroup) == null
        ? null
        : tr(
            'Cannot complete drop, a set with same name already exists at path.',
          );
  }

  /// Moves [node] into the group [into], empty is the top, in front of the node
  /// [before] or to the end.
  TokenLibrary withMovedSets(SetNode node, String into, [SetNode? before]) {
    final names = setRenames(node, into: into);
    // First the names: before that, a set cannot stand between the others of
    // its new group.
    final renamed = withRenamedSets(names);
    final moved = {for (final set in names.values) renamed._keyOf(set)};
    final rest = [
      for (final key in renamed._order)
        if (!moved.contains(key)) key,
    ];
    final next = before?.sets
        .where((set) => !names.containsKey(set))
        .firstOrNull;
    final at = next == null ? -1 : rest.indexOf(renamed._keyOf(next));
    rest.insertAll(at < 0 ? rest.length : at, moved);
    return renamed._withMeta({'tokenSetOrder': rest});
  }

  /// Switches a single set. Themes are no longer active afterwards, as in
  /// Penpot.
  TokenLibrary withSetActive(String name, {required bool active}) =>
      withSetsActive({name}, active: active);

  TokenLibrary withSetsActive(Set<String> names, {required bool active}) =>
      _withMeta({
        'activeThemes': const <String>[],
        'activeSets': [
          for (final set in sets)
            if (names.contains(set.name)
                ? active
                : activeSets.contains(set.name))
              set.name,
        ],
      });

  static Json _withThemeSets(Json theme, String? Function(String set) update) {
    final sets = asJson(theme['selectedTokenSets']);
    if (sets == null) return theme;
    return {
      ...theme,
      'selectedTokenSets': {
        for (final MapEntry(:key, :value) in sets.entries)
          ?update(_normalSet(key)): value,
      },
    };
  }

  // --- Changing themes ------------------------------------------------------

  /// Turns a theme on or off. Turning it on replaces the previous one of the
  /// group.
  TokenLibrary withThemeActive(TokenTheme theme, {required bool active}) {
    final paths = [
      for (final other in activeThemes)
        if (other.path != theme.path && !(active && other.group == theme.group))
          other.path,
      if (active) theme.path,
    ];
    return _activating(paths);
  }

  TokenLibrary _activating(List<String> paths) {
    final sets = {
      for (final theme in themes)
        if (paths.contains(theme.path)) ...theme.sets,
    };
    return _withMeta({
      'activeThemes': paths,
      'activeSets': [
        for (final set in this.sets)
          if (sets.contains(set.name)) set.name,
      ],
    });
  }

  String? themeNameBlocker(String group, String name, {String? id}) {
    if (name.trim().isEmpty) return tr('The name is missing.');
    if (name.contains('/')) return tr('The name must not contain a /.');
    final path = '${_normalSet(group)}/${name.trim()}';
    return themes.any((t) => t.path == path && t.id != id)
        ? tr('Theme Option with the same name exists')
        : null;
  }

  /// Creates or changes the theme [id].
  TokenLibrary withTheme({
    required String id,
    required String group,
    required String name,
    required Set<String> sets,
  }) {
    final old = themes.where((t) => t.id == id).firstOrNull;
    final theme = TokenTheme({
      'id': id,
      'description': '',
      'is-source': false,
      ...?old?.json,
      'name': name.trim(),
      'group': _normalSet(group),
      'selectedTokenSets': {
        for (final set in this.sets)
          if (sets.contains(set.name)) set.name: 'enabled',
      },
    });
    final next = TokenLibrary({
      ...json,
      _themesKey: [
        for (final other in asJsonList(json[_themesKey]))
          other['id'] == id ? theme.json : other,
        if (old == null) theme.json,
      ],
    });
    // Without an active theme, the sets switched one by one stay active.
    if (activeThemes.isEmpty) return next;
    final active = old != null && isThemeActive(old);
    return next._activating([
      for (final other in activeThemes)
        if (other.id == id)
          theme.path
        // Only one fits into the new group.
        else if (!active || other.group != theme.group)
          other.path,
    ]);
  }

  TokenLibrary withoutTheme(TokenTheme theme) {
    final next = TokenLibrary({
      ...json,
      _themesKey: [
        for (final other in asJsonList(json[_themesKey]))
          if (other['id'] != theme.json['id']) other,
      ],
    });
    if (!isThemeActive(theme)) return next;
    return next._activating([
      for (final other in activeThemes)
        if (other.id != theme.id) other.path,
    ]);
  }

  // --- What applies ---------------------------------------------------------

  /// The same tokens, but these [themes] (group/name) and [sets] are active.
  TokenLibrary withStatus({
    required Iterable<String> themes,
    required Iterable<String> sets,
  }) => _withMeta({
    'activeThemes': [...themes],
    'activeSets': [...sets],
  });

  /// What is active, the way it is in `tokens-status.json`.
  Json get status => {
    'activeThemes': [for (final theme in activeThemes) theme.path],
    'activeSets': [...activeSets],
  };

  /// Whether [other] differs at most in what is active.
  bool hasSameTokens(TokenLibrary other) {
    Json core(TokenLibrary library) => {
      for (final MapEntry(:key, :value) in library.json.entries)
        if (key != _metaKey && key != _themesKey) key: value,
      _themesKey: library.json[_themesKey] ?? const <Json>[],
      _metaKey: library._order,
    };
    return sameJson(core(this), core(other));
  }

  /// Transfers what is active here to [next], a changed version of [old]. These
  /// tokens are those of [old]. What was renamed stays active.
  TokenLibrary followed(TokenLibrary old, TokenLibrary next) {
    final names = {for (final set in next.sets) set.name};
    final gone = [
      for (final set in old.sets)
        if (!names.contains(set.name)) set.name,
    ];
    final fresh = names.difference({for (final set in old.sets) set.name});
    final renamed = {
      if (gone.length == fresh.length)
        for (final (i, name) in fresh.indexed) gone[i]: name,
    };
    final ids = {for (final theme in activeThemes) theme.id};
    final themes = next.themes.where((theme) => ids.contains(theme.id));
    // With themes, those determine which sets are active.
    return themes.isEmpty
        ? next.withStatus(
            themes: const [],
            sets: [for (final set in activeSets) renamed[set] ?? set],
          )
        : next._activating([for (final theme in themes) theme.path]);
  }

  /// With all the information that tells other programs that the first level
  /// consists of sets. Order as in Penpot: the sets first.
  TokenLibrary get complete {
    final all = _withMeta(const {}).json;
    return TokenLibrary({
      for (final key in _order) key: all[key],
      for (final MapEntry(:key, :value) in all.entries)
        if (!_order.contains(key)) key: value,
    });
  }

  /// Split into one file per set and one each for themes and metadata.
  Map<String, Object> get files => {
    for (final MapEntry(:key, :value) in complete.json.entries)
      '$key.json': value as Object,
  };

  TokenLibrary _withMeta(Json changes) => TokenLibrary({
    ...json,
    _themesKey: json[_themesKey] ?? const <Json>[],
    _metaKey: {
      'tokenSetOrder': _order,
      'activeThemes': const <String>[],
      'activeSets': const <String>[],
      ..._meta,
      ...changes,
    },
  });
}

/// Reference to another token in a value.
final RegExp tokenReference = RegExp(r'\{([^{}]*)\}');
