import 'dart:io';
import 'dart:math';
import 'dart:ui';

import 'package:flutter_test/flutter_test.dart';
import 'package:punktir/editor/editor_controller.dart';
import 'package:punktir/editor/layout_edit.dart';
import 'package:punktir/editor/sync.dart';
import 'package:punktir/editor/text_edit.dart';
import 'package:punktir/format/json_utils.dart';
import 'package:punktir/format/penpot_package.dart';
import 'package:punktir/model/library.dart';
import 'package:punktir/model/shape.dart';

import 'component_checks.dart';

const _visible = Rect.fromLTWH(-200, 900, 800, 600);

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  final bytes = File('assets/demo.penpot').readAsBytesSync();

  late EditorController editor;
  setUp(() {
    editor = EditorController()..open(PenpotPackage.decode(bytes));
  });
  tearDown(() => editor.dispose());

  Shape named(String name) =>
      editor.page!.objects.values.firstWhere((s) => s.name == name);
  Shape at(String id) => editor.page![id]!;
  LibraryItem itemOf(Shape main) => editor.library.components.firstWhere(
    (c) => c.id == main.json['componentId'],
  );
  Shape insert(LibraryItem item, {double shift = 0, Offset? at}) {
    editor.select(const []);
    expect(
      editor.insertComponent(
        item,
        at: at,
        visible: _visible.translate(shift, 0),
      ),
      isNull,
    );
    return editor.selectedShapes.single;
  }

  /// Turns [name] into a component and inserts two copies of it.
  (String, String, String) component(String name) {
    editor.select([named(name).id]);
    expect(editor.createComponentFromSelection(), isNull);
    final main = editor.selectedShapes.single;
    final item = itemOf(main);
    return (main.id, insert(item).id, insert(item, shift: 900).id);
  }

  Shape partOf(String copy, String main) => editor.page!
      .subtreeOf(copy)
      .firstWhere((s) => s.json['shapeRef'] == main);

  /// Checks that [copy] no longer deviates from [main] anywhere and looks the
  /// same too.
  void expectSame(String copy, String main) {
    final shift = at(main).selrect.topLeft - at(copy).selrect.topLeft;
    void visit(Shape a, Shape b) {
      expect(asStringList(a.json['touched']), isEmpty, reason: a.name);
      expect(
        sameGeometry(a.translated(shift.dx, shift.dy), b),
        isTrue,
        reason: '${a.name}: ${a.selrect} $shift ${b.selrect}',
      );
      for (final key in [
        'fills',
        'strokes',
        'opacity',
        'shadow',
        'r1',
        'content',
        'hidden',
        'layout',
        'appliedTokens',
      ]) {
        if (key == 'content' && a.type != ShapeType.text) continue;
        Object? value(Shape shape) => switch (shape.json[key]) {
          null || false => null,
          final List<Object?> list when list.isEmpty => null,
          final other => other,
        };
        expect(sameJson(value(a), value(b)), isTrue, reason: '${a.name} $key');
      }
      expect(a.children, hasLength(b.children.length));
      for (final (i, id) in a.children.indexed) {
        visit(at(id), at(b.children[i]));
      }
    }

    visit(at(copy), at(main));
  }

  void update(String copy) {
    editor.select([copy]);
    expect(editor.canUpdateMain, isTrue);
    editor.updateMainComponent();
    expectValidCopies(editor);
  }

  test('look, text and position go to all', () {
    final (main, copy, other) = component('Strokes');
    editor.select([copy]);
    expect(editor.canUpdateMain, isFalse);
    final part = at(at(copy).children.first);
    final text = editor.page!
        .subtreeOf(copy)
        .firstWhere((s) => s.type == ShapeType.text);
    editor
      ..select([part.id])
      ..updateSelected(
        'Color',
        (s) => s.patched({
          'fills': [
            {'fillColor': '#123456', 'fillOpacity': 1},
          ],
        }, touch: 'fill-group'),
      )
      ..moveSelectionBy(const Offset(7, 11))
      ..apply('Text', {
        text.id: withContent(
          at(text.id),
          editContent(asJson(at(text.id).json['content'])!, 'New'),
        ),
      });
    final before = at(copy).json;
    final place = at(main).selrect;
    update(copy);
    expectSame(copy, main);
    expectSame(other, main);
    expect(at(main).selrect, place);
    expect(sameJson(at(copy).json['selrect'], before['selrect']), isTrue);
    final theirs = at('${at(part.id).json['shapeRef']}');
    expect(theirs.rawFills.single['fillColor'], '#123456');
    expect(plainText(at('${at(text.id).json['shapeRef']}')), 'New');
    expect(editor.canUpdateMain, isFalse);

    // A single step back.
    editor.undo();
    expect(at(theirs.id).rawFills.firstOrNull?['fillColor'], isNot('#123456'));
    expect(asStringList(at(part.id).json['touched']), isNotEmpty);
  });

  test('a different size of the copy', () {
    final (main, copy, other) = component('Strokes');
    editor
      ..select([copy])
      ..resizeEach('Size', (s) => s.selrect.size * 1.5);
    final size = at(copy).selrect.size;
    update(copy);
    expect(at(main).selrect.size, size);
    expectSame(copy, main);
    expectSame(other, main);
  });

  test('a new name renames the component', () {
    final (main, copy, other) = component('Strokes');
    editor.rename(at(copy), 'Cards/Small');
    update(copy);
    for (final id in [main, copy, other]) {
      expect(at(id).name, 'Cards / Small');
    }
    expect(editor.library.components.single.fullName, 'Cards / Small');
  });

  test('hidden and reordered parts', () {
    final (main, copy, other) = component('Strokes');
    final children = at(copy).children;
    editor.apply('Hide', {
      children.first: at(
        children.first,
      ).patched({'hidden': true}, touch: 'visibility-group'),
    });
    update(copy);
    expect(at(at(main).children.first).hidden, isTrue);
    expect(at(at(other).children.first).hidden, isTrue);
    expectSame(copy, main);
  });

  test('a swapped part swaps the main component too', () {
    editor
      ..select([named('Star').id])
      ..createComponentFromSelection();
    final star = itemOf(editor.selectedShapes.single);
    editor
      ..select([named('Corner radii').id])
      ..createComponentFromSelection();
    final corner = itemOf(editor.selectedShapes.single);
    final part = insert(star, at: named('Strokes').selrect.center);
    final (main, copy, other) = component('Strokes');
    final mine = partOf(copy, part.id);
    editor
      ..select([mine.id])
      ..swaps.swapTo(corner)
      ..apply('Color', {
        for (final id in at(mine.id).children)
          id: at(id).patched({
            'fills': [
              {'fillColor': '#abcdef', 'fillOpacity': 1},
            ],
          }, touch: 'fill-group'),
      });
    update(copy);
    expect(at(part.id).json['componentId'], corner.id);
    expect(partOf(copy, part.id).id, mine.id);
    expect(swapSlotOf(at(mine.id)), isNull);
    expectSame(copy, main);
    expectSame(other, main);
    final theirs = at(at(part.id).children.single);
    expect(theirs.rawFills.single['fillColor'], '#abcdef');
    // The main component itself now deviates from its template in it.
    expect(asStringList(theirs.json['touched']), contains('fill-group'));
    expect(
      editor
          .mainOf(corner)!
          .shape
          .children
          .map(at)
          .single
          .rawFills
          .single['fillColor'],
      isNot('#abcdef'),
    );
  });

  test('from a copy that is inside another component', () {
    editor
      ..select([named('Star').id])
      ..createComponentFromSelection();
    final star = editor.selectedShapes.single;
    final part = insert(itemOf(star), at: named('Strokes').selrect.center);
    final (_, copy, _) = component('Strokes');
    final inner = at(part.id).children.single;
    editor.apply('Color', {
      inner: at(inner).patched({'opacity': 0.3}, touch: 'layer-effects-group'),
    });
    update(part.id);
    expect(at(at(star.id).children.single).opacity, 0.3);
    expect(at(inner).json['remoteSynced'], isTrue);
    final nested = partOf(copy, part.id);
    expect(at(nested.children.single).opacity, 0.3);
    // Parts of a copy give nothing to the outside, only the copy as a whole.
    editor
      ..apply('Color', {
        nested.children.single: at(
          nested.children.single,
        ).patched({'opacity': 0.9}, touch: 'layer-effects-group'),
      })
      ..select([nested.id]);
    expect(editor.canUpdateMain, isFalse);
  });

  test('variants keep their name', () {
    editor
      ..select([named('Strokes').id])
      ..createComponentFromSelection()
      ..variants.create();
    final item = editor.variants.components.single.item;
    final copy = insert(item);
    final main = editor.mainOf(item)!.shape.id;
    final name = at(main).name;
    editor
      ..rename(at(copy.id), 'Own Name')
      ..select([copy.id])
      ..updateSelected(
        'Opacity',
        (s) => s.patched({'opacity': 0.5}, touch: 'layer-effects-group'),
      );
    update(copy.id);
    expect(at(main).opacity, 0.5);
    expect(at(main).name, name);
    expect(at(copy.id).name, 'Own Name');
    expect(asStringList(at(copy.id).json['touched']), ['name-group']);
  });

  test('stretched by the layout, it does not pass on its width', () {
    final (main, copy, _) = component('Strokes');
    final size = at(main).selrect.size;
    final home = named('Nested').id;
    editor
      ..select([copy])
      ..cutSelection()
      ..select([home])
      ..paste(at: null, visible: _visible);
    final inside = editor.selectedShapes.single.id;
    expect(at(inside).parentId, home);
    editor
      ..select([home])
      ..toggleLayout()
      ..select([inside])
      ..setLayoutAttrs('Width', (_) => {'layoutItemHSizing': 'fill'})
      ..updateSelected(
        'Opacity',
        (s) => s.patched({'opacity': 0.5}, touch: 'layer-effects-group'),
      );
    expect(at(inside).selrect.width, isNot(size.width));
    update(inside);
    expect(at(main).selrect.size, size);
    expect(at(main).opacity, 0.5);
    expect(at(main).json['layoutItemHSizing'], isNull);
  });

  test('random changes always arrive', () {
    final random = Random(7);
    var updates = 0;
    for (var round = 0; round < 40; round++) {
      editor.open(PenpotPackage.decode(bytes));
      final board = const [
        'Strokes',
        'Fills',
        'Text',
        'Nested',
      ][round % 4];
      final layout = round % 3 == 0
          ? null
          : round % 3 == 1
          ? LayoutKind.flex
          : LayoutKind.grid;
      if (layout != null) {
        editor
          ..select([named(board).id])
          ..toggleLayout(layout);
      }
      final (main, copy, other) = component(board);
      expect(at(main).hasLayout, layout != null);
      for (var i = 0; i < 6; i++) {
        final parts = [
          for (final s in editor.page!.subtreeOf(copy))
            if (s.id != copy) s,
        ];
        final part = parts[random.nextInt(parts.length)];
        editor.select([part.id]);
        switch (random.nextInt(layout == null ? 6 : 9)) {
          case 0:
            editor.moveSelectionBy(
              Offset(random.nextInt(40) - 20, random.nextInt(40) - 20),
            );
          case 1:
            editor.updateSelected(
              'Opacity',
              (s) => s.patched({
                'opacity': random.nextInt(9) / 10,
              }, touch: 'layer-effects-group'),
            );
          case 2:
            editor.resizeEach(
              'Size',
              (s) => s.selrect.size * (0.6 + random.nextDouble()),
            );
          case 3:
            editor.rotateEach(random.nextInt(360).toDouble());
          case 4:
            editor
              ..select([copy])
              ..resizeEach('Size', (s) => s.selrect.size * 1.1);
          case 5:
            editor.updateSelected(
              'Hide',
              (s) => s.patched({'hidden': true}, touch: 'visibility-group'),
            );
          case 6:
            editor
              ..select([copy])
              ..setLayoutAttrs(
                'Spacing',
                (_) => {
                  'layoutGap': {
                    'rowGap': random.nextInt(30),
                    'columnGap': random.nextInt(30),
                  },
                },
              );
          case 7:
            editor
              ..select([
                at(copy).children[random.nextInt(at(copy).children.length)],
              ])
              ..setLayoutAttrs(
                'Margin',
                (_) => {
                  'layoutItemMargin': {
                    'm1': random.nextInt(20),
                    'm2': 0,
                    'm3': 0,
                    'm4': random.nextInt(20),
                  },
                },
              );
          case 8:
            editor
              ..select([copy])
              ..setLayoutAttrs(
                'Alignment',
                (_) => {
                  'layoutAlignItems': const [
                    'start',
                    'center',
                    'end',
                  ][random.nextInt(3)],
                },
              );
        }
      }
      editor.select([copy]);
      if (!editor.canUpdateMain) continue;
      updates++;
      update(copy);
      expectSame(copy, main);
      expectSame(other, main);
    }
    expect(updates, greaterThan(30));
  });

  group('Restoring', () {
    test('a deleted main component returns to its place', () {
      final (main, copy, other) = component('Strokes');
      final before = {
        for (final s in editor.page!.subtreeOf(main)) s.id: s.json,
      };
      editor.select([copy]);
      expect(editor.canRestoreMain, isFalse);
      editor
        ..select([main])
        ..deleteSelection()
        ..select([copy, other]);
      expect(editor.canRestoreMain, isTrue);
      expect(editor.restoresVariants, isFalse);
      editor.restoreMainComponents();
      expectValidCopies(editor);
      for (final MapEntry(key: id, value: json) in before.entries) {
        // Only saving records which page a shape belongs to.
        expect(
          sameJson(
            {...at(id).json}..remove('pageId'),
            {...json}..remove('pageId'),
          ),
          isTrue,
          reason: '${json['name']}',
        );
      }
      expect(editor.selection, {main});
      expect(editor.library.components, hasLength(1));
      // Copies follow it again.
      final part = at(main).children.first;
      editor.apply('Color', {
        part: at(part).patched({'opacity': 0.2}),
      });
      expect(partOf(copy, part).opacity, 0.2);
      expect(partOf(other, part).opacity, 0.2);
      editor
        ..undo()
        ..undo();
      expect(editor.page![main], isNull);
      expect(editor.library.components, isEmpty);
    });

    test('from a deleted page', () {
      editor
        ..select([named('Strokes').id])
        ..createComponentFromSelection();
      final main = editor.selectedShapes.single;
      final item = itemOf(main);
      final first = editor.page!.id;
      editor.selectPage(1);
      final copy = insert(item);
      expect(
        editor.deletePage(
          editor.document!.pages.indexWhere((p) => p.id == first),
        ),
        isNull,
      );
      editor.select([copy.id]);
      expect(editor.canRestoreMain, isTrue);
      editor.restoreMainComponents();
      expectValidCopies(editor);
      expect(at(main.id).parentId, kRootId);
      expect(editor.library.components, hasLength(1));
    });

    test('a variant returns to its set', () {
      editor
        ..select([named('Strokes').id])
        ..createComponentFromSelection()
        ..variants.create();
      final second = editor.selectedShapes.single;
      final set = second.parentId;
      final copy = insert(itemOf(second));
      editor
        ..select([second.id])
        ..deleteSelection();
      // In the meantime the set has one more property.
      editor
        ..select([set])
        ..variants.addProperty()
        ..select([copy.id]);
      expect(editor.restoresVariants, isTrue);
      editor.restoreMainComponents();
      expectValidCopies(editor);
      expect(at(second.id).parentId, set);
      expect(at(second.id).json['variantId'], set);
      editor.select([set]);
      final variants = editor.variants.selectedSet!;
      expect(variants.variants, hasLength(2));
      for (final variant in variants.variants) {
        expect(variant.properties, hasLength(2));
      }
    });

    test('without the set it becomes a component of its own', () {
      editor
        ..select([named('Strokes').id])
        ..createComponentFromSelection()
        ..variants.create();
      final second = editor.selectedShapes.single;
      final copy = insert(itemOf(second));
      editor
        ..select([second.parentId])
        ..deleteSelection()
        ..select([copy.id]);
      expect(editor.restoresVariants, isFalse);
      editor.restoreMainComponents();
      expectValidCopies(editor);
      expect(at(second.id).parentId, kRootId);
      expect(at(second.id).json['variantId'], isNull);
      expect(editor.library.components.single.json['variantId'], isNull);
    });
  });
}
