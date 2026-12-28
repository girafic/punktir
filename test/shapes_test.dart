import 'dart:io';
import 'dart:ui';

import 'package:flutter_test/flutter_test.dart';
import 'package:punktir/editor/editor_controller.dart';
import 'package:punktir/editor/resize.dart';
import 'package:punktir/editor/shape_factory.dart';
import 'package:punktir/editor/text_edit.dart';
import 'package:punktir/format/json_utils.dart';
import 'package:punktir/format/penpot_package.dart';
import 'package:punktir/model/matrix2d.dart';
import 'package:punktir/model/shape.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late EditorController editor;

  Shape named(String name) =>
      editor.page!.objects.values.firstWhere((s) => s.name == name);

  /// Every reference is right in both directions, nothing hangs in the air.
  void expectConsistent() {
    final page = editor.page!;
    for (final shape in page.objects.values) {
      for (final id in shape.children) {
        expect(
          page[id]?.parentId,
          shape.id,
          reason: 'child $id of ${shape.name}',
        );
      }
      expect(
        page[shape.parentId],
        isNotNull,
        reason: 'parent of ${shape.name}',
      );
      if (!shape.isRoot) {
        expect(page[shape.parentId]!.children, contains(shape.id));
      }
      expect(page[shape.json['frameId'] as String]?.type, ShapeType.frame);
    }
  }

  void draw(EditorTool tool, Offset from, [Offset? to]) {
    editor
      ..tool = tool
      ..beginDrawing(from);
    if (to != null) editor.drawTo(to);
    editor.finishDrawing(dragged: to != null);
  }

  setUp(() {
    editor = EditorController()
      ..open(
        PenpotPackage.decode(File('assets/demo.penpot').readAsBytesSync()),
      );
  });

  tearDown(() => editor.dispose());

  group('Creating', () {
    test('a drawn rectangle ends up in the board below', () {
      draw(
        EditorTool.rect,
        const Offset(900, 600),
        const Offset(1000.4, 649.6),
      );
      final shape = editor.selectedShapes.single;
      expect(shape.selrect, const Rect.fromLTWH(900, 600, 100, 50));
      expect(editor.page![shape.parentId]!.name, 'Rotated board');
      expect(editor.tool, EditorTool.select);
      expectConsistent();
      editor.undo();
      expect(editor.page![shape.id], isNull);
      expect(editor.canUndo, isFalse);
    });

    test('a click creates 100 × 100 around the pointer', () {
      draw(EditorTool.ellipse, const Offset(-300, -300));
      final shape = editor.selectedShapes.single;
      expect(shape.type, ShapeType.circle);
      expect(shape.selrect, const Rect.fromLTWH(-350, -350, 100, 100));
      expect(shape.parentId, kRootId);
      expectConsistent();
    });

    test('line and arrow are paths of two points', () {
      // Neither the grid nor other elements attract the ends.
      draw(
        EditorTool.line,
        const Offset(-300.4, -300.6),
        const Offset(-200.2, -270.3),
      );
      final line = editor.selectedShapes.single;
      expect(editor.tool, EditorTool.select);
      expect(line.type, ShapeType.path);
      expect(line.json['content'], 'M-300.4,-300.6L-200.2,-270.3');
      expect(line.json['fills'], isEmpty);
      expect(line.rawStrokes.single, {
        'strokeStyle': 'solid',
        'strokeAlignment': 'center',
        'strokeWidth': 1,
        'strokeColor': '#000000',
        'strokeOpacity': 1,
      });
      expect(line.parentId, kRootId);
      expectConsistent();

      draw(EditorTool.arrow, const Offset(900, 600), const Offset(980, 600));
      final arrow = editor.selectedShapes.single;
      expect(arrow.rawStrokes.single['strokeCapEnd'], 'triangle-arrow');
      expect(arrow.rawStrokes.single.containsKey('strokeCapStart'), isFalse);
      expect(editor.page![arrow.parentId]!.name, 'Rotated board');
      expectConsistent();
      editor.undo();
      expect(editor.page![arrow.id], isNull);
    });

    test('a click creates a line of 100 around the pointer', () {
      draw(EditorTool.line, const Offset(-300, -300));
      expect(
        editor.selectedShapes.single.json['content'],
        'M-350.0,-300.0L-250.0,-300.0',
      );
      // Up to ten screen pixels, dragging counts as a click.
      draw(EditorTool.line, const Offset(-300, -300), const Offset(-294, -300));
      expect(
        editor.selectedShapes.single.json['content'],
        'M-350.0,-300.0L-250.0,-300.0',
      );
    });

    test('Shift keeps lines at multiples of 15 degrees', () {
      editor
        ..tool = EditorTool.line
        ..beginDrawing(const Offset(-300, -300))
        ..drawTo(const Offset(-200, -297), square: true)
        ..finishDrawing(dragged: true);
      final rect = editor.selectedShapes.single.selrect;
      expect(rect.height, closeTo(0.01, 1e-9));
      expect(rect.width, closeTo(100.045, 0.001));
    });

    test('a new board takes in what lies inside', () {
      draw(EditorTool.rect, const Offset(2000, 0), const Offset(2100, 100));
      final inside = editor.selectedShapes.single.id;
      draw(EditorTool.board, const Offset(1950, -50), const Offset(2200, 200));
      final board = editor.selectedShapes.single;
      expect(board.children, [inside]);
      expect(editor.page![inside]!.json['frameId'], board.id);
      expect(editor.page!.root.children, isNot(contains(inside)));
      expectConsistent();
    });

    test('text grows with its content and keeps its style', () {
      draw(EditorTool.text, const Offset(2000, 0));
      final before = editor.selectedShapes.single;
      expect(before.json['growType'], 'auto-width');
      editor.setText(before.id, 'A line that is clearly longer\nand one more');
      final after = editor.selectedShapes.single;
      expect(plainText(after), 'A line that is clearly longer\nand one more');
      expect(after.selrect.width, greaterThan(before.selrect.width));
      expect(after.selrect.height, greaterThan(before.selrect.height));
      expect(after.text.paragraphs.last.spans.single.fontSize, 14);
      expect(
        (after.selrect.topLeft - before.selrect.topLeft).distance,
        lessThan(0.01),
      );
    });
  });

  group('Deleting', () {
    test('the last child takes the empty group along', () {
      final group = named('Group 50 %');
      editor
        ..select([named('A').id])
        ..deleteSelection();
      expect(named('Group 50 %').children, hasLength(1));
      expect(named('Group 50 %').bounds.left, closeTo(520, 0.01));
      editor
        ..select([named('B').id])
        ..deleteSelection();
      expect(editor.page![group.id], isNull);
      expectConsistent();
      editor
        ..undo()
        ..undo();
      expect(identical(editor.page![group.id], group), isTrue);
    });

    test('without a mask, an ordinary group remains', () {
      editor
        ..select([named('Mask shape').id])
        ..deleteSelection();
      expect(named('Mask').isMaskedGroup, isFalse);
      expect(named('Mask').children, hasLength(2));
      expectConsistent();
    });

    test('copies hide instead of deleting', () {
      final page = editor.page!;
      final main = named('Star');
      final group = named('Group 50 %');
      editor
        ..apply('Setup', {
          main.id: main.patched({'componentId': 'c', 'mainInstance': true}),
          group.id: group.patched({'componentId': 'c', 'shapeRef': main.id}),
        })
        ..select([named('A').id])
        ..deleteSelection();
      expect(named('A').hidden, isTrue);
      expect(editor.page!.objects, hasLength(page.objects.length));
    });

    test('references in interactions and guides disappear too', () {
      final board = named('Strokes');
      final other = named('Star');
      final start = editor.page!;
      final prepared = start.withChanges(
        changed: {
          other.id: other.patched({
            'interactions': [
              {'actionType': 'navigate', 'destination': board.id},
              {'actionType': 'open-url', 'url': 'https://example.com'},
            ],
          }),
        },
        meta: {
          ...start.meta,
          'guides': {
            'g': {'id': 'g', 'frameId': board.id, 'axis': 'x', 'position': 1},
          },
        },
      );
      editor
        ..open(editor.document!.withPage(prepared))
        ..select([board.id])
        ..deleteSelection();
      expect(asJsonList(named('Star').json['interactions']), hasLength(1));
      expect(editor.page!.meta['guides'], isEmpty);
      expectConsistent();
    });

    test('deleted shapes are missing in the saved file', () async {
      final board = named('Strokes');
      final gone = editor.page!.subtreeOf(board.id).map((s) => s.id).toList();
      editor
        ..select([board.id])
        ..deleteSelection();
      final saved = PenpotPackage.decode(
        await PenpotPackage.write(editor.document!),
      );
      for (final id in gone) {
        expect(saved.entries.keys.where((path) => path.contains(id)), isEmpty);
      }
      expect(saved.pages.first.objects, hasLength(editor.page!.objects.length));
    });
  });

  group('Resizing', () {
    test('children of a board keep their distance to the top left', () {
      final child = named('Stroke center');
      editor
        ..select([named('Strokes').id])
        ..resizeEach('Size', (s) => const Size(600, 500));
      expect(named('Strokes').selrect.size, const Size(600, 500));
      expect(identical(named('Stroke center'), child), isTrue);
    });

    test('children of a group grow along', () {
      final child = named('A');
      final group = named('Group 50 %');
      editor
        ..select([group.id])
        ..resizeEach('Size', (s) => s.selrect.size * 2);
      expect(named('A').selrect.width, closeTo(child.selrect.width * 2, 0.01));
      expect(
        named('Group 50 %').selrect.width,
        closeTo(group.selrect.width * 2, 0.01),
      );
    });

    test('the top left handle keeps the bottom right corner fixed', () {
      final shape = named('Corner radii');
      editor
        ..select([shape.id])
        ..beginInteraction()
        ..dragHandleBy(ResizeHandle.topLeft, const Offset(-20, -10))
        ..commitInteraction('Scale');
      expect(
        named('Corner radii').selrect,
        const Rect.fromLTRB(12, 78, 152, 176),
      );
      editor
        ..beginInteraction()
        ..dragHandleBy(ResizeHandle.right, const Offset(-5000, 0))
        ..commitInteraction('Scale');
      expect(named('Corner radii').selrect.width, 1);
    });

    test('for a rotated shape, the opposite side stays in place', () {
      final shape = named('Rotated');
      // Otherwise the frame around it still moves to whole units.
      editor.toggleView(ViewFlag.snapToPixels);
      editor
        ..select([shape.id])
        ..beginInteraction()
        ..dragHandleBy(ResizeHandle.right, const Offset(40, 15))
        ..commitInteraction('Scale');
      final after = named('Rotated');
      expect((after.points[0] - shape.points[0]).distance, lessThan(0.01));
      expect((after.points[3] - shape.points[3]).distance, lessThan(0.01));
      expect(after.selrect.width, greaterThan(shape.selrect.width));
      expect(after.selrect.height, closeTo(shape.selrect.height, 0.01));
    });

    test('Shift keeps the ratio, Alt the center', () {
      const frame = SelectionFrame(
        Rect.fromLTWH(0, 0, 100, 50),
        Matrix2D.identity,
      );
      final ratio = frame.dragged(
        ResizeHandle.bottomRight,
        const Offset(100, 0),
        keepRatio: true,
      );
      expect(ratio, const Rect.fromLTWH(0, 0, 200, 100));
      final centered = frame.dragged(
        ResizeHandle.right,
        const Offset(10, 0),
        fromCenter: true,
      );
      expect(centered, const Rect.fromLTWH(-10, 0, 120, 50));
    });

    test('text resized by hand no longer grows in width', () {
      draw(EditorTool.text, const Offset(2000, 0));
      editor.resizeEach('Width', (s) => Size(200, s.selrect.height));
      expect(editor.selectedShapes.single.json['growType'], 'auto-height');
      expect(editor.selectedShapes.single.selrect.width, closeTo(200, 0.01));
    });
  });

  test('a moved shape is the same as one read from its JSON', () {
    for (final shape in editor.page!.objects.values) {
      final moved = shape.translated(12.5, -3).translated(-2, 40).arranged;
      final read = Shape(moved.json);
      final why = shape.name;
      expect(moved.isArranged, isTrue);
      expect(moved.isOriginal, isFalse);
      expect(moved.id, shape.id);
      expect(
        (moved.selrect.topLeft - shape.selrect.topLeft - const Offset(10.5, 37))
            .distance,
        lessThan(1e-9),
        reason: why,
      );
      expect(
        (read.selrect.topLeft - moved.selrect.topLeft).distance,
        lessThan(1e-9),
        reason: why,
      );
      expect(
        (read.bounds.topLeft - moved.bounds.topLeft).distance,
        lessThan(1e-9),
        reason: why,
      );
      expect(
        (read.matrix.apply(Offset.zero) - moved.matrix.apply(Offset.zero))
            .distance,
        lessThan(1e-9),
        reason: why,
      );
      expect(moved.type, read.type);
      expect(moved.parentId, read.parentId);
      expect(moved.children, read.children);
      expect(moved.radii, read.radii);
      expect(moved.fills, hasLength(read.fills.length));
      expect(moved.strokes, hasLength(read.strokes.length));
      expect(
        [for (final paragraph in moved.text.paragraphs) paragraph.text],
        [for (final paragraph in read.text.paragraphs) paragraph.text],
      );
      expect(moved.pathData == null, read.pathData == null);
      if (read.pathData case final path?) {
        final gap = path.bounds.topLeft - moved.pathData!.bounds.topLeft;
        expect(gap.distance, lessThan(1e-6), reason: why);
      }
      expect(moved.movedSince(shape), const Offset(10.5, 37));
      expect(shape.movedSince(moved), const Offset(-10.5, -37));
      expect(moved.patched(const {'name': 'x'}).movedSince(shape), isNull);
    }
  });
}
