import 'dart:convert';
import 'dart:io';
import 'dart:ui';

import 'package:flutter_test/flutter_test.dart';
import 'package:punktir/editor/color_tokens.dart';
import 'package:punktir/editor/editor_controller.dart';
import 'package:punktir/editor/layout_edit.dart';
import 'package:punktir/editor/token_apply.dart';
import 'package:punktir/editor/token_values.dart';
import 'package:punktir/format/json_utils.dart';
import 'package:punktir/format/penpot_package.dart';
import 'package:punktir/model/css_color.dart';
import 'package:punktir/model/shape.dart';
import 'package:punktir/model/token_sets.dart';
import 'package:punktir/model/token_tree.dart';
import 'package:punktir/model/tokens.dart';

import 'token_sets.dart';

Json _leaf(String type, Object value) => {r'$type': type, r'$value': value};

/// Two color worlds on common foundations, the way Penpot writes them.
Json _file() => {
  'Base': {
    'base': _leaf('dimension', '4'),
    'space': {
      'sm': _leaf('spacing', '{base} * 2'),
      'md': _leaf('spacing', '{base}*4'),
    },
    'blue': _leaf('color', 'rgb(0 102 255)'),
  },
  'Light': {
    'bg': _leaf('color', '#ffffff'),
    'accent': _leaf('color', '{blue}'),
  },
  'Dark': {
    'bg': _leaf('color', '#101010'),
    'accent': _leaf('color', 'rgba({blue-dark}, 0.5)'),
    'blue-dark': _leaf('color', '#003388'),
  },
  r'$themes': [
    for (final (id, name, group, sets) in [
      ('t0', 'Always', 'Ground', ['Base']),
      ('t1', 'Light', 'Mode', ['Light']),
      ('t2', 'Dark', 'Mode', ['Dark']),
    ])
      {
        'id': id,
        'name': name,
        'group': group,
        'description': '',
        'is-source': false,
        'selectedTokenSets': {for (final set in sets) set: 'enabled'},
      },
  ],
  r'$metadata': {
    'tokenSetOrder': ['Base', 'Light', 'Dark'],
    'activeThemes': ['Ground/Always', 'Mode/Light'],
    'activeSets': ['Base', 'Light'],
  },
};

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  final bytes = File('assets/demo.penpot').readAsBytesSync();

  group('colors in CSS notation', () {
    for (final (text, hex, opacity) in [
      ('#F00', '#ff0000', 1.0),
      ('#11223380', '#112233', 0.502),
      ('rgb(107 137 141)', '#6b898d', 1.0),
      ('rgba(255, 128, 0, .25)', '#ff8000', 0.25),
      ('rgb(255 128 0 / 50%)', '#ff8000', 0.5),
      ('hsl(120, 100%, 50%)', '#00ff00', 1.0),
      ('hwb(0 0% 0%)', '#ff0000', 1.0),
      ('oklch(62.8% 0.25768 29.234)', '#ff0000', 1.0),
      ('oklab(0.45201 -0.03245 -0.31153 / 50%)', '#0000ff', 0.5),
      ('lab(100 0 0)', '#ffffff', 1.0),
      ('color(display-p3 1 1 1)', '#ffffff', 1.0),
      ('color(srgb 0.2 0.4 0.6)', '#336699', 1.0),
      ('rgba(#003388, 0.5)', '#003388', 0.5),
      ('RebeccaPurple', '#663399', 1.0),
      ('transparent', '#000000', 0.0),
    ]) {
      test(text, () {
        final color = parseCssColor(text);
        expect(color?.hex, hex);
        expect(color?.opacity, closeTo(opacity, 1e-9));
      });
    }

    test('unreadable ones become null', () {
      for (final text in ['', '112233', '#12', 'rgb(1,2)', 'sky', '#ggg']) {
        expect(parseCssColor(text), isNull, reason: text);
      }
    });
  });

  group('Resolving', () {
    ResolvedToken single(String type, Object value, [Json more = const {}]) {
      final library = TokenLibrary({
        'S': {...more, 't': _leaf(type, value)},
        r'$metadata': {
          'activeSets': ['S'],
        },
      });
      return resolveTokens(library.active)['t']!;
    }

    test('references, formulas and units', () {
      expect(single('spacing', '12').value, 12);
      expect(single('spacing', '12px').value, 12);
      expect(single('spacing', '1.5rem').value, 24);
      expect(single('spacing', '(2 + 4px) * 2').value, 12);
      expect(single('spacing', '10 / 3').value, 3.3333);
      final more = {
        'a': _leaf('dimension', '{b}+1'),
        'b': _leaf('number', '-2'),
      };
      expect(single('sizing', '8 - {a}', more).value, 9);
      expect(single('opacity', '40%').value, 0.4);
    });

    test('errors name the reason', () {
      expect(single('spacing', '{missing}').error, contains('missing'));
      expect(single('spacing', '{t}*2').error, contains('itself'));
      expect(single('spacing', '4 8').error, isNotNull);
      expect(single('spacing', '').error, isNotNull);
      expect(single('opacity', '2').error, isNotNull);
      expect(single('borderWidth', '-1').error, isNotNull);
      expect(single('color', 'lighten(#fff, 10%)').error, contains('0.1'));
      expect(single('boolean', 'true').error, contains('boolean'));
    });

    // Expected values from the scripts of Tokenscript, recalculated in
    // JavaScript.
    for (final (value, hex) in [
      ('lighten({ruby}, 0.2)', '#ff3b2c'),
      ('Darken({ruby})', '#c40000'),
      ('saturate({ruby}, 1)', '#ff0000'),
      ('desaturate({ruby}, 0.5)', '#ca675a'),
      ('mix({ruby}, #1e90ff, 0.3)', '#e830a2'),
      ('lighten(#6911d4, 0.2)', '#8645fa'),
      ('darken(#6911d4)', '#4c00ac'),
      ('saturate(#6911d4, 1)', '#7d00ff'),
      ('desaturate(#6911d4, 0.5)', '#5e4998'),
      ('mix(#6911d4, dodgerblue, 0.3)', '#5d45e8'),
      ('lighten(#31efb8, {fifth})', '#42f9c2'),
      ('lighten(#31efb8, 1 / 5)', '#42f9c2'),
      ('saturate(#31efb8, 1)', '#00ffa0'),
      ('darken(saturate(#ffcc00, 1), 0.3)', '#d06000'),
      ('darken({rich}, 0.3)', '#d06000'),
      // White counts with the hue that results from the conversion.
      ('mix(red, white)', '#cfc65c'),
      ('mix(black, white, 0.25)', '#222222'),
      ('invert(#102030)', '#efdfcf'),
      ('lighten({ruby}, 0.2).to.hex()', '#ff3b2c'),
    ]) {
      test(value, () {
        final result = single('color', value, {
          'ruby': _leaf('color', '#ff0000'),
          'rich': _leaf('color', 'saturate(#ffcc00, 1)'),
          'fifth': _leaf('number', '0.2'),
        });
        expect(result.error, isNull);
        expect(result.value, (hex: hex, opacity: 1.0));
      });
    }

    test('colors with a new opacity and references in the channels', () {
      final more = {
        'c': _leaf('color', 'darken(#ff0000)'),
        'half': _leaf('opacity', '50%'),
        'n': _leaf('number', '100'),
      };
      for (final (value, hex, opacity) in [
        ('rgba({c}, 0.5)', '#c40000', 0.5),
        ('rgba({c}, {half})', '#c40000', 0.5),
        ('hsla(red, 25%)', '#ff0000', 0.25),
        ('rgb({n}, {n} * 2, 0)', '#64c800', 1.0),
        ('rgb({n} {n} 0 / {half})', '#646400', 0.5),
        ('hsl({n} + 20, 100%, 50%)', '#00ff00', 1.0),
        // Penpot does not take the opacity along in these functions.
        ('lighten(rgba(255, 0, 0, 0.5), 0.2)', '#ff3b2c', 1.0),
      ]) {
        final result = single('color', value, more);
        expect(result.error, isNull, reason: value);
        expect(result.value, (hex: hex, opacity: opacity), reason: value);
      }
    });

    test('math functions', () {
      final more = {'rem': _leaf('spacing', '1rem')};
      for (final (value, expected) in [
        ('round(10px / 3)', 3),
        ('round(2.5)', 3),
        ('ROUND(-2.5)', -2),
        ('round_to(3.14159, 2)', 3.14),
        ('min(12px, 8, 20)', 8),
        // The comparison is done without a unit, 4 is more than 1.
        ('max(4px, {rem})', 4),
        ('max({rem}, 1rem * 1.5)', 24),
        ('sum(1rem, 4px, 2)', 22),
        ('average(2, 4, 9)', 5),
        ('mod(-1, 4)', 3),
        ('remainder(-1, 4)', -1),
        ('pow(2px, 3)', 8),
        ('2 ^ 3 * 2', 16),
        ('sqrt(abs(-16))', 4),
        ('cbrt(27)', 3),
        ('hypot(3, 4)', 5),
        ('log(8, 2)', 3),
        ('ceil(pi())', 4),
        ('floor(sin(pi() / 2) * 10)', 10),
        ('200px + 10%', 220),
        ('50% * 200px', 100),
        ('1rem + 2', 48),
        ('(1 + 2)px', 3),
      ]) {
        final result = single('spacing', value, more);
        expect(result.error, isNull, reason: value);
        expect(result.value, expected, reason: value);
      }
      expect(single('opacity', '50% / 2').value, 0.25);
    });

    test('errors in formulas name the reason', () {
      for (final (type, value, reason) in [
        ('spacing', '1 / 0', 'by zero'),
        ('spacing', 'mod(4, 0)', 'by zero'),
        ('spacing', '1px * 2em', 'px and em'),
        ('spacing', 'foo(1)', '“foo()”'),
        ('spacing', 'ln(0)', '“ln()”'),
        ('spacing', 'pow(2)', 'is missing a value'),
        ('spacing', '#fff + 1', 'Colors cannot'),
        ('color', 'mix(red)', 'is missing a value'),
        ('color', 'lighten(12, 0.2)', 'needs a color here'),
        ('color', 'lighten(red', 'does not fit'),
        ('color', '12', 'does not fit'),
        ('spacing', 'red', 'does not fit'),
      ]) {
        final result = single(type, value);
        expect(result.value, isNull, reason: value);
        expect(result.error, contains(reason), reason: value);
      }
    });

    test('reference to fonts inside a list', () {
      final style = single(
        'typography',
        {
          'fontFamilies': ['{fam}', 'serif'],
        },
        {
          'fam': _leaf('fontFamilies', ['Inclusive Sans', 'Arial']),
        },
      );
      expect(style.value, {
        'fontFamilies': ['Inclusive Sans', 'Arial', 'serif'],
      });
    });

    test('font names and styles are not formulas', () {
      expect(single('fontWeights', 'Black').value, (
        weight: 900,
        italic: false,
      ));
      expect(single('fontFamilies', 'Tan, Inter (Display)').value, [
        'Tan',
        'Inter (Display)',
      ]);
      final style = single('typography', {
        'fontFamilies': 'Red',
        'fontWeights': 'black',
        'fontSizes': 'round(15.6)',
        'lineHeights': '12px * 2',
      });
      expect(style.value, {
        'fontFamilies': ['Red'],
        'fontWeights': (weight: 900, italic: false),
        'fontSizes': 16.0,
        'lineHeights': 1.5,
      });
    });

    test('Typographies', () {
      final more = {
        'size': _leaf('fontSizes', '20'),
        'fam': _leaf('fontFamilies', ['Inter', 'Arial']),
      };
      final style = single('typography', {
        'fontFamilies': '{fam}',
        'fontSizes': '{size}',
        'fontWeights': 'Semi Bold Italic',
        'lineHeights': '30px',
        'textCase': 'Uppercase',
      }, more);
      expect(style.error, isNull);
      expect(style.value, {
        'fontFamilies': ['Inter', 'Arial'],
        'fontSizes': 20.0,
        'fontWeights': (weight: 600, italic: true),
        'lineHeights': 1.5,
        'textCase': 'uppercase',
      });
      expect(
        (single('typography', {'fontSizes': '10', 'lineHeights': '140%'}).value!
            as Map)['lineHeights'],
        1.4,
      );
    });

    test('shadows, single ones and old notation too', () {
      final shadows = single('shadow', {
        'x': '1',
        'y': '2',
        'blur': '3',
        'spread': '0',
        'color': 'rgba(0,0,0,.5)',
        'type': 'innerShadow',
      });
      expect(shadows.value, [
        (
          x: 1.0,
          y: 2.0,
          blur: 3.0,
          spread: 0.0,
          color: (hex: '#000000', opacity: 0.5),
          inset: true,
        ),
      ]);
    });
  });

  test('color tokens for the color picker, the winning set first', () {
    final library = TokenLibrary({
      'basics': {
        'ruby': {r'$type': 'color', r'$value': '#ff0000'},
        'length': {r'$type': 'dimension', r'$value': '4'},
      },
      'only lengths': {
        'small': {r'$type': 'dimension', r'$value': '2'},
      },
      'brand/light': {
        'basis': {r'$type': 'color', r'$value': '{ruby}'},
        'broken': {r'$type': 'color', r'$value': '{missing}'},
      },
      'brand/dark': {
        'basis': {r'$type': 'color', r'$value': '#000000'},
        'font': {r'$type': 'color', r'$value': '#ffffff'},
      },
      'off': {
        'sky': {r'$type': 'color', r'$value': '#0000ff'},
      },
      r'$metadata': {
        'activeSets': ['basics', 'only lengths', 'brand/light', 'brand/dark'],
        'tokenSetOrder': [
          'basics',
          'only lengths',
          'brand/light',
          'brand/dark',
          'off',
        ],
      },
    });
    final groups = colorTokenGroups(library, resolveTokens(library.active));
    List<String> names(ColorTokenGroup group) => [
      for (final token in group.tokens) token.token.name,
    ];
    expect(
      [for (final group in groups) group.label],
      ['brand (dark, light)', 'basics'],
    );
    expect(names(groups.first), ['basis', 'font']);
    expect(names(groups.last), ['ruby']);
    final found = searchColorTokens(groups, ' FO');
    expect(names(found.single), ['font']);
    expect(searchColorTokens(groups, 'does not exist'), isEmpty);
  });

  group('Library', () {
    final library = TokenLibrary(_file());

    test('the later active set wins', () {
      expect(library.activeSets, {'Base', 'Light'});
      expect(library.active['bg']!.value, '#ffffff');
      final dark = library.withThemeActive(library.themes.last, active: true);
      expect(
        [for (final t in dark.activeThemes) t.path],
        ['Ground/Always', 'Mode/Dark'],
      );
      expect(dark.active['bg']!.value, '#101010');
      final meta = asJson(dark.json[r'$metadata'])!;
      expect(meta['activeSets'], ['Base', 'Dark']);
    });

    test('switching a single set turns off the themes', () {
      final next = library.withSetActive('Dark', active: true);
      expect(next.activeThemes, isEmpty);
      expect(next.activeSets, {'Base', 'Light', 'Dark'});
    });

    test('renaming takes references and tokens of the same name along', () {
      final next = library.withToken(
        'Base',
        name: 'color.blue',
        type: TokenType.color,
        value: '#0066ff',
        old: 'blue',
      );
      expect(next['Light']!.tokens['accent']!.value, '{color.blue}');
      expect(next['Dark']!.tokens['accent']!.value, 'rgba({blue-dark}, 0.5)');
      final both = library.withToken(
        'Light',
        name: 'ground',
        type: TokenType.color,
        value: '#fff',
        old: 'bg',
      );
      expect(both['Dark']!.tokens['ground']!.value, '#101010');
      expect(both['Dark']!.tokens['bg'], isNull);
    });

    test('deleting clears away empty groups', () {
      final next = library
          .withoutToken('Base', 'space.sm')
          .withoutToken('Base', 'space.md');
      expect(asJson(next.json['Base'])!.keys, ['base', 'blue']);
    });

    test('rename, move and delete sets', () {
      final renamed = library.withRenamedSet('Light', 'Mode / Light');
      expect(renamed.sets[1].name, 'Mode/Light');
      expect(renamed.themes[1].sets, {'Mode/Light'});
      expect(renamed.activeSets, {'Base', 'Mode/Light'});
      expect(
        [for (final s in movedSet(library, 'Dark', 0).sets) s.name],
        ['Dark', 'Base', 'Light'],
      );
      final without = library.withoutSet('Light');
      expect(without.json.containsKey('Light'), isFalse);
      expect(without.themes[1].sets, isEmpty);
      expect(without.activeSets, {'Base'});
    });

    test('sets in groups: together, move, rename, copy', () {
      TokenLibrary of(List<String> names) => names.fold(
        TokenLibrary(const {}),
        (library, name) => library.withSet(name),
      );
      List<String> order(TokenLibrary library) => [
        for (final set in library.sets) set.name,
      ];
      SetNode node(TokenLibrary library, String path, {bool group = false}) =>
          SetNode.find(library.setTree, path, group: group)!;

      // The sets of a group belong together, wherever they were created.
      final base = of(['core', 'mode/light', 'brand', 'mode/dark', 'mode']);
      expect(order(base), ['core', 'mode/light', 'mode/dark', 'brand', 'mode']);
      expect(
        [for (final node in base.setTree) (node.path, node.isGroup)],
        [('core', false), ('mode', true), ('brand', false), ('mode', false)],
      );

      final mode = node(base, 'mode', group: true);
      expect(mode.sets, ['mode/light', 'mode/dark']);
      // To the front, into another group, out of it again.
      expect(order(base.withMovedSets(mode, '', node(base, 'core'))), [
        'mode/light',
        'mode/dark',
        'core',
        'brand',
        'mode',
      ]);
      final inside = base.withMovedSets(
        node(base, 'brand'),
        'mode',
        node(base, 'mode/dark'),
      );
      expect(order(inside), [
        'core', 'mode/light', 'mode/brand', 'mode/dark', 'mode', //
      ]);
      expect(inside.activeSets, contains('mode/brand'));
      expect(order(inside.withMovedSets(node(inside, 'mode/brand'), '')), [
        'core',
        'mode/light',
        'mode/dark',
        'mode',
        'brand',
      ]);

      expect(base.moveBlocker(mode, ''), isNull);
      expect(base.moveBlocker(mode, 'mode'), isNotNull);
      final twice = of(['a', 'x/a']);
      expect(twice.moveBlocker(node(twice, 'a'), 'x'), isNotNull);

      final renamed = base.withRenamedSets(
        TokenLibrary.setRenames(mode, name: 'theme / color'),
      );
      expect(order(renamed), [
        'core', 'theme/color/light', 'theme/color/dark', 'brand', 'mode', //
      ]);

      final copied = base.withCopiedSet('mode/dark');
      expect(order(copied)[3], 'mode/dark-copy');
      expect(copied.activeSets, isNot(contains('mode/dark-copy')));
      expect(copied.freeName('mode/dark'), 'mode/dark-copy-2');

      final off = base.withSetsActive({...mode.sets}, active: false);
      expect(off.activeSets, {'core', 'brand', 'mode'});
      expect(order(off.withoutSets({...mode.sets})), ['core', 'brand', 'mode']);
    });

    test('unsuitable names', () {
      expect(library.tokenNameBlocker('Light', 'new.token'), isNull);
      expect(library.tokenNameBlocker('Light', 'bg'), isNotNull);
      expect(library.tokenNameBlocker('Light', 'bg.darker'), isNotNull);
      expect(library.tokenNameBlocker('Light', 'space'), isNotNull);
      expect(library.tokenNameBlocker('Light', 'grün'), isNotNull);
      expect(library.tokenNameBlocker('Light', 'a..b'), isNotNull);
      expect(library.tokenNameBlocker('Light', ''), isNotNull);
      expect(library.setNameBlocker('Light'), isNotNull);
    });

    test('create, change and delete themes', () {
      final added = library.withTheme(
        id: 't3',
        group: 'Mode',
        name: 'Both',
        sets: {'Light', 'Dark'},
      );
      expect(added.themes, hasLength(4));
      final active = added.withThemeActive(added.themes.last, active: true);
      expect(active.activeSets, {'Base', 'Light', 'Dark'});
      final changed = active.withTheme(
        id: 't3',
        group: 'Mode',
        name: 'Only dark',
        sets: {'Dark'},
      );
      expect(changed.activeSets, {'Base', 'Dark'});
      final gone = changed.withoutTheme(changed.themes.last);
      expect(gone.activeSets, {'Base'});
      expect(library.themeNameBlocker('Mode', 'Light'), isNotNull);
      expect(library.themeNameBlocker('Mode', 'Light', id: 't1'), isNull);
    });
  });

  group('Tree of names', () {
    List<String> lines(List<TokenNode> nodes, [String indent = '']) => [
      for (final node in nodes) ...[
        '$indent${node.name}${node.token == null ? '' : ' = ${node.token!.name}'}',
        ...lines(node.children, '$indent  '),
      ],
    ];

    test('single tokens first, numbers count as numbers', () {
      final library = TokenLibrary({
        'S': {
          'space': {
            for (final name in ['10', '2', 'big']) name: _leaf('spacing', '1'),
            'a': {'b': _leaf('spacing', '1')},
            r'$root': _leaf('spacing', '1'),
          },
          'zero': _leaf('spacing', '0'),
        },
      });
      expect(lines(TokenNode.treeOf(library['S']!.tokens.values)), [
        'zero = zero',
        'space = space',
        '  2 = space.2',
        '  10 = space.10',
        '  big = space.big',
        '  a',
        '    b = space.a.b',
      ]);
    });

    test('what is in a group, and its name afterwards', () {
      expect(TokenNode.contains('a.b', 'a.b'), isTrue);
      expect(TokenNode.contains('a.b', 'a.b.c'), isTrue);
      expect(TokenNode.contains('a.b', 'a.bc'), isFalse);
      expect(TokenNode.renamed('a.b', 'x', 'a.b.c'), 'a.x.c');
      expect(TokenNode.renamed('a', 'x.y', 'a.b.c'), 'x.y.b.c');
    });
  });

  group('In the editor', () {
    late EditorController editor;
    setUp(() {
      editor = EditorController()..open(PenpotPackage.decode(bytes));
      editor.tokens.edit('Store', (_) => TokenLibrary(_file()));
    });

    Shape named(String name) =>
        editor.page!.objects.values.firstWhere((s) => s.name == name);
    DesignToken token(String name) => editor.tokens.library.active[name]!;
    String? add(TokenType type, String name, Object value) =>
        editor.tokens.save('Base', name: name, type: type, value: value);

    test('apply, change, rename and detach a color', () {
      editor.select([named('Corner radii').id]);
      expect(editor.tokens.toggle(token('accent')), isNull);
      expect(named('Corner radii').rawFills.first['fillColor'], '#0066ff');
      expect(appliedTokens(named('Corner radii')), {'fill': 'accent'});
      expect(editor.tokens.isApplied('accent'), isTrue);

      expect(
        editor.tokens.save(
          'Base',
          name: 'blue',
          type: TokenType.color,
          value: '#00ff00',
          old: token('blue'),
        ),
        isNull,
      );
      expect(named('Corner radii').rawFills.first['fillColor'], '#00ff00');

      editor.tokens.save(
        'Light',
        name: 'brand.accent',
        type: TokenType.color,
        value: '{blue}',
        old: token('accent'),
      );
      expect(appliedTokens(named('Corner radii')), {'fill': 'brand.accent'});

      editor.tokens.toggle(token('brand.accent'));
      expect(appliedTokens(named('Corner radii')), isEmpty);
      expect(named('Corner radii').rawFills.first['fillColor'], '#00ff00');

      for (var i = 0; i < 4; i++) {
        editor.undo();
      }
      expect(appliedTokens(named('Corner radii')), isEmpty);
      expect(token('blue').value, 'rgb(0 102 255)');
    });

    test('a theme switches all shapes', () {
      editor
        ..select([named('Corner radii').id, named('Rotated').id])
        ..tokens.toggle(token('bg'));
      editor.tokens.edit(
        'Theme',
        (l) => l.withThemeActive(l.themes.last, active: true),
      );
      expect(named('Corner radii').rawFills.first['fillColor'], '#101010');
      expect(named('Rotated').rawFills.first['fillColor'], '#101010');
      editor.undo();
      expect(named('Rotated').rawFills.first['fillColor'], '#ffffff');
    });

    test('changed by hand, the token gets detached', () {
      editor
        ..select([named('Corner radii').id])
        ..tokens.apply(token('space.md'), TokenTarget.width);
      expect(named('Corner radii').selrect.width, 16);
      expect(appliedTokens(named('Corner radii')), {'width': 'space.md'});
      editor.resizeEach('Width', (_) => const Size(50, 88));
      expect(appliedTokens(named('Corner radii')), isEmpty);
    });

    test('radius, stroke, opacity, rotation, position and shadow', () {
      final shape = named('Stroke inner');
      final id = shape.id;
      add(TokenType.borderRadius, 'round', '6');
      add(TokenType.strokeWidth, 'line', '3');
      add(TokenType.opacity, 'dim', '50%');
      add(TokenType.rotation, 'turn', '30');
      add(TokenType.dimension, 'pos', '24');
      add(TokenType.shadow, 'drop', [
        {
          'offsetX': '0',
          'offsetY': '{base}',
          'blur': '8',
          'spread': '0',
          'color': 'rgba(0,0,0,0.2)',
          'inset': false,
        },
      ]);
      editor.select([id]);
      final tokens = editor.tokens;
      for (final name in ['round', 'line', 'dim', 'drop']) {
        expect(tokens.apply(token(name)), isNull, reason: name);
      }
      tokens
        ..apply(token('pos'), TokenTarget.x)
        ..apply(token('turn'));
      final now = editor.page![id]!;
      expect(
        [
          for (final k in ['r1', 'r2', 'r3', 'r4']) now.json[k],
        ],
        [6, 6, 6, 6],
      );
      expect(now.rawStrokes.single['strokeWidth'], 3);
      expect(now.json['opacity'], 0.5);
      expect(now.rotation, 30);
      final shadow = now.rawShadows.single;
      expect(shadow['offsetY'], 4);
      expect(shadow['style'], 'drop-shadow');
      expect(shadow['color'], {'color': '#000000', 'opacity': 0.2});
      // The rotation happened after moving, around the center.
      final board = named('Strokes').bounds.left;
      expect(now.selrect.center.dx, closeTo(board + 24 + 44, 1e-6));
      expect(appliedTokens(now)['strokeWidth'], 'line');

      tokens.save(
        'Base',
        name: 'line',
        type: TokenType.strokeWidth,
        value: '5',
        old: token('line'),
      );
      expect(editor.page![id]!.rawStrokes.single['strokeWidth'], 5);
    });

    test('spacing takes effect in the layout and rearranges it', () {
      final board = named('Strokes');
      editor
        ..select([board.id])
        ..toggleLayout(LayoutKind.flex);
      final tokens = editor.tokens;
      expect(tokens.apply(token('space.md')), isNull);
      expect(named('Strokes').json['layoutGap'], {
        'rowGap': 16,
        'columnGap': 16,
      });
      expect(tokens.apply(token('space.sm'), TokenTarget.padding), isNull);
      final before = editor.page!;
      expect(asJson(named('Strokes').json['layoutPadding'])!['p3'], 8);

      tokens.save(
        'Base',
        name: 'base',
        type: TokenType.dimension,
        value: '10',
        old: token('base'),
      );
      expect(asJson(named('Strokes').json['layoutGap'])!['rowGap'], 40);
      expect(asJson(named('Strokes').json['layoutPadding'])!['p1'], 20);
      expect(
        named('Stroke inner').selrect,
        isNot(before[named('Stroke inner').id]!.selrect),
      );
      expect(appliedTokens(named('Strokes')), hasLength(6));

      // On the child, the same token is a margin.
      editor.select([named('Stroke inner').id]);
      expect(tokens.apply(token('space.sm')), isNull);
      expect(appliedTokens(named('Stroke inner')).keys, [
        'm1',
        'm2',
        'm3',
        'm4',
      ]);
    });

    test('text: size, typography and color', () {
      final id = named('Left').id;
      add(TokenType.fontSize, 'fs', '30');
      add(TokenType.typography, 'head', {
        'fontFamilies': 'Source Sans Pro',
        'fontSizes': '{fs}',
        'fontWeights': 'bold',
        'lineHeights': '1.5',
      });
      editor.select([id]);
      final tokens = editor.tokens;
      Json leaf() {
        final set = asJsonList(
          asJson(editor.page![id]!.json['content'])!['children'],
        ).first;
        final paragraph = asJsonList(set['children']).first;
        return asJsonList(paragraph['children']).first;
      }

      expect(tokens.apply(token('fs')), isNull);
      expect(leaf()['fontSize'], '30');
      expect(tokens.apply(token('head')), isNull);
      expect(appliedTokens(editor.page![id]!), {'typography': 'head'});
      expect(leaf()['fontVariantId'], 'bold');
      expect(leaf()['fontWeight'], '700');
      expect(leaf()['lineHeight'], 1.5);
      expect(tokens.apply(token('bg')), isNull);
      expect(asJsonList(leaf()['fills']).single['fillColor'], '#ffffff');

      tokens.save(
        'Base',
        name: 'fs',
        type: TokenType.fontSize,
        value: '12',
        old: token('fs'),
      );
      expect(leaf()['fontSize'], '12');
      // A single token replaces the typography.
      tokens.apply(token('fs'));
      expect(appliedTokens(editor.page![id]!), {
        'fill': 'bg',
        'fontSize': 'fs',
      });
    });

    test('a group stands for its content', () {
      editor
        ..select([named('Group 50 %').id])
        ..tokens.toggle(token('bg'));
      expect(appliedTokens(named('A')), {'fill': 'bg'});
      expect(appliedTokens(named('B')), {'fill': 'bg'});
      expect(appliedTokens(named('Group 50 %')), isEmpty);
    });

    test('copies follow the token without counting as changed', () {
      editor
        ..select([named('Corner radii').id])
        ..tokens.toggle(token('accent'))
        ..select([named('Fills').id]);
      editor.createComponentFromSelection();
      final main = editor.selection.single;
      final item = editor.library.components.single;
      editor.insertComponent(
        item,
        visible: const Rect.fromLTWH(-200, 900, 800, 600),
      );
      final copy = editor.selection.single;
      Shape part() => editor.page!
          .subtreeOf(copy)
          .firstWhere((s) => s.name == 'Corner radii');
      expect(editor.page![main]!.isMainComponent, isTrue);
      expect(appliedTokens(part()), {'fill': 'accent'});
      editor.tokens.edit(
        'Theme',
        (l) => l.withThemeActive(l.themes.last, active: true),
      );
      expect(part().rawFills.first, {
        'fillColor': '#003388',
        'fillOpacity': 0.5,
      });
      expect(part().json['touched'] ?? const <String>[], isEmpty);
    });

    group('groups', () {
      Set<String> namesOf(String set) =>
          editor.tokens.library[set]!.tokens.keys.toSet();
      setUp(() {
        editor.tokens.edit(
          'Store',
          (library) => library
              .withToken(
                'Light',
                name: 'space.sm',
                type: TokenType.spacing,
                value: '6',
              )
              .withToken(
                'Base',
                name: 'space.dark',
                type: TokenType.color,
                value: '#000000',
              )
              .withToken(
                'Base',
                name: 'gap',
                type: TokenType.spacing,
                value: '{space.md} + 1',
              ),
        );
        editor.select([named('Corner radii').id]);
        editor.tokens.toggle(token('space.dark'));
      });

      test('rename, everything that refers to it follows', () {
        final tokens = editor.tokens;
        final names = tokens.namesIn('Base', TokenType.spacing, 'space');
        expect(names, {'space.sm', 'space.md'});
        expect(tokens.isUsed(names), isTrue);
        expect(
          tokens.renameGroup('Base', TokenType.spacing, 'space', 'room.x'),
          isNull,
        );
        // Colors in a group of the same name are another one.
        expect(namesOf('Base'), {
          'base', 'blue', 'gap', 'space.dark', 'room.x.sm', 'room.x.md', //
        });
        expect(namesOf('Light'), containsAll(['room.x.sm']));
        expect(namesOf('Light'), isNot(contains('space.sm')));
        expect(token('gap').value, '{room.x.md} + 1');
        expect(
          tokens.renameGroup('Base', TokenType.color, 'space', 'ink'),
          isNull,
        );
        expect(appliedTokens(named('Corner radii')), {'fill': 'ink.dark'});
        editor
          ..undo()
          ..undo();
        expect(token('gap').value, '{space.md} + 1');
        expect(appliedTokens(named('Corner radii')), {'fill': 'space.dark'});
      });

      test('rename without what refers to it', () {
        final tokens = editor.tokens;
        tokens.renameGroup(
          'Base',
          TokenType.spacing,
          'space',
          'room',
          remap: false,
        );
        expect(token('gap').value, '{space.md} + 1');
        expect(namesOf('Light'), contains('space.sm'));
        expect(namesOf('Base'), containsAll(['room.sm', 'room.md']));
        tokens.save(
          'Base',
          name: 'black',
          type: TokenType.color,
          value: '#000000',
          old: token('space.dark'),
          remap: false,
        );
        expect(appliedTokens(named('Corner radii')), {'fill': 'space.dark'});
      });

      test('duplicate, delete, and names that do not work', () {
        final tokens = editor.tokens;
        expect(
          tokens.copyGroup('Base', TokenType.spacing, 'space', 'space-copy'),
          isNull,
        );
        expect(token('space-copy.md').value, '{base}*4');
        expect(namesOf('Base'), containsAll(['space.sm', 'space.md']));
        expect(
          tokens.copyGroup('Base', TokenType.spacing, 'space', 'space-copy'),
          contains('space-copy.sm'),
        );
        expect(
          tokens.groupBlocker('Base', TokenType.spacing, 'space', 'gap'),
          contains('gap'),
        );
        expect(
          tokens.groupBlocker('Base', TokenType.spacing, 'space', 'a b'),
          isNotNull,
        );
        // Into a group of its own, although that would clash one by one.
        expect(
          tokens.groupBlocker('Base', TokenType.spacing, 'space', 'space.sm'),
          isNull,
        );
        tokens.removeGroup('Base', TokenType.spacing, 'space');
        expect(namesOf('Base'), containsAll(['space.dark', 'space-copy.sm']));
        expect(namesOf('Base'), isNot(contains('space.sm')));
        expect(namesOf('Light'), contains('space.sm'));
      });
    });

    test('reasons why nothing happens', () {
      final tokens = editor.tokens;
      editor.select(const []);
      expect(tokens.apply(token('bg')), contains('select'));
      editor.select([named('Corner radii').id]);
      final dark = tokens.library['Dark']!.tokens['blue-dark']!;
      expect(tokens.apply(dark), contains('Dark'));
      expect(tokens.apply(token('space.md')), contains('space.md'));
      add(TokenType.color, 'broken', '{none}');
      expect(tokens.apply(token('broken')), contains('none'));
      expect(editor.canUndo, isTrue);
    });

    test('ends up in the file', () {
      final entries = PenpotPackage.collectEntries(editor.document!);
      final fileId = editor.page!.fileId;
      Json read(String path) =>
          asJson(jsonDecode(utf8.decode(entries[path]!)))!;
      expect(read('files/$fileId/tokens.json'), _file());
      expect(
        asStringList(read('files/$fileId.json')['features']),
        contains('design-tokens/v1'),
      );
      expect(
        asStringList(
          asJsonList(read('manifest.json')['files']).first['features'],
        ),
        contains('design-tokens/v1'),
      );
      editor.undo();
      expect(editor.tokens.library.isEmpty, isTrue);
    });
  });
}
