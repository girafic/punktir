import 'dart:convert';
import 'dart:io';
import 'dart:ui';

import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:punktir/editor/editor_controller.dart';
import 'package:punktir/editor/shape_factory.dart';
import 'package:punktir/format/penpot_package.dart';
import 'package:punktir/l10n/l10n.dart';
import 'package:punktir/main.dart';
import 'package:punktir/model/tokens.dart';
import 'package:punktir/platform/settings.dart';
import 'package:punktir/ui/dialogs.dart';
import 'package:punktir/ui/shortcuts_dialog.dart';
import 'package:punktir/ui/viewport.dart';

import 'fonts.dart';

Map<String, Object?> _file(AppLanguage language) =>
    jsonDecode(File('assets/l10n/${language.code}.json').readAsStringSync())
        as Map<String, Object?>;

Map<String, String> _texts(AppLanguage language) =>
    (_file(language)['texts']! as Map).cast();

final _slots = RegExp(r'\{\d\}');

final _others = AppLanguage.all.where((l) => l != AppLanguage.english);

void main() {
  // All other tests read English texts.
  tearDown(() => L10n.use(AppLanguage.english));

  test('every language has its file, and the slots in it fit', () {
    final german = _texts(AppLanguage.german);
    for (final language in _others) {
      final texts = _texts(language);
      expect(texts, isNotEmpty, reason: language.code);
      for (final MapEntry(key: source, value: text) in texts.entries) {
        final reason = '${language.code}: $source → $text';
        expect(german, contains(source), reason: reason);
        expect(text.trim(), isNotEmpty, reason: reason);
        expect(text, isNot(contains('%s')), reason: reason);
        final own = {for (final m in _slots.allMatches(source)) m[0]};
        final others = {for (final m in _slots.allMatches(text)) m[0]};
        expect(own, containsAll(others), reason: reason);
      }
    }
  });

  test('every text in the code is in the table', () {
    final code = Directory('lib');
    if (!code.existsSync()) return markTestSkipped('The code is not here.');
    // The only language that is complete.
    final german = _texts(AppLanguage.german);
    const literal = r'''(?:'(?:[^'\\]|\\.)*'|"(?:[^"\\]|\\.)*")''';
    final call = RegExp(
      r"\btr(?:In\(\s*'(\w+)',\s*|\(\s*)"
      '((?:$literal'
      r'\s*)+)',
    );
    final part = RegExp(literal);
    var count = 0;
    for (final file in code.listSync(recursive: true).whereType<File>()) {
      if (!file.path.endsWith('.dart')) continue;
      for (final match in call.allMatches(file.readAsStringSync())) {
        final text = part
            .allMatches(match[2]!)
            .map((m) => m[0]!.substring(1, m[0]!.length - 1))
            .join()
            .replaceAll(r'\n', '\n')
            .replaceAllMapped(RegExp(r'\\(.)'), (m) => m[1]!);
        final key = match[1] == null ? text : '$text#${match[1]}';
        expect(german, contains(key), reason: file.path);
        count++;
      }
    }
    expect(count, greaterThan(1500));
    for (final label in [
      for (final tool in EditorTool.values) tool.label,
      for (final type in TokenType.values) ...[type.label, type.plural],
      for (final theme in ThemeChoice.values) theme.switchLabel,
      ...shortcutGroups().keys,
    ]) {
      expect(german, contains(label));
    }
  });

  test('takes the language of the system, otherwise English', () {
    String of(String tag) {
      final parts = tag.split('-');
      return AppLanguage.forSystem([
        Locale.fromSubtags(
          languageCode: parts[0],
          scriptCode: parts.length > 2 ? parts[1] : null,
          countryCode: parts.length > 1 ? parts.last : null,
        ),
      ]).code;
    }

    expect(of('de-AT'), 'de');
    expect(of('en-GB'), 'en');
    expect(of('fr-FR'), 'fr');
    expect(of('fr-CA'), 'fr_ca');
    expect(of('pt-BR'), 'pt_br');
    expect(of('pt-AO'), 'pt_pt');
    expect(of('nn-NO'), 'nb_no');
    expect(of('zh-Hans-CN'), 'zh_cn');
    expect(of('zh-TW'), 'zh_hant');
    expect(of('zh-Hant-HK'), 'zh_hant');
    expect(of('is-IS'), 'en');
    // The second language of the system if the first one does not exist.
    expect(
      AppLanguage.forSystem(const [Locale('is'), Locale('it', 'IT')]).code,
      'it',
    );
  });

  testWidgets('fills in texts, plurals and dates', (tester) async {
    final day = DateTime(2026, 12, 5, 9);
    final now = DateTime(2026, 12, 8, 9);
    expect(tr('Delete'), 'Delete');
    expect(tr('{0} files', [3]), '3 files');
    expect(trIn('cap', 'None'), 'None');
    expect(tr('Nobody knows this text.'), 'Nobody knows this text.');
    // Curly braces without values stay as they are.
    expect(tr('{color}'), '{color}');
    expect(L10n.day(day), 'December 5, 2026');
    expect(L10n.shortDay(day), '12/5/2026');
    expect(L10n.ago(day, now: now), '3 days ago');
    expect(L10n.ago(now, now: now), 'just now');
    expect(L10n.until('hour', 1), 'in 1 hour');

    await tester.runAsync(() => L10n.use(AppLanguage.german));
    expect(tr('Delete'), 'Löschen');
    expect(tr('{0} files', [3]), '3 Dateien');
    expect(tr('None'), 'Keine');
    expect(trIn('cap', 'None'), 'Kein Ende');
    expect(L10n.day(day), '5. Dezember 2026');
    expect(L10n.shortDay(day), '05.12.2026');
    expect(L10n.ago(day, now: now), 'vor 3 Tagen');
    expect(L10n.until('day', 1), 'in 1 Tag');

    await tester.runAsync(() => L10n.use(AppLanguage.of('ru')!));
    expect(tr('Delete'), 'Удалить');
    expect(L10n.ago(day, now: now), '3 дня назад');
    expect(L10n.ago(day, now: DateTime(2026, 12, 10, 9)), '5 дней назад');
    // What is missing there is in English.
    expect(tr('List'), 'List');
  });

  testWidgets('switches the language without losing the file', (tester) async {
    final settings = AppSettings();
    final controller = await _pump(tester, settings);
    expect(_label('Layers'), findsOneWidget);
    final board = controller.page!.objects.values.firstWhere(
      (shape) => shape.name == 'Corner radii',
    );
    controller.select([board.id]);
    await tester.pumpAndSettle();

    Future<void> speak(AppLanguage language) async {
      await tester.runAsync(() async {
        settings.language = language;
        for (var i = 0; i < 50 && L10n.language.code != language.code; i++) {
          await Future<void>.delayed(const Duration(milliseconds: 20));
        }
      });
      await tester.pumpAndSettle();
    }

    await speak(AppLanguage.german);
    expect(L10n.language.code, 'de');
    expect(_label('Ebenen'), findsOneWidget);
    expect(_label('Layers'), findsNothing);
    expect(controller.selection, {board.id});

    await speak(AppLanguage.of('es')!);
    expect(_label('Capas'), findsOneWidget);

    await speak(AppLanguage.english);
    expect(_label('Layers'), findsOneWidget);
    expect(settings.language?.code, 'en');
  });

  testWidgets('every language fits into the interface', (tester) async {
    await tester.runAsync(loadFonts);
    for (final language in _others) {
      await tester.runAsync(() => L10n.use(language));
      final controller = await _pump(tester, AppSettings());
      for (final name in ['Corner radii', 'Fills', 'Left', 'Open path']) {
        final shape = controller.page!.objects.values.firstWhere(
          (shape) => shape.name == name,
        );
        controller.select([shape.id]);
        await tester.pumpAndSettle();
        expect(
          tester.takeException(),
          isNull,
          reason: '${language.code} $name',
        );
      }
      final context = tester.element(find.byType(EditorViewport));
      for (final open in <void Function()>[
        () => showShortcuts(context, AppSettings()),
        () => askForNudge(context, AppSettings()),
        () => askForLanguage(context, AppSettings()),
        () => askAboutUnsaved(context, 'Demo'),
        () => askAboutRemote(context, title: 'A', text: 'B', update: 'C'),
      ]) {
        open();
        await tester.pumpAndSettle();
        expect(tester.takeException(), isNull, reason: language.code);
        Navigator.of(context).pop();
        await tester.pumpAndSettle();
      }
      await tester.pumpWidget(const SizedBox());
    }
  });
}

/// Headings are in capital letters.
Finder _label(String text) => find.textContaining(
  RegExp('^${RegExp.escape(text)}\$', caseSensitive: false),
);

Future<EditorController> _pump(
  WidgetTester tester,
  AppSettings settings,
) async {
  tester.view
    ..physicalSize = const Size(1440, 1000)
    ..devicePixelRatio = 1;
  addTearDown(tester.view.reset);
  final controller = EditorController();
  addTearDown(controller.dispose);
  controller.open(
    PenpotPackage.decode(File('assets/demo.penpot').readAsBytesSync()),
  );
  await tester.pumpWidget(
    EditorApp(key: UniqueKey(), controller: controller, settings: settings),
  );
  await tester.pumpAndSettle();
  return controller;
}
