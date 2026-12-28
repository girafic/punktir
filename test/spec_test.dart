import 'dart:convert';
import 'dart:io';
import 'dart:ui';

import 'package:archive/archive.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:punktir/editor/editor_controller.dart';
import 'package:punktir/format/json_utils.dart';
import 'package:punktir/format/penpot_package.dart';
import 'package:punktir/format/svg_document.dart';
import 'package:punktir/mcp/editor_tools.dart';
import 'package:punktir/model/shape.dart';
import 'package:punktir/model/svg_path.dart';
import 'package:punktir/render/outline.dart';
import 'package:punktir/render/shape_painter.dart';
import 'package:punktir/render/text_layout.dart';
import 'package:punktir/spec/css.dart';
import 'package:punktir/spec/css_values.dart';
import 'package:punktir/spec/export_files.dart';
import 'package:punktir/spec/html.dart';
import 'package:punktir/spec/style_sections.dart';
import 'package:punktir/spec/svg_export.dart';
import 'package:punktir/spec/web_fonts.dart';
import 'package:punktir/ui/code_view.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late EditorController editor;

  setUp(() {
    editor = EditorController()
      ..open(
        PenpotPackage.decode(File('assets/demo.penpot').readAsBytesSync()),
      );
  });
  tearDown(() => editor.dispose());

  /// Creates [spec] to the right of the demo.
  Future<Shape> create(Json spec) async {
    await EditorTools(
      editor,
      render: (page, area, {shapeId, required scale}) async => const [],
    ).tools.firstWhere((tool) => tool.name == 'create_shapes').run({
      'shapes': [
        {'x': 2000, 'y': 0, ...spec},
      ],
    });
    return editor.selectedShapes.single;
  }

  Shape child(Shape parent, String name) => parent.children
      .map((id) => editor.page![id]!)
      .firstWhere((shape) => shape.name == name);

  CssWriter css({
    Iterable<Shape> roots = const [],
    ColorFormat colors = ColorFormat.hex,
  }) => CssWriter(
    editor.page!,
    imageUrl: (id) => 'image.png',
    colors: colors,
    roots: roots,
  );
  String svg(Shape shape) =>
      SvgExport(editor.page!, imageUrl: (_) => null).write([shape]);

  group('CSS', () {
    test('colors in all notations', () {
      const color = Color.fromRGBO(105, 17, 212, 0.5);
      expect(cssColor(color, ColorFormat.hex), '#6911d480');
      expect(cssColor(color, ColorFormat.rgba), 'rgba(105, 17, 212, 0.5)');
      expect(cssColor(color, ColorFormat.hsla), 'hsla(267, 85%, 45%, 0.5)');
      expect(cssColor(const Color(0xFF6911D4), ColorFormat.hex), '#6911d4');
    });

    test('gradients only reach as far as in the design', () {
      Json gradient(double from, double to, [String type = 'linear']) => {
        'type': type,
        'startX': from,
        'startY': 0.5,
        'endX': to,
        'endY': 0.5,
        'width': 1,
        'stops': [
          {'color': '#000000', 'offset': 0, 'opacity': 1},
          {'color': '#ffffff', 'offset': 1, 'opacity': 1},
        ],
      };
      expect(
        cssGradient(
          gradient(0.25, 0.75),
          const Size(200, 100),
          ColorFormat.hex,
        ),
        'linear-gradient(90deg, #000000 25%, #ffffff 75%)',
      );
      // From the middle to the right: half as wide, and across in proportion.
      expect(
        cssGradient(
          gradient(0.5, 1, 'radial'),
          const Size(200, 100),
          ColorFormat.hex,
        ),
        'radial-gradient(ellipse 50% 50% at 50% 50%, #000000 0%, #ffffff 100%)',
      );
    });

    test('flex layout with children that fill and are rotated', () async {
      final board = await create({
        'type': 'board',
        'name': 'Card large',
        'width': 300,
        'height': 100,
        'radius': 8,
        'fills': ['#ffffff'],
        'layout': {
          'type': 'flex',
          'gap': 8,
          'padding': [10, 20],
          'align': 'center',
        },
        'children': [
          {
            'type': 'rect',
            'name': 'fills',
            'height': 40,
            'sizing': {'width': 'fill'},
          },
          {
            'type': 'rect',
            'name': 'rotates',
            'width': 30,
            'height': 30,
            'rotation': 45,
          },
          {
            'type': 'rect',
            'name': 'free',
            'absolute': true,
            'x': 5,
            'y': 6,
            'width': 10,
            'height': 10,
          },
        ],
      });
      final writer = css(roots: [board]);
      String? of(Shape shape, String property) =>
          writer.valueOf(shape, property);
      expect(of(board, 'position'), 'relative');
      expect(of(board, 'left'), isNull);
      expect(of(board, 'display'), 'flex');
      expect(of(board, 'padding'), '10px 20px');
      expect(of(board, 'gap'), '8px');
      expect(of(board, 'width'), '300px');
      final fills = child(board, 'fills');
      expect(of(fills, 'flex'), '1');
      expect(of(fills, 'width'), isNull);
      expect(of(fills, 'position'), isNull);
      expect(of(fills, 'flex-shrink'), isNull);
      final turned = child(board, 'rotates');
      expect(writer.hasWrapper(turned), isTrue);
      expect(of(turned, 'transform'), 'translate(-50%, -50%) rotate(45deg)');
      expect(writer.rulesFor(turned), contains('-wrapper > * {'));
      final free = child(board, 'free');
      expect(of(free, 'position'), 'absolute');
      expect((of(free, 'left'), of(free, 'top')), ('5px', '6px'));

      // Without defaults that apply anyway.
      expect(writer.rulesFor(board), isNot(contains('nowrap')));
      expect(CssWriter.selectorOf(board), startsWith('card-large-'));
    });

    test('children count from the inner edge of the border', () async {
      final board = await create({
        'type': 'board',
        'width': 100,
        'height': 100,
        'strokes': [
          {'color': '#000000', 'width': 4, 'align': 'inner'},
        ],
        'children': [
          {'type': 'rect', 'name': 'a', 'x': 10, 'y': 20, 'width': 5},
        ],
      });
      final writer = css(roots: [board]);
      expect(writer.valueOf(board, 'border'), '4px solid #000000');
      expect(writer.valueOf(child(board, 'a'), 'left'), '6px');
      expect(writer.valueOf(child(board, 'a'), 'top'), '16px');
    });

    test('grid with cells set by hand', () async {
      final board = await create({
        'type': 'board',
        'width': 300,
        'height': 200,
        'layout': {
          'type': 'grid',
          'columns': ['2fr', '100px', 'auto'],
          'rows': ['1fr', '25%'],
          'rowGap': 4,
          'columnGap': 8,
        },
        'children': [
          {
            'type': 'rect',
            'name': 'wide',
            'cell': {'row': 1, 'column': 1, 'columnSpan': 2},
            'sizing': {'width': 'fill'},
          },
        ],
      });
      final writer = css(roots: [board]);
      expect(writer.valueOf(board, 'grid-template-columns'), '2fr 100px auto');
      expect(writer.valueOf(board, 'grid-template-rows'), '1fr 25%');
      expect(writer.valueOf(board, 'gap'), isNull);
      expect(writer.valueOf(board, 'row-gap'), '4px');
      expect(writer.valueOf(board, 'column-gap'), '8px');
      final wide = child(board, 'wide');
      expect(writer.valueOf(wide, 'grid-column'), '1 / 3');
      expect(writer.valueOf(wide, 'justify-self'), 'stretch');
      expect(writer.valueOf(wide, 'width'), isNull);
    });

    test('what CSS cannot do becomes SVG', () async {
      final path = await create({'type': 'path', 'd': 'M0 0L40 0L40 30Z'});
      expect(CssWriter.needsSvg(path), isTrue);
      final outside = await create({
        'type': 'rect',
        'strokes': [
          {'color': '#000000', 'width': 2, 'align': 'outer'},
        ],
      });
      expect(CssWriter.needsSvg(outside), isTrue);
      final html = htmlOf(editor.page!, [outside], imageUrl: (_) => '');
      expect(html, contains('<svg '));
      // The browser rounds sizes, the length must not shrink along.
      expect(html, contains('preserveAspectRatio="none"'));
      expect(svg(outside), isNot(contains('preserveAspectRatio')));
      final plain = await create({'type': 'rect'});
      expect(CssWriter.needsSvg(plain), isFalse);
      expect(
        htmlOf(editor.page!, [plain], imageUrl: (_) => ''),
        isNot(contains('<svg ')),
      );
    });

    test('text: common things on the field, different ones on spans', () async {
      final text = await create({
        'type': 'text',
        'text': 'Hello <Team> & more',
        'fontFamily': 'Work Sans',
        'fontWeight': 600,
        'fontSize': 20,
        'textAlign': 'center',
        'fills': ['#112233'],
      });
      final rules = css(roots: [text]).rulesFor(text);
      expect(rules, contains('font-family: "Work Sans", sans-serif;'));
      expect(rules, contains('font-weight: 600;'));
      expect(rules, contains('text-align: center;'));
      expect(rules, contains('color: #112233;'));
      expect(rules, isNot(contains('.t0-0')));
      expect(
        htmlOf(editor.page!, [text], imageUrl: (_) => ''),
        contains('<p>Hello &lt;Team&gt; &amp; more</p>'),
      );
      expect(
        googleFontsUrl([text]),
        'https://fonts.googleapis.com/css2?family=Work+Sans:wght@600'
        '&display=swap',
      );
    });

    test(
      'text with several fills: on top of each other as a background',
      () async {
        final text = await create({
          'type': 'text',
          'text': 'Colorful',
          'fills': [
            {'color': '#112233', 'opacity': 0.5},
            '#ff0000',
          ],
        });
        final rules = css(roots: [text]).rulesFor(text);
        expect(rules, contains('background-clip: text;'));
        expect(rules, contains('color: transparent;'));
        // A color may only be at the very bottom, above that an image is needed.
        expect(
          rules,
          contains(
            'background: linear-gradient(#11223380, #11223380), #ff0000;',
          ),
        );
      },
    );
  });

  group('Sections', () {
    List<SpecSection> sections(
      Shape shape, {
      String? Function(Shape, String)? tokenOf,
      ColorFormat colors = ColorFormat.hex,
    }) => styleSections(
      editor.page!,
      [shape],
      colors: colors,
      imageUrl: (_) => 'image.png',
      tokenOf: tokenOf,
    );

    test('variants show their properties, library colors their name', () async {
      final shape = await create({
        'type': 'rect',
        'width': 120,
        'height': 60,
        'fills': ['#112233'],
      });
      final all = styleSections(
        editor.page!,
        [shape],
        colors: ColorFormat.hex,
        imageUrl: (_) => 'image.png',
        colorOf: (source, prefix) =>
            source['${prefix}Color'] == '#112233' ? 'Brand' : null,
        variantOf: (_) => const [('Size', 'L'), ('State', '')],
      );
      expect(all.first.title, 'Variant Properties');
      expect(all.first.rows.map((row) => row.detail), ['L', '--']);
      final fill = all.firstWhere((section) => section.title == 'Fill');
      expect(fill.rows.single.detail, 'Brand');
      expect(fill.rows.single.copy, contains('#112233'));
    });

    test('show values and copy CSS or the token', () async {
      final board = await create({
        'type': 'board',
        'width': 120,
        'height': 60,
        'radius': 4,
        'fills': [
          {'color': '#112233', 'opacity': 0.5},
        ],
        'strokes': [
          {'color': '#ff0000', 'width': 2, 'align': 'center'},
        ],
        'shadows': [
          {'x': 1, 'y': 2, 'blur': 3, 'spread': 4, 'color': '#000000'},
        ],
      });
      final all = sections(
        board,
        tokenOf: (_, attribute) => attribute == 'fill' ? 'color.ground' : null,
      );
      expect(all.map((s) => s.title), [
        'Visibility',
        'Size and position',
        'Fill',
        'Stroke',
        'Shadow',
      ]);
      SpecRow row(String term) => all
          .expand((section) => section.rows)
          .firstWhere((row) => row.term == term);
      expect(row('Width').copy, 'width: 120px;');
      expect(row('Background').detail, '#112233 50%');
      expect(row('Background').copy, 'color.ground');
      expect(row('Border Radius').detail, '4px');
      expect(row('Drop Shadow').detail, '1px 2px 3px 4px');
      expect(all[2].shorthand, 'background: #11223380;');
      expect(
        sections(board, colors: ColorFormat.rgba)[2].rows.single.detail,
        'rgba(17, 34, 51, 0.5)',
      );
    });

    test('combine equal text', () async {
      final text = await create({'type': 'text', 'text': 'one\ntwo'});
      final section = sections(text).firstWhere((s) => s.title == 'Text');
      final content = section.rows.where((row) => row.isText);
      expect(content.single.copy, 'one\ntwo');
    });
  });

  group('SVG', () {
    test('can be read and contains what is needed', () async {
      final shape = await create({
        'type': 'rect',
        'name': 'a',
        'width': 40,
        'height': 20,
        'radius': 100,
        'fills': ['#00ff00'],
        'strokes': [
          {'color': '#0000ff', 'width': 3, 'align': 'inner'},
        ],
      });
      final text = svg(shape);
      expect(SvgDocument.looksLike(text), isTrue);
      expect(text, contains('viewBox="2000 0 40 20"'));
      // Radii that are too large are shortened already.
      expect(text, contains('rx="10"'));
      // Inside: double width and clipped.
      expect(text, contains('stroke-width="6" clip-path="url(#clip-1)"'));
    });

    test('a fill and a centered stroke share one element', () async {
      final shape = await create({
        'type': 'ellipse',
        'fills': ['#00ff00'],
        'strokes': [
          {'color': '#0000ff', 'width': 3, 'align': 'center'},
        ],
      });
      expect('<ellipse'.allMatches(svg(shape)), hasLength(1));
      expect(svg(shape), contains('fill="#00ff00" stroke="#0000ff"'));
    });

    test('puts every line where it is in the design', () async {
      final shape = await create({
        'type': 'text',
        'text': 'first\nsecond',
        'fontSize': 10,
        'lineHeight': 2,
      });
      final pieces = TextLayout.build(shape).fragments.toList();
      expect(pieces.map((piece) => piece.text), ['first', 'second']);
      expect(pieces[1].baseline - pieces[0].baseline, closeTo(20, 0.01));
      expect(pieces.every((piece) => piece.left < 0.5), isTrue);
      expect('<tspan'.allMatches(svg(shape)), hasLength(2));
    });

    test('the area reaches the tips of a line', () async {
      final shape = await create({
        'type': 'path',
        'd': 'M0 60L60 0L120 60Z',
        'strokes': [
          {'color': '#000000', 'width': 4, 'align': 'outer'},
        ],
      });
      final box = ShapePainter.boundsForExport(editor.page!, shape);
      expect(box.top, closeTo(-5.657, 0.01));
      expect(box.left, closeTo(2000 - 9.657, 0.01));
      expect(box.bottom, 64);
    });

    test('outlines match as text and as a path', () {
      final outline = Outline()
        ..addRRect(
          RRect.fromRectAndCorners(
            const Rect.fromLTWH(10, 20, 100, 60),
            topLeft: const Radius.circular(8),
            bottomRight: const Radius.elliptical(30, 10),
          ),
        )
        ..addCircle(const Offset(200, 50), 12)
        ..addHalfCircle(const Offset(300, 40), const Offset(300, 60));
      final read = parseSvgPath(outline.data).toPath();
      final box = outline.path.getBounds();
      expect(read.getBounds().left, closeTo(box.left, 0.1));
      expect(read.getBounds().bottom, closeTo(box.bottom, 0.1));
      for (final (point, inside) in [
        (const Offset(11, 21), false),
        (const Offset(109, 21), true),
        (const Offset(200, 61), true),
        (const Offset(191, 41), false),
        (const Offset(309, 50), true),
        (const Offset(299, 50), false),
      ]) {
        expect(outline.path.contains(point), inside, reason: '$point');
        expect(read.contains(point), inside, reason: '$point as text');
      }
    });
  });

  test('equal names in the ZIP get a number', () {
    final zip = ZipDecoder().decodeBytes(
      zipOf([
        ('Icon.svg', utf8.encode('a')),
        ('Icon.svg', utf8.encode('b')),
        ('Icon.png', utf8.encode('c')),
      ]),
    );
    expect(zip.files.map((file) => file.name), [
      'Icon.svg',
      'Icon-2.svg',
      'Icon.png',
    ]);
  });

  test('export without the fill if it should not appear there', () async {
    final shape = await create({
      'type': 'board',
      'fills': ['#ff0000'],
    });
    final marked = shape.patched({'hideFillOnExport': true, 'hidden': true});
    final page = pageForExport(
      editor.page!.withShapes({shape.id: marked}),
      marked,
    );
    expect(page[shape.id]!.hidden, isFalse);
    expect(page[shape.id]!.fills, isEmpty);
  });

  test('code gets colored by its parts', () {
    expect(tokensOf('  width: 10px;', CodeLanguage.css), [
      ('  width', CodeToken.key),
      (': ', CodeToken.plain),
      ('10px', CodeToken.value),
      (';', CodeToken.plain),
    ]);
    expect(tokensOf('.a {', CodeLanguage.css).first, ('.a ', CodeToken.name));
    final markup = tokensOf('  <rect x="1"/>', CodeLanguage.markup);
    expect(markup, contains(('rect', CodeToken.name)));
    expect(markup, contains(('"1"', CodeToken.value)));
    // Nothing gets lost.
    expect(markup.map((part) => part.$1).join(), '  <rect x="1"/>');
  });

  group('Palette', () {
    test('colors fill and stroke, in groups everything inside', () async {
      final group = await create({
        'type': 'group',
        'children': [
          {'type': 'rect', 'name': 'a', 'fills': <Object>[]},
          {'type': 'text', 'name': 'b', 'text': 'B', 'x': 200},
        ],
      });
      expect(editor.applyPaletteColor(hex: '#abcdef'), isNull);
      final now = editor.page![group.id]!;
      expect(hexOf(child(now, 'a').fills.single.color!), '#abcdef');
      final span = child(now, 'b').text.paragraphs.single.spans.single;
      expect(hexOf(span.fills.single.color!), '#abcdef');

      editor.applyPaletteColor(hex: '#123456', asStroke: true);
      final stroke = child(editor.page![group.id]!, 'a').strokes.single;
      expect(hexOf(stroke.source.color!), '#123456');
      editor.undo();
      expect(child(editor.page![group.id]!, 'a').strokes, isEmpty);
    });

    test('says when nothing is selected', () {
      editor.select(const []);
      expect(editor.applyPaletteColor(hex: '#abcdef'), isNotNull);
      expect(editor.canUndo, isFalse);
    });
  });
}
