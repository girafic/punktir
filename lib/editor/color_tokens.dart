import '../model/css_color.dart';
import '../model/tokens.dart';
import 'token_values.dart';

/// Color tokens of one set, or of several in the same folder.
typedef ColorTokenGroup = ({
  String label,

  /// Set that a new token created here goes into.
  String set,
  List<ResolvedToken> tokens,
});

/// Color tokens of the active sets for the color picker, ordered like
/// `colorpicker.cljs` in Penpot: the set that wins is on top, and sets in one
/// folder stay together.
List<ColorTokenGroup> colorTokenGroups(
  TokenLibrary library,
  Map<String, ResolvedToken> resolved,
) {
  final folders = <String?, List<TokenSet>>{};
  for (final set in library.sets.reversed) {
    if (!library.activeSets.contains(set.name)) continue;
    if (!set.tokens.values.any((token) => token.type == TokenType.color)) {
      continue;
    }
    final cut = set.name.lastIndexOf('/');
    (folders[cut < 0 ? null : set.name.substring(0, cut)] ??= []).add(set);
  }
  List<ResolvedToken> tokensOf(Iterable<TokenSet> sets) => [
    for (final name in {for (final set in sets) ...set.tokens.keys})
      if (resolved[name] case final token? when token.value is CssColor) token,
  ]..sort((a, b) => a.token.name.compareTo(b.token.name));
  return [
    for (final MapEntry(key: folder, value: sets) in folders.entries)
      if (folder == null)
        for (final set in sets)
          (label: set.name, set: set.name, tokens: tokensOf([set]))
      else
        (
          label:
              '$folder (${[for (final set in sets) set.name.substring(folder.length + 1)].join(', ')})',
          set: sets.first.name,
          tokens: tokensOf(sets),
        ),
  ];
}

/// Only tokens whose name contains [query], and groups that still have some
/// then.
List<ColorTokenGroup> searchColorTokens(
  List<ColorTokenGroup> groups,
  String query,
) {
  final wanted = query.trim().toLowerCase();
  if (wanted.isEmpty) return groups;
  return [
    for (final group in groups)
      if ([
            for (final token in group.tokens)
              if (token.token.name.toLowerCase().contains(wanted)) token,
          ]
          case final tokens when tokens.isNotEmpty)
        (label: group.label, set: group.set, tokens: tokens),
  ];
}
