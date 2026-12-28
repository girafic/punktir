import 'dart:ui';

import 'package:flutter_test/flutter_test.dart';
import 'package:punktir/editor/editor_controller.dart';
import 'package:punktir/editor/layout_attrs.dart';
import 'package:punktir/editor/resize.dart';
import 'package:punktir/editor/shape_factory.dart';
import 'package:punktir/format/document_edit.dart';
import 'package:punktir/model/shape.dart';
import 'package:punktir/render/camera.dart';

/// Snapping to whole units when dragging and drawing.
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late EditorController editor;

  setUp(() {
    editor = EditorController()
      ..open(blankDocument('Test', newId))
      ..toggleView(ViewFlag.alignment);
  });
  tearDown(() => editor.dispose());

  Shape at(String id) => editor.page![id]!;
  Rect rectOf(String id) => at(id).selrect;

  Matcher near(Rect rect) => isA<Rect>()
      .having((r) => r.left, 'left', closeTo(rect.left, 1e-6))
      .having((r) => r.top, 'top', closeTo(rect.top, 1e-6))
      .having((r) => r.width, 'Width', closeTo(rect.width, 1e-6))
      .having((r) => r.height, 'Height', closeTo(rect.height, 1e-6));

  void withoutPixels(VoidCallback action) {
    editor.toggleView(ViewFlag.snapToPixels);
    action();
    editor.toggleView(ViewFlag.snapToPixels);
  }

  /// Element at a fractional position, snapping is briefly off for that.
  String draw(Rect rect, {EditorTool tool = EditorTool.rect}) {
    withoutPixels(() {
      editor
        ..select(const [])
        ..tool = tool
        ..beginDrawing(rect.topLeft)
        ..drawTo(rect.bottomRight)
        ..finishDrawing(dragged: true);
    });
    return editor.selectedShapes.single.id;
  }

  void drag(ResizeHandle handle, Offset by, {bool ratio = false}) => editor
    ..beginInteraction()
    ..dragHandleBy(handle, by, keepRatio: ratio)
    ..commitInteraction('Scale');

  void move(Offset by) => editor
    ..beginInteraction()
    ..dragSelectionBy(editor.snapping.moveBy(by))
    ..commitInteraction('Move');

  const odd = Rect.fromLTWH(10.4, 20.6, 50.3, 30.2);

  test('drawing only rounds with snapping', () {
    expect(rectOf(draw(odd)), near(odd));
    editor
      ..select(const [])
      ..tool = EditorTool.rect
      ..beginDrawing(odd.topLeft)
      ..drawTo(odd.bottomRight)
      ..finishDrawing(dragged: true);
    expect(
      editor.selectedShapes.single.selrect,
      const Rect.fromLTRB(10, 21, 61, 51),
    );
  });

  test('moving brings every element to whole units', () {
    final a = draw(odd);
    final b = draw(const Rect.fromLTWH(200.3, 100.7, 20.5, 20.5));
    editor.select([a, b]);
    move(const Offset(5.2, 3.1));
    // The size stays as it is.
    expect(rectOf(a), near(const Rect.fromLTWH(16, 24, 50.3, 30.2)));
    expect(rectOf(b), near(const Rect.fromLTWH(206, 104, 20.5, 20.5)));
    editor.undo();
    withoutPixels(() => move(const Offset(5.2, 3.1)));
    expect(rectOf(a), near(odd.translate(5.2, 3.1)));
  });

  test('arrow keys and number fields do not round', () {
    final id = draw(odd);
    editor.nudgeSelection(const Offset(1, 0));
    expect(rectOf(id), near(odd.translate(1, 0)));
  });

  test('resizing rounds size and position', () {
    final id = draw(odd);
    drag(ResizeHandle.right, const Offset(7.1, 0));
    expect(rectOf(id), near(const Rect.fromLTWH(10, 21, 57, 30)));
    editor.undo();
    drag(ResizeHandle.topLeft, const Offset(-3.3, -2.2));
    expect(rectOf(id), near(const Rect.fromLTWH(7, 18, 54, 32)));
    editor.undo();
    drag(ResizeHandle.right, const Offset(-500, 0));
    expect(rectOf(id).width, 1);
    editor.undo();
    withoutPixels(() => drag(ResizeHandle.right, const Offset(7.1, 0)));
    expect(rectOf(id), near(const Rect.fromLTWH(10.4, 20.6, 57.4, 30.2)));
  });

  test('when rotated, the frame around it lies on whole units', () {
    final id = draw(odd);
    editor.rotateEach(30);
    drag(ResizeHandle.bottomRight, const Offset(12.3, 9.7));
    final shape = at(id);
    for (final value in [
      shape.selrect.width,
      shape.selrect.height,
      shape.bounds.left,
      shape.bounds.top,
    ]) {
      expect(value, closeTo(value.roundToDouble(), 1e-6));
    }
    expect(shape.rotation, closeTo(30, 1e-6));
  });

  test('several at once land on whole units one by one', () {
    final a = draw(const Rect.fromLTWH(0, 0, 33, 33));
    final b = draw(const Rect.fromLTWH(50, 50, 33, 33));
    editor.select([a, b]);
    drag(ResizeHandle.bottomRight, const Offset(17, 11));
    for (final rect in [rectOf(a), rectOf(b)]) {
      for (final value in [rect.left, rect.top, rect.width, rect.height]) {
        expect(value, closeTo(value.roundToDouble(), 1e-6));
      }
    }
    expect(rectOf(b).right, closeTo(100, 1e-6));
    expect(rectOf(b).bottom, closeTo(94, 1e-6));
  });

  test('the axis that nobody drags keeps fitting the content', () {
    final board = draw(
      const Rect.fromLTWH(0, 0, 200, 100),
      tool: EditorTool.board,
    );
    draw(const Rect.fromLTWH(10, 10, 40, 30.4));
    editor
      ..select([board])
      ..toggleLayout();
    editor.apply('Fit', {
      board: patchLayout(at(board), {'layoutItemVSizing': 'auto'}),
    });
    final height = rectOf(board).height;
    expect(height, isNot(closeTo(height.roundToDouble(), 0.1)));
    drag(ResizeHandle.right, const Offset(20, 0));
    expect(at(board).json['layoutItemVSizing'], 'auto');
    expect(rectOf(board).height, closeTo(height, 1e-6));
  });

  test('guides and path points follow the switch', () {
    void pull() => editor.guides
      ..create(const Offset(40.3, 0), vertical: true)
      ..dragTo(const Offset(41.3, 0));
    pull();
    expect(editor.guides.draft!.position, 41);
    editor.guides.cancel();
    withoutPixels(() {
      pull();
      expect(editor.guides.draft!.position, closeTo(41.3, 1e-9));
      editor.guides.cancel();
      expect(editor.snapped(const Offset(1.3, 1.7)), const Offset(1.3, 1.7));
    });
    expect(editor.snapped(const Offset(1.3, 1.7)), const Offset(1, 2));
    editor.camera.value = const Camera(zoom: 10);
    expect(editor.snapped(const Offset(1.3, 1.7)), const Offset(1.5, 1.5));
  });

  test('color and opacity of the grid are in the page', () {
    expect(editor.page!.meta.containsKey('pixelGridColor'), isFalse);
    editor.setPixelGrid('#ff0000', 0.4);
    expect(editor.page!.meta['pixelGridColor'], '#ff0000');
    expect(editor.page!.meta['pixelGridOpacity'], 0.4);
    editor.undo();
    expect(editor.page!.meta.containsKey('pixelGridColor'), isFalse);
  });
}
