import 'dart:convert';
import 'dart:io';
import 'dart:ui';

import 'package:flutter_test/flutter_test.dart';
import 'package:punktir/editor/editor_controller.dart';
import 'package:punktir/editor/shape_factory.dart';
import 'package:punktir/format/document_edit.dart';
import 'package:punktir/format/json_utils.dart';
import 'package:punktir/format/penpot_clipboard.dart';
import 'package:punktir/format/penpot_package.dart';
import 'package:punktir/model/document.dart';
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
  Json entryOf(String path) =>
      asJson(jsonDecode(utf8.decode(editor.document!.entries[path]!)))!;
  String fileId() => editor.page!.fileId;

  /// Copies [names], opens an empty file and pastes them there.
  Future<String?> carry(List<String> names) async {
    editor.select([for (final name in names) named(name).id]);
    expect(editor.copySelection(), isNull);
    editor.open(blankDocument('New', newId));
    expect(editor.canPaste, isTrue);
    return editor.paste(at: null, visible: _visible);
  }

  /// Images that are listed in [document].
  Set<String> mediaIn(PenpotDocument document) => {
    for (final path in document.entries.keys)
      if (path.contains('/media/'))
        path.split('/').last.replaceFirst('.json', ''),
  };

  /// What the file contains after saving.
  Future<PenpotDocument> saved() async =>
      PenpotPackage.decode(await PenpotPackage.write(editor.document!));

  test('images come along, once per image', () async {
    final picture = named('Image, cropped');
    final id = '${asJson(picture.rawFills.first['fillImage'])!['id']}';
    final content =
        editor.document!.entries[editor.document!.mediaToObject[id]]!;
    editor.apply('Setup', {
      picture.id: picture.patched({
        'fills': [picture.rawFills.first, picture.rawFills.first],
      }),
    });
    expect(await carry(['Image, cropped']), isNull);

    final pasted = editor.selectedShapes.single;
    final ids = {
      for (final fill in pasted.rawFills) '${asJson(fill['fillImage'])!['id']}',
    };
    expect(ids, hasLength(1));
    expect(ids.single, isNot(id));
    final document = await saved();
    expect(mediaIn(document), ids);
    expect(document.entries[document.mediaToObject[ids.single]], content);
    // The crop area stays.
    expect(
      sameJson(
        asJson(pasted.rawFills.first['fillImage'])!['transform'],
        asJson(picture.rawFills.first['fillImage'])!['transform'],
      ),
      isTrue,
    );
    editor.undo();
    expect(editor.page!.root.children, isEmpty);
    expect(mediaIn(editor.document!), isEmpty);
    editor.redo();
    expect(mediaIn(editor.document!), ids);
  });

  test('into the middle, with content and own IDs', () async {
    final before = named('Fills');
    await carry(['Fills']);
    final board = editor.selectedShapes.single;
    expect(board.name, 'Fills');
    expect(board.id, isNot(before.id));
    expect(board.children, hasLength(before.children.length));
    expect(board.bounds.center.dx, closeTo(_visible.center.dx, 1));
    for (final shape in editor.page!.subtreeOf(board.id)) {
      final parent = editor.page![shape.parentId]!;
      expect(parent.children, contains(shape.id));
    }
    expect(
      (await saved()).pages.single.objects,
      hasLength(editor.page!.objects.length),
    );
  });

  test(
    'references to colors and typographies of the old file are dropped',
    () async {
      final star = named('Star');
      final title = named('Title');
      Json linked(Object? node) => switch (node) {
        final Map<Object?, Object?> map => {
          for (final MapEntry(:key, :value) in map.entries)
            '$key': value is List ? [for (final v in value) linked(v)] : value,
          if (map['text'] != null) ...{
            'typographyRefId': 'font',
            'typographyRefFile': fileId(),
          },
        },
        _ => const {},
      };
      editor.apply('Setup', {
        star.id: star.patched({
          'fills': [
            {
              ...star.rawFills.first,
              'fillColorRefId': 'color',
              'fillColorRefFile': fileId(),
            },
          ],
        }),
        title.id: title.patched({'content': linked(title.json['content'])}),
      });
      await carry(['Star', 'Title']);
      expect(
        jsonEncode([for (final s in editor.selectedShapes) s.json]),
        isNot(contains('Ref')),
      );
      expect(
        named('Star').rawFills.first['fillColor'],
        star.rawFills.first['fillColor'],
      );
    },
  );

  test('a copied layout is not recalculated', () {
    // It is only like this if a font is missing or Penpot calculates
    // differently.
    final board = named('Strokes');
    editor.apply('Setup', {
      board.id: board.patched(const {'layout': 'flex', 'layoutFlexDir': 'row'}),
    });
    final first = editor.page![editor.page![board.id]!.children.first]!;
    final odd = editor.page!.withShapes({first.id: first.translated(7, 3)});
    final file = editor.document!.withPage(odd);
    Offset inside(PenpotPage page, String board) =>
        page[page[board]!.children.first]!.bounds.topLeft -
        page[board]!.bounds.topLeft;
    final wanted = inside(odd, board.id);

    editor.open(blankDocument('New', newId));
    expect(editor.pasteFrom(file, odd, {board.id}, null, _visible), isNull);
    final copy = editor.selection.single;
    expect((inside(editor.page!, copy) - wanted).distance, lessThan(0.01));
    editor.duplicateSelection();
    final twin = editor.selection.single;
    expect(twin, isNot(copy));
    expect((inside(editor.page!, twin) - wanted).distance, lessThan(0.01));
  });

  group('Components', () {
    late String component;

    /// Turns “Strokes” into a component with a copy beside it.
    void prepare() {
      editor
        ..select([named('Strokes').id])
        ..createComponentFromSelection();
      final item = editor.library.components.single;
      component = item.id;
      expect(editor.insertComponent(item, visible: _visible), isNull);
      final copy = editor.selectedShapes.single;
      editor.apply('Name', {
        copy.id: copy.patched({'name': 'Copy'}, touch: 'name-group'),
      });
    }

    test('a main component becomes a new one here', () async {
      prepare();
      expect(await carry(['Strokes']), isNull);
      final main = editor.selectedShapes.single;
      expect(main.isMainComponent, isTrue);
      expect(main.json['componentId'], isNot(component));
      expect(main.json['componentFile'], fileId());
      final entry = entryOf(
        'files/${fileId()}/components/${main.json['componentId']}.json',
      );
      expect(entry['name'], 'Strokes');
      expect(entry['mainInstanceId'], main.id);
      expect(entry['mainInstancePage'], editor.page!.id);
      expect(editor.library.components.single.id, main.json['componentId']);
    });

    test('a copy beside it follows the new one', () async {
      prepare();
      expect(await carry(['Strokes', 'Copy']), isNull);
      final main = editor.selectedShapes.firstWhere((s) => s.isMainComponent);
      final copy = editor.selectedShapes.firstWhere((s) => s.isCopy);
      expect(copy.json['componentId'], main.json['componentId']);
      expect(copy.json['componentFile'], fileId());
      expect(copy.json['shapeRef'], main.id);
      final mains = {for (final s in editor.page!.subtreeOf(main.id)) s.id};
      for (final part in editor.page!.subtreeOf(copy.id)) {
        expect(mains, contains(part.json['shapeRef']));
      }
      // The link is alive: a change follows.
      final part = editor.page![main.children.first]!;
      editor.apply('Opacity', {
        part.id: part.patched({'opacity': 0.25}),
      });
      final follower = editor.page!
          .subtreeOf(copy.id)
          .firstWhere((s) => s.json['shapeRef'] == part.id);
      expect(follower.opacity, 0.25);
    });

    test('a copy on its own gets detached', () async {
      prepare();
      expect(await carry(['Copy']), contains('detached'));
      for (final shape in editor.page!.objects.values) {
        expect(shape.isCopy || shape.isComponentRoot, isFalse);
      }
      expect(editor.library.components, isEmpty);
    });

    test('back in the same file it stays linked', () async {
      prepare();
      final file = await PenpotPackage.write(editor.document!);
      editor
        ..select([named('Copy').id])
        ..copySelection()
        ..open(PenpotPackage.decode(file))
        ..select([]);
      expect(editor.paste(at: null, visible: _visible), isNull);
      final copy = editor.selectedShapes.single;
      expect(copy.json['componentId'], component);
      expect(copy.json['shapeRef'], named('Strokes').id);
      expect(editor.library.components, hasLength(1));
    });

    test('a group with a main component in it', () async {
      prepare();
      final main = named('Strokes');
      editor
        ..select([main.id])
        ..groupSelection();
      final group = editor.selectedShapes.single;
      expect(await carry([group.name]), isNull);
      final inner = editor.page!.objects.values.where((s) => s.isMainComponent);
      expect(inner.single.json['componentFile'], fileId());
      expect(editor.library.components, hasLength(1));
    });
  });

  group('From Penpot in the browser', () {
    const id = '6fb3b8c0-1111-8000-8000-00000000000';

    /// This is how `transit-js` encodes an outline: start, curve, end.
    const outline =
        '~bAQAAAAAAAAAAAAAAAAAAAAAAAAAAACBBAACgQQMAAAAAAIA/AAAAQAAAQEAAAIBA'
        'AAD0QQAAIEIEAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAA';

    Json shape(String number, String type, Json rest) {
      const rect = {
        '~:x': 0,
        '~:y': 0,
        '~:width': 40,
        '~:height': 20,
        '~:x1': 0,
        '~:y1': 0,
        '~:x2': 40,
        '~:y2': 20,
      };
      const identity = {
        '~#matrix': {
          '~:a': 1, '~:b': 0, '~:c': 0, '~:d': 1, '~:e': 0, '~:f': 0, //
        },
      };
      return {
        '~#shape': {
          '~:id': '~u$id$number',
          '~:type': '~:$type',
          '~:name': type,
          '~:parent-id': '~u${id}9',
          '~:frame-id': '~u${id}9',
          '~:selrect': {'~#rect': rect},
          '~:points': [
            for (final (x, y) in const [(0, 0), (40, 0), (40, 20), (0, 20)])
              {
                '~#point': {'~:x': x, '~:y': y},
              },
          ],
          '~:transform': identity,
          '~:transform-inverse': identity,
          '~:blend-mode': null,
          ...rest,
        },
      };
    }

    String clip(List<Json> shapes, {List<Json> images = const []}) =>
        jsonEncode({
          '~:type': '~:copied-shapes',
          '~:version': 67,
          '~:features': {
            '~#set': ['components/v2'],
          },
          '~:file-id': '~u${id}f',
          '~:selected': {
            '~#ordered-set': [
              for (final shape in shapes)
                if (asJson(shape['~#shape'])!['~:parent-id'] == '~u${id}9')
                  asJson(shape['~#shape'])!['~:id'],
            ],
          },
          '~:objects': {
            for (final shape in shapes)
              '${asJson(shape['~#shape'])!['~:id']}': shape,
          },
          '~:images': {'~#set': images},
        });

    void paste(String text) {
      expect(isPenpotClipboard(text), isTrue);
      final (:document, :page, :ids) = readPenpotClipboard(text);
      editor.open(blankDocument('New', newId));
      expect(editor.pasteFrom(document, page, ids, null, _visible), isNull);
    }

    test('shapes, text and images', () async {
      final picture = base64Encode(const [
        0x89,
        0x50,
        0x4E,
        0x47,
        13,
        10,
        26,
        10,
      ]);
      paste(
        clip(
          [
            shape('1', 'path', {
              '~:content': {'~#penpot/path-data': outline},
              '~:fills': {
                '~#penpot/fills': [
                  {'~:fill-color': '#FF0000', '~:fill-opacity': 0.5},
                ],
              },
              '~:touched': {
                '~#set': ['~:fill-group'],
              },
            }),
            shape('2', 'text', {
              '~:name': '~~Title',
              '~:grow-type': '~:auto-width',
              '~:position-data': [
                {'~:x': 1},
              ],
              '~:content': {
                '~:type': 'root',
                '~:children': [
                  {
                    '~:type': 'paragraph-set',
                    '~:children': [
                      {
                        '~:type': 'paragraph',
                        '~:children': [
                          {
                            '~:text': '~^Hello',
                            '~:font-size': '20',
                            '~:typography-ref-id': '~u${id}7',
                            '~:typography-ref-file': '~u${id}f',
                          },
                        ],
                      },
                    ],
                  },
                ],
              },
            }),
            shape('3', 'rect', {
              '~:fills': [
                {
                  '~:fill-opacity': 1,
                  '~:fill-image': {
                    '~:id': '~u${id}8',
                    '~:width': 4,
                    '~:height': 2,
                    '~:mtype': 'image/png',
                    '~:name': 'Photo',
                  },
                },
              ],
            }),
          ],
          images: [
            {
              '~:id': '~u${id}8',
              '~:name': 'Photo',
              '~:data': 'data:image/png;base64,$picture',
            },
          ],
        ),
      );
      final [path, text, rect] = editor.selectedShapes;
      expect(path.type, ShapeType.path);
      expect(path.pathData!.segments, hasLength(3));
      expect(path.fills.single.opacity, 0.5);
      expect(path.json.containsKey('blendMode'), isFalse);
      expect(text.name, '~Title');
      expect(text.json['growType'], 'auto-width');
      expect(text.json.containsKey('positionData'), isFalse);
      final span = text.text.paragraphs.single.spans.single;
      expect(span.text, '^Hello');
      expect(span.fontSize, 20);
      expect(jsonEncode(text.json), isNot(contains('typographyRef')));
      final document = await saved();
      expect(mediaIn(document), {
        asJson(rect.rawFills.single['fillImage'])!['id'],
      });
      expect(document.pages.single.objects, hasLength(4));
    });

    test('main component with content', () {
      paste(
        clip([
          shape('1', 'frame', {
            '~:name': 'Button / Large',
            '~:component-id': '~u${id}5',
            '~:component-file': '~u${id}f',
            '~:component-root': true,
            '~:main-instance': true,
            '~:shapes': ['~u${id}2'],
          }),
          shape('2', 'rect', {
            '~:parent-id': '~u${id}1',
            '~:frame-id': '~u${id}1',
          }),
        ]),
      );
      final item = editor.library.components.single;
      expect(item.fullName, 'Button / Large');
      final main = editor.selectedShapes.single;
      expect(main.json['componentFile'], fileId());
      expect(editor.page!.subtreeOf(main.id), hasLength(2));
    });

    test('what cannot be pasted', () {
      expect(isPenpotClipboard('Hello'), isFalse);
      expect(isPenpotClipboard('{"a": 1}'), isFalse);
      for (final text in [
        '{"~:type":"~:copied-props","~:props":{}}',
        '{"~:type":"~:copied-shapes","~:selected":[]}',
        '{"~:type":"~:copied-shapes"',
      ]) {
        expect(
          () => readPenpotClipboard(text),
          throwsA(isA<PenpotFormatException>()),
        );
      }
    });
  });
}
