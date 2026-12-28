import 'dart:io';
import 'dart:ui' as ui;

import 'package:flutter/foundation.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:punktir/editor/editor_controller.dart';
import 'package:punktir/format/json_utils.dart';
import 'package:punktir/format/penpot_package.dart';
import 'package:punktir/main.dart';
import 'package:punktir/model/shape.dart';
import 'package:punktir/platform/desktop_window.dart';
import 'package:punktir/platform/documents.dart';
import 'package:punktir/platform/settings.dart';
import 'package:punktir/render/camera.dart';
import 'package:punktir/ui/viewport.dart';

import 'fonts.dart';

/// Takes the pictures for the README and stores them under `build/shots/`. The
/// file in them comes from `tool/make_sample.py`.
void main() {
  const frame = Key('Image');

  Future<EditorController> start(
    WidgetTester tester,
    Size size, {
    ThemeChoice theme = ThemeChoice.dark,
  }) async {
    tester.view
      ..physicalSize = size * 2
      ..devicePixelRatio = 2;
    addTearDown(tester.view.reset);
    final messenger = tester.binding.defaultBinaryMessenger;
    for (final channel in [DesktopWindow.channel, Documents.channel]) {
      messenger.setMockMethodCallHandler(channel, (_) async => null);
      addTearDown(() => messenger.setMockMethodCallHandler(channel, null));
    }
    final settings = AppSettings()..theme = theme;
    addTearDown(settings.dispose);
    final controller = EditorController()
      ..open(
        PenpotPackage.decode(File('test/sample.penpot').readAsBytesSync()),
      );
    addTearDown(controller.dispose);
    await tester.runAsync(loadFonts);
    await tester.pumpWidget(
      RepaintBoundary(
        key: frame,
        child: EditorApp(controller: controller, settings: settings),
      ),
    );
    await tester.pumpAndSettle();
    return controller;
  }

  /// Selects the first layer with this name, from the top, on the board.
  void select(EditorController editor, String name, {required String on}) {
    final shapes = editor.page!.objects.values;
    final board = shapes.firstWhere(
      (shape) => shape.name == on && shape.parentId == kRootId,
    );
    final found = [
      for (final shape in shapes)
        if (shape.name == name && shape.bounds.overlaps(board.bounds)) shape,
    ]..sort((a, b) => a.bounds.top.compareTo(b.bounds.top));
    editor.select([found.first.id]);
  }

  // The boards “Week”, “Today” and “Details” are beside each other.
  const all = Rect.fromLTWH(0, -40, 1285, 852);
  const two = Rect.fromLTWH(455, -40, 830, 852);

  /// Shows this part of the page, once the selection has settled.
  Future<void> show(
    WidgetTester tester,
    EditorController editor,
    Rect part,
  ) async {
    await tester.pumpAndSettle();
    editor.camera.value = Camera.fit(
      part,
      tester.getSize(find.byType(EditorViewport)),
    );
    await tester.pumpAndSettle();
  }

  Future<void> shoot(WidgetTester tester, String name) async {
    // Icons and images load in real time.
    for (var i = 0; i < 4; i++) {
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 150)),
      );
      await tester.pump(const Duration(milliseconds: 200));
    }
    final boundary = tester.renderObject<RenderRepaintBoundary>(
      find.byKey(frame),
    );
    await tester.runAsync(() async {
      final image = await boundary.toImage(pixelRatio: 2);
      final data = await image.toByteData(format: ui.ImageByteFormat.png);
      File('build/shots/$name.png')
        ..createSync(recursive: true)
        ..writeAsBytesSync(data!.buffer.asUint8List());
    });
  }

  final onMac = TargetPlatformVariant.only(TargetPlatform.macOS);

  testWidgets('the editor on the desktop', (tester) async {
    final editor = await start(tester, const Size(1440, 900));
    select(editor, 'Plant card', on: 'Today');
    await show(tester, editor, two);
    await shoot(tester, 'readme-editor');
  }, variant: onMac);

  testWidgets('the links of a prototype', (tester) async {
    final editor = await start(tester, const Size(1440, 900));
    await tester.tap(find.text('PROTOTYPE'));
    select(editor, 'Next up', on: 'Today');
    await show(tester, editor, all);
    await shoot(tester, 'readme-prototype');
  }, variant: onMac);

  testWidgets('the iPad with its touch bar', (tester) async {
    final editor = await start(
      tester,
      const Size(1210, 834),
      theme: ThemeChoice.light,
    );
    select(editor, 'Facts', on: 'Details');
    await show(tester, editor, two);
    await shoot(tester, 'readme-ipad');
  }, variant: TargetPlatformVariant.only(TargetPlatform.iOS));
}
