import 'dart:io';

import 'package:flutter/painting.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:punktir/editor/editor_controller.dart';
import 'package:punktir/editor/layout_edit.dart';
import 'package:punktir/editor/resize.dart';
import 'package:punktir/editor/scale_content.dart';
import 'package:punktir/editor/shape_factory.dart';
import 'package:punktir/format/json_utils.dart';
import 'package:punktir/format/penpot_package.dart';
import 'package:punktir/model/shape.dart';
import 'package:punktir/ui/measures.dart';

import 'fonts.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  setUpAll(loadFonts);

  late EditorController editor;

  setUp(() {
    editor = EditorController()
      ..open(
        PenpotPackage.decode(File('assets/demo.penpot').readAsBytesSync()),
      );
  });
  tearDown(() => editor.dispose());

  Shape shape(String id) => editor.page![id]!;
  String draw(EditorTool tool, Rect rect) {
    editor
      ..tool = tool
      ..beginDrawing(rect.topLeft)
      ..drawTo(rect.bottomRight, snap: false)
      ..finishDrawing(dragged: true);
    return editor.selectedShapes.single.id;
  }

  Matcher near(Rect rect) => predicate<Rect>(
    (r) =>
        (r.left - rect.left).abs() < 0.01 &&
        (r.top - rect.top).abs() < 0.01 &&
        (r.width - rect.width).abs() < 0.01 &&
        (r.height - rect.height).abs() < 0.01,
    'about $rect',
  );

  group('scaledContent', () {
    test('corners, strokes and effects grow along, colors do not', () {
      final before = Shape(const {
        'id': 'a',
        'type': 'rect',
        'r1': 4,
        'r2': 0,
        'strokes': [
          {'strokeWidth': 2, 'strokeColor': '#112233', 'strokeOpacity': 1},
        ],
        'shadow': [
          {
            'offsetX': 1,
            'offsetY': -2,
            'spread': 3,
            'blur': 4,
            'hidden': false,
          },
        ],
        'blur': {'type': 'layer-blur', 'value': 5},
        'opacity': 0.5,
        'layoutItemMaxW': 100,
        'layoutItemMargin': {'m1': 1, 'm2': 2, 'm3': 3, 'm4': 4},
      });
      final after = scaledContent(before, 2).json;
      expect(after['r1'], 8);
      expect(after['r2'], 0);
      expect(after['strokes'], [
        {'strokeWidth': 4, 'strokeColor': '#112233', 'strokeOpacity': 1},
      ]);
      expect(after['shadow'], [
        {'offsetX': 2, 'offsetY': -4, 'spread': 6, 'blur': 8, 'hidden': false},
      ]);
      expect(after['blur'], {'type': 'layer-blur', 'value': 10});
      expect(after['opacity'], 0.5);
      expect(after['layoutItemMaxW'], 200);
      expect(after['layoutItemMargin'], {'m1': 2, 'm2': 4, 'm3': 6, 'm4': 8});
      expect(after.containsKey('r3'), isFalse);
      expect(identical(scaledContent(before, 1), before), isTrue);
    });

    test('font, flex gaps and fixed columns', () {
      final text = Shape(const {
        'id': 't',
        'type': 'text',
        'content': {
          'type': 'root',
          'children': [
            {
              'type': 'paragraph-set',
              'children': [
                {
                  'type': 'paragraph',
                  'fontSize': '20',
                  'children': [
                    {'text': 'Hello', 'fontSize': '20', 'letterSpacing': '1'},
                    {'text': ' du'},
                  ],
                },
              ],
            },
          ],
        },
      });
      final paragraph = asJsonList(
        asJsonList(
          asJson(scaledContent(text, 1.5).json['content'])!['children'],
        ).single['children'],
      ).single;
      expect(paragraph['fontSize'], '30');
      final leaves = asJsonList(paragraph['children']);
      expect(leaves.first['fontSize'], '30');
      expect(leaves.first['letterSpacing'], '1.5');
      // If not given, Penpot's default size 14 applies.
      expect(leaves.last['fontSize'], '21');

      final flex = Shape(const {
        'id': 'f',
        'type': 'frame',
        'layout': 'flex',
        'layoutGap': {'rowGap': 10, 'columnGap': 20},
        'layoutPadding': {'p1': 1, 'p2': 2, 'p3': 3, 'p4': 4},
      });
      final scaled = scaledContent(flex, 2).json;
      expect(scaled['layoutGap'], {'rowGap': 20, 'columnGap': 40});
      expect(scaled['layoutPadding'], {'p1': 2, 'p2': 4, 'p3': 6, 'p4': 8});

      final grid = Shape(const {
        'id': 'g',
        'type': 'frame',
        'layout': 'grid',
        'layoutGridColumns': [
          {'type': 'fixed', 'value': 50},
          {'type': 'flex', 'value': 1},
        ],
        'layoutGridRows': [
          {'type': 'percent', 'value': 20},
        ],
      });
      final tracks = scaledContent(grid, 2).json;
      expect(tracks['layoutGridColumns'], [
        {'type': 'fixed', 'value': 100},
        {'type': 'flex', 'value': 1},
      ]);
      expect(tracks['layoutGridRows'], [
        {'type': 'percent', 'value': 20},
      ]);
    });
  });

  group('Proportional scaling', () {
    test('a handle enlarges everything in the same ratio', () {
      final id = draw(
        EditorTool.rect,
        const Rect.fromLTWH(-400, -300, 100, 50),
      );
      editor
        ..updateSelected('Stroke', (s) {
          return s.patched({
            'r1': 10,
            'strokes': [
              {
                'strokeWidth': 2,
                'strokeColor': '#000000',
                'strokeOpacity': 1,
                'strokeStyle': 'solid',
                'strokeAlignment': 'inner',
              },
            ],
          });
        })
        ..scalesContent = true
        ..beginInteraction()
        ..dragHandleBy(ResizeHandle.right, const Offset(100, 0))
        ..commitInteraction('Scale');
      // The ratio stays on an edge too.
      expect(shape(id).selrect.size, const Size(200, 100));
      expect(shape(id).json['r1'], 20);
      expect(shape(id).rawStrokes.single['strokeWidth'], 4);
      editor.undo();
      expect(shape(id).selrect.size, const Size(100, 50));
      expect(shape(id).rawStrokes.single['strokeWidth'], 2);

      // Without the mode only the frame grows.
      editor
        ..scalesContent = false
        ..beginInteraction()
        ..dragHandleBy(ResizeHandle.right, const Offset(100, 0))
        ..commitInteraction('Scale');
      expect(shape(id).selrect.size, const Size(200, 50));
      expect(shape(id).rawStrokes.single['strokeWidth'], 2);
    });

    test('the content of a board follows, whatever its constraints say', () {
      final board = draw(
        EditorTool.board,
        const Rect.fromLTWH(-600, -400, 200, 100),
      );
      final child = draw(
        EditorTool.rect,
        const Rect.fromLTWH(-590, -390, 40, 20),
      );
      expect(shape(child).parentId, board);
      editor
        ..select([board])
        ..scaleSelection(2, Alignment.topLeft);
      expect(
        shape(board).selrect,
        near(const Rect.fromLTWH(-600, -400, 400, 200)),
      );
      expect(
        shape(child).selrect,
        near(const Rect.fromLTWH(-580, -380, 80, 40)),
      );
      editor.scaleSelection(0.5, Alignment.bottomRight);
      expect(
        shape(board).selrect,
        near(const Rect.fromLTWH(-400, -300, 200, 100)),
      );
    });

    test('in a flex layout, children and gaps grow', () {
      final board = draw(
        EditorTool.board,
        const Rect.fromLTWH(-600, -400, 200, 100),
      );
      final a = draw(EditorTool.rect, const Rect.fromLTWH(-590, -390, 40, 20));
      final b = draw(EditorTool.rect, const Rect.fromLTWH(-540, -390, 40, 20));
      editor
        ..select([board])
        ..toggleLayout(LayoutKind.flex)
        ..setLayoutAttrs(
          'Spacing',
          (_) => {
            'layoutGap': {'rowGap': 5, 'columnGap': 5},
          },
        );
      double gap() {
        final boxes = [shape(a).bounds, shape(b).bounds]
          ..sort((x, y) => x.left.compareTo(y.left));
        return boxes.last.left - boxes.first.right;
      }

      expect(gap(), closeTo(5, 0.01));
      editor.scaleSelection(2, Alignment.topLeft);
      expect(shape(a).selrect.size, const Size(80, 40));
      expect(gap(), closeTo(10, 0.01));
    });

    test('the anchor point stays in place, with several too', () {
      final a = draw(EditorTool.rect, const Rect.fromLTWH(-400, -300, 40, 40));
      final b = draw(EditorTool.rect, const Rect.fromLTWH(-340, -300, 40, 40));
      editor
        ..select([a, b])
        ..scaleSelection(2, Alignment.center);
      expect(
        shape(a).bounds.expandToInclude(shape(b).bounds),
        near(const Rect.fromLTWH(-450, -320, 200, 80)),
      );
      expect(shape(b).bounds, near(const Rect.fromLTWH(-330, -320, 80, 80)));
      // Nothing that is zero or negative.
      final before = editor.page;
      editor
        ..scaleSelection(0, Alignment.center)
        ..scaleSelection(-1, Alignment.center)
        ..scaleSelection(1, Alignment.center);
      expect(identical(editor.page, before), isTrue);
    });

    test('a drawing tool ends the mode', () {
      editor
        ..scalesContent = true
        ..tool = EditorTool.rect;
      expect(editor.scalesContent, isFalse);
      editor.scalesContent = true;
      expect(editor.tool, EditorTool.select);
    });
  });

  test('one thumbnail per file', () {
    final boards = [
      for (final s in editor.page!.objects.values)
        if (s.type == ShapeType.frame && s.id != kRootId) s.id,
    ];
    List<String> marked() => [
      for (final page in editor.document!.pages)
        for (final s in page.objects.values)
          if (s.json['useForThumbnail'] == true) s.id,
    ];
    editor
      ..select([boards[0]])
      ..toggleThumbnail();
    expect(marked(), [boards[0]]);
    expect(editor.isThumbnail, isTrue);
    editor
      ..select([boards[1]])
      ..toggleThumbnail();
    expect(marked(), [boards[1]]);
    editor.toggleThumbnail();
    expect(marked(), isEmpty);
    expect(shape(boards[1]).json.containsKey('useForThumbnail'), isFalse);
    editor.undo();
    expect(marked(), [boards[1]]);
  });

  test('clearing the history keeps that there is something to save', () {
    draw(EditorTool.rect, const Rect.fromLTWH(-400, -300, 40, 40));
    expect(editor.isDirty, isTrue);
    editor.clearHistory();
    expect(editor.canUndo, isFalse);
    expect(editor.history, isEmpty);
    expect(editor.isDirty, isTrue);
  });

  group('distanceLines', () {
    test('next to each other there is one distance', () {
      expect(distanceLines(0, 10, 30, 50), [(10, 30)]);
      expect(distanceLines(30, 50, 0, 10), [(30, 10)]);
    });

    test('inside there are two', () {
      expect(distanceLines(0, 100, 20, 60), [(0, 20), (100, 60)]);
      expect(distanceLines(20, 60, 0, 100), [(20, 0), (60, 100)]);
    });

    test('when overlapping, the unequal edges count', () {
      expect(distanceLines(0, 50, 20, 80), [(50, 80)]);
      expect(distanceLines(20, 80, 0, 50), [(20, 0)]);
    });
  });
}
