import 'dart:io';
import 'dart:ui';

import 'package:flutter_test/flutter_test.dart';
import 'package:punktir/editor/editor_controller.dart';
import 'package:punktir/editor/fonts.dart';
import 'package:punktir/editor/paint_edit.dart';
import 'package:punktir/editor/text_edit.dart';
import 'package:punktir/editor/tokens.dart';
import 'package:punktir/format/json_utils.dart';
import 'package:punktir/format/penpot_package.dart';
import 'package:punktir/model/document.dart';
import 'package:punktir/model/shape.dart';
import 'package:punktir/model/text_content.dart';
import 'package:punktir/render/text_layout.dart';

Shape _demoText() => PenpotPackage.decode(
  File('assets/demo.penpot').readAsBytesSync(),
).pages.first.objects.values.firstWhere((s) => s.name == 'Title');

Json _run(String text, [Json attrs = const {}]) => {
  'fontSize': '14',
  ...attrs,
  'text': text,
};

Json _content(List<List<Json>> paragraphs) => {
  'type': 'root',
  'children': [
    {
      'type': 'paragraph-set',
      'children': [
        for (final runs in paragraphs)
          {'type': 'paragraph', 'fontSize': '14', 'children': runs},
      ],
    },
  ],
};

List<Json> _paragraphs(Json content) =>
    asJsonList(asJsonList(content['children']).single['children']);

/// Spans per paragraph as `text:size`.
List<String> _sizes(Json content) => [
  for (final p in _paragraphs(content))
    [for (final r in asJsonList(p['children'])) '${r['text']}:${r['fontSize']}']
        .join('|'),
];

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test('several fills for a selected part', () {
    final editor = EditorController()
      ..open(
        PenpotPackage.decode(File('assets/demo.penpot').readAsBytesSync()),
      );
    addTearDown(editor.dispose);
    final id = _demoText().id;
    final whole = plainText(editor.page![id]!);
    editor
      ..select([id])
      ..startTextEditing(id)
      ..selectText(0, 3);
    final before = commonTextFills(editor.selectedContents.single)!;
    editor.formatText('Fill', {'fills': addingPaint(PaintKind.fill)(before)});
    List<int> counts() => [
      for (final span in editor.page![id]!.text.paragraphs.first.spans)
        span.fills.length,
    ];
    expect(counts().first, before.length + 1);
    expect(counts().skip(1), everyElement(before.length));
    expect(plainText(editor.page![id]!), whole);

    // Different ones count as none, afterwards all have the same.
    editor
      ..stopTextEditing()
      ..updateSelected('Fill', (s) => addPaint(s, PaintKind.fill));
    expect(counts().toSet(), {1});
  });

  group('formatContent', () {
    final content = _content([
      [_run('Hello Team')],
      [_run('four'), _run(' five')],
      [_run('')],
    ]);

    test(
      'without a selected part for the whole text, on the paragraphs too',
      () {
        final next = formatContent(content, {
          'fontSize': '20',
          'verticalAlign': 'center',
        });
        expect(_sizes(next), ['Hello Team:20', 'four:20| five:20', ':20']);
        expect(_paragraphs(next).map((p) => p['fontSize']), ['20', '20', '20']);
        expect(next['verticalAlign'], 'center');
        expect(plainContent(next), plainContent(content));
      },
    );

    test(
      'with a selected part only for these characters, across paragraphs too',
      () {
        final word = formatContent(
          content,
          {'fontSize': '20'},
          range: (start: 6, end: 10),
        );
        expect(_sizes(word), ['Hello :14|Team:20', 'four:14| five:14', ':14']);
        expect(_paragraphs(word).first['fontSize'], '14');
        final across = formatContent(
          content,
          {'fontSize': '20'},
          range: (start: 6, end: 15),
        );
        expect(_sizes(across), [
          'Hello :14|Team:20',
          'four:20| five:14',
          ':14',
        ]);
        expect(plainContent(across), plainContent(content));
      },
    );

    test('alignment applies to every paragraph touched', () {
      List<Object?> aligned(int start, int end) => [
        for (final p in _paragraphs(
          formatContent(
            content,
            {'textAlign': 'right'},
            range: (start: start, end: end),
          ),
        ))
          p['textAlign'],
      ];
      expect(aligned(8, 12), ['right', 'right', null]);
      // Only the cursor, nothing selected.
      expect(aligned(13, 13), [null, 'right', null]);
      expect(aligned(21, 21), [null, null, 'right']);
    });

    test('null removes, and a new color replaces old notations too', () {
      final old = _content([
        [
          _run('a', {'fillColor': '#ff0000', 'typographyRefId': 'x'}),
        ],
      ]);
      final next = formatContent(old, {
        'typographyRefId': null,
        'fills': [
          {'fillColor': '#00ff00', 'fillOpacity': 1},
        ],
      });
      final run = asJsonList(_paragraphs(next).single['children']).single;
      expect(run.keys.toSet(), {'fontSize', 'text', 'fills'});
    });
  });

  test(
    'common values: mixed ones are missing, missing ones count as the default',
    () {
      final a = _content([
        [
          _run('a'),
          _run('b', {'fontSize': '14.0', 'fontWeight': '700'}),
        ],
      ]);
      final values = commonTextAttrs([a]);
      expect(values['fontSize'], 14.0);
      expect(values.containsKey('fontWeight'), isFalse);
      expect(values['fontFamily'], 'sourcesanspro');
      expect(values['textAlign'], 'left');
      expect(values['lineHeight'], 1.2);
      expect(commonTextAttrs([sliceContent(a, 1, 2)])['fontWeight'], '700');
      // At a boundary the style to the left of the cursor applies, as when
      // typing.
      expect(commonTextAttrs([sliceContent(a, 1, 1)])['fontWeight'], '400');
    },
  );

  test('only wraps between words, like the browser', () {
    double height(String text, double width, String grow) => TextLayout.measure(
      Shape({
        'id': 't',
        'type': 'text',
        'growType': grow,
        'selrect': {'x': 0, 'y': 0, 'width': width, 'height': 10},
        'content': _content([
          [_run(text)],
        ]),
      }),
    ).height;
    final line = height('Word', 1000, 'fixed');
    expect(height('Counterrevolutionary', 20, 'fixed'), line);
    expect(height('Danube steam ship', 20, 'fixed'), closeTo(3 * line, 2));
    expect(height('Danube steam ship', 20, 'auto-width'), line);
  });

  test('list: bullets in front of the box, Enter continues it', () {
    final list = formatContent(
      _content([
        [_run('zero')],
        [_run('')],
        [_run('five')],
      ]),
      {'listStyleType': 'disc'},
    );
    expect(commonTextAttrs([list])['listStyleType'], 'disc');
    expect(
      commonTextAttrs([
        formatContent(
          list,
          {'listStyleType': 'none'},
          range: (start: 0, end: 2),
        ),
      ]).containsKey('listStyleType'),
      isFalse,
    );
    final longer = editContent(list, 'zero\n\nfive\nnine');
    expect(
      TextContent.parse(longer).paragraphs.map((p) => p.isListItem),
      everyElement(isTrue),
    );

    final shape = _demoText().patched({
      'content': list,
      'growType': 'auto-height',
    });
    final markers = TextLayout.markersOf(shape);
    expect(markers, hasLength(3));
    // Radius 0.16 and distance 0.33 of the font size.
    expect(markers.first.radius, closeTo(2.24, 1e-6));
    expect(markers.first.center.dx, closeTo(-(2.24 + 4.62), 1e-6));
    expect(markers[1].center.dy, greaterThan(markers.first.center.dy));
    expect(markers[1].paint, same(markers.first.paint));

    final rtl = shape.patched({
      'content': formatContent(list, {'textDirection': 'rtl'}),
    });
    expect(
      TextLayout.markersOf(rtl).first.center.dx,
      closeTo(shape.selrect.width + 2.24 + 4.62, 1e-6),
    );
    // An empty first entry has no bullet to take the color from.
    final empty = shape.patched({'content': editContent(list, '')});
    expect(TextLayout.markersOf(empty), isEmpty);
    expect(
      TextLayout.markersOf(
        shape.patched({
          'content': formatContent(list, {'listStyleType': 'none'}),
        }),
      ),
      isEmpty,
    );
  });

  test('differences are named as in Penpot', () {
    final a = _content([
      [_run('Text')],
    ]);
    expect(contentDiff(a, editContent(a, 'Texts')).groups, {
      'text-content-text',
    });
    final sized = contentDiff(a, formatContent(a, {'fontSize': '15'}));
    expect(sized.groups, {'text-content-attribute'});
    expect(sized.attrs, {'fontSize'});
    // Setting the default explicitly changes nothing.
    expect(
      contentDiff(a, formatContent(a, {'lineHeight': '1.20'})).groups,
      isEmpty,
    );
    final split = contentDiff(
      a,
      formatContent(a, {'fontWeight': '700'}, range: (start: 0, end: 2)),
    );
    expect(split.groups, {'text-content-structure'});
    expect(split.attrs, {'fontWeight'});
    expect(contentDiff(a, editContent(a, 'Te\nxt')).attrs, isEmpty);
  });

  test('numbers are in the text without rounding leftovers', () {
    expect(textNumber(1.2000000000000002), '1.2');
    expect(textNumber(16), '16');
    expect(textNumber(-0.0001), '0');
  });

  test('list of fonts: names, styles and IDs as in Penpot', () {
    final fonts = FontCatalog.parse(
      File('assets/gfonts.txt').readAsStringSync(),
    );
    expect(fonts.fonts, hasLength(1911));
    final work = fonts['gfont-work-sans']!;
    expect(work.variants, hasLength(18));
    expect(work.regular.id, 'regular');
    expect(
      work.attrsFor(work.variants.firstWhere((v) => v.id == '700italic')),
      {
        'fontId': 'gfont-work-sans',
        'fontFamily': 'Work Sans',
        'fontVariantId': '700italic',
        'fontWeight': '700',
        'fontStyle': 'italic',
      },
    );
    expect(fonts['gfont-abel']!.variants.map((v) => v.label), ['400']);
  });

  group('In the editor', () {
    late EditorController editor;

    PenpotPage page() => editor.page!;
    Shape named(String name) =>
        page().objects.values.firstWhere((s) => s.name == name);
    Json content(String id) => asJson(page()[id]!.json['content'])!;

    setUp(() {
      editor = EditorController()
        ..open(
          PenpotPackage.decode(File('assets/demo.penpot').readAsBytesSync()),
        );
    });

    test('a larger font makes the text grow, one step in the history', () {
      final before = page();
      final title = named('Title');
      editor
        ..select([title.id])
        ..setGrowType('auto-width');
      final small = page()[title.id]!.selrect;
      editor
        ..formatText('Font Size', {'fontSize': '40'}, mergeKey: 'fontSize')
        ..formatText('Font Size', {'fontSize': '60'}, mergeKey: 'fontSize');
      final big = page()[title.id]!;
      expect(commonTextAttrs(editor.selectedContents)['fontSize'], 60);
      expect(big.selrect.height, greaterThan(small.height));
      expect(big.selrect.topLeft, small.topLeft);
      expect(big.json['growType'], 'auto-width');
      expect(big.json.containsKey('positionData'), isFalse);
      editor
        ..undo()
        ..undo();
      expect(identical(page(), before), isTrue);
    });

    test('while typing, the style applies to the selected part', () {
      final title = named('Title');
      final text = plainText(title);
      editor.startTextEditing(title.id);
      expect(editor.textRange, (start: 0, end: text.length));
      editor
        ..selectText(0, 3)
        ..formatText('Weight', sourceSans.attrsFor(sourceSans.variants.last));
      expect(plainText(page()[title.id]!), text);
      expect(commonTextAttrs(editor.selectedContents)['fontWeight'], '900');
      editor.selectText(0, text.length);
      expect(
        commonTextAttrs(editor.selectedContents).containsKey('fontWeight'),
        isFalse,
      );
      editor
        ..selectText(4, 4)
        ..formatText('Align', {'textAlign': 'center'})
        ..stopTextEditing();
      expect(editor.textRange, isNull);
      expect(commonTextAttrs([content(title.id)])['textAlign'], 'center');
    });

    test('copies remember what deviates', () {
      final title = named('Title');
      editor
        ..apply('Copy', {
          title.id: title.patched({'shapeRef': 'x', 'remoteSynced': true}),
        })
        ..select([title.id])
        ..formatText('Font Size', {'fontSize': '50'});
      expect(asStringList(page()[title.id]!.json['touched']).toSet(), {
        'content-group',
        'text-content-attribute',
      });
      expect(page()[title.id]!.json.containsKey('remoteSynced'), isFalse);
    });

    test('fonts in use, own ones with the styles that occur', () {
      final title = named('Title');
      editor
        ..select([title.id])
        ..formatText('Font', {
          'fontId': 'custom-1',
          'fontFamily': 'House font',
          'fontVariantId': 'normal-700',
          'fontWeight': '700',
        });
      final used = editor.fonts.usedIn(editor.document!);
      final own = used.firstWhere((f) => f.id == 'custom-1');
      expect(own.name, 'House font (team)');
      expect(own.variants.map((v) => (v.id, v.weight)), [('normal-700', 700)]);
    });

    test('values changed by hand detach their token, the rest stays', () {
      Json tokens(String id) => asJson(page()[id]!.json['appliedTokens'])!;
      final shape = named('Corner radii');
      final title = named('Title');
      editor.apply('tokens', {
        shape.id: shape.patched({
          'appliedTokens': {
            'fill': 'red',
            'r1': 'round',
            'r2': 'round',
            'width': 'b',
            'x': 'left',
          },
        }),
        title.id: title.patched({
          'appliedTokens': {
            'fontSize': 'large',
            'lineHeight': 'line',
            'fill': 'text',
          },
        }),
      });
      expect(tokens(shape.id), hasLength(5));
      editor
        ..select([shape.id])
        ..updateSelected('Radius', (s) => s.patched({'r1': 99}));
      expect(tokens(shape.id).keys.toSet(), {'fill', 'r2', 'width', 'x'});
      editor.resizeEach(
        'Height',
        (s) => Size(s.selrect.width, s.selrect.height + 10),
      );
      expect(tokens(shape.id).keys.toSet(), {'fill', 'r2', 'width', 'x'});
      editor.moveSelectionBy(const Offset(0, 5));
      expect(tokens(shape.id).containsKey('x'), isTrue);
      editor.moveSelectionBy(const Offset(5, 0));
      expect(tokens(shape.id).keys.toSet(), {'fill', 'r2', 'width'});

      // Moving with the board is no change.
      final before = page();
      editor
        ..select([shape.parentId])
        ..moveSelectionBy(const Offset(30, 30));
      expect(tokens(shape.id).keys.toSet(), {'fill', 'r2', 'width'});
      expect(identical(detachTokens(before, before), before), isTrue);

      editor
        ..select([title.id])
        ..setText(title.id, 'Another Text');
      expect(tokens(title.id), hasLength(3));
      editor.formatText('Font Size', {'fontSize': '11'});
      expect(tokens(title.id).keys.toSet(), {'lineHeight', 'fill'});
    });
  });
}
