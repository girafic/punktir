import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:flutter_test/flutter_test.dart';
import 'package:punktir/editor/shape_factory.dart';
import 'package:punktir/format/document_edit.dart';
import 'package:punktir/format/json_utils.dart';
import 'package:punktir/model/document.dart';
import 'package:punktir/model/shape.dart';
import 'package:punktir/render/image_store.dart';
import 'package:punktir/render/shape_painter.dart';
import 'package:punktir/spec/svg_export.dart';

/// The font in tests draws every character as a full square. This way every
/// point can be calculated.
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  const size = 200;
  late PenpotPage page;

  setUp(() => page = blankDocument('Test', newId).pages.first);

  /// A square from 40 to 140 in blue.
  Shape letter({
    List<Json> fills = const [
      {'fillColor': '#0000ff', 'fillOpacity': 1},
    ],
    Json shadow = const {},
    List<Json> strokes = const [],
  }) =>
      createShape(
        id: newId(),
        tool: EditorTool.text,
        rect: const ui.Rect.fromLTWH(40, 40, 100, 100),
        parent: page.root,
      ).patched({
        'growType': 'fixed',
        'strokes': strokes,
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
                      'fontId': 'gfont-test',
                      'fontFamily': 'FlutterTest',
                      'fontSize': '100',
                      'lineHeight': '1',
                      'letterSpacing': '0',
                      'fills': fills,
                    },
                  ],
                },
              ],
            },
          ],
        },
        'shadow': [
          {
            'id': newId(),
            'style': 'inner-shadow',
            'offsetX': 10,
            'offsetY': 20,
            'blur': 0,
            'spread': 0,
            'hidden': false,
            'color': {'color': '#ff0000', 'opacity': 1},
            ...shadow,
          },
        ],
      });

  Future<int Function(int x, int y)> paint(
    Shape shape, {
    ShapePart part = ShapePart.all,
  }) async {
    final recorder = ui.PictureRecorder();
    ShapePainter(
      page,
      ImageStore(onLoaded: (_) {}),
    ).paintPart(ui.Canvas(recorder), shape, part);
    final image = await recorder.endRecording().toImage(size, size);
    final data = (await image.toByteData(
      format: ui.ImageByteFormat.rawStraightRgba,
    ))!;
    image.dispose();
    return (int x, int y) => data.getUint32((y * size + x) * 4, Endian.big);
  }

  const blue = 0x0000FFFF;
  const red = 0xFF0000FF;
  const clear = 0x00000000;

  test('top and left, where the shifted outline is missing', () async {
    final at = await paint(letter());
    expect(at(45, 100), red);
    expect(at(100, 55), red);
    expect(at(55, 65), blue);
    expect(at(135, 135), blue);
    // Outside the letters it stays empty.
    expect(at(35, 100), clear);
    expect(at(100, 35), clear);
    expect(at(145, 145), clear);
  });

  test('spread pushes the shadow inwards', () async {
    final at = await paint(letter(shadow: {'spread': 6}));
    expect(at(53, 100), red);
    expect(at(58, 100), blue);
    expect(at(100, 63), red);
    expect(at(100, 68), blue);
  });

  test('blurred, but never beyond the edge', () async {
    final at = await paint(letter(shadow: {'offsetX': 0, 'blur': 20}));
    int redAt(int x, int y) => at(x, y) >> 24;
    expect(redAt(90, 42), greaterThan(redAt(90, 60)));
    expect(redAt(90, 60), greaterThan(redAt(90, 75)));
    expect(at(90, 110), blue);
    expect(at(90, 36), clear);
  });

  test('translucent text gets the full shadow', () async {
    final at = await paint(
      letter(
        fills: const [
          {'fillColor': '#0000ff', 'fillOpacity': 0.5},
        ],
      ),
    );
    expect(at(45, 100), red);
    expect(at(100, 100) & 0xFF, closeTo(128, 1));
    expect(at(100, 100) >> 24, 0);
  });

  test('without fill and stroke no shadow', () async {
    final at = await paint(letter(fills: const []));
    expect(at(45, 100), clear);
  });

  test('the stroke belongs to the outline', () async {
    final shape = letter(
      strokes: const [
        {
          'strokeColor': '#00ff00',
          'strokeOpacity': 1,
          'strokeAlignment': 'outer',
          'strokeStyle': 'solid',
          'strokeWidth': 10,
        },
      ],
    );
    final at = await paint(shape);
    // The outline reaches from 30 to 150, the shadow to 40 and 50.
    expect(at(35, 100), red);
    expect(at(45, 100), blue);
    expect(at(100, 45), red);
    expect(at(100, 55), blue);
    expect(at(146, 100), 0x00FF00FF);
  });

  test('on its own, as the PDF needs it', () async {
    final at = await paint(letter(), part: ShapePart.innerShadows);
    expect(at(45, 100), red);
    expect(at(100, 100), clear);
  });

  group('On groups', () {
    /// Two squares from 40 to 80 and 100 to 140, the second one half
    /// transparent.
    Shape pair({bool masked = false}) {
      const id = 'cluster';
      Shape square(String name, double left, num opacity) =>
          createShape(
            id: name,
            tool: EditorTool.rect,
            rect: ui.Rect.fromLTWH(left, 40, 40, 100),
            parent: page.root,
          ).patched({
            'parentId': id,
            'fills': [
              {'fillColor': '#0000ff', 'fillOpacity': opacity},
            ],
          });
      final first = square('one', 40, 1);
      final second = square('two', 100, 0.5);
      final group =
          createGroup(
            id: id,
            name: id,
            rect: const ui.Rect.fromLTWH(40, 40, 100, 100),
            parent: page.root,
          ).patched({
            'shapes': [first.id, second.id],
            if (masked) 'maskedGroup': true,
            'shadow': letter().json['shadow'],
          });
      page = page.withShapes({first.id: first, second.id: second, id: group});
      return group;
    }

    test(
      'every part gets its edge, a translucent one too',
      () async {
        final at = await paint(pair());
        // The outline lies 10 further to the right and 20 further down.
        for (final left in const [40, 100]) {
          expect(at(left + 5, 100), red);
          expect(at(left + 20, 50), red);
          expect(at(left + 20, 65) >> 24, 0);
        }
        expect(at(60, 100), blue);
        expect(at(120, 100) & 0xFF, closeTo(128, 1));
        // There is nothing between and beside them.
        expect(at(90, 100), clear);
        expect(at(35, 100), clear);
        expect(at(145, 100), clear);
      },
    );

    test('in a mask, what is visible of it counts', () async {
      final group = pair(masked: true);
      page = page.withShapes({'two': page['two']!.translated(-40, 0)});
      // The mask reaches to 80, the content starts at 60.
      final at = await paint(group);
      expect(at(55, 100), clear);
      expect(at(65, 100), red);
      expect(at(75, 100) >> 24, 0);
      expect(at(85, 100), clear);
    });

    test('SVG and PDF know it too', () async {
      final group = pair();
      final svg = SvgExport(page, imageUrl: (_) => null).write([group]);
      expect(svg, contains('filter="url(#inner-shadow'));
      expect(svg, contains('result="solid"'));
      final at = await paint(group, part: ShapePart.innerShadows);
      expect(at(45, 100), red);
      expect(at(60, 100), clear);
    });
  });

  test('SVG: one filter around text and stroke', () {
    final svg = SvgExport(page, imageUrl: (_) => null).write([
      letter(
        strokes: const [
          {
            'strokeColor': '#00ff00',
            'strokeOpacity': 1,
            'strokeAlignment': 'center',
            'strokeStyle': 'solid',
            'strokeWidth': 4,
          },
        ],
      ),
    ]);
    final start = svg.indexOf('filter="url(#inner-shadow');
    expect(start, greaterThan(0));
    final group = svg.substring(start);
    expect(group.indexOf('#00ff00'), greaterThan(0));
    expect(group.indexOf('#0000ff'), lessThan(group.indexOf('#00ff00')));
    // Opaque text needs no sharpened silhouette.
    expect(svg, isNot(contains('result="solid"')));
  });
}
