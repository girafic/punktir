import 'dart:convert';
import 'dart:io';
import 'dart:ui';

import 'package:flutter_test/flutter_test.dart';
import 'package:punktir/editor/editor_controller.dart';
import 'package:punktir/editor/flex_layout.dart';
import 'package:punktir/editor/grid_cells.dart';
import 'package:punktir/editor/grid_editor.dart';
import 'package:punktir/editor/grid_layout.dart';
import 'package:punktir/editor/layout_edit.dart';
import 'package:punktir/editor/shape_factory.dart';
import 'package:punktir/editor/structure.dart';
import 'package:punktir/format/json_utils.dart';
import 'package:punktir/format/penpot_package.dart';
import 'package:punktir/model/document.dart';
import 'package:punktir/model/shape.dart';

/// Grid with one cell per field. `·` stands for an empty one.
Shape _grid(List<String> rows, {String dir = 'row', String position = 'auto'}) {
  final cells = <String, dynamic>{};
  final children = <String>[];
  for (final (r, row) in rows.indexed) {
    for (final (c, name) in row.split('').indexed) {
      final empty = name == '·';
      if (!empty) children.add(name);
      cells['$r$c'] = {
        'id': '$r$c',
        'row': r + 1,
        'column': c + 1,
        'rowSpan': 1,
        'columnSpan': 1,
        'position': position,
        'shapes': [if (!empty) name],
      };
    }
  }
  return Shape({
    'id': 'grid',
    'type': 'frame',
    'layout': 'grid',
    'layoutGridDir': dir,
    'layoutGridColumns': [for (final _ in rows.first.split('')) kDefaultTrack],
    'layoutGridRows': [for (final _ in rows) kDefaultTrack],
    'layoutGridCells': cells,
    'shapes': children.reversed.toList(),
  });
}

/// Content of the cells field by field. Also checks that they cover the grid
/// exactly once.
List<String> _rows(GridPlan plan) => [
  for (var r = 1; r <= plan.rows.length; r++)
    [
      for (var c = 1; c <= plan.columns.length; c++)
        () {
          final covering = plan.cells.values.where((cell) => cell.covers(r, c));
          expect(covering, hasLength(1), reason: 'row $r, column $c');
          return covering.single.shapes.firstOrNull ?? '·';
        }(),
    ].join(),
];

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  /// The cases come from a literal port of `grid_layout/*.cljc`.
  test('arrangeGrid calculates like Penpot', () {
    final cases =
        jsonDecode(File('test/grid_fixture.json').readAsStringSync()) as List;
    Size size(Object? value) {
      final list = value! as List;
      return Size((list[0] as num).toDouble(), (list[1] as num).toDouble());
    }

    void same(Iterable<double> actual, Object? expected, String reason) {
      final values = expected! as List;
      expect(actual, hasLength(values.length), reason: reason);
      for (final (i, value) in actual.indexed) {
        expect(value, closeTo(doubleOr(values[i], 0), 0.01), reason: reason);
      }
    }

    expect(cases, hasLength(120));
    for (final (index, item) in cases.indexed) {
      final c = asJson(item)!;
      final result = arrangeGrid(
        GridSpec(Shape({'type': 'frame', ...asJson(c['board'])!})),
        size(c['size']),
        [
          for (final child in asJsonList(c['items']))
            FlexItem(
              Shape(child),
              size(child['size']),
              content: child['content'] == null
                  ? Size.zero
                  : size(child['content']),
            ),
        ],
      );
      final rects = asJson(c['rects'])!;
      expect(
        result.rects.keys.toSet(),
        rects.keys.toSet(),
        reason: 'case $index',
      );
      for (final MapEntry(key: id, value: expected) in rects.entries) {
        final r = result.rects[id]!;
        same([r.left, r.top, r.width, r.height], expected, 'Case $index, $id');
      }
      for (final (tracks, key) in [
        (result.columns, 'cols'),
        (result.rows, 'rows'),
      ]) {
        for (final (i, expected) in (c[key] as List).indexed) {
          same(
            [tracks.starts[i], tracks.sizes[i]],
            expected,
            'Case $index, $key $i',
          );
        }
      }
      same([result.hug.width, result.hug.height], c['hug'], 'Case $index');
    }
  });

  group('Cells', () {
    test('children without a cell fill the gaps, then columns are added', () {
      final plan = GridPlan(_grid(['a·', '·b']))..assign(['a', 'b', 'c', 'd']);
      expect(_rows(plan), ['ac', 'db']);
      plan.assign(['a', 'b', 'c', 'd', 'e']);
      expect(_rows(plan), ['ace', 'db·']);
      final down = GridPlan(_grid(['ab'], dir: 'column'))
        ..assign(['a', 'b', 'c']);
      expect(_rows(down), ['ab', 'c·']);
    });

    test('automatic cells move up, fixed ones stay', () {
      final plan = GridPlan(_grid(['abc', 'de·']))
        ..assign(['a', 'c', 'd', 'e']);
      expect(_rows(plan), ['a·c', 'de·']);
      final full = GridPlan(_grid(['ab', 'cd']))..assign(['b', 'c', 'd']);
      // After the first gap everything is fixed, so it stays at the front.
      expect(_rows(full), ['·b', 'cd']);
    });

    test('dropping pushes on until a cell is free', () {
      final plan = GridPlan(_grid(['abc', 'd··']))..push(['d'], 1, 2);
      expect(_rows(plan), ['adb', 'c··']);
      expect(plan.cellOf('d')!.position, 'manual');
      plan.push(['x', 'y'], 2, 2);
      expect(_rows(plan), ['adb', 'cxy']);
    });

    test('back into the own cell changes nothing', () {
      final board = _grid(['ab']);
      expect(
        identical(editGrid(board, (plan) => plan.push(['a'], 1, 1)), board),
        isTrue,
      );
    });

    test('insert, remove and move columns', () {
      final plan = GridPlan(_grid(['abc', 'def'], position: 'manual'));
      final wide = plan.cellAt(1, 1)!.id;
      plan.place(wide, row: 1, column: 1, rowSpan: 1, columnSpan: 2);
      expect(_rows(plan), ['aab', 'cde']);
      plan.addTrack(column: true, index: 1);
      expect(_rows(plan), ['aaab', 'c·de']);
      plan.removeTrack(1, column: true);
      expect(_rows(plan), ['aab', 'cde']);
      plan.moveTrack(0, 2, column: true);
      expect(_rows(plan), ['·ba', 'dec']);
      plan.moveTrack(1, 0, column: false);
      expect(_rows(plan), ['dec', '·ba']);
    });

    test('a cell across several fields displaces the content', () {
      final plan = GridPlan(_grid(['ab', 'cd'], position: 'manual'));
      plan.place(
        plan.cellOf('a')!.id,
        row: 1,
        column: 1,
        rowSpan: 2,
        columnSpan: 2,
      );
      expect(_rows(plan), ['aa', 'aa']);
      plan.assign(['a', 'b', 'c', 'd']);
      expect(_rows(plan), ['aabc', 'aad·']);
      // Beyond the edge the grid grows.
      plan.place(
        plan.cellOf('d')!.id,
        row: 3,
        column: 4,
        rowSpan: 1,
        columnSpan: 1,
      );
      expect(_rows(plan), ['aabc', 'aa··', '···d']);
    });

    test('placed in the middle, a large cell splits into rectangles', () {
      final plan = GridPlan(
        _grid(['a···', '····', '···b'], position: 'manual'),
      );
      plan.place(
        plan.cellOf('a')!.id,
        row: 1,
        column: 1,
        rowSpan: 3,
        columnSpan: 3,
      );
      plan.place(
        plan.cellOf('b')!.id,
        row: 2,
        column: 2,
        rowSpan: 1,
        columnSpan: 1,
      );
      expect(_rows(plan), ['aaa·', '·b··', '····']);
    });

    test('automatic again', () {
      final plan = GridPlan(_grid(['a·', '·b'], position: 'manual'));
      final id = plan.cellOf('b')!.id;
      plan
        ..release(id)
        ..assign(['a', 'b']);
      expect(_rows(plan), ['ab', '··']);
      expect(plan.cellOf('b')!.position, 'auto');
    });

    test('named areas move along and lose their name otherwise', () {
      final plan = GridPlan(_grid(['ab', 'cd']));
      final id = plan.cellOf('b')!.id;
      plan.nameArea(id, ' head ');
      expect(plan.cells[id]!.areaName, 'head');
      // Fixed cells keep their place, the rest flows around them.
      plan
        ..place(id, row: 1, column: 1, rowSpan: 1, columnSpan: 2)
        ..assign(['a', 'b', 'c', 'd']);
      expect(_rows(plan).first, startsWith('bb'));
      expect(plan.cells[id]!.areaName, 'head');
      // Without a name it stays an area, but not one to use.
      plan.nameArea(id, '');
      expect(plan.cells[id]!.position, 'area');
      expect(plan.cells[id]!.areaName, isNull);
      expect(plan.cells[id]!.json.containsKey('areaName'), isFalse);
      plan
        ..nameArea(id, 'head')
        ..pin(id);
      expect(plan.cells[id]!.position, 'manual');
      expect(plan.cells[id]!.json.containsKey('areaName'), isFalse);
      plan
        ..nameArea(id, 'head')
        ..release(id);
      expect(plan.cells[id]!.position, 'auto');
      expect(plan.cells[id]!.json.containsKey('areaName'), isFalse);
    });

    test('changing the direction lets automatic cells flow again', () {
      final plan = GridPlan(_grid(['ab', 'cd']))..setDirection(rowFirst: false);
      expect(_rows(plan), ['ac', 'bd']);
      plan.setDirection(rowFirst: true);
      expect(_rows(plan), ['ab', 'cd']);
    });
  });

  group('In the editor', () {
    late EditorController editor;

    PenpotPage page() => editor.page!;
    Rect box(String id) => page()[id]!.selrect;
    List<String> cells() => _rows(GridPlan(page()['host']!));

    /// Board `host` (300 × 200) with four rectangles of 40 × 30 each in a
    /// square, beside it a loose rectangle.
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
        'host',
        EditorTool.board,
        const Rect.fromLTWH(100, 100, 300, 200),
        root,
        ['a', 'b', 'c', 'd'],
      );
      Shape item(String id, double x, double y) =>
          make(id, EditorTool.rect, Rect.fromLTWH(x, y, 40, 30), brett);
      final page = PenpotPage(
        fileId: demo.pages.first.fileId,
        meta: demo.pages.first.meta,
        objects: {
          kRootId: root.patched({
            'shapes': ['host', 'l'],
          }),
          'host': brett,
          'a': item('a', 110, 120),
          'b': item('b', 170, 125),
          'c': item('c', 110, 170),
          'd': item('d', 170, 170),
          'l': make(
            'l',
            EditorTool.rect,
            const Rect.fromLTWH(700, 100, 60, 20),
            root,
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
        )
        ..select(['host'])
        ..toggleLayout(LayoutKind.grid);
    });

    tearDown(() => editor.dispose());

    test('creating reads tracks, gaps and padding from the positions', () {
      final board = page()['host']!;
      expect(cells(), ['ab', 'cd']);
      // With the same number of columns and rows, the columns fill up first.
      expect(board.json['layoutGridDir'], 'column');
      expect(board.children, ['d', 'b', 'c', 'a']);
      expect(asJson(board.json['layoutPadding'])!['p1'], 20);
      expect(asJson(board.json['layoutPadding'])!['p4'], 10);
      expect(asJson(board.json['layoutGap']), {
        'rowGap': 15.0,
        'columnGap': 20.0,
      });
      // Two equal fractions: (300 − 2·10 − 20) / 2 = 130.
      expect(box('b').topLeft, const Offset(260, 120));
      expect(box('d').left, 260);
      editor.toggleLayout();
      final plain = page()['host']!;
      expect(plain.json.keys.where((k) => k.startsWith('layout')), isEmpty);
      expect(box('b').topLeft, const Offset(260, 120));
    });

    group('Grid on the canvas', () {
      GridCell at(int row, int column) =>
          GridPlan(page()['host']!).cellAt(row, column)!;
      void pick(
        int row,
        int column, {
        bool toggle = false,
        bool range = false,
      }) => editor.grids.pick(at(row, column).id, toggle: toggle, range: range);
      String nameAt(int row, int column) =>
          page()[at(row, column).shapes.single]!.name;

      setUp(() => editor.grids.start('host'));

      test('select cells, one by one and up to another one', () {
        final grids = editor.grids;
        expect(grids.isActive, isTrue);
        pick(1, 1);
        pick(2, 2, toggle: true);
        expect(grids.selection, {at(1, 1).id, at(2, 2).id});
        expect(grids.formsArea, isFalse);
        pick(2, 2, toggle: true);
        expect(grids.selection, {at(1, 1).id});
        pick(2, 2, range: true);
        expect(grids.selection, hasLength(4));
        expect(grids.formsArea, isTrue);
        pick(1, 2, range: true);
        expect(grids.selection, hasLength(3));
        pick(1, 2);
        expect(grids.selection, {at(1, 2).id});
        grids.pickTrack((index: 1, column: true));
        expect(grids.selection, {at(1, 2).id, at(2, 2).id});
        expect(grids.completes(column: true), isTrue);
        expect(grids.completes(column: false), isFalse);
        // Selecting something else ends the editing.
        editor.select(['a']);
        expect(grids.isActive, isFalse);
        expect(grids.selection, isEmpty);
      });

      test('merge cells and turn them into areas', () {
        final grids = editor.grids;
        pick(1, 1);
        pick(2, 2, toggle: true);
        expect(grids.merge(), isNull);
        expect(cells(), ['ab', 'cd'], reason: 'not a rectangle');
        pick(1, 1);
        pick(1, 2, range: true);
        expect(grids.merge(), isNull);
        expect(at(1, 1).columnSpan, 2);
        expect(at(1, 1).position, 'manual');
        expect(at(1, 1).shapes, ['a']);
        expect(grids.selection, {at(1, 1).id});
        expect(cells().join().split('').toSet(), containsAll(['b', 'c', 'd']));
        editor.undo();
        expect(cells(), ['ab', 'cd']);
        expect(grids.selection, {at(1, 1).id}, reason: 'the rest was gone');

        pick(2, 1);
        expect(grids.createArea(), isNull);
        expect(at(2, 1).position, 'area');
        expect(at(2, 1).shapes, ['c']);
      });

      test('board from cells, with and without content', () {
        final grids = editor.grids;
        pick(1, 1);
        pick(2, 1, toggle: true);
        expect(grids.createBoard(), isNull);
        final made = page()[at(1, 1).shapes.single]!;
        expect(made.type, ShapeType.frame);
        expect(made.children.toSet(), {'a', 'c'});
        expect(at(1, 1).rowSpan, 2);
        expect(made.json['layoutItemHSizing'], 'fill');
        expect(made.selrect, const Rect.fromLTWH(110, 120, 130, 160));
        expect(grids.isActive, isTrue);

        grids.addTrack(column: true);
        pick(1, 3);
        expect(at(1, 3).shapes, isEmpty);
        expect(grids.createBoard(), isNull);
        final empty = page()[at(1, 3).shapes.single]!;
        expect(empty.children, isEmpty);
        expect(empty.json['fills'], isEmpty);
        expect(empty.selrect.width, closeTo(80, 0.01));
        expect(empty.parentId, 'host');
      });

      test('duplicate, copy and paste columns and rows', () {
        final grids = editor.grids;
        expect(grids.duplicateTrack((index: 0, column: true)), isNull);
        expect(GridPlan(page()['host']!).columns, hasLength(3));
        expect([nameAt(1, 1), nameAt(1, 2), nameAt(1, 3)], ['a', 'a', 'b']);
        expect([nameAt(2, 1), nameAt(2, 2), nameAt(2, 3)], ['c', 'c', 'd']);
        expect(at(1, 2).shapes.single, isNot('a'));
        editor.undo();
        expect(cells(), ['ab', 'cd']);

        expect(grids.canPasteTracks, isFalse);
        grids
          ..pickTrack((index: 0, column: false))
          ..copyTracks(column: true);
        expect(grids.canPasteTracks, isFalse, reason: 'not a whole column');
        grids.copyTracks(column: false);
        expect(grids.canPasteTracks, isTrue);
        expect(grids.pasteTracks(), isNull);
        expect(GridPlan(page()['host']!).rows, hasLength(3));
        expect([nameAt(3, 1), nameAt(3, 2)], ['a', 'b']);
      });

      test('a cell across several rows stays whole when duplicating', () {
        final grids = editor.grids;
        editor
          ..select(['c'])
          ..deleteSelection();
        grids.start('host');
        pick(1, 1);
        pick(2, 1, toggle: true);
        grids
          ..merge()
          ..duplicateTrack((index: 0, column: true));
        expect(at(1, 2).rowSpan, 2);
        expect(nameAt(1, 2), 'a');
      });

      test('delete columns, with everything in them too', () {
        final grids = editor.grids;
        expect(
          grids.removeTrack((index: 0, column: true), withShapes: true),
          isNull,
        );
        expect(page()['a'], isNull);
        expect(page()['c'], isNull);
        expect(cells(), ['b', 'd']);
        expect(grids.isActive, isTrue);
        grids.removeTrack((index: 0, column: true));
        expect(cells(), ['b', 'd'], reason: 'one column stays');
        editor.undo();
        expect(cells(), ['ab', 'cd']);
      });

      test('move columns, with their content or only their size', () {
        final grids = editor.grids..setSize((index: 0, column: true), '50');
        List<String> sizes() => [
          for (final track in grids.tracks(column: true))
            GridEditor.sizeText(track),
        ];
        expect(sizes(), ['50PX', '1FR']);
        grids.moveTrack((index: 0, column: true), 1);
        expect(sizes(), ['50PX', '1FR'], reason: 'the same place');
        grids.moveTrack((index: 0, column: true), 2);
        expect(sizes(), ['1FR', '50PX']);
        expect(cells(), ['ba', 'dc']);
        grids.moveTrack((index: 1, column: true), 0, withContent: false);
        expect(sizes(), ['50PX', '1FR']);
        expect(cells(), ['ba', 'dc']);
      });

      test('dragging at cells and at boundaries', () {
        final grids = editor.grids;
        expect(grids.beginDrag(moves: true), isNull);
        grids
          ..dragCell(at(1, 1), CellSide.right, const Offset(250, 30))
          ..commitDrag('Edit cell');
        expect(at(1, 1).columnSpan, 2);
        editor.undo();
        expect(cells(), ['ab', 'cd']);

        grids
          ..beginDrag(moves: false)
          ..dragEdge((index: 1, column: true), 10.3)
          ..commitDrag('Size of column');
        expect(grids.tracks(column: true), [
          {'type': 'fixed', 'value': 140},
          {'type': 'fixed', 'value': 120},
        ]);
        expect(box('b').left, 110 + 140 + 20);
        // At the outside there is only one neighbor.
        grids
          ..beginDrag(moves: false)
          ..dragEdge((index: 2, column: true), -20)
          ..commitDrag('Size of column');
        expect(GridEditor.sizeText(grids.tracks(column: true).last), '100PX');
      });

      test('sizes as text', () {
        String read(String text) =>
            GridEditor.sizeText(GridEditor.parseSize(text));
        expect(read('120'), '120PX');
        expect(read(' 120px '), '120PX');
        expect(read('1,5fr'), '1.5FR');
        expect(read('fr'), '1FR');
        expect(read('40%'), '40%');
        expect(read('auto'), 'AUTO');
        expect(read('Nonsense'), 'AUTO');
      });
    });

    test('columns by pixels, percent and content', () {
      void track(int index, String type, double? value) => editor.editGridOf(
        page()['host']!,
        'Size',
        (plan) =>
            plan.setTrack(index, {'type': type, 'value': value}, column: true),
      );
      track(0, 'fixed', 50);
      expect(box('b').left, 110 + 50 + 20);
      track(0, 'percent', 50);
      expect(box('b').left, 110 + 140 + 20);
      track(0, 'auto', null);
      expect(box('b').left, 110 + 40 + 20);
      editor
        ..select(['a'])
        ..resizeEach('Width', (s) => const Size(90, 30));
      expect(box('b').left, 110 + 90 + 20);
    });

    test(
      'dragging puts it into the cell under the pointer, the neighbors move',
      () {
        final before = page();
        editor
          ..select(['a'])
          ..beginInteraction()
          ..dragSelectionBy(
            const Offset(150, 0),
            pointer: const Offset(280, 135),
          );
        // In the preview the element sticks to the pointer.
        expect(box('a').left, 260);
        editor.commitInteraction('Move');
        // b moves to the place of d, and that one to the place that a has left.
        expect(cells(), ['da', 'cb']);
        expect(box('a').topLeft, const Offset(260, 120));
        editor.undo();
        expect(identical(page(), before), isTrue);
      },
    );

    test('dragging from outside, new elements and deleting', () {
      editor
        ..select(['b'])
        ..deleteSelection();
      expect(cells(), ['a·', 'cd']);
      editor
        ..select(['l'])
        ..beginInteraction()
        ..dragSelectionBy(
          const Offset(-420, 20),
          pointer: const Offset(280, 135),
        )
        ..commitInteraction('Move');
      expect(cells(), ['al', 'cd']);
      expect(box('l'), const Rect.fromLTWH(260, 120, 60, 20));
      // No more room: the new element pushes the last one into a new row.
      editor
        ..tool = EditorTool.rect
        ..beginDrawing(const Offset(280, 230))
        ..drawTo(const Offset(300, 250))
        ..finishDrawing(dragged: true);
      final drawn = editor.selection.single;
      expect(page()[drawn]!.isAbsolute, isFalse);
      final plan = GridPlan(page()['host']!);
      expect((plan.cellOf(drawn)!.row, plan.cellOf(drawn)!.column), (2, 2));
      expect((plan.cellOf('d')!.row, plan.cellOf('d')!.column), (3, 1));
    });

    test('arrow keys swap with the neighboring cell', () {
      editor
        ..select(['a'])
        ..nudgeSelection(const Offset(1, 0));
      expect(cells(), ['ba', 'cd']);
      editor.nudgeSelection(const Offset(0, 1));
      expect(cells(), ['bd', 'ca']);
      expect(page()['host']!.children, ['a', 'd', 'c', 'b']);
      // At the edge it does not go further.
      final before = page();
      editor.nudgeSelection(const Offset(0, 1));
      expect(identical(page(), before), isTrue);
    });

    test('reordering in the layer list updates the cells', () {
      editor
        ..select(['a'])
        ..reorderSelection(StackOrder.back);
      expect(cells(), ['cd', 'ba']);
      expect(page()['host']!.children, ['a', 'd', 'b', 'c']);
    });

    test('group, board and ungrouping take over the cell', () {
      editor
        ..select(['b'])
        ..groupSelection();
      final group = editor.selection.single;
      expect(GridPlan(page()['host']!).cellOf(group)!.column, 2);
      expect(GridPlan(page()['host']!).columns, hasLength(2));
      editor.ungroupSelection();
      expect(cells(), ['ab', 'cd']);
      editor.toggleLayout();
      final wrapped = editor.selection.single;
      expect(GridPlan(page()['host']!).cellOf(wrapped)!.column, 2);
      expect(page()['b']!.parentId, wrapped);
    });

    test('fill space, by content, and who gives way', () {
      editor
        ..select(['a'])
        ..setLayoutAttrs('Width', (_) => {'layoutItemHSizing': 'fill'});
      expect(box('a').width, 130);
      editor
        ..select(['host'])
        ..setLayoutAttrs('Width', (_) => {'layoutItemHSizing': 'auto'});
      expect(page()['a']!.json['layoutItemHSizing'], 'fix');
      // Padding 10 + 130 + 20 + 130 + 10: the fractions are as wide as the
      // widest one.
      expect(box('host').width, 300);
      editor
        ..select(['a'])
        ..resizeEach('Width', (_) => const Size(50, 30));
      expect(box('host').width, 10 + 50 + 20 + 50 + 10);
      editor.setLayoutAttrs('Width', (_) => {'layoutItemHSizing': 'fill'});
      expect(page()['host']!.json['layoutItemHSizing'], 'fix');
    });

    test('a layout in the grid makes its column wider', () {
      editor
        ..select(['a'])
        ..toggleLayout();
      final inner = editor.selection.single;
      editor
        ..setLayoutAttrs('Width', (_) => {'layoutItemHSizing': 'fill'})
        ..editGridOf(
          page()['host']!,
          'Size',
          (plan) =>
              plan.setTrack(0, {'type': 'auto', 'value': null}, column: true),
        );
      expect(box(inner).width, 40);
      editor
        ..select(['a'])
        ..resizeEach('Width', (_) => const Size(75, 30));
      expect(box(inner).width, 75);
      expect(box('b').left, 110 + 75 + 20);
    });

    test('placed freely, hidden and in copies', () {
      editor
        ..select(['b'])
        ..setLayoutAttrs('Free', (_) => {'layoutItemAbsolute': true});
      expect(cells(), ['a·', 'cd']);
      editor.setLayoutAttrs('Free', (_) => {'layoutItemAbsolute': false});
      expect(cells(), ['ab', 'cd']);
      // Hidden ones keep their cell but no longer count.
      editor.setHidden(page()['b']!, true);
      expect(cells(), ['ab', 'cd']);
      editor.apply('Copy', {
        'host': page()['host']!.patched({'shapeRef': 'x'}),
      });
      final grid = page()['host']!;
      expect(
        editor.editGridOf(
          grid,
          'Remove',
          (p) => p.removeTrack(0, column: true),
        ),
        isNotNull,
      );
      expect(
        editor.editGridOf(
          grid,
          'Size',
          (p) => p.setTrack(0, {'type': 'fixed', 'value': 30}, column: true),
          moves: false,
        ),
        isNull,
      );
      expect(
        asStringList(page()['host']!.json['touched']),
        contains('layout-grid-columns'),
      );
    });
  });
}
