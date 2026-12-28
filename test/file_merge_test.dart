import 'dart:io';

import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:punktir/editor/editor_controller.dart';
import 'package:punktir/editor/library_editor.dart';
import 'package:punktir/format/json_utils.dart';
import 'package:punktir/format/penpot_package.dart';
import 'package:punktir/model/document.dart';
import 'package:punktir/model/shape.dart';
import 'package:punktir/model/tokens.dart';
import 'package:punktir/online/file_changes.dart';
import 'package:punktir/online/file_merge.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  final bytes = File('assets/demo.penpot').readAsBytesSync();

  late PenpotDocument base;
  late EditorController mine;
  late EditorController other;
  setUp(() {
    base = PenpotPackage.decode(bytes);
    mine = EditorController()..open(base);
    other = EditorController()..open(PenpotPackage.decode(bytes));
  });
  tearDown(() {
    mine.dispose();
    other.dispose();
  });

  String idOf(EditorController editor, String name) =>
      editor.page!.objects.values.firstWhere((s) => s.name == name).id;

  Shape named(EditorController editor, String name) =>
      editor.page![idOf(editor, name)]!;

  void rename(EditorController editor, String from, String to) => editor
    ..select([idOf(editor, from)])
    ..rename(editor.selectedShapes.single, to);

  /// Every shape is exactly once with its parent and knows its board.
  void expectSound(PenpotDocument document) {
    for (final page in document.pages) {
      final seen = <String>{};
      for (final shape in page.objects.values) {
        for (final id in shape.children) {
          expect(seen.add(id), isTrue, reason: 'twice: $id');
          final child = page[id];
          expect(child, isNotNull, reason: 'missing in ${shape.name}');
          expect(child!.parentId, shape.id, reason: child.name);
          expect(
            child.json['frameId'],
            shape.isRoot
                ? kRootId
                : shape.type == ShapeType.frame
                ? shape.id
                : shape.json['frameId'],
            reason: child.name,
          );
        }
      }
      expect(seen, {
        for (final id in page.objects.keys)
          if (id != kRootId) id,
      });
    }
  }

  /// The other one has saved, their state arrives here.
  FileMerge arrive() {
    final theirs = PenpotDocument(
      name: other.document!.name,
      pages: other.document!.pages,
      entries: PenpotPackage.collectEntries(other.document!),
      mediaToObject: other.document!.mediaToObject,
    );
    final merge = FileMerge(
      base: base,
      theirs: theirs,
      fileId: base.mainFileId,
    );
    mine.takeOver(merge.merge(mine.document!), merge.carry);
    expectSound(mine.document!);
    return merge;
  }

  bool isSame(PenpotDocument a, PenpotDocument b) =>
      FileChanges.between(a, b, base.mainFileId).isEmpty;

  test('without own changes the state of the others applies', () {
    rename(other, 'Star', 'Comet');
    other
      ..setPageBackground('#112233')
      ..renameDocument('Renamed');
    final merge = arrive();
    expect(isSame(merge.theirs, mine.document!), isTrue);
    expect(mine.document!.name, 'Renamed');
    expect(named(mine, 'Comet').id, idOf(other, 'Comet'));
    expect(mine.isDirty, isFalse);
  });

  test('both sides come together, undo only takes back own changes', () {
    rename(mine, 'Title', 'Heading');
    mine
      ..select([idOf(mine, 'Star')])
      ..moveSelectionBy(const Offset(20, 0));
    final x = named(mine, 'Star').selrect.left;
    rename(other, 'Star', 'Comet');
    other
      ..select([idOf(other, 'Mask')])
      ..deleteSelection();
    final merge = arrive();
    expect(merge.overruled, isEmpty);
    expect(named(mine, 'Comet').selrect.left, x);
    expect(named(mine, 'Heading').id, isNotEmpty);
    expect(
      mine.page!.objects.values.where((s) => s.name == 'Mask'),
      isEmpty,
    );
    expect(mine.isDirty, isTrue);
    expect(isSame(merge.theirs, mine.document!), isFalse);

    mine.undo();
    expect(named(mine, 'Comet').selrect.left, x - 20);
    expect(named(mine, 'Heading').id, isNotEmpty);
    mine.undo();
    expect(isSame(merge.theirs, mine.document!), isTrue);
    expect(mine.canUndo, isFalse);
    mine
      ..redo()
      ..redo();
    expect(named(mine, 'Comet').selrect.left, x);
    expectSound(mine.document!);
  });

  test('for the same value the own version applies', () {
    rename(mine, 'Star', 'My star');
    rename(other, 'Star', 'Their star');
    final merge = arrive();
    expect(merge.overruled, {'My star'});
    expect(named(mine, 'My star').id, isNotEmpty);
    mine.undo();
    expect(named(mine, 'Their star').id, isNotEmpty);
  });

  test('what was deleted stays deleted, what was put inside moves up', () {
    final group = idOf(mine, 'Group 50 %');
    final star = idOf(mine, 'Star');
    final parent = mine.page![group]!.parentId;
    mine
      ..select([star])
      ..relocateSelection(group, 0);
    other
      ..select([group])
      ..deleteSelection();
    rename(mine, 'Title', 'Heading');
    other
      ..select([idOf(other, 'Title')])
      ..deleteSelection();
    arrive();
    expect(mine.page![group], isNull);
    expect(mine.page![star]!.parentId, parent);
    expect(
      mine.page!.objects.values.where((s) => s.name == 'Heading'),
      isEmpty,
    );
  });

  test('what others put into something deleted stays in its place', () {
    final group = idOf(mine, 'Group 50 %');
    final star = idOf(mine, 'Star');
    final parent = mine.page![star]!.parentId;
    mine
      ..select([group])
      ..deleteSelection();
    other
      ..select([star])
      ..relocateSelection(group, 0);
    arrive();
    expect(mine.page![group], isNull);
    expect(mine.page![star]!.parentId, parent);
    mine.undo();
    expect(mine.page![star]!.parentId, group);
    expectSound(mine.document!);
  });

  test('moving into each other makes no circle', () {
    final a = idOf(mine, 'Strokes');
    final b = idOf(mine, 'Text');
    mine
      ..select([a])
      ..relocateSelection(b, 0);
    other
      ..select([b])
      ..relocateSelection(a, 0);
    expect(mine.page![a]!.parentId, b);
    expect(other.page![b]!.parentId, a);
    arrive();
    expect(mine.page![b]!.parentId, a);
  });

  test('new elements of both sides, in the same board too', () {
    final board = idOf(mine, 'Strokes');
    for (final (editor, name) in [(mine, 'Own'), (other, 'Theirs')]) {
      editor
        ..select([idOf(editor, 'Star')])
        ..duplicateSelection()
        ..rename(editor.selectedShapes.single, name)
        ..relocateSelection(board, 0);
    }
    arrive();
    final children = mine.page![board]!.children;
    expect(children, contains(idOf(mine, 'Own')));
    expect(children, contains(idOf(mine, 'Theirs')));
  });

  test('pages: create, delete, order', () {
    mine
      ..addPage()
      ..renamePage(mine.pageIndex, 'Mine');
    other
      ..addPage()
      ..renamePage(other.pageIndex, 'Their page')
      ..movePage(other.pageIndex, 0);
    arrive();
    final names = [for (final page in mine.document!.pages) page.name];
    expect(names, containsAll(['Mine', 'Their page']));
    expect(names.indexOf('Their page'), lessThan(names.indexOf('Mine')));
    expect(mine.page!.name, 'Mine');
    expect(
      [for (final page in mine.document!.pages) page.meta['index']],
      [for (var i = 0; i < names.length; i++) i],
    );
    while (mine.canUndo) {
      mine.undo();
    }
    expect(isSame(other.document!, mine.document!), isTrue);
  });

  test('colors and design tokens', () {
    void token(EditorController editor, String name, String value) => expect(
      editor.tokens.save(
        'Base',
        name: name,
        type: TokenType.color,
        value: value,
      ),
      isNull,
    );
    mine.assets.addColor({'color': '#FF0000', 'opacity': 1}, name: 'Red');
    other.assets.addColor({'color': '#0000FF', 'opacity': 1}, name: 'Blue');
    token(mine, 'brand.red', '#ff0000');
    token(other, 'brand.blue', '#0000ff');
    token(mine, 'brand.both', '#111111');
    token(other, 'brand.both', '#222222');
    arrive();
    expect(
      [for (final item in mine.assets.of(AssetKind.colors)) item.name],
      unorderedEquals(['Red', 'Blue']),
    );
    final tokens = mine.tokens.library['Base']!.tokens;
    expect(tokens['brand.red']!.value, '#ff0000');
    expect(tokens['brand.blue']!.value, '#0000ff');
    expect(tokens['brand.both']!.value, '#111111');
    while (mine.canUndo) {
      mine.undo();
    }
    final left = mine.tokens.library['Base']!.tokens;
    expect(left.keys, contains('brand.blue'));
    expect(left.keys, isNot(contains('brand.red')));
    expect(left['brand.both']!.value, '#222222');
  });
}
