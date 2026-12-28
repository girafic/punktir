import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:flutter/rendering.dart';
import 'package:flutter/widgets.dart';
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
import 'package:punktir/spec/css.dart';
import 'package:punktir/spec/svg_export.dart';

/// Black on the left up to x = 100, the background on the right. A disc above
/// it.
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  const size = 200;
  const white = ui.Color(0xFFFFFFFF);
  late PenpotPage page;

  setUp(() => page = blankDocument('Test', newId).pages.first);

  Shape make(
    String name,
    ui.Rect rect, {
    EditorTool tool = EditorTool.rect,
    String? fill,
    String? parent,
    double blur = 0,
    Json more = const {},
  }) {
    final owner = parent == null ? page.root : page[parent]!;
    final shape = createShape(id: name, tool: tool, rect: rect, parent: owner)
        .patched({
          'name': name,
          'fills': [
            if (fill != null) {'fillColor': fill, 'fillOpacity': 1},
          ],
          if (blur > 0)
            'backgroundBlur': {
              'id': newId(),
              'type': 'background-blur',
              'value': blur,
              'hidden': false,
            },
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

  void dark({String? parent}) => make(
    'Dark',
    const ui.Rect.fromLTWH(0, 0, 100, 200),
    fill: '#000000',
    parent: parent,
  );

  Shape pane({double blur = 20, String? parent, Json more = const {}}) => make(
    'Pane',
    const ui.Rect.fromLTWH(50, 50, 100, 100),
    blur: blur,
    parent: parent,
    more: more,
  );

  Future<List<int> Function(int x, int y)> draw({ui.Color? ground}) async {
    final images = ImageStore(onLoaded: (_) {});
    addTearDown(images.dispose);
    final recorder = ui.PictureRecorder();
    final canvas = ui.Canvas(recorder);
    if (ground != null) canvas.drawColor(ground, ui.BlendMode.src);
    final below = <Shape>[];
    for (final id in page.root.children) {
      ShapePainter(
        page,
        images,
        below: [...below],
        ground: ground,
      ).paint(canvas, page[id]!);
      below.add(page[id]!);
    }
    final image = await recorder.endRecording().toImage(size, size);
    final pixels = await Pixels.of(image);
    image.dispose();
    return (int x, int y) =>
        pixels.rgba.sublist((y * size + x) * 4, (y * size + x) * 4 + 4);
  }

  /// `backgroundBlur` 20 is 20 / √3 + 0.5 ≈ 12 pixels of standard deviation.
  test('blurred inside the outline, sharp beside it', () async {
    dark();
    pane();
    final at = await draw(ground: white);
    expect(at(100, 100)[0], closeTo(128, 8));
    // One standard deviation before the edge: 16 % bright.
    expect(at(88, 100)[0], closeTo(41, 8));
    expect(at(112, 100)[0], closeTo(214, 8));
    expect(at(99, 20)[0], 0);
    expect(at(101, 20)[0], 255);
    expect(at(99, 160)[0], 0);
  });

  test('without a background, transparent stays transparent', () async {
    dark();
    pane();
    final at = await draw();
    // Nothing remains of the sharp edge below it.
    expect(at(88, 100)[3], closeTo(214, 8));
    expect(at(112, 100)[3], closeTo(41, 8));
    expect(at(110, 20)[3], 0);
  });

  test('hidden or 0 changes nothing', () async {
    dark();
    pane(
      more: {
        'backgroundBlur': {'value': 20, 'hidden': true},
      },
    );
    final at = await draw(ground: white);
    expect(at(99, 100)[0], 0);
    expect(at(101, 100)[0], 255);
  });

  test(
    'what lies in front stays sharp and is missing in the background',
    () async {
      dark();
      pane();
      make(
        'In front',
        const ui.Rect.fromLTWH(120, 60, 20, 20),
        fill: '#ff0000',
      );
      final at = await draw(ground: white);
      expect(at(121, 61), [255, 0, 0, 255]);
      final [r, g, b, _] = at(119, 70);
      expect((r - g).abs() + (g - b).abs(), 0);
    },
  );

  test('the stroke belongs to the outline', () async {
    dark();
    pane(
      more: {
        'strokes': [
          {
            'strokeColor': '#ffffff',
            'strokeOpacity': 0.01,
            'strokeAlignment': 'outer',
            'strokeStyle': 'solid',
            'strokeWidth': 20,
          },
        ],
      },
    );
    final at = await draw(ground: white);
    expect(at(100, 35)[0], closeTo(128, 30));
    expect(at(99, 25)[0], 0);
  });

  test('text: only below the characters', () async {
    dark();
    make(
      'Text',
      const ui.Rect.fromLTWH(50, 50, 100, 100),
      tool: EditorTool.text,
      blur: 20,
      more: {
        'growType': 'fixed',
        'content': {
          'type': 'root',
          'children': [
            {
              'type': 'paragraph-set',
              'children': [
                {
                  'type': 'paragraph',
                  'children': [
                    {
                      'text': 'X',
                      'fontFamily': 'FlutterTest',
                      'fontSize': '80',
                      'lineHeight': '1',
                      'fills': [
                        {'fillColor': '#ffffff', 'fillOpacity': 0.01},
                      ],
                    },
                  ],
                },
              ],
            },
          ],
        },
      },
    );
    final at = await draw(ground: white);
    expect(at(88, 60)[0], closeTo(41, 10));
    expect(at(99, 140)[0], 0);
  });

  test('only sees its own layer', () async {
    dark();
    make(
      'Group',
      const ui.Rect.fromLTWH(0, 0, 200, 200),
      more: {'type': 'group', 'opacity': 0.5},
    );
    make(
      'Green',
      const ui.Rect.fromLTWH(50, 50, 50, 100),
      fill: '#00ff00',
      parent: 'Group',
    );
    pane(parent: 'Group');
    final at = await draw(ground: white);
    // The black below it stays sharp, only the green is blurred.
    expect(at(99, 100)[0], lessThan(10));
    expect(at(101, 100)[0], greaterThan(150));
    expect(at(112, 100)[1], greaterThan(at(112, 100)[0]));
  });

  test('in a board including its fill', () async {
    make(
      'Board',
      const ui.Rect.fromLTWH(0, 0, 200, 200),
      tool: EditorTool.board,
      fill: '#ffffff',
    );
    dark(parent: 'Board');
    pane(parent: 'Board');
    final at = await draw();
    expect(at(88, 100), [
      for (var i = 0; i < 3; i++) closeTo(41, 8),
      closeTo(255, 1),
    ]);
  });

  test('many panes on top of each other stay fast', () async {
    dark();
    for (var i = 0; i < 14; i++) {
      make('Pane $i', ui.Rect.fromLTWH(20.0 + i, 20.0 + i, 150, 150), blur: 8);
    }
    final watch = Stopwatch()..start();
    final at = await draw(ground: white);
    expect(watch.elapsed, lessThan(const Duration(seconds: 20)));
    expect(at(100, 100)[0], closeTo(128, 12));
  });

  test('on its own, as the PDF needs it', () async {
    dark();
    make(
      'Group',
      const ui.Rect.fromLTWH(0, 0, 200, 200),
      more: {'type': 'group'},
    );
    make(
      'Blue',
      const ui.Rect.fromLTWH(0, 0, 100, 200),
      fill: '#0000ff',
      parent: 'Group',
    );
    pane(parent: 'Group');
    final images = ImageStore(onLoaded: (_) {});
    addTearDown(images.dispose);
    final pixels = await renderPixels(
      page,
      const ui.Rect.fromLTWH(0, 0, 200, 200),
      images,
      shapeId: 'Pane',
      rootId: 'Group',
      part: ShapePart.backdrop,
    );
    List<int> at(int x, int y) =>
        pixels.rgba.sublist((y * size + x) * 4, (y * size + x) * 4 + 4);
    expect(at(60, 100)[2], 255);
    expect(at(60, 100)[3], greaterThan(245));
    expect(at(112, 100)[3], closeTo(41, 8));
    expect(at(20, 100)[3], 0);
  });

  test('SVG: the background is there once more, blurred', () {
    make(
      'Board',
      const ui.Rect.fromLTWH(0, 0, 200, 200),
      tool: EditorTool.board,
      fill: '#ffffff',
    );
    dark(parent: 'Board');
    pane(parent: 'Board');
    make(
      'In front',
      const ui.Rect.fromLTWH(120, 60, 20, 20),
      fill: '#ff0000',
      parent: 'Board',
    );
    String write(String id) =>
        SvgExport(page, imageUrl: (_) => null).write([page[id]!]);
    final svg = write('Board');
    expect('#000000'.allMatches(svg), hasLength(2));
    expect('#ff0000'.allMatches(svg), hasLength(1));
    expect(svg, contains('stdDeviation="12.047"'));
    expect(svg, contains('mask="url(#behind-'));
    // Exported on its own, there is nothing behind it.
    expect(write('Pane'), isNot(contains('feGaussianBlur')));
    final css = CssWriter(page, imageUrl: (id) => id);
    expect(css.valueOf(page['Pane']!, 'backdrop-filter'), 'blur(20px)');
  });

  testWidgets('the canvas redraws when something below changes', (
    tester,
  ) async {
    dark();
    pane();
    final renderer = DartUiRenderer();
    addTearDown(renderer.dispose);
    final camera = ValueNotifier(const Camera());
    addTearDown(camera.dispose);
    final key = GlobalKey();
    Future<int> show() async {
      await tester.pumpWidget(
        Center(
          child: RepaintBoundary(
            key: key,
            child: SizedBox(
              width: 200,
              height: 200,
              child: renderer.buildView(page: page, camera: camera),
            ),
          ),
        ),
      );
      final boundary =
          key.currentContext!.findRenderObject()! as RenderRepaintBoundary;
      late Uint8List rgba;
      await tester.runAsync(() async {
        final image = await boundary.toImage();
        rgba = (await Pixels.of(image)).rgba;
        image.dispose();
      });
      return rgba[(100 * 200 + 60) * 4];
    }

    expect(await show(), lessThan(10));
    page = page.withShapes({
      'Dark': page['Dark']!.patched({
        'fills': [
          {'fillColor': '#ffffff', 'fillOpacity': 1},
        ],
      }),
    });
    expect(await show(), greaterThan(230));
  });
}
