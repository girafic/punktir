import 'dart:io';
import 'dart:ui';

import 'package:flutter_test/flutter_test.dart';
import 'package:punktir/editor/editor_controller.dart';
import 'package:punktir/editor/sync.dart';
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

  /// Turns [name] into a component.
  LibraryItem component(String name) {
    editor.select([named(name).id]);
    expect(editor.createComponentFromSelection(), isNull);
    return itemOf(editor.selectedShapes.single);
  }

  /// Puts a copy of [item] into the middle of [visible].
  Shape insert(LibraryItem item, {Rect visible = _visible, Offset? at}) {
    editor.select(const []);
    expect(editor.insertComponent(item, at: at, visible: visible), isNull);
    return editor.selectedShapes.single;
  }

  /// Component “Card” with a copy of [inner] in it.
  (LibraryItem, Shape) card(LibraryItem inner) {
    final board = named('Strokes');
    final part = insert(inner, at: board.selrect.center);
    expect(part.parentId, board.id);
    editor
      ..select([board.id])
      ..createComponentFromSelection();
    return (itemOf(at(board.id)), at(part.id));
  }

  String nameIn(Shape copy) => at(copy.children.single).name;

  void expectValid() => expectValidCopies(editor);

  test('a copy becomes another one, in the same place', () {
    final star = component('Star');
    final corner = component('Corner radii');
    final copy = insert(star);
    editor.moveSelectionBy(const Offset(10, 20));
    final place = at(copy.id).selrect.topLeft;
    final below = editor.page!.root.children.indexOf(copy.id);
    editor.apply('Setup', {
      copy.id: at(
        copy.id,
      ).patched({'opacity': 0.5}, touch: 'layer-effects-group'),
    });
    expect(editor.swaps.canSwap, isTrue);
    expect(editor.swaps.componentOf(at(copy.id))!.id, star.id);
    expect(editor.swaps.swapTo(corner), isNull);
    expectValid();

    final now = at(copy.id);
    expect(now.json['componentId'], corner.id);
    expect(now.isCopy, isTrue);
    expect(now.json['componentRoot'], isTrue);
    expect(nameIn(now), 'Corner radii');
    expect(now.selrect.topLeft, place);
    expect(now.selrect.size, editor.mainOf(corner)!.shape.selrect.size);
    expect(editor.page!.root.children.indexOf(copy.id), below);
    expect(editor.selection, {copy.id});
    // Own changes from before belonged to the old content.
    expect(now.opacity, 1);
    expect(asStringList(now.json['touched']), isEmpty);
    // Nothing is left behind.
    expect(
      editor.page!.objects.values
          .where((s) => s.id != s.parentId)
          .every((s) => s.isRoot || at(s.parentId).children.contains(s.id)),
      isTrue,
    );
    editor.undo();
    expect(at(copy.id).json['componentId'], star.id);
    expect(nameIn(at(copy.id)), 'Star');
  });

  test('in the main component, its copies follow', () {
    final star = component('Star');
    final corner = component('Corner radii');
    final (item, part) = card(star);
    final copy = insert(item);
    Shape partOf(Shape card) => editor.page!
        .subtreeOf(card.id)
        .firstWhere((s) => s.id != card.id && s.isComponentRoot);
    expect(partOf(copy).json['componentId'], star.id);
    editor.select([part.id]);
    expect(editor.swaps.swapTo(corner), isNull);
    expectValid();
    expect(at(part.id).json['componentId'], corner.id);
    expect(partOf(at(copy.id)).json['componentId'], corner.id);
    expect(nameIn(partOf(at(copy.id))), 'Corner radii');
  });

  test(
    'in a copy the swap stays, even if the original changes',
    () {
      final star = component('Star');
      final corner = component('Corner radii');
      final (item, part) = card(star);
      final copy = insert(item);
      final mine = editor.page!
          .subtreeOf(copy.id)
          .firstWhere((s) => s.json['shapeRef'] == part.id);
      editor.select([mine.id]);
      expect(editor.swaps.swapTo(corner), isNull);
      expectValid();
      // Penpot remembers which part it stands for.
      expect(swapSlotOf(at(mine.id)), part.id);
      expect(at(mine.id).json['componentRoot'], isNull);
      expect(at(part.id).json['componentId'], star.id);

      editor
        ..select([editor.mainOf(item)!.shape.id])
        ..updateSelected('Name', (s) => s.patched({'opacity': 0.7}));
      expect(at(copy.id).opacity, 0.7);
      expect(at(mine.id).json['componentId'], corner.id);
      expect(nameIn(at(mine.id)), 'Corner radii');
    },
  );

  test('a component does not get into itself', () {
    final star = component('Star');
    final (item, part) = card(star);
    editor.select([part.id]);
    expect(editor.swaps.loops(item), isTrue);
    expect(editor.swaps.loops(star), isFalse);
    expect(editor.swaps.swapTo(item), isNotNull);
    expect(at(part.id).json['componentId'], star.id);
  });

  test('several at once, main components stay', () {
    final star = component('Star');
    final corner = component('Corner radii');
    final first = insert(star);
    final second = insert(star, visible: _visible.translate(900, 0));
    final main = editor.mainOf(star)!.shape;
    editor.select([first.id, second.id, main.id]);
    expect(editor.swaps.copies, hasLength(2));
    expect(editor.swaps.swapTo(corner), isNull);
    expectValid();
    for (final copy in [first, second]) {
      expect(at(copy.id).json['componentId'], corner.id);
    }
    expect(at(main.id).json['componentId'], star.id);
    editor.undo();
    for (final copy in [first, second]) {
      expect(at(copy.id).json['componentId'], star.id);
    }
  });

  test('in a layout, place and own margin stay', () {
    final star = component('Star');
    final corner = component('Corner radii');
    final board = named('Fills');
    final part = insert(star, at: board.selrect.center);
    editor.select([board.id]);
    editor.updateSelected(
      'Layout',
      (s) => s.patched({
        'layout': 'flex',
        'layoutFlexDir': 'row',
        'layoutGap': {'rowGap': 8, 'columnGap': 8},
      }),
    );
    editor.apply('Spacing', {
      part.id: at(part.id).patched({
        'layoutItemMargin': {'m1': 12, 'm2': 0, 'm3': 0, 'm4': 0},
      }),
    });
    final index = at(board.id).children.indexOf(part.id);
    editor.select([part.id]);
    expect(editor.swaps.swapTo(corner), isNull);
    expectValid();
    expect(at(board.id).children.indexOf(part.id), index);
    expect(asJson(at(part.id).json['layoutItemMargin'])!['m1'], 12);
  });

  test('libraries are there with their name', () {
    component('Star');
    final libraries = editor.swaps.libraries;
    expect(libraries.first.id, editor.page!.fileId);
    expect(libraries.first.name, isNotEmpty);
    expect(
      editor.variants.componentsIn(libraries.first.id).single.item.name,
      'Star',
    );
    expect(editor.variants.componentsIn('does not exist'), isEmpty);
  });
}
