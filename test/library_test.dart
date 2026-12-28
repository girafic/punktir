import 'dart:convert';
import 'dart:io';

import 'package:flutter/gestures.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:punktir/editor/editor_controller.dart';
import 'package:punktir/editor/library_editor.dart';
import 'package:punktir/editor/paint_edit.dart';
import 'package:punktir/editor/shape_colors.dart';
import 'package:punktir/editor/shape_factory.dart';
import 'package:punktir/editor/text_edit.dart';
import 'package:punktir/format/document_edit.dart';
import 'package:punktir/format/json_utils.dart';
import 'package:punktir/format/penpot_package.dart';
import 'package:punktir/main.dart';
import 'package:punktir/model/library.dart';
import 'package:punktir/model/shape.dart';
import 'package:punktir/ui/controls.dart';
import 'package:punktir/ui/library_panel.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late EditorController editor;
  LibraryEditor assets() => editor.assets;
  Shape shape(String id) => editor.page![id]!;

  Shape draw(EditorTool tool, Rect rect) {
    editor
      ..tool = tool
      ..beginDrawing(rect.topLeft)
      ..drawTo(rect.bottomRight)
      ..finishDrawing(dragged: true)
      ..stopTextEditing();
    return editor.selectedShapes.single;
  }

  Shape write(String text, Offset at) {
    editor
      ..tool = EditorTool.text
      ..beginDrawing(at)
      ..finishDrawing(dragged: false);
    final id = editor.selectedShapes.single.id;
    editor
      ..setText(id, text)
      ..stopTextEditing()
      ..select([id]);
    return shape(id);
  }

  /// Save once and open again.
  Future<FileLibrary> reopened() async {
    final document = PenpotPackage.decode(
      await PenpotPackage.write(editor.document!),
    );
    return FileLibrary(document, document.pages.first.fileId);
  }

  List<String> names(AssetKind kind) => [
    for (final item in assets().of(kind)) item.fullName,
  ];

  setUp(() {
    editor = EditorController()..open(blankDocument('Test', newId));
  });

  tearDown(() => editor.dispose());

  group('Colors', () {
    test('create, rename, duplicate, save', () async {
      final red = assets().addColor({'color': '#ff0000'});
      expect((red.name, red.path), ('#ff0000', ''));
      assets().rename(AssetKind.colors, red, 'House/Red');
      final named = assets().of(AssetKind.colors).single;
      expect((named.id, named.path, named.name), (red.id, 'House', 'Red'));
      assets()
        ..duplicate(AssetKind.colors, named)
        ..addColor({
          'gradient': {
            'type': 'radial',
            'startX': 0.5,
            'startY': 0.5,
            'endX': 0.5,
            'endY': 1,
            'width': 1,
            'stops': [
              {'color': '#ff0000', 'opacity': 1, 'offset': 0},
              {'color': '#0000ff', 'opacity': 1, 'offset': 1},
            ],
          },
        });
      final saved = (await reopened()).colors;
      expect(
        [for (final item in saved) item.fullName],
        ['House / Red', 'House / Red', 'Radial gradient'],
      );
      expect({for (final item in saved) item.id}, hasLength(3));
      expect(saved.first.json['color'], '#ff0000');
      expect(saved.first.json['opacity'], 1);
      expect(saved.first.json['modifiedAt'], isA<String>());
      expect(saved.last.json.containsKey('color'), isFalse);
      for (var i = 0; i < 4; i++) {
        editor.undo();
      }
      expect(assets().of(AssetKind.colors), isEmpty);
      expect(editor.isDirty, isFalse);
    });

    test(
      'a change arrives everywhere, on all pages, in one step',
      () {
        final blue = assets().addColor({'color': '#0000ff', 'opacity': 0.5});
        final fileId = editor.page!.fileId;
        final board = draw(
          EditorTool.board,
          const Rect.fromLTWH(0, 0, 100, 100),
        );
        final ref = {'refId': blue.id, 'refFile': fileId};
        editor
          ..applyPaletteColor(item: blue)
          ..applyPaletteColor(item: blue, asStroke: true)
          ..updateSelected(
            'Rest',
            (s) => s.patched({
              'shadow': [
                {
                  'id': newId(),
                  'style': 'drop-shadow',
                  'color': {'color': '#0000ff', 'opacity': 0.5, ...ref},
                  'offsetX': 1,
                  'offsetY': 1,
                  'blur': 1,
                  'spread': 0,
                  'hidden': false,
                },
              ],
              'grids': [
                {
                  'type': 'square',
                  'display': true,
                  'params': {
                    'size': 10,
                    'color': {
                      'color': '#0000ff',
                      'opacity': 0.5,
                      'id': blue.id,
                      'fileId': fileId,
                    },
                  },
                },
              ],
            }),
          );
        final text = write('Hello', const Offset(200, 0));
        editor.applyPaletteColor(item: blue);
        final other = draw(EditorTool.rect, const Rect.fromLTWH(300, 0, 9, 9));
        final before = other;

        final steps = editor.document!;
        assets().updateColor(blue, {'color': '#00ff00', 'opacity': 1});
        final changed = shape(board.id);
        expect(changed.rawFills.last['fillColor'], '#00ff00');
        expect(changed.rawFills.last['fillOpacity'], 1);
        expect(changed.rawFills.last['fillColorRefId'], blue.id);
        expect(
          asJsonList(changed.json['strokes']).single['strokeColor'],
          '#00ff00',
        );
        final shadow = asJson(
          asJsonList(changed.json['shadow']).single['color'],
        )!;
        expect(shadow, {'color': '#00ff00', 'opacity': 1, ...ref});
        final grid = asJson(
          asJson(asJsonList(changed.json['grids']).single['params'])!['color'],
        )!;
        expect(grid['color'], '#00ff00');
        expect(grid['id'], blue.id);
        final content = jsonEncode(shape(text.id).json['content']);
        expect(content, contains('"fillColor":"#00ff00"'));
        expect(content, isNot(contains('#0000ff')));
        expect(identical(shape(other.id), before), isTrue);
        editor.undo();
        expect(identical(editor.document!.pages, steps.pages), isTrue);
      },
    );

    test('when deleted, the color value stays and the reference goes', () async {
      final red = assets().addColor({'color': '#ff0000'});
      final rect = draw(EditorTool.rect, const Rect.fromLTWH(0, 0, 9, 9));
      editor.applyPaletteColor(item: red);
      assets().delete(AssetKind.colors, [red]);
      expect(assets().of(AssetKind.colors), isEmpty);
      expect((await reopened()).colors, isEmpty);
      final fill = shape(rect.id).rawFills.last;
      expect(fill['fillColor'], '#ff0000');
      expect(fill.containsKey('fillColorRefId'), isFalse);
      expect(fill.containsKey('fillColorRefFile'), isFalse);
      editor.undo();
      expect(shape(rect.id).rawFills.last['fillColorRefId'], red.id);
      expect(assets().of(AssetKind.colors), hasLength(1));
    });

    test('copies follow without counting as changed', () {
      final red = assets().addColor({'color': '#ff0000'});
      draw(EditorTool.rect, const Rect.fromLTWH(0, 0, 40, 40));
      editor
        ..applyPaletteColor(item: red)
        ..createComponentFromSelection()
        ..duplicateSelection();
      final copy = editor.selectedShapes.single;
      expect(copy.isCopy, isTrue);
      assets().updateColor(red, {'color': '#123456'});
      final inner = editor.page!
          .subtreeOf(copy.id)
          .firstWhere((s) => s.type == ShapeType.rect);
      expect(inner.rawFills.last['fillColor'], '#123456');
      expect(asStringList(inner.json['touched']), isEmpty);
    });

    test('renaming leaves the shapes alone', () {
      final red = assets().addColor({'color': '#ff0000'});
      final rect = draw(EditorTool.rect, const Rect.fromLTWH(0, 0, 9, 9));
      editor.applyPaletteColor(item: red);
      final before = shape(rect.id);
      assets().rename(AssetKind.colors, red, 'Red');
      expect(identical(shape(rect.id), before), isTrue);
    });

    test('groups: create, rename, ungroup, delete', () {
      final [a, b, c] = [
        for (final name in ['A', 'House / B', 'House / Dark / C'])
          assets().addColor({'color': '#111111'}, name: name),
      ];
      expect(names(AssetKind.colors), ['A', 'House / B', 'House / Dark / C']);
      assets().renameGroup(AssetKind.colors, 'House / Dark', 'Night');
      expect(names(AssetKind.colors).last, 'House / Night / C');
      assets().renameGroup(AssetKind.colors, 'House', 'Brand');
      expect(names(AssetKind.colors), ['A', 'Brand / B', 'Brand / Night / C']);
      assets().ungroup(AssetKind.colors, 'Brand');
      expect(names(AssetKind.colors), ['A', 'B', 'Night / C']);
      final now = assets().of(AssetKind.colors);
      assets().group(AssetKind.colors, now.take(2), 'New/Inside');
      expect(names(AssetKind.colors), [
        'New / Inside / A',
        'New / Inside / B',
        'Night / C',
      ]);
      assets().delete(
        AssetKind.colors,
        assets().inGroup(AssetKind.colors, 'New'),
      );
      expect(names(AssetKind.colors), ['Night / C']);
      expect({a.id, b.id, c.id}, hasLength(3));
    });
  });

  group('Typographies', () {
    test('are made from the selected text and are attached to it afterwards', () {
      final text = write('Title', const Offset(10, 10));
      editor.formatText('Size', {'fontSize': '32', 'lineHeight': '1.5'});
      final item = assets().addTypography();
      expect(item.json['fontSize'], '32');
      expect(item.json['lineHeight'], '1.5');
      expect(item.json['fontId'], isNotNull);
      expect(item.name, isNotEmpty);
      final attrs = commonTextAttrs([asJson(shape(text.id).json['content'])!]);
      expect(attrs['typographyRefId'], item.id);
      expect(attrs['typographyRefFile'], editor.page!.fileId);
      // Everything together is one step.
      editor.undo();
      expect(assets().of(AssetKind.typographies), isEmpty);
      expect(
        commonTextAttrs([
          asJson(shape(text.id).json['content'])!,
        ])['typographyRefId'],
        isNull,
      );
    });

    test('without a text the default values apply', () async {
      final item = assets().addTypography(path: 'Web');
      expect(item.path, 'Web');
      expect(item.json['fontSize'], '14');
      expect(item.json['textTransform'], 'none');
      final saved = (await reopened()).typographies;
      expect(saved.single.json['fontFamily'], isNotNull);
    });

    test('a change adapts the texts and their size', () {
      final text = write('Title', const Offset(10, 10));
      final item = assets().addTypography();
      final width = shape(text.id).selrect.width;
      assets().updateTypography(item, {'fontSize': '28'});
      final now = shape(text.id);
      expect(commonTextAttrs([asJson(now.json['content'])!])['fontSize'], 28);
      expect(now.selrect.width, greaterThan(width * 1.5));
      expect(now.selrect.topLeft, text.selrect.topLeft);
      assets().delete(AssetKind.typographies, [
        assets().of(AssetKind.typographies).single,
      ]);
      final kept = commonTextAttrs([asJson(shape(text.id).json['content'])!]);
      expect(kept['fontSize'], 28);
      expect(kept['typographyRefId'], isNull);
    });
  });

  group('Selected colors', () {
    test('are there once each and change together', () {
      final board = draw(EditorTool.board, const Rect.fromLTWH(0, 0, 300, 300));
      final a = draw(EditorTool.rect, const Rect.fromLTWH(10, 10, 20, 20));
      editor.applyPaletteColor(hex: '#ff0000');
      final b = draw(EditorTool.ellipse, const Rect.fromLTWH(50, 10, 20, 20));
      editor
        ..applyPaletteColor(hex: '#ff0000')
        ..applyPaletteColor(hex: '#0000ff', asStroke: true);
      final text = write('Red', const Offset(100, 100));
      editor
        ..applyPaletteColor(hex: '#ff0000')
        ..select([board.id]);
      UsedColor red() =>
          editor.selectionColors.firstWhere((c) => c.hex == '#ff0000');
      expect(red().places.keys, {a.id, b.id, text.id});
      expect([
        for (final color in editor.selectionColors) color.hex,
      ], containsAll(<String>['#ff0000', '#0000ff']));

      // While dragging in the color picker, the positions stay the same.
      final color = red();
      editor
        ..recolor(
          color,
          (paint) => withColor(paint, 'fill', color: '#0000ff'),
          mergeKey: 'drag',
        )
        ..recolor(
          color,
          (paint) => withColor(paint, 'fill', color: '#00ff00'),
          mergeKey: 'drag',
        );
      expect(shape(a.id).rawFills.last['fillColor'], '#00ff00');
      expect(shape(b.id).rawFills.last['fillColor'], '#00ff00');
      expect(
        asJsonList(shape(b.id).json['strokes']).single['strokeColor'],
        '#0000ff',
      );
      expect(
        jsonEncode(shape(text.id).json['content']),
        contains('"fillColor":"#00ff00"'),
      );
      editor.undo();
      expect(shape(a.id).rawFills.last['fillColor'], '#ff0000');
    });

    test('linked ones come first', () {
      final item = assets().addColor({'color': '#123456'});
      final a = draw(EditorTool.rect, const Rect.fromLTWH(0, 0, 20, 20));
      editor.applyPaletteColor(hex: '#ff0000');
      final b = draw(EditorTool.rect, const Rect.fromLTWH(50, 0, 20, 20));
      editor
        ..applyPaletteColor(item: item)
        ..select([a.id, b.id]);
      final colors = editor.selectionColors;
      expect(colors.first.isLinked, isTrue);
      expect(colors.first.hex, '#123456');
      expect(colors, hasLength(2));
    });
  });

  test('components can be grouped', () {
    editor.open(
      PenpotPackage.decode(File('assets/demo.penpot').readAsBytesSync()),
    );
    draw(EditorTool.rect, const Rect.fromLTWH(2000, 0, 40, 40));
    editor.createComponentFromSelection();
    final item = assets().of(AssetKind.components).last;
    assets().group(AssetKind.components, [item], 'Parts');
    final moved = assets().find(AssetKind.components, item.id)!;
    expect(moved.path, item.path.isEmpty ? 'Parts' : '${item.path} / Parts');
    expect(editor.mainOf(moved)!.shape.name, moved.fullName);
  });

  testWidgets('assets: create, name, apply and delete a color', (
    tester,
  ) async {
    tester.view
      ..physicalSize = const Size(1400, 1200)
      ..devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    final rect = draw(EditorTool.rect, const Rect.fromLTWH(0, 0, 90, 90));
    await tester.pumpWidget(EditorApp(controller: editor));
    await tester.pumpAndSettle();
    await tester.tap(find.text('ASSETS'));
    await tester.pumpAndSettle();
    final panel = find.byType(LibraryPanel);
    expect(panel, findsOneWidget);

    await tester.tap(find.bySemanticsLabel('Add color'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('ADD COLOR'));
    await tester.pumpAndSettle();
    expect(assets().of(AssetKind.colors).single.json['color'], '#406280');

    // The name is ready for editing at once.
    final field = find.descendant(
      of: panel,
      matching: find.widgetWithText(PpTextField, '#406280'),
    );
    expect(field, findsOneWidget);
    await tester.enterText(
      find.descendant(of: field, matching: find.byType(EditableText)),
      'House / Blue',
    );
    await tester.testTextInput.receiveAction(TextInputAction.done);
    await tester.pumpAndSettle();
    expect(names(AssetKind.colors), ['House / Blue']);
    expect(
      find.descendant(of: panel, matching: find.text('House')),
      findsOneWidget,
    );

    final row = find.descendant(
      of: panel,
      matching: find.textContaining('Blue'),
    );
    await tester.tap(row);
    await tester.pumpAndSettle();
    expect(shape(rect.id).rawFills.last['fillColor'], '#406280');
    expect(
      shape(rect.id).rawFills.last['${PaintKind.fill.prefix}ColorRefId'],
      assets().of(AssetKind.colors).single.id,
    );

    await tester.tap(row, buttons: kSecondaryButton);
    await tester.pumpAndSettle();
    await tester.tap(find.text('Delete'));
    await tester.pumpAndSettle();
    expect(assets().of(AssetKind.colors), isEmpty);
    expect(find.text('COLORS (0)'), findsOneWidget);
  });

  testWidgets('assets: drag into groups', (tester) async {
    tester.view
      ..physicalSize = const Size(1400, 1200)
      ..devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    Json paint(String hex) => {'color': hex, 'opacity': 1};
    assets()
      ..addColor(paint('#0000ff'), name: 'Blue')
      ..addColor(paint('#00ff00'), name: 'Green')
      ..addColor(paint('#ff0000'), name: 'Red', path: 'House')
      ..addTypography(name: 'Head');
    await tester.pumpWidget(EditorApp(controller: editor));
    await tester.pumpAndSettle();
    await tester.tap(find.text('ASSETS'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('COLORS (3)'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('TYPOGRAPHIES (1)'));
    await tester.pumpAndSettle();
    final panel = find.byType(LibraryPanel);
    Finder entry(String name) =>
        find.descendant(of: panel, matching: find.textContaining(name));
    Future<void> drag(Finder from, Finder to) async {
      final gesture = await tester.startGesture(
        tester.getCenter(from),
        kind: PointerDeviceKind.mouse,
      );
      // Straight up or down too.
      for (var i = 1; i <= 5; i++) {
        await gesture.moveTo(
          Offset.lerp(tester.getCenter(from), tester.getCenter(to), i / 5)!,
        );
        await tester.pump();
      }
      await gesture.up();
      await tester.pumpAndSettle();
    }

    List<String> colors() => names(AssetKind.colors)..sort();
    expect(colors(), ['Blue', 'Green', 'House / Red']);
    await drag(entry('Green'), entry('House'));
    expect(colors(), ['Blue', 'House / Green', 'House / Red']);
    // On an entry in it, its group counts, on the heading none.
    await drag(entry('Blue'), entry('Red'));
    expect(colors(), contains('House / Blue'));
    await drag(entry('Red'), entry('COLORS (3)'));
    await drag(entry('Green'), entry('COLORS (3)'));
    expect(colors(), ['Green', 'House / Blue', 'Red']);
    // Colors do not belong to the typographies.
    await drag(entry('Red'), entry('Head'));
    expect(colors(), ['Green', 'House / Blue', 'Red']);

    // Two next to each other result in a new group.
    await drag(entry('Red'), entry('Green'));
    await tester.enterText(find.byType(EditableText).last, 'Traffic light');
    await tester.pump();
    await tester.tap(find.text('CREATE A GROUP').last);
    await tester.pumpAndSettle();
    expect(colors(), [
      'House / Blue',
      'Traffic light / Green',
      'Traffic light / Red',
    ]);
    final steps = colors();
    editor.undo();
    expect(colors(), isNot(steps));
  });

  testWidgets('assets: edit a typography, and the grid view', (tester) async {
    tester.view
      ..physicalSize = const Size(1400, 1200)
      ..devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    final text = write('Title', const Offset(10, 10));
    final item = assets().addTypography(name: 'Head');
    draw(EditorTool.rect, const Rect.fromLTWH(200, 0, 40, 40));
    editor.createComponentFromSelection();
    await tester.pumpWidget(EditorApp(controller: editor));
    await tester.pumpAndSettle();
    await tester.tap(find.text('ASSETS'));
    await tester.pumpAndSettle();

    await tester.tap(find.text('COMPONENTS (1)'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('TYPOGRAPHIES (1)'));
    await tester.pumpAndSettle();
    await tester.tap(find.textContaining('Head'), buttons: kSecondaryButton);
    await tester.pumpAndSettle();
    await tester.tap(find.text('Edit'));
    await tester.pumpAndSettle();
    expect(find.text('SAVE TYPOGRAPHY'), findsOneWidget);
    await tester.enterText(
      find.descendant(
        of: find.widgetWithText(PpTextField, 'Head'),
        matching: find.byType(EditableText),
      ),
      'Heading',
    );
    await tester.tap(find.bySemanticsLabel('Upper Case').last);
    await tester.pump();
    await tester.tap(find.text('SAVE TYPOGRAPHY'));
    await tester.pumpAndSettle();
    expect(names(AssetKind.typographies), ['Heading']);
    expect(
      assets().find(AssetKind.typographies, item.id)!.json['textTransform'],
      'uppercase',
    );
    expect(
      commonTextAttrs([
        asJson(shape(text.id).json['content'])!,
      ])['textTransform'],
      'uppercase',
    );
    editor.undo();
    expect(names(AssetKind.typographies), ['Head']);

    await tester.tap(find.bySemanticsLabel('List view'));
    await tester.pumpAndSettle();
    expect(find.text('Rectangle'), findsWidgets);
    await tester.tap(find.bySemanticsLabel('Grid view'));
    await tester.pumpAndSettle();
    expect(tester.takeException(), isNull);
  });
}
