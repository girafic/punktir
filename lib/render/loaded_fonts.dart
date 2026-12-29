import 'dart:ui';

import '../editor/fonts.dart';
import '../format/font_file.dart';
import '../pdf/true_type.dart';
import 'font_requests.dart';

/// Fonts that were added after the start. The engine prefers them to the
/// bundled ones and never gives any back.
abstract final class LoadedFonts {
  static final Map<String, Map<CutStyle, FontFile>> _files = {};

  static Set<CutStyle> cutsOf(String family) =>
      _files[family]?.keys.toSet() ?? const {};

  static FontFile? fileOf(String family, CutStyle cut) => _files[family]?[cut];

  /// Some sources split a font by script. The engine only looks for a character
  /// in one file of a family, so all but the main one are families of their own.
  static final Map<String, Map<String, TrueTypeFont>> _parts = {};

  /// The parts of [family] that [text] needs besides the main one.
  static List<String> partsFor(String family, String text) => [
    for (final MapEntry(key: name, value: font)
        in (_parts[family] ?? const <String, TrueTypeFont>{}).entries)
      if (text.runes.any((rune) => font.glyphOf(rune) != null)) name,
  ];

  /// Adds the part of [family] for one script, see [add].
  static Future<void> addPart(String family, String part, FontFile file) async {
    final name = '$family/$part';
    (_parts[family] ??= {}).putIfAbsent(name, () => TrueTypeFont(file.bytes));
    await add(name, file);
  }

  /// Makes [file] known under the name [family]. Afterwards everything that
  /// listens to fonts is redrawn.
  static Future<void> add(String family, FontFile file) async {
    await loadFontFromList(file.bytes, fontFamily: family);
    final cut = (weight: file.weight, italic: file.italic);
    // If the same style comes once more, the engine stays with the first one.
    (_files[family] ??= {}).putIfAbsent(cut, () => file);
    FontRequests.revision++;
  }
}
