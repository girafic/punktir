import 'dart:convert';
import 'dart:io';
import 'dart:ui';

import 'package:flutter_test/flutter_test.dart';
import 'package:punktir/editor/editor_controller.dart';
import 'package:punktir/editor/variants.dart';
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

  Json entryOf(String mainId) => asJson(
    jsonDecode(
      utf8.decode(
        editor.document!.entries['files/${editor.page!.fileId}/components/'
            '${at(mainId).json['componentId']}.json']!,
      ),
    ),
  )!;

  VariantSet setOf(String id) =>
      VariantSet.around(editor.document!, editor.page!, at(id))!;

  List<String> values(String mainId) => [
    for (final p in setOf(mainId)[mainId]!.properties) p.value,
  ];

  String component(String shape, {String? name}) {
    final id = named(shape).id;
    editor.select([id]);
    expect(editor.createComponentFromSelection(), isNull);
    final main = editor.selection.single;
    if (name != null) editor.rename(at(main), name);
    return main;
  }

  /// Checks what Penpot's `check-variant` and `check-variant-container` check.
  void expectValid() {
    for (final page in editor.document!.pages) {
      for (final shape in page.objects.values) {
        if (shape.isVariantContainer) {
          final set = VariantSet.of(editor.document!, page, shape.id)!;
          expect(set.variants, hasLength(shape.children.length));
          for (final v in set.variants) {
            expect([for (final p in v.properties) p.name], set.names);
          }
        }
        if (shape.json['variantId'] == null) continue;
        final parent = page[shape.parentId]!;
        expect(shape.isMainComponent, isTrue);
        expect(parent.isVariantContainer, isTrue);
        expect(shape.json['variantId'], parent.id);
        expect(shape.name, parent.name);
        final entry = componentEntry(editor.document!, page.fileId, shape)!;
        expect(entry['variantId'], parent.id);
        expect(
          [if (entry['path'] != '') entry['path'], entry['name']].join(' / '),
          parent.name,
        );
        expect(
          shape.json['variantName'],
          variantLabel([
            for (final p in asJsonList(entry['variantProperties']))
              (name: p['name'] as String, value: p['value'] as String),
          ]),
        );
      }
    }
  }

  /// Component with two variants, `Value 1` and `Value 2`.
  (String, String) variants(String shape, {String? name}) {
    final first = component(shape, name: name);
    editor.select([first]);
    editor.variants.create();
    return (first, editor.selection.single);
  }

  Shape insert(String mainId) {
    final item = editor.library.components.firstWhere(
      (c) => c.json['mainInstanceId'] == mainId,
    );
    expect(editor.insertComponent(item, visible: _visible), isNull);
    return at(editor.selection.single);
  }

  group('Creating', () {
    test('a component becomes a set with two variants', () {
      final before = named('Strokes').selrect;
      final (first, second) = variants('Strokes');
      expectValid();
      final set = setOf(first);
      expect(set.container.name, 'Strokes');
      expect(set.names, ['Property 1']);
      expect(values(first), ['Value 1']);
      expect(values(second), ['Value 2']);
      expect(at(first).selrect, before);
      expect(
        set.container.selrect.topLeft,
        before.topLeft - const Offset(30, 30),
      );
      expect(
        set.container.selrect.size,
        Size(before.width * 2 + 80, before.height + 60),
      );
      expect(at(second).selrect.left, before.right + 20);
      expect(
        at(first).json['componentId'],
        isNot(at(second).json['componentId']),
      );
      expect(entryOf(second)['mainInstanceId'], second);
      expect(
        asStringList(
          asJson(
            jsonDecode(
              utf8.decode(
                editor.document!.entries['files/${editor.page!.fileId}.json']!,
              ),
            ),
          )!['features'],
        ),
        contains('variants/v1'),
      );
      editor
        ..undo()
        ..undo();
      expect(named('Strokes').isComponentRoot, isFalse);
    });

    test('folders in the name become values', () {
      final (first, second) = variants('Strokes', name: 'Button / Red / Large');
      expect(at(first).name, 'Button');
      expect(setOf(first).names, ['Property 1', 'Property 2']);
      expect(values(first), ['Red', 'Large']);
      expect(values(second), ['Red', 'Value 2']);
      expect(at(first).json['variantName'], 'Red, Large');
      expectValid();
    });

    test('combine several components', () {
      final a = component('Strokes', name: 'Button / Red');
      final b = component('Fills', name: 'Button / Blue / Small');
      final before = at(a).selrect.expandToInclude(at(b).selrect);
      editor.select([a, b]);
      expect(editor.variants.canCombine, isTrue);
      editor.variants.combine();
      expectValid();
      final set = setOf(a);
      expect(editor.selection.single, set.container.id);
      expect(set.container.name, 'Button');
      expect(set.container.selrect, before.inflate(30));
      expect(values(a), ['Red', '']);
      expect(values(b), ['Blue', 'Small']);
    });

    test('without a common name and with equal names', () {
      final a = component('Strokes', name: 'A');
      final b = component('Fills', name: 'B');
      editor.select([a, b]);
      editor.variants.combine();
      expect(setOf(a).container.name, 'Component');
      expect({values(a).single, values(b).single}, {'A', 'B'});
      expectValid();
    });

    test('one more variant, by duplicating too', () {
      final (first, second) = variants('Strokes');
      editor.select([first]);
      editor.duplicateSelection();
      final third = editor.selection.single;
      expect(values(third), ['Value 3']);
      expect(setOf(first).variants.map((v) => v.main.id), [
        first,
        second,
        third,
      ]);
      expectValid();
    });
  });

  group('Properties', () {
    test('add, rename, sort, remove', () {
      final (first, second) = variants('Strokes');
      final edit = editor.variants;
      editor.select([setOf(first).container.id]);
      edit
        ..addProperty()
        ..renameProperty(0, 'Size, =x')
        ..renameProperty(1, 'Size x');
      expect(setOf(first).names, ['Size x', 'Size x (1)']);
      edit.moveProperty(1, 0);
      expect(setOf(first).names, ['Size x (1)', 'Size x']);
      editor.select([second]);
      edit.setValue(0, 'Value 1');
      expect(values(second), ['Value 1', 'Value 2']);
      expectValid();
      edit.removeProperty(1);
      expect(values(first), ['Value 1']);
      expect(values(second), ['Value 1 (1)']);
      edit.removeProperty(0);
      expect(setOf(first).names, hasLength(1));
      expectValid();
    });

    test('renaming in the layers sets values, on the set the name', () {
      final (first, _) = variants('Strokes');
      final formula = editor.variants.formulaOf(at(first));
      expect(formula, 'Property 1=${values(first).single}');
      editor.rename(at(first), 'Property 1=Small');
      expect(values(first), ['Small']);
      expect(at(first).name, 'Strokes');
      // The whole set gets a new property, an empty one is dropped.
      editor.rename(at(first), 'Property 1=Small, Color = Red');
      expect(setOf(first).names, ['Property 1', 'Color']);
      expect(values(first), ['Small', 'Red']);
      editor.rename(at(first), 'Property 1=Huge');
      expect(setOf(first).names, ['Property 1']);
      expect(values(first), ['Huge']);
      // What is no formula stays as an error.
      editor.rename(at(first), 'Small');
      expect(setOf(first).malformed.single.main.id, first);
      expect(editor.variants.formulaOf(at(first)), 'Small');
      expect(values(first), ['']);
      editor.rename(at(first), 'Property 1=Huge');
      expect(setOf(first).malformed, isEmpty);
      editor.rename(setOf(first).container, 'Parts/Button');
      expect(at(first).name, 'Parts / Button');
      expect(entryOf(first)['path'], 'Parts');
      expectValid();
    });

    test('invalid names from Penpot are noticed until a value is set', () {
      final (first, second) = variants('Strokes');
      editor.changeDocument('Test', (document, page) {
        final next = page.withShapes({
          second: page[second]!.patched(const {'variantError': 'a=b=c'}),
        });
        return document.withPage(next);
      });
      expect(setOf(first).malformed.single.main.id, second);
      editor.select([second]);
      editor.variants.setValue(0, 'New');
      expect(setOf(first).malformed, isEmpty);
    });

    test('equal variants are noticed', () {
      final (first, second) = variants('Strokes');
      expect(setOf(first).duplicates, isEmpty);
      editor.select([second]);
      editor.variants.setValue(0, 'Value 1');
      expect(
        [for (final variant in setOf(first).duplicates) variant.main.id],
        unorderedEquals([first, second]),
      );
    });
  });

  group('Restructuring', () {
    test('whoever leaves the set becomes a component of its own', () {
      final (first, second) = variants('Strokes', name: 'Button / Red');
      editor
        ..select([second])
        ..relocateSelection(kRootId, 0);
      expect(at(second).name, 'Button / Value 2');
      expect(at(second).json['variantId'], isNull);
      expect(entryOf(second)['variantProperties'], isNull);
      expect(entryOf(second)['path'], 'Button');
      expect(setOf(first).variants, hasLength(1));
      expectValid();

      // And back again.
      editor.relocateSelection(at(first).parentId, 0);
      expect(values(second), ['Value 2']);
      expect(at(second).name, 'Button');
      expectValid();

      // An empty set disappears.
      final set = at(first).parentId;
      editor
        ..select([first, second])
        ..relocateSelection(kRootId, 0);
      expect(editor.page![set], isNull);
      expectValid();
    });

    test('a foreign component brings new properties along', () {
      final (first, _) = variants('Strokes');
      final other = component('Fills', name: 'New / Two');
      editor
        ..select([other])
        ..relocateSelection(at(first).parentId, 0);
      expect(setOf(first).names, ['Property 1', 'Property 2']);
      expect(values(other), ['New', 'Two']);
      expect(values(first), ['Value 1', '']);
      expectValid();
    });

    test('other shapes do not fit in', () {
      final (first, _) = variants('Strokes');
      editor.select([named('Text').id]);
      expect(editor.canRelocateTo(at(first).parentId), isFalse);
      final kids = at(first).children.length;
      editor.select([first, at(first).parentId]);
      expect(at(first).children, hasLength(kids));
    });

    test('deleting, one by one and completely', () {
      final (first, second) = variants('Strokes');
      final set = at(first).parentId;
      editor.select([second]);
      expect(editor.deleteSelection(), isNull);
      expect(setOf(first).variants, hasLength(1));
      expect(editor.library.components, hasLength(1));
      editor.select([first]);
      expect(editor.deleteSelection(), isNull);
      expect(editor.page![set], isNull);
      expect(editor.library.components, isEmpty);
    });

    test('a copied set brings components of its own along', () {
      final (first, _) = variants('Strokes', name: 'Button / Red');
      editor
        ..select([at(first).parentId])
        ..duplicateSelection();
      final copy = editor.selection.single;
      final set = setOf(copy);
      expect(set.variants, hasLength(2));
      expect(set.variants.first.main.isMainComponent, isTrue);
      expect([for (final p in set.variants.first.properties) p.value], ['Red']);
      expect(editor.library.components, hasLength(4));
      expectValid();
    });

    test('ungrouping leaves single components behind', () {
      final (first, second) = variants('Strokes', name: 'Button / Red');
      editor
        ..select([at(first).parentId])
        ..ungroupSelection();
      expect(at(first).name, 'Button / Red');
      expect(at(second).name, 'Button / Value 2');
      expect(at(first).selrect.size, at(second).selrect.size);
      expectValid();
    });
  });

  group('Switching copies', () {
    Shape part(String root, String name) =>
        editor.page!.subtreeOf(root).firstWhere((s) => s.name == name);

    Json red() => {'fillColor': '#ff0000', 'fillOpacity': 1};

    test('place and ID stay, the content changes', () {
      final (first, second) = variants('Strokes');
      // The second variant is smaller and has a small red box.
      final box = part(second, 'Stroke inner');
      editor
        ..select([second])
        ..resizeEach('Size', (_) => const Size(300, 200))
        ..apply('Color', {
          box.id: at(box.id).patched({
            'fills': [red()],
          }),
        });
      final copy = insert(first);
      final place = at(copy.id).selrect.topLeft;
      expect(editor.variants.switchTo(0, 'Value 2'), isNull);
      final now = at(copy.id);
      expect(now.selrect.topLeft, place);
      expect(now.selrect.size, const Size(300, 200));
      expect(now.json['componentId'], at(second).json['componentId']);
      expect(now.json['shapeRef'], second);
      expect(now.json['componentRoot'], isTrue);
      expect(now.json['variantId'], isNull);
      expect(part(copy.id, 'Stroke inner').rawFills.single, red());
      expect(
        editor.page!.root.children.where((id) => id == copy.id),
        hasLength(1),
      );
      // Nothing is left of the old copy.
      final reachable = {for (final s in editor.page!.subtreeOf(kRootId)) s.id};
      expect(editor.page!.objects.keys.toSet(), reachable);

      editor.variants.switchTo(0, 'Value 1');
      expect(at(copy.id).selrect.size, at(first).selrect.size);
      expect(at(copy.id).selrect.topLeft, place);
    });

    test('own changes stay where the variants are equal', () {
      final (first, second) = variants('Strokes');
      editor.apply('Color', {
        for (final name in ['Stroke outer'])
          part(second, name).id: part(second, name).patched({
            'fills': [red()],
          }),
      });
      final copy = insert(first);
      const green = {'fillColor': '#00ff00', 'fillOpacity': 1};
      editor.apply('Own color', {
        for (final name in ['Stroke inner', 'Stroke outer'])
          part(copy.id, name).id: part(copy.id, name).patched({
            'fills': [green],
          }, touch: 'fill-group'),
      });
      editor.select([part(copy.id, 'Title 2').id]);
      editor.setText(part(copy.id, 'Title 2').id, 'Own Text');
      editor.select([copy.id]);
      editor.variants.switchTo(0, 'Value 2');
      // Equal in both variants: the own color still applies.
      expect(part(copy.id, 'Stroke inner').rawFills.single, green);
      expect(
        asStringList(part(copy.id, 'Stroke inner').json['touched']),
        contains('fill-group'),
      );
      // Here the variant brings a different one.
      expect(part(copy.id, 'Stroke outer').rawFills.single, red());
      expect(
        jsonEncode(part(copy.id, 'Title 2').json['content']),
        contains('Own Text'),
      );
    });

    test('a copy does not end up in another variant of its set', () {
      final (first, second) = variants('Strokes');
      final set = setOf(first).container;
      for (final id in [second, set.id]) {
        editor.select([id]);
        final copy = insert(first);
        expect(copy.parentId, set.parentId);
        expect(copy.selrect.topLeft, set.bounds.topRight + const Offset(50, 0));
      }
    });

    test('the most similar variant wins', () {
      final (first, second) = variants('Strokes', name: 'K / Red / Large');
      editor
        ..select([second])
        ..rename(at(second), 'Property 1=Blue, Property 2=Small')
        ..select([first])
        ..duplicateSelection();
      final third = editor.selection.single;
      editor.rename(at(third), 'Property 1=Blue, Property 2=Large');
      final copy = insert(first);
      editor.variants.switchTo(0, 'Blue');
      expect(at(copy.id).json['shapeRef'], third);
      editor.variants.switchTo(1, 'Small');
      expect(at(copy.id).json['shapeRef'], second);
      // There is no red and small, red counts.
      editor.variants.switchTo(0, 'Red');
      expect(at(copy.id).json['shapeRef'], first);
    });

    test('in another component the copy remembers its place', () {
      final (first, second) = variants('Rotated board', name: 'Inside');
      final outer = component('Fills');
      final inner = insert(first);
      editor
        ..select([inner.id])
        ..relocateSelection(outer, 0);
      final copy = insert(outer);
      final nested = editor.page!
          .subtreeOf(copy.id)
          .firstWhere((s) => s.json['shapeRef'] == inner.id);
      editor.select([nested.id]);
      editor.variants.switchTo(0, 'Value 2');
      final now = at(nested.id);
      expect(now.json['shapeRef'], second);
      expect(now.json['componentRoot'], isNot(true));
      expect(
        asStringList(now.json['touched']),
        contains('swap-slot-${inner.id}'),
      );
      // If the outer component changes, the swap stays.
      editor
        ..select([outer])
        ..updateSelected('Opacity', (s) => s.patched({'opacity': 0.5}));
      expect(at(nested.id).json['shapeRef'], second);
      expect(at(copy.id).json['opacity'], 0.5);

      // In the main component itself, the copies follow.
      final fresh = insert(outer);
      editor.select([inner.id]);
      editor.variants.switchTo(0, 'Value 2');
      final follower = editor.page!
          .subtreeOf(fresh.id)
          .firstWhere((s) => s.json['shapeRef'] == inner.id);
      expect(follower.json['componentId'], at(second).json['componentId']);
      expect(follower.children, hasLength(at(second).children.length));
    });
  });
}
