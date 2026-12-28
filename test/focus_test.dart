import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:punktir/editor/editor_controller.dart';
import 'package:punktir/editor/shape_factory.dart';
import 'package:punktir/format/penpot_package.dart';
import 'package:punktir/model/shape.dart';
import 'package:punktir/render/camera.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  final bytes = File('assets/demo.penpot').readAsBytesSync();

  late EditorController editor;
  setUp(() => editor = EditorController()..open(PenpotPackage.decode(bytes)));
  tearDown(() => editor.dispose());

  Shape named(String name) =>
      editor.page!.objects.values.firstWhere((s) => s.name == name);
  List<String> shown() => editor.shownPage!.root.children;

  void focus(Iterable<Shape> shapes) {
    editor.select([for (final shape in shapes) shape.id]);
    editor.focus.toggle();
  }

  test('only shows the selection with its content', () {
    final board = named('Strokes');
    final shape = named('Corner radii');
    expect(identical(editor.shownPage, editor.page), isTrue);
    editor.focus.toggle();
    expect(editor.focus.isActive, isFalse, reason: 'nothing selected');

    focus([shape, board, editor.page![board.children.first]!]);
    // In the order of the page, and what is in the board does not count extra.
    expect(shown(), hasLength(2));
    expect(shown().toSet(), {shape.id, board.id});
    expect(editor.selection, isEmpty);
    expect(editor.shownPage!.objects.keys, containsAll(board.children));
    expect(editor.shownPage!.objects.keys, isNot(contains(shape.parentId)));
    // They are the same shapes, nothing has changed on the page.
    expect(identical(editor.shownPage![shape.id], shape), isTrue);
    expect(editor.canUndo, isFalse);

    editor.focus.toggle();
    expect(identical(editor.shownPage, editor.page), isTrue);
    expect(editor.selection, contains(shape.id));
  });

  test('only what is visible can be selected', () {
    final shape = named('Corner radii');
    focus([shape]);
    editor.select([named('Star').id, shape.id]);
    expect(editor.selection, {shape.id});
    editor.leaveSelection();
    expect(editor.selection, {shape.id});
    editor.selectSibling();
    expect(editor.selection, {shape.id});
    editor
      ..select(const [])
      ..selectAll();
    expect(editor.selection, {shape.id});
  });

  test('changes arrive, in the drawing too', () {
    final shape = named('Corner radii');
    focus([shape]);
    final before = editor.shownPage!.revisionOf(shape.id);
    editor.select([shape.id]);
    editor.moveSelectionBy(const Offset(5, 0));
    expect(
      editor.shownPage![shape.id]!.bounds,
      shape.bounds.shift(const Offset(5, 0)),
    );
    expect(editor.shownPage!.revisionOf(shape.id), isNot(before));
    expect(editor.page![shape.id]!.parentId, shape.parentId);
  });

  test('new things belong to it and find their board on the whole page', () {
    final shape = named('Corner radii');
    focus([shape]);
    editor
      ..tool = EditorTool.rect
      ..beginDrawing(shape.bounds.bottomRight + const Offset(2, 2))
      ..drawTo(shape.bounds.bottomRight + const Offset(22, 22))
      ..finishDrawing(dragged: true);
    final drawn = editor.selectedShapes.single;
    expect(drawn.parentId, shape.parentId);
    expect(shown().toSet(), {shape.id, drawn.id});
  });

  test('a group takes over the focus, with it the focus ends', () {
    final shape = named('Corner radii');
    final other = named('Star');
    focus([shape, other]);
    editor
      ..select([shape.id, other.id])
      ..groupSelection();
    final group = editor.selectedShapes.single;
    expect(shown(), [group.id]);
    editor.ungroupSelection();
    expect(editor.focus.isActive, isFalse);
  });

  test('ends when nothing is left, and restores the view', () {
    final shape = named('Corner radii');
    const camera = Camera(zoom: 0.7, pan: Offset(12, 34));
    editor.camera.value = camera;
    final other = named('Star');
    editor.select([shape.id]);
    editor.focus.toggle(
      zoom: () => editor.camera.value = const Camera(zoom: 3),
    );
    expect(editor.camera.value.zoom, 3);
    editor
      ..select([shape.id])
      ..deleteSelection();
    expect(editor.focus.isActive, isFalse);
    expect(editor.camera.value, camera);
    expect(editor.selection, isEmpty);
    expect(editor.page![other.id], isNotNull);
  });

  test('only applies to the one page', () {
    focus([named('Corner radii')]);
    editor.selectPage(1);
    expect(editor.focus.isActive, isFalse);
    expect(identical(editor.shownPage, editor.page), isTrue);
  });
}
