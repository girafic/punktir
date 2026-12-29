import 'dart:io';
import 'dart:ui' as ui;

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:punktir/editor/editor_controller.dart';
import 'package:punktir/format/document_edit.dart';
import 'package:punktir/format/json_utils.dart';
import 'package:punktir/editor/text_edit.dart';
import 'package:punktir/format/penpot_package.dart';
import 'package:punktir/main.dart';
import 'package:punktir/model/shape.dart';
import 'package:punktir/platform/image_clipboard.dart';
import 'package:punktir/ui/color_picker.dart';
import 'package:punktir/ui/controls.dart';
import 'package:punktir/ui/pipette.dart';
import 'package:punktir/ui/text_editor.dart';
import 'package:punktir/ui/viewport.dart';

/// Eyedropper and keys in the whole app.
void main() {
  late EditorController controller;
  late String text;
  late String html;
  Uint8List? image;

  Shape named(String name) =>
      controller.page!.objects.values.firstWhere((s) => s.name == name);
  Shape only() => controller.selectedShapes.single;

  Future<void> start(WidgetTester tester) async {
    tester.view
      ..physicalSize = const Size(1600, 1000)
      ..devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    controller = EditorController();
    addTearDown(controller.dispose);
    controller.open(
      PenpotPackage.decode(File('assets/demo.penpot').readAsBytesSync()),
    );
    text = html = '';
    image = null;
    final messenger = tester.binding.defaultBinaryMessenger
      ..setMockMethodCallHandler(SystemChannels.platform, (call) async {
        switch (call.method) {
          case 'Clipboard.setData':
            text = '${(call.arguments as Map)['text']}';
            html = '';
            image = null;
          case 'Clipboard.getData':
            return text.isEmpty ? null : {'text': text};
        }
        return null;
      })
      ..setMockMethodCallHandler(ImageClipboard.channel, (call) async {
        switch (call.method) {
          case 'read':
            return image;
          case 'readText':
            return {'text': text, 'html': html};
          case 'writeText':
            text = '${(call.arguments as Map)['text']}';
            html = '${(call.arguments as Map)['html']}';
            image = null;
          case 'write':
            image = (call.arguments as Map)['png'] as Uint8List;
            text = html = '';
        }
        return true;
      });
    addTearDown(
      () => messenger
        ..setMockMethodCallHandler(SystemChannels.platform, null)
        ..setMockMethodCallHandler(ImageClipboard.channel, null),
    );
    await tester.pumpWidget(EditorApp(controller: controller));
    await tester.pumpAndSettle();
  }

  /// In a test, images are only created in real time.
  Future<void> settle(WidgetTester tester, bool Function() done) async {
    for (var i = 0; i < 100 && !done(); i++) {
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 20)),
      );
      await tester.pump(const Duration(milliseconds: 20));
    }
    expect(done(), isTrue);
    await tester.pumpAndSettle();
  }

  Future<void> press(
    WidgetTester tester,
    LogicalKeyboardKey key, {
    List<LogicalKeyboardKey> holding = const [],
  }) async {
    for (final held in holding) {
      await tester.sendKeyDownEvent(held);
    }
    await tester.sendKeyEvent(key);
    for (final held in holding.reversed) {
      await tester.sendKeyUpEvent(held);
    }
    await tester.pumpAndSettle();
  }

  const control = LogicalKeyboardKey.controlLeft;
  const shift = LogicalKeyboardKey.shiftLeft;
  final onWindows = TargetPlatformVariant.only(TargetPlatform.windows);
  final layer = find.byType(PipetteLoupe);
  Finder button(String label) =>
      find.byWidgetPredicate((w) => w is PpIconButton && w.label == label);

  /// Center of [shape] in the window.
  Offset spot(WidgetTester tester, Shape shape) =>
      tester.getTopLeft(find.byType(EditorViewport)) +
      controller.camera.value.toScreen(shape.bounds.center);

  Pipette pipette(WidgetTester tester) =>
      tester.widget<PipetteLoupe>(layer).pipette;

  testWidgets('picks up a color from the canvas with I', (tester) async {
    await start(tester);
    final target = named('Corner radii');
    final source = named('Stroke inner');
    final old = target.rawFills;
    // Without a selection there is nothing to color.
    await press(tester, LogicalKeyboardKey.keyI);
    expect(layer, findsNothing);

    controller.select([target.id]);
    await tester.pumpAndSettle();
    await press(tester, LogicalKeyboardKey.keyI);
    expect(find.byType(ColorPicker), findsOneWidget);
    await settle(tester, () => pipette(tester).pixels != null);

    final mouse = await tester.createGesture(kind: ui.PointerDeviceKind.mouse);
    await mouse.addPointer(location: Offset.zero);
    addTearDown(mouse.removePointer);
    final at = spot(tester, source);
    await mouse.moveTo(at);
    await tester.pumpAndSettle();
    expect(pipette(tester).at, at);
    await mouse.down(at);
    await mouse.up();
    await tester.pumpAndSettle();
    // The color picker stays open for details, the magnifier is gone.
    expect(layer, findsNothing);
    expect(find.byType(ColorPicker), findsOneWidget);
    final fill = controller.page![target.id]!.rawFills.first;
    expect(
      '${fill['fillColor']}'.toLowerCase(),
      '${source.rawFills.first['fillColor']}'.toLowerCase(),
    );
    expect(fill['fillOpacity'], 1);

    controller.undo();
    expect(controller.page![target.id]!.rawFills, old);
    await tester.pumpAndSettle();
  }, variant: onWindows);

  testWidgets('puts the eyedropper away with Esc', (tester) async {
    await start(tester);
    controller.select([named('Corner radii').id]);
    await tester.pumpAndSettle();
    await tester.tap(find.bySemanticsLabel('Select color').first);
    await tester.pumpAndSettle();
    await tester.tap(button('Pick a color from the canvas'));
    await tester.pump();
    await settle(tester, () => pipette(tester).pixels != null);
    await press(tester, LogicalKeyboardKey.escape);
    expect(layer, findsNothing);
    expect(find.byType(ColorPicker), findsOneWidget);
    expect(controller.canUndo, isFalse);
    await press(tester, LogicalKeyboardKey.escape);
    expect(find.byType(ColorPicker), findsNothing);
  }, variant: onWindows);

  testWidgets('Tab, digits and board from a selection', (tester) async {
    await start(tester);
    final first = named('Corner radii');
    controller.select([first.id]);
    await tester.pumpAndSettle();
    await press(tester, LogicalKeyboardKey.digit3);
    expect(only().opacity, 0.3);
    await press(tester, LogicalKeyboardKey.tab);
    expect(controller.selection, isNot({first.id}));
    await press(tester, LogicalKeyboardKey.tab, holding: [shift]);
    expect(controller.selection, {first.id});
    await press(
      tester,
      LogicalKeyboardKey.keyG,
      holding: [control, LogicalKeyboardKey.altLeft],
    );
    expect(only().type, ShapeType.frame);
    expect(only().children, [first.id]);
  }, variant: onWindows);

  testWidgets('copies as an image and pastes images', (tester) async {
    await start(tester);
    // As in Penpot, only boards have it.
    controller.select([named('Fills').id]);
    await tester.pumpAndSettle();
    // Copied layers do not turn up again afterwards.
    await press(tester, LogicalKeyboardKey.keyC, holding: [control]);
    final board = only();
    await tester.tapAt(
      spot(tester, board),
      buttons: 2,
      kind: ui.PointerDeviceKind.mouse,
    );
    await tester.pumpAndSettle();
    await tester.tap(find.text('Copy/Paste as…'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Copy as image'));
    await tester.pump();
    await settle(tester, () => image != null);
    expect(find.text('Image copied.'), findsOneWidget);
    expect(ImageAsset.formatOf(image!)?.$2, 'png');
    final width = ByteData.sublistView(image!).getUint32(16);
    expect(width, greaterThanOrEqualTo((board.bounds.width * 2).floor()));

    final count = controller.page!.objects.length;
    controller.select(const []);
    await tester.pumpAndSettle();
    await tester.sendKeyDownEvent(control);
    await tester.sendKeyEvent(LogicalKeyboardKey.keyV);
    await tester.sendKeyUpEvent(control);
    await settle(tester, () => controller.page!.objects.length > count);
    expect(only().type, ShapeType.rect);
    expect(asJson(only().rawFills.single['fillImage'])?['width'], width);
    expect(only().selrect.width, width);
  }, variant: onWindows);

  testWidgets('pastes without formatting and replaces', (tester) async {
    await start(tester);
    const both = [control, shift];
    text = '<svg viewBox="0 0 9 9"><circle cx="4" cy="4" r="4"/></svg>';
    final code = text;
    await press(tester, LogicalKeyboardKey.keyV, holding: both);
    expect(only().type, ShapeType.text);
    expect(plainText(only()), code);

    final old = named('Corner radii');
    controller.select([named('Star').id]);
    await tester.pumpAndSettle();
    await press(tester, LogicalKeyboardKey.keyC, holding: [control]);
    controller.select([old.id]);
    await tester.pumpAndSettle();
    await press(tester, LogicalKeyboardKey.keyV, holding: both);
    expect(only().name, 'Star');
    expect(controller.page![old.id], isNull);
  }, variant: onWindows);

  testWidgets('only pastes words while typing', (tester) async {
    await start(tester);
    const visible = Rect.fromLTWH(0, 0, 400, 300);
    controller.pasteText('Hello Team', at: Offset.zero, visible: visible);
    await tester.pumpAndSettle();
    await press(tester, LogicalKeyboardKey.keyC, holding: [control]);
    expect(text, contains('copied-shapes'));
    controller
      ..pasteText('Title: ', at: const Offset(0, 100), visible: visible)
      ..startTextEditing(only().id);
    // The text is pasted without spaces at the end.
    final id = only().id;
    await tester.pumpAndSettle();
    expect(find.byType(CanvasTextEditor), findsOneWidget);
    await press(tester, LogicalKeyboardKey.end, holding: [control]);
    await press(tester, LogicalKeyboardKey.keyV, holding: [control]);
    expect(plainText(controller.page![id]!), 'Title:Hello Team');
    await press(tester, LogicalKeyboardKey.keyV, holding: [control, shift]);
    expect(plainText(controller.page![id]!), 'Title:Hello TeamHello Team');
  }, variant: onWindows);

  testWidgets('text keeps its styles from one text to another', (tester) async {
    await start(tester);
    const visible = Rect.fromLTWH(0, 0, 400, 300);
    controller.pasteText('Hello Team', at: Offset.zero, visible: visible);
    final from = only().id;
    controller
      ..startTextEditing(from)
      ..selectText(6, 10)
      ..formatText('Weight', {'fontWeight': '700'})
      ..stopTextEditing()
      ..startTextEditing(from);
    await tester.pumpAndSettle();

    /// Words with their weight.
    List<String> runs(String id) => [
      for (final paragraph in controller.page![id]!.text.paragraphs)
        for (final span in paragraph.spans) '${span.fontWeight}:${span.text}',
    ];
    expect(runs(from), ['400:Hello ', '700:Team']);
    await press(tester, LogicalKeyboardKey.keyC, holding: [control]);
    expect(text, 'Hello Team');
    expect(html, contains('data-penpot-text'));

    controller
      ..pasteText('Title:', at: const Offset(0, 100), visible: visible)
      ..startTextEditing(only().id);
    final to = only().id;
    await tester.pumpAndSettle();
    // Flutter only remembers what stays for a moment.
    await tester.pump(const Duration(seconds: 1));
    await press(tester, LogicalKeyboardKey.end, holding: [control]);
    await press(tester, LogicalKeyboardKey.keyV, holding: [control]);
    await tester.pump(const Duration(seconds: 1));
    expect(runs(to), ['400:Title:', '400:Hello ', '700:Team']);

    // The words can come back without their styles, they do not here.
    await press(tester, LogicalKeyboardKey.keyZ, holding: [control]);
    expect(runs(to), ['400:Title:']);
    expect(controller.editingTextId, to);
    await press(tester, LogicalKeyboardKey.keyZ, holding: [control, shift]);
    expect(runs(to), ['400:Title:', '400:Hello ', '700:Team']);

    // Cutting takes the styles along too.
    await press(tester, LogicalKeyboardKey.keyA, holding: [control]);
    await press(tester, LogicalKeyboardKey.keyX, holding: [control]);
    expect(text, 'Title:Hello Team');
    expect(plainText(controller.page![to]!), '');
    await press(tester, LogicalKeyboardKey.keyV, holding: [control, shift]);
    expect(runs(to), ['400:Title:Hello Team']);

    // Other programs only bring words and paragraphs.
    text = 'One Two';
    html = '<p><b>One</b></p><p>Two</p>';
    await press(tester, LogicalKeyboardKey.keyA, holding: [control]);
    await press(tester, LogicalKeyboardKey.keyV, holding: [control]);
    expect(runs(to), ['400:One', '400:Two']);
  }, variant: onWindows);

  testWidgets('text keeps its styles on the canvas', (tester) async {
    await start(tester);
    const visible = Rect.fromLTWH(0, 0, 400, 300);
    controller
      ..pasteText('Hello', at: Offset.zero, visible: visible)
      ..formatText('Weight', {'fontWeight': '700'});
    final copied = controller.copyText(only().id, 1, 5)!;
    await tester.pumpAndSettle();
    (text, html) = (copied.text, copied.html);
    await press(tester, LogicalKeyboardKey.keyV, holding: [control]);
    expect(only().name, 'ello');
    expect(only().text.paragraphs.single.spans.single.fontWeight, 700);
    await press(tester, LogicalKeyboardKey.keyV, holding: [control, shift]);
    expect(only().name, 'ello');
    expect(only().text.paragraphs.single.spans.single.fontWeight, 400);
  }, variant: onWindows);
}
