import 'dart:convert';
import 'dart:io';
import 'dart:ui';

import 'package:flutter_test/flutter_test.dart';
import 'package:punktir/editor/components.dart';
import 'package:punktir/editor/editor_controller.dart';
import 'package:punktir/editor/structure.dart';
import 'package:punktir/editor/text_edit.dart';
import 'package:punktir/format/json_utils.dart';
import 'package:punktir/format/penpot_package.dart';
import 'package:punktir/model/shape.dart';

const _visible = Rect.fromLTWH(-200, 900, 800, 600);

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  final bytes = File('assets/demo.penpot').readAsBytesSync();

  late EditorController editor;
  setUp(() {
    editor = EditorController()..open(PenpotPackage.decode(bytes));
  });

  Shape named(String name) =>
      editor.page!.objects.values.firstWhere((s) => s.name == name);

  Shape at(String id) => editor.page![id]!;

  /// Part of the copy [copy] that refers to [main].
  Shape partOf(String copy, String main) => editor.page!
      .subtreeOf(copy)
      .firstWhere((s) => s.json['shapeRef'] == main);

  Json entryOf(String componentId) => asJson(
    jsonDecode(
      utf8.decode(
        PenpotPackage.collectEntries(
          editor.document!,
        )['files/${editor.page!.fileId}/components/$componentId.json']!,
      ),
    ),
  )!;

  /// Turns the board [name] into a component and inserts a copy of it.
  (String, String) component(String name) {
    editor.select([named(name).id]);
    expect(editor.createComponentFromSelection(), isNull);
    final main = editor.selection.single;
    final item = editor.library.components.firstWhere(
      (c) => c.json['mainInstanceId'] == main,
    );
    expect(editor.insertComponent(item, visible: _visible), isNull);
    return (main, editor.selection.single);
  }

  Offset inside(Shape shape, Shape root) =>
      shape.selrect.topLeft - root.selrect.topLeft;

  group('Creating', () {
    test('a board becomes the main component itself', () {
      final board = named('Strokes');
      editor
        ..select([board.id])
        ..createComponentFromSelection();
      final main = at(board.id);
      expect(main.isMainComponent, isTrue);
      expect(main.json['componentRoot'], isTrue);
      expect(main.json['componentFile'], editor.page!.fileId);
      final entry = entryOf('${main.json['componentId']}');
      expect(entry['name'], 'Strokes');
      expect(entry['mainInstanceId'], main.id);
      expect(entry['mainInstancePage'], editor.page!.id);
      expect(editor.library.components, hasLength(1));

      editor.undo();
      expect(at(board.id).isComponentRoot, isFalse);
      expect(editor.library.components, isEmpty);
      editor.redo();
      expect(editor.library.components, hasLength(1));
    });

    test('everything else goes into a board first', () {
      final star = named('Star');
      final bounds = star.bounds;
      editor
        ..select([star.id])
        ..createComponentFromSelection();
      final main = at(editor.selection.single);
      expect(main.type, ShapeType.frame);
      expect(main.name, 'Star');
      expect(main.children, [star.id]);
      expect(main.bounds.topLeft, bounds.topLeft);
      expect(at(star.id).json['constraintsH'], 'scale');
      expect(at(star.id).parentId, main.id);
    });

    test('a component does not contain a second main component', () {
      final (main, copy) = component('Strokes');
      editor.select([at(main).children.first]);
      expect(editor.canCreateComponent, isFalse);
      editor.select([at(copy).children.first]);
      expect(editor.canCreateComponent, isFalse);
      editor.select([main]);
      expect(editor.createComponentFromSelection(), isNotNull);
    });
  });

  group('Copies follow', () {
    test('look, size and position', () {
      final (main, copy) = component('Strokes');
      final part = at(main).children.first;
      final before = at(copy).bounds;
      editor.apply('Test', {
        part: at(part)
            .patched(const {'opacity': 0.4})
            .withLocalRect(
              (at(part).selrect.topLeft + const Offset(5, 7)) &
                  const Size(33, 44),
            ),
      });
      final mirrored = partOf(copy, part);
      expect(mirrored.opacity, 0.4);
      expect(mirrored.selrect.size, const Size(33, 44));
      expect(
        (inside(mirrored, at(copy)) - inside(at(part), at(main))).distance,
        closeTo(0, 1e-6),
      );
      expect(at(copy).bounds, before);
      expect(asStringList(mirrored.json['touched']), isEmpty);

      editor.undo();
      expect(partOf(copy, part).opacity, 1);
    });

    test('own changes stay until they are reset', () {
      final (main, copy) = component('Strokes');
      final part = at(main).children.first;
      editor.apply('Copy', {
        partOf(copy, part).id: partOf(
          copy,
          part,
        ).patched(const {'opacity': 0.9}, touch: 'layer-effects-group'),
      });
      editor.apply('Template', {
        part: at(part).patched(const {'opacity': 0.2, 'hidden': true}),
      });
      expect(partOf(copy, part).opacity, 0.9);
      expect(partOf(copy, part).hidden, isTrue);

      editor.select([copy]);
      expect(editor.canResetCopy, isTrue);
      expect(editor.resetSelection(), isNull);
      expect(partOf(copy, part).opacity, 0.2);
      expect(editor.canResetCopy, isFalse);
    });

    test('new, deleted and reordered parts', () {
      final (main, copy) = component('Strokes');
      final [first, second, ...] = at(main).children;
      editor
        ..select([first])
        ..deleteSelection();
      expect(at(copy).children, hasLength(at(main).children.length));
      expect(
        editor.page!.objects.values.any((s) => s.json['shapeRef'] == first),
        isFalse,
      );

      editor
        ..select([second])
        ..duplicateSelection();
      final added = editor.selection.single;
      expect(partOf(copy, added).parentId, copy);

      editor
        ..select([second])
        ..reorderSelection(StackOrder.front);
      expect([
        for (final id in at(copy).children) at(id).json['shapeRef'],
      ], at(main).children);
    });

    test('on other pages too, in one step', () {
      final (main, _) = component('Strokes');
      final item = editor.library.components.single;
      final home = editor.pageIndex;
      editor
        ..addPage()
        ..insertComponent(item, visible: _visible);
      final other = editor.pageIndex;
      final copy = editor.selection.single;
      editor
        ..selectPage(home)
        ..apply('Color', {
          main: at(main).patched(const {'opacity': 0.5}),
        });
      expect(editor.document!.pages[other][copy]!.opacity, 0.5);
      editor.undo();
      expect(editor.pageIndex, home);
      expect(editor.document!.pages[other][copy]!.opacity, 1);
    });

    test('through nested components', () {
      final (inner, _) = component('Corner radii');
      final item = editor.library.components.single;
      editor.insertComponent(item, visible: _visible);
      final nested = editor.selection.single;
      editor.createComponentFromSelection();
      final outer = editor.selection.single;
      expect(outer, isNot(nested));
      expect(at(nested).json.containsKey('componentRoot'), isFalse);
      final outerItem = editor.library.components.firstWhere(
        (c) => c.json['mainInstanceId'] == outer,
      );
      editor.insertComponent(outerItem, visible: _visible);
      final copy = editor.selection.single;
      editor.apply('Color', {
        inner: at(inner).patched(const {'opacity': 0.3}),
      });
      expect(at(nested).opacity, 0.3);
      expect(partOf(copy, nested).opacity, 0.3);
    });

    test('own words keep the new style', () {
      final text = editor.page!.objects.values.firstWhere(
        (s) => s.type == ShapeType.text,
      );
      editor
        ..select([text.id])
        ..createComponentFromSelection();
      final main = editor.selection.single;
      editor.insertComponent(
        editor.library.components.single,
        visible: _visible,
      );
      final copy = editor.selection.single;
      final mirrored = partOf(copy, text.id);
      editor.apply('Words', {
        mirrored.id: withContent(
          mirrored,
          editContent(asJson(mirrored.json['content'])!, 'Own Text'),
        ),
      });
      editor.apply('Style', {
        text.id: withContent(
          at(text.id),
          formatContent(asJson(at(text.id).json['content'])!, const {
            'fontSize': '31',
          }),
        ),
      });
      final after = partOf(copy, text.id);
      expect(plainText(after), 'Own Text');
      expect(jsonEncode(after.json['content']), contains('"fontSize":"31"'));
      expect(at(main).children, [text.id]);
    });
  });

  test('renaming changes layer, library and copies together', () {
    final (main, copy) = component('Strokes');
    editor.apply('Name', {
      main: at(main).patched(const {'name': 'Cards/Small'}),
    });
    expect(at(main).name, 'Cards / Small');
    expect(at(copy).name, 'Cards / Small');
    final entry = entryOf('${at(main).json['componentId']}');
    expect((entry['path'], entry['name']), ('Cards', 'Small'));

    editor.renameComponent(editor.library.components.single, 'Large');
    expect(at(main).name, 'Large');
    expect(editor.library.components.single.name, 'Large');
  });

  test('a deleted main component stays in the entry', () {
    final (main, copy) = component('Strokes');
    final id = '${at(main).json['componentId']}';
    editor.select([main]);
    expect(editor.deleteSelection(), isNull);
    expect(editor.page![main], isNull);
    final entry = entryOf(id);
    expect(entry['deleted'], isTrue);
    expect(asJson(entry['objects'])!.keys, contains(main));
    expect(editor.library.components, isEmpty);
    expect(at(copy).isCopy, isTrue);

    editor.undo();
    expect(editor.page![main], isNotNull);
    expect(editor.library.components, hasLength(1));
  });

  test('detaching turns it into ordinary layers', () {
    final (main, copy) = component('Strokes');
    editor.select([copy]);
    expect(editor.canDetach, isTrue);
    editor.detachSelection();
    for (final shape in editor.page!.subtreeOf(copy)) {
      expect(shape.json.keys.where(componentLinkKeys.contains), isEmpty);
    }
    editor.apply('Color', {
      main: at(main).patched(const {'opacity': 0.5}),
    });
    expect(at(copy).opacity, 1);
  });

  group('Annotations', () {
    test('are on the library entry and apply to copies too', () {
      final (main, copy) = component('Strokes');
      final annotations = editor.annotations;
      final id = '${at(main).json['componentId']}';
      final before = entryOf(id);
      final shapes = editor.page;

      editor.select([copy]);
      expect(annotations.canCreate, isFalse);
      editor.select([main]);
      expect(annotations.canCreate, isTrue);
      annotations.create();
      expect(annotations.isCreating(at(main)), isTrue);
      expect(annotations.isOpen, isTrue);
      expect(entryOf(id), before);

      annotations.write(at(main), 'Only for cards.\nDo not nest.');
      expect(annotations.isCreating(at(main)), isFalse);
      expect(entryOf(id), {
        ...before,
        'annotation': 'Only for cards.\nDo not nest.',
      });
      // Penpot does not count that as a change of the component.
      expect(identical(editor.page, shapes), isTrue);
      expect(annotations.of(at(copy)), startsWith('Only for cards.'));
      expect(annotations.canCreate, isFalse);
      // Parts of a component have none.
      expect(annotations.of(at(at(main).children.first)), isNull);

      annotations.write(at(main), '  ');
      expect(entryOf(id), before);
      editor.undo();
      expect(annotations.of(at(main)), startsWith('Only for cards.'));
      editor.undo();
      expect(annotations.of(at(main)), isNull);
      expect(entryOf(id), before);
      // Nothing can be changed on a copy.
      annotations.write(at(copy), 'x');
      expect(annotations.of(at(copy)), isNull);
    });

    test('move along when a second component is made from the first', () {
      final (main, _) = component('Strokes');
      editor.annotations.write(at(main), 'Hint');
      editor.select([main]);
      editor.variants.create();
      final second = editor.selectedShapes.single;
      expect(second.id, isNot(main));
      expect(editor.annotations.of(second), 'Hint');
      expect(editor.annotations.of(at(main)), 'Hint');
    });
  });
}
