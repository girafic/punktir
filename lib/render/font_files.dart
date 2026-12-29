import 'package:flutter/painting.dart';
import 'package:flutter/services.dart';

import '../editor/fallback_fonts.dart';
import '../editor/fonts.dart';
import '../format/glyph_outlines.dart';
import '../model/text_content.dart';
import '../pdf/true_type.dart';
import 'font_requests.dart';
import 'loaded_fonts.dart';
import 'shaper.dart';
import 'simple_shaper.dart';

/// Font file with the outlines of its characters.
class OutlineFont {
  OutlineFont._(this.metrics) : outlines = GlyphOutlines(metrics);

  /// `null` if no outlines can be read from [bytes].
  static OutlineFont? read(Uint8List bytes) {
    try {
      final metrics = TrueTypeFont(bytes);
      // For variable fonts, the outlines only apply to the default state.
      if (metrics.table('fvar') != null) return null;
      final font = OutlineFont._(metrics);
      return font.outlines.isReadable ? font : null;
    } on Error {
      // Too short or without the necessary tables.
      return null;
    }
  }

  final TrueTypeFont metrics;
  final GlyphOutlines outlines;

  late final Shaper? _shaper = Shaper.open(metrics.bytes);
  late final SimpleShaper _simple = SimpleShaper(metrics);

  int? glyphOf(int rune) => metrics.glyphOf(rune);

  /// Whether [rune] works without the native code.
  bool canPlace(int rune) => Shaper.isAvailable || !SimpleShaper.isJoined(rune);

  /// Glyphs of [text] from left to right, 0 for what the font lacks. [text] has
  /// a single direction.
  List<ShapedGlyph> shape(
    String text, {
    required bool rtl,
    required bool ligatures,
  }) =>
      _shaper?.shape(text, rtl: rtl, ligatures: ligatures) ??
      _simple.shape(text, rtl: rtl, ligatures: ligatures);
}

/// Style with which the canvas draws a text. If the bold or the italic one is
/// missing, it modifies the characters itself.
typedef FontFace = ({OutlineFont font, bool emboldened, bool slanted});

/// How Skia replaces missing styles.
extension SyntheticStyle on FontFace {
  /// How far a point moves to the right per unit of height.
  double get lean => slanted ? 0.25 : 0;

  /// How much thicker the characters are in total at [size].
  double growthAt(double size) {
    if (!emboldened) return 0;
    final part = ((size - 9) / (36 - 9)).clamp(0.0, 1.0);
    return size * (1 / 24 + (1 / 32 - 1 / 24) * part);
  }
}

/// Files of the fonts that the canvas draws with.
abstract final class FontFiles {
  static final Expando<List<String>> _fallbacks = Expando();

  /// The canvas looks here, in this order, for characters of [span] that are
  /// missing in the chosen font.
  static List<String> fallbackFor(TextSpanData span) {
    final others = _fallbacks[span] ??= FallbackFonts.familiesFor(span.text);
    final parts = LoadedFonts.partsFor(span.fontFamily, span.text);
    if (others.isEmpty && parts.isEmpty) return FallbackFonts.included;
    return [
      ...parts,
      ...FallbackFonts.included,
      for (final family in others)
        if (family == FallbackFonts.emoji ||
            LoadedFonts.cutsOf(family).isNotEmpty) ...[
          family,
          ...LoadedFonts.partsFor(family, span.text),
        ],
    ];
  }

  static Map<String, Uint8List>? _bundled;
  static final Map<String, OutlineFont?> _bundledFonts = {};
  static final Map<(String, CutStyle), OutlineFont?> _loadedFonts = {};
  static final Map<String, String?> _shown = {};
  static int _revision = 0;

  /// Reads the bundled fonts, by file name. Until then, text has no outline.
  static Future<Map<String, Uint8List>> load() async => _bundled ??= {
    for (final cuts in bundledFonts.values)
      for (final name in cuts.values)
        name: Uint8List.sublistView(
          await rootBundle.load('assets/fonts/$name.ttf'),
        ),
  };

  /// The font of [span] and those that step in after it, a `null` among them
  /// stands for the emoji of the system. No list if the font comes from the
  /// system and we do not have its file.
  static List<FontFace?>? facesOf(TextSpanData span) {
    final family = LoadedFonts.cutsOf(span.fontFamily).isNotEmpty
        ? span.fontFamily
        : shownFamily(span.fontFamily);
    if (family == null) return null;
    final own = _faceOf(family, span);
    if (own == null) return null;
    return [
      own,
      for (final other in fallbackFor(span))
        if (other == FallbackFonts.emoji)
          null
        else if (other != family)
          ?_faceOf(other, span),
    ];
  }

  static FontFace? _faceOf(String family, TextSpanData span) {
    // The engine prefers fonts loaded later to the bundled ones.
    final loaded = LoadedFonts.cutsOf(family);
    final bundled = bundledFonts[family];
    final cuts = loaded.isNotEmpty ? loaded : bundled?.keys;
    if (cuts == null) return null;
    final (weight, italic) = (span.fontWeight, span.italic);
    final cut = closestCut(cuts, weight, italic: italic);
    final OutlineFont? font;
    if (loaded.isNotEmpty) {
      font = _loadedFonts.putIfAbsent((
        family,
        cut,
      ), () => OutlineFont.read(LoadedFonts.fileOf(family, cut)!.bytes));
    } else {
      final name = bundled![cut]!;
      final bytes = _bundled?[name];
      if (bytes == null) return null;
      font = _bundledFonts.putIfAbsent(name, () => OutlineFont.read(bytes));
    }
    if (font == null) return null;
    return (
      font: font,
      // Both after Skia's `OneLineShaper`.
      emboldened: weight >= 600 && weight - cut.weight >= 200,
      slanted: italic && !cut.italic,
    );
  }

  /// Family that the canvas shows for [family]: if it is missing on this
  /// computer, that is Work Sans. A sample gives it away, it is exactly as wide
  /// then. `null` if the font comes from the system.
  static String? shownFamily(String family) {
    if (bundledFonts.containsKey(family)) return family;
    if (_revision != FontRequests.revision) {
      _revision = FontRequests.revision;
      _shown.clear();
    }
    return _shown.putIfAbsent(
      family,
      () => (_widthOf(family) - _widthOf(_first)).abs() < 0.01 ? _first : null,
    );
  }

  static const String _first = 'Work Sans';

  static double _widthOf(String family) {
    final painter = TextPainter(
      text: TextSpan(
        text: 'Hamburgefonstiv WMil10|@&%',
        style: TextStyle(
          fontFamily: family,
          fontFamilyFallback: const [_first],
          fontSize: 100,
        ),
      ),
      textDirection: TextDirection.ltr,
    )..layout();
    final width = painter.width;
    painter.dispose();
    return width;
  }
}
