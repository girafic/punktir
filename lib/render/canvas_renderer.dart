import 'package:flutter/foundation.dart';
import 'package:flutter/widgets.dart';

import '../model/document.dart';
import 'camera.dart';
import 'png_export.dart';
import 'shape_painter.dart';

/// Seam between editor and drawing surface.
///
/// The editor only knows this interface. A later Rust version provides a
/// `Texture` widget here instead of a `CustomPaint`, the rest stays the same.
abstract class CanvasRenderer {
  void attach(PenpotDocument document);

  /// [skipId] is not drawn, the text editor is there at the moment.
  Widget buildView({
    required PenpotPage page,
    required ValueListenable<Camera> camera,
    String? skipId,
  });

  /// Only the board [boardId], its corner is at the top left. What sticks out,
  /// a shadow for example, is not cut off.
  Widget buildBoard({
    required PenpotPage page,
    required String boardId,
    required double zoom,
  });

  /// [area] as PNG with [scale] pixels per unit. With [shapeId] only this shape
  /// on a transparent background, otherwise the whole page.
  Future<Uint8List> renderPng(
    PenpotPage page,
    Rect area, {
    String? shapeId,
    required double scale,
  });

  /// The same as pixels, only a part of the shape if requested. For
  /// [ShapePart.backdrop], [rootId] is the shape in which it is when drawing.
  Future<Pixels> renderPixels(
    PenpotPage page,
    Rect area, {
    required String shapeId,
    required double scale,
    Color? background,
    ShapePart part = ShapePart.all,
    String? rootId,
  });

  /// Gives pictures back until something is shown again. With [images], the
  /// decoded ones of the file go too and are read again later.
  void release({bool images = false});

  /// Keeps only what is needed for the visible part.
  void trim();

  void dispose();
}
