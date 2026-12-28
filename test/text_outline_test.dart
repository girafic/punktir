import 'dart:io';
import 'dart:math';
import 'dart:typed_data';
import 'dart:ui';

import 'package:flutter_test/flutter_test.dart';
import 'package:punktir/editor/editor_controller.dart';
import 'package:punktir/editor/fallback_fonts.dart';
import 'package:punktir/editor/shape_factory.dart';
import 'package:punktir/editor/text_outline.dart';
import 'package:punktir/format/font_file.dart';
import 'package:punktir/format/json_utils.dart';
import 'package:punktir/format/penpot_package.dart';
import 'package:punktir/geometry/combine.dart';
import 'package:punktir/model/shape.dart';
import 'package:punktir/pdf/true_type.dart';
import 'package:punktir/render/font_files.dart';
import 'package:punktir/render/font_requests.dart';
import 'package:punktir/render/image_store.dart';
import 'package:punktir/render/loaded_fonts.dart';
import 'package:punktir/render/shape_painter.dart';
import 'package:punktir/render/shaper.dart';
import 'package:punktir/render/simple_shaper.dart';

import 'fonts.dart';

const _work = {'fontId': 'gfont-work-sans', 'fontFamily': 'Work Sans'};
const _mono = {'fontId': 'gfont-roboto-mono', 'fontFamily': 'Roboto Mono'};

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late EditorController editor;

  setUpAll(() async {
    await loadFonts();
    await FontFiles.load();
    for (final name in ['inter', 'noto']) {
      await LoadedFonts.add(
        'Sample $name',
        FontFile.parse(File('test/fonts/$name.otf').readAsBytesSync()),
      );
    }
    for (final (family, name) in [
      ('Noto Sans', 'sans'),
      ('Noto Sans Arabic', 'arabic'),
      ('Noto Sans Khmer', 'khmer'),
      ('Noto Sans Thai', 'thai'),
    ]) {
      await LoadedFonts.add(
        family,
        FontFile.parse(File('test/fonts/$name.ttf').readAsBytesSync()),
      );
    }
    await LoadedFonts.add(
      'Sample devanagari',
      FontFile.parse(File('test/fonts/devanagari.ttf').readAsBytesSync()),
    );
  });

  setUp(() {
    editor = EditorController()
      ..open(
        PenpotPackage.decode(File('assets/demo.penpot').readAsBytesSync()),
      );
  });
  tearDown(() => editor.dispose());

  /// Every entry in [lines] is a paragraph.
  Shape text(
    List<String> lines, {
    Json attrs = const {},
    Json paragraph = const {},
    Json extra = const {},
    Rect rect = const Rect.fromLTWH(30, 20, 340, 160),
  }) {
    final all = {...defaultTextAttrs, 'fontSize': '32', ...attrs};
    return createShape(
      id: newId(),
      tool: EditorTool.text,
      rect: rect,
      parent: editor.page!.root,
    ).patched({
      'name': 'Font',
      'content': {
        'type': 'root',
        'verticalAlign': 'top',
        'children': [
          {
            'type': 'paragraph-set',
            'children': [
              for (final line in lines)
                {
                  ...all,
                  ...paragraph,
                  'type': 'paragraph',
                  'children': [
                    {...all, 'text': line},
                  ],
                },
            ],
          },
        ],
      },
      ...extra,
    });
  }

  Shape add(Shape shape) {
    editor.insert('Test', shape, kRootId);
    editor.select([shape.id]);
    return editor.page![shape.id]!;
  }

  Future<List<int>> paint(Shape shape) async {
    final recorder = PictureRecorder();
    ShapePainter(
      editor.page!,
      ImageStore(onLoaded: (_) {}),
    ).paint(Canvas(recorder)..scale(4), shape);
    final image = await recorder.endRecording().toImage(1600, 800);
    return (await image.toByteData())!.buffer.asUint8List();
  }

  /// How many points differ clearly and how many are painted.
  ///
  /// The graphics card places characters on whole or quarter points, but not
  /// paths. So only what does not occur at the neighbors either counts. At four
  /// times the size, that is a quarter of a unit.
  (int, int) compare(List<int> a, List<int> b) {
    var off = 0;
    var ink = 0;
    for (var y = 1; y < 799; y++) {
      for (var x = 1; x < 1599; x++) {
        final at = (y * 1600 + x) * 4 + 3;
        if (a[at] > 128) ink++;
        if ((a[at] - b[at]).abs() < 100) continue;
        final near = [
          for (var dy = -1; dy <= 1; dy++)
            for (var dx = -1; dx <= 1; dx++) b[at + (dy * 1600 + dx) * 4],
        ];
        if (a[at] > near.reduce(max) + 40 || a[at] < near.reduce(min) - 40) {
          off++;
        }
      }
    }
    return (off, ink);
  }

  void expectSame(String name, List<int> before, List<int> after) {
    final (off, ink) = compare(before, after);
    expect(ink, greaterThan(500), reason: name);
    expect(off, lessThan(20 + ink / 1000), reason: '$name: $off of $ink');
  }

  group('Characters as a path', () {
    final cases = <String, Shape Function()>{
      'Source Sans': () => text(['Hamburgefonstiv', 'Äpfel, Öl & Übung 123']),
      'Work Sans with ligatures': () => text([
        'Affluent fish shuffle waffles',
        'Tea: a -> b 10:30',
      ], attrs: _work),
      'Letter spacing': () => text(
        ['Official fix', 'AVATAR'],
        attrs: {..._work, 'letterSpacing': '6'},
      ),
      'tight spacing': () => text(
        ['Official fix', 'AVATAR'],
        attrs: {..._work, 'letterSpacing': '-2'},
      ),
      'italic': () => text(
        ['Slanted text'],
        attrs: const {'fontStyle': 'italic', 'fontVariantId': 'italic'},
      ),
      'made slanted': () => text(
        ['Tilts to the right'],
        attrs: {..._work, 'fontStyle': 'italic'},
      ),
      'synthetic bold': () =>
          text(['Fixed width'], attrs: {..._mono, 'fontWeight': '700'}),
      'small and synthetic bold': () => text(
        ['Twelve points large'],
        attrs: {..._mono, 'fontWeight': '700', 'fontSize': '12'},
      ),
      'underlined': () =>
          text(['Jagged query'], attrs: const {'textDecoration': 'underline'}),
      'struck through': () => text(
        ['Jagged query'],
        attrs: {..._work, 'textDecoration': 'line-through'},
      ),
      'Justify': () => text(
        ['Long lines always reach exactly to the right edge of the box'],
        attrs: const {'textDecoration': 'underline', 'fontSize': '24'},
        paragraph: const {'textAlign': 'justify'},
      ),
      'right': () => text(
        ['Justified', 'at the edge'],
        paragraph: const {'textAlign': 'right'},
      ),
      'List': () => text(
        ['One', 'Two'],
        paragraph: const {'listStyleType': 'disc'},
        rect: const Rect.fromLTWH(60, 20, 300, 160),
      ),
      'rotated': () => text(['Rotated']),
      'PostScript': () => text(
        ['Hamburg 10:30', 'a -> b (x) size'],
        attrs: const {'fontId': 'sample', 'fontFamily': 'Sample inter'},
      ),
      'PostScript with groups': () => text(
        ['日本語かな', 'Ag A日g'],
        attrs: const {'fontId': 'sample', 'fontFamily': 'Sample noto'},
      ),
      'missing characters from the fallback font': () => text(
        ['日本 and Work Sans'],
        attrs: const {'fontId': 'sample', 'fontFamily': 'Sample noto'},
      ),
      'Cyrillic from Noto Sans': () => text(['Привет, мир']),
      if (Shaper.isAvailable) ...{
        'accents of their own': () => text(['x\u0301 q\u0323\u0302 a\u0301']),
        'Arabic': () => text(
          ['مرحبا بالعالم', 'السَّلَامُ عَلَيْكُم'],
          paragraph: const {'textDirection': 'rtl', 'textAlign': 'right'},
        ),
        'Arabic between Latin': () => text(['Say مرحبا twice', 'بالعالم 12']),
        'Arabic, wrapped and synthetic bold': () => text(
          ['مرحبا بالعالم مرحبا بالعالم'],
          attrs: const {'fontWeight': '700'},
          paragraph: const {'textDirection': 'rtl', 'textAlign': 'right'},
          rect: const Rect.fromLTWH(30, 20, 150, 160),
        ),
        'Devanagari': () => text(
          ['हिन्दी क्षत्रिय र्कि'],
          attrs: const {'fontId': 'sample', 'fontFamily': 'Sample devanagari'},
        ),
        'Thai': () => text(['ภาษาไทยน้ำ ที่']),
        'Khmer': () => text(['ភាសាខ្មែរ']),
      },
    };
    cases.forEach((name, create) {
      test(name, () async {
        add(create());
        if (name == 'rotated') editor.rotateEach(25);
        final shape = editor.selectedShapes.single;
        expect(textOutlineBlocker(shape), isNull);
        final before = await paint(shape);
        expect(editor.canFlatten, isTrue);
        expect(editor.flattenSelection(), isNull);
        final path = editor.selectedShapes.single;
        expect(path.type, ShapeType.path);
        expect(path.id, shape.id);
        expectSame(name, before, await paint(path));
      });
    });

    test('the look comes from the first span', () {
      add(
        text(
          ['Red'],
          attrs: const {
            'fills': [
              {'fillColor': '#FF0000', 'fillOpacity': 0.5},
            ],
          },
        ),
      );
      expect(editor.flattenSelection(), isNull);
      final path = editor.selectedShapes.single;
      final fill = path.rawFills.single;
      expect(fill['fillColor'], '#FF0000');
      expect(fill['fillOpacity'], 0.5);
      expect(path.json, isNot(contains('growType')));
      expect(path.json['content'], isA<String>());
      editor.undo();
      expect(editor.page![path.id]!.type, ShapeType.text);
    });

    test('replaces glyphs the way the font wants it', () {
      final bytes = File('assets/fonts/WorkSans-400.ttf').readAsBytesSync();
      final simple = SimpleShaper(TrueTypeFont(bytes));
      final shapers = [
        simple.shape,
        if (Shaper.open(bytes) case final shaper?) shaper.shape,
      ];
      for (final shape in shapers) {
        List<int> clusters(String text, {bool ligatures = true}) => [
          for (final glyph in shape(text, rtl: false, ligatures: ligatures))
            glyph.cluster,
        ];
        expect(clusters('Affix'), [0, 1, 4]);
        expect(clusters('Affix', ligatures: false), [0, 1, 2, 3, 4]);
      }
      // Without the native code, joined letters count as missing.
      final [joined] = simple.shape('\u0301', rtl: false, ligatures: true);
      expect(joined.glyph, 0);
    });

    test('a file that is no font does not become one', () {
      expect(Shaper.open(Uint8List(12)), isNull);
      expect(OutlineFont.read(Uint8List(12)), isNull);
    });

    test('reports what has no area', () {
      expect(textOutlineBlocker(text(['ქართული'])), contains('no outline'));
      final shape = add(text(['ქართული']));
      expect(editor.canFlatten, isFalse);
      expect(editor.flattenSelection(), contains('no outline'));
      expect(editor.page![shape.id]!.type, ShapeType.text);
    });

    test('leaves out emoji among letters and says so', () {
      expect(textOutlineBlocker(text(['😀'])), contains('no outline'));
      add(text(['Hi 😀 there']));
      expect(editor.canFlatten, isTrue);
      expect(editor.flattenSelection(), contains('Emoji'));
      expect(editor.selectedShapes.single.type, ShapeType.path);
    });

    test('knows which fonts step in for a text', () {
      expect(FallbackFonts.familiesFor('Größe → 100 %'), isEmpty);
      expect(FallbackFonts.familiesFor('Zażółć'), isEmpty);
      expect(FallbackFonts.familiesFor('мир'), ['Noto Sans']);
      expect(FallbackFonts.familiesFor('こ世'), ['Noto Sans JP', 'Noto Sans SC']);
      expect(FallbackFonts.familiesFor('हि 😀 سلام'), [
        FallbackFonts.emoji,
        'Noto Sans Arabic',
        'Noto Sans',
      ]);
      expect(FontRequests.fallbacksFor('ไทย').single, (
        fontId: 'gfont-noto-sans-thai',
        family: 'Noto Sans Thai',
        weight: 400,
        italic: false,
      ));
    });
  });

  group('Strokes of text', () {
    Json stroke(String alignment, double width, [Json more = const {}]) => {
      'strokeColor': '#112233',
      'strokeOpacity': 1,
      'strokeStyle': 'solid',
      'strokeAlignment': alignment,
      'strokeWidth': width,
      ...more,
    };

    for (final alignment in const ['center', 'inner', 'outer']) {
      for (final (name, attrs, width) in [
        ('Source Sans', const <String, dynamic>{}, 2.0),
        ('Work Sans', _work, 5.0),
        ('synthetic bold', {..._mono, 'fontWeight': '700'}, 1.0),
        ('PostScript', const {'fontFamily': 'Sample inter'}, 3.0),
      ]) {
        test('$alignment, $name', () async {
          // On Linux, Skia leaves a hole in the dot of the i if the stroke on
          // the inside is wider than the dot.
          final wide = alignment == 'inner' ? min(width, 3.0) : width;
          final shape = add(
            text(
              ['Hamburg four', 'Size 123'],
              attrs: {...attrs, 'fontSize': '48', 'fills': const <Json>[]},
              extra: {
                'strokes': [stroke(alignment, wide)],
              },
            ),
          );
          final before = await paint(shape);
          expect(editor.canOutlineStrokes, isTrue);
          expect(editor.outlineStrokes(), isNull);
          final path = editor.selectedShapes.single;
          expect(path.type, ShapeType.path);
          expect(path.name, 'Font (stroke)');
          expect(path.rawFills.single['fillColor'], '#112233');
          expect(editor.page![shape.id]!.strokes, isEmpty);
          expect(editor.page![shape.id]!.type, ShapeType.text);
          expectSame('$alignment, $name', before, await paint(path));
        });
      }
    }

    test('overlaps only show through once', () async {
      final shape = add(
        text(
          ['WAWA'],
          attrs: const {
            'fontSize': '64',
            'letterSpacing': '-8',
            'fills': <Json>[],
          },
          extra: {
            'strokes': [
              stroke('outer', 6, const {'strokeOpacity': 0.5}),
            ],
          },
        ),
      );
      int strongest(List<int> pixels) {
        var most = 0;
        for (var i = 3; i < pixels.length; i += 4) {
          most = max(most, pixels[i]);
        }
        return most;
      }

      expect(strongest(await paint(shape)), closeTo(128, 3));
      expect(editor.outlineStrokes(), isNull);
      expect(
        strongest(await paint(editor.selectedShapes.single)),
        closeTo(128, 3),
      );
    });

    test('long texts do not take forever', () {
      const line =
          'The quick brown fox jumps over the lazy dog, again and again. ';
      add(
        text(
          [line * 5],
          attrs: const {'fontSize': '14'},
          extra: {
            'strokes': [stroke('outer', 4)],
          },
        ),
      );
      final watch = Stopwatch()..start();
      expect(editor.outlineStrokes(), isNull);
      // ignore: avoid_print
      print('Stroke on ${line.length * 5} characters: ${watch.elapsed}');
      expect(watch.elapsed, lessThan(const Duration(seconds: 5)));
    });

    test('stroke and text in a group', () {
      final shape = add(
        text(
          ['Group'],
          extra: {
            'strokes': [stroke('outer', 2)],
          },
        ),
      );
      editor
        ..select([shape.id])
        ..groupSelection();
      expect(editor.outlineStrokes(), isNull);
      final group = editor.selectedShapes.single;
      expect(group.type, ShapeType.group);
      expect(editor.page![group.children.single]!.type, ShapeType.path);
    });
  });

  test('text in a boolean shape', () async {
    final letters = add(text(['OO'], attrs: const {'fontSize': '80'}));
    final before = await paint(letters);
    final plate = add(
      createShape(
        id: newId(),
        tool: EditorTool.rect,
        rect: const Rect.fromLTWH(20, 10, 200, 150),
        parent: editor.page!.root,
      ),
    );
    editor.select([plate.id, letters.id]);
    expect(editor.combineSelection(BoolKind.intersection), isNull);
    var form = editor.selectedShapes.single;
    expect(form.type, ShapeType.boolean);
    expectSame('Intersection', before, await paint(form));

    // A different text updates the shape.
    editor.setText(letters.id, 'O');
    form = editor.page![form.id]!;
    final (_, ink) = compare(await paint(form), before);
    final (_, all) = compare(before, before);
    expect(ink, closeTo(all / 2, all * 0.02));
  });
}
