#include "pp_text.h"

#include <stdlib.h>

#include <vector>

#include "harfbuzz/hb.h"

struct PpFont {
  hb_font_t *font;
  hb_buffer_t *buffer;
  std::vector<PpGlyph> glyphs;
};

namespace {

/// Stretch of text in one script.
struct Run {
  int32_t from;
  int32_t to;
  hb_script_t script;
};

uint32_t next_character(const uint16_t *text, int32_t length, int32_t *at) {
  const uint32_t unit = text[(*at)++];
  if ((unit & 0xFC00) != 0xD800 || *at == length) return unit;
  const uint32_t low = text[*at];
  if ((low & 0xFC00) != 0xDC00) return unit;
  ++*at;
  return 0x10000 + ((unit & 0x3FF) << 10) + (low & 0x3FF);
}

bool is_neutral(hb_script_t script) {
  return script == HB_SCRIPT_INHERITED || script == HB_SCRIPT_COMMON;
}

/// Splits like `SkUnicodeHbScriptRunIterator`: spaces and digits go along with
/// their neighbors.
std::vector<Run> runs_of(const uint16_t *text, int32_t length) {
  hb_unicode_funcs_t *unicode = hb_unicode_funcs_get_default();
  std::vector<Run> runs;
  int32_t at = 0;
  while (at < length) {
    const int32_t before = at;
    const hb_script_t script =
        hb_unicode_script(unicode, next_character(text, length, &at));
    if (runs.empty()) {
      runs.push_back({before, at, script});
      continue;
    }
    Run &run = runs.back();
    if (script == run.script || is_neutral(script)) {
      run.to = at;
    } else if (is_neutral(run.script)) {
      run.script = script;
      run.to = at;
    } else {
      runs.push_back({before, at, script});
    }
  }
  return runs;
}

void shape(PpFont *font, const uint16_t *text, int32_t length, const Run &run,
           bool rtl, bool ligatures) {
  hb_buffer_t *buffer = font->buffer;
  hb_buffer_clear_contents(buffer);
  hb_buffer_set_content_type(buffer, HB_BUFFER_CONTENT_TYPE_UNICODE);
  hb_buffer_set_cluster_level(buffer,
                              HB_BUFFER_CLUSTER_LEVEL_MONOTONE_GRAPHEMES);
  // The rest only counts for how letters join at the edge.
  hb_buffer_add_utf16(buffer, text, length, run.from, run.to - run.from);
  hb_buffer_set_direction(buffer, rtl ? HB_DIRECTION_RTL : HB_DIRECTION_LTR);
  hb_buffer_set_script(buffer, run.script == HB_SCRIPT_INHERITED
                                   ? HB_SCRIPT_COMMON
                                   : run.script);
  hb_buffer_set_language(buffer, hb_language_from_string("und", -1));
  const hb_feature_t none = {HB_TAG('l', 'i', 'g', 'a'), 0,
                             HB_FEATURE_GLOBAL_START, HB_FEATURE_GLOBAL_END};
  hb_shape(font->font, buffer, &none, ligatures ? 0 : 1);

  unsigned int count = 0;
  const hb_glyph_info_t *infos = hb_buffer_get_glyph_infos(buffer, &count);
  const hb_glyph_position_t *places =
      hb_buffer_get_glyph_positions(buffer, &count);
  for (unsigned int i = 0; i < count; i++) {
    font->glyphs.push_back({infos[i].codepoint, infos[i].cluster,
                            places[i].x_advance, places[i].x_offset,
                            places[i].y_offset});
  }
}

}  // namespace

void *pp_text_alloc(size_t size) { return malloc(size); }

void pp_text_free(void *memory) { free(memory); }

PpFont *pp_font_new(uint8_t *bytes, size_t length) {
  hb_blob_t *blob =
      hb_blob_create((const char *)bytes, (unsigned int)length,
                     HB_MEMORY_MODE_WRITABLE, bytes, pp_text_free);
  hb_face_t *face = hb_face_create(blob, 0);
  hb_blob_destroy(blob);
  if (hb_face_get_glyph_count(face) == 0) {
    hb_face_destroy(face);
    return nullptr;
  }
  // Without a size, the font counts in its own units.
  PpFont *font = new PpFont{hb_font_create(face), hb_buffer_create(), {}};
  hb_face_destroy(face);
  return font;
}

void pp_font_close(PpFont *font) {
  if (font == nullptr) return;
  hb_buffer_destroy(font->buffer);
  hb_font_destroy(font->font);
  delete font;
}

int32_t pp_font_shape(PpFont *font, const uint16_t *text, int32_t length,
                      int32_t rtl, int32_t ligatures, const PpGlyph **glyphs) {
  font->glyphs.clear();
  const std::vector<Run> runs = runs_of(text, length);
  for (size_t i = 0; i < runs.size(); i++) {
    // From right to left, the last one is on the very left.
    shape(font, text, length, runs[rtl ? runs.size() - 1 - i : i], rtl != 0,
          ligatures != 0);
  }
  *glyphs = font->glyphs.data();
  return (int32_t)font->glyphs.size();
}
