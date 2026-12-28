import 'dart:convert';
import 'dart:io';
import 'dart:ui';

import 'package:flutter_test/flutter_test.dart';
import 'package:punktir/editor/editor_controller.dart';
import 'package:punktir/editor/flex_layout.dart';
import 'package:punktir/editor/reflow.dart';
import 'package:punktir/editor/resize.dart';
import 'package:punktir/editor/shape_factory.dart';
import 'package:punktir/format/json_utils.dart';
import 'package:punktir/format/penpot_package.dart';
import 'package:punktir/model/document.dart';
import 'package:punktir/model/shape.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  /// The cases come from a literal port of `flex_layout/*.cljc`.
  test('arrangeFlex calculates like Penpot', () {
    final cases =
        jsonDecode(File('test/flex_fixture.json').readAsStringSync()) as List;
    Size size(Object? value) {
      final list = value! as List;
      return Size((list[0] as num).toDouble(), (list[1] as num).toDouble());
    }

    expect(cases, hasLength(120));
    for (final (index, item) in cases.indexed) {
      final c = asJson(item)!;
      final items = asJsonList(c['items']);
      final spec = FlexSpec(Shape({'type': 'frame', ...asJson(c['board'])!}));
      final result = arrangeFlex(spec, size(c['size']), [
        for (final (i, child) in items.indexed)
          FlexItem(Shape({...child, 'id': '$i'}), size(child['size'])),
      ]);
      for (final (i, expected) in (c['expected'] as List).indexed) {
        final e = expected as List;
        final rect = result.rects['$i']!;
        final actual = [rect.left, rect.top, rect.width, rect.height];
        for (var k = 0; k < 4; k++) {
          expect(
            actual[k],
            closeTo(doubleOr(e[k], 0), 0.02),
            reason: 'case $index, child $i',
          );
        }
      }
      final hug = c['hug'] as List;
      if (hug[0] != null) {
        expect(
          result.hug.width,
          closeTo(doubleOr(hug[0], 0), 0.02),
          reason: 'case $index',
        );
      }
      if (hug[1] != null) {
        expect(
          result.hug.height,
          closeTo(doubleOr(hug[1], 0), 0.02),
          reason: 'case $index',
        );
      }
    }
  });

  test('simple padding still applies per side', () {
    FlexSpec spec(Json padding) => FlexSpec(
      Shape({
        'type': 'frame',
        'layout': 'flex',
        'layoutPaddingType': 'simple',
        'layoutPadding': padding,
      }),
    );
    // This is how it is in files created through Penpot's plugin interface.
    final uneven = spec({'p1': 40, 'p2': 16, 'p3': 0, 'p4': 12});
    expect(
      [uneven.top, uneven.right, uneven.bottom, uneven.left],
      [40, 16, 0, 12],
    );
    final short = spec({'p1': 4, 'p2': 8});
    expect([short.top, short.right, short.bottom, short.left], [4, 8, 4, 8]);
  });

  group('In the editor', () {
    late EditorController editor;

    PenpotPage page() => editor.page!;
    Rect box(String id) => page()[id]!.selrect;

    /// Board `stack` (400 × 100) with a, b and c, 50 × 40 each, drawn from left
    /// to right. Beside it a loose rectangle and an empty board.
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
      final stack = make(
        'stack',
        EditorTool.board,
        const Rect.fromLTWH(100, 100, 400, 100),
        root,
        ['a', 'b', 'c'],
      );
      Shape item(String id, double x) =>
          make(id, EditorTool.rect, Rect.fromLTWH(x, 120, 50, 40), stack);
      final page = PenpotPage(
        fileId: demo.pages.first.fileId,
        meta: demo.pages.first.meta,
        objects: {
          kRootId: root.patched({
            'shapes': ['stack', 'loose', 'empty'],
          }),
          'stack': stack,
          'a': item('a', 110),
          'b': item('b', 170),
          'c': item('c', 230),
          'loose': make(
            'loose',
            EditorTool.rect,
            const Rect.fromLTWH(700, 100, 30, 30),
            root,
          ),
          'empty': make(
            'empty',
            EditorTool.board,
            const Rect.fromLTWH(800, 100, 200, 200),
            root,
          ),
        },
      );
      editor = EditorController()
        ..open(
          PenpotDocument(
            name: 'Test',
            pages: [page],
            entries: {},
            mediaToObject: {},
          ),
        );
    });

    void addLayout([Json attrs = const {}]) {
      editor
        ..select(['stack'])
        ..toggleLayout();
      if (attrs.isNotEmpty) editor.setLayoutAttrs('Layout', (_) => attrs);
    }

    test('a new layout takes over the arrangement of the children', () {
      addLayout();
      final json = page()['stack']!.json;
      // The element drawn first is on the left, so at the bottom of the list.
      expect(json['layoutFlexDir'], 'row-reverse');
      expect(json['layoutGap'], {'rowGap': 0, 'columnGap': 10.0});
      expect(json['layoutPadding'], {
        'p1': 20.0,
        'p2': 10.0,
        'p3': 20.0,
        'p4': 10.0,
      });
      expect([box('a').left, box('b').left, box('c').left], [110, 170, 230]);
      editor.toggleLayout();
      expect(
        page()['stack']!.json.keys.where((k) => k.startsWith('layout')),
        isEmpty,
      );
      expect(box('b').left, 170);
    });

    test('neighbors follow, undo restores everything', () {
      addLayout();
      final before = page();
      editor
        ..select(['a'])
        ..resizeEach('Width', (_) => const Size(80, 40));
      expect([box('a').width, box('b').left, box('c').left], [80, 200, 260]);
      expect(page()['a']!.json['layoutItemHSizing'], 'fix');
      expect(page()['a']!.json['layoutItemVSizing'], isNull);
      editor.undo();
      expect(identical(page(), before), isTrue);

      editor
        ..select(['b'])
        ..deleteSelection();
      expect(box('c').left, 170);
      editor.setHidden(page()['a']!, true);
      expect(box('c').left, 110);
    });

    test('size by content: the board grows along, across several levels too', () {
      addLayout({'layoutItemHSizing': 'auto', 'layoutItemVSizing': 'auto'});
      expect(box('stack').size, const Size(190, 80));
      // A second layout around it.
      editor.toggleLayout();
      addLayout({'layoutItemHSizing': 'auto', 'layoutItemVSizing': 'auto'});
      editor
        ..select(['stack', 'loose'])
        ..toggleLayout();
      // A layout on its own would disappear, two elements get a board.
      final outer = editor.selectedShapes.single;
      expect(outer.children, ['stack', 'loose']);
      final right = outer.selrect.right;
      editor
        ..select(['c'])
        ..resizeEach('Width', (_) => const Size(70, 40));
      expect(box('stack').width, 210);
      expect(box('loose').left, box('stack').right + (right - 30 - 290));
      expect(page()[outer.id]!.selrect.right, right + 20);
    });

    test('filling children share the space', () {
      addLayout();
      editor
        ..select(['a', 'c'])
        ..setLayoutAttrs('Width', (_) => {'layoutItemHSizing': 'fill'});
      // 400 − 2·10 padding − 2·10 gap − 50 for b.
      expect([box('a').width, box('b').width, box('c').width], [155, 50, 155]);
      editor
        ..select(['stack'])
        ..resizeEach('Width', (_) => const Size(300, 100));
      expect([box('a').width, box('c').right], [105, 390]);
    });

    test('fit content and fill exclude each other, the last one wins', () {
      addLayout({'layoutItemHSizing': 'auto'});
      editor
        ..select(['a'])
        ..setLayoutAttrs('Width', (_) => {'layoutItemHSizing': 'fill'});
      expect(page()['stack']!.json['layoutItemHSizing'], 'fix');
      editor
        ..select(['stack'])
        ..setLayoutAttrs('Width', (_) => {'layoutItemHSizing': 'auto'});
      expect(page()['a']!.json['layoutItemHSizing'], 'fix');
      expect(box('a').width, 50);
    });

    test('text wraps again and moves what lies below', () {
      addLayout({
        'layoutFlexDir': 'column-reverse',
        'layoutItemVSizing': 'auto',
      });
      editor
        ..select(const [])
        ..pasteText(
          'A sentence that wraps in a narrow column',
          at: const Offset(110, 121),
          visible: Rect.zero,
        );
      final text = editor.selection.single;
      expect(page()['stack']!.children, [text, 'a', 'b', 'c']);
      final oneLine = box('a').top;
      editor.setLayoutAttrs('Width', (_) => {'layoutItemHSizing': 'fill'});
      editor.updateSelected(
        'Wrap',
        (s) => s.patched({'growType': 'auto-height'}),
      );
      editor
        ..select(['stack'])
        ..resizeEach('Width', (s) => Size(120, s.selrect.height));
      expect(box(text).width, 100);
      expect(box('a').top, greaterThan(oneLine + 30));
      expect(box('stack').bottom, box('c').bottom + 20);
    });

    test('dragging in a layout changes the order', () {
      addLayout();
      final before = page();
      editor
        ..select(['a'])
        ..beginInteraction()
        ..dragSelectionBy(const Offset(75, 5), pointer: const Offset(210, 145));
      // At the pointer while dragging, the neighbors already make room.
      expect(box('a').topLeft, const Offset(185, 125));
      expect(box('b').left, 110);
      editor.commitInteraction('Move');
      expect([box('b').left, box('a').left, box('c').left], [110, 170, 230]);
      expect(page()['stack']!.children, ['b', 'a', 'c']);
      editor.undo();
      expect(identical(page(), before), isTrue);

      // Released in the same place, nothing has happened.
      editor
        ..beginInteraction()
        ..dragSelectionBy(const Offset(4, 0), pointer: const Offset(130, 140))
        ..commitInteraction('Move');
      expect(identical(page(), before), isTrue);
    });

    test('out onto the page and from there back to the right place', () {
      addLayout();
      editor
        ..select(['b'])
        ..beginInteraction()
        ..dragSelectionBy(const Offset(0, 300), pointer: const Offset(190, 440))
        ..commitInteraction('Move');
      expect(page()['b']!.parentId, kRootId);
      expect(box('b').topLeft, const Offset(170, 420));
      expect(box('c').left, 170);
      editor
        ..select(['loose'])
        ..beginInteraction()
        ..dragSelectionBy(
          const Offset(-540, 30),
          pointer: const Offset(165, 140),
        )
        ..commitInteraction('Move');
      expect(page()['stack']!.children, ['a', 'loose', 'c']);
      expect(
        [box('loose').topLeft, box('c').left],
        [const Offset(170, 120), 210],
      );
    });

    test('arrow keys move within the flow, outside they move the position', () {
      addLayout();
      editor
        ..select(['a'])
        ..nudgeSelection(const Offset(1, 0));
      expect(page()['stack']!.children, ['b', 'a', 'c']);
      editor.nudgeSelection(const Offset(-10, 0));
      expect(page()['stack']!.children, ['a', 'b', 'c']);
      editor
        ..select(['loose'])
        ..nudgeSelection(const Offset(1, 0));
      expect(box('loose').left, 701);
    });

    test('drawing, duplicating and grouping line up', () {
      addLayout();
      editor
        ..tool = EditorTool.rect
        ..beginDrawing(const Offset(165, 130))
        ..drawTo(const Offset(185, 160))
        ..finishDrawing(dragged: true);
      final drawn = editor.selection.single;
      expect(page()['stack']!.children, ['a', drawn, 'b', 'c']);
      expect(
        [box(drawn).topLeft, box('b').left],
        [const Offset(170, 120), 200],
      );
      editor
        ..undo()
        ..select(['a'])
        ..duplicateSelection();
      expect(box(editor.selection.single).left, 170);
      expect(box('c').left, 290);
      editor
        ..undo()
        ..select(['a', 'b'])
        ..groupSelection();
      expect(page()['stack']!.children, [editor.selection.single, 'c']);
      expect(box('c').left, 230);
    });

    test('free children stay in place', () {
      addLayout();
      editor
        ..select(['b'])
        ..setLayoutAttrs('Free', (_) => {'layoutItemAbsolute': true})
        ..moveSelectionBy(const Offset(100, 7));
      expect(box('b').topLeft, const Offset(270, 127));
      expect(box('c').left, 170);
    });

    test('copies and variants keep their order', () {
      addLayout();
      final a = page()['a']!;
      expect(editor.moveBlocker(a), isNull);
      expect(editor.positionBlocker(a), isNotNull);
      editor.apply('Copy', {
        'stack': page()['stack']!.patched({'shapeRef': 'x'}),
      });
      expect(editor.moveBlocker(a), isNotNull);
      expect(editor.resizeBlocker(a), isNull);
    });

    test('the painting order follows the layout', () {
      addLayout({'layoutFlexDir': 'row'});
      expect(page().paintOrderOf(page()['stack']!), ['c', 'b', 'a']);
      editor.setLayoutAttrs(
        'Direction',
        (_) => {'layoutFlexDir': 'row-reverse'},
      );
      expect(page().paintOrderOf(page()['stack']!), ['a', 'b', 'c']);
      editor
        ..select(['a'])
        ..setLayoutAttrs('Layer', (_) => {'layoutItemZIndex': 1});
      expect(page().paintOrderOf(page()['stack']!), ['b', 'c', 'a']);
    });

    test(
      'scattered children find their way back, untouched ones stay the same '
      'object',
      () {
        addLayout({
          'layoutJustifyContent': 'space-between',
          'layoutAlignItems': 'center',
        });
        final before = page();
        final scattered = before.withShapes({
          'a': before['a']!.translated(33, -8),
          'c': before['c']!.translated(-90, 12),
        });
        final after = reflow(before, scattered);
        for (final id in ['a', 'b', 'c']) {
          expect(
            (after[id]!.selrect.topLeft - before[id]!.selrect.topLeft).distance,
            lessThan(0.001),
          );
        }
        expect(identical(after['b'], before['b']), isTrue);

        // Moving the whole board does not rearrange anything.
        final moved = before.withShapes(
          resizeShapes(
            before,
            [before['stack']!],
            before: before['stack']!.points,
            after: [for (final p in before['stack']!.points) p.translate(5, 5)],
          ),
        );
        expect(identical(reflow(before, moved), moved), isTrue);
      },
    );
  });
}
