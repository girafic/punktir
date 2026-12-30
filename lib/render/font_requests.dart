import '../editor/fallback_fonts.dart';
import '../format/json_utils.dart';
import '../model/text_content.dart';

/// Style of a font as a text asks for it.
typedef FontCut = ({String fontId, String family, int weight, bool italic});

/// Tells which fonts are currently needed. Only whoever registers as [handler]
/// can load them. Without one, in tests for example, nothing happens.
abstract final class FontRequests {
  /// Gets every style that is needed and says whether it is still on its way.
  static bool Function(FontCut cut)? handler;

  /// Looks for the installed fonts. That takes a moment, so it only happens
  /// once someone could choose one.
  static void Function()? lister;

  /// Families that are currently being loaded.
  static Set<String> loading = const {};

  /// Counts up with every font that is added. What was drawn earlier can show a
  /// fallback font.
  static int revision = 0;

  /// Contents of texts that were measured with a fallback font, by the ID of
  /// the shape.
  static final Map<String, Object?> provisional = {};

  static bool want(FontCut cut) => handler?.call(cut) ?? false;

  /// The font of [span] and those that step in for its characters.
  static bool wantSpan(TextSpanData span) {
    if (handler == null) return false;
    var isComing = want((
      fontId: span.fontId,
      family: span.fontFamily,
      weight: span.fontWeight,
      italic: span.italic,
    ));
    for (final cut in _fallbacks[span] ??= fallbacksFor(span.text)) {
      isComing = want(cut) || isComing;
    }
    return isComing;
  }

  static final Expando<List<FontCut>> _fallbacks = Expando();

  /// Penpot only takes the regular style of them.
  static List<FontCut> fallbacksFor(String text) => [
    for (final family in FallbackFonts.familiesFor(text))
      if (family != FallbackFonts.emoji)
        (
          fontId: FallbackFonts.idOf(family),
          family: family,
          weight: 400,
          italic: false,
        ),
  ];

  /// For a typography of the library or a text node.
  static bool wantStyle(Json json) => switch (cutOf(json, const {})) {
    null => false,
    final cut => want(cut),
  };

  static FontCut? cutOf(Json node, Json parent) {
    Object? attr(String key) {
      final value = node[key];
      return value == null || value == '' ? parent[key] : value;
    }

    final (id, family) = (attr('fontId'), attr('fontFamily'));
    if (id is! String || family is! String) return null;
    return (
      fontId: id,
      family: family,
      weight: doubleOr(attr('fontWeight'), 400).round(),
      italic: attr('fontStyle') == 'italic',
    );
  }

  /// All styles in the text tree [content].
  static Iterable<FontCut> cutsIn(Object? content) sync* {
    final root = asJson(content);
    if (root == null) return;
    for (final set in asJsonList(root['children'])) {
      for (final paragraph in asJsonList(set['children'])) {
        for (final leaf in asJsonList(paragraph['children'])) {
          if (cutOf(leaf, paragraph) case final cut?) yield cut;
          if (leaf['text'] case final String text) yield* fallbacksFor(text);
        }
      }
    }
  }
}
