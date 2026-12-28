import 'dart:convert';
import 'dart:math' as math;
import 'dart:ui';

import 'package:archive/archive.dart';
import 'package:flutter/foundation.dart';
import 'package:image/image.dart' as img;

import '../editor/svg_import.dart';
import '../format/json_utils.dart';
import '../l10n/l10n.dart';
import '../model/document.dart';
import '../model/shape.dart';
import '../pdf/pdf_image.dart';
import '../pdf/svg_to_pdf.dart';
import '../render/canvas_renderer.dart';
import '../render/png_export.dart';
import '../render/shape_painter.dart';
import '../render/svg_markup.dart';
import 'embedded_fonts.dart';
import 'media_url.dart';
import 'svg_export.dart';
import 'web_fonts.dart';

/// Setting of an export, the way it is on the shape.
extension type const ExportSpec(Json json) {
  static const ExportSpec initial = ExportSpec({
    'type': 'png',
    'suffix': '',
    'scale': 1,
  });

  /// The same as in Penpot.
  static const Map<String, String> formats = {
    'png': 'PNG',
    'jpeg': 'JPEG',
    'webp': 'WEBP',
    'svg': 'SVG',
    'pdf': 'PDF',
  };

  static List<ExportSpec> of(Shape shape) => [
    for (final json in asJsonList(shape.json['exports'])) ExportSpec(json),
  ];

  String get type => json['type'] as String? ?? 'png';
  String get suffix => json['suffix'] as String? ?? '';
  double get scale => doubleOr(json['scale'], 1);

  bool get isSupported => formats.containsKey(type);
  bool get hasScale => type != 'svg' && type != 'pdf';
  String get label => formats[type] ?? type.toUpperCase();
  String get extension => type == 'jpeg' ? 'jpg' : type;

  ExportSpec patched(Json patch) => ExportSpec({...json, ...patch});
}

/// Page the way it is exported: if “Show in exports” is off, the fill of
/// [shape] is left out. It is never hidden here.
PenpotPage pageForExport(PenpotPage page, Shape shape) {
  final hidesFill = shape.json['hideFillOnExport'] == true;
  if (!hidesFill && !shape.hidden) return page;
  return page.withShapes({
    shape.id: shape.patched({
      'hidden': false,
      if (hidesFill) 'fills': const <Object>[],
    }),
  });
}

/// Content of a file for [shape].
Future<Uint8List> exportShape(
  PenpotDocument document,
  PenpotPage page,
  Shape shape,
  ExportSpec spec, {
  required CanvasRenderer renderer,
}) async {
  final shown = pageForExport(page, shape);
  final target = shown[shape.id]!;
  switch (spec.type) {
    case 'svg':
      return utf8.encode(
        SvgExport(
          shown,
          imageUrl: (id) => mediaUrl(document, id, embed: true),
        ).write([target]),
      );
    case 'pdf':
      return exportPdf(
        document,
        page,
        [shape],
        title: shape.name,
        renderer: renderer,
      );
  }
  final area = ShapePainter.boundsForExport(shown, target);
  if (spec.type == 'png') {
    return renderer.renderPng(
      shown,
      area,
      shapeId: target.id,
      scale: spec.scale,
    );
  }
  final isJpeg = spec.type == 'jpeg';
  final pixels = await renderer.renderPixels(
    shown,
    area,
    shapeId: target.id,
    scale: spec.scale,
    // JPEG has no transparency.
    background: isJpeg ? const Color(0xFFFFFFFF) : null,
  );
  return compute(isJpeg ? _jpegOf : _webpOf, pixels);
}

img.Image _imageOf(Pixels pixels) => img.Image.fromBytes(
  width: pixels.width,
  height: pixels.height,
  bytes: pixels.rgba.buffer,
  bytesOffset: pixels.rgba.offsetInBytes,
  numChannels: 4,
);

Uint8List _jpegOf(Pixels pixels) =>
    img.encodeJpg(_imageOf(pixels), quality: 92);

/// Lossless: Penpot takes the highest quality, and this makes areas and text
/// smallest.
Uint8List _webpOf(Pixels pixels) =>
    img.encodeWebP(_imageOf(pixels), exact: false);

/// Writes [shapes] into a PDF, each on a page of its own. Fills, lines and text
/// stay sharp, only shadows and blurred things are images.
Future<Uint8List> exportPdf(
  PenpotDocument document,
  PenpotPage page,
  List<Shape> shapes, {
  required String title,
  required CanvasRenderer renderer,
}) async {
  final fonts = await EmbeddedFonts.load();
  final parts = PdfParts(
    fonts,
    vectors: {
      for (final shape in visibleIn(page, shapes))
        if (shape.type == ShapeType.svgRaw)
          shape.id: ?await _vectorsOf(page, shape),
    },
  );
  final media = <String>{};
  final pages = <String>[];
  for (final shape in shapes) {
    final shown = pageForExport(page, shape);
    pages.add(
      SvgExport(
        shown,
        pdf: parts,
        imageUrl: (id) {
          media.add(id);
          return 'media:$id';
        },
      ).write([shown[shape.id]!]),
    );
  }
  final images = <String, PdfImage>{
    for (final MapEntry(:key, :value) in parts.rasters.entries)
      key: await _draw(value, renderer),
  };
  for (final id in media) {
    final bytes = document.entries[document.mediaToObject[id]];
    if (bytes == null) continue;
    final jpeg = PdfImage.jpeg(bytes);
    if (jpeg != null) {
      images['media:$id'] = jpeg;
    } else if (await Pixels.decode(bytes) case final pixels?) {
      images['media:$id'] = PdfPixels(pixels.rgba, pixels.width, pixels.height);
    }
  }
  return compute(
    writePdf,
    PdfSource(
      title: title,
      created: DateTime.now(),
      pages: pages,
      images: images,
      fonts: fonts.files,
    ),
  );
}

/// Draws [raster] only where there is something to see: embedded SVG is often
/// as large as its whole board and yet only carries one word.
Future<PdfPixels> _draw(Raster raster, CanvasRenderer renderer) async {
  Future<Pixels> render(Rect area, double scale) => renderer.renderPixels(
    raster.page,
    area,
    shapeId: raster.shapeId,
    part: raster.part,
    rootId: raster.rootId,
    scale: scale,
  );
  final whole = raster.area;
  var area = whole;
  final isPicture =
      raster.part == ShapePart.content || raster.part == ShapePart.textGaps;
  if (isPicture && whole.longestSide > 400) {
    final scale = 256 / whole.longestSide;
    final ink = _inkOf(await render(whole, scale));
    if (ink == null) return PdfPixels.empty;
    area = Rect.fromLTRB(
      whole.left + (ink.left - 1) / scale,
      whole.top + (ink.top - 1) / scale,
      whole.left + (ink.right + 1) / scale,
      whole.top + (ink.bottom + 1) / scale,
    ).intersect(whole);
  }
  // Soft shadows need fewer pixels than text. It will never be more than 16
  // million.
  final wanted = switch (raster.part) {
    ShapePart.textGaps => 6.0,
    ShapePart.content || ShapePart.backdrop => 4.0,
    _ when _isCrisp(raster.page[raster.shapeId]) => 4.0,
    _ => 2.0,
  };
  final most = math.sqrt(16e6 / math.max(area.width * area.height, 1));
  final pixels = await render(area, math.min(wanted, most));
  return PdfPixels(
    pixels.rgba,
    pixels.width,
    pixels.height,
    window: Rect.fromLTWH(
      (area.left - whole.left) / whole.width,
      (area.top - whole.top) / whole.height,
      area.width / whole.width,
      area.height / whole.height,
    ),
  );
}

/// Whether a shadow of [shape] has a nearly sharp edge.
bool _isCrisp(Shape? shape) =>
    shape != null && shape.shadows.any((shadow) => shadow.sigma < 2);

/// Smallest area that contains everything colored.
Rect? _inkOf(Pixels pixels) {
  var (left, top, right, bottom) = (pixels.width, pixels.height, 0, 0);
  for (var y = 0; y < pixels.height; y++) {
    for (var x = 0; x < pixels.width; x++) {
      if (pixels.rgba[(y * pixels.width + x) * 4 + 3] == 0) continue;
      left = math.min(left, x);
      top = math.min(top, y);
      right = math.max(right, x + 1);
      bottom = math.max(bottom, y + 1);
    }
  }
  return right == 0
      ? null
      : Rect.fromLTRB(
          left.toDouble(),
          top.toDouble(),
          right.toDouble(),
          bottom.toDouble(),
        );
}

/// Embedded SVG as shapes. `null` if something would be lost or if it contains
/// text, which would look different than on the canvas.
Future<Vectors?> _vectorsOf(PenpotPage page, Shape shape) async {
  final svg = svgMarkup(page, shape);
  if (svg == null ||
      svg.xml.contains(RegExp(r'<(text|image|foreignObject)\b'))) {
    return null;
  }
  try {
    final file = await SvgFile.read(
      svg.xml,
      name: shape.name,
      decode: (_, _) async => null,
    );
    final result = svgShapes(
      file,
      parent: page.root,
      topLeft: Offset.zero,
      fonts: const [],
      addImage: (_) => throw UnsupportedError(tr('Image')),
    );
    if (result.skipped.isNotEmpty || result.onlyInPenpot.isNotEmpty) {
      return null;
    }
    return (
      page: page.withShapes(result.shapes),
      rootId: result.rootId,
      size: file.size,
      clips: svg.clips,
    );
  } on Object {
    return null;
  }
}

/// Packs several files together. Equal names get a number.
Uint8List zipOf(List<(String name, Uint8List bytes)> files) {
  final archive = Archive();
  final taken = <String>{};
  for (final (name, bytes) in files) {
    final dot = name.lastIndexOf('.');
    var unique = name;
    for (var i = 2; !taken.add(unique); i++) {
      unique = '${name.substring(0, dot)}-$i${name.substring(dot)}';
    }
    archive.add(ArchiveFile.bytes(unique, bytes));
  }
  return ZipEncoder().encodeBytes(archive);
}
