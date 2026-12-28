import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';
import 'dart:ui';

import 'package:flutter_test/flutter_test.dart';
import 'package:punktir/editor/editor_controller.dart';
import 'package:punktir/editor/shape_factory.dart';
import 'package:punktir/format/document_edit.dart';
import 'package:punktir/format/json_utils.dart';
import 'package:punktir/format/penpot_clipboard.dart';
import 'package:punktir/format/penpot_package.dart';
import 'package:punktir/format/transit.dart';
import 'package:punktir/geometry/combine.dart';
import 'package:punktir/model/path_data.dart';
import 'package:punktir/model/shape.dart';

const _visible = Rect.fromLTWH(0, 0, 1200, 900);

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  final bytes = File('assets/demo.penpot').readAsBytesSync();

  late EditorController editor;
  setUp(() {
    editor = EditorController()..open(PenpotPackage.decode(bytes));
  });
  tearDown(() => editor.dispose());

  Shape named(String name) =>
      editor.page!.objects.values.firstWhere((s) => s.name == name);

  /// Copies [ids] and stores the text for the check with Penpot's package.
  String copy(Iterable<String> ids, {String? keepAs}) {
    editor.select(ids);
    expect(editor.copySelection(), isNull);
    final text = editor.clipboardText!;
    expect(isPenpotClipboard(text), isTrue);
    if (keepAs != null) {
      File('build/shots/clip-$keepAs.json')
        ..createSync(recursive: true)
        ..writeAsStringSync(text);
    }
    return text;
  }

  Json raw(String text) => asJson(jsonDecode(text))!;

  /// Shape [id] the way it is on the clipboard.
  Json written(String text, String id) =>
      asJson(asJson(asJson(raw(text)['~:objects'])!['~u$id'])!['~#shape'])!;

  /// Empty things and the notation of outlines do not matter.
  Object? plain(Object? value, [String key = '', String type = '']) {
    if (key == 'content' && type != 'text' && type != 'svg-raw') {
      return pathFromBytes(pathToBytes(PathData.parse(value)));
    }
    final json = asJson(value);
    if (json != null) {
      return {
        for (final MapEntry(key: name, value: item) in json.entries)
          if (item != null && name != 'positionData')
            name: plain(item, name, key.isEmpty ? '${json['type']}' : ''),
      };
    }
    return value is List ? [for (final item in value) plain(item, '-')] : value;
  }

  test('everything from the demo file arrives unchanged', () {
    final page = editor.page!;
    final text = copy(page.root.children, keepAs: 'demo');
    final read = readPenpotClipboard(text);
    expect(read.ids.toList(), page.root.children);
    expect(read.page.objects, hasLength(page.objects.length));
    for (final shape in page.objects.values) {
      if (shape.isRoot) continue;
      final before = plain(shape.json);
      final after = plain(read.page[shape.id]!.json);
      expect(
        sameJson(before, after),
        isTrue,
        reason: '${shape.name}\n${jsonEncode(before)}\n${jsonEncode(after)}',
      );
    }
  });

  test('images are included, and Penpot should upload them', () {
    final picture = named('Image, cropped');
    final id = '${asJson(picture.rawFills.first['fillImage'])!['id']}';
    final text = copy([picture.id]);
    final data = raw(text);
    // The same file would mean for Penpot: the images are already there.
    expect(data['~:file-id'], isNot('~u${editor.page!.fileId}'));
    final image = asJson((asJson(data['~:images'])!['~#set'] as List).single)!;
    expect(image['~:id'], '~u$id');
    final document = editor.document!;
    final read = readPenpotClipboard(text).document;
    expect(
      read.entries[read.mediaToObject[id]],
      document.entries[document.mediaToObject[id]],
    );
    expect(
      raw(copy([named('Corner radii').id]))['~:file-id'],
      '~u${editor.page!.fileId}',
    );
  });

  test('from a board, the position inside it counts', () {
    final board = named('Fills');
    final first = editor.page![board.children.first]!;
    final text = copy([first.id]);
    expect(
      readPenpotClipboard(text).page[first.id]!.selrect.topLeft,
      first.selrect.topLeft - board.selrect.topLeft,
    );
    // Together with something outside, the position on the page applies.
    final both = copy([first.id, named('Strokes').id]);
    expect(readPenpotClipboard(both).page[first.id]!.selrect, first.selrect);
  });

  test("Penpot's types", () {
    final board = named('Fills');
    editor.apply('Setup', {
      board.id: board.patched({
        'name': '~Edge',
        'touched': ['fill-group'],
        'hidden': null,
        'fills': [
          {
            'fillColor': '#ffffff',
            'fillColorGradient': {
              'type': 'linear',
              'startX': 0,
              'startY': 0,
              'endX': 1,
              'endY': 1,
              'width': 1,
              'stops': [
                {'color': '#000000', 'offset': 0, 'opacity': 1},
              ],
              'own': 1,
            },
            'fillColorRefId': 'no-id',
            'own': 1,
          },
          {'fillOpacity': 1},
        ],
        'strokes': [
          {'strokeColor': '#000000', 'strokeStyle': 'none', 'strokeWidth': 2},
        ],
        'appliedTokens': {'strokeWidth': 'edge', 'r1': 'corner'},
        'pluginData': {
          'shared/own': {'My key': '~x'},
        },
        'shadow': [
          {
            'style': 'drop-shadow',
            'offsetX': 1,
            'offsetY': 1,
            'blur': 2,
            'spread': 0,
            'hidden': false,
            'color': {'color': '#000000', 'opacity': 1},
          },
        ],
      }),
    });
    final json = written(copy([board.id], keepAs: 'types'), board.id);
    expect(json['~:name'], '~~Edge');
    expect(json['~:type'], '~:frame');
    expect(json['~:id'], '~u${board.id}');
    expect(json['~:shapes'], everyElement(startsWith('~u')));
    expect(json['~:touched'], {
      '~#set': ['~:fill-group'],
    });
    expect(json.containsKey('~:hidden'), isFalse);
    expect(asJson(json['~:selrect'])!.keys, ['~#rect']);
    expect(asJson((json['~:points'] as List).first)!.keys, ['~#point']);
    expect(asJson(json['~:transform'])!.keys, ['~#matrix']);

    // Exactly one color, without anything unknown.
    final fill = asJson((json['~:fills'] as List).single)!;
    expect(fill.keys, ['~:fill-color-gradient']);
    final gradient = asJson(fill.values.single)!;
    expect(gradient['~:type'], '~:linear');
    expect(gradient.containsKey('~:own'), isFalse);
    expect(json['~:strokes'], [
      {
        '~:stroke-color': '#000000',
        '~:stroke-style': '~:solid',
        '~:stroke-width': 2,
      },
    ]);
    expect(json['~:applied-tokens'], {
      '~:stroke-width-top': 'edge',
      '~:stroke-width-right': 'edge',
      '~:stroke-width-bottom': 'edge',
      '~:stroke-width-left': 'edge',
      '~:r1': 'corner',
    });
    expect(json['~:plugin-data'], {
      '~:shared/own': {'My key': '~~x'},
    });
    // In Penpot, shadows explicitly need an ID, even an empty one.
    final shadow = asJson((json['~:shadow'] as List).single)!;
    expect(shadow, containsPair('~:id', null));
    expect(shadow['~:style'], '~:drop-shadow');
  });

  test('old things from earlier files', () {
    editor
      ..select([named('Corner radii').id, named('Star').id])
      ..combineSelection(BoolKind.union);
    final shape = editor.selectedShapes.single;
    expect(shape.type, ShapeType.boolean);
    final title = named('Title');
    final board = named('Fills');
    editor.apply('Setup', {
      title.id: title.patched({
        'content': {
          'type': 'root',
          'children': [
            {
              'type': 'paragraph-set',
              'children': [
                {
                  'type': 'paragraph',
                  'fontFamily': '',
                  'children': [
                    {
                      'text': 'Hello',
                      'fontSize': 14,
                      'lineHeight': 1.2,
                      'fillColor': '#ff0000',
                      'fillOpacity': 0.5,
                    },
                  ],
                },
              ],
            },
          ],
        },
      }),
      board.id: board.patched({
        'layoutPadding': {'p1': -1e-14, 'p2': 4, 'p3': 0, 'p4': 4},
      }),
      shape.id: shape.patched(
        {'boolContent': shape.pathData!.toJson()},
        remove: ['content'],
      ),
    });
    final text = copy([title.id, board.id, shape.id], keepAs: 'alt');
    expect(written(text, board.id)['~:layout-padding'], {
      '~:p1': 0,
      '~:p2': 4,
      '~:p3': 0,
      '~:p4': 4,
    });
    final bool = written(text, shape.id);
    expect(bool.containsKey('~:bool-content'), isFalse);
    expect(asJson(bool['~:content'])!.keys, ['~#penpot/path-data']);
    final content = jsonEncode(written(text, title.id)['~:content']);
    expect(
      content,
      contains(
        '"~:text":"Hello","~:font-size":"14","~:line-height":1.2,"~:fills":[{"~:fill-color":"#ff0000","~:fill-opacity":0.5}]',
      ),
    );
    expect(content, isNot(contains('font-family')));
  });

  test('variants take their properties along', () {
    editor
      ..select([named('Strokes').id])
      ..createComponentFromSelection()
      ..variants.create();
    final set = editor.page!.objects.values.singleWhere(
      (s) => s.isVariantContainer,
    );
    final text = copy([set.id], keepAs: 'variants');
    editor
      ..open(blankDocument('New', newId))
      ..pasteFrom(
        readPenpotClipboard(text).document,
        readPenpotClipboard(text).page,
        {set.id},
        null,
        _visible,
      );
    expect(editor.library.components, hasLength(2));
    expect(editor.selectedShapes.single.isVariantContainer, isTrue);
  });

  test('a part of a copy can be copied on its own', () {
    editor
      ..select([named('Strokes').id])
      ..createComponentFromSelection()
      ..duplicateSelection();
    final copyOf = editor.selectedShapes.single;
    expect(copyOf.isCopy, isTrue);
    final part = editor.page![copyOf.children.first]!;
    expect(part.isCopy, isTrue);
    final text = copy([part.id]);
    expect(written(text, part.id).containsKey('~:shape-ref'), isFalse);
    editor
      ..select(const [])
      ..paste(at: null, visible: _visible);
    final pasted = editor.selectedShapes.single;
    expect(pasted.name, part.name);
    expect(pasted.isCopy, isFalse);
    // The original is still attached to its component.
    expect(editor.page![part.id]!.isCopy, isTrue);
  });

  test('what is too large only gets on the clipboard by name', () {
    final picture = named('Image, cropped');
    final id = '${asJson(picture.rawFills.first['fillImage'])!['id']}';
    final document = editor.document!;
    editor.open(
      document.copyWith(
        entries: {
          ...document.entries,
          document.mediaToObject[id]!: Uint8List(13 * 1024 * 1024),
        },
      ),
    );
    editor
      ..select([picture.id])
      ..copySelection();
    expect(editor.clipboardFitsPenpot, isFalse);
    expect(editor.clipboardText, 'Image, cropped');
    editor
      ..select(const [])
      ..paste(at: null, visible: _visible);
    expect(editor.selectedShapes.single.name, 'Image, cropped');
  });
}
