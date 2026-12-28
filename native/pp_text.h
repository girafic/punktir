#pragma once

#include <stddef.h>
#include <stdint.h>

#if defined(_WIN32)
#define PP_EXPORT __declspec(dllexport)
#else
#define PP_EXPORT __attribute__((visibility("default"), used))
#endif

#ifdef __cplusplus
extern "C" {
#endif

/// A font file, ready to shape text.
typedef struct PpFont PpFont;

/// A glyph in units of the font, y grows upwards.
typedef struct {
  uint32_t glyph;
  /// Position of the first character it belongs to, in UTF-16.
  uint32_t cluster;
  /// Distance to the next glyph.
  int32_t advance;
  /// Moves this glyph alone, for example an accent onto its letter.
  int32_t x;
  int32_t y;
} PpGlyph;

PP_EXPORT void *pp_text_alloc(size_t size);
PP_EXPORT void pp_text_free(void *memory);

/// Takes over `bytes`, which has to come from `pp_text_alloc`. `NULL` if this
/// is not a font, `bytes` is freed then as well.
PP_EXPORT PpFont *pp_font_new(uint8_t *bytes, size_t length);
PP_EXPORT void pp_font_close(PpFont *font);

/// Turns `length` units of UTF-16 with one direction into glyphs, from left to
/// right. Different scripts are kept apart the way Skia does it. The list
/// belongs to `font` and lasts until the next call.
PP_EXPORT int32_t pp_font_shape(PpFont *font, const uint16_t *text,
                                int32_t length, int32_t rtl, int32_t ligatures,
                                const PpGlyph **glyphs);

#ifdef __cplusplus
}
#endif
