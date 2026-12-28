import 'dart:io';
import 'dart:math' as math;
import 'dart:ui' as ui;

import 'package:flutter/gestures.dart';
import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:punktir/editor/editor_controller.dart';
import 'package:punktir/editor/image_crop.dart';
import 'package:punktir/editor/resize.dart';
import 'package:punktir/editor/shape_factory.dart';
import 'package:punktir/format/document_edit.dart';
import 'package:punktir/format/json_utils.dart';
import 'package:punktir/format/penpot_package.dart';
import 'package:punktir/main.dart';
import 'package:punktir/model/paint_source.dart';
import 'package:punktir/model/shape.dart';
import 'package:punktir/render/camera.dart';
import 'package:punktir/spec/css.dart';
import 'package:punktir/ui/crop_overlay.dart';
import 'package:punktir/ui/viewport.dart';

Future<Uint8List> _picture(int width, int height) async {
  final recorder = ui.PictureRecorder();
  ui.Canvas(recorder).drawRect(
    Rect.fromLTWH(0, 0, width.toDouble(), height.toDouble()),
    Paint()..color = const Color(0xFF3366CC),
  );
  final image = await recorder.endRecording().toImage(width, height);
  final data = await image.toByteData(format: ui.ImageByteFormat.png);
  return data!.buffer.asUint8List();
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late EditorController editor;

  ImageAsset asset({int width = 200, int height = 100, Uint8List? bytes}) =>
      ImageAsset(
        name: 'Image',
        bytes:
            bytes ??
            Uint8List.fromList([0x89, 0x50, 0x4E, 0x47, 13, 10, 26, 10]),
        mimeType: 'image/png',
        width: width,
        height: height,
      );

  Shape now() => editor.selectedShapes.single;
  Json? transform() =>
      asJson(asJson(now().rawFills.first['fillImage'])!['transform']);

  void near(Rect a, Rect b) {
    for (final (x, y) in [
      (a.left, b.left),
      (a.top, b.top),
      (a.right, b.right),
      (a.bottom, b.bottom),
    ]) {
      expect(x, closeTo(y, 1e-6), reason: '$a instead of $b');
    }
  }

  /// Image of 200 by 100 in its original size, top left at 0, 0.
  void insert() {
    editor.insertImages([asset()], const Offset(100, 50));
    near(now().selrect, const Rect.fromLTWH(0, 0, 200, 100));
  }

  void drag(void Function(ImageCropper crop) move) {
    editor.crop.begin();
    move(editor.crop);
    editor.crop.commit();
  }

  group('Cropping images', () {
    setUp(() {
      editor = EditorController()..open(blankDocument('Test', newId));
      insert();
      editor.crop.start(now().id);
    });
    tearDown(() => editor.dispose());

    test('at the frame: the image stays in place', () {
      drag((crop) {
        crop.dragFrame(ResizeHandle.left, const Offset(50, 0));
      });
      near(now().selrect, const Rect.fromLTWH(50, 0, 150, 100));
      near(editor.crop.image!.rect, const Rect.fromLTWH(0, 0, 200, 100));
      final t = transform()!;
      expect(t.keys, unorderedEquals(['x', 'y', 'width', 'height']));
      expect(t['x'], closeTo(-50 / 150, 1e-9));
      expect(t['width'], closeTo(200 / 150, 1e-9));
      expect(t['height'], closeTo(1, 1e-9));

      // It does not go further than the edge of the image.
      drag((crop) {
        crop.dragFrame(ResizeHandle.topLeft, const Offset(-300, -300));
      });
      near(now().selrect, const Rect.fromLTWH(0, 0, 200, 100));
      expect(transform(), isNull);

      editor.undo();
      near(now().selrect, const Rect.fromLTWH(50, 0, 150, 100));
      editor.undo();
      near(now().selrect, const Rect.fromLTWH(0, 0, 200, 100));
      expect(transform(), isNull);
      expect(editor.crop.isActive, isTrue);
    });

    test('moving and scaling leave no gap', () {
      drag((crop) {
        crop.dragFrame(ResizeHandle.right, const Offset(-100, 0));
      });
      near(now().selrect, const Rect.fromLTWH(0, 0, 100, 100));
      drag((crop) => crop.pan(const Offset(-30, 20)));
      near(editor.crop.image!.rect, const Rect.fromLTWH(-30, 0, 200, 100));
      drag((crop) => crop.pan(const Offset(-900, 0)));
      near(editor.crop.image!.rect, const Rect.fromLTWH(-100, 0, 200, 100));

      drag((crop) {
        crop.scale(ResizeHandle.topLeft, const Offset(-200, -100));
      });
      near(editor.crop.image!.rect, const Rect.fromLTWH(-300, -100, 400, 200));
      drag((crop) {
        crop.scale(ResizeHandle.topLeft, const Offset(900, 450));
      });
      near(editor.crop.image!.rect, const Rect.fromLTWH(-100, 0, 200, 100));
      near(now().selrect, const Rect.fromLTWH(0, 0, 100, 100));
    });

    test('rotated shapes: the calculation follows their axes', () {
      editor
        ..rotateEach(90)
        ..crop.start(now().id);
      drag((crop) {
        // Down on the page is to the right in the shape.
        crop.dragFrame(ResizeHandle.left, const Offset(0, 50));
      });
      expect(now().selrect.width, closeTo(150, 1e-6));
      expect(now().selrect.height, closeTo(100, 1e-6));
      expect(transform()!['x'], closeTo(-50 / 150, 1e-6));
      // The right edge is at the bottom on the page and stays there.
      expect(now().bounds.bottom, closeTo(150, 1e-6));
      expect(now().bounds.top, closeTo(0, 1e-6));
    });

    test('arrow keys move the image, several presses are one step', () {
      drag((crop) {
        crop.dragFrame(ResizeHandle.right, const Offset(-100, 0));
      });
      final before = transform();
      editor.crop
        ..nudge(const Offset(-1, 0))
        ..nudge(const Offset(-10, 0));
      near(editor.crop.image!.rect, const Rect.fromLTWH(-11, 0, 200, 100));
      editor.undo();
      expect('${transform()}', '$before');
    });

    test(
      'survives saving and resizing, and can be reset',
      () async {
        drag((crop) {
          crop.dragFrame(ResizeHandle.bottomRight, const Offset(-100, -50));
        });
        final document = PenpotPackage.decode(
          await PenpotPackage.write(editor.document!),
        );
        final stored = document.pages.first.objects[now().id]!;
        final image = PaintSource.parse(stored.rawFills.first, 'fill')!.image!;
        near(
          image.targetIn(stored.selrect),
          const Rect.fromLTWH(0, 0, 200, 100),
        );
        expect(image.keepAspectRatio, isTrue);
        expect(ImageCropper.isCropped(now()), isTrue);
        editor.crop.reset(now());
        expect(transform(), isNull);
        expect(ImageCropper.isCropped(now()), isFalse);
        near(now().selrect, const Rect.fromLTWH(0, 0, 100, 50));
      },
    );

    test('ends with the selection, the tool and locked shapes', () {
      expect(editor.crop.isActive, isTrue);
      editor.select([]);
      expect(editor.crop.isActive, isFalse);
      final id = editor.page!.root.children.single;
      editor
        ..select([id])
        ..enterSelection();
      expect(editor.crop.isActive, isTrue);
      editor.tool = EditorTool.rect;
      expect(editor.crop.isActive, isFalse);
      editor
        ..tool = EditorTool.select
        ..select([id])
        ..crop.start(id)
        ..undo();
      expect(editor.crop.isActive, isFalse);
    });

    test('CSS names position and size of the image', () {
      final writer = CssWriter(editor.page!, imageUrl: (_) => 'image.png');
      String css() =>
          writer.paint(now().rawFills.first, 'fill', now().selrect.size)!;
      expect(css(), 'url("image.png") center / cover no-repeat');
      drag((crop) {
        crop.dragFrame(ResizeHandle.right, const Offset(-100, 0));
      });
      expect(css(), 'url("image.png") 0% 0% / 200% 100% no-repeat');
      drag((crop) => crop.pan(const Offset(-25, 0)));
      expect(css(), 'url("image.png") 25% 0% / 200% 100% no-repeat');
    });
  });

  testWidgets('cropping with the mouse', (tester) async {
    tester.view
      ..physicalSize = const Size(1400, 900)
      ..devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    editor = EditorController();
    addTearDown(editor.dispose);
    editor.open(
      PenpotPackage.decode(File('assets/demo.penpot').readAsBytesSync()),
    );
    await tester.pumpWidget(EditorApp(controller: editor));
    final bytes = (await tester.runAsync(() => _picture(400, 200)))!;
    editor.insertImages([
      asset(width: 400, height: 200, bytes: bytes),
    ], const Offset(-1000, -1000));
    final id = now().id;
    final origin = tester.getTopLeft(find.byType(EditorViewport));
    final view = tester.getSize(find.byType(EditorViewport));
    editor.camera.value = Camera.fit(now().bounds.inflate(100), view);
    await tester.pumpAndSettle();
    Offset at(double x, double y) =>
        origin + editor.camera.value.toScreen(Offset(-1200 + x, -1100 + y));

    await tester.tapAt(at(200, 60), kind: PointerDeviceKind.mouse);
    await tester.pump(const Duration(milliseconds: 80));
    await tester.tapAt(at(200, 60), kind: PointerDeviceKind.mouse);
    await tester.pumpAndSettle();
    expect(editor.crop.isActive, isTrue);
    expect(find.byType(CropOverlay), findsOneWidget);

    Future<void> dragBy(Offset from, Offset by) async {
      final gesture = await tester.startGesture(
        from,
        kind: PointerDeviceKind.mouse,
      );
      await gesture.moveBy(by / 2);
      await gesture.moveBy(by / 2);
      await gesture.up();
      await tester.pumpAndSettle();
    }

    final zoom = editor.camera.value.zoom;
    await dragBy(at(400, 100), Offset(-200 * zoom, 0));
    expect(now().selrect.width, closeTo(200, 1.5));
    expect(now().selrect.height, closeTo(200, 1e-6));
    await dragBy(at(60, 60), Offset(-40 * zoom, 0));
    expect(
      editor.crop.image!.rect.left,
      closeTo(-1240, math.max(1.5, 2 / zoom)),
    );
    expect(now().selrect.left, closeTo(-1200, 1e-6));

    final before = editor.crop.image!.rect.left;
    await tester.sendKeyEvent(LogicalKeyboardKey.arrowRight);
    expect(editor.crop.image!.rect.left, closeTo(before + 1, 1e-6));
    await tester.sendKeyEvent(LogicalKeyboardKey.escape);
    await tester.pumpAndSettle();
    expect(editor.crop.isActive, isFalse);
    expect(editor.selection, {id});

    await tester.sendKeyEvent(LogicalKeyboardKey.enter);
    await tester.pumpAndSettle();
    expect(editor.crop.isActive, isTrue);
    await tester.tapAt(at(60, 280), kind: PointerDeviceKind.mouse);
    await tester.pumpAndSettle();
    expect(editor.crop.isActive, isFalse);
    expect(editor.selection, isEmpty);
  });
}
