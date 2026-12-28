import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:punktir/editor/editor_controller.dart';
import 'package:punktir/editor/structure.dart';
import 'package:punktir/format/json_utils.dart';
import 'package:punktir/format/penpot_package.dart';
import 'package:punktir/model/document.dart';
import 'package:punktir/model/shape.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late EditorController editor;

  PenpotPage page() => editor.page!;
  Shape named(String name) =>
      page().objects.values.firstWhere((s) => s.name == name);
  List<String> childrenOf(String name) => [
    for (final id in named(name).children) page()[id]!.name,
  ];

  void expectConsistent() {
    for (final shape in page().objects.values) {
      if (shape.isRoot) continue;
      final parent = page()[shape.parentId]!;
      expect(parent.children, contains(shape.id), reason: shape.name);
      final frameId = parent.type == ShapeType.frame
          ? parent.id
          : parent.json['frameId'];
      expect(shape.json['frameId'], frameId, reason: 'board of ${shape.name}');
    }
  }

  void patch(Shape shape, Json attrs) =>
      editor.apply('Setup', {shape.id: shape.patched(attrs)});

  setUp(() {
    editor = EditorController()
      ..open(
        PenpotPackage.decode(File('assets/demo.penpot').readAsBytesSync()),
      );
  });

  tearDown(() => editor.dispose());

  test('moving elsewhere changes parent, board and constraints, but not the '
      'position', () {
    final shape = named('Corner radii');
    final board = named('Strokes');
    editor
      ..select([shape.id])
      ..relocateSelection(board.id, 0);
    final moved = named('Corner radii');
    expect(moved.parentId, board.id);
    expect(childrenOf('Strokes').first, 'Corner radii');
    expect(moved.selrect, shape.selrect);
    expect(moved.json['constraintsH'], 'left');
    expect(moved.json['constraintsV'], 'top');
    expectConsistent();
    editor.undo();
    expect(identical(named('Corner radii'), shape), isTrue);
  });

  test('on the page itself there are no constraints', () {
    editor
      ..select([named('Corner radii').id])
      ..relocateSelection(named('Strokes').id, 0)
      ..relocateSelection(kRootId, 0);
    expect(named('Corner radii').json.containsKey('constraintsH'), isFalse);
    expect(page().root.children.first, named('Corner radii').id);
    expectConsistent();
  });

  test('a board in a board disappears from the viewer', () {
    editor
      ..select([named('Strokes').id])
      ..relocateSelection(named('Fills').id, 0);
    expect(named('Strokes').json['hideInViewer'], isTrue);
    expect(named('Stroke inner').json['frameId'], named('Strokes').id);
    expectConsistent();
  });

  test('several layers keep their order among each other', () {
    editor
      ..select([named('B').id, named('Star').id, named('Title').id])
      ..relocateSelection(named('Strokes').id, 2);
    expect(childrenOf('Strokes').take(5), [
      'Title 2',
      'Stroke inner',
      'Title',
      'Star',
      'B',
    ]);
    expectConsistent();
  });

  test('the old group shrinks, the new one grows, an empty one disappears', () {
    final group = named('Group 50 %');
    editor
      ..select([named('A').id])
      ..relocateSelection(named('Fills').id, 0);
    expect(named('Group 50 %').bounds.left, closeTo(520, 0.01));
    editor.relocateSelection(group.id, 0);
    expect(named('Group 50 %').bounds.left, closeTo(472, 0.01));
    expect(named('A').json['constraintsH'], 'scale');
    editor
      ..select([named('A').id, named('B').id])
      ..relocateSelection(named('Fills').id, 0);
    expect(page()[group.id], isNull);
    expectConsistent();
  });

  test(
    'the mask stays at the bottom and dissolves the group when it leaves',
    () {
      final mask = named('Mask shape');
      final group = named('Mask');
      editor
        ..select([named('B').id])
        ..relocateSelection(group.id, 0);
      expect(childrenOf('Mask').first, 'Mask shape');
      editor.select([mask.id]);
      expect(
        editor.relocateSelection(group.id, 2),
        contains('mask of the group'),
      );
      expect(childrenOf('Mask').first, 'Mask shape');
      editor.relocateSelection(named('Fills').id, 0);
      expect(named('Mask').isMaskedGroup, isFalse);
      expectConsistent();
    },
  );

  test('locked targets: itself, boolean shapes, copies', () {
    final before = page();
    editor.select([named('Nested').id]);
    expect(editor.canRelocateTo(named('Rotated board').id), isFalse);
    expect(
      editor.relocateSelection(named('Rotated board').id, 0),
      contains('is inside it'),
    );
    expect(identical(page(), before), isTrue);

    patch(named('Strokes'), {'shapeRef': 'x'});
    editor.select([named('Corner radii').id]);
    expect(editor.canRelocateTo(named('Strokes').id), isFalse);
    editor.select([named('Stroke inner').id]);
    expect(editor.canRelocateTo(kRootId), isFalse);

    patch(named('Fills'), {'layout': 'grid'});
    patch(named('Star'), {
      'layoutItemAbsolute': true,
      'layoutItemMargin': <String, dynamic>{},
    });
    editor
      ..select([named('Star').id])
      ..relocateSelection(kRootId, 0);
    expect(
      named('Star').json.keys.where((k) => k.startsWith('layoutItem')),
      isEmpty,
    );
    expectConsistent();
  });

  test('components in components lose their root mark', () {
    final inner = named('Rotated board');
    patch(named('Strokes'), {
      'componentId': 'c1',
      'componentRoot': true,
      'mainInstance': true,
    });
    patch(inner, {
      'componentId': 'c2',
      'componentRoot': true,
      'shapeRef': 'c2-main',
    });
    editor
      ..select([inner.id])
      ..relocateSelection(named('Strokes').id, 0);
    expect(page()[inner.id]!.json.containsKey('componentRoot'), isFalse);
    editor.relocateSelection(kRootId, 0);
    expect(page()[inner.id]!.json['componentRoot'], isTrue);
  });

  test(
    'layer order step by step and all the way, with several selected too',
    () {
      const parent = 'x';
      final shape = Shape({
        'id': parent,
        'type': 'group',
        'shapes': ['a', 'b', 'c', 'd'],
      });
      List<String> order(Set<String> ids, StackOrder o) =>
          reorderChildren(shape, ids, o);
      expect(order({'a'}, StackOrder.forward), ['b', 'a', 'c', 'd']);
      expect(order({'a', 'b'}, StackOrder.forward), ['c', 'a', 'b', 'd']);
      expect(order({'c', 'd'}, StackOrder.forward), ['a', 'b', 'c', 'd']);
      expect(order({'b', 'd'}, StackOrder.backward), ['b', 'a', 'd', 'c']);
      expect(order({'a', 'c'}, StackOrder.front), ['b', 'd', 'a', 'c']);
      expect(order({'b', 'd'}, StackOrder.back), ['b', 'd', 'a', 'c']);
      final masked = Shape({...shape.json, 'maskedGroup': true});
      expect(reorderChildren(masked, {'d'}, StackOrder.back), [
        'a',
        'd',
        'b',
        'c',
      ]);
      expect(reorderChildren(masked, {'b'}, StackOrder.backward), [
        'a',
        'b',
        'c',
        'd',
      ]);
    },
  );

  group('Dragging on the canvas', () {
    test('changes into the board under the pointer and back', () {
      final shape = named('Corner radii');
      editor
        ..select([shape.id])
        ..beginInteraction()
        ..dragSelectionBy(
          const Offset(700, 0),
          pointer: const Offset(792, 132),
        );
      expect(named('Corner radii').parentId, named('Strokes').id);
      editor.dragSelectionBy(
        const Offset(10, 0),
        pointer: const Offset(102, 132),
      );
      expect(named('Corner radii').parentId, named('Fills').id);
      expect(childrenOf('Fills').indexOf('Corner radii'), 1);
      editor
        ..dragSelectionBy(
          const Offset(0, -400),
          pointer: const Offset(92, -268),
        )
        ..commitInteraction('Move');
      expect(named('Corner radii').parentId, kRootId);
      expect(named('Corner radii').selrect.top, -312);
      expectConsistent();
      editor.undo();
      expect(identical(named('Corner radii'), shape), isTrue);
    });

    test('within the board the group stays responsible', () {
      editor
        ..select([named('B').id])
        ..beginInteraction()
        ..dragSelectionBy(
          const Offset(-100, 0),
          pointer: const Offset(456, 368),
        );
      expect(named('B').parentId, named('Group 50 %').id);
    });
  });

  test('layers moved elsewhere survive saving and loading', () async {
    editor
      ..select([named('Corner radii').id])
      ..relocateSelection(named('Strokes').id, 1);
    final expected = childrenOf('Strokes');
    editor.open(
      PenpotPackage.decode(await PenpotPackage.write(editor.document!)),
    );
    expect(childrenOf('Strokes'), expected);
    expectConsistent();
  });
}
