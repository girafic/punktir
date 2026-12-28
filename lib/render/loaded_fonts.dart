import 'dart:ui';

import '../editor/fonts.dart';
import '../format/font_file.dart';
import 'font_requests.dart';

/// Fonts that were added after the start. The engine prefers them to the
/// bundled ones and never gives any back.
abstract final class LoadedFonts {
  static final Map<String, Map<CutStyle, FontFile>> _files = {};

  static Set<CutStyle> cutsOf(String family) =>
      _files[family]?.keys.toSet() ?? const {};

  static FontFile? fileOf(String family, CutStyle cut) => _files[family]?[cut];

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
