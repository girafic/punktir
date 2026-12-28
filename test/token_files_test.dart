import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:archive/archive.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:punktir/editor/editor_controller.dart';
import 'package:punktir/editor/shape_factory.dart';
import 'package:punktir/editor/token_apply.dart';
import 'package:punktir/format/json_utils.dart';
import 'package:punktir/format/penpot_package.dart';
import 'package:punktir/format/token_files.dart';
import 'package:punktir/model/tokens.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  TokenImport read(Map<String, Object?> files) => readTokenFiles({
    for (final MapEntry(:key, :value) in files.entries)
      key: value is String ? value : jsonEncode(value),
  }, newId: newId);

  Json token(Object value, [String? type]) => {
    r'$value': value,
    r'$type': ?type,
  };

  Map<String, Object?> values(TokenImport import, [String? set]) => {
    for (final token
        in (set == null ? import.library.sets.single : import.library[set])!
            .tokens
            .values)
      token.name: token.value,
  };

  group('Reading tokens', () {
    test('a file without sets: its name becomes the set', () {
      final result = read({
        'brand.json': {
          'tint': {
            r'$type': 'color',
            r'$description': 'All colors',
            'red': token('#ff0000'),
            'dark': {'red': token('{tint.red}')},
          },
          'gap': token(8, 'spacing'),
        },
      });
      expect(result.library.sets.single.name, 'brand');
      expect(values(result), {
        'tint.red': '#ff0000',
        'tint.dark.red': '{tint.red}',
        'gap': 8,
      });
      expect(result.library.active['tint.dark.red']!.type, TokenType.color);
      // Otherwise it would look as if the import had done nothing.
      expect(result.library.activeSets, {'brand'});
      expect(result.skipped, isEmpty);
    });

    test('Tokens Studio: fields without \$, sets and themes', () {
      final result = read({
        'tokens.json': {
          'core': {
            'shadow': {
              'type': 'boxShadow',
              'value': {
                'x': '0',
                'y': 4,
                'blur': 8,
                'spread': 0,
                'color': '#00000040',
                'type': 'innerShadow',
              },
            },
            'title': {
              'type': 'typography',
              'description': 'Heading',
              'value': {
                'fontFamily': "'Work Sans', sans-serif",
                'fontSize': '{size}',
                'paragraphSpacing': '0',
              },
            },
            'size': {'type': 'fontSizes', 'value': '24'},
            'fade': {'type': 'gradient', 'value': 'x'},
            'value': {
              'type': {'type': 'color', 'value': '#fff'},
            },
          },
          'dark': {
            'size': {'type': 'fontSizes', 'value': '20'},
          },
          r'$themes': [
            {
              'id': 'a',
              'name': 'Light',
              'group': 'Mode',
              'selectedTokenSets': {'core': 'source', 'dark': 'disabled'},
            },
            {
              'id': 'b',
              'name': 'Dark',
              'group': 'Mode',
              'selectedTokenSets': [
                {'id': 'dark', 'status': 'enabled'},
                {'id': 'missing', 'status': 'enabled'},
              ],
            },
          ],
          r'$metadata': {
            'tokenSetOrder': ['dark', 'core'],
          },
        },
      });
      final library = result.library;
      expect([for (final set in library.sets) set.name], ['dark', 'core']);
      final core = values(result, 'core');
      expect(core['shadow'], [
        {
          'offsetX': '0',
          'offsetY': 4,
          'blur': 8,
          'spread': 0,
          'color': '#00000040',
          'inset': true,
        },
      ]);
      expect(core['title'], {
        'fontFamilies': ['Work Sans', 'sans-serif'],
        'fontSizes': '{size}',
      });
      expect(library['core']!.tokens['title']!.description, 'Heading');
      expect(core.keys, contains('value.type'));
      expect(result.skipped, {
        'Type “gradient” does not exist in Penpot': ['core: fade'],
      });
      expect(library.themes[1].sets, {'dark'});
      // The file does not say what is active: the first theme of the group.
      expect(library.activeThemes.single.name, 'Light');
      expect(library.activeSets, {'core'});
    });

    test('DTCG 2025.10: dimensions, color spaces, pointers and \$root', () {
      final result = read({
        'x.json': {
          'edge': token({'value': 1.5, 'unit': 'rem'}, 'dimension'),
          'red': token({
            'colorSpace': 'oklch',
            'components': [0.628, 0.25768, 29.234],
            'alpha': 0.5,
          }, 'color'),
          'p3': token({
            'colorSpace': 'rec2020',
            'components': [1, 1, 1],
            'hex': '#FAFAFA',
          }, 'color'),
          'foreign': token({
            'colorSpace': 'rec2020',
            'components': [1, 1, 1],
          }, 'color'),
          'accent': {
            r'$type': 'color',
            r'$root': token('{red}'),
            'matt': {r'$ref': '#/accent/\$root'},
            'pointer': {r'$ref': '#/red/\$value'},
          },
          'without': token('{accent.pointer}'),
          'nothing': token('5'),
        },
      });
      expect(values(result), {
        'edge': '1.5rem',
        'red': '#ff000080',
        'p3': '#fafafa',
        'accent': '{red}',
        'accent.pointer': '{red}',
        'without': '{accent.pointer}',
      });
      expect(result.library.active['without']!.type, TokenType.color);
      expect(result.skipped, {
        'Value cannot be read': ['foreign', 'accent.matt'],
        'No type given': ['nothing'],
      });
    });

    test('\$extends takes over a group, in a circle too', () {
      final result = read({
        'x.json': {
          'button': {
            r'$type': 'color',
            'ground': token('#111111'),
            'text': token('#ffffff'),
          },
          'warning': {
            r'$extends': '{button}',
            'ground': token('#ff0000', 'color'),
          },
          'a': {r'$extends': '{b}', 'x': token(1, 'number')},
          'b': {r'$extends': '{a}', 'y': token(2, 'number')},
        },
      });
      expect(values(result), {
        'button.ground': '#111111',
        'button.text': '#ffffff',
        'warning.ground': '#ff0000',
        'warning.text': '#ffffff',
        'a.x': 1,
        'a.y': 2,
        'b.x': 1,
        'b.y': 2,
      });
    });

    test('several files: paths are sets, the common folder is not', () {
      final result = read({
        'tokens/base.json': {'a': token(1, 'number')},
        'tokens/mode/light.json': {'b': token(2, 'number')},
        'tokens/broken.json': '{',
        r'tokens/$metadata.json': {
          'tokenSetOrder': ['mode/light', 'base'],
          'activeSets': ['base'],
        },
        r'tokens/$themes.json': <Object>[],
        'tokens/.DS_Store': 'x',
      });
      expect(
        [for (final set in result.library.sets) set.name],
        ['mode/light', 'base'],
      );
      expect(result.library.activeSets, {'base'});
      expect(result.skipped, {
        'Not valid JSON': ['tokens/broken.json'],
      });
    });

    test('unusable names and files', () {
      final result = read({
        'x.json': {
          'Primary 500': token('#fff', 'color'),
          'ok': token('#fff', 'color'),
          'loose': 5,
        },
      });
      expect(values(result).keys, ['ok']);
      expect(result.skipped, {
        'Characters that are not allowed in the name': ['Primary 500'],
        'Value cannot be read': ['loose'],
      });
      for (final content in ['{', '[]', '{}', '{"a": {"b": {}}}']) {
        expect(
          () => read({'x.json': content}),
          throwsA(isA<PenpotFormatException>()),
          reason: content,
        );
      }
    });
  });

  group('Writing tokens', () {
    test('one file and a ZIP give the same when read', () {
      final library =
          read({
                'x.json': {
                  'a': {
                    'b': token('#ff0000', 'color'),
                    r'$root': token('{a.b}', 'color'),
                  },
                  'm': token(4, 'spacing'),
                },
              }).library
              .withSet('mode/dark')
              .withTheme(id: 't', group: 'Mode', name: 'Dark', sets: {'x'});
      final whole = readTokenFiles({
        'tokens.json': tokenFileOf(library),
      }, newId: newId);
      final zip = tokenZipOf(library);
      expect(ZipDecoder().decodeBytes(zip).files.map((f) => f.name), [
        'x.json',
        'mode/dark.json',
        r'$themes.json',
        r'$metadata.json',
      ]);
      final split = readTokenFiles(tokenFilesIn(zip), newId: newId);
      for (final again in [whole.library, split.library]) {
        expect(again.active.keys, ['a.b', 'a', 'm']);
        expect(again.active['a']!.value, '{a.b}');
        expect(again.themes.single.name, 'Dark');
        expect(again.activeSets, library.activeSets);
      }
      expect(sameJson(whole.library.json, split.library.json), isTrue);
    });

    test('not a ZIP', () {
      expect(
        () => tokenFilesIn(Uint8List.fromList([0x50, 0x4B, 1, 2])),
        throwsA(isA<PenpotFormatException>()),
      );
    });
  });

  group('token and group with the same name', () {
    final library = TokenLibrary({
      'S': {
        'a': {r'$root': token('#111111', 'color'), 'b': token('{a}', 'color')},
      },
    });

    test('read, change, rename and delete', () {
      expect(library['S']!.tokens.keys, ['a', 'a.b']);
      final changed = library.withToken(
        'S',
        name: 'a',
        type: TokenType.color,
        value: '#222222',
      );
      expect(changed['S']!.tokens['a']!.value, '#222222');
      expect(changed['S']!.tokens.keys, ['a', 'a.b']);
      final renamed = library.withToken(
        'S',
        name: 'c',
        type: TokenType.color,
        value: '#111111',
        old: 'a',
      );
      expect(renamed['S']!.tokens.keys, ['a.b', 'c']);
      expect(renamed['S']!.tokens['a.b']!.value, '{c}');
      expect(library.withoutToken('S', 'a')['S']!.tokens.keys, ['a.b']);
      expect(library.withoutToken('S', 'a.b')['S']!.tokens.keys, ['a']);
    });
  });

  test('import replaces everything and affects linked shapes', () {
    final editor = EditorController()
      ..open(
        PenpotPackage.decode(File('assets/demo.penpot').readAsBytesSync()),
      );
    addTearDown(editor.dispose);
    final id = editor.page!.objects.values
        .firstWhere((shape) => shape.name == 'Rotated')
        .id;
    editor.select([id]);
    final tokens = editor.tokens;
    expect(
      tokens.save(
        'Alt',
        name: 'accent',
        type: TokenType.color,
        value: '#123456',
      ),
      isNull,
    );
    expect(tokens.apply(tokens.library.active['accent']!), isNull);
    tokens.replaceWith(
      read({
        'new.json': {'accent': token('#abcdef', 'color')},
      }),
    );
    expect(tokens.library.sets.single.name, 'new');
    expect(appliedTokens(editor.page![id]!).values, contains('accent'));
    expect(hexOf(editor.page![id]!.fills.first.color!), '#abcdef');
    editor.undo();
    expect(tokens.library.sets.single.name, 'Alt');
    expect(hexOf(editor.page![id]!.fills.first.color!), '#123456');
  });
}
