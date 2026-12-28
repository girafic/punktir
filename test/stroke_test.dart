import 'dart:io';
import 'dart:ui' as ui;
import 'dart:ui' show Offset, Rect;

import 'package:flutter_test/flutter_test.dart';
import 'package:punktir/editor/editor_controller.dart';
import 'package:punktir/editor/paint_edit.dart';
import 'package:punktir/editor/token_apply.dart';
import 'package:punktir/format/json_utils.dart';
import 'package:punktir/format/penpot_package.dart';
import 'package:punktir/model/paint_source.dart';
import 'package:punktir/model/shape.dart';
import 'package:punktir/render/image_store.dart';
import 'package:punktir/render/png_export.dart';
import 'package:punktir/render/shape_painter.dart';
import 'package:punktir/render/side_strokes.dart';
import 'package:punktir/render/svg_markup.dart';

Json _stroke(
  List<num> sides, {
  String align = 'inner',
  String style = 'solid',
}) => {
  'strokeColor': '#000000',
  'strokeOpacity': 1,
  'strokeAlignment': align,
  'strokeStyle': style,
  'strokeWidth': sides.first,
  for (final (i, side) in sides.indexed) StrokeSpec.sideKeys[i]: side,
};

SideStrokes _sides(
  List<num> widths, {
  String align = 'inner',
  String style = 'solid',
  List<double> radii = const [0, 0, 0, 0],
  List<double>? profile,
}) => SideStrokes.of(
  const Rect.fromLTWH(0, 0, 100, 60),
  radii,
  StrokeSpec.parse(
    _stroke(widths, align: align, style: style),
    allowSides: true,
  )!,
  profile: profile,
);

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  group('Stroke width per side', () {
    test('only counts on rectangles and boards, and only if they differ', () {
      StrokeSpec? parse(Json json) => StrokeSpec.parse(json, allowSides: true);
      expect(parse(_stroke([1, 2, 3, 4]))!.sides, [1, 2, 3, 4]);
      expect(parse(_stroke([1, 2, 3, 4], align: 'outer'))!.outset, 4);
      expect(parse(_stroke([2, 2, 2, 2]))!.sides, isNull);
      expect(StrokeSpec.parse(_stroke([1, 2, 3, 4]))!.sides, isNull);
      // If a side is missing, the width for all applies there.
      expect(
        parse(
          {
            ..._stroke([1, 2, 3, 4]),
          }..remove('strokeWidthLeft'),
        )!.sides,
        [1, 2, 3, 1],
      );
      // Nothing at the top, but at the bottom.
      expect(parse(_stroke([0, 0, 3, 0]))!.sides, [0, 0, 3, 0]);
      expect(parse(_stroke([0, 0, 0, 0])), isNull);
    });

    test('lies inside, centered and outside', () {
      final inner = _sides([2, 4, 6, 8]).outline;
      for (final (point, inside) in const [
        (Offset(50, 1), true),
        (Offset(50, 3), false),
        (Offset(97, 30), true),
        (Offset(95, 30), false),
        (Offset(50, 55), true),
        (Offset(50, 53), false),
        (Offset(7, 30), true),
        (Offset(9, 30), false),
        (Offset(-1, 30), false),
      ]) {
        expect(inner.contains(point), inside, reason: '$point');
      }
      final outer = _sides([2, 4, 6, 8], align: 'outer').outline;
      expect(outer.getBounds(), const Rect.fromLTRB(-8, -2, 104, 66));
      expect(outer.contains(const Offset(1, 30)), isFalse);
      final center = _sides([2, 4, 6, 8], align: 'center').outline;
      expect(center.getBounds(), const Rect.fromLTRB(-4, -1, 102, 63));
      expect(center.contains(const Offset(3, 30)), isTrue);
      // Wider than the rectangle: everything filled.
      expect(
        _sides([40, 0, 40, 0]).outline.contains(const Offset(50, 30)),
        isTrue,
      );
    });

    test('follows the radii', () {
      final path = _sides([4, 4, 4, 10], radii: const [20, 0, 0, 0]).outline;
      expect(path.contains(const Offset(1, 1)), isFalse);
      expect(path.contains(const Offset(99, 1)), isTrue);
      // The inner arc is smaller by 10 on the left and by 4 at the top.
      expect(path.contains(const Offset(11, 11)), isTrue);
      expect(path.contains(const Offset(16, 16)), isFalse);
    });

    test('dashes and dots work out on every side', () {
      final dashes = fittedDashes(100, [10, 10]).toList();
      expect(dashes.first.$1, 0);
      expect(dashes.last.$2, closeTo(100, 1e-6));
      expect(dashes, hasLength(6));
      expect(fittedDashes(5, [10, 10]).toList(), [(0.0, 5.0)]);
      expect(fittedDashes(5, [0, 0]).toList(), [(0.0, 5.0)]);
      final dots = fittedDots(100, 9).toList();
      expect(dots, hasLength(12));
      expect(dots.last, 100);

      final top = _sides([10, 0, 0, 0], style: 'dashed').outline;
      expect(top.contains(const Offset(1, 5)), isTrue);
      expect(top.contains(const Offset(99, 5)), isTrue);
      expect(top.contains(const Offset(50, 30)), isFalse);
      // 100 units with 20 + 20: three dashes with two gaps between them.
      expect(top.contains(const Offset(30, 5)), isFalse);
      expect(top.contains(const Offset(50, 5)), isTrue);
    });

    test('several strokes share the corners on the diagonal', () {
      final alone = _sides([10, 0, 0, 0]).outline;
      expect(alone.contains(const Offset(2, 8)), isTrue);
      final a = StrokeSpec.parse(_stroke([10, 0, 0, 0]), allowSides: true)!;
      final b = StrokeSpec.parse(_stroke([0, 0, 0, 10]), allowSides: true)!;
      expect(SideStrokes.profileOf([a]), isNull);
      final profile = SideStrokes.profileOf([a, b])!;
      expect(profile, [10, 0, 0, 10]);
      final top = _sides([10, 0, 0, 0], profile: profile).outline;
      final left = _sides([0, 0, 0, 10], profile: profile).outline;
      for (final (point, onTop) in const [
        (Offset(8, 2), true),
        (Offset(2, 8), false),
        (Offset(95, 5), true),
        (Offset(5, 55), false),
      ]) {
        expect(top.contains(point), onTop, reason: 'top $point');
        expect(left.contains(point), !onTop, reason: 'left $point');
      }
    });

    test('changing one side creates all four', () {
      final one = withStrokeSide(
        {'strokeWidth': 2, 'strokeColor': '#000000'},
        'strokeWidthLeft',
        5,
      );
      expect(one, {
        'strokeColor': '#000000',
        'strokeWidth': 2,
        'strokeWidthTop': 2,
        'strokeWidthRight': 2,
        'strokeWidthBottom': 2,
        'strokeWidthLeft': 5,
      });
      expect(withStrokeSide(one, 'strokeWidthTop', 7)['strokeWidth'], 7);
      expect(StrokeSpec.sidesOf(withStrokeWidth(one, 3)), isNull);
    });

    test('only detaches the token of the changed side', () {
      final editor = EditorController()
        ..open(
          PenpotPackage.decode(File('assets/demo.penpot').readAsBytesSync()),
        );
      final id = editor.page!.objects.values
          .firstWhere((s) => s.name == 'Corner radii')
          .id;
      Shape now() => editor.page![id]!;
      editor
        ..select([id])
        ..updateSelected(
          'tokens',
          (s) => s.patched({
            'strokes': [
              _stroke([1, 1, 1, 1]),
            ],
            'appliedTokens': {
              for (final side in StrokeSpec.sideKeys) side: 'line',
            },
          }),
        )
        ..updateSelected(
          'Top',
          (s) => patchPaint(
            s,
            PaintKind.stroke,
            0,
            (e) => withStrokeSide(e, 'strokeWidthTop', 4),
          ),
        );
      expect(appliedTokens(now()).keys, [
        'strokeWidthRight',
        'strokeWidthBottom',
        'strokeWidthLeft',
      ]);
      editor.updateSelected(
        'All',
        (s) => patchPaint(s, PaintKind.stroke, 0, (e) => withStrokeWidth(e, 9)),
      );
      expect(appliedTokens(now()), isEmpty);
    });
  });

  group('Embedded SVG', () {
    final document = PenpotPackage.decode(
      File('assets/demo.penpot').readAsBytesSync(),
    );
    final page = document.pages.first;
    final box = page.objects.values.firstWhere((s) => s.name == 'Corner radii');

    Shape raw(Json content, [Json more = const {}]) => box.patched({
      'type': 'svg-raw',
      'fills': <Object>[],
      'strokes': <Object>[],
      'content': content,
      ...more,
    });

    test('writes attributes the way SVG knows them', () {
      final svg = svgMarkup(
        page,
        raw(
          {
            'tag': 'svg',
            'attrs': {'viewBox': '0 0 20 10', 'width': '40'},
            'content': [
              {
                'tag': 'g',
                'attrs': {
                  'style': {'fillOpacity': '0.5'},
                  'strokeWidth': 2,
                },
                'content': [
                  {
                    'tag': 'rect',
                    'attrs': {'width': 20, 'height': 10, 'data': '"<&'},
                  },
                ],
              },
              {'tag': 'script', 'content': 'alert(1)'},
            ],
          },
          {
            'svgDefs': {
              'gradient': {
                'tag': 'linearGradient',
                'attrs': {'gradientUnits': 'userSpaceOnUse'},
              },
            },
          },
        ),
      )!;
      expect(svg.box.size, const ui.Size(20, 10));
      expect(svg.clips, isTrue);
      expect(
        svg.xml,
        contains(
          '<g fill-opacity="0.5" stroke-width="2">'
          '<rect width="20" height="10" data="&quot;&lt;&amp;"/></g></svg>',
        ),
      );
      expect(
        svg.xml,
        contains(
          '<linearGradient gradientUnits="userSpaceOnUse" id="gradient"',
        ),
      );
      expect(svg.xml, isNot(contains('script')));
      expect(svgMarkup(page, raw({'tag': 'defs'})), isNull);
      expect(svgMarkup(page, raw({'tag': 'svg'})), isNull);
    });

    test('is in the PNG', () async {
      final shape = raw({
        'tag': 'svg',
        'attrs': {'viewBox': '0 0 2 1'},
        'content': [
          {
            'tag': 'rect',
            'attrs': {'width': 1, 'height': 1, 'fill': '#ff0000'},
          },
          {
            'tag': 'rect',
            'attrs': {'x': 1, 'width': 1, 'height': 1, 'fill': '#0000ff'},
          },
        ],
      });
      final changed = page.withShapes({shape.id: shape});
      final png = await renderPng(
        changed,
        ShapePainter.boundsForExport(changed, shape),
        ImageStore(onLoaded: (_) {}),
        shapeId: shape.id,
        scale: 1,
      );
      final codec = await ui.instantiateImageCodec(png);
      final image = (await codec.getNextFrame()).image;
      final data = (await image.toByteData())!;
      int pixel(double x) => data.getUint32(
        (image.height ~/ 2 * image.width + (image.width * x).round()) * 4,
      );
      expect(pixel(0.25), 0xFF0000FF);
      expect(pixel(0.75), 0x0000FFFF);
    });
  });
}
