import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:punktir/editor/editor_controller.dart';
import 'package:punktir/format/penpot_package.dart';
import 'package:punktir/l10n/l10n.dart';
import 'package:punktir/model/shape.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  final bytes = File('assets/demo.penpot').readAsBytesSync();

  late EditorController editor;
  setUp(() => editor = EditorController()..open(PenpotPackage.decode(bytes)));
  tearDown(() => editor.dispose());

  Shape named(String name) =>
      editor.page!.objects.values.firstWhere((s) => s.name == name);

  void hide(String name) => editor.setAllHidden([named(name)], true);

  List<String> labels() => [for (final step in editor.history) step.label];
  List<String> last() => editor.history.last.subject.names;

  test('jumps back and forth without losing steps', () {
    expect(editor.history, isEmpty);
    final start = editor.page;
    editor
      ..select([named('Corner radii').id])
      ..moveSelectionBy(const Offset(5, 0));
    final moved = editor.page;
    hide('Star');
    editor.addPage();
    expect(labels(), ['Move', 'Hide', 'Create page']);
    expect(editor.historyDepth, 3);

    var calls = 0;
    void count() => calls++;
    editor.addListener(count);
    editor.travelTo(1);
    expect(calls, 1);
    editor.removeListener(count);
    expect(editor.historyDepth, 1);
    expect(identical(editor.page, moved), isTrue);
    // The undone steps are still in the list.
    expect(labels(), ['Move', 'Hide', 'Create page']);

    editor.travelTo(0);
    expect(identical(editor.page, start), isTrue);
    expect(editor.isDirty, isFalse);
    editor.travelTo(99);
    expect(editor.historyDepth, 3);
    expect(editor.document!.pages.length, greaterThan(1));

    editor.travelTo(2);
    hide('Corner radii');
    expect(labels(), ['Move', 'Hide', 'Hide']);
  });

  test('names what it was about', () {
    final board = named('Strokes');
    editor
      ..select([board.id])
      ..moveSelectionBy(const Offset(5, 0));
    // What is in the board has only moved along.
    expect(last(), ['Strokes']);

    final inside = editor.page![board.children.first]!;
    editor.setAllHidden([inside], true);
    expect(last(), [inside.name]);

    editor
      ..select([board.id])
      ..duplicateSelection();
    expect(last(), hasLength(1));
    editor.deleteSelection();
    expect(last(), hasLength(1));

    editor
      ..select([board.id])
      ..createComponentFromSelection();
    expect(last(), ['Strokes']);

    editor.setPageBackground('#112233');
    expect(last(), [editor.page!.name]);
    editor.addPage();
    expect(last(), [editor.page!.name]);
  });

  test('keeps counting as long as the same step continues', () {
    editor.select([named('Corner radii').id]);
    editor.nudgeSelection(const Offset(1, 0));
    final step = editor.history.single;
    expect(step.subject.names, ['Corner radii']);
    editor.nudgeSelection(const Offset(1, 0));
    expect(identical(editor.history.single, step), isTrue);
    expect(step.subject.names, ['Corner radii']);
  });

  test('says how long ago something was', () {
    final now = DateTime(2026, 12, 23, 12);
    String ago(Duration past) => L10n.ago(now.subtract(past), now: now);
    expect(ago(const Duration(seconds: 59)), 'just now');
    expect(ago(const Duration(seconds: 61)), '1 minute ago');
    expect(ago(const Duration(minutes: 59)), '59 minutes ago');
    expect(ago(const Duration(minutes: 100)), '1 hour ago');
    expect(ago(const Duration(hours: 30)), '1 day ago');
    expect(ago(const Duration(days: 3)), '3 days ago');
  });
}
