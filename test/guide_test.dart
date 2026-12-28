import 'dart:ui';

import 'package:flutter/gestures.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:punktir/editor/editor_controller.dart';
import 'package:punktir/editor/resize.dart';
import 'package:punktir/editor/shape_factory.dart';
import 'package:punktir/format/document_edit.dart';
import 'package:punktir/format/json_utils.dart';
import 'package:punktir/main.dart';
import 'package:punktir/model/guide.dart';
import 'package:punktir/model/shape.dart';
import 'package:punktir/render/camera.dart';
import 'package:punktir/ui/canvas_menu.dart';
import 'package:punktir/ui/viewport.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late EditorController editor;

  Shape draw(EditorTool tool, Rect rect) {
    editor
      ..tool = tool
      ..beginDrawing(rect.topLeft)
      ..drawTo(rect.bottomRight)
      ..finishDrawing(dragged: true);
    return editor.selectedShapes.single;
  }

  Shape shape(String id) => editor.page![id]!;
  List<Guide> guides() => guidesOf(editor.page!);

  void pull(Offset at, {required bool vertical}) => editor.guides
    ..create(at, vertical: vertical)
    ..drop(keep: true);

  setUp(() {
    editor = EditorController()..open(blankDocument('Test', newId));
  });

  tearDown(() => editor.dispose());

  group('Guides from the rulers', () {
    test('lie freely or on the board under the pointer', () {
      final board = draw(
        EditorTool.board,
        const Rect.fromLTWH(100, 50, 400, 300),
      );
      pull(const Offset(-20.4, 900), vertical: true);
      pull(const Offset(200, 149.6), vertical: false);
      final [free, bound] = guides();
      expect((free.isVertical, free.position, free.board), (true, -20, null));
      expect((bound.isVertical, bound.position), (false, 150));
      expect(bound.board?.id, board.id);
      expect(bound.offset, 100);
      final json = asJson(editor.page!.meta['guides'])!;
      expect(json[bound.id], {
        'id': bound.id,
        'axis': 'y',
        'position': 150,
        'frameId': board.id,
      });
      expect(asJson(json[free.id])!.containsKey('frameId'), isFalse);
      editor
        ..undo()
        ..undo();
      expect(guides(), isEmpty);
    });

    test('dragged back onto the ruler they are removed', () {
      pull(const Offset(40, 0), vertical: true);
      final guide = guides().single;
      editor.guides
        ..grab(guide, const Offset(42, 0))
        ..dragTo(const Offset(10, 0));
      // The distance to the pointer stays.
      expect(editor.guides.draft!.position, 8);
      editor.guides.drop(keep: false);
      expect(guides(), isEmpty);
      editor.undo();
      expect(guides().single.position, 40);
      // Released without a result, it is no step either.
      editor.guides
        ..create(const Offset(5, 5), vertical: false)
        ..drop(keep: false);
      expect(guides(), hasLength(1));
      expect(editor.canRedo, isTrue);
    });

    test('move with their board and disappear with it', () {
      final board = draw(EditorTool.board, const Rect.fromLTWH(0, 0, 200, 200));
      pull(const Offset(50, 60), vertical: true);
      pull(const Offset(900, 60), vertical: true);
      editor
        ..select([board.id])
        ..moveSelectionBy(const Offset(30, 5));
      expect([for (final g in guides()) g.position], [80, 900]);
      editor
        ..beginInteraction()
        ..dragSelectionBy(const Offset(10, 0))
        ..dragSelectionBy(const Offset(20, 0))
        ..commitInteraction('Move');
      expect([for (final g in guides()) g.position], [100, 900]);
      editor.undo();
      expect([for (final g in guides()) g.position], [80, 900]);
      editor.deleteSelection();
      expect(guides().single.position, 900);
    });

    test('change the color and remove all of a board', () {
      final board = draw(EditorTool.board, const Rect.fromLTWH(0, 0, 200, 200));
      pull(const Offset(50, 60), vertical: true);
      pull(const Offset(900, 60), vertical: true);
      editor.guides.recolor(guides().first.id, '#51cf66');
      expect(guides().first.color, '#51cf66');
      expect(guides().last.color, Guide.colorHex);
      editor.select([board.id]);
      expect(editor.guides.selectionHasGuides, isTrue);
      editor.guides.removeFromSelection();
      expect(guides().single.position, 900);
      expect(editor.guides.selectionHasGuides, isFalse);
    });

    test('outside the board and in rotated ones they are not visible', () {
      final board = draw(EditorTool.board, const Rect.fromLTWH(0, 0, 200, 200));
      pull(const Offset(150, 60), vertical: true);
      expect(editor.guides.visible, hasLength(1));
      editor
        ..select([board.id])
        ..resizeEach('Width', (_) => const Size(100, 200));
      expect(editor.guides.visible, isEmpty);
      editor
        ..undo()
        ..rotateEach(10);
      expect(editor.guides.visible, isEmpty);
      editor
        ..undo()
        ..toggleView(ViewFlag.rulers);
      expect(editor.guides.visible, isEmpty);
    });
  });

  group('Guides of a board', () {
    const board = Rect.fromLTWH(10, 20, 240, 100);
    BoardGrid grid(String type, Json params) =>
        BoardGrid({'type': type, 'display': true, 'params': params});

    test('twelve stretched columns with a gutter', () {
      final areas = grid('column', {
        'size': 12,
        'type': 'stretch',
        'gutter': 8,
        'margin': 0,
      }).areasIn(board);
      expect(areas, hasLength(12));
      expect(areas.first.left, 10);
      expect(areas.last.right, closeTo(250, 1e-6));
      expect(areas[1].left - areas[0].right, closeTo(8, 1e-6));
      expect(areas.first.height, 100);
    });

    test('fixed width, aligned and with a margin', () {
      Json params(String type) => {
        'size': 3,
        'itemLength': 20,
        'type': type,
        'gutter': 10,
        'margin': 5,
      };
      expect(grid('column', params('left')).areasIn(board).first.left, 15);
      expect(grid('column', params('right')).areasIn(board).last.right, 245);
      expect(
        grid('column', params('center')).areasIn(board)[1].center.dx,
        board.center.dx,
      );
      final rows = grid('row', params('left')).areasIn(board);
      expect(rows[1], const Rect.fromLTWH(10, 55, 240, 20));
      // When stretched, the rest is distributed to the gaps.
      expect(grid('column', params('stretch')).gutterIn(board), 85);
    });

    test('without a number, as many as there is room for', () {
      expect(
        grid('column', {
          'itemLength': 50,
          'type': 'left',
          'gutter': 10,
          'margin': 0,
        }).areasIn(board),
        hasLength(4),
      );
      expect(grid('column', {'size': 0}).areasIn(board), isEmpty);
    });

    test('values of a new kind come from the page', () {
      expect(
        BoardGrid.defaultsFor(editor.page!, BoardGridType.square)['size'],
        16,
      );
      editor.guides.setDefault(
        grid('square', {
          'size': 8,
          'color': {'color': '#ff0000', 'opacity': 1},
        }),
      );
      expect(
        BoardGrid.defaultsFor(editor.page!, BoardGridType.square)['size'],
        8,
      );
      expect(
        BoardGrid.defaultsFor(editor.page!, BoardGridType.row)['size'],
        12,
      );
    });
  });

  group('Snapping', () {
    late Shape fixed;
    late Shape moving;

    setUp(() {
      fixed = draw(EditorTool.rect, const Rect.fromLTWH(100, 100, 50, 40));
      moving = draw(EditorTool.rect, const Rect.fromLTWH(300, 300, 50, 30));
      editor.beginInteraction();
    });

    test('at edge and center of other elements', () {
      // 194 to the left would be 106, six are missing up to 100.
      expect(
        editor.snapping.moveBy(const Offset(-194, 80)),
        const Offset(-200, 80),
      );
      final marks = editor.snapping.marks;
      expect(marks.lines, isNotEmpty);
      expect(marks.points, contains(const Offset(100, 100)));
      // Too far away.
      expect(
        editor.snapping.moveBy(const Offset(-188, 80)),
        const Offset(-188, 80),
      );
      expect(editor.snapping.marks.isEmpty, isTrue);
      // Vertically the centers lie on top of each other.
      expect(
        editor.snapping.moveBy(const Offset(0, -194)),
        const Offset(0, -195),
      );
    });

    test('when zoomed in, the snapping radius gets finer', () {
      editor.camera.value = const Camera(zoom: 4);
      expect(
        editor.snapping.moveBy(const Offset(-194, 80)),
        const Offset(-194, 80),
      );
      expect(
        editor.snapping.moveBy(const Offset(-198, 80)),
        const Offset(-200, 80),
      );
    });

    test('with Shift only along one axis', () {
      expect(
        editor.snapping.moveBy(const Offset(-194, 80), straight: true),
        const Offset(-200, 0),
      );
    });

    test('can be turned off', () {
      editor.toggleView(ViewFlag.alignment);
      expect(
        editor.snapping.moveBy(const Offset(-194.4, 80)),
        const Offset(-194, 80),
      );
    });

    test('at guides, without a mark of its own', () {
      editor.cancelInteraction();
      pull(const Offset(500, 0), vertical: true);
      editor
        ..select([moving.id])
        ..beginInteraction();
      expect(
        editor.snapping.moveBy(const Offset(144, 200)),
        const Offset(150, 200),
      );
      expect(editor.snapping.marks.isEmpty, isTrue);
      editor
        ..snapping.reset()
        ..toggleView(ViewFlag.snapToRulerGuides);
      expect(
        editor.snapping.moveBy(const Offset(144, 200)),
        const Offset(144, 200),
      );
    });

    test('at equal distances', () {
      editor.cancelInteraction();
      // Two elements at a distance of 30, the third one snaps at 30.
      draw(EditorTool.rect, const Rect.fromLTWH(180, 90, 40, 80));
      editor
        ..select([moving.id])
        ..beginInteraction();
      final delta = editor.snapping.moveBy(const Offset(-43, -190));
      expect(moving.selrect.left + delta.dx, 250);
      final gaps = editor.snapping.marks.gaps;
      expect(gaps, hasLength(2));
      expect(gaps.every((gap) => gap.horizontal), isTrue);
      expect({for (final gap in gaps) gap.to.left - gap.from.right}, {30.0});
    });

    test('exactly in between', () {
      editor.cancelInteraction();
      draw(EditorTool.rect, const Rect.fromLTWH(400, 90, 40, 80));
      editor
        ..select([moving.id])
        ..beginInteraction();
      final delta = editor.snapping.moveBy(const Offset(-61, -190));
      // From 150 to 400 it is 250, the element is 50 wide.
      expect(moving.selrect.left + delta.dx, 250);
      expect(editor.snapping.marks.gaps, hasLength(2));
    });

    test('the handle snaps on its axis', () {
      expect(
        editor.snapping.handleBy(ResizeHandle.left, const Offset(-145, -157)),
        const Offset(-150, -157),
      );
      expect(
        editor.snapping.handleBy(
          ResizeHandle.topLeft,
          const Offset(-145, -157),
        ),
        const Offset(-150, -160),
      );
    });

    test('when drawing', () {
      editor
        ..cancelInteraction()
        ..tool = EditorTool.rect
        ..beginDrawing(const Offset(10, 10))
        ..drawTo(const Offset(95, 143), snap: true);
      final drawn = editor.page!.objects.values.last;
      expect(drawn.selrect, const Rect.fromLTRB(10, 10, 100, 140));
      expect(editor.snapping.marks.lines, isNotEmpty);
      editor.finishDrawing(dragged: true);
      expect(editor.snapping.marks.isEmpty, isTrue);
    });

    test('what moves itself does not count', () {
      editor
        ..cancelInteraction()
        ..select([fixed.id, moving.id])
        ..groupSelection()
        ..beginInteraction();
      expect(editor.snapping.moveBy(const Offset(4, 3)), const Offset(4, 3));
    });
  });

  testWidgets('drag from the ruler, move, enter, delete', (
    tester,
  ) async {
    tester.view
      ..physicalSize = const Size(1400, 900)
      ..devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    final board = draw(EditorTool.board, const Rect.fromLTWH(0, 0, 400, 300));
    editor.select(const []);
    await tester.pumpWidget(EditorApp(controller: editor));
    await tester.pumpAndSettle();
    final origin = tester.getTopLeft(find.byType(EditorViewport));
    Offset at(Offset world) => origin + editor.camera.value.toScreen(world);

    var gesture = await tester.startGesture(
      origin + const Offset(10, 300),
      kind: PointerDeviceKind.mouse,
    );
    await gesture.moveTo(at(const Offset(50, 100)));
    await tester.pump();
    expect(editor.guides.draft, isNotNull);
    await gesture.moveTo(at(const Offset(100, 100)));
    await gesture.up();
    await tester.pump();
    expect(guides().single.position, closeTo(100, 1));
    expect(guides().single.isVertical, isTrue);
    expect(guides().single.board?.id, board.id);

    gesture = await tester.startGesture(
      at(Offset(guides().single.position, 200)),
      kind: PointerDeviceKind.mouse,
    );
    await gesture.moveTo(at(const Offset(150, 200)));
    await gesture.moveTo(at(const Offset(200, 200)));
    await gesture.up();
    await tester.pump(const Duration(seconds: 1));
    expect(guides().single.position, closeTo(200, 1));
    // The board below it stayed in place and is not selected.
    expect(shape(board.id).selrect.left, 0);
    expect(editor.selection, isEmpty);

    // A double click opens the field on the tag.
    final line = at(Offset(guides().single.position, 200));
    await tester.tapAt(line, kind: PointerDeviceKind.mouse);
    await tester.pump(const Duration(milliseconds: 60));
    await tester.tapAt(line, kind: PointerDeviceKind.mouse);
    await tester.pump();
    await tester.pump();
    expect(editor.guides.editing, isNotNull);
    tester.testTextInput.enterText('2*60');
    await tester.testTextInput.receiveAction(TextInputAction.done);
    await tester.pump();
    expect(guides().single.position, 120);
    expect(editor.guides.editing, isNull);

    // A right click shows the menu of the line.
    await tester.tapAt(
      at(const Offset(120, 200)),
      buttons: kSecondaryButton,
      kind: PointerDeviceKind.mouse,
    );
    await tester.pump();
    expect(find.byType(CanvasMenu), findsOneWidget);
    await tester.tap(find.text('Remove guide'));
    await tester.pump();
    expect(guides(), isEmpty);

    // With the mouse above it, the Delete key deletes the line, not the board.
    editor.undo();
    editor.select([board.id]);
    await tester.pump();
    final mouse = TestPointer(77, PointerDeviceKind.mouse, 77);
    await tester.sendEventToBinding(
      mouse.addPointer(location: origin + const Offset(200, 400)),
    );
    await tester.sendEventToBinding(mouse.hover(at(const Offset(120, 200))));
    await tester.pump();
    expect(editor.guides.hovered.value, isNotNull);
    await tester.sendKeyEvent(LogicalKeyboardKey.delete);
    await tester.pump();
    expect(guides(), isEmpty);
    expect(editor.page![board.id], isNotNull);
  });

  testWidgets('section “Guides” on the board', (tester) async {
    tester.view
      ..physicalSize = const Size(1400, 1600)
      ..devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    final board = draw(EditorTool.board, const Rect.fromLTWH(0, 0, 400, 300));
    await tester.pumpWidget(EditorApp(controller: editor));
    await tester.pumpAndSettle();
    List<BoardGrid> grids() => BoardGrid.of(shape(board.id));
    await tester.tap(find.bySemanticsLabel('Add guide'));
    await tester.pump();
    expect(grids().single.type, BoardGridType.square);
    expect(grids().single.size, 16);
    await tester.tap(find.text('Square'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Columns').last);
    await tester.pumpAndSettle();
    expect(grids().single.type, BoardGridType.column);
    expect(grids().single.areasIn(shape(board.id).selrect), hasLength(12));
    await tester.tap(find.bySemanticsLabel('More settings'));
    await tester.pump();
    expect(find.text('Stretch'), findsOneWidget);
    await tester.tap(find.bySemanticsLabel('Toggle guide'));
    await tester.pump();
    expect(grids().single.isVisible, isFalse);
    await tester.tap(find.bySemanticsLabel('Remove guide'));
    await tester.pump();
    expect(grids(), isEmpty);
  });
}
