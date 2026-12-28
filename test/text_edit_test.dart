import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:punktir/editor/editor_controller.dart';
import 'package:punktir/editor/shape_factory.dart';
import 'package:punktir/editor/text_edit.dart';
import 'package:punktir/format/json_utils.dart';
import 'package:punktir/format/penpot_package.dart';
import 'package:punktir/model/shape.dart';

Json _content(List<(String, List<(String, String)>)> paragraphs) => {
  'type': 'root',
  'children': [
    {
      'type': 'paragraph-set',
      'children': [
        for (final (align, runs) in paragraphs)
          {
            'type': 'paragraph',
            'textAlign': align,
            'children': [
              for (final (size, text) in runs) {'fontSize': size, 'text': text},
            ],
          },
      ],
    },
  ],
};

/// One line per paragraph: `alignment|size:text|…`.
List<String> _short(Json content) => [
  for (final set in asJsonList(content['children']))
    for (final p in asJsonList(set['children']))
      [
        p['textAlign'],
        for (final run in asJsonList(p['children']))
          '${run['fontSize']}:${run['text']}',
      ].join('|'),
];

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  group('editContent', () {
    final mixed = _content([
      ('left', [('14', 'Hello '), ('30', 'Team')]),
      ('center', [('9', 'second')]),
    ]);

    List<String> edited(String text) => _short(editContent(mixed, text));

    test('typing in the middle leaves the other styles alone', () {
      expect(edited('Hello Teiam\nsecond'), [
        'left|14:Hello |30:Teiam',
        'center|9:second',
      ]);
    });

    test('at a style boundary the style before it applies', () {
      expect(edited('Hello, Team\nsecond').first, 'left|14:Hello, |30:Team');
    });

    test('Enter splits the paragraph with its alignment', () {
      expect(edited('Hello Team\nsec\nond').skip(1), [
        'center|9:sec',
        'center|9:ond',
      ]);
    });

    test('deleting across paragraph boundaries joins them', () {
      expect(edited('Hello ond'), ['left|14:Hello |9:ond']);
      expect(edited('second'), ['center|9:second']);
    });

    test('emptied text keeps its style for the next input', () {
      final empty = editContent(mixed, '');
      expect(plainContent(empty), '');
      expect(_short(editContent(empty, 'new')), ['left|14:new']);
    });

    test('emojis do not get cut apart', () {
      final faces = _content([
        ('left', [('14', 'a😀b')]),
      ]);
      expect(_short(editContent(faces, 'a😁b')), ['left|14:a😁b']);
    });
  });

  group('Editing on the canvas', () {
    late EditorController editor;

    Shape named(String name) =>
        editor.page!.objects.values.firstWhere((s) => s.name == name);

    setUp(() {
      editor = EditorController()
        ..open(
          PenpotPackage.decode(File('assets/demo.penpot').readAsBytesSync()),
        );
    });

    tearDown(() => editor.dispose());

    test(
      'creating and typing are one step, the layer is named like the text',
      () {
        editor
          ..tool = EditorTool.text
          ..beginDrawing(const Offset(2000, 0))
          ..finishDrawing(dragged: false);
        final id = editor.editingTextId!;
        editor
          ..setText(id, 'Ha')
          ..setText(id, 'Hello')
          ..stopTextEditing();
        expect(editor.page![id]!.name, 'Hello');
        expect(editor.selection, {id});
        editor.undo();
        expect(editor.page![id], isNull);
        expect(editor.canUndo, isFalse);
      },
    );

    test('left empty, a new text disappears without a trace', () {
      final before = editor.page;
      editor
        ..tool = EditorTool.text
        ..beginDrawing(const Offset(2000, 0))
        ..finishDrawing(dragged: false)
        ..select(const []);
      expect(editor.editingTextId, isNull);
      expect(identical(editor.page, before), isTrue);
      expect(editor.canUndo, isFalse);
    });

    test('an emptied old text is deleted, undo brings it back', () {
      final title = named('Title');
      editor
        ..startTextEditing(title.id)
        ..setText(title.id, '')
        ..stopTextEditing();
      expect(editor.page![title.id], isNull);
      editor
        ..undo()
        ..undo();
      expect(identical(editor.page![title.id], title), isTrue);
    });

    test('a layer name of its own stays', () {
      final title = named('Title');
      editor
        ..startTextEditing(title.id)
        ..setText(title.id, 'New');
      expect(editor.page![title.id]!.name, 'Title');
    });

    test('locked texts cannot be edited', () {
      editor.setBlocked(named('Title'), true);
      editor.startTextEditing(named('Title').id);
      expect(editor.editingTextId, isNull);
    });
  });
}
