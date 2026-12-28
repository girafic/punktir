import 'dart:typed_data';

import '../model/shape.dart';
import '../render/font_files.dart';
import '../render/glyph_layout.dart';
import '../render/text_layout.dart';

/// Fonts that a PDF contains, each under a name of its own.
class EmbeddedFonts {
  EmbeddedFonts._(this._plain);

  static Future<EmbeddedFonts> load() async => EmbeddedFonts._(
    OutlineFont.read((await FontFiles.load())['WorkSans-400']!)!,
  );

  final OutlineFont _plain;
  final Map<OutlineFont, String> _names = {};
  final Expando<GlyphLayout> _layouts = Expando();

  /// Files of the fonts in use by their name.
  Map<String, Uint8List> get files => {
    for (final MapEntry(key: font, value: name) in _names.entries)
      name: font.metrics.bytes,
  };

  GlyphLayout glyphsOf(Shape shape) => _layouts[shape] ??= GlyphLayout.of(
    TextLayout.build(shape),
    embedded: true,
  );

  /// Whether [shape] can go into a PDF as real text, at least partly. The rest
  /// lies above it as an image.
  bool canWrite(Shape shape) {
    final GlyphLayout(:runs, :gaps) = glyphsOf(shape);
    return runs.isNotEmpty || gaps.isEmpty;
  }

  String nameOf(OutlineFont font) => _names[font] ??= () {
    final own = font.metrics.postScriptName;
    final base = own.isEmpty ? 'Font' : own;
    var name = base;
    for (var i = 2; _names.containsValue(name); i++) {
      name = '$base-$i';
    }
    return name;
  }();

  /// Font and glyph for characters that are only there to be copied.
  (String font, int glyph) get blank =>
      (nameOf(_plain), _plain.glyphOf(0x20)!);
}
