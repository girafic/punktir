import 'dart:math' as math;

import 'package:flutter/widgets.dart';

import '../editor/fallback_fonts.dart';
import '../model/text_content.dart';
import 'font_files.dart';
import 'shaper.dart';
import 'simple_shaper.dart';
import 'text_layout.dart';

/// Glyphs that belong together with the characters they stand for: usually one
/// for one, but a ligature stands for several, and an accent can have a glyph
/// of its own.
class GlyphCluster {
  const GlyphCluster(this.text, this.glyphs);

  final String text;

  /// Positions relative to `selrect`, like those of a [TextFragment].
  final List<({int glyph, Offset at})> glyphs;
}

/// Glyphs from one font next to each other, from left to right.
class GlyphRun {
  GlyphRun(this.piece, this.face, {required this.rtl});

  final TextFragment piece;
  final FontFace face;
  final bool rtl;
  final List<GlyphCluster> clusters = [];
}

/// Characters without a font file: emoji, or a font that only the system has.
class GlyphGap {
  const GlyphGap(this.text, this.area, {required this.baseline});

  final String text;
  final Rect area;
  final double baseline;

  bool get isEmoji => FallbackFonts.hasEmoji(text);
}

/// Which glyphs a text on the canvas consists of. `dart:ui` only tells where
/// the characters are.
///
/// Like Skia, this shapes whole paragraphs before they are split into lines:
/// how letters join does not depend on the wrapping.
class GlyphLayout {
  /// With [embedded], fonts that may not be part of a document count as
  /// missing.
  factory GlyphLayout.of(TextLayout layout, {bool embedded = false}) {
    final result = GlyphLayout._();
    final pieces = layout.fragments;
    var from = 0;
    while (from < pieces.length) {
      final source = pieces[from].source;
      var to = from + 1;
      while (to < pieces.length && identical(pieces[to].source, source)) {
        to++;
      }
      final paragraph = _ParagraphGlyphs(
        source,
        pieces.sublist(from, to),
        embedded: embedded,
      )..shape();
      paragraph.runs.forEach(result.runs.addAll);
      result.gaps.addAll(paragraph.gaps);
      from = to;
    }
    return result;
  }

  GlyphLayout._();

  final List<GlyphRun> runs = [];
  final List<GlyphGap> gaps = [];
}

class _ParagraphGlyphs {
  _ParagraphGlyphs(this.source, this.pieces, {required this.embedded})
    : text = source.text {
    for (final (index, piece) in pieces.indexed) {
      var at = piece.start;
      for (final sign in piece.signs) {
        _places[at] = (sign: sign, piece: index);
        at += sign.rune > 0xFFFF ? 2 : 1;
      }
    }
  }

  final TextParagraph source;
  final List<TextFragment> pieces;
  final bool embedded;
  final String text;

  /// By the position in [text]. White space at the end of a line has none.
  final Map<int, ({TextSign sign, int piece})> _places = {};

  /// Per piece.
  late final List<List<GlyphRun>> runs = [for (final _ in pieces) []];
  final List<GlyphGap> gaps = [];

  void shape() {
    TextSpanData? first;
    var from = 0;
    var at = 0;
    for (final span in source.spans) {
      if (span.text.isEmpty) continue;
      // A change of the color alone does not separate letters.
      if (first == null || !_looksLike(first, span)) {
        if (first != null) _block(first, from, at);
        first = span;
        from = at;
      }
      at += span.text.length;
    }
    if (first != null) _block(first, from, at);
  }

  static bool _looksLike(TextSpanData a, TextSpanData b) =>
      a.fontFamily == b.fontFamily &&
      a.fontSize == b.fontSize &&
      a.fontWeight == b.fontWeight &&
      a.italic == b.italic &&
      a.letterSpacing == b.letterSpacing;

  /// Splits text with the same font by direction.
  void _block(TextSpanData span, int from, int to) {
    final faces = FontFiles.facesOf(span) ?? const [];
    var start = from;
    while (start < to) {
      if (text[start] == '\n') {
        start++;
        continue;
      }
      bool? rtl;
      var end = start;
      while (end < to && text[end] != '\n') {
        final own = _places[end]?.sign.rtl;
        if (own != null && rtl != null && own != rtl) break;
        rtl ??= own;
        end++;
      }
      if (rtl != null) {
        _resolve(
          start,
          end,
          faces,
          rtl: rtl,
          // With letter spacing, Skia leaves out the common ligatures.
          ligatures: span.letterSpacing <= 0,
        );
      }
      start = end;
    }
  }

  /// Tries the first of [faces]. Only what it lacks goes to the next one.
  void _resolve(
    int from,
    int to,
    List<FontFace?> faces, {
    required bool rtl,
    required bool ligatures,
  }) {
    if (faces.isEmpty) return _gap(from, to);
    void rest(int from, int to) => _resolve(
      from,
      to,
      faces.sublist(1),
      rtl: rtl,
      ligatures: ligatures,
    );
    final face = faces.first;
    if (face == null) {
      var start = from;
      var end = from;
      var isEmoji = false;
      void finish() {
        if (end > start) isEmoji ? _gap(start, end) : rest(start, end);
        start = end;
      }

      for (final sign in text.substring(from, to).characters) {
        final own = FallbackFonts.hasEmoji(sign);
        if (own != isEmoji) finish();
        isEmoji = own;
        end += sign.length;
      }
      return finish();
    }

    final glyphs = face.font.shape(
      text.substring(from, to),
      rtl: rtl,
      ligatures: ligatures,
    );
    final starts = {for (final glyph in glyphs) glyph.cluster}.toList()..sort();
    final ends = {
      for (final (i, start) in starts.indexed)
        start: from + (i + 1 < starts.length ? starts[i + 1] : to - from),
    };
    (int, int)? open;
    void finish() {
      if (open != null) rest(open!.$1, open!.$2);
      open = null;
    }

    // Skia only tells where a whole letter is, along with all that belongs to
    // it. A font can use several clusters for that.
    int letterAt(int cluster) =>
        _places[from + cluster]?.sign.first ?? from + cluster;
    for (var i = 0; i < glyphs.length;) {
      final letter = letterAt(glyphs[i].cluster);
      final group = [
        for (
          ;
          i < glyphs.length && letterAt(glyphs[i].cluster) == letter;
          i++
        )
          glyphs[i],
      ];
      final clusters = group.map((glyph) => glyph.cluster);
      final first = from + clusters.reduce(math.min);
      final last = ends[clusters.reduce(math.max)]!;
      final sign = text.substring(first, last);
      if (sign.runes.every(isInvisible)) continue;
      if (group.any((glyph) => glyph.glyph == 0)) {
        open = open == null
            ? (first, last)
            : (math.min(open!.$1, first), math.max(open!.$2, last));
        continue;
      }
      finish();
      embedded && !face.font.metrics.isEmbeddable
          ? _gap(first, last)
          : _place(face, group, first, last, rtl: rtl);
    }
    finish();
  }

  void _place(
    FontFace face,
    List<ShapedGlyph> group,
    int from,
    int to, {
    required bool rtl,
  }) {
    final places = [for (var at = from; at < to; at++) ?_places[at]];
    if (places.isEmpty) return;
    final index = places.first.piece;
    final piece = pieces[index];
    final own = runs[index];
    var run = own.lastOrNull;
    if (run == null || run.face != face || run.rtl != rtl) {
      own.add(run = GlyphRun(piece, face, rtl: rtl));
    }
    final left = places.map((place) => place.sign.left).reduce(math.min);
    final scale = piece.span.fontSize / face.font.metrics.unitsPerEm;
    var pen = 0;
    final glyphs = <({int glyph, Offset at})>[];
    for (final glyph in group) {
      glyphs.add((
        glyph: glyph.glyph,
        at: Offset(
          left + (pen + glyph.x) * scale,
          piece.baseline - glyph.y * scale,
        ),
      ));
      pen += glyph.advance;
    }
    run.clusters.add(GlyphCluster(text.substring(from, to), glyphs));
  }

  void _gap(int from, int to) {
    var start = from;
    while (start < to) {
      final index = _places[start]?.piece;
      var end = start + 1;
      while (end < to && (_places[end]?.piece ?? index) == index) {
        end++;
      }
      final sign = text.substring(start, end);
      if (index != null && sign.trim().isNotEmpty) {
        final piece = pieces[index];
        final area = piece.areaOf(start, end);
        if (area != null) {
          gaps.add(GlyphGap(sign, area, baseline: piece.baseline));
        }
      }
      start = end;
    }
  }
}
