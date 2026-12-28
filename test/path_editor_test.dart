import 'dart:io';
import 'dart:math' as math;
import 'dart:ui';

import 'package:flutter_test/flutter_test.dart';
import 'package:punktir/editor/arrange.dart';
import 'package:punktir/editor/editor_controller.dart';
import 'package:punktir/editor/node_path.dart';
import 'package:punktir/editor/node_tools.dart';
import 'package:punktir/editor/path_editor.dart';
import 'package:punktir/editor/shape_factory.dart';
import 'package:punktir/format/penpot_clipboard.dart';
import 'package:punktir/format/penpot_package.dart';
import 'package:punktir/model/path_data.dart';
import 'package:punktir/model/shape.dart';
import 'package:punktir/model/svg_path.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  NodePath read(String d) => NodePath.of(parseSvgPath(d));

  /// Points along the path, to compare two paths.
  List<Offset> samples(NodePath path) => [
    for (final part in path.parts)
      for (var i = 0; i < part.segmentCount; i++)
        for (var t = 0; t < 8; t++) part.segment(i).at(t / 8),
  ];

  void expectOn(NodePath path, Offset p, {double within = 0.01}) =>
      expect(path.segmentAt(p, within), isNotNull, reason: '$p is off');

  NodeRef ref(int node, [int part = 0]) => (part: part, node: node);

  group('NodePath', () {
    test('recognizes closed lines, even without a Z at the end', () {
      expect(read('M0 0L10 0L10 10Z').parts.single.closed, isTrue);
      final loop = read('M0 0C5 -5 5 -5 10 0C5 5 5 5 3 3L0 0');
      expect(loop.parts.single.closed, isTrue);
      expect(loop.parts.single.nodes, hasLength(3));
      expect(read('M0 0L10 0L10 10').parts.single.closed, isFalse);
      expect(read('M0 0L9 0M20 0L30 0L30 9Z').parts, hasLength(2));
    });

    test('writes the same path back', () {
      const d = 'M0.0,0.0L10.0,0.0C15.0,0.0,20.0,5.0,20.0,10.0L0.0,10.0Z';
      expect(
        read(read(d).toPath().toJson() as String).toPath().toJson(),
        read(d).toPath().toJson(),
      );
      expect(read(d).toPath().segments, hasLength(5));
    });

    test(
      'inserting a point does not change the shape, deleting reverts it',
      () {
        final path = read('M0 0C0 40 100 40 100 0L50 -50');
        final (split, added) = path.withSplit((from: ref(0), t: 0.3));
        expect(added, ref(1));
        expect(split.parts.single.nodes, hasLength(4));
        for (final p in samples(split)) {
          expectOn(path, p);
        }
        final back = split.without({added}).parts.single.nodes;
        expect(back, hasLength(3));
        expect((back[0].after! - const Offset(0, 40)).distance, lessThan(1e-6));
        expect(
          (back[1].before! - const Offset(100, 40)).distance,
          lessThan(1e-6),
        );
      },
    );

    test('deletes points across the start', () {
      final square = read('M0 0L10 0L10 10L0 10Z');
      final rest = square.without({ref(0)}).parts.single;
      expect(rest.closed, isTrue);
      expect(
        [for (final n in rest.nodes) n.at],
        const [Offset(10, 0), Offset(10, 10), Offset(0, 10)],
      );
      expect(square.without({ref(0), ref(1), ref(2)}).isEmpty, isTrue);
      expect(square.without({ref(0), ref(1)}).parts.single.closed, isFalse);
    });

    test('handles rotate together as long as they form a line', () {
      final path = read('M0 0C0 0 40 20 50 0C60 -20 100 0 100 0');
      final at = (node: ref(1), after: true);
      final moved = path.withHandle(at, const Offset(50, 30))[ref(1)];
      // The other one keeps its length.
      final length = const Offset(10, 20).distance;
      expect(moved.before!.dx, closeTo(50, 1e-9));
      expect(moved.before!.dy, closeTo(-length, 1e-9));
      PathNode dragged(HandleType type) =>
          path.withHandle(at, const Offset(50, 30), type)[ref(1)];
      expect(
        dragged(HandleType.independent).before,
        const Offset(40, 20),
      );
      expect(dragged(HandleType.mirror).before, const Offset(50, -30));
    });

    test('the behavior of the handles', () {
      final path = read('M0 0C0 0 40 20 50 0C60 -20 100 0 100 0');
      expect(path[ref(1)].handleType, HandleType.mirror);
      final longer = path.withHandle(
        (node: ref(1), after: true),
        const Offset(70, -40),
      );
      expect(longer[ref(1)].handleType, HandleType.aligned);
      final bent = path.withHandle(
        (node: ref(1), after: true),
        const Offset(50, 30),
        HandleType.independent,
      );
      expect(bent[ref(1)].handleType, HandleType.independent);
      // The arriving handle leads, unless the other one is named.
      expect(
        bent.typed({ref(1)}, HandleType.mirror)[ref(1)].after,
        const Offset(60, -20),
      );
      expect(
        bent
            .typed(
              {ref(1)},
              HandleType.mirror,
              lead: (node: ref(1), after: true),
            )[ref(1)]
            .before,
        const Offset(50, -30),
      );
      // A single handle gets the second one back.
      final single = path
          .withoutHandle((node: ref(1), after: true))
          .typed({ref(1)}, HandleType.aligned)[ref(1)];
      expect(single.after, const Offset(60, -20));
    });

    test('pull out handles, each on its side', () {
      final corner = read('M0 0L50 0L100 0');
      final right = corner.pulled(ref(1), const Offset(60, 10))[ref(1)];
      expect(right.after, const Offset(60, 10));
      expect(right.before, const Offset(40, -10));
      final left = corner.pulled(ref(1), const Offset(40, 10))[ref(1)];
      expect(left.before, const Offset(40, 10));
      expect(left.after, const Offset(60, -10));
      final end = corner.pulled(ref(2), const Offset(100, 30))[ref(2)];
      expect((end.before, end.after), (const Offset(100, 30), null));
    });

    test('bend and straighten lines', () {
      final line = read('M0 0L90 0');
      const target = Offset(45, 30);
      final bent = line.bent((from: ref(0), t: 0.5), target);
      expect((bent.segment(ref(0)).at(0.5) - target).distance, lessThan(1e-9));
      final again = bent.bent((from: ref(0), t: 0.25), const Offset(10, 40));
      expect(
        (again.segment(ref(0)).at(0.25) - const Offset(10, 40)).distance,
        lessThan(1e-9),
      );
      final bow = line.toggledSegment(ref(0));
      expect(bow[ref(0)].after, const Offset(30, 22.5));
      expect(bow[ref(1)].before, const Offset(60, 22.5));
      expect(bow.toggledSegment(ref(0)).segment(ref(0)).isLine, isTrue);
    });

    test('take out lines and points without closing the gap', () {
      final square = read('M0 0L10 0L10 10L0 10Z');
      final open = square.opened({ref(1)}).parts.single;
      expect(open.closed, isFalse);
      expect(open.nodes.first.at, const Offset(10, 10));
      expect(open.nodes.last.at, const Offset(10, 0));
      final torn = square.torn({ref(0)}).parts.single;
      expect(torn.closed, isFalse);
      expect(torn.nodes, hasLength(3));
      expect(square.torn(square.refs.toSet()).isEmpty, isTrue);
    });

    test('flip, align and distribute', () {
      final path = read('M0 0L10 20L70 40L100 100');
      final all = path.refs.toSet();
      Iterable<double> xs(NodePath path) => [
        for (final ref in path.refs) path[ref].at.dx,
      ];
      expect(xs(path.flipped(all, horizontal: true)), [100, 90, 30, 0]);
      expect(xs(path.aligned(all, AlignEdge.right)), [100, 100, 100, 100]);
      expect(xs(path.aligned(all, AlignEdge.center)), [50, 50, 50, 50]);
      final spread = path.distributed(all, horizontal: true);
      expect(
        [for (final x in xs(spread)) x.round()],
        [0, 33, 67, 100],
      );
      expect(spread[ref(1)].at.dy, 20);
    });

    test('what lies on top of each other becomes one point', () {
      // The open end ends up on the start.
      final open = read('M0 0L10 0L10 10L5 5');
      final moved = open.moved({ref(3)}, const Offset(-5, -5));
      final closed = moved.withoutTwins([Offset.zero]).parts.single;
      expect(closed.closed, isTrue);
      expect(closed.nodes, hasLength(3));
    });

    test('rounds between the neighbors and back to a corner', () {
      final round = read('M0 0L30 0L30 30').toCurves({ref(1)})[ref(1)];
      final a = round.before! - round.at;
      final b = round.after! - round.at;
      expect((a + b).distance, lessThan(1e-9));
      expect(a.distance, closeTo(10, 1e-9));
      expect(a.dx, closeTo(-math.sqrt(50), 1e-9));
      expect(
        read(
          'M0 0C9 9 9 9 30 0',
        ).toCorners({ref(0), ref(1)}).toPath().segments.last.type,
        SegmentType.line,
      );
    });

    test('joins ends and separates them again', () {
      final two = read('M0 0L10 0M10 20L0 20');
      final one = two.joined(ref(1), ref(0, 1));
      expect(
        [for (final n in one.parts.single.nodes) n.at],
        const [Offset(0, 0), Offset(10, 0), Offset(10, 20), Offset(0, 20)],
      );
      final loop = one.joined(ref(0), ref(3));
      expect(loop.parts.single.closed, isTrue);
      final open = loop.separated(ref(2), const Offset(1, 1)).parts.single;
      expect(open.closed, isFalse);
      expect(open.nodes, hasLength(5));
      expect(open.nodes.first.at, const Offset(11, 21));
      expect(open.nodes.last.at, const Offset(10, 20));
    });
  });

  group('Several points', () {
    String written(NodePath path) => path.toPath().toJson() as String;

    test('two neighbors become one', () {
      final (path, at) = read(
        'M0 0L10 0L20 0L20 20L0 20Z',
      ).merged({ref(1), ref(2)});
      expect(at, const Offset(15, 0));
      expect(written(path), written(read('M0 0L15 0L20 20L0 20Z')));
    });

    test('across the start too, and with handles', () {
      final (path, _) = read(
        'M0 0C0 10 10 20 20 20L40 20C50 20 50 10 40 0Z',
      ).merged({ref(0), ref(3)});
      final nodes = path.parts.single.nodes;
      expect(path.parts.single.closed, isTrue);
      expect(nodes, hasLength(3));
      final merged = nodes.singleWhere((n) => n.at == const Offset(20, 0));
      // The handles move with their point.
      expect(merged.after, const Offset(20, 10));
      expect(merged.before, const Offset(30, 10));
    });

    test('ends of two parts become one line, ends of one part close it', () {
      final (joined, _) = read(
        'M0 0L10 0M12 0L20 10',
      ).merged({ref(1), ref(0, 1)});
      expect(written(joined), written(read('M0 0L11 0L20 10')));
      final (closed, _) = read('M0 0L10 10L2 0').merged({ref(0), ref(2)});
      // There and back on the same line stays a line.
      expect(written(closed), written(read('M1 0L10 10')));
      final (triangle, _) = read(
        'M0 0L10 10L20 10L2 0',
      ).merged({ref(0), ref(3)});
      expect(triangle.parts.single.closed, isTrue);
      expect(triangle.parts.single.nodes, hasLength(3));
    });

    test('opposite corners leave no double line behind', () {
      final (path, at) = read('M0 0L10 0L10 10L0 10Z').merged({ref(0), ref(2)});
      expect(at, const Offset(5, 5));
      expect(path.parts, hasLength(1));
      expect(path.parts.single.closed, isFalse);
      expect([
        for (final node in path.parts.single.nodes) node.at,
      ], unorderedEquals(const [Offset(10, 0), Offset(5, 5), Offset(0, 10)]));
      expect(
        read('M0 0L9 0L9 9Z').merged({ref(0), ref(1), ref(2)}).$1.isEmpty,
        isTrue,
      );
    });

    test('joins everything that is not joined yet', () {
      final square = read('M0 0L10 0L10 10L0 10Z');
      final cross = square.connected({ref(0), ref(1), ref(2), ref(3)});
      expect(cross.parts, hasLength(3));
      expect(identical(square.connected({ref(0), ref(1)}), square), isTrue);
      // At an open end the line continues.
      final open = read('M0 0L10 0L10 10');
      expect(
        written(open.connected({ref(0), ref(2)})),
        written(read('M0 0L10 0L10 10Z')),
      );
      expect(
        written(
          read('M0 0L10 0M30 0L30 10L30 20').connected({ref(1), ref(1, 1)}),
        ),
        written(read('M0 0L10 0L30 10M30 0L30 10L30 20')),
      );
    });

    test('separates out lines between selected points', () {
      final path = read('M0 0L10 0L10 10L0 10Z');
      expect(path.hasSegmentsIn({ref(0), ref(2)}), isFalse);
      expect(path.hasSegmentsIn({ref(3), ref(0)}), isTrue);
      final open = path.withoutSegments({ref(3), ref(0)});
      expect(open.parts.single.closed, isFalse);
      expect(open.parts.single.nodes, hasLength(4));
      expect(
        path.withoutSegments({ref(1), ref(2), ref(3)}).parts,
        hasLength(1),
      );
      expect(
        written(path.withoutSegments({for (var i = 0; i < 4; i++) ref(i)})),
        isEmpty,
      );
    });

    test('takes out lines and duplicates points', () {
      final path = read('M0 0L10 0L10 10L0 10Z');
      expect(
        written(path.extracted({ref(1), ref(2), ref(0)})),
        written(read('M0 0L10 0L10 10')),
      );
      expect(path.extracted({ref(0), ref(2)}).isEmpty, isTrue);
      expect(
        path
            .extracted({for (var i = 0; i < 4; i++) ref(i)})
            .parts
            .single
            .closed,
        isTrue,
      );
      final (twice, added) = path.duplicated({
        ref(0),
        ref(1),
      }, const Offset(3, 4));
      expect(added, {ref(0, 1), ref(1, 1)});
      expect(twice[ref(0, 1)].at, const Offset(3, 4));
      // A single point stays connected to its neighbors.
      final (tied, copy) = path.duplicated({ref(2)}, const Offset(5, 5));
      expect(copy, {ref(1, 1)});
      expect(
        [for (final node in tied.parts.last.nodes) node.at],
        const [Offset(10, 0), Offset(15, 15), Offset(0, 10)],
      );
    });
  });

  group('Drawing', () {
    late EditorController editor;
    PathEditor pen() => editor.paths;
    Shape shape() => editor.selectedShapes.single;

    void click(Offset at, {Offset? drag, bool fixedAngle = false}) {
      pen().penDown(at, reach: 5, fixedAngle: fixedAngle);
      if (drag != null) pen().penDrag(drag);
      pen().penUp();
    }

    setUp(() {
      editor = EditorController()
        ..open(
          PenpotPackage.decode(File('assets/demo.penpot').readAsBytesSync()),
        )
        ..tool = EditorTool.path;
    });

    test('point by point, each is one step', () {
      final count = editor.page!.objects.length;
      click(const Offset(2000, 0));
      expect(editor.page!.objects, hasLength(count));
      expect(editor.canUndo, isFalse);
      click(const Offset(2100, 0));
      click(const Offset(2100, 50));
      expect(editor.page!.objects, hasLength(count + 1));
      expect(shape().type, ShapeType.path);
      expect(shape().bounds, const Rect.fromLTWH(2000, 0, 100, 50));
      expect(shape().parentId, editor.page!.root.id);

      editor.undo();
      expect(shape().bounds.width, 100);
      expect(pen().path.parts.single.nodes, hasLength(2));
      editor.undo();
      expect(editor.page!.objects, hasLength(count));
      expect(pen().isActive, isFalse);
    });

    test('after undo it continues at the last point', () {
      click(const Offset(2000, 0));
      click(const Offset(2100, 0));
      click(const Offset(2100, 50));
      editor.undo();
      click(const Offset(2050, 80));
      expect(
        [for (final n in pen().path.parts.single.nodes) n.at],
        const [Offset(2000, 0), Offset(2100, 0), Offset(2050, 80)],
      );
    });

    test('at the start the line closes', () {
      click(const Offset(2000, 0));
      click(const Offset(2100, 0));
      click(const Offset(2100, 100));
      click(const Offset(2002, 1));
      expect(pen().path.parts.single.closed, isTrue);
      expect(pen().path.parts.single.nodes, hasLength(3));
      expect(pen().tip, isNull);
      // The next click starts a new part in the same path.
      click(const Offset(2050, 20));
      click(const Offset(2070, 20));
      expect(pen().path.parts, hasLength(2));
    });

    test('dragging pulls out handles on both sides', () {
      click(const Offset(2000, 0));
      click(const Offset(2100, 0), drag: const Offset(2120, 30));
      expect(
        pen().path.parts.single.nodes.last.before,
        const Offset(2080, -30),
      );
      // The line to the pointer follows the handle, and so does the next one.
      pen().hoverAt(const Offset(2200, 0));
      expect(pen().preview!.c1, const Offset(2120, 30));
      click(const Offset(2200, 0));
      expect(pen().path[ref(1)].after, const Offset(2120, 30));
      expect(pen().tipHandle, isNull);
    });

    test('with Shift in steps of 15 degrees', () {
      click(const Offset(2000, 0));
      click(const Offset(2100, 4), fixedAngle: true);
      expect(shape().bounds.height, lessThan(0.02));
    });

    test('in a layout, the path only lines up at the end', () {
      final board = createShape(
        id: 'board',
        tool: EditorTool.board,
        rect: const Rect.fromLTWH(3000, 0, 400, 200),
        parent: editor.page!.root,
      );
      editor
        ..insert('Board', board, editor.page!.root.id)
        ..select(['board'])
        ..tool = EditorTool.select
        ..toggleLayout()
        ..tool = EditorTool.path;
      click(const Offset(3100, 100));
      click(const Offset(3150, 100));
      click(const Offset(3150, 150));
      final id = shape().id;
      expect(shape().bounds, const Rect.fromLTWH(3100, 100, 50, 50));
      pen().leave();
      expect(editor.page![id]!.bounds.topLeft, const Offset(3000, 0));
      expect(editor.page![id]!.isAbsolute, isFalse);
      // Lining up belongs to the last point.
      editor.undo();
      expect(
        editor.page![id]!.bounds,
        const Rect.fromLTRB(3100, 100, 3150, 100.01),
      );
    });
  });

  group('Editing', () {
    late EditorController editor;
    PathEditor paths() => editor.paths;

    setUp(() {
      editor = EditorController()
        ..open(
          PenpotPackage.decode(File('assets/demo.penpot').readAsBytesSync()),
        );
      editor.insert(
        'Path',
        createPath(
          id: 'path',
          d: 'M0 0L100 0L100 100Z',
          origin: const Offset(2000, 0),
          parent: editor.page!.root,
        )!,
        editor.page!.root.id,
      );
      editor
        ..select(['path'])
        ..enterSelection();
    });

    test('dragging points updates the rectangle', () {
      expect(paths().shapeId, 'path');
      paths().select({ref(2)});
      editor.beginInteraction();
      paths().dragNodes(const Offset(20, 50));
      paths().dragNodes(const Offset(0, 100));
      editor.commitInteraction('Move nodes');
      expect(
        editor.page!['path']!.bounds,
        const Rect.fromLTWH(2000, 0, 100, 200),
      );
      editor.undo();
      expect(
        editor.page!['path']!.bounds,
        const Rect.fromLTWH(2000, 0, 100, 100),
      );
    });

    test('finds handles before points before lines', () {
      expect(paths().hitAt(const Offset(2100, 2), 5), isA<NodeHit>());
      expect(paths().hitAt(const Offset(2050, 2), 5), isA<SegmentHit>());
      expect(paths().hitAt(const Offset(2020, 90), 5), isNull);
      paths()
        ..select({ref(1)})
        ..toCurves();
      final handle = paths().path[ref(1)].after!;
      expect(paths().hitAt(handle, 5), isA<HandleHit>());
      // They are visible without a selection too.
      paths().select(const {});
      expect(paths().hitAt(handle, 1), isA<HandleHit>());
    });

    void drag(void Function() move, {double drop = 0}) {
      editor.beginInteraction();
      move();
      if (drop > 0) paths().dropNodes(drop);
      editor.commitInteraction('Drag');
    }

    test('select and delete points, lines and handles', () {
      final line = SegmentHit((from: ref(0), t: 0.4));
      paths().pick(line);
      expect(paths().nodes, isEmpty);
      expect(paths().selection.segments, {ref(0)});
      paths().pick(NodeHit(ref(2)), adds: true);
      expect(paths().selection.segments, {ref(0)});
      expect(paths().nodes, {ref(2)});
      paths().pick(NodeHit(ref(2)), adds: true);
      expect(paths().nodes, isEmpty);
      // A line can be taken out, the path is open afterwards.
      expect(paths().deleteNodes(), isNull);
      expect(paths().path.parts.single.closed, isFalse);
      expect(paths().path.refs, hasLength(3));
      editor.undo();
      // With Shift, the lines at the point are removed.
      paths().select({ref(0)});
      paths().deleteNodes(tears: true);
      expect(paths().path.refs, hasLength(2));
      editor.undo();

      paths()
        ..select({ref(1)})
        ..toCurves();
      final handle = (node: ref(1), after: true);
      paths()
        ..pick(HandleHit(handle))
        ..deleteNodes();
      expect(paths().path[ref(1)].after, isNull);
      expect(paths().path[ref(1)].before, isNotNull);
      expect(paths().selection.handles, isEmpty);
    });

    test('a rectangle takes points, otherwise lines, otherwise handles', () {
      final paths = editor.paths
        ..selectWithin(const Rect.fromLTRB(1990, -10, 2110, 10));
      expect(paths.nodes, {ref(0), ref(1)});
      final before = paths.selection;
      paths.selectWithin(const Rect.fromLTRB(2040, -10, 2060, 10));
      expect(paths.nodes, isEmpty);
      expect(paths.selection.segments, {ref(0)});
      paths.selectWithin(
        const Rect.fromLTRB(1990, -10, 2010, 10),
        base: before,
        removes: true,
      );
      expect(paths.nodes, {ref(1)});
    });

    test('points snap to others and merge there', () {
      paths().select({ref(2)});
      // At the same height as the first point.
      drag(() => paths().dragNodes(const Offset(20, -96), reach: 5));
      expect(paths().path[ref(2)].at, const Offset(2120, 0));
      editor.undo();
      paths().toggleSnapping();
      drag(() => paths().dragNodes(const Offset(20, -96), reach: 5));
      expect(paths().path[ref(2)].at, const Offset(2120, 4));
      editor.undo();
      drag(() => paths().dragNodes(const Offset(3, -97), reach: 5), drop: 5);
      expect(paths().path.refs, hasLength(2));
      expect(paths().nodes, hasLength(1));
      editor.undo();
      expect(paths().path.refs, hasLength(3));
    });

    test('handles follow the behavior that applies to the point', () {
      paths()
        ..toggleSnapping()
        ..select({ref(1)})
        ..toCurves()
        ..setHandleType(HandleType.independent);
      expect(paths().handleTypes, {HandleType.independent});
      final handle = (node: ref(1), after: true);
      final before = paths().path[ref(1)].before;
      drag(() => paths().dragHandle(handle, const Offset(2150, 50)));
      expect(paths().path[ref(1)].before, before);
      // The handle dragged last stays in place.
      paths().setHandleType(HandleType.mirror);
      expect(paths().path[ref(1)].after, const Offset(2150, 50));
      expect(paths().path[ref(1)].before, const Offset(2050, -50));
      drag(() => paths().dragHandle(handle, const Offset(2130, 0)));
      expect(paths().path[ref(1)].before, const Offset(2070, 0));
      // What is currently held comes first.
      drag(
        () => paths().dragHandle(
          handle,
          const Offset(2100, 60),
          type: HandleType.aligned,
        ),
      );
      expect(paths().path[ref(1)].before, const Offset(2100, -30));
      // If a point is added, it stays with its point.
      paths().insertAt((from: ref(0), t: 0.5));
      paths().select({ref(2)});
      expect(paths().path[ref(2)].at, const Offset(2100, 0));
      drag(
        () => paths().dragHandle((
          node: ref(2),
          after: true,
        ), const Offset(2100, 90)),
      );
      expect(paths().path[ref(2)].before, const Offset(2100, -90));
    });

    test('read and set the position', () {
      expect(paths().position, isNull);
      paths().select({ref(0), ref(1)});
      expect(paths().position, (x: null, y: 0.0));
      paths().moveTo(y: 30);
      expect(paths().path[ref(0)].at, const Offset(2000, 30));
      expect(paths().path[ref(1)].at, const Offset(2100, 30));
      // A line moves as a whole.
      paths()
        ..pick(SegmentHit((from: ref(1), t: 0.5)))
        ..moveTo(x: 2200);
      expect(paths().path[ref(1)].at, const Offset(2200, 30));
      expect(paths().path[ref(2)].at, const Offset(2200, 100));
    });

    test('with the pen it continues at the selected point', () {
      void click(Offset at) => paths()
        ..penDown(at, reach: 5)
        ..penUp();
      paths().select({ref(1)});
      editor.tool = EditorTool.path;
      click(const Offset(2100, -80));
      // In the middle of the path, a new line starts there.
      expect(paths().path.parts, hasLength(2));
      expect(paths().path.parts.last.nodes.first.at, const Offset(2100, 0));
      editor.tool = EditorTool.select;
      paths().select({ref(1, 1)});
      editor.tool = EditorTool.path;
      click(const Offset(2180, -80));
      expect(paths().path.parts.last.nodes, hasLength(3));
    });

    test('without points no path remains either', () {
      paths().selectAll();
      expect(paths().deleteNodes(), isNull);
      expect(editor.page!['path'], isNull);
      expect(paths().isActive, isFalse);
      editor.undo();
      expect(editor.page!['path'], isNotNull);
    });

    test('merge, copy and paste points', () {
      final id = editor.selection.single;
      final paths = editor.paths..start(id);
      final before = paths.path.refs.length;
      final [a, c, ...] = paths.path.refs.toList();
      paths.select({a});
      expect(paths.canCopy, isFalse);
      expect(paths.canMerge, isFalse);
      paths.select({a, c});
      expect(paths.canCopy, isTrue);
      paths.copy();
      final text = paths.clipboardText!;
      expect(isPenpotNodes(text), isTrue);
      final content = readPenpotNodes(text);
      expect(NodePath.of(content).parts.single.nodes, hasLength(2));

      // At the same position the copy moves aside.
      paths.paste(content, at: null);
      expect(paths.path.refs, hasLength(before + 2));
      expect(paths.nodes, hasLength(2));
      expect(
        (paths.path[paths.nodes.first].at - paths.path[a].at).distance,
        greaterThan(5),
      );
      paths.paste(content, at: const Offset(500, 600));
      expect(paths.path.refs, hasLength(before + 4));
      editor
        ..undo()
        ..undo();
      expect(paths.path.refs, hasLength(before));

      paths
        ..select({a, c})
        ..merge();
      expect(paths.path.refs, hasLength(before - 1));
      expect(paths.nodes, hasLength(1));
      paths.duplicate(const Offset(10, 10));
      expect(paths.path.parts, hasLength(2));
      paths.stop();

      // Without an open path a new one is created.
      paths.insertAsShape(content, const Offset(2000, 2000));
      final shape = editor.selectedShapes.single;
      expect(shape.id, isNot(id));
      expect(shape.type, ShapeType.path);
      expect(
        (shape.selrect.center - const Offset(2000, 2000)).distance,
        lessThan(1),
      );
    });

    test('a different selection ends the editing', () {
      editor.select(const []);
      expect(paths().isActive, isFalse);
    });
  });

  test('curve: smooth with few points, close to the original', () {
    final drawn = [
      for (var i = 0; i <= 200; i++)
        Offset(
          i.toDouble(),
          40 * math.sin(i / 200 * 2 * math.pi) + (i.isEven ? 0.2 : -0.2),
        ),
    ];
    final path = NodePath.of(PathEditor.smooth(drawn, tolerance: 1)!);
    expect(path.parts.single.nodes.length, lessThan(8));
    for (final p in drawn) {
      expectOn(path, p, within: 1.2);
    }
    final circle = [
      for (var i = 0; i <= 60; i++)
        Offset.fromDirection(i / 60 * 2 * math.pi, 50),
    ];
    expect(
      NodePath.of(PathEditor.smooth(circle, tolerance: 1)!).parts.single.closed,
      isTrue,
    );
  });
}
