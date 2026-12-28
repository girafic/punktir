import 'dart:ui';

import 'package:flutter/widgets.dart' show StringCharacters;

import '../geometry/combine.dart';
import '../geometry/edge.dart';
import '../geometry/stroke_outline.dart';
import '../l10n/l10n.dart';
import '../model/paint_source.dart';
import '../model/path_data.dart';
import '../model/shape.dart';
import '../render/font_files.dart';
import '../render/glyph_layout.dart';
import '../render/shape_geometry.dart';
import '../render/simple_shaper.dart';
import '../render/text_layout.dart';
import 'fallback_fonts.dart';
import 'outline.dart';

/// Outline of text, the way `TextPaths` in Penpot puts it together from
/// characters, lines and the dots of a list.
///
/// `dart:ui` tells where every character is, but not what it looks like. That
/// comes from the font file.

/// Why [shape] has no outline, otherwise `null`. Emoji among other characters
/// are no reason, they are left out as in Penpot.
String? textOutlineBlocker(Shape shape) {
  var isPlain = true;
  for (final paragraph in shape.text.paragraphs) {
    for (final span in paragraph.spans) {
      if (span.text.trim().isEmpty) continue;
      final font = FontFiles.facesOf(span)?.first?.font;
      if (font == null) {
        return tr('the file of the font “{0}” is missing', [span.fontFamily]);
      }
      isPlain =
          isPlain &&
          span.text.runes.every(
            (rune) =>
                isInvisible(rune) ||
                font.glyphOf(rune) != null && font.canPlace(rune),
          );
    }
  }
  if (isPlain) return null;
  final layout = GlyphLayout.of(TextLayout.build(shape));
  final gap =
      layout.gaps.where((gap) => !gap.isEmoji).firstOrNull ??
      (layout.runs.isEmpty ? layout.gaps.firstOrNull : null);
  return gap == null
      ? null
      : tr('“{0}” has no outline', [gap.text.trim().characters.first]);
}

/// Whether the outline of [shape] lacks emoji, they only exist as pictures.
bool losesEmoji(Shape shape) =>
    shape.type == ShapeType.text &&
    shape.text.paragraphs.any(
      (paragraph) =>
          paragraph.spans.any((span) => FallbackFonts.hasEmoji(span.text)),
    ) &&
    GlyphLayout.of(TextLayout.build(shape)).gaps.isNotEmpty;

/// Area of all characters of [shape] in its own coordinates, so before
/// `Shape.matrix`.
PathData textOutlineOf(Shape shape) => pathOfLoops(
  unite([
    for (final sign in _signsOf(shape)) Outline(sign.place(sign.form.fill)),
  ]),
);

/// Area of [stroke] on the characters of [shape]. For text it is always solid,
/// as on the canvas.
PathData textStrokeAreaOf(Shape shape, StrokeSpec stroke) {
  final isCentered = stroke.alignment == StrokeAlignment.center;
  final width = stroke.width * (isCentered ? 1 : 2);
  final join = strokeJoinOf(shape);
  final signs = _signsOf(shape);

  // The same characters occur often and only need to be calculated once each.
  final lines = <_Form, List<List<Edge>>>{};
  List<List<Edge>> lineOf(_Form form) =>
      lines[form] ??= form.line(width, join: join);
  final alone = <_Form, List<List<Edge>>>{};

  List<List<Edge>> cut(List<List<Edge>> line, List<List<Edge>> letters) =>
      isCentered
      ? line
      : combineOutlines(
          [Outline(line), Outline(letters)],
          stroke.alignment == StrokeAlignment.inner
              ? BoolKind.intersection
              : BoolKind.difference,
        );

  return pathOfLoops([
    for (final group in touching([
      for (final sign in signs)
        boxOf(Outline(lineOf(sign.form)))?.shift(sign.at),
    ]))
      if ([for (final i in group) signs[i]] case final near)
        if (near case [final sign])
          ...sign.place(
            alone[sign.form] ??= cut(lineOf(sign.form), sign.form.fill),
          )
        else
          ...cut(
            unite([
              for (final sign in near) Outline(sign.place(lineOf(sign.form))),
            ]),
            unite([
              for (final sign in near) Outline(sign.place(sign.form.fill)),
            ]),
          ),
  ]);
}

/// Character in one size, before it moves to its place.
class _Form {
  _Form(this.path, {this.growth = 0});

  final PathData path;

  /// Synthetic bold: the character grows by this much in total.
  final double growth;

  late final List<List<Edge>> fill = unite([
    Outline(loopsOf(path)),
    if (growth > 0) Outline(line(0)),
  ]);

  List<List<Edge>> line(double width, {StrokeJoin join = StrokeJoin.miter}) =>
      unite([
        for (final contour in contoursOf(path))
          ...strokeOutline(contour, width + growth, join: join),
      ]);
}

class _Sign {
  const _Sign(this.form, this.at);

  final _Form form;
  final Offset at;

  List<List<Edge>> place(List<List<Edge>> loops) => [
    for (final loop in loops)
      [for (final edge in loop) edge.map((p) => p + at)],
  ];
}

/// Everything [shape] draws, without spaces.
List<_Sign> _signsOf(Shape shape) {
  final layout = TextLayout.build(shape);
  final origin = shape.selrect.topLeft;
  final signs = <_Sign>[];
  final forms = <(FontFace, int, double), _Form>{};
  _Line? line;
  void finishLine() {
    if (line case final done?) signs.add(done.sign(origin));
    line = null;
  }

  for (final piece in layout.fragments) {
    final face = FontFiles.facesOf(piece.span)?.first;
    if (face == null) continue;
    if (line == null || !line!.extend(piece)) {
      finishLine();
      line = _Line.under(piece, face);
    }
  }
  finishLine();
  for (final run in GlyphLayout.of(layout).runs) {
    final size = run.piece.span.fontSize;
    for (final cluster in run.clusters) {
      for (final (:glyph, :at) in cluster.glyphs) {
        final form = forms[(run.face, glyph, size)] ??= _formOf(
          run.face,
          glyph,
          size,
        );
        if (!form.path.isEmpty) signs.add(_Sign(form, origin + at));
      }
    }
  }
  for (final marker in layout.markers) {
    signs.add(
      _Sign(
        _Form(pathOfLoops(circleOutline(Offset.zero, marker.radius).loops)),
        origin + marker.center,
      ),
    );
  }
  return signs;
}

_Form _formOf(FontFace face, int glyph, double size) {
  final scale = size / face.font.metrics.unitsPerEm;
  return _Form(
    PathData([
      for (final segment in face.font.outlines[glyph])
        segment.map(
          (p) => Offset((p.dx + p.dy * face.lean) * scale, -p.dy * scale),
        ),
    ]),
    growth: face.growthAt(size),
  );
}

/// Underline or strike-through, which can run across several pieces.
class _Line {
  _Line._(this.first, this.right, this.metrics);

  static _Line? under(TextFragment piece, FontFace face) =>
      piece.span.decoration == 'none'
      ? null
      : _Line._(
          piece,
          piece.right,
          piece.span.decoration == 'line-through'
              ? face.font.metrics.strikeout
              : face.font.metrics.underline,
        );

  final TextFragment first;
  final ({double middle, double thickness}) metrics;
  double right;

  /// In justified text every word is a piece of its own, the line goes through.
  bool extend(TextFragment piece) {
    if (!identical(piece.span, first.span) ||
        piece.baseline != first.baseline ||
        piece.right < right) {
      return false;
    }
    right = piece.right;
    return true;
  }

  _Sign sign(Offset origin) {
    final size = first.span.fontSize;
    final width = right - first.left;
    final height = metrics.thickness * size;
    return _Sign(
      _Form(
        PathData([
          const PathSegment.move(0, 0),
          PathSegment.line(width, 0),
          PathSegment.line(width, height),
          PathSegment.line(0, height),
          const PathSegment.close(),
        ]),
      ),
      origin +
          Offset(
            first.left,
            first.lineBaseline + metrics.middle * size - height / 2,
          ),
    );
  }
}
