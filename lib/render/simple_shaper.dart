import '../format/glyph_substitution.dart';
import '../pdf/true_type.dart';
import 'shaper.dart';

/// Characters without a picture: control characters, joiners and marks for the
/// direction.
bool isInvisible(int rune) =>
    rune < 0x20 ||
    rune == 0xAD ||
    rune >= 0x200B && rune <= 0x200F ||
    rune >= 0x2028 && rune <= 0x202E ||
    rune >= 0x2060 && rune <= 0x2069 ||
    rune == 0xFEFF;

/// Stands in for [Shaper] where the native code is missing. It only exchanges
/// glyphs, so it knows ligatures, but no accents of their own, no Arabic and
/// none of the scripts of India and Southeast Asia.
class SimpleShaper {
  SimpleShaper(this.font) : _substitution = GlyphSubstitution(font);

  final TrueTypeFont font;
  final GlyphSubstitution _substitution;

  /// Whether [rune] attaches to others or takes its shape from them. Those have
  /// no glyph here.
  static bool isJoined(int rune) =>
      rune >= 0x0300 && rune < 0x0370 ||
      rune >= 0x0591 && rune < 0x05C8 && rune != 0x05BE ||
      rune >= 0x0600 && rune < 0x10A0 ||
      rune >= 0x1100 && rune < 0x1200 ||
      rune >= 0x1700 && rune < 0x1C80 ||
      rune >= 0x1DC0 && rune < 0x1E00 ||
      rune >= 0x20D0 && rune < 0x2100 ||
      rune >= 0xA800 && rune < 0xAB30 ||
      rune >= 0xFE00 && rune < 0xFE30;

  /// Like [Shaper.shape].
  List<ShapedGlyph> shape(
    String text, {
    required bool rtl,
    required bool ligatures,
  }) {
    final result = <ShapedGlyph>[];
    var glyphs = <PlacedGlyph>[];
    String? script;
    void finish() {
      final arranged = rtl
          ? glyphs
          : _substitution.apply(
              glyphs,
              script: script ?? 'DFLT',
              ligatures: ligatures,
            );
      for (final PlacedGlyph(:glyph, :at) in arranged) {
        if (glyph < 0) continue;
        result.add(
          ShapedGlyph(
            glyph,
            cluster: at,
            advance: (font.advanceOf(glyph) * font.unitsPerEm / 1000).round(),
          ),
        );
      }
      glyphs = [];
      script = null;
    }

    var at = 0;
    for (final rune in text.runes) {
      final own = _scriptOf(rune);
      if (script != null && own != null && own != script) finish();
      script ??= own;
      glyphs.add(PlacedGlyph(_glyphFor(rune, rtl: rtl), at));
      at += rune > 0xFFFF ? 2 : 1;
    }
    finish();
    return rtl ? result.reversed.toList() : result;
  }

  /// -1 for characters without a picture. They separate what would be a
  /// ligature otherwise.
  int _glyphFor(int rune, {required bool rtl}) {
    if (isInvisible(rune)) return -1;
    if (isJoined(rune)) return 0;
    return font.glyphOf(rtl ? _mirrored[rune] ?? rune : rune) ?? 0;
  }

  /// From right to left, brackets face the other direction.
  static const Map<int, int> _mirrored = {
    0x28: 0x29, 0x29: 0x28, 0x5B: 0x5D, 0x5D: 0x5B, 0x7B: 0x7D, 0x7D: 0x7B, //
    0x3C: 0x3E, 0x3E: 0x3C, 0xAB: 0xBB, 0xBB: 0xAB, 0x2039: 0x203A, //
    0x203A: 0x2039,
  };

  /// Tag of the script in OpenType, `null` for digits and punctuation.
  static String? _scriptOf(int rune) => switch (rune) {
    >= 0x41 && <= 0x5A || >= 0x61 && <= 0x7A => 'latn',
    0xD7 || 0xF7 => null,
    >= 0xC0 && <= 0x24F || >= 0x1E00 && <= 0x1EFF => 'latn',
    >= 0x370 && <= 0x3FF || >= 0x1F00 && <= 0x1FFF => 'grek',
    >= 0x400 && <= 0x52F => 'cyrl',
    >= 0x590 && <= 0x5FF => 'hebr',
    >= 0x3040 && <= 0x30FF => 'kana',
    >= 0x3400 && <= 0x9FFF => 'hani',
    >= 0xAC00 && <= 0xD7AF => 'hang',
    _ => null,
  };
}
