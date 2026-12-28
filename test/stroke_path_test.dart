import 'dart:io';
import 'dart:math';
import 'dart:ui';

import 'package:flutter_test/flutter_test.dart';
import 'package:punktir/editor/editor_controller.dart';
import 'package:punktir/editor/outline.dart';
import 'package:punktir/editor/shape_factory.dart';
import 'package:punktir/format/json_utils.dart';
import 'package:punktir/format/penpot_package.dart';
import 'package:punktir/geometry/edge.dart';
import 'package:punktir/geometry/stroke_outline.dart';
import 'package:punktir/model/path_data.dart';
import 'package:punktir/model/shape.dart';
import 'package:punktir/model/svg_path.dart';
import 'package:punktir/render/image_store.dart';
import 'package:punktir/render/shape_painter.dart';

import 'component_checks.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  Contour contour(String d) => contoursOf(parseSvgPath(d)).single;

  PathData outline(
    String d,
    double width, {
    StrokeJoin join = StrokeJoin.miter,
    StrokeCap cap = StrokeCap.butt,
  }) => pathOfLoops(
    unite([
      for (final part in contoursOf(parseSvgPath(d)))
        ...strokeOutline(part, width, join: join, cap: cap),
    ]),
  );

  int nodes(PathData path) =>
      path.segments.where((s) => s.type != SegmentType.close).length;

  group('Edge of a line', () {
    test('a straight line becomes a rectangle', () {
      final path = outline('M0 0h40', 10);
      expect(path.bounds, const Rect.fromLTRB(0, -5, 40, 5));
      expect(nodes(path), 4);
      expect(
        outline('M0 0h40', 10, cap: StrokeCap.square).bounds,
        const Rect.fromLTRB(-5, -5, 45, 5),
      );
      expect(nodes(outline('M0 0h40', 10, cap: StrokeCap.square)), 4);
      final round = outline('M0 0h40', 10, cap: StrokeCap.round);
      expect(round.bounds.left, closeTo(-5, 1e-3));
      expect(round.toPath().contains(const Offset(-4, 4)), isFalse);
    });

    test('a rectangle gets four corners each outside and inside', () {
      final path = outline('M0 0h40v30h-40z', 10);
      expect(path.bounds, const Rect.fromLTRB(-5, -5, 45, 35));
      expect(nodes(path), 8);
      for (final evenOdd in [false, true]) {
        final drawn = path.toPath(evenOdd: evenOdd);
        expect(drawn.contains(const Offset(20, 15)), isFalse);
        expect(drawn.contains(const Offset(-4.9, -4.9)), isTrue);
        expect(drawn.contains(const Offset(4.9, 15)), isTrue);
        expect(drawn.contains(const Offset(5.1, 15)), isFalse);
      }
      // Completely filled if the line is wider than the rectangle.
      final thick = outline('M0 0h40v30h-40z', 40);
      expect(nodes(thick), 4);
    });

    test('corners are sharp, round or cut off', () {
      const corner = 'M0 0h40v40';
      bool reaches(StrokeJoin join, Offset p) =>
          outline(corner, 10, join: join).toPath().contains(p);
      expect(reaches(StrokeJoin.miter, const Offset(44.8, -4.8)), isTrue);
      expect(reaches(StrokeJoin.round, const Offset(44.8, -4.8)), isFalse);
      expect(reaches(StrokeJoin.round, const Offset(43.4, -3.4)), isTrue);
      expect(reaches(StrokeJoin.bevel, const Offset(43.4, -3.4)), isFalse);
      expect(reaches(StrokeJoin.bevel, const Offset(42.4, -2.4)), isTrue);
      // SVG cuts off very sharp corners too.
      final sharp = outline('M0 0h40l-40 5', 10);
      expect(sharp.bounds.right, lessThan(46));
    });

    test('a circle stays round with few points', () {
      final path = pathOfLoops(
        unite(
          strokeOutline(
            Contour(
              circleOutline(const Offset(50, 50), 40).loops.single,
              closed: true,
            ),
            20,
          ),
        ),
      );
      expect(nodes(path), 10);
      expect(path.bounds.left, closeTo(0, 0.01));
      final drawn = path.toPath();
      for (var i = 0; i < 90; i++) {
        final d = Offset.fromDirection(i * pi / 45);
        for (final (r, inside) in const [
          (29.95, false),
          (30.05, true),
          (49.95, true),
          (50.05, false),
        ]) {
          expect(drawn.contains(const Offset(50, 50) + d * r), inside);
        }
      }
    });

    test('dashes and dots sit at equal distances', () {
      final line = contour('M0 0h30v30');
      final dashes = dashesOf(line, const [20, 10])!;
      expect(dashes, hasLength(2));
      expect(dashes.first.edges.single.b, const Offset(20, 0));
      expect(dashes.last.edges.single.a, const Offset(30, 0));
      expect(dashes.last.edges.single.b, const Offset(30, 20));
      expect(dashesOf(line, const [40, 40])!.single.edges, hasLength(2));
      expect(dotsOf(line, 15), const [
        Offset(0, 0),
        Offset(15, 0),
        Offset(30, 0),
        Offset(30, 15),
      ]);
      // On a curve the length counts, not the parameter.
      final arc = contour('M0 0C0 0 30 100 100 100');
      final dots = dotsOf(arc, 10)!;
      for (var i = 1; i < dots.length; i++) {
        expect((dots[i] - dots[i - 1]).distance, closeTo(10, 0.1));
      }
      expect(dotsOf(line, 0.001), isNull);
      expect(dashesOf(line, const [0.001, 0.001]), isNull);
    });

    test('has exactly the right distance for random curves', () {
      // With round corners and ends, the area is everything at most half the
      // width away from the line.
      final random = Random(7);
      final wrong = <String>[];
      Offset point() =>
          Offset(random.nextDouble() * 100, random.nextDouble() * 100);
      for (var round = 0; round < 120; round++) {
        final edges = <Edge>[];
        var from = point();
        final first = from;
        final count = 1 + random.nextInt(5);
        for (var i = 0; i < count; i++) {
          final to = point();
          final c1 = random.nextInt(5) == 0 ? from : point();
          final c2 = random.nextInt(5) == 0 ? to : point();
          edges.add(
            random.nextInt(4) == 0
                ? Edge.line(from, to)
                : Edge.curve(from, c1, c2, to),
          );
          from = to;
        }
        final closed = random.nextBool();
        if (closed) edges.add(Edge.line(from, first));
        final half = 1 + random.nextDouble() * 25;
        final path = pathOfLoops(
          unite(
            strokeOutline(
              Contour(edges, closed: closed),
              half * 2,
              join: StrokeJoin.round,
              cap: StrokeCap.round,
            ),
          ),
        );
        final loops = loopsOf(path);
        final area = path.toPath();
        for (var i = 0; i < 60; i++) {
          final p = Offset(
            random.nextDouble() * 160 - 30,
            random.nextDouble() * 160 - 30,
          );
          final distance = edges.map((e) => e.nearest(p).$2).reduce(min);
          if ((distance - half).abs() < 0.06) continue;
          if (area.contains(p) == distance < half) continue;
          wrong.add(
            'Round $round, $p: distance $distance instead of $half, ${loops.length} contours, ${edges.length} pieces',
          );
        }
      }
      expect(wrong, isEmpty);
    });
  });

  group('convert strokes to paths', () {
    late EditorController editor;

    Shape created(
      String type, {
      Rect rect = const Rect.fromLTWH(40, 40, 120, 80),
      String? path,
      Json extra = const {},
      Json stroke = const {},
    }) {
      final parent = editor.page!.root;
      final base = path == null
          ? createShape(
              id: newId(),
              tool: type == 'circle' ? EditorTool.ellipse : EditorTool.rect,
              rect: rect,
              parent: parent,
            )
          : shapeFromPath(
              id: newId(),
              path: parseSvgPath(path),
              parent: parent,
            )!;
      return base.patched({
        'name': type,
        'fills': <Json>[],
        'strokes': [
          {
            'strokeColor': '#112233',
            'strokeOpacity': 1,
            'strokeStyle': 'solid',
            'strokeAlignment': 'center',
            'strokeWidth': 10,
            ...stroke,
          },
        ],
        ...extra,
      });
    }

    Future<List<int>> paint(Iterable<Shape> shapes) async {
      final recorder = PictureRecorder();
      final canvas = Canvas(recorder)..scale(2);
      final painter = ShapePainter(editor.page!, ImageStore(onLoaded: (_) {}));
      for (final shape in shapes) {
        painter.paint(canvas, shape);
      }
      final image = await recorder.endRecording().toImage(400, 360);
      return (await image.toByteData())!.buffer.asUint8List();
    }

    Shape add(Shape shape) {
      editor.insert('Test', shape, kRootId);
      editor.select([shape.id]);
      return editor.page![shape.id]!;
    }

    List<Shape> convert() {
      expect(editor.canOutlineStrokes, isTrue);
      expect(editor.outlineStrokes(), isNull);
      return editor.selectedShapes;
    }

    setUp(() {
      editor = EditorController()
        ..open(
          PenpotPackage.decode(File('assets/demo.penpot').readAsBytesSync()),
        );
    });

    test('the area covers exactly what was drawn before', () async {
      const wave = 'M40 120C60 20 90 20 100 90S150 160 170 60';
      const star = 'M100 30L125 130L40 65H160L75 130Z';
      final cases = <(String, Shape)>[
        for (final align in const ['inner', 'center', 'outer'])
          for (final style in const ['solid', 'dashed', 'dotted', 'mixed'])
            for (final (name, shape) in [
              ('Rectangle', created('rect')),
              (
                'rounded',
                created(
                  'rect',
                  extra: const {'r1': 30, 'r2': 0, 'r3': 12, 'r4': 20},
                ),
              ),
              ('Ellipse', created('circle')),
              ('Star', created('path', path: star)),
            ])
              (
                '$name $align $style',
                shape.patched({
                  'strokes': [
                    {
                      ...shape.rawStrokes.single,
                      'strokeAlignment': align,
                      'strokeStyle': style,
                    },
                  ],
                }),
              ),
        for (final cap in const [
          'round',
          'square',
          'line-arrow',
          'triangle-arrow',
          'circle-marker',
          'diamond-marker',
          'square-marker',
        ])
          (
            'Wave $cap',
            created(
              'path',
              path: wave,
              stroke: {'strokeCapStart': cap, 'strokeCapEnd': cap},
            ),
          ),
        (
          'Wave, one end round',
          created('path', path: wave, stroke: {'strokeCapEnd': 'round'}),
        ),
        (
          'Wave dashed with round ends',
          created(
            'path',
            path: wave,
            stroke: {
              'strokeStyle': 'dashed',
              'strokeCapStart': 'round',
              'strokeCapEnd': 'round',
            },
          ),
        ),
        (
          'round corners from SVG',
          created(
            'path',
            path: 'M50 50L150 60L60 130',
            extra: const {
              'svgAttrs': {'strokeLinejoin': 'round', 'strokeLinecap': 'round'},
            },
          ),
        ),
        (
          'Star with a hole, inside',
          created(
            'path',
            path: star,
            extra: const {
              'svgAttrs': {'fillRule': 'evenodd'},
            },
            stroke: {'strokeAlignment': 'inner', 'strokeWidth': 4},
          ),
        ),
        for (final style in const ['solid', 'dashed', 'dotted'])
          (
            'Pages $style',
            created(
              'rect',
              extra: const {'r1': 20, 'r2': 20, 'r3': 20, 'r4': 20},
              stroke: {
                'strokeStyle': style,
                'strokeWidthTop': 4,
                'strokeWidthRight': 16,
                'strokeWidthBottom': 0,
                'strokeWidthLeft': 8,
              },
            ),
          ),
      ];
      final report = StringBuffer();
      final wrong = <String>[];
      for (final (name, shape) in cases) {
        final before = add(shape);
        final painted = await paint([before]);
        final paths = convert();
        expect(paths, hasLength(1), reason: name);
        final filled = await paint(paths);
        var covered = 0;
        var off = 0;
        for (var i = 3; i < painted.length; i += 4) {
          if (painted[i] > 127) covered++;
          if ((painted[i] - filled[i]).abs() > 90) off++;
        }
        report.writeln(
          '$name: $off of $covered, ${nodes(paths.single.pathData!)} points',
        );
        expect(covered, greaterThan(500), reason: name);
        // Along curves, Skia measures the dashes only to about half a pixel.
        final curved =
            !name.endsWith('solid') &&
            const [
              'rounded',
              'Ellipse',
              'Wave dashed',
            ].any(name.startsWith);
        if (off > max(16, covered * (curved ? 0.1 : 0.0005))) {
          wrong.add('$name: $off of $covered');
        }
        // Without a fill, the original shows nothing any more.
        expect(editor.page![before.id]!.strokes, isEmpty);
        editor
          ..undo()
          ..undo();
      }
      File('build/shots/strokes.txt')
        ..parent.createSync(recursive: true)
        ..writeAsStringSync('$report');
      expect(wrong, isEmpty);
    });

    /// Greatest deviation and how many pixels deviate clearly.
    int differences(List<int> a, List<int> b) {
      var off = 0;
      for (var i = 0; i < a.length; i += 4) {
        var most = 0;
        for (var c = 0; c < 4; c++) {
          most = max(most, (a[i + c] - b[i + c]).abs());
        }
        if (most > 40) off++;
      }
      return off;
    }

    test('several strokes keep their order', () async {
      final shape = add(
        created('rect').patched({
          'fills': [
            {'fillColor': '#FFCC00', 'fillOpacity': 1},
          ],
          'strokes': [
            {
              'strokeColor': '#FF0000',
              'strokeOpacity': 1,
              'strokeAlignment': 'center',
              'strokeWidth': 6,
              'strokeStyle': 'solid',
            },
            {
              'strokeColor': '#0000FF',
              'strokeOpacity': 1,
              'strokeAlignment': 'outer',
              'strokeWidth': 16,
              'strokeStyle': 'solid',
            },
          ],
        }),
      );
      final before = await paint([shape]);
      final paths = convert();
      expect(paths.map((s) => s.name), ['rect (stroke)', 'rect (stroke)']);
      final root = editor.page!.root;
      final top = root.children.skip(root.children.length - 3).toList();
      expect(top.first, shape.id);
      expect(editor.page![top[1]]!.rawFills.single['fillColor'], '#0000FF');
      expect(editor.page![top[2]]!.rawFills.single['fillColor'], '#FF0000');
      final after = await paint([for (final id in top) editor.page![id]!]);
      expect(differences(before, after), lessThan(8));
    });

    test('a gradient stays in its place even when rotated', () async {
      for (final type in const ['linear', 'radial']) {
        final gradient = {
          'type': type,
          'startX': 0.2,
          'startY': 0.1,
          'endX': 0.9,
          'endY': 0.7,
          'width': 0.6,
          'stops': [
            {'color': '#FF0000', 'opacity': 1, 'offset': 0},
            {'color': '#00FFFF', 'opacity': 1, 'offset': 1},
          ],
        };
        add(
          created(
            'rect',
            stroke: {
              'strokeColor': null,
              'strokeColorGradient': gradient,
              'strokeAlignment': 'outer',
              'strokeWidth': 24,
            },
          ),
        );
        editor.rotateEach(30);
        final turned = editor.selectedShapes.single;
        expect(turned.rotation, closeTo(30, 1e-6));
        final before = await paint([turned]);
        final path = convert().single;
        expect(path.rotation, closeTo(30, 1e-6));
        expect(differences(before, await paint([path])), lessThan(8));
      }
    });

    test('a group becomes a group with all strokes', () {
      final first = add(created('rect'));
      final text = add(
        created('circle', rect: const Rect.fromLTWH(200, 40, 60, 60)),
      );
      editor
        ..select([first.id, text.id])
        ..groupSelection();
      final group = editor.selectedShapes.single;
      final result = convert().single;
      expect(result.type, ShapeType.group);
      expect(result.name, '${group.name} (strokes)');
      final siblings = editor.page!.root.children;
      expect(siblings.indexOf(result.id), siblings.indexOf(group.id) + 1);
      expect(result.children, hasLength(2));
      for (final id in result.children) {
        final path = editor.page![id]!;
        expect(path.parentId, result.id);
        expect(path.json['frameId'], kRootId);
        expect(path.type, ShapeType.path);
      }
      expect(result.selrect.left, closeTo(35, 1e-6));
      expect(result.selrect.right, closeTo(265, 0.01));
      for (final id in [first.id, text.id]) {
        expect(editor.page![id]!.strokes, isEmpty);
      }
      // Afterwards there is nothing left to convert there.
      editor.select([group.id]);
      expect(editor.canOutlineStrokes, isFalse);
      editor.undo();
      expect(editor.page![result.id], isNull);
      expect(editor.page![first.id]!.strokes, hasLength(1));
    });

    test('in a layout nothing moves', () {
      final plain = editor.page!.objects.values.firstWhere(
        (s) => s.name == 'Strokes',
      );
      editor
        ..select([plain.id])
        ..toggleLayout();
      final board = editor.page![plain.id]!;
      expect(board.isFlex, isTrue);
      final child = board.children
          .map((id) => editor.page![id]!)
          .firstWhere((s) => s.type == ShapeType.rect);
      editor
        ..select([child.id])
        ..updateSelected(
          'Stroke',
          (s) => s.patched({
            'strokes': [
              {
                'strokeColor': '#112233',
                'strokeOpacity': 1,
                'strokeAlignment': 'outer',
                'strokeWidth': 3,
                'strokeStyle': 'solid',
              },
            ],
          }),
        );
      final boxes = {
        for (final id in board.children) id: editor.page![id]!.selrect,
      };
      final path = convert().single;
      expect(path.parentId, board.id);
      expect(path.json['layoutItemAbsolute'], isTrue);
      expect(path.selrect, rectMoreOrLessEquals(child.selrect.inflate(3)));
      for (final MapEntry(:key, :value) in boxes.entries) {
        expect(editor.page![key]!.selrect, value);
      }
    });

    test('reports what cannot become an area', () {
      String? tried(Shape shape) {
        editor.select([shape.id]);
        expect(editor.canOutlineStrokes, isFalse);
        return editor.outlineStrokes();
      }

      expect(
        tried(add(created('rect').patched({'strokes': <Json>[]}))),
        contains('it has no stroke'),
      );
      expect(
        tried(add(created('rect').patched({'blocked': true}))),
        contains('locked'),
      );
      final text = editor.page!.objects.values.firstWhere(
        (s) => s.type == ShapeType.text && !s.isCopy,
      );
      editor
        ..select([text.id])
        ..updateSelected(
          'Stroke',
          (s) => s.patched({'strokes': created('rect').rawStrokes}),
        )
        ..setText(text.id, 'سلام');
      expect(tried(editor.page![text.id]!), startsWith('“'));

      add(created('rect'));
      expect(editor.createComponentFromSelection(), isNull);
      final main = editor.selectedShapes.single;
      expect(
        tried(main),
        main.strokes.isEmpty
            ? contains('it is a component')
            : contains('Component'),
      );

      final fine = add(
        created(
          'rect',
          stroke: {
            'strokeStyle': 'dashed',
            'strokeDash': 0.01,
            'strokeGap': 0.01,
          },
        ),
      );
      expect(editor.outlineStrokes(), contains('too many dashes'));
      expect(editor.page![fine.id]!.strokes, hasLength(1));
    });

    test('copies of a component get the area too', () {
      final shape = add(created('rect'));
      expect(editor.createComponentFromSelection(), isNull);
      final main = editor.selectedShapes.single;
      final item = editor.library.components.firstWhere(
        (c) => c.id == main.json['componentId'],
      );
      editor.select(const []);
      expect(
        editor.insertComponent(
          item,
          visible: const Rect.fromLTWH(0, 900, 800, 600),
        ),
        isNull,
      );
      final copy = editor.selectedShapes.single;
      editor.select([shape.id]);
      final path = convert().single;
      expect(path.parentId, main.id);
      final part = editor.page!
          .subtreeOf(copy.id)
          .firstWhere((s) => s.json['shapeRef'] == path.id);
      expect(part.type, ShapeType.path);
      expect(
        editor.page!
            .subtreeOf(copy.id)
            .firstWhere((s) => s.json['shapeRef'] == shape.id)
            .strokes,
        isEmpty,
      );
      expectValidCopies(editor);
    });

    test('Penpot accepts the result from the clipboard', () {
      add(created('circle', stroke: {'strokeAlignment': 'inner'}));
      convert();
      editor.copySelection();
      File('build/shots/clip-stroke.json')
        ..parent.createSync(recursive: true)
        ..writeAsStringSync(editor.clipboardText!);
    });
  });
}
