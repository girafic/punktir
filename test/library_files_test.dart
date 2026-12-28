import 'dart:ui';

import 'package:flutter_test/flutter_test.dart';
import 'package:punktir/editor/editor_controller.dart';
import 'package:punktir/editor/library_editor.dart';
import 'package:punktir/editor/library_update.dart';
import 'package:punktir/editor/shape_factory.dart';
import 'package:punktir/format/document_edit.dart';
import 'package:punktir/format/json_utils.dart';
import 'package:punktir/format/penpot_package.dart';
import 'package:punktir/main.dart';
import 'package:punktir/model/document.dart';
import 'package:punktir/model/library.dart';
import 'package:punktir/model/shape.dart';
import 'package:punktir/online/file_changes.dart';

import 'component_checks.dart';

/// A library in a file of its own, and another one that uses it.
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late EditorController shelf;
  late EditorController editor;
  late String card;
  late String box;
  late String label;

  Json fill(String hex) => {'fillColor': hex, 'fillOpacity': 1};

  Shape add(EditorController to, String name, Rect rect, String hex) {
    final shape =
        createShape(
          id: newId(),
          tool: EditorTool.rect,
          rect: rect,
          parent: to.page!.root,
        ).patched({
          'name': name,
          'fills': [fill(hex)],
        });
    to.insert(name, shape, kRootId);
    return to.page![shape.id]!;
  }

  /// Writes [from] and reads it again, as with the detour through a file.
  Future<PenpotDocument> saved(EditorController from) async =>
      PenpotPackage.decode(await PenpotPackage.write(from.document!));

  setUp(() async {
    shelf = EditorController()..open(blankDocument('Blocks', newId));
    box = add(shelf, 'Box', const Rect.fromLTWH(0, 0, 100, 60), '#112233').id;
    label = add(
      shelf,
      'Dot',
      const Rect.fromLTWH(10, 10, 20, 20),
      '#445566',
    ).id;
    shelf.select([box, label]);
    expect(shelf.createComponentFromSelection(), isNull);
    card = shelf.selectedShapes.single.id;
    shelf.assets
      ..addColor(const {'color': '#FF0000', 'opacity': 1}, name: 'Accent')
      ..addTypography(name: 'Title');
    editor = EditorController()..open(blankDocument('Page', newId));
    expect(
      editor.libraries.add(await saved(shelf)),
      '“Blocks” was added: 1 component, 1 color, 1 typography.',
    );
  });
  tearDown(() {
    shelf.dispose();
    editor.dispose();
  });

  FileLibrary linked() => editor.libraryOf(editor.libraries.linked.single.id);

  Shape insertCard() {
    editor.select(const []);
    expect(
      editor.insertComponent(
        linked().components.single,
        visible: const Rect.fromLTWH(0, 0, 800, 600),
      ),
      isNull,
    );
    return editor.selectedShapes.single;
  }

  Shape partOf(String copy, String main) => editor.page!
      .subtreeOf(copy)
      .firstWhere((s) => s.json['shapeRef'] == main);

  Future<String> update() async => editor.libraries.add(await saved(shelf));

  test('adding puts them into the package and links them', () async {
    final id = shelf.document!.mainFileId;
    expect(editor.libraries.linked.single, (
      id: id,
      name: 'Blocks',
      components: 1,
      colors: 1,
      typographies: 1,
    ));
    expect(editor.page!.fileId, editor.document!.mainFileId);
    final again = await saved(editor);
    expect(again.name, 'Page');
    expect(again.mainFileId, editor.document!.mainFileId);
    expect({for (final page in again.pages) page.fileId}, contains(id));
    final manifest = again.jsonOf('manifest.json')!;
    expect(manifest['relations'], [
      [again.mainFileId, id],
    ]);
    expect(again.jsonOf('files/$id.json')!['isShared'], isTrue);

    editor.undo();
    expect(editor.libraries.linked, isEmpty);
  });

  test('copies, colors and typographies refer to their file', () {
    final id = shelf.document!.mainFileId;
    final copy = insertCard();
    expect(copy.json['componentFile'], id);
    expect(copy.json['shapeRef'], card);
    final rect = add(
      editor,
      'Own',
      const Rect.fromLTWH(0, 300, 50, 50),
      '#000000',
    );
    editor.select([rect.id]);
    editor.applyPaletteColor(item: linked().colors.single, fileId: id);
    final paint = editor.page![rect.id]!.rawFills.last;
    expect(paint['fillColor'], '#FF0000');
    expect(paint['fillColorRefFile'], id);
    expectValidCopies(editor);
  });

  test('a new version updates everything that uses it', () async {
    final id = shelf.document!.mainFileId;
    final copy = insertCard();
    final other = insertCard();
    final rect = add(
      editor,
      'Own',
      const Rect.fromLTWH(0, 300, 50, 50),
      '#000000',
    );
    editor
      ..select([rect.id])
      ..applyPaletteColor(item: linked().colors.single, fileId: id)
      // This copy determines its color itself.
      ..select([partOf(other.id, box).id])
      ..updateSelected(
        'Color',
        (s) => s.patched({
          'fills': [fill('#00FF00')],
        }, touch: 'fill-group'),
      );
    expect(await update(), '“Blocks” is already up to date.');

    // In the library: color, size, one part fewer, one more.
    shelf
      ..select([box])
      ..updateSelected(
        'Look',
        (s) => s.patched({
          'fills': [fill('#ABCDEF')],
          'opacity': 0.5,
        }),
      )
      ..select([label])
      ..deleteSelection();
    final extra = createShape(
      id: newId(),
      tool: EditorTool.ellipse,
      rect: const Rect.fromLTWH(60, 20, 30, 30),
      parent: shelf.page![card]!,
    );
    shelf
      ..insert('New', extra, card)
      ..assets.updateColor(shelf.assets.of(AssetKind.colors).single, {
        'color': '#0000FF',
        'opacity': 1,
      });

    final before = editor.page;
    expect(
      await update(),
      '“Blocks” was updated, changed: 1 component, 1 color.',
    );
    for (final (id, hex) in [(copy.id, '#ABCDEF'), (other.id, '#00FF00')]) {
      final part = partOf(id, box);
      expect(part.rawFills.single['fillColor'], hex);
      expect(part.json['opacity'], 0.5);
      expect(asStringList(editor.page![id]!.json['touched']), isEmpty);
      final names = [
        for (final child in editor.page![id]!.children)
          editor.page![child]!.json['shapeRef'],
      ];
      expect(names, [box, extra.id]);
    }
    expect(editor.page![rect.id]!.rawFills.last['fillColor'], '#0000FF');
    expectValidCopies(editor);

    editor.undo();
    expect(identical(editor.page, before), isTrue);
  });

  test('also fixes what was not right before', () async {
    final copy = insertCard();
    // As after an “Update” that was postponed in Penpot: different, without the
    // copy knowing about it.
    final part = partOf(copy.id, box);
    editor.replacePage(
      'Alt',
      (page) => page.withShapes({
        part.id: part.patched({
          'fills': [fill('#999999')],
        }),
      }),
    );
    shelf
      ..select([label])
      ..updateSelected('Opacity', (s) => s.patched({'opacity': 0.3}));
    await update();
    expect(partOf(copy.id, box).rawFills.single['fillColor'], '#112233');
    expect(partOf(copy.id, label).json['opacity'], 0.3);
  });

  test('own components that contain a copy follow', () async {
    final inner = insertCard();
    editor.select([inner.id]);
    expect(editor.groupSelection(), isNull);
    expect(editor.createComponentFromSelection(), isNull);
    final main = editor.selectedShapes.single;
    final item = editor.library.components.single;
    editor.select(const []);
    expect(
      editor.insertComponent(
        item,
        visible: const Rect.fromLTWH(1000, 0, 800, 600),
      ),
      isNull,
    );
    final copy = editor.selectedShapes.single;
    shelf
      ..select([box])
      ..updateSelected('Opacity', (s) => s.patched({'opacity': 0.4}));
    await update();
    for (final root in [main.id, copy.id]) {
      final dimmed = editor.page!
          .subtreeOf(root)
          .where((s) => s.json['opacity'] == 0.4);
      expect(dimmed, hasLength(1), reason: root);
    }
    expectValidCopies(editor);
  });

  test('a copy changes its main component in the library', () {
    final id = shelf.document!.mainFileId;
    final copy = insertCard();
    final other = insertCard();
    // And one in a component of its own that there is another copy of.
    final inner = insertCard();
    editor.select([inner.id]);
    expect(editor.groupSelection(), isNull);
    expect(editor.createComponentFromSelection(), isNull);
    final own = editor.selectedShapes.single;
    editor.select(const []);
    expect(
      editor.insertComponent(
        editor.library.components.single,
        visible: const Rect.fromLTWH(1000, 0, 800, 600),
      ),
      isNull,
    );
    final deep = editor.selectedShapes.single;
    void paint(String copy, String part, String hex) => editor
      ..select([partOf(copy, part).id])
      ..updateSelected(
        'Color',
        (s) => s.patched({
          'fills': [fill(hex)],
        }, touch: 'fill-group'),
      );
    // This one determines a color itself.
    paint(other.id, label, '#00FF00');
    paint(copy.id, label, '#0000FF');
    paint(copy.id, box, '#ABCDEF');

    editor.select([copy.id]);
    expect(editor.canUpdateMain, isTrue);
    expect(editor.libraryOfMain, id);
    final before = editor.document!;
    editor.updateMainComponent();
    expect(editor.canUpdateMain, isFalse);
    expectValidCopies(editor);
    final there = editor.document!.pages.singleWhere((p) => p.fileId == id);
    expect(there[box]!.rawFills.single['fillColor'], '#ABCDEF');
    expect(there[label]!.rawFills.single['fillColor'], '#0000FF');
    expect(partOf(other.id, box).rawFills.single['fillColor'], '#ABCDEF');
    expect(partOf(other.id, label).rawFills.single['fillColor'], '#00FF00');
    for (final root in [own.id, deep.id]) {
      final colors = {
        for (final s in editor.page!.subtreeOf(root))
          for (final paint in s.rawFills) paint['fillColor'],
      };
      expect(colors, containsAll(['#ABCDEF', '#0000FF']), reason: root);
    }
    expect(
      FileChanges.otherFiles(before, editor.document!, before.mainFileId),
      {id},
    );
    expect(
      FileChanges.between(before, editor.document!, id).changes
          .where((change) => change['type'] == 'mod-obj')
          .map((change) => change['id']),
      unorderedEquals([box, label]),
    );

    editor.undo();
    expect(
      editor.document!.pages
          .singleWhere((p) => p.fileId == id)[box]!
          .rawFills
          .single['fillColor'],
      '#112233',
    );
    expect(partOf(other.id, box).rawFills.single['fillColor'], '#112233');
  });

  test('deleted colors only detach the reference', () async {
    final id = shelf.document!.mainFileId;
    final rect = add(
      editor,
      'Own',
      const Rect.fromLTWH(0, 300, 50, 50),
      '#000000',
    );
    editor
      ..select([rect.id])
      ..applyPaletteColor(item: linked().colors.single, fileId: id);
    shelf.assets.delete(
      AssetKind.colors,
      shelf.assets.of(AssetKind.colors).toList(),
    );
    await update();
    final paint = editor.page![rect.id]!.rawFills.last;
    expect(paint['fillColor'], '#FF0000');
    expect(paint.containsKey('fillColorRefId'), isFalse);
  });

  test('removing only works as long as nothing uses them', () {
    final id = shelf.document!.mainFileId;
    insertCard();
    expect(editor.libraries.remove(id), contains('is still in use'));
    editor.undo();
    expect(editor.libraries.remove(id), isNull);
    expect(editor.libraries.linked, isEmpty);
    expect(
      editor.document!.entries.keys.where((key) => key.contains(id)),
      isEmpty,
    );
    expect(editor.document!.jsonOf('manifest.json')!['relations'], isEmpty);
  });

  test('does not mix up files', () async {
    final other = blankDocument('Other', newId);
    expect(
      editor.libraries.add(other, expected: shelf.document!.mainFileId),
      contains('a different file'),
    );
    expect(editor.libraries.linked, hasLength(1));
    expect(
      editor.libraries.add(await saved(editor)),
      contains('the open file itself'),
    );
  });

  testWidgets('sidebar and dialog', (tester) async {
    tester.view
      ..physicalSize = const Size(1400, 1000)
      ..devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(EditorApp(controller: editor));
    await tester.pumpAndSettle();
    await tester.tap(find.text('ASSETS'));
    await tester.pumpAndSettle();

    // First closed, then with sections of its own.
    final title = find.text('BLOCKS');
    expect(title, findsOneWidget);
    expect(find.text('COMPONENTS (1)'), findsNothing);
    await tester.tap(title);
    await tester.pumpAndSettle();
    expect(find.text('COMPONENTS (1)'), findsOneWidget);
    expect(find.text('COMPONENTS (0)'), findsOneWidget);
    await tester.tap(find.text('COMPONENTS (1)'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('COLORS (1)'));
    await tester.pumpAndSettle();
    // Adding only works in the own file.
    expect(find.bySemanticsLabel('Add color'), findsOneWidget);

    await tester.tap(find.textContaining(linked().components.single.name).last);
    await tester.pumpAndSettle();
    final copy = editor.selectedShapes.single;
    expect(copy.json['componentFile'], editor.libraries.linked.single.id);
    await tester.tap(find.textContaining('Accent'));
    await tester.pumpAndSettle();
    expect(
      editor.selectedShapes.single.rawFills.last['fillColorRefFile'],
      editor.libraries.linked.single.id,
    );

    await tester.tap(find.text('MANAGE LIBRARY'));
    await tester.pumpAndSettle();
    expect(find.text('1 component, 1 color, 1 typography'), findsOneWidget);
    await tester.tap(find.bySemanticsLabel('Remove “Blocks”'));
    await tester.pumpAndSettle();
    expect(find.textContaining('is still in use'), findsOneWidget);
    await tester.tap(find.text('DONE'));
    await tester.pumpAndSettle();
    expect(editor.libraries.linked, hasLength(1));
  });

  /// The package with the new version of the library the way it comes from the
  /// server: the file itself has not taken over any of it yet.
  Future<PenpotDocument> stale() async {
    final id = shelf.document!.mainFileId;
    final now = await saved(shelf);
    final document = editor.document!;
    bool isTheirs(String path) => path.startsWith('files/$id');
    return document.copyWith(
      pages: [
        for (final page in document.pages)
          if (page.fileId != id) page,
        ...now.pages,
      ],
      entries: {
        for (final MapEntry(:key, :value) in document.entries.entries)
          if (!isTheirs(key)) key: value,
        for (final MapEntry(:key, :value) in now.entries.entries)
          if (isTheirs(key)) key: value,
      },
    );
  }

  test(
    'bring up to the state of a library without knowing the old one',
    () async {
      final id = shelf.document!.mainFileId;
      final copy = insertCard();
      final other = insertCard();
      final rect = add(
        editor,
        'Own',
        const Rect.fromLTWH(0, 300, 50, 50),
        '#000000',
      );
      editor
        ..select([rect.id])
        ..applyPaletteColor(item: linked().colors.single, fileId: id)
        ..select([partOf(other.id, box).id])
        ..updateSelected(
          'Color',
          (s) => s.patched({
            'fills': [fill('#00FF00')],
          }, touch: 'fill-group'),
        );
      final fileId = editor.document!.mainFileId;
      final since = DateTime.now().toUtc();
      final same = await stale();
      expect(
        looksDifferent(same, updatedFrom(same, fileId, id), fileId),
        isFalse,
      );

      shelf
        ..select([box])
        ..updateSelected(
          'Look',
          (s) => s.patched({
            'fills': [fill('#ABCDEF')],
          }),
        )
        ..select([label])
        ..deleteSelection();
      final extra = createShape(
        id: newId(),
        tool: EditorTool.ellipse,
        rect: const Rect.fromLTWH(60, 20, 30, 30),
        parent: shelf.page![card]!,
      );
      shelf
        ..insert('New', extra, card)
        ..assets.updateColor(shelf.assets.of(AssetKind.colors).single, {
          'color': '#0000FF',
          'opacity': 1,
        });
      final old = await stale();
      // Only the server sets the time of the component.
      expect(
        libraryUpdate(old, fileId, id, since)?.colors.single.name,
        'Accent',
      );
      expect(
        libraryUpdate(
          old,
          fileId,
          id,
          DateTime.now().add(const Duration(minutes: 1)),
        ),
        isNull,
      );

      final now = updatedFrom(old, fileId, id);
      editor.replaceDocument('Update', (_) => now);
      expect(editor.page![rect.id]!.rawFills.last['fillColor'], '#0000FF');
      for (final (id, hex) in [(copy.id, '#ABCDEF'), (other.id, '#00FF00')]) {
        expect(partOf(id, box).rawFills.single['fillColor'], hex);
        final children = editor.page![id]!.children;
        expect(
          [for (final child in children) editor.page![child]!.json['shapeRef']],
          [box, extra.id],
        );
      }
      expectValidCopies(editor);
      // Nothing changes in the library itself.
      for (final page in now.pages.where((page) => page.fileId == id)) {
        expect(old.pages.any((other) => identical(other, page)), isTrue);
      }
    },
  );

  test('unlink from a library', () {
    final id = shelf.document!.mainFileId;
    final copy = insertCard();
    final rect = add(
      editor,
      'Own',
      const Rect.fromLTWH(0, 300, 50, 50),
      '#000000',
    );
    editor
      ..select([rect.id])
      ..applyPaletteColor(item: linked().colors.single, fileId: id);
    final document = editor.document!;
    final next = detachedFrom(document, document.mainFileId, id);
    final page = next.pages.first;
    final paint = page[rect.id]!.rawFills.last;
    expect(paint['fillColor'], '#FF0000');
    expect(paint.containsKey('fillColorRefFile'), isFalse);
    expect(page[copy.id]!.json['componentFile'], id);
  });
}
