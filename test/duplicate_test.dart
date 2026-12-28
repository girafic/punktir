import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';
import 'dart:ui';

import 'package:flutter_test/flutter_test.dart';
import 'package:punktir/editor/duplicate.dart';
import 'package:punktir/editor/editor_controller.dart';
import 'package:punktir/editor/layout_edit.dart';
import 'package:punktir/editor/resize.dart';
import 'package:punktir/editor/text_edit.dart';
import 'package:punktir/format/json_utils.dart';
import 'package:punktir/format/penpot_package.dart';
import 'package:punktir/model/document.dart';
import 'package:punktir/model/matrix2d.dart';
import 'package:punktir/model/shape.dart';
import 'package:punktir/render/camera.dart';
import 'package:punktir/ui/overlay_painter.dart';

const Rect _screen = Rect.fromLTWH(0, 0, 1000, 800);

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late EditorController editor;

  PenpotPage page() => editor.page!;
  Shape named(String name) =>
      page().objects.values.firstWhere((s) => s.name == name);
  Shape selected() => editor.selectedShapes.single;
  List<String> childrenOf(Shape parent) => [
    for (final id in parent.children) page()[id]!.name,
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

  group('Duplicating', () {
    test('lies directly above the original and repeats the distance', () {
      final original = named('Corner radii');
      editor
        ..select([original.id])
        ..duplicateSelection();
      final copy = selected();
      expect(copy.id, isNot(original.id));
      expect(copy.selrect, original.selrect);
      final siblings = named('Fills').children;
      expect(siblings.indexOf(copy.id), siblings.indexOf(original.id) + 1);
      expectConsistent();

      editor
        ..moveSelectionBy(const Offset(20, 5))
        ..duplicateSelection();
      expect(
        selected().selrect.topLeft,
        original.selrect.topLeft + const Offset(40, 10),
      );
      editor
        ..undo()
        ..undo()
        ..undo();
      expect(page()[copy.id], isNull);
    });

    test('boards move beside it and take their content along', () {
      final original = named('Strokes');
      editor
        ..select([original.id])
        ..duplicateSelection();
      final copy = selected();
      expect(copy.selrect.left, original.selrect.right + 50);
      expect(childrenOf(copy), childrenOf(original));
      expect(
        copy.children.toSet().intersection(original.children.toSet()),
        isEmpty,
      );
      expectConsistent();
    });

    test('links point to the copy, flows and guides come along', () {
      final board = named('Fills');
      final prepared = page().withChanges(
        changed: {
          named('Star').id: named('Star').patched({
            'interactions': [
              {'destination': board.id},
              {'destination': named('Strokes').id},
              {'destination': 'does-not-exist'},
              {'actionType': 'prev-screen'},
            ],
          }),
        },
        meta: {
          ...page().meta,
          'flows': {
            'f1': {'id': 'f1', 'name': 'Flow-1', 'startingFrame': board.id},
          },
          'guides': {
            'g1': {
              'id': 'g1',
              'axis': 'x',
              'position': 100,
              'frameId': board.id,
            },
            'g2': {'id': 'g2', 'axis': 'y', 'position': 7, 'frameId': null},
          },
        },
      );
      final copy = cloneShapes(
        prepared,
        source: prepared,
        originals: [board],
        delta: const Offset(690, 0),
      );
      final id = copy.ids.single;
      final star = copy.page.subtreeOf(id).firstWhere((s) => s.name == 'Star');
      expect(
        [
          for (final i in asJsonList(star.json['interactions']))
            i['destination'],
        ],
        [id, named('Strokes').id, null],
      );
      final flows = asJson(copy.page.meta['flows'])!;
      final flow = asJson(flows.values.last)!;
      expect(flows, hasLength(2));
      expect((flow['name'], flow['startingFrame']), ('Flow-2', id));
      final guides = asJson(copy.page.meta['guides'])!;
      final guide = asJson(guides.values.last)!;
      expect(guides, hasLength(3));
      expect((guide['position'], guide['frameId']), (790.0, id));
    });

    test('a main component becomes a linked copy', () {
      final board = named('Strokes');
      final document = editor.document!;
      final component = {'id': 'c1', 'name': 'Strokes'};
      editor.open(
        PenpotDocument(
          name: document.name,
          pages: document.pages,
          entries: {
            ...document.entries,
            'files/${page().fileId}/components/c1.json': Uint8List.fromList(
              utf8.encode(jsonEncode(component)),
            ),
          },
          mediaToObject: document.mediaToObject,
        ),
      );
      patch(board, {
        'componentId': 'c1',
        'componentRoot': true,
        'mainInstance': true,
      });
      editor
        ..select([board.id])
        ..duplicateSelection();
      final copy = selected();
      expect(copy.json['shapeRef'], board.id);
      expect(copy.json['componentRoot'], isTrue);
      expect(copy.isMainComponent, isFalse);
      final inner = page()[copy.children.first]!;
      expect(inner.json['shapeRef'], board.children.first);

      // Parts of a copy cannot be duplicated one by one.
      editor.select([inner.id]);
      expect(editor.duplicateSelection(), contains('component copy'));
    });

    test('without an entry in the library it stays a main component', () {
      patch(named('Strokes'), {'componentId': 'c9', 'mainInstance': true});
      final before = page();
      editor.select([named('Strokes').id]);
      expect(editor.duplicateSelection(), contains('missing in the library'));
      expect(identical(page(), before), isTrue);
    });

    test('dragging with Alt is one step and can be canceled', () {
      final original = named('Corner radii');
      final before = page();
      editor
        ..select([original.id])
        ..beginDuplicateDrag()
        ..dragSelectionBy(
          const Offset(700, 0),
          pointer: const Offset(792, 132),
        );
      expect(selected().parentId, named('Strokes').id);
      expect(identical(page()[original.id], original), isTrue);
      editor.cancelInteraction();
      expect(identical(page(), before), isTrue);
      expect(editor.selection, {original.id});

      editor
        ..beginDuplicateDrag()
        ..dragSelectionBy(const Offset(10, 0), pointer: const Offset(102, 132))
        ..commitInteraction('Duplicate');
      expect(selected().selrect.left, original.selrect.left + 10);
      expectConsistent();
      editor.undo();
      expect(identical(page(), before), isTrue);
    });

    test('children of a grid: dragged out with Alt, without a new column', () {
      editor
        ..select([named('Fills').id])
        ..toggleLayout(LayoutKind.grid);
      final grid = named('Fills');
      editor
        ..select([named('Corner radii').id])
        ..beginDuplicateDrag()
        ..dragSelectionBy(
          const Offset(0, -400),
          pointer: const Offset(92, -268),
        )
        ..commitInteraction('Duplicate');
      expect(selected().parentId, kRootId);
      expect(identical(named('Fills'), grid), isTrue);
      expectConsistent();
    });
  });

  group('Clipboard', () {
    test('without a selection the copy lands in the board under the pointer', () {
      editor
        ..select([named('Corner radii').id])
        ..copySelection()
        ..select(const [])
        ..paste(at: const Offset(800, 300), visible: _screen);
      expect(selected().selrect.topLeft, const Offset(800, 300));
      expect(selected().parentId, named('Strokes').id);
      expect(editor.clipboardText, contains('"~:name":"Corner radii"'));
      expectConsistent();
    });

    test(
      'into a selected board at the same place, beside equal boards',
      () {
        final shape = named('Corner radii');
        editor
          ..select([shape.id])
          ..copySelection()
          ..select([named('Strokes').id])
          ..paste(at: null, visible: _screen);
        expect(selected().parentId, named('Strokes').id);
        expect(
          selected().selrect.topLeft,
          shape.selrect.topLeft + const Offset(700, 0),
        );

        final board = named('Fills');
        editor
          ..select([board.id])
          ..copySelection()
          ..paste(at: null, visible: _screen);
        expect(selected().selrect.topLeft, const Offset(690, 0));
        expect(page().root.children.indexOf(selected().id), 1);
        expectConsistent();
      },
    );

    test('component copies accept nothing', () {
      editor
        ..select([named('Corner radii').id])
        ..copySelection();
      patch(named('Strokes'), {'shapeRef': 'x'});
      editor
        ..select([named('Stroke inner').id])
        ..paste(at: null, visible: _screen);
      expect(selected().parentId, kRootId);
      expect(selected().selrect.topLeft, named('Stroke inner').selrect.topLeft);
    });

    test('cut, then paste on the page', () {
      final shape = named('Corner radii');
      editor
        ..select([shape.id])
        ..cutSelection();
      expect(page()[shape.id], isNull);
      editor.paste(
        at: null,
        visible: const Rect.fromLTWH(3000, 3000, 200, 200),
      );
      expect(selected().bounds.center, const Offset(3100, 3100));
      expect(selected().parentId, kRootId);
      expect(selected().json.containsKey('constraintsH'), isFalse);
      expectConsistent();
    });

    test('text from other programs becomes a layer', () {
      editor.pasteText(
        'Hello\r\nTeam\n',
        at: const Offset(2000, 0),
        visible: _screen,
      );
      expect(plainText(selected()), 'Hello\nTeam');
      expect(selected().json['growType'], 'auto-width');
      editor.pasteText(
        'Word ' * 400,
        at: const Offset(2000, 300),
        visible: _screen,
      );
      expect(selected().json['growType'], 'auto-height');
      expect(selected().selrect.width, closeTo(700, 0.01));
    });
  });

  group('Groups', () {
    test('grouping and ungrouping cancel each other out', () {
      final a = named('Corner radii');
      final b = named('Star');
      editor
        ..select([b.id, a.id])
        ..groupSelection();
      final group = selected();
      expect(childrenOf(group), ['Corner radii', 'Star']);
      expect(group.bounds, a.bounds.expandToInclude(b.bounds));
      expect(childrenOf(named('Fills')).indexOf(group.name), 5);
      expect(named('Star').json['constraintsH'], 'scale');
      expectConsistent();

      editor.ungroupSelection();
      expect(page()[group.id], isNull);
      expect(editor.selection, {a.id, b.id});
      final names = childrenOf(named('Fills'));
      expect(names.indexOf('Corner radii'), names.indexOf('Star') - 1);
      expect(named('Star').selrect, b.selrect);
      expectConsistent();
    });

    test('ungrouping a board leaves the content in its place', () {
      final board = named('Rotated board');
      final inner = named('Sticks out');
      editor
        ..select([board.id])
        ..ungroupSelection();
      expect(page()[board.id], isNull);
      expect(named('Sticks out').parentId, named('Nested').id);
      expect(named('Sticks out').points, inner.points);
      expectConsistent();
    });

    test('components and shapes stay', () {
      patch(named('Strokes'), {'componentId': 'c1'});
      editor.select([named('Strokes').id]);
      expect(editor.ungroupSelection(), contains('it is a component'));
      editor.select([named('Star').id]);
      expect(editor.ungroupSelection(), contains('it is not a group'));
      expect(editor.canUngroup, isFalse);
    });

    test('the lowest element becomes the mask', () {
      final mask = named('Corner radii');
      final content = named('Linear gradient');
      editor
        ..select([content.id, mask.id])
        ..maskSelection();
      expect(selected().isMaskedGroup, isTrue);
      expect(selected().bounds, mask.bounds);
      expect(editor.canUnmask, isTrue);
      editor.unmaskSelection();
      expect(selected().isMaskedGroup, isFalse);
      expect(selected().bounds, mask.bounds.expandToInclude(content.bounds));
    });
  });

  group('Rotating', () {
    test('around its own center and exactly back', () {
      final before = named('Corner radii');
      editor
        ..select([before.id])
        ..rotateEach(90);
      expect(selected().rotation, 90);
      expect(selected().selrect, before.selrect);
      expect(selected().bounds, const Rect.fromLTWH(48, 72, 88, 120));
      editor.rotateEach(0);
      expect(selected().transform.isIdentity, isTrue);
      expect(selected().points, before.points);
    });

    test('several rotate around their common center', () {
      final group = named('Group 50 %');
      editor
        ..select([named('A').id, named('B').id])
        ..beginInteraction()
        ..dragRotationBy(180);
      expect(editor.selectionFrame!.corners.first.dx, closeTo(592, 0.01));
      editor.commitInteraction('Rotate');
      expect(named('A').bounds.left, closeTo(520, 0.01));
      expect(named('B').bounds.left, closeTo(472, 0.01));
      expect(named('A').rotation, 180);
      expect(
        named('Group 50 %').bounds.left,
        closeTo(group.bounds.left, 0.01),
      );
      expect(
        named('Group 50 %').bounds.right,
        closeTo(group.bounds.right, 0.01),
      );
    });

    test('children rotate rigidly along and count the angle', () {
      final group = named('Group 50 %');
      final corner = named('A').points.first;
      editor
        ..select([group.id])
        ..rotateEach(45);
      expect(named('A').rotation, 45);
      expect(selected().selrect.width, closeTo(group.selrect.width, 1e-6));
      final expected = Matrix2D.rotation(
        45,
      ).around(group.selrect.center).apply(corner);
      expect((named('A').points.first - expected).distance, lessThan(1e-6));
    });

    test('only the rotated part of a copy counts as changed', () {
      patch(named('A'), {'shapeRef': 'x'});
      patch(named('Group 50 %'), {'shapeRef': 'y'});
      editor
        ..select([named('Group 50 %').id])
        ..rotateEach(10);
      expect(named('Group 50 %').json['touched'], ['geometry-group']);
      expect(named('A').json['touched'], isNull);
    });

    test('the rotation area lies diagonally outside the corners', () {
      const frame = SelectionFrame(
        Rect.fromLTWH(0, 0, 100, 50),
        Matrix2D.identity,
      );
      int? at(double x, double y) => OverlayPainter.rotationCornerAt(
        frame,
        const Camera(),
        Offset(x, y),
        22,
      );
      expect(at(110, -10), 1);
      expect(at(-10, 60), 3);
      expect(at(50, -10), isNull);
      expect(at(99, 1), isNull);
      expect(at(130, -10), isNull);
    });
  });
}
