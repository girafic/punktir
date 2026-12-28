import 'package:flutter_test/flutter_test.dart';
import 'package:punktir/editor/shape_factory.dart';
import 'package:punktir/format/document_edit.dart';
import 'package:punktir/format/json_utils.dart';
import 'package:punktir/format/token_store.dart';
import 'package:punktir/model/document.dart';
import 'package:punktir/model/tokens.dart';
import 'package:punktir/online/file_changes.dart';
import 'package:punktir/online/token_changes.dart';

import 'token_sets.dart';

const _migrated = '0027-separate-tokens-status';

Json _token(String type, Object value, [String description = '']) => {
  r'$type': type,
  r'$value': value,
  r'$description': description,
};

/// A set the way Penpot keeps it.
class _ServerSet {
  _ServerSet(this.id);

  final String id;

  /// Identifier → token.
  final Map<String, Json> tokens = {};
}

/// Tokens of a file on the server, plus what is active. [apply] replays changes
/// like `process-change` in Penpot 2.20.0.
class _ServerTokens {
  _ServerTokens(TokenLibrary library) {
    var next = 0;
    for (final set in library.sets) {
      final stored = _ServerSet('set-${next++}');
      for (final token in set.tokens.values) {
        final id = 'token-${next++}';
        stored.tokens[id] = {
          'id': id,
          'name': token.name,
          'type': token.typeName,
          'value': token.value,
          'description': token.description,
        };
      }
      _put(tree, set.name.split('/'), stored);
    }
    for (final theme in library.themes) {
      themes['theme-${next++}'] = {
        'name': theme.name,
        'group': theme.group,
        'externalId': theme.id,
        'sets': {...theme.sets},
      };
    }
    status(library.status);
  }

  /// Folders are maps, their keys start with `G-`, those of the sets with `S-`.
  final Map<String, Object> tree = {};
  final Map<String, Json> themes = {};
  Set<String> activeThemes = {};
  Set<String> activeSets = {};
  String? source;
  bool keepsOwnStatus = false;

  void status(Json names) {
    activeThemes = {
      for (final path in asStringList(names['activeThemes']))
        themes.keys.firstWhere((id) => _pathOf(themes[id]!) == path),
    };
    activeSets = {
      for (final name in asStringList(names['activeSets'])) sets[name]!.id,
    };
  }

  static String _pathOf(Json theme) => '${theme['group']}/${theme['name']}';

  /// All sets, from top to bottom.
  Map<String, _ServerSet> get sets {
    final result = <String, _ServerSet>{};
    void visit(Map<String, Object> level, String prefix) {
      for (final MapEntry(:key, :value) in level.entries) {
        final name = '$prefix${key.substring(2)}';
        switch (value) {
          case final _ServerSet set:
            result[name] = set;
          case final Map<String, Object> group:
            visit(group, '$name/');
        }
      }
    }

    visit(tree, '');
    return result;
  }

  static void _put(Map<String, Object> level, List<String> path, Object item) {
    if (path.length == 1) {
      level['${item is _ServerSet ? 'S' : 'G'}-${path.single}'] = item;
      return;
    }
    final group = level['G-${path.first}'] ??= <String, Object>{};
    _put(group as Map<String, Object>, path.sublist(1), item);
  }

  static void _remove(Map<String, Object> level, List<String> path) {
    if (path.length == 1) {
      expect(level.remove('S-${path.single}'), isNotNull);
      return;
    }
    final group = level['G-${path.first}']! as Map<String, Object>;
    _remove(group, path.sublist(1));
    if (group.isEmpty) level.remove('G-${path.first}');
  }

  String _nameOf(String setId) =>
      sets.entries.firstWhere((entry) => entry.value.id == setId).key;

  void _renameInThemes(String old, String? name) {
    for (final theme in themes.values) {
      final names = theme['sets'] as Set<String>;
      if (names.remove(old) && name != null) names.add(name);
    }
  }

  void apply(List<Json> changes) {
    for (final change in changes) {
      final id = change['id'] as String?;
      final attrs = asJson(change['attrs']);
      switch (change['type']) {
        case 'set-token-set' when attrs == null:
          final name = _nameOf(id!);
          _remove(tree, name.split('/'));
          _renameInThemes(name, null);
        case 'set-token-set':
          expect(sets.values.map((set) => set.id), isNot(contains(id)));
          _put(tree, '${attrs!['name']}'.split('/'), _ServerSet(id!));
        case 'set-token':
          final set = sets.values.firstWhere((s) => s.id == change['setId']);
          final tokenId = change['tokenId'] as String;
          if (attrs == null) {
            expect(set.tokens.remove(tokenId), isNotNull);
          } else {
            set.tokens[tokenId] = attrs;
          }
          final names = [for (final token in set.tokens.values) token['name']];
          expect(names.toSet(), hasLength(names.length), reason: '$change');
        case 'set-token-theme' when attrs == null:
          expect(themes.remove(id), isNotNull);
          activeThemes.remove(id);
        case 'set-token-theme':
          themes[id!] = {...attrs!, 'sets': asStringList(attrs['sets']).toSet()}
            ..remove('id')
            ..remove('description')
            ..remove('isSource');
        case 'move-token-set' || 'move-token-set-group':
          _move(change, isGroup: change['type'] == 'move-token-set-group');
        case 'set-tokens-status':
          activeThemes = asStringList(change['themeIds']).toSet();
          activeSets = asStringList(change['setIds']).toSet();
        case 'set-own-tokens-status':
          keepsOwnStatus = change['setIds'] != null;
        case 'set-tokens-source':
          source = change['libraryId'] as String?;
        default:
          fail('Unknown change $change');
      }
    }
  }

  void _move(Json change, {required bool isGroup}) {
    final from = asStringList(change['fromPath']);
    final to = asStringList(change['toPath']);
    final before = change['beforePath'];
    if (from.join('/') != to.join('/')) {
      expect((isGroup, before), (false, null));
      final set = sets[from.join('/')]!;
      _put(tree, to, set);
      _remove(tree, from);
      _renameInThemes(from.join('/'), to.join('/'));
      return;
    }
    var level = tree;
    for (final part in from.take(from.length - 1)) {
      level = level['G-$part']! as Map<String, Object>;
    }
    final key = '${isGroup ? 'G' : 'S'}-${from.last}';
    final next = before == null
        ? null
        : '${change['beforeGroup'] == true ? 'G' : 'S'}-${asStringList(before).last}';
    expect(level, contains(key));
    if (next != null) expect(level, contains(next));
    final entries = [
      for (final entry in level.entries)
        if (entry.key != key) entry,
    ];
    entries.insert(
      next == null
          ? entries.length
          : entries.indexWhere((entry) => entry.key == next),
      MapEntry(key, level[key]!),
    );
    level
      ..clear()
      ..addEntries(entries);
  }

  /// `tokens-lib` in the verbose notation of Transit.
  Json get transit {
    Json ordered(Map<String, Object?> map) => {
      '~#ordered-map': [
        for (final MapEntry(:key, :value) in map.entries) [key, value],
      ],
    };
    Object? node(Object value, String name) => switch (value) {
      final _ServerSet set => {
        '~#penpot/token-set': {
          '~:id': '~u${set.id}',
          '~:name': name,
          '~:description': '',
          '~:modified-at': '~m1766570000000',
          '~:tokens': ordered({
            for (final token in set.tokens.values)
              '${token['name']}': {
                '~#penpot/token': {
                  '~:id': '~u${token['id']}',
                  '~:name': token['name'],
                  '~:type': '~:color',
                  '~:value': token['value'],
                },
              },
          }),
        },
      },
      final Map<String, Object> group => ordered({
        for (final MapEntry(:key, :value) in group.entries)
          key: node(value, '$name/${key.substring(2)}'),
      }),
      _ => null,
    };
    return {
      '~#penpot/tokens-lib': {
        '~:sets': ordered({
          for (final MapEntry(:key, :value) in tree.entries)
            key: node(value, key.substring(2)),
        }),
        '~:themes': ordered({
          '': ordered({
            'hidden': {
              '~#penpot/token-theme': {
                '~:id': '~u$kRootId',
                '~:name': 'hidden',
                '~:external-id': '',
              },
            },
          }),
          for (final group in {for (final t in themes.values) '${t['group']}'})
            'Group $group': ordered({
              for (final MapEntry(key: id, value: theme) in themes.entries)
                if (theme['group'] == group)
                  '${theme['name']}': {
                    '~#penpot/token-theme': {
                      '~:id': '~u$id',
                      '~:name': theme['name'],
                      '~:group': theme['group'],
                      '~:external-id': theme['externalId'],
                      '~:sets': {
                        '~#set': [...theme['sets'] as Set<String>],
                      },
                    },
                  },
            }),
        }),
        '~:active-themes': {
          '~#set': ['/hidden'],
        },
      },
    };
  }

  /// Everything without identifiers, the sets in their order.
  Json get summary => {
    'sets': [
      for (final MapEntry(:key, :value) in sets.entries)
        [
          key,
          {
            for (final token in value.tokens.values)
              '${token['name']}': {...token}..remove('id'),
          },
        ],
    ],
    'themes': {
      for (final theme in themes.values)
        '${theme['externalId']}': [
          _pathOf(theme),
          (theme['sets'] as Set<String>).toList()..sort(),
        ],
    },
    'activeThemes': {for (final id in activeThemes) _pathOf(themes[id]!)},
    'activeSets': {for (final id in activeSets) _nameOf(id)},
  };
}

void main() {
  /// Empty file from a current Penpot.
  PenpotDocument file(String name) {
    final document = blankDocument(name, newId);
    final path = 'files/${document.mainFileId}.json';
    return withJsonEntry(document, path, {
      ...document.jsonOf(path)!,
      'migrations': [_migrated],
    });
  }

  PenpotDocument withTokens(PenpotDocument document, TokenLibrary library) =>
      TokenStore(document, document.mainFileId).write(library);

  TokenLibrary tokensOf(PenpotDocument document) =>
      TokenStore(document, document.mainFileId).library;

  final base = TokenLibrary({
    'ground': {
      'tint': {
        'red': _token('color', '#ff0000'),
        'blue': _token('color', '#0000ff'),
      },
    },
    'mode/light': {'surface': _token('color', '#ffffff')},
    'mode/dark': {'surface': _token('color', '#101010')},
    'brand': {'radius': _token('borderRadius', '4', 'Cards')},
    r'$themes': [
      for (final (id, name, set) in [
        ('a', 'Light', 'mode/light'),
        ('b', 'Dark', 'mode/dark'),
      ])
        {
          'id': id,
          'name': name,
          'group': 'Mode',
          'selectedTokenSets': {'ground': 'enabled', set: 'enabled'},
        },
    ],
    r'$metadata': {
      'tokenSetOrder': ['ground', 'mode/light', 'mode/dark', 'brand'],
      'activeThemes': ['Mode/Light'],
      'activeSets': ['ground', 'mode/light'],
    },
  });

  /// Sends the step from [before] to [after] to a server, compares the result
  /// and returns the changes.
  List<Json> sent(TokenLibrary before, TokenLibrary after) {
    final from = withTokens(file('tokens'), before);
    final id = from.mainFileId;
    final to = withTokens(from, after);
    final server = _ServerTokens(tokensOf(from));
    final isSame =
        before.hasSameTokens(after) && sameJson(before.status, after.status);
    expect(FileChanges.between(from, to, id).missing, isSame ? isEmpty : {id});
    final result = FileChanges.between(
      from,
      to,
      id,
      tokens: {id: RemoteTokens.fromTransit(server.transit)},
    );
    expect(result.blockers, isEmpty);
    expect(result.missing, isEmpty);
    server.apply(result.changes);
    expect(server.summary, _ServerTokens(tokensOf(to)).summary);
    return result.changes;
  }

  List<Object?> typesOf(List<Json> changes) => [
    for (final change in changes) change['type'],
  ];

  test('only the changed token, and an identifier stays when renaming', () {
    final value = base.withToken(
      'ground',
      name: 'tint.red',
      type: TokenType.color,
      value: '#ee0000',
    );
    final changes = sent(base, value);
    expect(changes, hasLength(1));
    expect(changes.single['tokenId'], 'token-1');
    expect(changes.single['attrs'], {
      'id': 'token-1',
      'name': 'tint.red',
      'type': 'color',
      'value': '#ee0000',
      'description': '',
    });

    final renamed = base.withToken(
      'ground',
      name: 'tint.signal',
      old: 'tint.red',
      type: TokenType.color,
      value: '#ff0000',
    );
    expect(sent(base, renamed).single['tokenId'], 'token-1');
    expect(typesOf(sent(base, base.withoutToken('ground', 'tint.blue'))), [
      'set-token',
    ]);
  });

  test('create, rename, delete and order sets', () {
    final added = base
        .withSet('mode/contrast', {'surface': _token('color', '#000000')})
        .withSet('new');
    expect(typesOf(sent(base, added)), [
      'set-token-set',
      'set-token-set',
      'set-token',
    ]);
    final renamed = base.withRenamedSet('mode/light', 'mode/day');
    final changes = sent(base, renamed);
    expect(typesOf(changes), contains('move-token-set'));
    expect(typesOf(changes), isNot(contains('set-token-set')));

    expect(
      typesOf(sent(base, base.withoutSet('mode/light'))),
      containsAll(['set-token-set', 'set-tokens-status']),
    );
    // Into another folder too, and with a set of the same name.
    sent(base, base.withRenamedSet('mode/light', 'brand/light'));
    sent(base, base.withRenamedSet('brand', 'mode/dark/brand'));
    for (var i = 0; i < 4; i++) {
      sent(base, movedSet(base, 'brand', i));
      sent(base, movedSet(base, 'ground', i));
      sent(added, movedSet(added, 'mode/contrast', i));
      sent(added, movedSet(base, 'mode/dark', i));
      sent(base, movedSet(added, 'new', i));
    }
    // A whole folder, and out of it.
    final mode = base.setTree.firstWhere((node) => node.isGroup);
    for (final node in base.setTree) {
      if (node != mode) sent(base, base.withMovedSets(mode, '', node));
    }
    sent(base, base.withMovedSets(mode, ''));
    sent(base, base.withMovedSets(mode, 'more'));
    sent(base, base.withMovedSets(mode.children.last, ''));
    sent(
      base,
      base.withRenamedSets(TokenLibrary.setRenames(mode, name: 'scheme')),
    );
    sent(base, base.withCopiedSet('mode/dark'));
    sent(added, base);
    sent(base, TokenLibrary(const {}).withSet('brand new'));
    sent(TokenLibrary(const {}).withSet('x'), base);
  });

  test('themes and what is active', () {
    final night = base.themes.last;
    expect(sent(base, base.withThemeActive(night, active: true)), [
      {
        'type': 'set-tokens-status',
        'themeIds': ['theme-10'],
        'setIds': ['set-0', 'set-5'],
      },
    ]);
    expect(typesOf(sent(base, base.withSetActive('brand', active: true))), [
      'set-tokens-status',
    ]);
    final id = newId();
    final more = base.withTheme(
      id: id,
      group: 'Brand',
      name: 'Round',
      sets: {'brand'},
    );
    final changes = sent(base, more);
    expect(changes.first['id'], id);
    sent(more, base);
    sent(base, base.withoutTheme(base.themes.first));
    sent(
      base,
      base.withTheme(id: 'a', group: 'Mode', name: 'Day', sets: {'ground'}),
    );
  });

  test("composite values in Penpot's notation", () {
    final values = <String, (TokenType, Object)>{
      'font': (TokenType.fontFamily, 'Inter, Arial'),
      'style': (
        TokenType.typography,
        {
          'fontFamilies': ['Inter'],
          'fontSizes': '16',
          'lineHeights': '1.5',
        },
      ),
      'reference': (TokenType.typography, '{style}'),
      'shadow': (
        TokenType.shadow,
        [
          {'offsetX': '0', 'offsetY': '2', 'blur': '4', 'color': '#000'},
        ],
      ),
    };
    var after = base;
    for (final MapEntry(key: name, value: (type, value)) in values.entries) {
      after = after.withToken('brand', name: name, type: type, value: value);
    }
    final from = withTokens(file('tokens'), base);
    final id = from.mainFileId;
    final changes = FileChanges.between(
      from,
      withTokens(from, after),
      id,
      tokens: {
        id: RemoteTokens.fromTransit(_ServerTokens(tokensOf(from)).transit),
      },
    ).changes;
    final attrs = {
      for (final change in changes)
        // ignore: use_null_aware_elements
        if (asJson(change['attrs']) case final attrs?) attrs['name']: attrs,
    };
    expect(attrs['font']!['value'], ['Inter', 'Arial']);
    expect(attrs['font']!['type'], 'fontFamilies');
    expect(attrs['style']!['value'], {
      'fontFamily': ['Inter'],
      'fontSize': '16',
      'lineHeight': '1.5',
    });
    expect(attrs['reference']!['value'], '{style}');
    expect(attrs['shadow']!['value'], [
      {
        'offsetX': '0',
        'offsetY': '2',
        'blur': '4',
        'color': '#000',
        'inset': false,
      },
    ]);
  });

  test('tokens of a library as the source, and back', () {
    final app = withTokens(file('App'), base);
    final brand = withTokens(
      file('Brand'),
      base.withThemeActive(base.themes.last, active: true),
    );
    final id = app.mainFileId;
    final other = brand.mainFileId;
    final both = app.copyWith(
      pages: [...app.pages, ...brand.pages],
      entries: {...brand.entries, ...app.entries},
    );
    // Linked already, linking itself goes another way.
    final linked = withJsonEntry(both, 'manifest.json', {
      ...both.jsonOf('manifest.json')!,
      'relations': [
        [id, other],
      ],
    });
    final theirs = TokenStore(linked, id).withSource(other);
    final own = _ServerTokens(tokensOf(app));
    final ids = {
      id: RemoteTokens.fromTransit(own.transit),
      other: RemoteTokens.fromTransit(_ServerTokens(tokensOf(brand)).transit),
    };
    final away = FileChanges.between(linked, theirs, id, tokens: ids);
    expect(FileChanges.between(linked, theirs, id).missing, {id, other});
    own.apply(away.changes);
    expect((own.source, own.keepsOwnStatus), (other, true));
    expect(own.activeThemes, {'theme-10'});

    final back = TokenStore(theirs, id).withSource(id);
    own.apply(FileChanges.between(theirs, back, id, tokens: ids).changes);
    expect((own.source, own.keepsOwnStatus), (null, false));
    expect(own.activeThemes, {'theme-9'});
  });

  test('older servers keep the state differently', () {
    final old = blankDocument('Alt', newId);
    final next = withTokens(old, base);
    final result = FileChanges.between(old, next, old.mainFileId);
    expect(result.blockers, ['Design tokens']);
    expect(result.changes, isEmpty);
  });
}
