import 'dart:io';
import 'dart:ui';

import 'package:flutter_test/flutter_test.dart';
import 'package:punktir/editor/editor_controller.dart';
import 'package:punktir/editor/layer_search.dart';
import 'package:punktir/editor/text_edit.dart';
import 'package:punktir/format/json_utils.dart';
import 'package:punktir/format/penpot_package.dart';
import 'package:punktir/model/shape.dart';

import 'component_checks.dart';

/// A text tree: per paragraph its spans with text and font weight.
Json content(List<List<(String, String)>> paragraphs) => {
  'type': 'root',
  'children': [
    {
      'type': 'paragraph-set',
      'children': [
        for (final runs in paragraphs)
          {
            'type': 'paragraph',
            'children': [
              for (final (text, weight) in runs)
                {'text': text, 'fontWeight': weight},
            ],
          },
      ],
    },
  ],
};

List<List<(String, String)>> runsOf(Json content) => [
  for (final set in asJsonList(content['children']))
    for (final paragraph in asJsonList(set['children']))
      [
        for (final leaf in asJsonList(paragraph['children']))
          ('${leaf['text']}', '${leaf['fontWeight']}'),
      ],
];

RegExp any(String text) =>
    RegExp(RegExp.escape(text), caseSensitive: false, unicode: true);

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  final bytes = File('assets/demo.penpot').readAsBytesSync();

  late EditorController editor;
  late LayerSearch search;
  late int revealed;
  setUp(() {
    editor = EditorController()..open(PenpotPackage.decode(bytes));
    revealed = 0;
    search = LayerSearch(editor, onReveal: () => revealed++);
  });
  tearDown(() {
    search.dispose();
    editor.dispose();
  });

  Shape named(String name) =>
      editor.page!.objects.values.firstWhere((s) => s.name == name);
  String textOf(String id) =>
      plainContent(asJson(editor.page![id]!.json['content']));
  String addText(String text, double y) {
    editor.pasteText(text, at: Offset(3000, y), visible: Rect.zero);
    return editor.selection.single;
  }

  group('replaceInContent', () {
    test('takes the style of the first replaced character', () {
      final before = content([
        [('Only ', '400'), ('Today', '700'), (' open, today!', '400')],
      ]);
      expect(runsOf(replaceInContent(before, any('today'), 'tomorrow')), [
        [('Only ', '400'), ('tomorrow', '700'), (' open, tomorrow!', '400')],
      ]);
      // At the start and across two spans.
      final split = content([
        [('Pri', '700'), ('ce and price', '400')],
      ]);
      expect(runsOf(replaceInContent(split, any('price'), 'Value')), [
        [('Value', '700'), (' and Value', '400')],
      ]);
    });

    test('keeps paragraphs and copes with special characters', () {
      final before = content([
        [('1.5 (new)', '400')],
        [('', '400')],
        [('145 (new)', '700')],
      ]);
      expect(runsOf(replaceInContent(before, any('1.5'), r'$1')), [
        [('\$1 (new)', '400')],
        [('', '400')],
        [('145 (new)', '700')],
      ]);
      expect(runsOf(replaceInContent(before, any(' (new)'), '')), [
        [('1.5', '400')],
        [('', '400')],
        [('145', '700')],
      ]);
      expect(
        identical(replaceInContent(before, any('missing'), 'x'), before),
        isTrue,
      );
    });
  });

  test('finds in names or in the text, in the order of the list', () {
    search
      ..toggle(replaces: false)
      ..query = 'STROKE';
    expect(search.scope, SearchScope.names);
    expect(search.results.map((s) => s.name), contains('Stroke mixed'));
    expect(
      search.results.every((s) => s.name.toLowerCase().contains('stroke')),
      isTrue,
    );
    search.scope = SearchScope.texts;
    expect(search.results, isNotEmpty);
    expect(search.results.every((s) => s.type == ShapeType.text), isTrue);
    expect(textOf(search.results.first.id).toLowerCase(), contains('stroke'));

    // The same key closes it again.
    search.scope = SearchScope.names;
    search.toggle(replaces: false);
    expect(search.isOpen, isFalse);
    expect(search.results, isEmpty);
  });

  test('goes through the matches in order', () {
    final ids = [for (var i = 0; i < 3; i++) addText('Line $i', i * 50)];
    editor.select(const []);
    search
      ..toggle(replaces: true)
      ..query = 'line';
    expect(search.position, isNull);
    final seen = <String>[];
    for (var i = 0; i < 4; i++) {
      search.step();
      seen.add(editor.selection.single);
    }
    expect(seen.take(3).toSet(), ids.toSet());
    expect(seen[3], seen[0]);
    search.step(-1);
    expect(editor.selection.single, seen[2]);
    expect(search.position, 2);
    expect(revealed, 5);
  });

  test('replaces one and moves on', () {
    final ids = {for (var i = 0; i < 3; i++) addText('Price $i', i * 50)};
    editor.select(const []);
    search
      ..toggle(replaces: true)
      ..query = 'price'
      ..replacement = 'Old Price';
    final width = editor.page![ids.first]!.selrect.width;
    for (var i = 0; i < 3; i++) {
      search.replaceOne();
    }
    // The new text contains the old one, still every layer got its turn once.
    expect(ids.map(textOf).toSet(), {
      'Old Price 0',
      'Old Price 1',
      'Old Price 2',
    });
    expect(editor.page![ids.first]!.selrect.width, greaterThan(width));
    expect(editor.page![ids.first]!.name, textOf(ids.first));
  });

  test('replaces everything in one step', () {
    final first = addText('Hello Team', 0);
    final second = addText('team, TEAM', 50);
    editor.rename(editor.page![second]!, 'Greeting');
    editor.select(const []);
    search
      ..toggle(replaces: true)
      ..query = 'team'
      ..replacement = 'Moon';
    expect(search.replaceAll(), 2);
    expect(textOf(first), 'Hello Moon');
    expect(textOf(second), 'Moon, Moon');
    // The layer keeps a name of its own.
    expect(editor.page![first]!.name, 'Hello Moon');
    expect(editor.page![second]!.name, 'Greeting');
    expect(search.results, isEmpty);
    expect(search.replaceAll(), 0);
    editor.undo();
    expect([textOf(first), textOf(second)], ['Hello Team', 'team, TEAM']);
  });

  test('replaces in names and leaves none empty', () {
    final id = named('Corner radii').id;
    search
      ..toggle(replaces: true)
      ..scope = SearchScope.names
      ..query = 'corner radii'
      ..replacement = '';
    expect(search.replaceAll(), 0);
    expect(editor.page![id]!.name, 'Corner radii');
    search.replacement = 'Card / Round';
    expect(search.replaceAll(), 1);
    expect(editor.page![id]!.name, 'Card / Round');
  });

  test('changes the main component, the copies follow', () {
    addText('Buy now', 0);
    expect(editor.createComponentFromSelection(), isNull);
    final main = editor.selectedShapes.single;
    final item = editor.library.components.firstWhere(
      (c) => c.id == main.json['componentId'],
    );
    String copy(double y) {
      editor.select(const []);
      expect(
        editor.insertComponent(item, visible: Rect.fromLTWH(3000, y, 800, 600)),
        isNull,
      );
      return editor.selectedShapes.single.id;
    }

    Shape textIn(String id) =>
        editor.page!.subtreeOf(id).firstWhere((s) => s.type == ShapeType.text);
    final plain = copy(1000);
    final own = copy(2000);
    editor.setText(textIn(own).id, 'Buy and save');
    editor.select(const []);
    search
      ..toggle(replaces: true)
      ..query = 'buy'
      ..replacement = 'order';
    expect(search.results, hasLength(3));
    expect(search.replaceAll(), 3);
    expect(textOf(textIn(main.id).id), 'order now');
    expect(textOf(textIn(plain).id), 'order now');
    expect(textOf(textIn(own).id), 'order and save');
    // Only what really deviates is in the file as a change of its own.
    expect(asStringList(textIn(plain).json['touched']), isEmpty);
    expect(asStringList(textIn(own).json['touched']), isNotEmpty);
    expectValidCopies(editor);
  });

  group('kinds of layers', () {
    List<String> hits() => [for (final shape in search.results) shape.name];

    test('without a text, everything of these kinds is listed', () {
      search.toggle(replaces: false);
      expect(search.isActive, isFalse);
      search.addKind(LayerKind.groups);
      expect(search.isActive, isTrue);
      expect(hits(), ['Group 50 %']);
      search.addKind(LayerKind.masks);
      expect(hits(), ['Group 50 %', 'Mask']);
      search
        ..removeKind(LayerKind.groups)
        ..removeKind(LayerKind.masks)
        ..addKind(LayerKind.images);
      expect(hits(), ['Image, cropped']);
      search
        ..removeKind(LayerKind.images)
        ..addKind(LayerKind.boards);
      expect(hits(), ['Nested', 'Rotated board', 'Text', 'Strokes', 'Fills']);
    });

    test('together with a text', () {
      search
        ..toggle(replaces: false)
        ..query = 'title'
        ..addKind(LayerKind.shapes);
      expect(hits(), isEmpty);
      search.addKind(LayerKind.texts);
      expect(hits(), ['Title 2', 'Title']);
      search.close();
      expect(search.kinds, isEmpty);
    });

    test('a component is a board as well', () {
      editor
        ..select([named('Strokes').id])
        ..createComponentFromSelection();
      search
        ..toggle(replaces: false)
        ..addKind(LayerKind.components);
      expect(hits(), ['Strokes']);
      search
        ..removeKind(LayerKind.components)
        ..addKind(LayerKind.boards);
      expect(hits(), contains('Strokes'));
    });

    test('only replaces what is listed, and nothing without a text', () {
      search
        ..toggle(replaces: true)
        ..scope = SearchScope.names
        ..addKind(LayerKind.texts)
        ..replacement = 'X';
      expect(search.results, isNotEmpty);
      expect(search.canReplace, isFalse);
      expect(search.replaceAll(), 0);
      search.query = 'stroke';
      expect(search.replaceAll(), 1);
      expect(named('X text').type, ShapeType.text);
      expect(named('Stroke mixed').type, ShapeType.rect);
    });
  });
}
