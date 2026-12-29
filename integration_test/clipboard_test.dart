import 'dart:ui' as ui;

import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:integration_test/integration_test.dart';
import 'package:punktir/platform/image_clipboard.dart';
import 'package:punktir/platform/text_clipboard.dart';
import 'package:punktir/render/png_export.dart';

/// Images and text through the real clipboard, see `[clipboard]` in
/// `.github/workflows/live.yml`:
///
/// ```
/// flutter test integration_test/clipboard_test.dart -d linux
/// ```
void main() {
  IntegrationTestWidgetsFlutterBinding.ensureInitialized();

  Future<Uint8List> draw() async {
    final recorder = ui.PictureRecorder();
    Canvas(recorder)
      ..drawRect(
        const Rect.fromLTWH(0, 0, 2, 3),
        Paint()..color = const Color(0xFFFF0000),
      )
      ..drawRect(
        const Rect.fromLTWH(2, 0, 1, 3),
        Paint()..color = const Color(0xFF0000FF),
      );
    final image = await recorder.endRecording().toImage(4, 3);
    final data = await image.toByteData(format: ui.ImageByteFormat.png);
    return Uint8List.sublistView(data!);
  }

  testWidgets('writes and reads an image', (tester) async {
    await tester.pumpWidget(const SizedBox());
    final png = await draw();
    expect(await ImageClipboard.write(png), isTrue);
    // There is no text then, otherwise the editor would paste that.
    final text = await Clipboard.getData(Clipboard.kTextPlain);
    expect(text?.text ?? '', isEmpty);
    final found = await ImageClipboard.read();
    expect(found, isNotNull);
    final pixels = (await Pixels.decode(found!))!;
    expect((pixels.width, pixels.height), (4, 3));
    expect(pixels.rgba, (await Pixels.decode(png))!.rgba);
    // Some virtual machines cannot draw, then the image was empty before.
    debugPrint('Pixels: ${pixels.rgba.sublist(0, 16)}');
  });

  testWidgets('finds no image beside text', (tester) async {
    await tester.pumpWidget(const SizedBox());
    await Clipboard.setData(const ClipboardData(text: 'Hello'));
    expect(await ImageClipboard.read(), isNull);
  });

  testWidgets('writes and reads text with its HTML', (tester) async {
    await tester.pumpWidget(const SizedBox());
    const text = 'Größe 5 €\n<second> 🙂';
    const html =
        '<meta charset="utf-8"><span data-penpot-text="YQ=="></span>'
        'Größe 5 €<br>&lt;second&gt; 🙂';
    await TextClipboard.write(text, html: html);
    final found = await TextClipboard.read();
    expect(found.text, text);
    expect(found.html, contains(html));
    // Everyone else sees the words.
    final plain = await Clipboard.getData(Clipboard.kTextPlain);
    expect(plain?.text, text);
    expect(await ImageClipboard.read(), isNull);

    await Clipboard.setData(const ClipboardData(text: 'Hello'));
    final next = await TextClipboard.read();
    expect(next.text, 'Hello');
    expect(next.html, isEmpty);
  });
}
