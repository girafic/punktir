import 'dart:io';
import 'dart:ui';

import 'package:flutter_test/flutter_test.dart';
import 'package:punktir/editor/editor_controller.dart';
import 'package:punktir/editor/gradient_editor.dart';
import 'package:punktir/editor/paint_edit.dart';
import 'package:punktir/editor/text_edit.dart';
import 'package:punktir/format/json_utils.dart';
import 'package:punktir/format/penpot_package.dart';
import 'package:punktir/model/matrix2d.dart';
import 'package:punktir/model/paint_source.dart';
import 'package:punktir/model/shape.dart';
import 'package:punktir/render/paints.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late EditorController editor;

  Shape named(String name) =>
      editor.page!.objects.values.firstWhere((s) => s.name == name);
  List<Object?> colors(String name) => [
    for (final f in named(name).rawFills) f['fillColor'],
  ];

  setUp(() {
    editor = EditorController()
      ..open(
        PenpotPackage.decode(File('assets/demo.penpot').readAsBytesSync()),
      );
  });

  test('a new fill is on top, at most eight', () {
    var shape = named('Corner radii');
    final before = shape.rawFills.length;
    shape = addPaint(shape, PaintKind.fill);
    expect(shape.rawFills, hasLength(before + 1));
    expect(shape.rawFills.first, {'fillColor': '#B1B2B5', 'fillOpacity': 1});
    for (var i = 0; i < 10; i++) {
      shape = addPaint(shape, PaintKind.fill);
    }
    expect(shape.rawFills, hasLength(8));
    expect(identical(addPaint(shape, PaintKind.fill), shape), isTrue);
  });

  test('reorder and remove, for the whole selection in one step', () {
    final before = editor.page!;
    editor.select([named('Corner radii').id, named('Star').id]);
    void all(Shape Function(Shape shape) update) =>
        editor.updateSelected('Fill', update);
    Json color(String value) => {'fillColor': value, 'fillOpacity': 1};
    all((s) => clearPaints(s, PaintKind.fill));
    for (final value in ['#111111', '#222222', '#333333']) {
      all((s) => addPaint(s, PaintKind.fill));
      all((s) => patchPaint(s, PaintKind.fill, 0, (_) => color(value)));
    }
    expect(colors('Star'), ['#333333', '#222222', '#111111']);
    expect(sharedPaints(editor.selectedShapes, PaintKind.fill), hasLength(3));
    all((s) => movePaint(s, PaintKind.fill, 0, 2));
    expect(colors('Corner radii'), ['#222222', '#111111', '#333333']);
    all((s) => movePaint(s, PaintKind.fill, 2, 1));
    expect(colors('Corner radii'), ['#222222', '#333333', '#111111']);
    all((s) => removePaint(s, PaintKind.fill, 1));
    expect(colors('Star'), ['#222222', '#111111']);

    editor
      ..select([named('Star').id])
      ..updateSelected('Fill', (s) => removePaint(s, PaintKind.fill, 0))
      ..select([named('Corner radii').id, named('Star').id]);
    expect(sharedPaints(editor.selectedShapes, PaintKind.fill), isNull);
    while (editor.canUndo) {
      editor.undo();
    }
    expect(identical(editor.page, before), isTrue);
  });

  test('new stroke as in Penpot, the width applies to all sides', () {
    final shape = addPaint(
      clearPaints(named('Corner radii'), PaintKind.stroke),
      PaintKind.stroke,
    );
    expect(shape.rawStrokes.single, {
      'strokeAlignment': 'inner',
      'strokeStyle': 'solid',
      'strokeColor': '#000000',
      'strokeOpacity': 1,
      'strokeWidth': 1,
    });
    expect(shape.strokes.single.width, 1);
    expect(
      withStrokeWidth({
        'strokeWidth': 1,
        'strokeWidthTop': 1,
        'strokeWidthLeft': 4,
      }, 3),
      {'strokeWidth': 3, 'strokeWidthTop': 3, 'strokeWidthLeft': 3},
    );
    final hidden = patchPaint(
      shape,
      PaintKind.stroke,
      0,
      (e) => withPaintAttrs(e, {'hidden': true, 'strokeStyle': null}),
    );
    expect(hidden.strokes, isEmpty);
    expect(hidden.rawStrokes.single.containsKey('strokeStyle'), isFalse);
  });

  test('a new color replaces gradient, image and reference', () {
    final next = withColor(
      {
        'fillColorGradient': <String, dynamic>{},
        'fillColorRefId': 'x',
        'fillOpacity': 0.5,
      },
      'fill',
      color: '#abcdef',
    );
    expect(next, {'fillColor': '#abcdef', 'fillOpacity': 0.5});
  });

  test(
    'text has its fills on the spans, groups have none',
    () {
      final title = named('Title');
      final colored = patchPaint(
        addPaint(title, PaintKind.fill),
        PaintKind.fill,
        0,
        (e) => withColor(e, 'fill', color: '#123456'),
      );
      expect(colored.rawFills, title.rawFills);
      expect(PaintKind.fill.of(colored).first['fillColor'], '#123456');
      expect(
        PaintKind.fill.of(colored),
        hasLength(PaintKind.fill.of(title).length + 1),
      );
      final mixed = withContent(
        colored,
        formatContent(
          asJson(colored.json['content'])!,
          {
            'fills': [
              {'fillColor': '#ff0000', 'fillOpacity': 1},
            ],
          },
          range: (start: 0, end: 1),
        ),
      );
      expect(isMixed(mixed, PaintKind.fill), isTrue);
      expect(sharedPaints([mixed], PaintKind.fill), isNull);
      expect(PaintKind.fill.of(clearPaints(mixed, PaintKind.fill)), isEmpty);
      expect(PaintKind.fill.appliesTo(named('Mask')), isFalse);
      expect(PaintKind.fill.appliesTo(named('Fills')), isTrue);
    },
  );

  test('a token stays as long as the topmost fill stays', () {
    final shape = patchPaint(
      addPaint(named('Corner radii'), PaintKind.fill),
      PaintKind.fill,
      0,
      (e) => withColor(e, 'fill', color: '#ff0000'),
    );
    editor
      ..apply('token', {
        shape.id: shape.patched({
          'appliedTokens': {'fill': 'red'},
        }),
      })
      ..select([shape.id])
      ..updateSelected('Fill', (s) => removePaint(s, PaintKind.fill, 1));
    Json tokens() => asJson(named('Corner radii').json['appliedTokens'])!;
    expect(tokens(), {'fill': 'red'});
    editor.updateSelected('Fill', (s) => addPaint(s, PaintKind.fill));
    expect(tokens(), isEmpty);
  });

  test('create, adjust and remove shadows', () {
    final plain = Shape({'type': 'rect'});
    var shape = addPaint(plain, PaintKind.shadow);
    expect(shape.rawShadows.single['style'], 'drop-shadow');
    expect(shape.shadows.single.offset, const Offset(4, 4));
    shape = patchPaint(
      shape,
      PaintKind.shadow,
      0,
      (s) => withShadowColor({...s, 'style': 'inner-shadow'}, color: '#ff0000'),
    );
    expect(shape.shadows.single.inner, isTrue);
    expect(asJson(shape.rawShadows.single['color']), {
      'color': '#ff0000',
      'opacity': 0.2,
    });
    shape = patchPaint(
      shape,
      PaintKind.shadow,
      0,
      (s) => withShadowColor(s, opacity: 0.5),
    );
    expect(asJson(shape.rawShadows.single['color'])!['color'], '#ff0000');
    expect(removePaint(shape, PaintKind.shadow, 0).shadows, isEmpty);
    // Equal shadows on two shapes count as common, despite their own IDs.
    final other = addPaint(plain, PaintKind.shadow);
    expect(
      sharedPaints([
        other,
        addPaint(plain, PaintKind.shadow),
      ], PaintKind.shadow),
      hasLength(1),
    );
    expect(sharedPaints([other, shape], PaintKind.shadow), isNull);
  });

  test('Blur', () {
    var shape = withBlur(Shape({'type': 'rect', 'shapeRef': 'x'}), value: 6);
    expect(shape.layerBlur, 6);
    final id = asJson(shape.json['blur'])!['id'];
    shape = withBlur(shape, hidden: true);
    expect(shape.layerBlur, 0);
    expect(asJson(shape.json['blur']), {
      'id': id,
      'type': 'layer-blur',
      'value': 6.0,
      'hidden': true,
    });
    shape = withBlur(shape);
    expect(shape.json.containsKey('blur'), isFalse);
    expect(asStringList(shape.json['touched']), ['blur-group']);
  });

  test('blur for layer and background', () {
    var shape = withBlur(Shape({'type': 'rect'}), value: 6);
    shape = withBlurKind(shape, BlurKind.layer, BlurKind.background);
    expect(shape.layerBlur, 0);
    expect(shape.backgroundBlur, 6);
    expect(asJson(shape.json['backgroundBlur'])!['type'], 'background-blur');
    shape = withBlur(shape, value: 3);
    expect((shape.layerBlur, shape.backgroundBlur), (3, 6));
    // Both places taken: the kind stays.
    expect(
      identical(
        withBlurKind(shape, BlurKind.layer, BlurKind.background),
        shape,
      ),
      isTrue,
    );
    shape = withBlur(shape, kind: BlurKind.background, hidden: true);
    expect(shape.backgroundBlur, 0);
    shape = withBlur(shape, kind: BlurKind.background);
    expect(shape.json.containsKey('backgroundBlur'), isFalse);
    expect(shape.layerBlur, 3);
  });

  test('background blur in the old place', () {
    final old = Shape({
      'type': 'rect',
      'blur': {'id': 'a', 'type': 'background-blur', 'value': 9},
    });
    expect((old.layerBlur, old.backgroundBlur), (0, 9));
    final both = withBlur(old, value: 2);
    expect((both.layerBlur, both.backgroundBlur), (2, 9));
    final none = withBlur(old, kind: BlurKind.background);
    expect(none.json.containsKey('blur'), isFalse);
    expect(none.backgroundBlur, 0);
  });

  group('Gradients', () {
    const plain = {
      'fillColor': '#336699',
      'fillOpacity': 0.5,
      'fillColorRefId': 'x',
    };

    test('from a color and back', () {
      final entry = withGradientType(plain, 'fill', 'linear');
      expect(entry.containsKey('fillColor'), isFalse);
      expect(entry.containsKey('fillColorRefId'), isFalse);
      expect(entry['fillOpacity'], 0.5);
      final stops = gradientStops(gradientOf(entry, 'fill')!);
      expect([for (final s in stops) s['opacity']], [1, 0]);
      final radial = gradientOf(
        withGradientType(entry, 'fill', 'radial'),
        'fill',
      )!;
      expect(radial['type'], 'radial');
      expect(radial['startY'], 0.5);
      expect(asJsonList(radial['stops']), hasLength(2));
      final back = withGradientType(entry, 'fill', null);
      expect(back, {'fillColor': '#336699', 'fillOpacity': 0.5});
      expect(identical(withGradientType(plain, 'fill', null), plain), isTrue);
    });

    test('insert stops, reverse and never fewer than two', () {
      var entry = withGradientType(
        const {'strokeColor': '#000000'},
        'stroke',
        'linear',
      );
      entry = withGradientStops(
        entry,
        'stroke',
        (stops) => [
          stops.first,
          {...stops.last, 'color': '#ffffff', 'opacity': 1},
        ],
      );
      entry = withGradientStops(entry, 'stroke', withAddedStop);
      List<Json> stops() => gradientStops(gradientOf(entry, 'stroke')!);
      expect(stops()[1]['color'], anyOf('#7f7f7f', '#808080'));
      expect(stops()[1]['offset'], 0.5);
      entry = withGradientStops(entry, 'stroke', withAddedStop);
      expect([for (final s in stops()) s['offset']], [0, 0.25, 0.5, 1]);
      entry = withGradientStops(entry, 'stroke', reversedStops);
      expect([for (final s in stops()) s['offset']], [0, 0.5, 0.75, 1]);
      expect(stops().first['color'], '#ffffff');
      final two = withGradientStops(
        entry,
        'stroke',
        (stops) => stops.take(2).toList(),
      );
      expect(
        identical(
          withGradientStops(two, 'stroke', (s) => s.take(1).toList()),
          two,
        ),
        isTrue,
      );
    });

    test('angle as seen on the canvas', () {
      const size = Size(200, 100);
      expect(gradientAt(0, size), {
        'startX': 0.0,
        'startY': 0.5,
        'endX': 1.0,
        'endY': 0.5,
      });
      final down = gradientAt(90, size);
      expect(down['startX'], closeTo(0.5, 0.001));
      expect(down['endY'], closeTo(1, 0.001));
    });

    test('move, insert and reorder stops, and rotate the gradient', () {
      Json stop(String color, double offset, [double opacity = 1]) => {
        'color': color,
        'opacity': opacity,
        'offset': offset,
      };
      final stops = [
        stop('#000000', 0),
        stop('#ff0000', 0.5),
        stop('#ffffff', 1, 0),
      ];
      List<Object?> order(List<Json> stops) => [
        for (final stop in stops) (stop['color'], stop['offset']),
      ];
      final (moved, at) = withMovedStop(stops, 0, 0.8);
      expect(at, 1);
      expect(order(moved), [
        ('#ff0000', 0.5),
        ('#000000', 0.8),
        ('#ffffff', 1.0),
      ]);
      // At the same position they do not change places.
      expect(withMovedStop(stops, 0, 0.5).$2, 0);
      expect(withMovedStop(stops, 2, 0.5).$2, 2);

      expect(withStopAt(stops, 0.75)[2], stop('#ff8080', 0.75, 0.5));
      expect(withStopAt(stops.sublist(1), 0.2).first['color'], '#ff0000');

      expect(order(withReorderedStops(stops, 2, 0)), [
        ('#ffffff', 0.0),
        ('#000000', 0.5),
        ('#ff0000', 1.0),
      ]);

      final down = {'startX': 0.5, 'startY': 0.0, 'endX': 0.5, 'endY': 1.0};
      expect(rotatedGradient(down), {
        'startX': 1.0,
        'startY': 0.5,
        'endX': 0.0,
        'endY': 0.5,
      });
    });
  });

  test('gradients count in fractions of the box, across their direction too', () {
    const box = Rect.fromLTWH(10, 20, 200, 50);
    // From corner to corner: the opposite corners both have the middle color.
    final (start, end) = Matrix2D.unit(
      box,
    ).gradientLine(Offset.zero, const Offset(1, 1));
    expect(start, box.topLeft);
    double at(Offset point) {
      final along = end - start;
      final way = point - start;
      return (way.dx * along.dx + way.dy * along.dy) / along.distanceSquared;
    }

    expect(at(box.topRight), closeTo(0.5, 1e-9));
    expect(at(box.bottomLeft), closeTo(0.5, 1e-9));
    expect(at(box.bottomRight), closeTo(1, 1e-9));

    // A horizontal gradient with the width 1 fills the box like a vertical one.
    GradientSpec radial(Offset to, double width) => GradientSpec(
      radial: true,
      start: const Offset(0.5, 0.5),
      end: to,
      width: width,
      colors: const [],
      offsets: const [],
    );
    final across = radialMatrix(radial(const Offset(1, 0.5), 1), box);
    final top = across.apply(const Offset(1, 0)) - box.center;
    expect(top.dx, closeTo(0, 1e-9));
    expect(top.dy.abs(), closeTo(25, 1e-9));
    final right = across.apply(const Offset(0, 1));
    expect(right.dx, closeTo(box.right, 1e-9));

    // Converted back into fractions, it stays the same ellipse.
    final (:axis, :width) = radialMatrix(
      radial(const Offset(0.5, 0.75), 3),
      box,
    ).ellipse;
    expect(axis.dx, closeTo(0, 1e-9));
    expect(axis.dy.abs(), closeTo(12.5, 1e-9));
    expect(width, closeTo(0.75 * 200 / 12.5, 1e-9));
  });

  test('drag the width of a radial gradient on the canvas', () {
    final shape = named('Corner radii');
    editor
      ..select([shape.id])
      ..apply('History', {
        shape.id: patchPaint(
          shape,
          PaintKind.fill,
          0,
          (entry) => withGradientType(entry, 'fill', 'radial'),
        ),
      });
    expect(editor.gradients.handles, isNull);
    editor.gradients.open(PaintKind.fill, 0);
    Json gradient() =>
        gradientOf(named('Corner radii').rawFills.first, 'fill')!;
    final before = editor.gradients.handles!;
    expect(before.stops, hasLength(2));
    const grip = (part: GradientPart.width, index: 0, offset: 0.0);
    editor.gradients
      ..press(grip)
      ..dragTo(grip, Offset.lerp(before.start, before.width, 0.5)!)
      ..release(grip);
    expect(gradient()['width'], closeTo(0.5, 0.001));
    final after = editor.gradients.handles!;
    expect(
      (after.width! - after.start).distance,
      closeTo((before.width! - before.start).distance / 2, 0.1),
    );
    editor.undo();
    expect(gradient()['width'], 1);
    editor.gradients.close();
    expect(editor.gradients.handles, isNull);
  });

  test('gradients get a fine stop that changes nothing', () {
    const colors = [Color(0xFF000000), Color(0xFFFFFFFF), Color(0xFF0000FF)];
    final (more, at) = fineStops(colors, const [0, 0.6, 1]);
    expect(at, [0, 0.001, 0.6, 1]);
    expect(more, hasLength(4));
    expect(more[1].r, closeTo(0.001 / 0.6, 1e-6));
    // Two stops from edge to edge are exact already.
    expect(fineStops(colors.sublist(1), const [0, 1]).$2, [0, 1]);
    // With hard transitions, it goes into the first segment with room.
    expect(fineStops(colors, const [0.5, 0.5, 1]).$2, [0.5, 0.5, 0.501, 1]);
    expect(fineStops(colors, const [0.5, 0.5, 0.5]).$2, [0.5, 0.5, 0.5]);
  });
}
