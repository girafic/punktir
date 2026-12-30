import 'dart:math' as math;
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:flutter/painting.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:punktir/editor/shape_factory.dart';
import 'package:punktir/format/document_edit.dart';
import 'package:punktir/format/json_utils.dart';
import 'package:punktir/model/document.dart';
import 'package:punktir/model/shape.dart';
import 'package:punktir/render/camera.dart';
import 'package:punktir/render/dart_ui_renderer.dart';
import 'package:punktir/render/image_store.dart';
import 'package:punktir/render/png_export.dart';
import 'package:punktir/render/shape_painter.dart';
import 'package:punktir/render/tile_cache.dart';
import 'package:punktir/render/tile_policy.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  const size = Size(700, 560);
  late PenpotPage page;

  Shape make(
    String name,
    Rect rect, {
    EditorTool tool = EditorTool.rect,
    String fill = '#808080',
    String? parent,
    Json more = const {},
  }) {
    final owner = parent == null ? page.root : page[parent]!;
    final shape = createShape(id: name, tool: tool, rect: rect, parent: owner)
        .patched({
          'name': name,
          'fills': [
            {'fillColor': fill, 'fillOpacity': 1},
          ],
          ...more,
        });
    page = page.withShapes({
      name: shape,
      owner.id: owner.patched({
        'shapes': [...owner.children, name],
      }),
    });
    return shape;
  }

  Json shadow({String style = 'drop-shadow'}) => {
    'id': newId(),
    'style': style,
    'offsetX': 6,
    'offsetY': 8,
    'blur': 12,
    'spread': 0,
    'hidden': false,
    'color': {'color': '#000000', 'opacity': 0.5},
  };

  /// Boards in boards, with everything that reaches beyond a shape.
  setUp(() {
    page = blankDocument('Test', newId).pages.first;
    final random = math.Random(7);
    String color() =>
        '#${random.nextInt(0xFFFFFF).toRadixString(16).padLeft(6, '0')}';
    for (final (i, left) in const [20.0, 360.0, 760.0].indexed) {
      make(
        'Board $i',
        Rect.fromLTWH(left, 20, 300, 500),
        tool: EditorTool.board,
        fill: '#ffffff',
        more: {
          if (i == 1) 'shadow': [shadow()],
        },
      );
      for (var j = 0; j < 4; j++) {
        final inner = 'Board $i.$j';
        make(
          inner,
          Rect.fromLTWH(left + 10, 30.0 + j * 120, 280, 110),
          tool: EditorTool.board,
          fill: color(),
          parent: 'Board $i',
          more: {if (j == 2) 'opacity': 0.6},
        );
        for (var k = 0; k < 12; k++) {
          make(
            '$inner.$k',
            Rect.fromLTWH(
              left + 16 + k % 6 * 45,
              38.0 + j * 120 + k ~/ 6 * 50,
              36,
              40,
            ),
            tool: k.isEven ? EditorTool.rect : EditorTool.ellipse,
            fill: color(),
            parent: inner,
            more: {
              if (k == 3) 'shadow': [shadow()],
              if (k == 5) 'blendMode': 'multiply',
              if (k == 7) 'opacity': 0.4,
            },
          );
        }
      }
    }
    Json glass(double value) => {
      'fills': [
        {'fillColor': '#ffffff', 'fillOpacity': 0.2},
      ],
      'backgroundBlur': {
        'id': newId(),
        'type': 'background-blur',
        'value': value,
        'hidden': false,
      },
    };
    make(
      'Glass',
      const Rect.fromLTWH(420, 380, 160, 90),
      parent: 'Board 1',
      more: glass(5),
    );
    make('Pane', const Rect.fromLTWH(200, 200, 220, 120), more: glass(8));
  });

  Future<Uint8List> pixels(void Function(Canvas canvas) draw) async {
    final recorder = ui.PictureRecorder();
    draw(Canvas(recorder));
    final picture = recorder.endRecording();
    final image = await picture.toImage(
      size.width.round(),
      size.height.round(),
    );
    picture.dispose();
    final rgba = (await Pixels.of(image)).rgba;
    image.dispose();
    return rgba;
  }

  /// Without anything that stays from the last time.
  Future<Uint8List> fresh(Camera camera, {String? skipId}) => pixels((canvas) {
    final images = ImageStore(onLoaded: (_) {});
    canvas
      ..drawColor(pageColor(page), BlendMode.src)
      ..translate(camera.pan.dx, camera.pan.dy)
      ..scale(camera.zoom);
    final below = <Shape>[];
    for (final id in page.root.children) {
      ShapePainter(
        page,
        images,
        skipId: skipId,
        below: [...below],
        ground: pageColor(page),
      ).paint(canvas, page[id]!);
      below.add(page[id]!);
    }
  });

  /// Average and largest difference of a color value.
  (double, int) difference(Uint8List a, Uint8List b) {
    var (sum, most) = (0, 0);
    for (var i = 0; i < a.length; i++) {
      final step = (a[i] - b[i]).abs();
      sum += step;
      if (step > most) most = step;
    }
    return (sum / a.length, most);
  }

  Future<Uint8List> drawn(
    DartUiRenderer renderer,
    Camera camera, {
    String? skipId,
  }) => pixels(
    (canvas) => renderer.paint(canvas, size, page, camera, skipId: skipId),
  );

  /// Until no more tiles are made.
  Future<void> settle(TileCache tiles) async {
    var (made, quiet) = (-1, 0);
    while (quiet < 10) {
      await Future<void>.delayed(const Duration(milliseconds: 50));
      quiet = tiles.made == made ? quiet + 1 : 0;
      made = tiles.made;
    }
  }

  /// Edges can differ by a hair, because each tile cuts them anew.
  void expectSame(Uint8List actual, Uint8List expected, String what) {
    final (average, _) = difference(actual, expected);
    expect(average, lessThan(0.25), reason: what);
  }

  Shape moved(String id, Offset by) {
    final shape = page[id]!;
    final rect = shape.selrect.shift(by);
    return createShape(
      id: id,
      tool: EditorTool.rect,
      rect: rect,
      parent: page[shape.parentId]!,
    ).patched({'fills': shape.json['fills'], 'shadow': shape.json['shadow']});
  }

  void moveAll(String id, Offset by) => page = page.withShapes({
    for (final shape in page.subtreeOf(id))
      shape.id: shape.translated(by.dx, by.dy),
  });

  /// One after the other, with what each one is good for.
  final changes = <(String, void Function())>[
    (
      'a shape inside is moved',
      () => page = page.withShapes({
        'Board 0.1.4': moved('Board 0.1.4', const Offset(40, 22)),
      }),
    ),
    (
      'one with a shadow, below the blurred pane',
      () => page = page.withShapes({
        'Board 0.2.3': moved('Board 0.2.3', const Offset(70, -30)),
      }),
    ),
    (
      'one in a board with a shadow',
      () => page = page.withShapes({
        'Board 1.0.2': moved('Board 1.0.2', const Offset(0, 25)),
      }),
    ),
    (
      'a whole board is moved, partly below the pane',
      () => moveAll('Board 0', const Offset(14, 6)),
    ),
    ('the same board again', () => moveAll('Board 0', const Offset(-5, 3))),
    (
      'a board with frosted glass',
      () => moveAll('Board 1', const Offset(9, 7)),
    ),
    ('the same again', () => moveAll('Board 1', const Offset(9, -7))),
    ('a board inside', () => moveAll('Board 1.0', const Offset(-6, 11))),
    (
      'something below the glass in the board',
      () => page = page.withShapes({
        'Board 1.3.2': moved('Board 1.3.2', const Offset(8, 12)),
      }),
    ),
    ('all of it once more', () => moveAll('Board 1', const Offset(4, 4))),
    (
      'a board disappears',
      () => page = page.withShapes({
        'Board 1.1': page['Board 1.1']!.patched(const {'hidden': true}),
      }),
    ),
    (
      'the order changes',
      () => page = page.withShapes({
        kRootId: page.root.patched({
          'shapes': [
            'Pane',
            for (final id in page.root.children)
              if (id != 'Pane') id,
          ],
        }),
      }),
    ),
    (
      'something new, outside of everything',
      () => make('New', const Rect.fromLTWH(30, 525, 60, 60), fill: '#ff0000'),
    ),
    (
      'something is deleted',
      () => page = page.withChanges(
        changed: {
          'Board 0.3': page['Board 0.3']!.patched({
            'shapes': [
              for (final id in page['Board 0.3']!.children)
                if (id != 'Board 0.3.1') id,
            ],
          }),
        },
        removed: {'Board 0.3.1'},
      ),
    ),
  ];

  test('with what has stayed the same, it looks as if drawn anew', () async {
    final renderer = DartUiRenderer();
    addTearDown(renderer.dispose);
    const camera = Camera(pan: Offset(8, 4), zoom: 0.95);
    expectSame(await drawn(renderer, camera), await fresh(camera), 'at first');
    for (final (what, change) in changes) {
      final before = page;
      change();
      expectSame(await drawn(renderer, camera), await fresh(camera), what);
      final after = page;
      page = before;
      expectSame(await drawn(renderer, camera), await fresh(camera), 'undone');
      page = after;
    }
  });

  test('a change only records what it is in', () async {
    final renderer = DartUiRenderer();
    addTearDown(renderer.dispose);
    await drawn(renderer, const Camera());
    final first = renderer.recordedPieces;
    // Board 0 with 4 in it, 4 in Board 1. That one has frosted glass itself.
    expect(first, 9);
    page = page.withShapes({
      'Board 0.0.4': moved('Board 0.0.4', const Offset(3, 0)),
    });
    await drawn(renderer, const Camera());
    expect(renderer.recordedPieces - first, 2);
    // What moves as a whole is not recorded again.
    for (final id in ['Board 0', 'Board 1', 'Board 0.2']) {
      final before = renderer.recordedPieces;
      moveAll(id, const Offset(5, 5));
      await drawn(renderer, const Camera());
      expect(
        renderer.recordedPieces - before,
        id == 'Board 0.2' ? 1 : 0,
        reason: id,
      );
    }
  });

  test('what is only shown as moved looks the same', () async {
    for (final tiles in [false, true]) {
      final renderer = DartUiRenderer(alwaysTiles: tiles);
      addTearDown(renderer.dispose);
      const camera = Camera(pan: Offset(8, 4), zoom: 0.95);
      await drawn(renderer, camera);
      if (tiles) await settle(renderer.tiles);
      for (final roots in [
        ['Board 0'],
        ['Board 1'],
        ['Board 1.0'],
        ['Board 0', 'Board 1.3'],
      ]) {
        final before = page;
        final glide = PageGlide(page, roots);
        final recorded = renderer.recordedPieces;
        for (final way in const [Offset(6, 3), Offset(-4, 9), Offset(20, 0)]) {
          page = glide.by(way);
          expectSame(
            await drawn(renderer, camera),
            await fresh(camera),
            '$roots by $way, tiles: $tiles',
          );
        }
        if (roots case ['Board 0'] when !tiles) {
          expect(renderer.recordedPieces, recorded);
        }
        // Let go, then undone.
        page = before.withShapes({for (final id in glide.ids) id: page[id]!});
        expectSame(await drawn(renderer, camera), await fresh(camera), 'done');
        page = before;
        expectSame(await drawn(renderer, camera), await fresh(camera), 'back');
      }
    }
  });

  test('when the page moves as a whole, its tiles move along', () async {
    // What blurs its background has to be drawn anew.
    page = page.withChanges(
      changed: {
        kRootId: page.root.patched({
          'shapes': [
            for (final id in page.root.children)
              if (id != 'Pane') id,
          ],
        }),
        for (final shape in page.objects.values)
          if (shape.backgroundBlur > 0 && shape.id != 'Pane')
            shape.id: shape.patched(const {}, remove: const ['backgroundBlur']),
      },
      removed: {for (final shape in page.subtreeOf('Pane')) shape.id},
    );
    final renderer = DartUiRenderer(alwaysTiles: true);
    addTearDown(renderer.dispose);
    const camera = Camera(pan: Offset(8, 4), zoom: 0.5);
    await drawn(renderer, camera);
    await settle(renderer.tiles);

    final all = PageGlide(page, page.root.children);
    final made = renderer.tiles.made;
    for (final way in const [Offset(6, 4), Offset(-20, 10), Offset(40, 0)]) {
      page = all.by(way);
      expectSame(await drawn(renderer, camera), await fresh(camera), '$way');
      expect(renderer.tiles.isUpToDate, isTrue);
    }
    expect(renderer.tiles.made, made);

    // Then it is a page like any other.
    Future<void> expectRight(String what) async {
      expectSame(await drawn(renderer, camera), await fresh(camera), what);
      await settle(renderer.tiles);
      expectSame(
        await drawn(renderer, camera),
        await fresh(camera),
        '$what, done',
      );
    }

    page = page.withShapes({
      'Board 0.1.4': moved('Board 0.1.4', const Offset(40, 22)),
    });
    await expectRight('a change');
    const near = Camera(pan: Offset(-60, -60), zoom: 2);
    await drawn(renderer, near);
    await settle(renderer.tiles);
    expectSame(await drawn(renderer, near), await fresh(near), 'up close');

    // Something stays behind, below and above what moves.
    make('Below', const Rect.fromLTWH(60, 60, 500, 90), fill: '#ff0000');
    final others = [
      for (final id in page.root.children)
        if (id != 'Below') id,
    ];
    for (final order in [
      ['Below', ...others],
      [...others, 'Below'],
    ]) {
      page = page.withShapes({
        kRootId: page.root.patched({'shapes': order}),
      });
      await expectRight('the order');
      final before = page;
      final most = PageGlide(page, others);
      for (final way in const [Offset(10, 6), Offset(-30, 24), Offset(50, 2)]) {
        page = most.by(way);
        await expectRight('${order.first} by $way');
      }
      page = before;
      await expectRight('back');
    }
  });

  test('a large board is dragged as an image', () async {
    for (var i = 0; i < 300; i++) {
      make(
        'Dot $i',
        Rect.fromLTWH(400 + i % 20 * 12, 40 + i ~/ 20 * 14, 9, 11),
        fill: '#3366cc',
        parent: 'Board 1',
      );
    }
    final renderer = DartUiRenderer(alwaysTiles: true);
    addTearDown(renderer.dispose);
    const camera = Camera(zoom: 0.5);
    await drawn(renderer, camera);
    await settle(renderer.tiles);
    for (var i = 0; i < 6; i++) {
      moveAll('Board 1', const Offset(4, 2));
      final image = await drawn(renderer, camera);
      expectSame(image, await fresh(camera), 'step $i');
    }
    page = page.withShapes({'Dot 7': moved('Dot 7', const Offset(100, 100))});
    expectSame(await drawn(renderer, camera), await fresh(camera), 'a change');
    await settle(renderer.tiles);
    expectSame(await drawn(renderer, camera), await fresh(camera), 'finished');
  });

  test('from tiles it looks the same, right after a change too', () async {
    final renderer = DartUiRenderer(alwaysTiles: true);
    addTearDown(renderer.dispose);
    const camera = Camera(pan: Offset(8, 4), zoom: 0.95);
    expectSame(await drawn(renderer, camera), await fresh(camera), 'at first');
    await settle(renderer.tiles);
    expect(renderer.tiles.made, greaterThan(4));
    expectSame(await drawn(renderer, camera), await fresh(camera), 'finished');
    for (final (what, change) in changes) {
      change();
      final made = renderer.tiles.made;
      final expected = await fresh(camera);
      expectSame(await drawn(renderer, camera), expected, what);
      await settle(renderer.tiles);
      expect(renderer.tiles.made, greaterThan(made), reason: what);
      expectSame(await drawn(renderer, camera), expected, '$what, finished');
    }
  });

  test('the overview follows a change that was made up close', () async {
    final renderer = DartUiRenderer(alwaysTiles: true);
    addTearDown(renderer.dispose);
    const all = Camera(zoom: 0.5);
    const near = Camera(pan: Offset(-60, -60), zoom: 4);
    for (final camera in [all, near]) {
      await drawn(renderer, camera);
      await settle(renderer.tiles);
    }
    expect(renderer.tiles.isUpToDate, isTrue);
    moveAll('Board 0', const Offset(4, 2));
    await drawn(renderer, near);
    expect(renderer.tiles.isUpToDate, isFalse);
    await Future<void>.delayed(const Duration(milliseconds: 1800));
    expect(renderer.tiles.isUpToDate, isTrue);
    expectSame(await drawn(renderer, all), await fresh(all), 'from afar');
  });

  test('several changes in a row stay right', () async {
    final renderer = DartUiRenderer(alwaysTiles: true);
    addTearDown(renderer.dispose);
    const camera = Camera(zoom: 0.8);
    await drawn(renderer, camera);
    await settle(renderer.tiles);
    for (var i = 0; i < 12; i++) {
      page = page.withShapes({
        'Board 0.2.3': moved('Board 0.2.3', const Offset(9, -4)),
      });
      final image = await drawn(renderer, camera);
      expectSame(image, await fresh(camera), 'step $i');
      // Now and then, tiles are finished in between.
      if (i % 4 == 3) {
        await Future<void>.delayed(const Duration(milliseconds: 260));
      }
    }
  });

  test('the text that is being edited is left out', () async {
    final renderer = DartUiRenderer(alwaysTiles: true);
    addTearDown(renderer.dispose);
    const camera = Camera();
    await drawn(renderer, camera);
    await settle(renderer.tiles);
    const id = 'Board 0.0.0';
    expectSame(
      await drawn(renderer, camera, skipId: id),
      await fresh(camera, skipId: id),
      'left out',
    );
    expectSame(await drawn(renderer, camera), await fresh(camera), 'back');
  });

  test('while moving, what there is stands in for new tiles', () async {
    final renderer = DartUiRenderer(alwaysTiles: true);
    addTearDown(renderer.dispose);
    await drawn(renderer, const Camera(zoom: 0.5));
    await settle(renderer.tiles);
    for (final camera in const [
      Camera(zoom: 0.6),
      Camera(zoom: 0.9),
      Camera(pan: Offset(-200, 30), zoom: 0.9),
      Camera(pan: Offset(100, 100), zoom: 0.3),
    ]) {
      final image = await drawn(renderer, camera);
      // Blurry, but not empty.
      final expected = await fresh(camera);
      expect(difference(image, expected).$1, inExclusiveRange(0.01, 9));
    }
    const camera = Camera(pan: Offset(100, 100), zoom: 0.3);
    await settle(renderer.tiles);
    expectSame(await drawn(renderer, camera), await fresh(camera), 'sharp');
  });

  test('another page starts without tiles of the last one', () async {
    final renderer = DartUiRenderer(alwaysTiles: true);
    addTearDown(renderer.dispose);
    await drawn(renderer, const Camera());
    await settle(renderer.tiles);
    page = blankDocument('Other', newId).pages.first;
    expectSame(
      await drawn(renderer, const Camera()),
      await fresh(const Camera()),
      'empty',
    );
    make('Only one', const Rect.fromLTWH(10, 10, 100, 100), fill: '#00ff00');
    expectSame(
      await drawn(renderer, const Camera()),
      await fresh(const Camera()),
      'with one shape',
    );
  });

  test('the tiles stay within their budget', () async {
    final area = Offset.zero & size * 20;
    final tiles = TileCache(
      budget: 30 * 512 * 512 * 4,
      onReady: () {},
      draw: (canvas, area, {required isExact}) =>
          canvas.drawRect(area, Paint()..color = const Color(0xFF123456)),
    );
    addTearDown(tiles.dispose);
    for (var i = 0; i < 6; i++) {
      final recorder = ui.PictureRecorder();
      tiles.paint(
        Canvas(recorder),
        size,
        Camera(pan: Offset(-600.0 * i, -500.0 * i)),
        ratio: 1,
        ground: const Color(0xFFFFFFFF),
        content: area,
      );
      recorder.endRecording().dispose();
      await settle(tiles);
      expect(tiles.bytes, lessThanOrEqualTo(tiles.budget));
    }
    expect(tiles.made, greaterThan(30));
  });

  test('when memory runs out, only the visible tiles stay', () async {
    final area = Offset.zero & size * 20;
    final tiles = TileCache(
      onReady: () {},
      draw: (canvas, area, {required isExact}) =>
          canvas.drawRect(area, Paint()..color = const Color(0xFF123456)),
    );
    addTearDown(tiles.dispose);
    bool show(Offset pan) {
      final recorder = ui.PictureRecorder();
      final isDrawn = tiles.paint(
        Canvas(recorder),
        size,
        Camera(pan: pan),
        ratio: 1,
        ground: const Color(0xFFFFFFFF),
        content: area,
      );
      recorder.endRecording().dispose();
      return isDrawn;
    }

    for (var i = 0; i < 4; i++) {
      show(Offset(-size.width * 2 * i, 0));
      await settle(tiles);
    }
    final last = Offset(-size.width * 6, 0);
    expect(show(last), isTrue);
    final before = tiles.bytes;
    tiles.trim();
    expect(tiles.bytes, lessThan(before));
    expect(tiles.bytes, greaterThan(0));
    expect(show(last), isTrue);
  });

  group('tiles are used', () {
    late TilePolicy policy;
    var frame = 0;
    bool took(double time, {double zoom = 0.1}) {
      policy.drew(++frame, zoom);
      return policy.measured(frame, time);
    }

    setUp(() => policy = TilePolicy());

    test('not when the page is fast', () {
      expect(took(120), isFalse, reason: 'the first one loads things');
      for (var i = 0; i < 50; i++) {
        expect(took(i % 10 == 0 ? 30 : 7), isFalse);
      }
      expect(policy.usesTiles(0.1), isFalse);
    });

    test('when it stays slow', () {
      took(10);
      expect([took(18), took(19), took(17)], [false, false, true]);
      expect(policy.usesTiles(0.1), isTrue);
      expect(policy.usesTiles(5), isTrue);
    });

    test('at once when it is very slow', () {
      took(10);
      expect(took(80), isTrue);
    });

    test('until it is fast enough up close', () {
      took(10);
      took(80);
      expect(policy.settled(0.1, 1), isFalse, reason: 'it was slow there');
      expect(policy.settled(1, 9), isFalse, reason: 'the tiles are slow');
      expect(policy.settled(1, 2), isTrue);
      expect(policy.usesTiles(1), isFalse);
      expect(policy.usesTiles(0.9), isTrue);
      expect(took(6, zoom: 1), isFalse);
      expect(took(9, zoom: 2), isFalse);
      expect(policy.usesTiles(1), isFalse);
    });

    test('from the start when there is too much on the page', () {
      policy.expectSlow();
      expect(policy.usesTiles(0.1), isTrue);
      expect(policy.settled(0.1, 30), isFalse);
      expect(policy.settled(1, 2), isTrue);
      expect(policy.usesTiles(1), isFalse);
    });

    test('and that is so with very many shapes', () {
      final some = [
        for (var i = 0; i < 20000; i++)
          createShape(
            id: 'many $i',
            tool: EditorTool.rect,
            rect: Rect.fromLTWH(i % 200 * 10, i ~/ 200 * 10, 8, 8),
            parent: page.root,
          ),
      ];
      expect(DartUiRenderer.isHeavy(page), isFalse);
      final full = page.withShapes({
        for (final shape in some) shape.id: shape,
        kRootId: page.root.patched({
          'shapes': [...page.root.children, for (final shape in some) shape.id],
        }),
      });
      expect(DartUiRenderer.isHeavy(full), isTrue);
    });

    test('again when that was a mistake', () {
      took(10);
      took(80);
      policy.settled(1, 2);
      expect(took(13, zoom: 1), isTrue);
      expect(policy.usesTiles(1), isTrue);
      expect(policy.settled(1, 2), isFalse, reason: 'not over and over');
      expect(policy.settled(2, 2), isTrue);
    });

    test('from other frames, nothing is learned', () {
      expect(policy.measured(999, 500), isFalse);
      expect(policy.usesTiles(0.1), isFalse);
    });
  });
}
