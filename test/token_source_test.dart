import 'dart:ui';

import 'package:flutter_test/flutter_test.dart';
import 'package:punktir/editor/editor_controller.dart';
import 'package:punktir/editor/shape_factory.dart';
import 'package:punktir/editor/token_apply.dart';
import 'package:punktir/format/document_edit.dart';
import 'package:punktir/format/json_utils.dart';
import 'package:punktir/format/penpot_package.dart';
import 'package:punktir/format/token_files.dart';
import 'package:punktir/format/token_store.dart';
import 'package:punktir/model/document.dart';
import 'package:punktir/model/shape.dart';
import 'package:punktir/model/tokens.dart';

const _migrated = '0027-separate-tokens-status';

Json _color(String value) => {r'$type': 'color', r'$value': value};

/// Two sets and two themes, [active] is active according to `tokens.json`.
Json _tokens(String light, String dark, {String active = 'Light'}) => {
  'light': {'ground': _color(light)},
  'dark': {'ground': _color(dark)},
  r'$themes': [
    for (final (id, name) in [('a', 'Light'), ('b', 'Dark')])
      {
        'id': id,
        'name': name,
        'group': 'Mode',
        'selectedTokenSets': {name.toLowerCase(): 'enabled'},
      },
  ],
  r'$metadata': {
    'tokenSetOrder': ['light', 'dark'],
    'activeThemes': ['Mode/$active'],
    'activeSets': [active.toLowerCase()],
  },
};

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  PenpotDocument withFile(PenpotDocument document, String id, Json patch) =>
      withJsonEntry(document, 'files/$id.json', {
        ...document.jsonOf('files/$id.json')!,
        ...patch,
      });

  /// File “App” and the library “Brand”, both from the new Penpot.
  ({PenpotDocument document, String app, String brand}) pair({
    bool ownTokens = false,
  }) {
    final app = blankDocument('App', newId);
    final brand = blankDocument('Brand', newId);
    final a = app.mainFileId;
    final b = brand.mainFileId;
    var document = app.copyWith(
      pages: [...app.pages, ...brand.pages],
      entries: {...brand.entries, ...app.entries},
    );
    final manifest = document.jsonOf('manifest.json')!;
    document = withJsonEntry(document, 'manifest.json', {
      ...manifest,
      'files': [
        ...asJsonList(manifest['files']),
        ...asJsonList(brand.jsonOf('manifest.json')!['files']),
      ],
    });
    for (final id in [a, b]) {
      document = withFile(document, id, {
        'migrations': [_migrated],
      });
    }
    document = TokenStore(
      document,
      b,
    ).write(TokenLibrary(_tokens('#ffffff', '#101010')));
    if (ownTokens) {
      document = TokenStore(
        document,
        a,
      ).write(TokenLibrary(_tokens('#ff0000', '#880000', active: 'Dark')));
    }
    return (document: document, app: a, brand: b);
  }

  EditorController open(PenpotDocument document) {
    final editor = EditorController()..open(document);
    addTearDown(editor.dispose);
    return editor;
  }

  Shape draw(EditorController editor) {
    final shape = createShape(
      id: newId(),
      tool: EditorTool.rect,
      rect: const Rect.fromLTWH(0, 0, 50, 50),
      parent: editor.page!.root,
    );
    editor
      ..insert('Rectangle', shape, kRootId)
      ..select([shape.id]);
    return shape;
  }

  String fillOf(EditorController editor, String id) =>
      '${editor.document!.pages.map((p) => p[id]).nonNulls.first.rawFills.first['fillColor']}';

  group('tokens-status.json', () {
    test('applies in new files instead of the state in tokens.json', () {
      final document = blankDocument('New', newId);
      final id = document.mainFileId;
      Json status(String name) => {
        'activeThemes': ['Mode/$name'],
        'activeSets': [name.toLowerCase()],
      };
      PenpotDocument filled(PenpotDocument document) => withJsonEntry(
        withJsonEntry(
          document,
          'files/$id/tokens.json',
          _tokens('#ffffff', '#101010'),
        ),
        'files/$id/tokens-status.json',
        status('Dark'),
      );
      // Penpot converts older files itself when importing, from tokens.json.
      expect(TokenStore(filled(document), id).library.activeSets, {'light'});
      final migrated = filled(
        withFile(document, id, {
          'migrations': [_migrated],
        }),
      );
      expect(TokenStore(migrated, id).library.activeSets, {'dark'});

      final editor = open(migrated);
      final hell = editor.tokens.library.themes.first;
      editor.tokens.edit('Theme', (l) => l.withThemeActive(hell, active: true));
      final next = editor.document!;
      expect(next.jsonOf('files/$id/tokens-status.json'), status('Light'));
      expect(
        asJson(
          next.jsonOf('files/$id/tokens.json')![r'$metadata'],
        )!['activeThemes'],
        ['Mode/Light'],
      );
    });
  });

  group('Tokens from a library', () {
    test('take over, switch, back', () {
      final (:document, :app, :brand) = pair(ownTokens: true);
      final editor = open(document);
      final id = draw(editor).id;
      final tokens = editor.tokens;
      expect(tokens.apply(tokens.library.active['ground']!), isNull);
      expect(fillOf(editor, id), '#880000');
      expect(tokens.lock, isNull);
      expect(tokens.store.candidates, [brand]);

      expect(tokens.takeFrom(brand), isNull);
      expect(fillOf(editor, id), '#ffffff');
      expect(tokens.lock, contains('Brand'));
      expect(
        editor.document!.jsonOf('files/$app.json')!['tokensSource'],
        brand,
      );
      expect(editor.document!.jsonOf('manifest.json')!['relations'], [
        [app, brand],
      ]);

      // This file decides what is active. The library stays as it is.
      final before = editor.document!.entries['files/$brand/tokens.json'];
      tokens.edit(
        'Theme',
        (l) => l.withThemeActive(l.themes.last, active: true),
      );
      expect(fillOf(editor, id), '#101010');
      expect(
        identical(editor.document!.entries['files/$brand/tokens.json'], before),
        isTrue,
      );
      expect(TokenStore(editor.document!, brand).library.activeSets, {'light'});
      expect(
        tokens.save(
          'light',
          name: 'new',
          type: TokenType.color,
          value: '#000000',
        ),
        contains('Brand'),
      );
      expect(tokens.library.active.keys, ['ground']);

      expect(tokens.takeFrom(app), isNull);
      expect(fillOf(editor, id), '#880000');
      expect(tokens.lock, isNull);
      expect(
        editor.document!.jsonOf('files/$app.json')!.containsKey('tokensSource'),
        isFalse,
      );
      editor.undo();
      expect(fillOf(editor, id), '#101010');
      // Drawings from the meantime are still there.
      expect(editor.page![id], isNotNull);
    });

    test('changes in the library arrive', () {
      final (:document, :app, :brand) = pair();
      final editor = open(document);
      final id = draw(editor).id;
      editor.tokens
        ..takeFrom(brand)
        ..edit('Theme', (l) => l.withThemeActive(l.themes.last, active: true))
        ..apply(editor.tokens.library.active['ground']!);
      expect(fillOf(editor, id), '#101010');

      editor.selectPage(1);
      final tokens = editor.tokens;
      expect(tokens.lock, isNull);
      final old = tokens.library['dark']!.tokens['ground']!;
      expect(
        tokens.save(
          'dark',
          name: 'surface',
          type: TokenType.color,
          value: '#222222',
          old: old,
        ),
        isNull,
      );
      expect(fillOf(editor, id), '#222222');
      final shape = editor.document!.pages.first[id]!;
      expect(appliedTokens(shape)['fill'], 'surface');

      tokens.edit('set', (l) => l.withRenamedSet('dark', 'night'));
      final app2 = TokenStore(editor.document!, app).library;
      expect(app2.activeSets, {'night'});
      expect(app2.activeThemes.single.name, 'Dark');
      // Switching in the library only applies there.
      tokens.edit('set', (l) => l.withSetActive('night', active: false));
      expect(TokenStore(editor.document!, app).library.activeSets, {'night'});
    });

    test('survives saving', () async {
      final (:document, :app, :brand) = pair();
      final editor = open(document);
      editor.tokens.takeFrom(brand);
      final again = PenpotPackage.decode(
        await PenpotPackage.write(editor.document!),
      );
      final store = TokenStore(again, app);
      expect(store.sourceId, brand);
      expect(store.library.active['ground']!.value, '#ffffff');
      expect(TokenStore(again, brand).users, [app]);
    });

    test('if the library is missing, the editor says so', () {
      final document = blankDocument('Alone', newId);
      final id = document.mainFileId;
      final editor = open(withFile(document, id, {'tokensSource': 'gone'}));
      expect(editor.tokens.store.isMissing, isTrue);
      expect(editor.tokens.lock, contains('not part of the document'));
      expect(editor.tokens.library.isEmpty, isTrue);
      expect(editor.tokens.takeFrom(id), isNull);
      expect(editor.tokens.lock, isNull);
    });

    test('convert old files with tokens of their own in Penpot first', () {
      final (:document, :app, :brand) = pair(ownTokens: true);
      final editor = open(withFile(document, app, {'migrations': <String>[]}));
      expect(editor.tokens.takeFrom(brand), contains('older'));
      expect(editor.tokens.lock, isNull);
    });
  });

  test('import tokens from a .penpot file', () async {
    final (:document, :app, :brand) = pair();
    final files = tokenFilesIn(await PenpotPackage.write(document));
    final read = readTokenFiles(files, newId: newId);
    expect(read.count, 2);
    expect(read.library.activeSets, {'light'});
    final empty = await PenpotPackage.write(blankDocument('Empty', newId));
    expect(() => tokenFilesIn(empty), throwsA(isA<PenpotFormatException>()));
  });

  test('background color of the page on a token', () {
    final (:document, :app, :brand) = pair(ownTokens: true);
    final editor = open(document);
    final tokens = editor.tokens;
    expect(tokens.togglePage(tokens.library.active['ground']!), isNull);
    expect(editor.page!.background, '#880000');
    expect(tokens.pageToken, 'ground');
    tokens.save(
      'dark',
      name: 'floor',
      type: TokenType.color,
      value: 'lighten(#880000, 0)',
      old: tokens.library['dark']!.tokens['ground'],
    );
    expect(tokens.pageToken, 'floor');
    tokens.edit(
      'Theme',
      (l) => l.withThemeActive(l.themes.first, active: true),
    );
    // The token of the same name in the other set was renamed too.
    expect(editor.page!.background, '#ff0000');
    editor.undo();
    expect(tokens.togglePage(tokens.library.active['floor']!), isNull);
    expect(tokens.pageToken, isNull);
    expect(editor.page!.background, '#880000');
  });
}
