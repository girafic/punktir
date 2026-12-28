import 'dart:io';
import 'dart:ui';

import 'package:flutter_test/flutter_test.dart';
import 'package:punktir/editor/arrange.dart';
import 'package:punktir/editor/editor_controller.dart';
import 'package:punktir/editor/shape_factory.dart';
import 'package:punktir/format/json_utils.dart';
import 'package:punktir/format/penpot_package.dart';
import 'package:punktir/model/document.dart';
import 'package:punktir/model/shape.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late EditorController editor;

  PenpotPage page() => editor.page!;
  Rect box(String id) => page()[id]!.bounds;

  void expectAt(Offset actual, Offset expected) => expect(
    (actual - expected).distance,
    lessThan(0.001),
    reason: '$actual instead of $expected',
  );

  /// Board `board` at (100, 100), 400 × 300, with a, b and c in it.
  setUp(() {
    final demo = PenpotPackage.decode(
      File('assets/demo.penpot').readAsBytesSync(),
    );
    final root = demo.pages.first.root;
    Shape make(
      String id,
      EditorTool tool,
      Rect rect,
      Shape parent, [
      List<String>? children,
    ]) => createShape(
      id: id,
      tool: tool,
      rect: rect,
      parent: parent,
    ).patched({'name': id, 'shapes': ?children});
    final brett = make(
      'board',
      EditorTool.board,
      const Rect.fromLTWH(100, 100, 400, 300),
      root,
      ['a', 'b', 'c'],
    );
    final page = PenpotPage(
      fileId: demo.pages.first.fileId,
      meta: demo.pages.first.meta,
      objects: {
        kRootId: root.patched({
          'shapes': ['board'],
        }),
        'board': brett,
        'a': make(
          'a',
          EditorTool.rect,
          const Rect.fromLTWH(120, 130, 40, 40),
          brett,
        ),
        'b': make(
          'b',
          EditorTool.rect,
          const Rect.fromLTWH(170, 200, 100, 20),
          brett,
        ),
        'c': make(
          'c',
          EditorTool.rect,
          const Rect.fromLTWH(400, 260, 60, 80),
          brett,
        ),
      },
    );
    editor = EditorController()
      ..open(
        PenpotDocument(
          name: 'Test',
          pages: [page],
          entries: demo.entries,
          mediaToObject: demo.mediaToObject,
        ),
      );
  });

  tearDown(() => editor.dispose());

  test('several align to their common bounds', () {
    editor
      ..select(['a', 'b', 'c'])
      ..alignSelection(AlignEdge.right);
    expect([box('a').right, box('b').right, box('c').right], [460, 460, 460]);
    expect(box('a').top, 130);
    editor.alignSelection(AlignEdge.middle);
    // Frame from 130 to 340.
    expect(
      [box('a').center.dy, box('b').center.dy, box('c').center.dy],
      [235, 235, 235],
    );
    editor.undo();
    expect(box('a').top, 130);
  });

  test('a single one aligns in its parent, rotated too', () {
    editor
      ..select(['a'])
      ..alignSelection(AlignEdge.bottom);
    expect(box('a').topLeft, const Offset(120, 360));
    editor.alignSelection(AlignEdge.center);
    expect(box('a').center.dx, 300);
    editor
      ..select(['board'])
      ..rotateEach(90)
      ..select(['a'])
      ..alignSelection(AlignEdge.left);
    // Left in the rotated board is up on the page. The center stays (300, 250).
    final local = page()['board']!.inverseMatrix.apply(
      page()['a']!.selrect.center,
    );
    expectAt(local, const Offset(120, 380));
    editor.select(['board']);
    expect(editor.canAlign, isFalse);
  });

  test('distributing evens out the gaps, the outer ones stay', () {
    editor
      ..select(['a', 'b'])
      ..distributeSelection(horizontal: true);
    expect(editor.canDistribute, isFalse);
    expect(box('b').left, 170);
    editor
      ..select(['c', 'a', 'b'])
      ..distributeSelection(horizontal: true);
    expect(box('a').left, 120);
    expect(box('b').left - box('a').right, closeTo(70, 0.001));
    expect(box('c').left - box('b').right, closeTo(70, 0.001));
    expect(box('c').left, 400);
  });

  test('in a layout everything stays in place', () {
    editor
      ..select(['board'])
      ..toggleLayout()
      ..select(['a', 'b'])
      ..alignSelection(AlignEdge.top);
    expect(editor.canAlign, isFalse);
  });

  test('flipping reverses an axis, twice gives the original', () {
    editor
      ..select(['a', 'b'])
      ..flipSelection(horizontal: true);
    // Frame from 120 to 270.
    expect(box('a').left, 230);
    expect(box('b').left, 120);
    final a = page()['a']!;
    expect(a.json['flipX'], isTrue);
    expect(a.transform.a, -1);
    expectAt(a.points.first, const Offset(270, 130));
    editor.flipSelection(horizontal: true);
    expect(box('a'), const Rect.fromLTWH(120, 130, 40, 40));
    expect(page()['a']!.json['flipX'], isFalse);
    expect(page()['a']!.transform.isIdentity, isTrue);
  });

  test('a rotated shape turns the other way when flipped', () {
    editor
      ..select(['b'])
      ..rotateEach(30)
      ..flipSelection(horizontal: true);
    expect(page()['b']!.rotation, closeTo(330, 0.001));
    expect(page()['b']!.json['flipX'], isTrue);
    editor
      ..flipSelection(horizontal: true)
      ..rotateEach(60)
      ..flipSelection(horizontal: true);
    // Standing steeply, the other edge rather points back.
    expect(page()['b']!.json['flipY'], isTrue);
    expect(page()['b']!.rotation, closeTo(300, 0.001));
  });

  test('a flipped board keeps size and position of its children', () {
    editor
      ..select(['board'])
      ..flipSelection(horizontal: true);
    expect(box('board'), const Rect.fromLTWH(100, 100, 400, 300));
    expect(box('a').right, 480);
    // Resizing further works afterwards too.
    editor.resizeEach('Width', (s) => Size(200, s.selrect.height));
    expect(box('board').width, 200);
    expect(page()['a']!.selrect.width, closeTo(40, 0.001));
  });

  test('fitting a board to its content leaves the children in place', () {
    final before = {for (final id in page()['board']!.children) id: box(id)};
    final content = before.values.reduce((a, b) => a.expandToInclude(b));
    editor
      ..select(['board'])
      ..fitBoards((_, child) => child.bounds);
    expect(box('board'), content);
    for (final MapEntry(:key, :value) in before.entries) {
      expect(box(key), value);
    }

    // When rotated, the axes of the board count, twice changes nothing more.
    editor
      ..rotateEach(30)
      ..resizeEach('Size', (s) => s.selrect.size + const Offset(50, 80))
      ..fitBoards((_, child) => child.bounds);
    final fitted = page()['board']!;
    expect(fitted.rotation, closeTo(30, 0.001));
    editor.fitBoards((_, child) => child.bounds);
    expect(
      (page()['board']!.selrect.width - fitted.selrect.width).abs(),
      lessThan(0.01),
    );
  });

  test('a board with a layout keeps its setting when fitted', () {
    editor
      ..select(['board'])
      ..toggleLayout()
      ..resizeEach('Size', (s) => const Size(700, 600))
      ..fitBoards((_, child) => child.bounds);
    final board = page()['board']!;
    expect(board.selrect.width, lessThan(700));
    expect(board.selrect.height, lessThan(600));
    expect(board.json['layoutItemHSizing'], isNot('auto'));
  });

  test('hidden in view mode: links to it are removed', () {
    editor.apply('Link', {
      'a': page()['a']!.patched({
        'interactions': [
          {'actionType': 'navigate', 'destination': 'board'},
          {'actionType': 'navigate', 'destination': 'elsewhere'},
        ],
      }),
    });
    editor
      ..select(['board'])
      ..showBoardsInViewer(false);
    expect(page()['board']!.json['hideInViewer'], isTrue);
    expect(page()['a']!.json['interactions'], hasLength(1));
    editor.showBoardsInViewer(true);
    expect(page()['board']!.json['hideInViewer'], isFalse);
  });
}
