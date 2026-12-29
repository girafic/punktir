import 'dart:io';
import 'dart:ui' as ui;

import 'package:flutter/rendering.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:punktir/editor/editor_controller.dart';
import 'package:punktir/format/penpot_package.dart';
import 'package:punktir/main.dart';
import 'package:punktir/render/camera.dart';
import 'package:punktir/ui/viewport.dart';

import 'fonts.dart';

void main() {
  const frame = Key('Image');
  testWidgets('pictures of the large file', (tester) async {
    tester.view
      ..physicalSize = const Size(2560, 1600)
      ..devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    await tester.runAsync(loadFonts);
    Future<void> shoot(String name) async {
      final boundary = tester.renderObject<RenderRepaintBoundary>(
        find.byKey(frame),
      );
      await tester.runAsync(() async {
        final image = await boundary.toImage();
        final data = await image.toByteData(format: ui.ImageByteFormat.png);
        File('build/live/$name.png')
          ..createSync(recursive: true)
          ..writeAsBytesSync(data!.buffer.asUint8List());
      });
    }

    for (final (file, views) in [
      ('build/small.penpot', [0, 1, 2]),
      ('build/big.penpot', [-1]),
    ]) {
      final controller = EditorController()
        ..open(PenpotPackage.decode(File(file).readAsBytesSync()));
      await tester.pumpWidget(
        RepaintBoundary(
          key: frame,
          child: EditorApp(key: UniqueKey(), controller: controller),
        ),
      );
      await tester.pump(const Duration(seconds: 1));
      for (final view in views) {
        if (view >= 0) {
          controller.camera.value = Camera(
            zoom: 0.62,
            pan: Offset(30.0 - view * 4 * 880 * 0.62, 60),
          );
        }
        for (var i = 0; i < 40; i++) {
          await tester.runAsync(
            () => Future<void>.delayed(const Duration(milliseconds: 50)),
          );
          await tester.pump(const Duration(milliseconds: 50));
        }
        await shoot('stress-$view');
      }
      await tester.pumpWidget(const SizedBox());
      controller.dispose();
    }
  }, timeout: const Timeout(Duration(minutes: 15)));
}
