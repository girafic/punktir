import 'dart:convert';
import 'dart:io';
import 'dart:ui';

import 'package:flutter_test/flutter_test.dart';
import 'package:punktir/editor/editor_controller.dart';
import 'package:punktir/editor/hit_test.dart';
import 'package:punktir/editor/layout_edit.dart';
import 'package:punktir/format/json_utils.dart';
import 'package:punktir/format/penpot_package.dart';
import 'package:punktir/model/document.dart';
import 'package:punktir/model/shape.dart';

void main() {
  late EditorController editor;

  Shape named(String name) =>
      editor.page!.objects.values.firstWhere((s) => s.name == name);

  setUp(() {
    editor = EditorController()
      ..open(
        PenpotPackage.decode(File('assets/demo.penpot').readAsBytesSync()),
      );
  });

  tearDown(() => editor.dispose());

  test('moving takes children along, undo restores the originals', () {
    final board = named('Strokes');
    final child = named('Stroke inner');
    editor
      ..select([board.id])
      ..moveSelectionBy(const Offset(5, 7));
    expect(
      named('Stroke inner').selrect.topLeft,
      child.selrect.topLeft + const Offset(5, 7),
    );
    expect(editor.isDirty, isTrue);
    editor.undo();
    expect(identical(named('Stroke inner'), child), isTrue);
    expect(editor.isDirty, isFalse);
  });

  test('a group grows with its child', () {
    final group = named('Group 50 %');
    editor
      ..select([named('B').id])
      ..moveSelectionBy(const Offset(30, 0));
    expect(
      named('Group 50 %').bounds.right,
      closeTo(group.bounds.right + 30, 0.01),
    );
    expect(named('Group 50 %').bounds.left, closeTo(group.bounds.left, 0.01));
  });

  test('dragging is one undo step, canceling is none', () {
    editor
      ..select([named('Corner radii').id])
      ..beginInteraction()
      ..dragSelectionBy(const Offset(1, 0))
      ..dragSelectionBy(const Offset(40, 0))
      ..commitInteraction('Move');
    expect(named('Corner radii').selrect.left, 72);
    editor.undo();
    expect(editor.canUndo, isFalse);
    editor
      ..beginInteraction()
      ..dragSelectionBy(const Offset(9, 9))
      ..cancelInteraction();
    expect(named('Corner radii').selrect.left, 32);
    expect(editor.canUndo, isFalse);
  });

  test('equal mergeKeys are combined, but only per selection', () {
    editor.select([named('Corner radii').id]);
    for (var i = 0; i < 5; i++) {
      editor.moveSelectionBy(const Offset(1, 0), mergeKey: 'nudge');
    }
    editor
      ..select([named('Star').id])
      ..moveSelectionBy(const Offset(1, 0), mergeKey: 'nudge')
      ..undo();
    expect(named('Corner radii').selrect.left, 37);
    editor.undo();
    expect(named('Corner radii').selrect.left, 32);
  });

  test('rotated shapes keep their corner when enlarged', () {
    final shape = named('Rotated');
    editor
      ..select([shape.id])
      ..resizeEach('Width', (s) => const Size(200, 64));
    final resized = named('Rotated');
    expect(
      (resized.points.first - shape.points.first).distance,
      lessThan(0.001),
    );
    expect(
      (resized.points[1] - resized.points[0]).distance,
      closeTo(200, 0.001),
    );
  });

  test('changes to component copies end up in touched', () {
    final copy = Shape({...named('Corner radii').json, 'shapeRef': 'x'});
    expect(
      copy.patched({
        'opacity': .5,
      }, touch: 'layer-effects-group').json['touched'],
      ['layer-effects-group'],
    );
    expect(
      named(
        'Corner radii',
      ).patched({'opacity': .5}, touch: 'x').json['touched'],
      isNull,
    );
  });

  test('what is only shown as moved lies where it would be worked out', () {
    final other = EditorController()
      ..open(PenpotPackage.decode(File('assets/demo.penpot').readAsBytesSync()))
      ..glidesFrom = 1 << 30;
    addTearDown(other.dispose);
    editor.glidesFrom = 1;

    void expectSame(String what) {
      final (mine, theirs) = (editor.page!, other.page!);
      expect(mine.objects.keys.toSet(), theirs.objects.keys.toSet());
      for (final shape in mine.objects.values) {
        expect(
          jsonEncode(shape.json),
          jsonEncode(theirs[shape.id]!.json),
          reason: '$what: ${shape.name}',
        );
      }
    }

    final all = [
      for (final shape in editor.page!.objects.values)
        if (!shape.isRoot) shape.id,
    ];
    var glided = 0;
    for (final picked in [
      for (final id in all) [id],
      [named('Fills').id, named('Text').id],
      [named('Corner radii').id, named('Rotated').id, named('Stripe').id],
      [named('Strokes').id, named('Left').id],
    ]) {
      final what = picked.map((id) => editor.page![id]!.name).join(', ');
      final before = editor.page!;
      final grip = before[picked.first]!.bounds.center;
      for (final controller in [editor, other]) {
        controller
          ..select(picked)
          ..beginInteraction();
      }
      for (final way in const [
        Offset(3, 0),
        Offset(12.4, 7.7),
        Offset(300, 200),
        Offset.zero,
        Offset(-6, 9),
      ]) {
        for (final controller in [editor, other]) {
          controller.dragSelectionBy(way, pointer: grip + way);
        }
        if (editor.page!.glideSince(before) != null) glided++;
        expectSame('$what by $way');
      }
      for (final controller in [editor, other]) {
        controller.commitInteraction('Move');
      }
      expectSame('$what in the end');
      expect(editor.canUndo, other.canUndo);
      for (final controller in [editor, other]) {
        if (controller.canUndo) controller.undo();
      }
      expect(identical(editor.page, before), isTrue);
    }
    expect(glided, greaterThan(40));
  });

  test('arrow keys move a large selection the same way', () {
    final other = EditorController()
      ..open(PenpotPackage.decode(File('assets/demo.penpot').readAsBytesSync()))
      ..glidesFrom = 1 << 30;
    addTearDown(other.dispose);
    editor.glidesFrom = 1;
    final both = [editor, other];
    var glided = 0;

    void expectSame(String what) {
      for (final shape in editor.page!.objects.values) {
        expect(
          sameJson(shape.json, other.page![shape.id]!.json, within: 1e-6),
          isTrue,
          reason: '$what: ${shape.name}',
        );
      }
    }

    for (final picked in [
      for (final shape in editor.page!.objects.values)
        if (!shape.isRoot) [shape.id],
      [named('Fills').id, named('Text').id],
      [named('Corner radii').id, named('Rotated').id, named('Left').id],
    ]) {
      final what = picked.map((id) => editor.page![id]!.name).join(', ');
      final before = editor.page!;
      for (final controller in both) {
        controller.select(picked);
        for (var i = 0; i < 3; i++) {
          controller.nudgeSelection(const Offset(1, 0));
        }
      }
      if (editor.page!.glideSince(before) != null) glided++;
      expectSame('$what with the keys');
      expect(editor.historyDepth, other.historyDepth);

      // Then with the mouse, and with something else after it.
      final grip = editor.page![picked.first]!.bounds.center;
      for (final controller in both) {
        controller
          ..beginInteraction()
          ..dragSelectionBy(const Offset(5, 4), pointer: grip)
          ..commitInteraction('Move')
          ..apply('Fade', {
            picked.first: controller.page![picked.first]!.patched({
              'opacity': 0.5,
            }),
          })
          ..nudgeSelection(const Offset(0, 10));
      }
      expectSame('$what after all of it');
      expect(editor.historyDepth, other.historyDepth);
      final after = editor.page!;
      while (editor.canUndo) {
        editor.undo();
        other.undo();
        expectSame('$what, back');
      }
      expect(identical(editor.page, before), isTrue);
      while (editor.canRedo) {
        editor.redo();
        other.redo();
      }
      expect(identical(editor.page, after), isTrue);
      while (editor.canUndo) {
        editor.undo();
        other.undo();
      }
    }
    expect(glided, greaterThan(10));
  });

  test('what is only shown in another board is the same there too', () {
    final other = EditorController()
      ..open(PenpotPackage.decode(File('assets/demo.penpot').readAsBytesSync()))
      ..glidesFrom = 1 << 30;
    addTearDown(other.dispose);
    editor.glidesFrom = 1;
    final both = [editor, other];

    // New cells of a grid have an ID of their own everywhere.
    Json plain(Shape shape) => {
      ...shape.json,
      if (asJson(shape.json['layoutGridCells']) case final cells?)
        'layoutGridCells': [
          for (final cell in cells.values)
            jsonEncode({...asJson(cell)!, 'id': null}),
        ]..sort(),
    };

    void expectSame(String what, {double within = 0}) {
      final (mine, theirs) = (editor.page!, other.page!);
      expect(mine.objects.keys.toSet(), theirs.objects.keys.toSet());
      for (final shape in mine.objects.values) {
        expect(
          sameJson(plain(shape), plain(theirs[shape.id]!), within: within),
          isTrue,
          reason:
              '$what: ${shape.name}\n${jsonEncode(plain(shape))}\n'
              '${jsonEncode(plain(theirs[shape.id]!))}',
        );
      }
    }

    var glided = 0;
    for (final kind in [null, ...LayoutKind.values]) {
      final host = named('Strokes');
      if (kind != null) {
        for (final controller in both) {
          controller
            ..select([host.id])
            ..toggleLayout(kind);
        }
      }
      final area = editor.page![host.id]!.bounds;
      final outside = area.topLeft - const Offset(5000, 5000);
      for (final picked in [
        [named('Fills').id],
        [named('Fills').id, named('Text').id],
        [named('Corner radii').id],
        [named('Stroke inner').id],
        [named('Stroke inner').id, named('Fills').id],
      ]) {
        final what =
            '${kind?.name}, '
            '${picked.map((id) => editor.page![id]!.name).join(', ')}';
        final before = editor.page!;
        for (final last in [0, 1]) {
          final grip = before[picked.first]!.bounds.center;
          for (final controller in both) {
            controller
              ..select(picked)
              ..beginInteraction();
          }
          PenpotPage? shown;
          for (final (i, place) in [
            area.center,
            area.center + const Offset(3, 2),
            area.center + const Offset(40, 90),
            area.topLeft + const Offset(4, 4),
            area.topLeft + const Offset(6.3, 5.8),
            area.bottomRight - const Offset(5, 5),
            area.bottomRight - const Offset(6, 7),
            outside,
            outside + const Offset(1, 0),
            area.center,
            area.center + const Offset(3, 2),
          ].indexed) {
            for (final controller in both) {
              controller.dragSelectionBy(place - grip, pointer: place);
            }
            final page = editor.page!;
            if (shown != null && page.glideSince(shown) != null) glided++;
            shown = page;
            expectSame('$what, step $i', within: 1e-6);
          }
          if (last == 1) {
            for (final controller in both) {
              controller.dragSelectionBy(outside - grip, pointer: outside);
            }
          }
          final settled = editor.page!;
          for (final controller in both) {
            controller.commitInteraction('Move');
          }
          expectSame('$what in the end');
          // Without a layout, it was let go where it was shown.
          if (kind == null) {
            expect(editor.page!.glideSince(settled)?.way, Offset.zero);
          }
          expect(editor.canUndo, other.canUndo);
          for (final controller in both) {
            controller.undo();
          }
          expect(identical(editor.page, before), isTrue);
        }
      }
      if (kind != null) {
        for (final controller in both) {
          controller.undo();
        }
      }
    }
    expect(glided, greaterThan(100));
  });

  test('a large board is only worked out when it is let go', () {
    final board = named('Fills');
    editor.apply('Fill', {
      board.id: board.patched({
        'shapes': [...board.children, for (var i = 0; i < 400; i++) 'Dot $i'],
      }),
      for (var i = 0; i < 400; i++)
        'Dot $i': Shape({
          ...named('Corner radii').json,
          'id': 'Dot $i',
          'name': 'Dot $i',
        }),
    });
    final before = editor.page!;
    Offset shiftOf(String id) =>
        editor.page![id]!.selrect.topLeft - before[id]!.selrect.topLeft;

    editor
      ..select([board.id])
      ..beginInteraction()
      ..dragSelectionBy(const Offset(-20, 10), pointer: const Offset(-90, 40));
    expect(editor.page!.glideSince(before)?.way, const Offset(-20, 10));
    expect(shiftOf('Dot 399'), const Offset(-20, 10));

    // Canceled, everything is where it was.
    editor.cancelInteraction();
    expect(identical(editor.page, before), isTrue);

    // Within another board, it belongs there. That is worked out once.
    editor
      ..beginInteraction()
      ..dragSelectionBy(const Offset(5, 0), pointer: const Offset(-90, 40))
      ..dragSelectionBy(const Offset(40, 0), pointer: const Offset(900, 20));
    expect(editor.page!.glideSince(before), isNull);
    expect(editor.page![board.id]!.parentId, named('Strokes').id);
    expect(shiftOf('Dot 399'), const Offset(40, 0));
    final inside = editor.page!;
    editor.dragSelectionBy(const Offset(43, 1), pointer: const Offset(903, 21));
    expect(editor.page!.glideSince(inside)?.way, const Offset(3, 1));
    expect(shiftOf('Dot 399'), const Offset(43, 1));
    editor
      ..dragSelectionBy(const Offset(-30, 0), pointer: const Offset(-90, 40))
      ..commitInteraction('Move');
    expect(editor.page!.glideSince(before)?.way, const Offset(-30, 0));
    expect(editor.page![board.id]!.parentId, board.parentId);
    expect(shiftOf(board.id), const Offset(-30, 0));
    expect(shiftOf('Dot 7'), const Offset(-30, 0));
    expect(shiftOf(named('Strokes').id), Offset.zero);
    editor.undo();
    expect(identical(editor.page, before), isTrue);

    // The menus do not look at all of it again with every step.
    editor
      ..select([board.id])
      ..beginInteraction();
    expect(editor.canCreateComponent, isTrue);
    expect(editor.canOutlineStrokes, isFalse);
    editor.dragSelectionBy(const Offset(9, 0));
    expect(editor.canCreateComponent, isTrue);
    editor
      ..cancelInteraction()
      ..apply('Lock', {
        board.id: named('Fills').patched({'blocked': true}),
      });
    expect(editor.canCreateComponent, isFalse);
    editor.undo();
    expect(editor.canCreateComponent, isTrue);

    // Something small in it is worked out as always.
    editor
      ..select(['Dot 7'])
      ..beginInteraction()
      ..dragSelectionBy(const Offset(4, 0));
    expect(editor.page!.glideSince(before), isNull);
    editor.cancelInteraction();
  });

  test(
    'a click selects the group, a double click the child, Cmd click directly',
    () {
      final tester = PageHitTester(editor.page!, tolerance: 1);
      final chain = tester.chainAt(const Offset(560, 360));
      expect(chain.map((s) => s.name), ['Fills', 'Group 50 %', 'B']);
      final group = tester.target(chain, selection: const {})!;
      expect(group.name, 'Group 50 %');
      expect(
        tester.target(chain, selection: {group.id}, descend: true)!.name,
        'B',
      );
      expect(tester.target(chain, selection: const {}, deep: true)!.name, 'B');
    },
  );

  test('without a fill only the stroke is hit', () {
    final page = editor.page!;
    List<String> at(Offset point, {bool seesThrough = true}) => [
      for (final shape in PageHitTester(
        page,
        tolerance: 1,
        seesThrough: seesThrough,
      ).chainAt(point))
        shape.name,
    ];
    const hit = ['Strokes', 'Stroke dashed'];
    expect(at(const Offset(784, 232)), ['Strokes']);
    expect(at(const Offset(784, 232), seesThrough: false), hit);
    expect(at(const Offset(738, 232)), hit);
    expect(at(const Offset(742, 232)), hit);
    expect(at(const Offset(744, 232)), ['Strokes']);
    expect(at(const Offset(736, 232)), ['Strokes']);
    // With a fill, everything is.
    expect(at(const Offset(784, 128)), ['Strokes', 'Stroke inner']);
  });

  test('where the stroke lies decides about the hit', () {
    final tester = PageHitTester(editor.page!, tolerance: 0, seesThrough: true);
    bool hits(Shape shape, Offset point) =>
        tester.chainIn(shape, point).isNotEmpty;

    final inner = named('Stroke inner').patched({'fills': <Object?>[]});
    expect(hits(inner, const Offset(747, 128)), isTrue);
    expect(hits(inner, const Offset(749, 128)), isFalse);
    expect(hits(inner, const Offset(739, 128)), isFalse);

    final outer = named('Stroke outer').patched({'fills': <Object?>[]});
    expect(hits(outer, const Offset(989, 128)), isTrue);
    expect(hits(outer, const Offset(997, 128)), isFalse);

    // Its corners are outside, although they are within the frame.
    final circle = named('Radial gradient').patched({
      'fills': <Object?>[],
      'strokes': named('Stroke center').rawStrokes,
    });
    expect(hits(circle, const Offset(321, 132)), isTrue);
    expect(hits(circle, const Offset(380, 132)), isFalse);
    expect(hits(circle, const Offset(322, 90)), isFalse);

    // Neither fill nor stroke: nothing to click on.
    final bare = inner.patched({'strokes': <Object?>[]});
    expect(hits(bare, const Offset(740, 128)), isFalse);

    // A fill from the file it was imported from counts.
    final svg = bare.patched({
      'svgAttrs': {
        'style': {'fill': 'none'},
      },
    });
    expect(hits(svg, const Offset(784, 128)), isTrue);
  });

  test('going deep skips boards without a fill', () {
    final outer = named('Nested');
    final board = named('Rotated board');
    final bare = board.patched({'fills': <Object?>[]});
    Shape? deep(List<Shape> chain, {bool seesThrough = true}) => PageHitTester(
      editor.page!,
      tolerance: 0,
      seesThrough: seesThrough,
    ).target(chain, selection: const {}, deep: true);
    expect(deep([outer, board]), board);
    expect(deep([outer, bare]), outer);
    expect(deep([outer, bare], seesThrough: false), bare);
    expect(deep([bare]), bare);
  });

  test('outside of mask and board clip there is no hit', () {
    final tester = PageHitTester(editor.page!, tolerance: 0);
    expect(tester.chainAt(const Offset(33, 329)).map((s) => s.name), ['Fills']);
    expect(tester.chainAt(const Offset(1010, 505)).last.name, 'Nested');
  });
}
