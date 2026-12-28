import 'dart:convert';
import 'dart:io';
import 'dart:ui';

import 'package:flutter_test/flutter_test.dart';
import 'package:punktir/editor/editor_controller.dart';
import 'package:punktir/editor/layout_edit.dart';
import 'package:punktir/editor/shape_factory.dart';
import 'package:punktir/editor/shape_props.dart';
import 'package:punktir/editor/text_edit.dart';
import 'package:punktir/format/document_edit.dart';
import 'package:punktir/format/json_utils.dart';
import 'package:punktir/format/penpot_clipboard.dart';
import 'package:punktir/format/penpot_package.dart';
import 'package:punktir/model/shape.dart';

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
  Shape at(String id) => editor.page![id]!;

  String? carry(String from, String to) {
    editor
      ..select([named(from).id])
      ..copyProps()
      ..select([named(to).id]);
    return editor.pasteProps();
  }

  test('the look moves, size and name stay', () {
    final before = named('Corner radii');
    editor.apply('Setup', {
      named('Star').id: named('Star').patched({'opacity': 0.4}),
    });
    final star = named('Star');
    expect(carry('Star', 'Corner radii'), isNull);
    final after = named('Corner radii');
    expect(after.selrect, before.selrect);
    expect(after.type, before.type);
    expect(after.opacity, 0.4);
    expect(sameJson(after.json['fills'], star.json['fills']), isTrue);
    expect(sameJson(after.json['shadow'], star.json['shadow']), isTrue);
    // The star has no radii, its own ones stay.
    expect(after.radii, before.radii);
    editor.undo();
    expect(sameJson(named('Corner radii').json, before.json), isTrue);
  });

  test('the font moves between texts, the words stay', () {
    final title = named('Title');
    final other = editor.page!.objects.values.firstWhere(
      (s) => s.type == ShapeType.text && plainText(s) != plainText(title),
    );
    final words = plainText(other);
    editor
      ..select([title.id])
      ..copyProps()
      ..select([other.id])
      ..pasteProps();
    final now = at(other.id);
    expect(plainText(now), words);
    final span = now.text.paragraphs.first.spans.first;
    final source = title.text.paragraphs.first.spans.first;
    expect(span.fontSize, source.fontSize);
    expect(span.fontWeight, source.fontWeight);
    expect(now.json.containsKey('positionData'), isFalse);
  });

  test('a fill colors text, and text a shape', () {
    final color = named('Star').rawFills.single['fillColor'];
    carry('Star', 'Title');
    expect(
      jsonEncode(named('Title').json['content']),
      contains('"fillColor":"$color"'),
    );
    carry('Title', 'Corner radii');
    expect(named('Corner radii').rawFills.single['fillColor'], color);
  });

  test('a layout moves to boards and arranges their content', () {
    final source = named('Fills').id;
    editor.select([source]);
    expect(editor.toggleLayout(), isNull);
    editor.setLayoutAttrs(
      'Layout',
      (_) => {
        'layoutFlexDir': 'column',
        'layoutGap': {'rowGap': 13, 'columnGap': 13},
        'layoutItemHSizing': 'auto',
      },
    );
    expect(carry('Fills', 'Strokes'), isNull);
    final board = named('Strokes');
    expect(board.isFlex, isTrue);
    expect(board.json['layoutFlexDir'], 'column');
    expect(asJson(board.json['layoutGap'])!['rowGap'], 13);
    final [first, second, ...] = [
      for (final id in board.children) at(id).selrect,
    ];
    expect(first.left, closeTo(second.left, 0.01));

    // A rectangle has no content that it could fit.
    carry('Fills', 'Corner radii');
    expect(named('Corner radii').json['layout'], isNull);
    expect(named('Corner radii').json['layoutItemHSizing'], isNot('auto'));
  });

  test('tracks and empty cells come from a grid', () {
    final source = named('Fills').id;
    editor
      ..select([source])
      ..toggleLayout(LayoutKind.grid);
    carry('Fills', 'Strokes');
    final board = named('Strokes');
    expect(board.isGrid, isTrue);
    final placed = [
      for (final cell in asJson(board.json['layoutGridCells'])!.values)
        ...asStringList(asJson(cell)!['shapes']),
    ];
    expect(placed.toSet(), board.children.toSet());
  });

  test('tokens go along with their value', () {
    final star = named('Star');
    final corner = named('Corner radii');
    editor.apply('Setup', {
      star.id: star.patched({
        'appliedTokens': {'fill': 'brand', 'width': 'wide'},
      }),
      corner.id: corner.patched({
        'appliedTokens': {'fill': 'alt', 'r1': 'corner', 'shadow': 'deep'},
      }),
    });
    carry('Star', 'Corner radii');
    expect(asJson(named('Corner radii').json['appliedTokens']), {
      'fill': 'brand',
      'r1': 'corner',
    });
  });

  test('into another file, with an image and without a foreign color', () {
    final picture = named('Image, cropped');
    editor.apply('Setup', {
      picture.id: picture.patched({
        'strokes': [
          {
            'strokeColor': '#ff0000',
            'strokeWidth': 2,
            'strokeStyle': 'solid',
            'strokeAlignment': 'center',
            'strokeOpacity': 1,
            'strokeColorRefId': newId(),
            'strokeColorRefFile': editor.page!.fileId,
          },
        ],
      }),
    });
    editor
      ..select([picture.id])
      ..copyProps();
    final text = editor.clipboardText!;
    File('build/shots/clip-properties.json')
      ..createSync(recursive: true)
      ..writeAsStringSync(text);
    expect(isPenpotClipboard(text), isTrue);
    expect(isPenpotProps(text), isTrue);

    void check(String? Function() paste) {
      editor.open(blankDocument('New', newId));
      final rect = createShape(
        id: newId(),
        tool: EditorTool.rect,
        rect: const Rect.fromLTWH(0, 0, 50, 50),
        parent: editor.page!.root,
      );
      editor
        ..insert('New', rect, kRootId)
        ..select([rect.id]);
      final before = editor.document!.entries.length;
      expect(paste(), isNull);
      final shape = editor.selectedShapes.single;
      final id = '${asJson(shape.rawFills.single['fillImage'])!['id']}';
      expect(editor.document!.mediaToObject.containsKey(id), isTrue);
      expect(editor.document!.entries.length, greaterThan(before));
      final stroke = asJsonList(shape.json['strokes']).single;
      expect(stroke['strokeColor'], '#ff0000');
      expect(stroke['strokeColorRefId'], isNull);
    }

    check(editor.pasteProps);
    // The same through the text, the way it would come from Penpot in the
    // browser.
    final read = readPenpotProps(text);
    check(() => editor.pastePropsFrom(read.document, read.page, read.id));
  });

  test('text and layout survive the way through Penpot', () {
    editor
      ..select([named('Fills').id])
      ..toggleLayout();
    for (final name in ['Title', 'Fills']) {
      editor
        ..select([named(name).id])
        ..copyProps();
      final text = editor.clipboardText!;
      File(
          'build/shots/clip-properties-${name == 'Title' ? 'text' : 'layout'}.json',
        )
        ..createSync(recursive: true)
        ..writeAsStringSync(text);
      final read = readPenpotProps(text);
      final props = extractProps(named(name));
      final again = extractProps(read.page[read.id]!);
      expect(sameJson(again, props), isTrue, reason: '$props\n$again');
    }
  });

  test('without a selection, and with locked ones', () {
    editor
      ..select([named('Star').id])
      ..copyProps()
      ..select(const []);
    expect(editor.pasteProps(), isNotNull);
    final corner = named('Corner radii');
    editor
      ..apply('Lock', {
        corner.id: corner.patched(const {'blocked': true}),
      })
      ..select([corner.id]);
    expect(editor.pasteProps(), isNotNull);
    expect(
      sameJson(named('Corner radii').json['fills'], corner.json['fills']),
      isTrue,
    );
    // Properties are not a shape that could be pasted.
    expect(editor.canPaste, isFalse);
  });
}
