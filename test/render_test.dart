import 'dart:io';
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:flutter_test/flutter_test.dart';
import 'package:punktir/format/penpot_package.dart';
import 'package:punktir/model/document.dart';
import 'package:punktir/render/image_store.dart';
import 'package:punktir/render/png_export.dart';
import 'package:punktir/render/shape_painter.dart';

/// Compares single pixels of the demo file with the expected colors and stores
/// the whole picture as build/demo.png.
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  const width = 1200;
  const height = 800;
  late ByteData pixels;

  Future<ui.Image> render(PenpotPage page) {
    final recorder = ui.PictureRecorder();
    final canvas = ui.Canvas(recorder)
      ..drawColor(const ui.Color(0xFFE8E9EA), ui.BlendMode.src)
      ..translate(30, 30);
    final painter = ShapePainter(page, ImageStore(onLoaded: (_) {}));
    for (final id in page.root.children) {
      painter.paint(canvas, page[id]!);
    }
    return recorder.endRecording().toImage(width, height);
  }

  setUpAll(() async {
    final document = PenpotPackage.decode(
      File('assets/demo.penpot').readAsBytesSync(),
    );
    final image = await render(document.pages.first);
    pixels = (await image.toByteData())!;
    final png = (await image.toByteData(format: ui.ImageByteFormat.png))!;
    File('build/demo.png')
      ..parent.createSync(recursive: true)
      ..writeAsBytesSync(png.buffer.asUint8List());
  });

  void expectPixel(double x, double y, int rgb, String what) {
    final offset = ((y + 30).round() * width + (x + 30).round()) * 4;
    final actual = [for (var i = 0; i < 3; i++) pixels.getUint8(offset + i)];
    final expected = [rgb >> 16 & 0xFF, rgb >> 8 & 0xFF, rgb & 0xFF];
    for (var i = 0; i < 3; i++) {
      expect(
        actual[i],
        closeTo(expected[i], 4),
        reason: '$what at $x,$y: $actual instead of $expected',
      );
    }
  }

  test('fills and radii', () {
    expectPixel(92, 132, 0x6911D4, 'Fill');
    expectPixel(33, 89, 0x6911D4, 'square corner');
    expectPixel(34, 174, 0xFFFFFF, 'round corner');
    expectPixel(536, 252, 0xD09AC5, 'two fills');
  });

  test('mask, blend mode and group opacity', () {
    expectPixel(60, 368, 0x1345AA, 'mask left');
    expectPixel(120, 368, 0x77E1F3, 'mask right');
    expectPixel(34, 330, 0xFFFFFF, 'outside the mask');
    expectPixel(240, 368, 0x0E5F06, 'multiply');
    expectPixel(490, 368, 0x8C8C8D, 'Group A');
    expectPixel(530, 368, 0xFF99BB, 'Group B covers A');
  });

  test('strokes inside and outside', () {
    expectPixel(744, 128, 0xC80857, 'inner');
    expectPixel(737, 128, 0xFFFFFF, 'before the inner stroke');
    expectPixel(992, 128, 0x1345AA, 'outside');
    expectPixel(1000, 128, 0xEEF0F2, 'behind the outer stroke');
  });

  test('PNG of a layer at twice the size with a transparent margin', () async {
    final document = PenpotPackage.decode(
      File('assets/demo.penpot').readAsBytesSync(),
    );
    final page = document.pages.first;
    final box = page.objects.values.firstWhere((s) => s.name == 'Corner radii');
    final png = await renderPng(
      page,
      ShapePainter.boundsForExport(page, box),
      ImageStore(onLoaded: (_) {}),
      shapeId: box.id,
      scale: 2,
    );
    final codec = await ui.instantiateImageCodec(png);
    final image = (await codec.getNextFrame()).image;
    expect(image.width, (box.bounds.width * 2).ceil());
    expect(image.height, (box.bounds.height * 2).ceil());
    final data = (await image.toByteData())!;
    int alpha(int x, int y) => data.getUint8((y * image.width + x) * 4 + 3);
    expect(alpha(image.width ~/ 2, image.height ~/ 2), 255);
    expect(alpha(1, image.height - 2), 0, reason: 'round corner bottom left');
  });

  test('a rotated board clips its children', () {
    expectPixel(1000, 515, 0xE1D2F5, 'outside of it');
    expectPixel(940, 560, 0xA977D1, 'inside of it');
  });
}
