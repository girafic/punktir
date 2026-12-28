import 'dart:convert';
import 'dart:io';

import 'package:archive/archive.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:image/image.dart' as img;
import 'package:punktir/editor/editor_controller.dart';
import 'package:punktir/editor/fonts.dart';
import 'package:punktir/editor/shape_factory.dart';
import 'package:punktir/format/document_edit.dart';
import 'package:punktir/format/penpot_package.dart';
import 'package:punktir/mcp/editor_tools.dart';
import 'package:punktir/model/shape.dart';
import 'package:punktir/pdf/pdf_image.dart';
import 'package:punktir/pdf/svg_to_pdf.dart';
import 'package:punktir/pdf/true_type.dart';
import 'package:punktir/render/dart_ui_renderer.dart';
import 'package:punktir/render/font_files.dart';
import 'package:punktir/render/shape_painter.dart';
import 'package:punktir/render/simple_shaper.dart';
import 'package:punktir/spec/export_files.dart';

Uint8List _font(String name) =>
    File('assets/fonts/$name.ttf').readAsBytesSync();

/// All streams and objects of a PDF as text, with packed ones unpacked.
String _open(Uint8List pdf) {
  final text = latin1.decode(pdf);
  final out = StringBuffer();
  var at = 0;
  for (final match in RegExp(
    r'/Filter /(\w+) /Length (\d+) >>\nstream\n',
  ).allMatches(text)) {
    out.write(text.substring(at, match.end));
    final end = match.end + int.parse(match[2]!);
    if (match[1] == 'FlateDecode') {
      out.write(
        latin1.decode(
          const ZLibDecoder().decodeBytes(pdf.sublist(match.end, end)),
        ),
      );
    }
    at = end;
  }
  return '$out${text.substring(at)}';
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  Uint8List pdfOf(
    String svg, {
    Map<String, PdfImage> images = const {},
    Map<String, Uint8List> fonts = const {},
  }) => writePdf(
    PdfSource(
      title: 'Check',
      created: DateTime.utc(2026, 12, 23, 4, 5, 6),
      pages: [svg],
      images: images,
      fonts: fonts,
    ),
  );

  String page(String body, {String defs = '', String box = '10 20 200 100'}) =>
      '<svg xmlns="http://www.w3.org/2000/svg" viewBox="$box">'
      '<defs>$defs</defs>$body</svg>';

  group('Font', () {
    final font = TrueTypeFont(_font('WorkSans-400'));

    test('characters, widths and lines', () {
      expect(font.glyphOf('A'.codeUnitAt(0)), isNotNull);
      expect(font.glyphOf('ß'.codeUnitAt(0)), isNotNull);
      expect(font.glyphOf(0x27A4), isNull);
      final wide = font.advanceOf(font.glyphOf('W'.codeUnitAt(0))!);
      final narrow = font.advanceOf(font.glyphOf('i'.codeUnitAt(0))!);
      expect(wide, greaterThan(narrow * 2));
      expect(font.underline.middle, closeTo(0.1, 1e-6));
      expect(font.strikeout.middle, lessThan(0));
    });

    test('reduced, it keeps numbers, widths and components', () {
      final a = font.glyphOf('ä'.codeUnitAt(0))!;
      final small = font.subset([a]);
      expect(small.length, lessThan(font.bytes.length ~/ 4));
      expect(small.length % 4, 0);
      final data = ByteData.sublistView(small);
      var sum = 0;
      for (var at = 0; at < small.length; at += 4) {
        sum = (sum + data.getUint32(at)) & 0xFFFFFFFF;
      }
      // This is how the format checks the whole file.
      expect(sum, 0xB1B0AFBA);
    });
  });

  group('SVG as PDF', () {
    final work = TrueTypeFont(_font('WorkSans-400'));
    int a(String sign) => work.glyphOf(sign.codeUnitAt(0))!;

    test('page, directory and information', () {
      final pdf = pdfOf(page('<rect width="40" height="30" fill="#ff0000"/>'));
      final text = latin1.decode(pdf);
      expect(text, startsWith('%PDF-1.7'));
      expect(text, endsWith('%%EOF\n'));
      expect(text, contains('/MediaBox [0 0 150 75]'));
      expect(text, contains('(D:20261223040506Z)'));
      // Every entry in the directory points to its object.
      final start = int.parse(
        RegExp(r'startxref\n(\d+)').firstMatch(text)![1]!,
      );
      final entries = RegExp(
        r'^(\d{10}) 00000 n $',
        multiLine: true,
      ).allMatches(text.substring(start)).toList();
      expect(entries, isNotEmpty);
      for (final (i, entry) in entries.indexed) {
        expect(
          text.substring(int.parse(entry[1]!)),
          startsWith('${i + 1} 0 obj\n'),
        );
      }
      final content = _open(pdf);
      expect(content, contains('0.75 0 0 -0.75 -7.5 90 cm'));
      expect(content, contains('1 0 0 rg'));
    });

    test('very large pages count in larger units', () {
      final text = latin1.decode(pdfOf(page('', box: '0 0 40000 100')));
      expect(text, contains('/UserUnit 3'));
      expect(text, contains('/MediaBox [0 0 10000 25]'));
    });

    test('opacity, blend mode, clipping and mask', () {
      final content = _open(
        pdfOf(
          page(
            '<g opacity="0.5" style="mix-blend-mode: color-dodge">'
            '<rect width="9" height="9" fill="#00ff00" fill-opacity="0.25"/></g>'
            '<g clip-path="url(#c)"><rect width="9" height="9"/></g>'
            '<g mask="url(#m)"><rect width="9" height="9"/></g>',
            defs:
                '<clipPath id="c"><circle cx="5" cy="5" r="5" clip-rule="evenodd"/></clipPath>'
                '<mask id="m" x="0" y="0" width="9" height="9" '
                'style="mask-type: alpha"><rect width="4" height="4"/></mask>',
          ),
        ),
      );
      expect(content, contains('/BM /ColorDodge'));
      expect(content, contains('/ca 0.5 /CA 0.5'));
      expect(content, contains('/ca 0.25 /CA 0.25'));
      expect(content, contains('W* n'));
      expect(content, contains('/SMask << /Type /Mask /S /Alpha'));
    });

    test('gradients, translucent ones and hard edges too', () {
      const stops =
          '<stop offset="0" stop-color="#ff0000"/>'
          '<stop offset="0.5" stop-color="#00ff00"/>'
          '<stop offset="0.5" stop-color="#0000ff"/>'
          '<stop offset="0.8" stop-color="#0000ff" stop-opacity="0.2"/>';
      final content = _open(
        pdfOf(
          page(
            '<rect width="9" height="9" fill="url(#g)"/>',
            defs:
                '<linearGradient id="g" gradientUnits="userSpaceOnUse" '
                'x1="0" y1="0" x2="9" y2="0">$stops</linearGradient>',
          ),
        ),
      );
      expect(content, contains('/ShadingType 2 /ColorSpace /DeviceRGB'));
      expect(content, contains('/Bounds [0.5 0.8]'));
      expect(content, contains('/S /Luminosity'));
      expect(content, contains('/ColorSpace /DeviceGray'));
    });

    test('text stays text', () {
      final content = _open(
        pdfOf(
          page(
            '<text font="Work" font-size="10" y="40" fill="#000000" '
            'glyphs="${a('a')} 10 40;${a('ß')} 20 40;${a('a')} 30 40" '
            'lengths="1 1 1">aßa</text>'
            '<text font="Work" font-size="10" y="4" fill="none" '
            'glyphs="${a('b')} 1 4" lengths="1">b</text>',
          ),
          fonts: {'Work': _font('WorkSans-400')},
        ),
      );
      expect(content, contains('/Subtype /CIDFontType2'));
      expect(content, contains('3 beginbfchar'));
      expect(content, contains('<00DF>'));
      expect(
        content,
        contains(RegExp(r'0 Tr\n1 0 0 -1 10 40 Tm\n\[<\w{4}>-?\d')),
      );
      expect(content, isNot(contains('/ActualText')));
      // Invisible, only for searching and copying.
      expect(content, contains('3 Tr'));
    });

    test('glyphs that are not one character name their text', () {
      final [ligature] = SimpleShaper(
        work,
      ).shape('ff', rtl: false, ligatures: true);
      final accent = work.glyphOf(0x301)!;
      final content = _open(
        pdfOf(
          page(
            // A ligature, an accent above its letter, and both from the right.
            '<text font="Work" font-size="10" y="40" fill="#000000" '
            'direction="rtl" growth="0.5" lean="0.25" '
            'glyphs="${ligature.glyph} 10 40;${a('a')} 20 40,$accent 22 38" '
            'lengths="2 2">ffa\u0301</text>',
          ),
          fonts: {'Work': _font('WorkSans-400')},
        ),
      );
      expect(content, contains('> <00660066>'));
      expect(content, contains('/Span << /ActualText <FEFF00610301> >> BDC'));
      expect(content, contains('/ReversedChars BMC'));
      expect(content, contains('2 Ts'));
      expect(content, contains('0.5 w 4 M'));
      expect(content, contains('2 Tr\n1 0 0.25 -1 10 40 Tm'));
      expect('BDC'.allMatches(content), hasLength(1));
      expect('BMC'.allMatches(content), hasLength(1));
      expect('EMC'.allMatches(content), hasLength(2));
    });

    test('PostScript fonts keep their table, but only used outlines', () {
      final bytes = File('test/fonts/inter.otf').readAsBytesSync();
      final font = OutlineFont.read(bytes)!;
      final glyph = font.glyphOf('a'.codeUnitAt(0))!;
      final other = font.glyphOf('b'.codeUnitAt(0))!;
      final table = font.metrics.table('CFF ')!;
      final small = font.outlines.cffWith([glyph]);
      expect(small, hasLength(table.length));
      final whole = Uint8List.fromList(bytes)..setAll(table.offset, small);
      final reduced = OutlineFont.read(whole)!;
      expect(reduced.outlines[glyph], hasLength(font.outlines[glyph].length));
      expect(font.outlines[other], isNotEmpty);
      expect(reduced.outlines[other], isEmpty);

      final content = _open(
        pdfOf(
          page(
            '<text font="Inter" font-size="10" y="40" fill="#000000" '
            'glyphs="$glyph 10 40" lengths="1">a</text>',
          ),
          fonts: {'Inter': bytes},
        ),
      );
      expect(content, contains('/Subtype /CIDFontType0 '));
      expect(content, contains('/FontFile3'));
      expect(content, contains('/Subtype /CIDFontType0C'));
      expect(content, isNot(contains('/CIDToGIDMap')));
    });

    test('images: JPEG unchanged, pixels with opacity', () {
      final jpeg = img.encodeJpg(img.Image(width: 8, height: 4));
      final read = PdfImage.jpeg(jpeg)!;
      expect((read.width, read.height, read.isGray), (8, 4, false));
      expect(PdfImage.jpeg(Uint8List.fromList([1, 2, 3, 4])), isNull);
      final turned = img.Image(width: 8, height: 4)
        ..exif.imageIfd.orientation = 6;
      expect(PdfImage.jpeg(img.encodeJpg(turned)), isNull);

      final pdf = pdfOf(
        page(
          '<image href="a" width="40" height="40" '
          'preserveAspectRatio="xMidYMid slice"/><image href="b" width="2" '
          'height="1" preserveAspectRatio="none"/><image href="missing" '
          'width="2" height="1"/>',
        ),
        images: {
          'a': read,
          'b': PdfPixels(
            Uint8List.fromList([255, 0, 0, 255, 9, 9, 9, 0]),
            2,
            1,
          ),
        },
      );
      expect(latin1.decode(pdf), contains(latin1.decode(jpeg)));
      final content = _open(pdf);
      expect(content, contains('80 0 0 -40 -20 40 cm /I1 Do'));
      expect(content, contains('/SMask'));
      expect(content, contains('\u00FF\x00\x00\x00\x00\x00'));
      expect(content, contains('/ca 0.25 /CA 0.25'));
    });
  });

  group('Export', () {
    late EditorController editor;
    late DartUiRenderer renderer;

    setUp(() async {
      final loader = FontLoader('Work Sans')
        ..addFont(rootBundle.load('assets/fonts/WorkSans-400.ttf'));
      await loader.load();
      editor = EditorController()
        ..open(blankDocument('Test', newId))
        ..fonts = FontCatalog.parse(
          File('assets/gfonts.txt').readAsStringSync(),
        );
      renderer = DartUiRenderer();
    });
    tearDown(() {
      renderer.dispose();
      editor.dispose();
    });

    Future<Shape> create(Map<String, Object?> spec) async {
      await EditorTools(
        editor,
        render: (page, area, {shapeId, required scale}) async => const [],
      ).tools.firstWhere((tool) => tool.name == 'create_shapes').run({
        'shapes': [spec],
      });
      return editor.page![editor.page!.root.children.last]!;
    }

    Future<Uint8List> export(Shape shape, String type, {double scale = 1}) {
      renderer.attach(editor.document!);
      return exportShape(
        editor.document!,
        editor.page!,
        shape,
        ExportSpec({'type': type, 'scale': scale}),
        renderer: renderer,
      );
    }

    test('JPEG on white, WebP with transparency and lossless', () async {
      final circle = await create({
        'type': 'ellipse',
        'width': 40,
        'height': 20,
        'fills': ['#ff0000'],
      });
      final jpeg = img.decodeJpg(await export(circle, 'jpeg', scale: 2))!;
      expect((jpeg.width, jpeg.height), (80, 40));
      expect(jpeg.getPixel(1, 1).g, greaterThan(245));
      expect(jpeg.getPixel(40, 20).g, lessThan(12));
      final webp = img.decodeWebP(await export(circle, 'webp'))!;
      expect((webp.width, webp.height), (40, 20));
      expect(webp.getPixel(0, 0).a, 0);
      final middle = webp.getPixel(20, 10);
      expect((middle.r, middle.g, middle.b, middle.a), (255, 0, 0, 255));
      expect(const ExportSpec({'type': 'jpeg'}).extension, 'jpg');
    });

    test('PDF: shadow as an image, fill as a vector', () async {
      final card = await create({
        'type': 'rect',
        'width': 100,
        'height': 60,
        'fills': ['#336699'],
        'shadows': [
          {'x': 0, 'y': 4, 'blur': 10, 'color': '#000000', 'opacity': 0.3},
        ],
      });
      final content = _open(await export(card, 'pdf'));
      expect(content, contains('/Subtype /Image'));
      expect(content, contains('0.2 0.4 0.6 rg'));
    });

    test('PDF: own fonts as text, foreign characters as an image', () async {
      final own = await create({
        'type': 'text',
        'text': 'Grüße',
        'fontFamily': 'Work Sans',
        'fontSize': 20,
      });
      final text = _open(await export(own, 'pdf'));
      expect(text, contains('+WorkSansRoman-Regular'));
      expect(text, isNot(contains('/Subtype /Image')));
      final foreign = await create({
        'type': 'text',
        'text': 'Arrow ➤',
        'fontFamily': 'Work Sans',
        'fontSize': 20,
      });
      final mixed = _open(await export(foreign, 'pdf'));
      expect(mixed, contains('/Subtype /Image'));
      expect(mixed, contains('0 Tr'));
      // The arrow can still be copied.
      expect(mixed, contains('3 Tr'));
      expect(mixed, contains('/ActualText <FEFF27A4>'));
    });

    test('PDF: a shadow without a blur is an area', () async {
      final card = await create({
        'type': 'rect',
        'width': 100,
        'height': 60,
        'fills': ['#336699'],
        'shadows': [
          {'x': 0, 'y': 4, 'blur': 0, 'color': '#ff0000', 'opacity': 0.5},
        ],
      });
      final content = _open(await export(card, 'pdf'));
      expect(content, isNot(contains('/Subtype /Image')));
      expect(content, contains('1 0 0 rg'));
      expect(content, contains('/ca 0.5 /CA 0.5'));
      expect(content, contains('1 0 0 1 0 4 cm'));
    });

    test(
      'PDF: embedded SVG as shapes, with text in it as an image',
      () async {
        final rect = await create({
          'type': 'rect',
          'width': 1000,
          'height': 600,
        });
        Shape raw(Map<String, Object?> node) => rect.patched({
          'type': 'svg-raw',
          'fills': const <Object>[],
          'content': node,
          'svgViewbox': const {'x': 0, 'y': 0, 'width': 500, 'height': 300},
        });
        Future<String> pdf(Shape shape) async {
          final page = editor.page!.withShapes({shape.id: shape});
          renderer.attach(editor.document!);
          return _open(
            await exportPdf(
              editor.document!,
              page,
              [shape],
              title: 'SVG',
              renderer: renderer,
            ),
          );
        }

        final path = await pdf(
          raw({
            'tag': 'path',
            'attrs': {'d': 'M10 10H60V40Z', 'fill': '#ff8000'},
          }),
        );
        expect(path, isNot(contains('/Subtype /Image')));
        expect(path, contains('1 0.502 0 rg'));

        final text = await pdf(
          raw({
            'tag': 'text',
            'attrs': {
              'x': '20',
              'y': '40',
              'fill': '#000000',
              'fontSize': '16',
            },
            'content': ['Word'],
          }),
        );
        // Only the word, not the whole area.
        final width = RegExp(r'/Subtype /Image /Width (\d+)').firstMatch(text)!;
        expect(int.parse(width[1]!), lessThan(1000));
      },
    );

    test('PDF: as an image, text keeps what sticks out of its box', () async {
      final text = await create({
        'type': 'text',
        'text': 'Unbreakableverylongword ➤',
        'fontFamily': 'Work Sans',
        'fontSize': 30,
        'width': 40,
        'height': 20,
      });
      final fixed = text.patched(const {'growType': 'fixed'});
      final page = editor.page!.withShapes({fixed.id: fixed});
      final plain = ShapePainter.boundsForExport(page, fixed);
      final whole = ShapePainter.boundsForExport(page, fixed, overflow: true);
      expect(plain.width, lessThan(60));
      expect(whole.width, greaterThan(300));
      expect(whole.height, greaterThan(60));
    });

    test('PDF: several boards, each on its page', () async {
      final demo = PenpotPackage.decode(
        File('assets/demo.penpot').readAsBytesSync(),
      );
      renderer.attach(demo);
      final page = demo.pages.first;
      final boards = [for (final id in page.root.children) page[id]!];
      final pdf = await exportPdf(
        demo,
        page,
        boards,
        title: 'Demo',
        renderer: renderer,
      );
      expect(latin1.decode(pdf), contains('/Count ${boards.length}'));
      expect(boards.length, greaterThan(1));
    });

    test('pixels with background', () async {
      final pixel = await renderer.renderPixels(
        editor.page!,
        const Rect.fromLTWH(0, 0, 3, 2),
        shapeId: 'does not exist',
        scale: 1,
        background: const Color(0xFF102030),
      );
      expect((pixel.width, pixel.height), (3, 2));
      expect(pixel.rgba.take(4), [0x10, 0x20, 0x30, 0xFF]);
    });
  });
}
