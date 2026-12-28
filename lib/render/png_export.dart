import 'dart:typed_data';
import 'dart:ui' as ui;

import '../model/document.dart';
import '../model/shape.dart';
import 'image_store.dart';
import 'shape_painter.dart';

/// Longest edge of a PNG. Above that, many graphics chips reject the texture.
const double kMaxPngSide = 8192;

/// Image in single pixels: red, green, blue and opacity.
class Pixels {
  const Pixels(this.rgba, this.width, this.height);

  /// Colors independent of the opacity, not multiplied by it.
  static Future<Pixels> of(ui.Image image) async {
    final data = await image.toByteData(
      format: ui.ImageByteFormat.rawStraightRgba,
    );
    return Pixels(Uint8List.sublistView(data!), image.width, image.height);
  }

  /// Decodes [bytes], at most [longest] pixels long. `null` if that is no
  /// readable image.
  static Future<Pixels?> decode(Uint8List bytes, {int longest = 4096}) async {
    try {
      final buffer = await ui.ImmutableBuffer.fromUint8List(bytes);
      final codec = await ui.instantiateImageCodecWithSize(
        buffer,
        getTargetSize: (width, height) => width <= longest && height <= longest
            ? const ui.TargetImageSize()
            : width >= height
            ? ui.TargetImageSize(width: longest)
            : ui.TargetImageSize(height: longest),
      );
      final image = (await codec.getNextFrame()).image;
      codec.dispose();
      try {
        return await of(image);
      } finally {
        image.dispose();
      }
    } on Object {
      return null;
    }
  }

  final Uint8List rgba;
  final int width;
  final int height;
}

/// Draws [area] of a page as PNG, without [shapeId] all boards.
Future<Uint8List> renderPng(
  PenpotPage page,
  ui.Rect area,
  ImageStore images, {
  String? shapeId,
  double scale = 1,
  ui.Color? background,
}) => _render(
  page,
  area,
  images,
  shapeId: shapeId,
  scale: scale,
  background: background,
  read: (image) async {
    final data = await image.toByteData(format: ui.ImageByteFormat.png);
    return data!.buffer.asUint8List(data.offsetInBytes, data.lengthInBytes);
  },
);

/// Like [renderPng], but as pixels and, if requested, only a part of the shape.
/// For [ShapePart.backdrop], [rootId] names the shape that is drawn as a whole.
Future<Pixels> renderPixels(
  PenpotPage page,
  ui.Rect area,
  ImageStore images, {
  required String shapeId,
  double scale = 1,
  ui.Color? background,
  ShapePart part = ShapePart.all,
  String? rootId,
}) => _render(
  page,
  area,
  images,
  shapeId: shapeId,
  scale: scale,
  background: background,
  part: part,
  rootId: rootId,
  read: Pixels.of,
);

/// Unlike on the canvas, no image may be missing here: a trial run shows which
/// ones are needed, and only when they are loaded does the drawing start.
Future<T> _render<T>(
  PenpotPage page,
  ui.Rect area,
  ImageStore images, {
  required Future<T> Function(ui.Image image) read,
  String? shapeId,
  double scale = 1,
  ui.Color? background,
  ShapePart part = ShapePart.all,
  String? rootId,
}) async {
  final longest = area.longestSide * scale;
  final factor = longest > kMaxPngSide ? scale * kMaxPngSide / longest : scale;
  final width = _pixels(area.width * factor);
  final height = _pixels(area.height * factor);

  (ui.Picture, Set<String>) record() =>
      _record(page, area, images, shapeId, factor, background, part, rootId);
  final (rehearsal, used) = record();
  rehearsal.dispose();
  await images.load(used);

  final (picture, _) = record();
  try {
    final image = await picture.toImage(width, height);
    try {
      return await read(image);
    } finally {
      image.dispose();
    }
  } finally {
    picture.dispose();
  }
}

/// Partly covered pixels count completely, rounding leftovers from the
/// calculation do not.
int _pixels(double length) {
  final pixels = (length - 0.01).ceil();
  return pixels < 1 ? 1 : pixels;
}

(ui.Picture, Set<String>) _record(
  PenpotPage page,
  ui.Rect area,
  ImageStore images,
  String? shapeId,
  double scale,
  ui.Color? background,
  ShapePart part,
  String? rootId,
) {
  final recorder = ui.PictureRecorder();
  final canvas = ui.Canvas(recorder);
  if (background != null) canvas.drawColor(background, ui.BlendMode.src);
  canvas
    ..scale(scale)
    ..translate(-area.left, -area.top);
  final used = <String>{};
  final below = <Shape>[];
  for (final id in shapeId == null ? page.root.children : [shapeId]) {
    final shape = page[id];
    if (shape == null) continue;
    final painter = ShapePainter(
      page,
      images,
      below: [...below],
      ground: background,
    );
    if (page[rootId ?? ''] case final root? when part == ShapePart.backdrop) {
      painter.paintBackdropOf(canvas, shape, root: root);
    } else {
      painter.paintPart(canvas, shape, part);
    }
    used.addAll(painter.usedImages);
    below.add(shape);
  }
  return (recorder.endRecording(), used);
}
