import '../../editor/shape_factory.dart';
import '../../editor/token_apply.dart';
import '../../editor/token_values.dart';
import '../../format/json_utils.dart';
import '../../format/token_store.dart';
import '../../model/shape.dart';
import '../../model/tokens.dart';
import 'checks.dart' show perSideMessage;
import 'plugin_api.dart';
import 'wire.dart';

/// Design tokens, after `tokens.cljs` from Penpot.
///
/// Sets and tokens only have names in the file, plugins expect identifiers.
/// This class hands them out and keeps them when a name changes.
class TokenApi extends ApiPart {
  TokenApi(super.api);

  /// Identifier → name of the set.
  final Map<String, String> _sets = {};

  /// Identifier → set and name of the token.
  final Map<String, ({String set, String name})> _tokens = {};

  static String _idOf<T>(Map<String, T> known, T value) {
    for (final MapEntry(key: id, value: other) in known.entries) {
      if (other == value) return id;
    }
    final id = newId();
    known[id] = value;
    return id;
  }

  PluginRef _setRef(String file, String name) =>
      PluginRef('tokenSet', {'f': file, 'i': _idOf(_sets, name)});

  PluginRef _tokenRef(String file, DesignToken token) => PluginRef('token', {
    'f': file,
    'i': _idOf(_tokens, (set: token.set, name: token.name)),
  });

  PluginRef _themeRef(String file, TokenTheme theme) =>
      PluginRef('tokenTheme', {'f': file, 'i': theme.id});

  TokenStore _store(PluginRef ref) => editor.libraryOf(ref.file).tokenStore;
  TokenLibrary _library(PluginRef ref) => _store(ref).library;

  TokenSet? _setOf(PluginRef ref) => _library(ref)[_sets[ref.id] ?? ''];

  DesignToken? _tokenOf(PluginRef ref) {
    final key = _tokens[ref.id];
    return key == null ? null : _library(ref)[key.set]?.tokens[key.name];
  }

  TokenTheme? _themeOf(PluginRef ref) =>
      _library(ref).themes.where((theme) => theme.id == ref.id).firstOrNull;

  bool _isEditable(PluginRef ref) =>
      ref.file == api.openPage.fileId && _store(ref).isOwn;

  // --- Reading ------------------------------------------------------------

  @override
  Object? read(PluginRef ref, String name) {
    final library = _library(ref);
    switch (ref.kind) {
      case 'tokenCatalog':
        return switch (name) {
          'isEditableTokens' => _isEditable(ref),
          'themes' => [
            for (final theme in library.themes) _themeRef(ref.file, theme),
          ],
          _ => [for (final set in library.sets) _setRef(ref.file, set.name)],
        };
      case 'tokenSet':
        final set = _setOf(ref);
        if (name == 'id') return ref.id;
        if (name == 'name') return set?.name ?? _sets[ref.id];
        if (name == 'active') return library.activeSets.contains(set?.name);
        final all = [...?set?.tokens.values];
        if (name == 'tokens') {
          return [for (final token in all) _tokenRef(ref.file, token)];
        }
        all.sort((a, b) => a.name.compareTo(b.name));
        final byType = <String, List<PluginRef>>{};
        for (final token in all) {
          byType
              .putIfAbsent(_typeOf(token), () => [])
              .add(_tokenRef(ref.file, token));
        }
        return [
          for (final MapEntry(:key, :value) in byType.entries) [key, value],
        ];
      case 'tokenTheme':
        final theme = _themeOf(ref);
        if (name == 'id') return ref.id;
        if (theme == null) return null;
        return switch (name) {
          'externalId' => theme.json['externalId'],
          'group' => theme.group,
          'name' => theme.name,
          'active' => library.isThemeActive(theme),
          _ => [
            for (final set in library.sets)
              if (theme.sets.contains(set.name)) _setRef(ref.file, set.name),
          ],
        };
    }
    final token = _tokenOf(ref);
    if (name == 'id') return ref.id;
    if (token == null) return null;
    return switch (name) {
      'name' => token.name,
      'type' => _typeOf(token),
      'description' => token.description,
      'value' => _showValue(token),
      'resolvedValue' => _resolved(library, token),
      _ => _asText(_resolved(library, token)),
    };
  }

  static String _typeOf(DesignToken token) =>
      token.type?.fileName ?? token.typeName;

  /// Names under which plugins know the parts of a typography.
  static const Map<String, String> _parts = {
    'fontWeights': 'fontWeight',
    'lineHeights': 'lineHeight',
  };

  static Object? _showValue(DesignToken token) {
    final value = token.value;
    switch (token.type) {
      case TokenType.fontFamily when value is String && !value.contains('{'):
        return [for (final name in value.split(',')) name.trim()];
      case TokenType.typography when value is Map:
        return {
          for (final MapEntry(key: part, value: aliases)
              in typographyParts.entries)
            _parts[part] ?? part: [
              part,
              ...aliases,
            ].map((key) => value[key]).nonNulls.firstOrNull,
        };
      case TokenType.shadow when value is! String:
        return [
          for (final item in value is List ? value : [value])
            if (asJson(item) case final shadow?)
              {
                for (final key in const [
                  'color',
                  'offsetX',
                  'offsetY',
                  'spread',
                  'blur',
                ])
                  key: switch (shadow[key]) {
                    null => null,
                    final item => '$item',
                  },
                'inset':
                    '${shadow['inset'] == true || shadow['type'] == 'innerShadow'}',
              },
        ];
      case _:
        return value is num ? numberText(value.toDouble()) : value;
    }
  }

  /// Resolved value, as long as the set of the token is active.
  static Object? _resolved(TokenLibrary library, DesignToken token) {
    final active = library.active;
    if (!active.containsKey(token.name)) return null;
    final value = resolveToken(active, active[token.name]!).value;
    if (value == null) return null;
    return token.type == TokenType.typography ? [_plain(value)] : _plain(value);
  }

  static Object? _plain(Object? value) => switch (value) {
    (hex: final String hex, opacity: final double opacity) =>
      opacity >= 1
          ? hex
          : '$hex${(opacity * 255).round().toRadixString(16).padLeft(2, '0')}',
    (weight: final int weight, italic: final bool italic) =>
      italic ? '$weight italic' : '$weight',
    final List<TokenShadow> shadows => [
      for (final shadow in shadows)
        {
          'color': _plain(shadow.color),
          'inset': shadow.inset,
          'offsetX': shadow.x,
          'offsetY': shadow.y,
          'blur': shadow.blur,
          'spread': shadow.spread,
        },
    ],
    final Map<Object?, Object?> parts => {
      for (final MapEntry(:key, :value) in parts.entries)
        // Only the style has a different name here than above.
        key == 'lineHeights' ? 'lineHeight' : '$key': _plain(value),
    },
    _ => value,
  };

  static String _asText(Object? value) => switch (value) {
    null => '',
    final num number => numberText(number.toDouble()),
    final List<Object?> list => list.map(_asText).join(', '),
    final Map<Object?, Object?> map =>
      map.entries.map((e) => '${e.key}: ${_asText(e.value)}').join(', '),
    _ => '$value',
  };

  // --- Writing ------------------------------------------------------------

  void _needWrite(String code, PluginRef ref) {
    api.needWrite(code, permission: 'library:write');
    if (!_isEditable(ref)) {
      throw const PluginError(
        '[PENPOT PLUGIN] Cannot modify tokens in an external library',
      );
    }
  }

  void _needStatus(String code, PluginRef ref) {
    api.needWrite(code, permission: 'library:write');
    if (ref.file != api.openPage.fileId) {
      throw NotValid(
        code,
        'Cannot change activation through a connected library; use '
        'penpot.library.local.tokens',
      );
    }
  }

  void _edit(
    String code,
    TokenLibrary Function(TokenLibrary library) update, {
    Map<String, String> renames = const {},
  }) {
    final reason = api.change(
      () => editor.tokens.edit(api.label, update, renames: renames),
    );
    if (reason != null) throw NotValid(code, reason);
  }

  @override
  void write(PluginRef ref, String name, Object? value) {
    if (name == 'active') return _activate(ref, value);
    switch (ref.kind) {
      case 'tokenSet' when name == 'name':
        final old = _setOf(ref)?.name;
        if (old == null) throw NotValid(name, 'Token set not found');
        _needWrite(name, ref);
        final next = _setName(name, value, _library(ref), old: old);
        _edit(name, (library) => library.withRenamedSet(old, next));
        _rename(old, next);
      case 'tokenTheme':
        final theme = _themeOf(ref);
        if (theme == null) throw NotValid(name, 'Theme not found');
        if (value is! String) throw NotValid(name, value);
        _needWrite(name, ref);
        final group = name == 'group' ? value : theme.group;
        final title = name == 'name' ? value : theme.name;
        _saveTheme(name, ref, group, title, theme.sets, id: theme.id);
      case 'token':
        final token = _tokenOf(ref);
        if (token == null) throw NotValid(name, 'Token not found');
        _needWrite(name, ref);
        _saveToken(
          name,
          ref,
          old: token,
          set: token.set,
          type: token.type,
          name: name == 'name' ? value : token.name,
          value: name == 'value' ? value : token.value,
          description: name == 'description' ? value : token.description,
        );
      default:
        super.write(ref, name, value);
    }
  }

  void _activate(PluginRef ref, Object? value) {
    if (value is! bool) throw NotValid('active', value);
    _needStatus('active', ref);
    if (ref.kind == 'tokenSet') {
      final set = _setOf(ref);
      if (set == null) throw const NotValid('active', 'Token set not found');
      _edit(
        'active',
        (library) => library.withSetActive(set.name, active: value),
      );
    } else {
      final theme = _themeOf(ref);
      if (theme == null) throw const NotValid('active', 'Theme not found');
      _edit(
        'active',
        (library) => library.withThemeActive(theme, active: value),
      );
    }
  }

  /// Remembers the new name of a set for everything it knows already.
  void _rename(String old, String next) {
    _sets.updateAll((_, name) => name == old ? next : name);
    _tokens.updateAll(
      (_, key) => key.set == old ? (set: next, name: key.name) : key,
    );
  }

  static String _setName(
    String code,
    Object? value,
    TokenLibrary library, {
    String? old,
  }) {
    if (value is! String) throw NotValid(code, value);
    if (library.setNameBlocker(value, old: old) case final reason?) {
      throw NotValid(code, reason);
    }
    return [
      for (final part in value.split('/'))
        if (part.trim().isNotEmpty) part.trim(),
    ].join('/');
  }

  PluginRef _saveTheme(
    String code,
    PluginRef ref,
    String group,
    String name,
    Set<String> sets, {
    String? id,
  }) {
    final reason = _library(ref).themeNameBlocker(group, name, id: id);
    if (reason != null) throw NotValid(code, reason);
    final key = id ?? newId();
    _edit(
      code,
      (library) =>
          library.withTheme(id: key, group: group, name: name, sets: sets),
    );
    return PluginRef('tokenTheme', {'f': ref.file, 'i': key});
  }

  /// Checks and writes a token. It must be possible to resolve it, even if its
  /// set is off right now.
  PluginRef _saveToken(
    String code,
    PluginRef ref, {
    required String set,
    required TokenType? type,
    required Object? name,
    required Object? value,
    required Object? description,
    DesignToken? old,
  }) {
    final library = _library(ref);
    if (type == null) throw NotValid(code, 'Invalid token type');
    if (name is! String) throw NotValid(code, name);
    if (description != null && description is! String) {
      throw NotValid(code, description);
    }
    if (library.tokenNameBlocker(set, name, old: old?.name)
        case final reason?) {
      throw NotValid(code, reason);
    }
    final checked = _parseValue(code, type, value);
    final draft = DesignToken(
      set: set,
      name: name,
      typeName: type.fileName,
      json: {r'$value': checked, r'$type': type.fileName},
    );
    final all = _allTokens(library, set)..remove(old?.name);
    final result = resolveToken(all, draft);
    if (result.error case final error?) throw NotValid(code, error);
    final renamed = old != null && old.name != name;
    _edit(
      code,
      (library) => library.withToken(
        set,
        name: name,
        type: type,
        value: checked,
        description: '${description ?? ''}',
        old: old?.name,
      ),
      renames: renamed ? {old.name: name} : const {},
    );
    final key = (set: set, name: name);
    if (renamed) {
      // Renaming happens in all sets in which the token exists.
      _tokens.updateAll(
        (_, key) => key.name == old.name ? (set: key.set, name: name) : key,
      );
    }
    return PluginRef('token', {'f': ref.file, 'i': _idOf(_tokens, key)});
  }

  /// All tokens of the library, those from [set] take precedence.
  static Map<String, DesignToken> _allTokens(
    TokenLibrary library,
    String set,
  ) => {
    for (final other in library.sets) ...other.tokens,
    ...?library[set]?.tokens,
  };

  static Object _parseValue(String code, TokenType type, Object? value) {
    if (value == null || value is String && value.trim().isEmpty) {
      throw NotValid(code, 'Token value cannot be empty');
    }
    switch (type) {
      case TokenType.fontFamily:
        final names = value is List
            ? [for (final name in value) '$name'.trim()]
            : value is String && value.contains('{')
            ? value
            : [for (final name in '$value'.split(',')) name.trim()];
        if (names is List<String> && !names.any((name) => name.isNotEmpty)) {
          throw NotValid(code, 'Token value cannot be empty');
        }
        return names;
      case TokenType.typography when value is! String:
        final source = asJson(value);
        final parts = <String, Object>{};
        for (final MapEntry(key: part, value: aliases)
            in typographyParts.entries) {
          for (final key in [part, ...aliases]) {
            final Object? item = source?[key];
            if (item != null && item != '') parts.putIfAbsent(part, () => item);
          }
        }
        if (parts.isEmpty) throw NotValid(code, 'Token value cannot be empty');
        if (parts.containsKey('lineHeights') &&
            !parts.containsKey('fontSizes')) {
          throw NotValid(code, 'Line height depends on font size');
        }
        if (parts['fontFamilies'] case final String names
            when !names.contains('{')) {
          parts['fontFamilies'] = [
            for (final name in names.split(',')) name.trim(),
          ];
        }
        return parts;
      case TokenType.shadow when value is! String:
        final items = asJsonList(value is List ? value : [value]);
        if (items.isEmpty || items.any((item) => item.isEmpty)) {
          throw NotValid(code, 'Token value cannot be empty');
        }
        return [
          for (final item in items)
            {
              'offsetX': '${item['offsetX'] ?? 0}',
              'offsetY': '${item['offsetY'] ?? 0}',
              'blur': '${item['blur'] ?? 0}',
              'spread': '${item['spread'] ?? 0}',
              'color': '${item['color'] ?? '#000000'}',
              'inset': '${item['inset']}' == 'true',
            },
        ];
      default:
        if (value is! String && value is! num) throw NotValid(code, value);
        return value is num ? numberText(value.toDouble()) : value;
    }
  }

  // --- Methods ------------------------------------------------------------

  @override
  Object? call(PluginRef ref, String name, List<Object?> arguments) {
    Object? arg(int index) => arguments.elementAtOrNull(index);
    return switch (ref.kind) {
      'tokenCatalog' => _callCatalog(ref, name, arg(0)),
      'tokenSet' => _callSet(ref, name, arg(0)),
      'tokenTheme' => _callTheme(ref, name, arg(0)),
      _ => _callToken(ref, name, arg(0), arg(1)),
    };
  }

  Object? _callCatalog(PluginRef ref, String name, Object? value) {
    final library = _library(ref);
    final source = asJson(value);
    switch (name) {
      case 'addSet':
        _needWrite(name, ref);
        final title = _setName(name, source?['name'], library);
        final active = source?['active'] == true;
        _edit(name, (library) {
          final next = library.withSet(title);
          // New sets are only active here if the plugin says so.
          final on = {...library.activeSets, if (active) title};
          return library.activeThemes.isEmpty || active
              ? next.withStatus(themes: const [], sets: on)
              : next;
        });
        return _setRef(ref.file, title);
      case 'addTheme':
        _needWrite(name, ref);
        final group = source?['group'] ?? '';
        final title = source?['name'];
        if (group is! String || title is! String) throw NotValid(name, value);
        return _saveTheme(name, ref, group, title, const {});
      case 'getThemeById':
        final theme = library.themes.where((t) => t.id == value).firstOrNull;
        return theme == null ? null : _themeRef(ref.file, theme);
      case 'getSetById':
        final set = _sets[value];
        return set == null || library[set] == null
            ? null
            : _setRef(ref.file, set);
      default:
        ApiPart.unknown(ref, name);
    }
  }

  Object? _callSet(PluginRef ref, String name, Object? value) {
    final set = _setOf(ref);
    if (set == null) {
      if (name == 'remove') return undefined;
      throw NotValid(name, 'Token set not found');
    }
    switch (name) {
      case 'toggleActive':
        _activate(ref, !_library(ref).activeSets.contains(set.name));
      case 'getTokenById':
        final key = _tokens[value];
        final token = key?.set == set.name ? set.tokens[key!.name] : null;
        return token == null ? null : _tokenRef(ref.file, token);
      case 'addToken':
        _needWrite(name, ref);
        final source = asJson(value);
        return _saveToken(
          name,
          ref,
          set: set.name,
          type: TokenType.of(source?['type']),
          name: source?['name'],
          value: source?['value'],
          description: source?['description'],
        );
      case 'duplicate':
        _needWrite(name, ref);
        final title = _copyName(set.name, [
          for (final other in _library(ref).sets) other.name,
        ]);
        _edit(name, (library) {
          final on = {...library.activeSets};
          return library
              .withSet(
                title,
                TokenLibrary.treeOf({
                  for (final token in set.tokens.values)
                    token.name: {...token.json, r'$type': token.typeName},
                }),
              )
              .withStatus(
                themes: [for (final theme in library.activeThemes) theme.path],
                sets: on,
              );
        });
        return _setRef(ref.file, title);
      case 'remove':
        _needWrite(name, ref);
        _edit(name, (library) => library.withoutSet(set.name));
      default:
        ApiPart.unknown(ref, name);
    }
    return undefined;
  }

  /// “Name-copy”, with a number if that exists already.
  static String _copyName(String name, List<String> taken) {
    var next = '$name-copy';
    for (var i = 2; taken.contains(next); i++) {
      next = '$name-copy-$i';
    }
    return next;
  }

  Object? _callTheme(PluginRef ref, String name, Object? value) {
    final theme = _themeOf(ref);
    if (theme == null) {
      if (name == 'remove') return undefined;
      throw NotValid(name, 'Theme not found');
    }
    switch (name) {
      case 'toggleActive':
        _activate(ref, !_library(ref).isThemeActive(theme));
      case 'addSet' || 'removeSet':
        final set = _sets[value is PluginRef ? value.id : value];
        if (set == null) throw NotValid(name, value);
        _needWrite(name, ref);
        _saveTheme(name, ref, theme.group, theme.name, {
          for (final other in theme.sets)
            if (other != set) other,
          if (name == 'addSet') set,
        }, id: theme.id);
      case 'duplicate':
        _needWrite(name, ref);
        return _saveTheme(
          name,
          ref,
          theme.group,
          _copyName(theme.name, [
            for (final other in _library(ref).themes)
              if (other.group == theme.group) other.name,
          ]),
          theme.sets,
        );
      case 'remove':
        _needWrite(name, ref);
        _edit(name, (library) => library.withoutTheme(theme));
      default:
        ApiPart.unknown(ref, name);
    }
    return undefined;
  }

  Object? _callToken(
    PluginRef ref,
    String name,
    Object? first,
    Object? second,
  ) {
    final token = _tokenOf(ref);
    if (token == null) {
      if (name == 'remove') return undefined;
      throw NotValid(name, ref.id);
    }
    switch (name) {
      case 'duplicate':
        _needWrite(name, ref);
        return _saveToken(
          name,
          ref,
          set: token.set,
          type: token.type,
          name: _copyName(token.name, [
            ..._library(ref)[token.set]!.tokens.keys,
          ]),
          value: token.value,
          description: token.description,
        );
      case 'remove':
        _needWrite(name, ref);
        final reason = api.change(() => editor.tokens.remove(token));
        if (reason != null) throw NotValid(name, reason);
      case 'applyToShapes':
        applyToShapes(name, ref, api.needShapes(name, first), second);
      case 'applyToSelected':
        applyToShapes(name, ref, [
          for (final id in editor.selection) ?api.refOf(id),
        ], first);
      default:
        ApiPart.unknown(ref, name);
    }
    return undefined;
  }

  // --- Applying -----------------------------------------------------------

  /// Attribute in the file → name in the interface.
  static const Map<String, String> _attrs = {
    'r1': 'borderRadiusTopLeft',
    'r2': 'borderRadiusTopRight',
    'r3': 'borderRadiusBottomRight',
    'r4': 'borderRadiusBottomLeft',
    'p1': 'paddingTop',
    'p2': 'paddingRight',
    'p3': 'paddingBottom',
    'p4': 'paddingLeft',
    'm1': 'marginTop',
    'm2': 'marginRight',
    'm3': 'marginBottom',
    'm4': 'marginLeft',
    'fontFamily': 'fontFamilies',
  };

  static final Map<String, String> _fileAttrs = {
    for (final MapEntry(:key, :value) in _attrs.entries) value: key,
  };

  static final Set<String> _known = {
    for (final target in TokenTarget.values) ...target.attrs,
    ...strokeSides,
  };

  /// Tokens on [shape] as a plugin sees them.
  Json appliedTo(Shape shape) {
    final raw = asJson(shape.json['appliedTokens']) ?? const {};
    final whole = appliedTokens(shape)['strokeWidth'];
    return {
      for (final MapEntry(:key, :value) in raw.entries)
        _attrs[key] ?? key: value,
      'strokeWidth': ?whole,
      if (whole != null)
        for (final side in strokeSides) side: whole,
    };
  }

  void applyToShapes(
    String code,
    Object? ref,
    List<PluginRef> targets,
    Object? properties,
  ) {
    if (ref is! PluginRef || ref.kind != 'token') {
      throw NotValid(code, ref);
    }
    Set<String>? attrs;
    if (properties != null) {
      if (properties is! List) throw NotValid(code, properties);
      attrs = {for (final name in properties) _fileAttrs[name] ?? '$name'};
      if (!attrs.every(_known.contains)) throw NotValid(code, properties);
    }
    for (final target in targets) {
      api.needWrite(code, on: target);
    }
    if (targets.isEmpty) api.needWrite(code);
    final token = _tokenOf(ref);
    if (token == null) throw NotValid(code, ref.id);
    final library = _library(ref);
    final values = resolveTokens(_allTokens(library, token.set));
    if (values[token.name]?.value == null) throw NotValid(code, token.value);
    final shapes = [for (final target in targets) api.needShape(target)];
    if (attrs != null &&
        attrs.any(strokeSides.contains) &&
        shapes.any((shape) => !shape.hasStrokeSides)) {
      throw NotValid(code, perSideMessage);
    }
    final wanted = {
      for (final shape in shapes)
        shape: attrs ?? editor.tokens.usualAttrs(shape, token),
    };
    // Applied a second time, it is detached again, as in Penpot.
    final isOn =
        shapes.isNotEmpty &&
        wanted.entries.every((entry) {
          final now = asJson(entry.key.json['appliedTokens']) ?? const {};
          final whole = appliedTokens(entry.key);
          return entry.value.isNotEmpty &&
              entry.value.every(
                (attr) =>
                    now[attr] == token.name || whole[attr] == token.name,
              );
        });
    api.change(() {
      if (isOn) {
        editor.tokens.detach(token.name, wanted);
      } else {
        editor.tokens.attach(token, wanted, values);
      }
    });
  }
}
