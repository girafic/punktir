import 'dart:convert';
import 'dart:ui' show PlatformDispatcher;

import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';

import '../format/json_utils.dart';

/// Language of the interface, named and sorted as in Penpot's `i18n.cljs`.
///
/// The English texts are in the code, [tr] looks them up in
/// `assets/l10n/<code>.json`. `tool/l10n/build.py` creates these files from
/// Penpot's translations and from the ones in `tool/l10n/`.
class AppLanguage {
  const AppLanguage(this.code, this.name);

  /// As in Penpot, for example `pt_br`.
  final String code;
  final String name;

  static const AppLanguage german = AppLanguage('de', 'Deutsch');
  static const AppLanguage english = AppLanguage('en', 'English');

  static const List<AppLanguage> all = [
    english,
    AppLanguage('es', 'Español'),
    AppLanguage('ca', 'Català'),
    german,
    AppLanguage('nl', 'Nederlands'),
    AppLanguage('eu', 'Euskara'),
    AppLanguage('fr', 'Français'),
    AppLanguage('fr_ca', 'Français (Canada)'),
    AppLanguage('gl', 'Galego'),
    AppLanguage('ha', 'Hausa'),
    AppLanguage('hr', 'Hrvatski'),
    AppLanguage('ig', 'Igbo'),
    AppLanguage('it', 'Italiano'),
    AppLanguage('ms', 'Bahasa Melayu'),
    AppLanguage('nb_no', 'Norsk bokmål'),
    AppLanguage('pl', 'Polski'),
    AppLanguage('pt_br', 'Português (Brasil)'),
    AppLanguage('pt_pt', 'Português (Portugal)'),
    AppLanguage('id', 'Bahasa Indonesia'),
    AppLanguage('ro', 'Română'),
    AppLanguage('sv', 'Svenska'),
    AppLanguage('tr', 'Türkçe'),
    AppLanguage('el', 'Ελληνικά'),
    AppLanguage('ru', 'Русский'),
    AppLanguage('uk', 'Українська'),
    AppLanguage('cs', 'Čeština'),
    AppLanguage('lv', 'Latviešu'),
    AppLanguage('sr', 'Српски'),
    AppLanguage('fo', 'Føroyskt'),
    AppLanguage('yo', 'Yorùbá'),
    AppLanguage('ko', '한국어'),
    AppLanguage('he', 'עברית'),
    AppLanguage('hi', 'हिन्दी'),
    AppLanguage('ar', 'العربية'),
    AppLanguage('fa', 'فارسی'),
    AppLanguage('ja', '日本語'),
    AppLanguage('zh_cn', '简体中文'),
    AppLanguage('zh_hant', '繁體中文'),
  ];

  static AppLanguage? of(String? code) =>
      all.where((language) => language.code == code).firstOrNull;

  /// The first match among the languages of the system, otherwise English.
  static AppLanguage forSystem([List<Locale>? locales]) {
    for (final locale in locales ?? PlatformDispatcher.instance.locales) {
      final code = locale.languageCode.toLowerCase();
      final region = locale.countryCode?.toLowerCase();
      final found =
          switch ((code, locale.scriptCode, region)) {
            // Taiwan, Hong Kong and Macau write traditional characters.
            ('zh', 'Hant', _) || ('zh', null, 'tw' || 'hk' || 'mo') => of(
              'zh_hant',
            ),
            ('zh', _, _) => of('zh_cn'),
            ('nb' || 'no' || 'nn', _, _) => of('nb_no'),
            ('pt', _, 'br') => of('pt_br'),
            ('pt', _, _) => of('pt_pt'),
            ('iw', _, _) => of('he'),
            ('in', _, _) => of('id'),
            _ => null,
          } ??
          of('${code}_$region') ??
          of(code);
      if (found != null) return found;
    }
    return english;
  }
}

/// The texts of the chosen language, English until [use] has loaded another one.
abstract final class L10n {
  static AppLanguage get language => _language;
  static AppLanguage _language = AppLanguage.english;
  static Map<String, String> _texts = const {};
  static Json _dates = const {};

  static Future<void> use(AppLanguage language) async {
    if (language.code == _language.code) return;
    if (language.code == AppLanguage.english.code) {
      _set(language, const {}, const {});
      return;
    }
    // What is missing in the language is shown in English, as in Penpot.
    final (:texts, :dates) = await _load(language);
    _set(language, texts, dates);
  }

  static void _set(AppLanguage language, Map<String, String> texts, Json dates) {
    _language = language;
    _texts = texts;
    _dates = dates;
  }

  static Future<({Map<String, String> texts, Json dates})> _load(
    AppLanguage language,
  ) async {
    // `loadString` would use an isolate of its own for this much text, which
    // takes longer at startup than reading it.
    final bytes = await rootBundle.load('assets/l10n/${language.code}.json');
    final json = asJson(
      jsonDecode(utf8.decode(Uint8List.sublistView(bytes))),
    )!;
    return (
      texts: (json['texts']! as Map).cast<String, String>(),
      dates: asJson(json['dates'])!,
    );
  }

  /// Rebuilds everything, even what is `const`. Flutter leaves that alone
  /// otherwise.
  static void refresh() {
    void visit(Element element) {
      element
        ..markNeedsBuild()
        ..visitChildren(visit);
    }

    WidgetsBinding.instance.rootElement?.visitChildren(visit);
  }

  /// For example “December 25, 2026”.
  static String day(DateTime time) {
    final months = _dates['months'] as List<Object?>? ?? _months;
    return _fill(_dates['day'] as String? ?? '{1} {0}, {2}', [
      time.day,
      months[time.month - 1],
      time.year,
    ]);
  }

  /// For example “12/25/2026”.
  static String shortDay(DateTime time) =>
      _fill(_dates['short'] as String? ?? '{1}/{0}/{2}', [
        time.day,
        time.month,
        time.year,
        // Some languages write both with two digits.
        '${time.day}'.padLeft(2, '0'),
        '${time.month}'.padLeft(2, '0'),
      ]);

  /// How long ago [time] was, in words.
  static String ago(DateTime time, {DateTime? now}) {
    final past = (now ?? DateTime.now()).difference(time);
    final days = past.inDays;
    return switch (past) {
      _ when past.inMinutes < 1 => tr('just now'),
      _ when past.inHours < 1 => _ago('minute', past.inMinutes),
      _ when days < 1 => _ago('hour', past.inHours),
      _ when days < 30 => _ago('day', days),
      _ when days < 365 => _ago('month', days ~/ 30),
      _ => _ago('year', days ~/ 365),
    };
  }

  static String _ago(String unit, int number) =>
      _count('ago', unit, number) ?? '${_english(unit, number)} ago';

  /// For example “in 3 days”. [unit] is `hour` or `day`.
  static String until(String unit, int number) =>
      _count('in', unit, number) ?? 'in ${_english(unit, number)}';

  static String? _count(String direction, String unit, int number) {
    // All forms for every unit, preceded by one digit per number from 1 on that
    // picks one of them. This way no plural rules are needed here.
    final units = asJson(_dates[direction]);
    if (units?[unit] case [final String which, ...final forms]) {
      final form = which[(number - 1).clamp(0, which.length - 1)];
      return _fill(forms[int.parse(form)]! as String, [number]);
    }
    return null;
  }

  static String _english(String unit, int number) =>
      '$number $unit${number == 1 ? '' : 's'}';

  static const _months = [
    'January',
    'February',
    'March',
    'April',
    'May',
    'June',
    'July',
    'August',
    'September',
    'October',
    'November',
    'December',
  ];
}

/// [text] in the language of the interface. `{0}`, `{1}` … stand for [values].
String tr(String text, [List<Object?> values = const []]) =>
    _fill(L10n._texts[text] ?? text, values);

/// For a word with several meanings that other languages keep apart, [context]
/// tells which one is meant.
String trIn(String context, String text) =>
    L10n._texts['$text#$context'] ?? tr(text);

String _fill(String text, List<Object?> values) => values.isEmpty
    ? text
    : text.replaceAllMapped(_slot, (match) {
        final index = int.parse(match[1]!);
        return index < values.length ? '${values[index]}' : match[0]!;
      });

final RegExp _slot = RegExp(r'\{(\d)\}');
