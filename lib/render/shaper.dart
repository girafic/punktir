import 'dart:ffi';
import 'dart:typed_data';

import '../platform/native_library.dart';

/// Glyph in units of the font, y grows upwards.
class ShapedGlyph {
  const ShapedGlyph(
    this.glyph, {
    required this.cluster,
    required this.advance,
    this.x = 0,
    this.y = 0,
  });

  /// 0 if the font lacks the character.
  final int glyph;

  /// Position of the first character it belongs to. Glyphs with the same one
  /// belong together, for example a letter and its accent.
  final int cluster;

  /// Distance to the next glyph.
  final int advance;

  /// Moves this glyph alone.
  final int x;
  final int y;
}

/// `PpGlyph` from `native/pp_text.h`.
final class _Glyph extends Struct {
  @Uint32()
  external int glyph;

  @Uint32()
  external int cluster;

  @Int32()
  external int advance;

  @Int32()
  external int x;

  @Int32()
  external int y;
}

/// The functions from `native/pp_text.h`.
class _Native {
  _Native(DynamicLibrary library)
    : alloc = library
          .lookupFunction<
            Pointer<Void> Function(Size),
            Pointer<Void> Function(int)
          >('pp_text_alloc'),
      free = library
          .lookupFunction<
            Void Function(Pointer<Void>),
            void Function(Pointer<Void>)
          >('pp_text_free'),
      open = library
          .lookupFunction<
            Pointer<Void> Function(Pointer<Uint8>, Size),
            Pointer<Void> Function(Pointer<Uint8>, int)
          >('pp_font_new'),
      shape = library
          .lookupFunction<
            Int32 Function(
              Pointer<Void>,
              Pointer<Uint16>,
              Int32,
              Int32,
              Int32,
              Pointer<Pointer<_Glyph>>,
            ),
            int Function(
              Pointer<Void>,
              Pointer<Uint16>,
              int,
              int,
              int,
              Pointer<Pointer<_Glyph>>,
            )
          >('pp_font_shape');

  static final _Native? instance = () {
    try {
      return _Native(openNativeLibrary());
    } on ArgumentError {
      return null;
    }
  }();

  final Pointer<Void> Function(int size) alloc;
  final void Function(Pointer<Void> memory) free;
  final Pointer<Void> Function(Pointer<Uint8> bytes, int length) open;
  final int Function(
    Pointer<Void> font,
    Pointer<Uint16> text,
    int length,
    int rtl,
    int ligatures,
    Pointer<Pointer<_Glyph>> glyphs,
  )
  shape;

  /// Where [shape] puts its list.
  late final Pointer<Pointer<_Glyph>> list = alloc(
    sizeOf<Pointer<Void>>(),
  ).cast();
}

/// Turns text into glyphs with HarfBuzz, as Skia does on the canvas: it joins
/// Arabic letters, reorders Indic ones and puts accents in place. The canvas
/// does not tell what came out.
///
/// The font stays in memory until the app ends.
class Shaper {
  Shaper._(this._font);

  final Pointer<Void> _font;

  /// Whether the native code is there. Without it, only simple scripts work.
  static bool get isAvailable => _Native.instance != null;

  /// `null` without the native code, or if [bytes] is not a font.
  static Shaper? open(Uint8List bytes) {
    final native = _Native.instance;
    if (native == null) return null;
    final memory = native.alloc(bytes.length).cast<Uint8>();
    memory.asTypedList(bytes.length).setAll(0, bytes);
    final font = native.open(memory, bytes.length);
    return font == nullptr ? null : Shaper._(font);
  }

  /// Glyphs from left to right. [text] has a single direction.
  List<ShapedGlyph> shape(
    String text, {
    required bool rtl,
    required bool ligatures,
  }) {
    if (text.isEmpty) return const [];
    final native = _Native.instance!;
    final units = native.alloc(text.length * 2).cast<Uint16>();
    units.asTypedList(text.length).setAll(0, text.codeUnits);
    final count = native.shape(
      _font,
      units,
      text.length,
      rtl ? 1 : 0,
      ligatures ? 1 : 0,
      native.list,
    );
    native.free(units.cast());
    final glyphs = native.list.value;
    return List.generate(count, (i) {
      final found = glyphs[i];
      return ShapedGlyph(
        found.glyph,
        cluster: found.cluster,
        advance: found.advance,
        x: found.x,
        y: found.y,
      );
    });
  }
}
