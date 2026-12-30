import 'dart:io';

import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:punktir/editor/editor_controller.dart';
import 'package:punktir/editor/shape_colors.dart';
import 'package:punktir/editor/text_edit.dart';
import 'package:punktir/format/penpot_package.dart';
import 'package:punktir/model/shape.dart';
import 'package:punktir/ui/selection_survey.dart';

/// What the sidebar finds in the selection, in one go and in slices.
void main() {
  late EditorController editor;
  late SelectionSurvey survey;
  final atOnce = SelectionSurvey.atOnce;

  setUp(() {
    editor = EditorController()
      ..open(
        PenpotPackage.decode(File('assets/demo.penpot').readAsBytesSync()),
      );
    survey = SelectionSurvey(editor);
  });
  tearDown(() {
    survey.dispose();
    editor.dispose();
    SelectionSurvey.atOnce = atOnce;
  });

  List<Object?> told(Iterable<UsedColor> colors) => [
    for (final color in colors)
      [
        color.paint.toString(),
        color.token,
        for (final MapEntry(:key, :value) in color.places.entries)
          '$key ${value.toList()}',
      ],
  ];

  Shape named(String name) =>
      editor.page!.objects.values.firstWhere((shape) => shape.name == name);

  void expectAll() {
    expect(survey.texts!.values, commonTextAttrs(editor.selectedContents));
    expect(told(survey.colors), told(editor.selectionColors));
  }

  test('finds the same as a look at every shape', () {
    editor.selectAll();
    survey.look();
    expect(survey.isLarge, isFalse);
    expect(editor.selectedTexts, isNotEmpty);
    expectAll();
    final growTypes = {
      for (final text in editor.selectedTexts) text.json['growType'] ?? 'fixed',
    };
    expect(
      survey.texts!.growType,
      growTypes.length == 1 ? growTypes.single : null,
    );
  });

  test('leaves out the texts of a single board', () {
    editor.select([named('Text').id]);
    survey.look();
    expect(editor.selectedTexts, isEmpty);
    expect(survey.texts, isNull);
    expect(told(survey.colors), told(editor.selectionColors));
    editor.select(const []);
    survey.look();
    expect(survey.colors, isEmpty);
  });

  testWidgets('takes its time with a large selection', (tester) async {
    SelectionSurvey.atOnce = 3;
    var news = 0;
    survey.addListener(() => news++);
    editor.selectAll();
    survey.look();
    expect(survey.isLarge, isTrue);
    expect(survey.texts, isNull);
    expect(survey.colors, isEmpty);

    // It starts when the selection has come to rest.
    await tester.pump(const Duration(milliseconds: 100));
    editor.select(editor.selection.skip(1).toList());
    survey.look();
    await tester.pump(const Duration(milliseconds: 100));
    expect(news, 0);
    await tester.pump(const Duration(milliseconds: 100));
    for (var i = 0; i < 200 && news == 0; i++) {
      await tester.pump(const Duration(milliseconds: 1));
    }
    expect(news, 1);
    expectAll();

    // Nothing is looked at again because it has moved.
    final (texts, colors) = (survey.texts, survey.colors);
    editor
      ..beginInteraction()
      ..dragSelectionBy(const Offset(12, 0));
    survey.look();
    editor.commitInteraction('Move');
    survey.look();
    await tester.pump(const Duration(seconds: 1));
    expect(news, 1);
    expect(survey.texts, same(texts));
    expect(survey.colors, same(colors));

    // After another change, the old answer stays until the new one is there.
    editor.formatText('Size', {'fontSize': '31'});
    survey.look();
    expect(survey.texts, same(texts));
    await tester.pump(const Duration(milliseconds: 200));
    for (var i = 0; i < 200 && news == 1; i++) {
      await tester.pump(const Duration(milliseconds: 1));
    }
    expect(survey.texts!.values['fontSize'], 31);
    expectAll();
  });
}
