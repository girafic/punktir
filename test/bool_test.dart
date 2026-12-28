import 'dart:io';
import 'dart:math';
import 'dart:ui';

import 'package:flutter_test/flutter_test.dart';
import 'package:punktir/editor/editor_controller.dart';
import 'package:punktir/editor/outline.dart';
import 'package:punktir/editor/shape_factory.dart';
import 'package:punktir/format/json_utils.dart';
import 'package:punktir/format/penpot_package.dart';
import 'package:punktir/geometry/combine.dart';
import 'package:punktir/model/path_data.dart';
import 'package:punktir/model/shape.dart';
import 'package:punktir/model/svg_path.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  Outline read(String d, {bool evenOdd = false}) =>
      Outline(loopsOf(parseSvgPath(d)), evenOdd: evenOdd);

  PathData combine(BoolKind kind, List<Outline> shapes) =>
      pathOfLoops(combineOutlines(shapes, kind));

  int count(PathData path, SegmentType type) =>
      path.segments.where((s) => s.type == type).length;

  group('Combining', () {
    test('neighbors with a common edge become one rectangle', () {
      final path = combine(BoolKind.union, [
        read('M0 0h50v40h-50z'),
        read('M50 0v40h50v-40z'),
      ]);
      expect(path.bounds, const Rect.fromLTWH(0, 0, 100, 40));
      expect(count(path, SegmentType.line), 3);
      expect(count(path, SegmentType.close), 1);
    });

    test(
      'a hole runs the other way round and is right with both fill rules',
      () {
        final path = combine(BoolKind.difference, [
          read('M0 0h100v100h-100z'),
          read('M20 20h20v20h-20z'),
        ]);
        expect(count(path, SegmentType.close), 2);
        for (final evenOdd in [false, true]) {
          final drawn = path.toPath(evenOdd: evenOdd);
          expect(drawn.contains(const Offset(30, 30)), isFalse);
          expect(drawn.contains(const Offset(10, 10)), isTrue);
        }
      },
    );

    test('without an overlap nothing remains of the intersection', () {
      final path = combine(BoolKind.intersection, [
        read('M0 0h9v9h-9z'),
        read('M20 0h9v9h-9z'),
      ]);
      expect(path.isEmpty, isTrue);
    });

    test('respects the fill rule of a path with a hole', () {
      const ring = 'M0 0h90v90h-90zM30 30h30v30h-30z';
      final other = read('M200 0h9v9h-9z');
      final open = combine(BoolKind.union, [
        read(ring, evenOdd: true),
        other,
      ]).toPath();
      final solid = combine(BoolKind.union, [read(ring), other]).toPath();
      expect(open.contains(const Offset(45, 45)), isFalse);
      expect(solid.contains(const Offset(45, 45)), isTrue);
    });

    test('split curves grow together again', () {
      // The rectangle disappears completely in the circle.
      const circle =
          'M50 0C77 0 100 23 100 50C100 77 77 100 50 100C23 100 0 77 0 50C0 23 23 0 50 0Z';
      final path = combine(BoolKind.union, [
        read(circle),
        read('M40 40h20v20h-20z'),
      ]);
      expect(count(path, SegmentType.curve), 4);
      expect(count(path, SegmentType.line), 0);
    });

    test('random shapes, checked at single points', () {
      final random = Random(7);
      double pick(double from, double to) =>
          from + random.nextDouble() * (to - from);
      for (var round = 0; round < 60; round++) {
        final inside = <bool Function(Offset p)>[];
        final near = <bool Function(Offset p)>[];
        final shapes = <Outline>[];
        for (var i = 0; i < 2 + random.nextInt(3); i++) {
          if (random.nextBool()) {
            final box = Rect.fromLTWH(
              pick(0, 60),
              pick(0, 60),
              pick(10, 60),
              pick(10, 60),
            );
            inside.add(box.contains);
            near.add(
              (p) =>
                  box.inflate(0.5).contains(p) && !box.deflate(0.5).contains(p),
            );
            shapes.add(
              read(
                'M${box.left} ${box.top}h${box.width}v${box.height}h${-box.width}z',
              ),
            );
          } else {
            final center = Offset(pick(20, 80), pick(20, 80));
            final radius = pick(8, 40);
            inside.add((p) => (p - center).distance < radius);
            near.add((p) => ((p - center).distance - radius).abs() < 0.5);
            shapes.add(
              read(
                'M${center.dx - radius} ${center.dy}'
                'a$radius $radius 0 0 1 ${2 * radius} 0a$radius $radius 0 0 1 ${-2 * radius} 0z',
              ),
            );
          }
        }
        for (final kind in BoolKind.values) {
          final path = combine(kind, shapes).toPath();
          for (var i = 0; i < 40; i++) {
            final p = Offset(pick(0, 120), pick(0, 120));
            if (near.any((test) => test(p))) continue;
            final hits = [for (final test in inside) test(p)];
            final expected = switch (kind) {
              BoolKind.union => hits.contains(true),
              BoolKind.intersection => !hits.contains(false),
              BoolKind.difference => hits.first && !hits.skip(1).contains(true),
              BoolKind.exclude => hits.where((hit) => hit).length.isOdd,
            };
            expect(
              path.contains(p),
              expected,
              reason: '${kind.name} $round at $p',
            );
          }
        }
      }
    });
  });

  group('On the page', () {
    late EditorController editor;

    Shape at(String id) => editor.page![id]!;

    bool filled(String id, Offset p) => at(id).pathData!.toPath().contains(p);

    setUp(() {
      editor = EditorController()
        ..open(
          PenpotPackage.decode(File('assets/demo.penpot').readAsBytesSync()),
        );
      final root = editor.page!.root;
      for (final (id, tool, rect, color) in const [
        ('a', EditorTool.rect, Rect.fromLTWH(2000, 0, 100, 100), '#111111'),
        ('b', EditorTool.ellipse, Rect.fromLTWH(2050, 0, 100, 100), '#222222'),
      ]) {
        editor.insert(
          id,
          createShape(id: id, tool: tool, rect: rect, parent: root).patched({
            'fills': [
              {'fillColor': color, 'fillOpacity': 1},
            ],
          }),
          root.id,
        );
      }
      editor.select(['a', 'b']);
    });

    String combined(BoolKind kind) {
      expect(editor.combineSelection(kind), isNull);
      return editor.selection.single;
    }

    test(
      'the look comes from the bottom when subtracting, otherwise from the top',
      () {
        final id = combined(BoolKind.difference);
        expect(at(id).name, 'Difference');
        expect(at(id).children, ['a', 'b']);
        expect(asJsonList(at(id).json['fills']).single['fillColor'], '#111111');
        editor
          ..undo()
          ..select(['a', 'b']);
        final union = combined(BoolKind.union);
        expect(
          asJsonList(at(union).json['fills']).single['fillColor'],
          '#222222',
        );
        expect(at(union).bounds, const Rect.fromLTWH(2000, 0, 150, 100));
      },
    );

    test('follows every change to the parts', () {
      final id = combined(BoolKind.difference);
      expect(at(id).bounds.right, closeTo(2075, 40));
      expect(filled(id, const Offset(2090, 50)), isFalse);
      editor
        ..select(['b'])
        ..moveSelectionBy(const Offset(200, 0));
      expect(filled(id, const Offset(2090, 50)), isTrue);
      expect(at(id).bounds, const Rect.fromLTWH(2000, 0, 100, 100));
      editor.undo();
      editor.setHidden(at('b'), true);
      expect(filled(id, const Offset(2090, 50)), isTrue);
    });

    test('moved as a whole, the path stays the same', () {
      final id = combined(BoolKind.union);
      final before = at(id).pathData!.segments;
      editor.moveSelectionBy(const Offset(30, 40));
      final after = at(id).pathData!.segments;
      expect(after, hasLength(before.length));
      expect(after.first.x, before.first.x + 30);
      expect(at('a').bounds.topLeft, const Offset(2030, 40));
    });

    test('the same kind once more turns it back into a group', () {
      final id = combined(BoolKind.union);
      editor.combineSelection(BoolKind.exclude);
      expect(editor.selectedBool, BoolKind.exclude);
      expect(filled(id, const Offset(2075, 50)), isFalse);
      editor.combineSelection(BoolKind.exclude);
      expect(at(id).type, ShapeType.group);
      expect(at(id).json.containsKey('content'), isFalse);
      editor.combineSelection(BoolKind.intersection);
      expect(at(id).type, ShapeType.boolean);
      expect(filled(id, const Offset(2075, 50)), isTrue);
      expect(filled(id, const Offset(2010, 50)), isFalse);
    });

    test('without parts the shape disappears', () {
      final id = combined(BoolKind.union);
      editor
        ..select(['a', 'b'])
        ..deleteSelection();
      expect(editor.page![id], isNull);
      editor.undo();
      expect(at(id).children, ['a', 'b']);
    });

    test('takes no boards and texts', () {
      final root = editor.page!.root;
      editor.insert(
        'c',
        createShape(
          id: 'c',
          tool: EditorTool.board,
          rect: const Rect.fromLTWH(2200, 0, 50, 50),
          parent: root,
        ),
        root.id,
      );
      editor.select(['a', 'c']);
      expect(
        editor.combineSelection(BoolKind.union),
        contains('contains a board'),
      );
      expect(at('a').parentId, root.id);
    });

    test('converting to a path keeps outline and look', () {
      final id = combined(BoolKind.difference);
      final bounds = at(id).bounds;
      expect(editor.flattenSelection(), isNull);
      expect(at(id).type, ShapeType.path);
      expect(at(id).bounds, bounds);
      expect(editor.page!['a'], isNull);
      expect(asJsonList(at(id).json['fills']).single['fillColor'], '#111111');
      expect(filled(id, const Offset(2090, 50)), isFalse);
    });
  });
}
