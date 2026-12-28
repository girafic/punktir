import 'dart:convert';
import 'dart:io';
import 'dart:ui' as ui;

import 'package:flutter/gestures.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:integration_test/integration_test.dart';
import 'package:punktir/main.dart';
import 'package:punktir/ui/viewport.dart';

import '../test/render_cases.dart';

/// Runs in the real app on a real operating system, see
/// `.github/workflows/live.yml`:
///
/// ```
/// flutter test integration_test/live_test.dart -d linux \
///   --dart-define=PROJECT=$PWD --dart-define=TARGET=$PWD/build/live
/// ```
void main() {
  IntegrationTestWidgetsFlutterBinding.ensureInitialized();
  const project = String.fromEnvironment('PROJECT');
  const target = String.fromEnvironment('DESTINATION');
  const frame = Key('Image');

  void write(String name, List<int> bytes) => File('$target/$name')
    ..createSync(recursive: true)
    ..writeAsBytesSync(bytes);

  Future<void> shoot(WidgetTester tester, String name) async {
    await tester.pumpAndSettle();
    final boundary = tester.renderObject<RenderRepaintBoundary>(
      find.byKey(frame),
    );
    final image = await boundary.toImage(
      pixelRatio: tester.view.devicePixelRatio,
    );
    final data = await image.toByteData(format: ui.ImageByteFormat.png);
    write('$name.png', data!.buffer.asUint8List());
  }

  testWidgets('open, draw, write, connect', (tester) async {
    await tester.pumpWidget(
      const RepaintBoundary(key: frame, child: EditorApp()),
    );
    await shoot(tester, '1-start');

    await tester.tap(find.text('SHOW DEMO'));
    for (var i = 0; i < 100; i++) {
      await tester.pump(const Duration(milliseconds: 50));
      if (find.byType(EditorViewport).evaluate().isNotEmpty &&
          find.text('Shapes').evaluate().isNotEmpty) {
        break;
      }
    }
    await tester.pump(const Duration(seconds: 1));
    await shoot(tester, '2-demo');

    // The mouse wheel pans, with Ctrl or Cmd held down it zooms.
    final view = tester.getRect(find.byType(EditorViewport));
    final wheel = TestPointer(7, PointerDeviceKind.mouse)..hover(view.center);
    await tester.sendEventToBinding(wheel.scroll(const Offset(0, 60)));
    await tester.pumpAndSettle();

    Future<void> drag(Offset from, Offset by) async {
      final gesture = await tester.startGesture(
        from,
        kind: PointerDeviceKind.mouse,
      );
      for (var i = 0; i < 10; i++) {
        await gesture.moveBy(by / 10);
        await tester.pump(const Duration(milliseconds: 16));
      }
      await gesture.up();
      await tester.pumpAndSettle();
    }

    await tester.sendKeyEvent(LogicalKeyboardKey.keyR);
    // In proportion, there is not much canvas left on small screens.
    Offset inside(double x, double y) =>
        view.topLeft + Offset(view.width * x, view.height * y);
    await drag(inside(0.45, 0.65), Offset(view.width * 0.2, 60));
    // Small windows have no left sidebar and therefore no layer list.
    final wide = tester.getSize(find.byType(EditorApp)).width >= 900;
    if (wide) expect(find.text('Rectangle'), findsWidgets);

    await tester.sendKeyEvent(LogicalKeyboardKey.keyT);
    await tester.tapAt(inside(0.45, 0.85), kind: PointerDeviceKind.mouse);
    await tester.pumpAndSettle();
    await tester.enterText(
      find.descendant(
        of: find.byType(EditorViewport),
        matching: find.byType(EditableText),
      ),
      'Live run äöü',
    );
    await tester.sendKeyEvent(LogicalKeyboardKey.escape);
    await shoot(tester, '3-drawn');
    if (wide) expect(find.textContaining('Live run'), findsWidgets);

    if (Platform.isMacOS || Platform.isLinux || Platform.isWindows) {
      await tester.tap(find.bySemanticsLabel('Main menu'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('AI connection (MCP)'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('TURN ON'));
      await tester.pump(const Duration(seconds: 1));
      await shoot(tester, '4-connection');
      expect(find.text('TURN OFF'), findsOneWidget);
      // Without a key there is an answer, but no access.
      final client = HttpClient();
      final request = await client.postUrl(
        Uri.parse('http://127.0.0.1:41414/mcp'),
      );
      request.headers.contentType = ContentType.json;
      request.write('{}');
      final response = await request.close();
      expect(response.statusCode, 401);
      client.close();
      await tester.tap(find.text('TURN OFF'));
      await tester.pumpAndSettle();
    }
  });

  testWidgets('draw everything the renderer can do', (tester) async {
    final watch = Stopwatch()..start();
    final cases = await renderCases(project);
    for (final MapEntry(key: name, value: bytes) in cases.entries) {
      write('fall-$name.png', bytes);
    }
    write(
      'run.json',
      utf8.encode(
        jsonEncode({
          'system': Platform.operatingSystemVersion,
          'cases': cases.length,
          'duration': watch.elapsedMilliseconds,
        }),
      ),
    );
  });
}
