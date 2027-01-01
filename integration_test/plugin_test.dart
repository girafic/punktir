import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:integration_test/integration_test.dart';
import 'package:path_provider/path_provider.dart';
import 'package:punktir/editor/editor_controller.dart';
import 'package:punktir/editor/shape_factory.dart';
import 'package:punktir/format/penpot_package.dart';
import 'package:punktir/main.dart';
import 'package:punktir/plugins/plugin_manifest.dart';
import 'package:punktir/ui/system_page.dart';
import 'package:punktir/ui/viewport.dart';

const _manifest = {
  'version': 2,
  'name': 'Live plugin',
  'description': 'Draws what its page asks for',
  'code': 'plugin.js',
  'permissions': ['content:read', 'content:write'],
};

const _code = '''
penpot.ui.open('Live plugin', 'index.html', { width: 320, height: 300 });
penpot.ui.onMessage((message) => {
  if (message.type !== 'draw') return;
  const shape = penpot.createRectangle();
  shape.name = message.name;
  penpot.ui.sendMessage({ type: 'drawn', name: shape.name });
});
''';

/// Asks for one shape at the start, and for another one when the answer is
/// there. Then both directions have worked. A third one gets the name that
/// someone types.
const _page = '''
<!doctype html>
<meta charset="utf-8">
<style>
  body { margin: 0; height: 100vh; display: grid; grid-template-rows: 1fr 60px;
    place-items: center;
    font: 20px sans-serif; color: white;
    background: linear-gradient(135deg, #6911d4, #00d1b8); }
  input { box-sizing: border-box; width: 100%; height: 100%; font: inherit; }
</style>
<body><p id="text">…</p><input id="name">
<script>
  const draw = (name) => parent.postMessage({ type: 'draw', name }, '*');
  let answers = 0;
  window.addEventListener('message', (event) => {
    if (event.data?.type !== 'drawn') return;
    document.getElementById('text').textContent = event.data.name;
    if (++answers === 1) {
      localStorage.setItem('kept', 'äöü');
      draw('Answer ' + localStorage.getItem('kept'));
    }
  });
  document.getElementById('name').addEventListener('keydown', (event) => {
    if (event.key === 'Enter') draw('Typed ' + event.target.value);
  });
  draw('Question');
</script>
''';

/// Runs a plugin with a window in the real app on a real operating system, see
/// `.github/workflows/live.yml`. The page is not drawn by Flutter, so the
/// pictures show the whole screen.
void main() {
  final binding = IntegrationTestWidgetsFlutterBinding.ensureInitialized();
  const target = String.fromEnvironment('TARGET');

  /// Clicks at [at] in the window and types [text], like a person would. The
  /// test framework only reaches what belongs to Flutter.
  Future<void> type(Offset at, String text, {bool enter = false}) async {
    final (x, y) = (at.dx.round(), at.dy.round());
    if (Platform.isLinux) {
      final found = await Process.run('xdotool', [
        ...['search', '--onlyvisible', '--pid', '$pid'],
      ]);
      final window = '${found.stdout}'.trim().split('\n').last;
      await Process.run('xdotool', [
        ...['mousemove', '--window', window, '$x', '$y'],
        ...['sleep', '0.3', 'click', '1', 'sleep', '0.5'],
        ...['type', '--delay', '80', text],
      ]);
      if (enter) await Process.run('xdotool', ['key', 'Return']);
    } else if (Platform.isWindows) {
      final script = File('$target/type.ps1')
        ..writeAsStringSync('''
Add-Type -AssemblyName System.Windows.Forms
Add-Type @"
using System; using System.Runtime.InteropServices;
public struct Spot { public int X; public int Y; }
public static class Native {
  [DllImport("user32.dll")] public static extern bool ClientToScreen(IntPtr window, ref Spot spot);
  [DllImport("user32.dll")] public static extern bool SetCursorPos(int x, int y);
  [DllImport("user32.dll")] public static extern bool SetForegroundWindow(IntPtr window);
  [DllImport("user32.dll")] public static extern void mouse_event(uint flags, uint x, uint y, uint data, UIntPtr extra);
}
"@
\$window = (Get-Process -Id $pid).MainWindowHandle
[Native]::SetForegroundWindow(\$window)
\$spot = New-Object Spot
\$spot.X = $x; \$spot.Y = $y
[Native]::ClientToScreen(\$window, [ref]\$spot)
[Native]::SetCursorPos(\$spot.X, \$spot.Y)
Start-Sleep -Milliseconds 300
[Native]::mouse_event(2, 0, 0, 0, [UIntPtr]::Zero)
[Native]::mouse_event(4, 0, 0, 0, [UIntPtr]::Zero)
Start-Sleep -Milliseconds 500
[System.Windows.Forms.SendKeys]::SendWait("$text${enter ? '{ENTER}' : ''}")
''');
      final result = await Process.run('powershell', [
        ...['-ExecutionPolicy', 'Bypass', '-File', script.path],
      ]);
      debugPrint('Typed: ${result.stdout}${result.stderr}');
    }
  }

  Future<void> shoot(WidgetTester tester, String name) async {
    // The last frame has to reach the screen first.
    await tester.pump(const Duration(milliseconds: 500));
    await tester.pump(const Duration(milliseconds: 500));
    if (Platform.isIOS) {
      // tool/live/ipad.sh takes it from outside.
      debugPrint('PICTURE $name');
      return tester.pump(const Duration(seconds: 4));
    }
    final path = '$target/$name.png';
    if (Platform.isLinux) {
      await Process.run('import', ['-window', 'root', path]);
    } else if (Platform.isMacOS) {
      await Process.run('screencapture', ['-x', path]);
    } else {
      await Process.run('powershell', [
        '-Command',
        'Add-Type -AssemblyName System.Windows.Forms,System.Drawing; '
            r'$b=[System.Windows.Forms.SystemInformation]::VirtualScreen; '
            r'$i=New-Object System.Drawing.Bitmap $b.Width,$b.Height; '
            r'[System.Drawing.Graphics]::FromImage($i).CopyFromScreen('
            r'$b.Left,$b.Top,0,0,$i.Size); '
            '\$i.Save(\'$path\')',
      ]);
    }
  }

  testWidgets('a plugin talks to its page', (tester) async {
    if (Platform.isLinux) {
      // Without a window manager, nothing gets the keyboard.
      final manager = await Process.start('openbox', []);
      addTearDown(manager.kill);
    }
    final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    addTearDown(() => server.close(force: true));
    server.listen((request) {
      final (type, text) = switch (request.uri.path) {
        '/manifest.json' => ('application/json', jsonEncode(_manifest)),
        '/plugin.js' => ('text/javascript', _code),
        '/index.html' => ('text/html', _page),
        _ => ('', ''),
      };
      final response = request.response;
      if (type.isEmpty) {
        response.statusCode = HttpStatus.notFound;
      } else {
        response.headers.set('content-type', '$type; charset=utf-8');
        response.write(text);
      }
      response.close();
    });

    // Installed already. What was there comes back in the end.
    final shelf = File(
      '${(await getApplicationSupportDirectory()).path}/plugins.json',
    );
    final before = shelf.existsSync() ? shelf.readAsStringSync() : null;
    addTearDown(
      () =>
          before == null ? shelf.deleteSync() : shelf.writeAsStringSync(before),
    );
    final plugin = PluginManifest.parse(
      Uri.parse('http://127.0.0.1:${server.port}/manifest.json'),
      jsonEncode(_manifest),
      newId: () => 'live',
    );
    shelf
      ..createSync(recursive: true)
      ..writeAsStringSync(
        jsonEncode({
          'plugins': [plugin.toJson()],
        }),
      );

    final controller = EditorController();
    addTearDown(controller.dispose);
    controller.open(
      PenpotPackage.decode(
        (await rootBundle.load('assets/demo.penpot')).buffer.asUint8List(),
      ),
    );
    await tester.pumpWidget(EditorApp(controller: controller));
    await tester.pump(const Duration(seconds: 1));

    Future<void> openMenu() async {
      await tester.tap(find.bySemanticsLabel('Main menu'));
      await tester.pump(const Duration(milliseconds: 300));
    }

    await openMenu();
    await tester.tap(find.text('Plugins').last);
    await tester.pump(const Duration(milliseconds: 300));
    await tester.tap(find.text('Live plugin').last);

    Iterable<String> names() => [
      for (final shape in controller.page!.objects.values) shape.name,
    ];
    for (var i = 0; i < 300 && !names().contains('Answer äöü'); i++) {
      await tester.pump(const Duration(milliseconds: 100));
    }
    await tester.pump(const Duration(seconds: 1));
    await shoot(tester, 'plugin-1-open');
    expect(names(), containsAll(<String>['Question', 'Answer äöü']));

    if (Platform.isWindows || Platform.isLinux) {
      // In the frame of the page, the field is at the bottom.
      final page = tester.getRect(find.byType(SystemPage));
      binding.shouldPropagateDevicePointerEvents = true;
      await type(page.bottomCenter - const Offset(0, 30), 'rte', enter: true);
      for (var i = 0; i < 50 && !names().contains('Typed rte'); i++) {
        await tester.pump(const Duration(milliseconds: 100));
      }
      await shoot(tester, 'plugin-2-typed');
      expect(names(), contains('Typed rte'));
      // None of it is a shortcut of the editor.
      expect(controller.tool, EditorTool.select);

      // A click beside the page takes the keyboard back.
      final canvas = tester.getRect(find.byType(EditorViewport));
      await type(canvas.bottomCenter - const Offset(0, 40), 'r');
      await tester.pump(const Duration(seconds: 1));
      await shoot(tester, 'plugin-3-back');
      expect(controller.tool, EditorTool.rect);
      controller.tool = EditorTool.select;
      binding.shouldPropagateDevicePointerEvents = false;
    }

    // The menu has to lie above the page.
    await openMenu();
    await tester.pump(const Duration(seconds: 2));
    await shoot(tester, 'plugin-4-menu');
    await tester.sendKeyEvent(LogicalKeyboardKey.escape);
    await tester.pump(const Duration(seconds: 1));
    await shoot(tester, 'plugin-5-again');

    await tester.tap(find.bySemanticsLabel('Close').last);
    await tester.pump(const Duration(seconds: 1));
    await shoot(tester, 'plugin-6-closed');
    expect(find.text('Live plugin'), findsNothing);
  });
}
