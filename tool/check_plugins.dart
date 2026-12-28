// Runs real plugins from the network without showing their window, and writes
// down what they report:
//
//   flutter run -d macos -t tool/check_plugins.dart
//
// `--dart-define=PLUGINS=https://a.test/manifest.json,…` names others than
// Penpot's examples. The result is in `plugins.txt` in the folder that
// `check_files.dart` was given once.
//
// `--dart-define=TESTS=keep` installs them afterwards and starts the editor, to
// try them out by hand.
import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';
import 'package:path_provider/path_provider.dart';
import 'package:punktir/editor/editor_controller.dart';
import 'package:punktir/format/json_utils.dart';
import 'package:punktir/format/penpot_package.dart';
import 'package:punktir/main.dart' as app;
import 'package:punktir/platform/desktop_window.dart';
import 'package:punktir/plugins/plugin_desk.dart';
import 'package:punktir/plugins/plugin_manifest.dart';
import 'package:punktir/plugins/plugin_shelf.dart';

import '../test/plugin_host.dart';

const _addresses = String.fromEnvironment(
  'PLUGINS',
  defaultValue:
      'https://contrast.plugins.penpot.app/assets/manifest.json,'
      'https://lorem-ipsum.plugins.penpot.app/assets/manifest.json,'
      'https://icons.plugins.penpot.app/assets/manifest.json,'
      'https://table.plugins.penpot.app/assets/manifest.json,'
      'https://create-palette.plugins.penpot.app/assets/manifest.json,'
      'https://rename-layers.plugins.penpot.app/assets/manifest.json',
);
const _keeps = String.fromEnvironment('TESTS') == 'keep';

Future<void> main() async {
  WidgetsFlutterBinding.ensureInitialized();
  final folder = await _folder();
  final report = File('$folder/plugins.txt')..writeAsStringSync('');
  void say(String line) {
    debugPrint('PLUGIN $line');
    report.writeAsStringSync('$line\n', mode: FileMode.append);
  }

  final editor = EditorController()
    ..open(
      await PenpotPackage.read(
        (await rootBundle.load('assets/demo.penpot')).buffer.asUint8List(),
      ),
    );
  final scratch = await Directory.systemTemp.createTemp('plugins');
  final desk = PluginDesk(
    editor: editor,
    host: FakePluginHost(editor),
    onNotice: (text) => say('  Hint: $text'),
    mayUpdate: (_) async => true,
    mayEdit: () => true,
    shelf: PluginShelf(
      file: () async => File('${scratch.path}/plugins.json'),
    ),
  );
  final found = <PluginManifest>[];
  for (final address in _addresses.split(',')) {
    say(address);
    try {
      final plugin = await desk.find(address);
      found.add(plugin);
      say(
        '  ${plugin.name}, version ${plugin.version}: ${plugin.permissions.join(', ')}',
      );
      desk.install(plugin);
      say('  Symbol: ${(await desk.iconOf(plugin))?.length} Bytes');
      await desk.open(plugin);
      final session = desk.session;
      await Future<void>.delayed(const Duration(seconds: 1));
      say('  Window: ${session?.window?.url} ${session?.window?.size}');
      for (final line in session?.log ?? const []) {
        say('  ${line.level}: ${line.text}');
      }
    } on Object catch (error) {
      say('  ERROR $error');
    }
    desk.close();
  }
  await scratch.delete(recursive: true);
  if (_keeps) {
    final own = PluginShelf();
    await own.load();
    for (final plugin in found.reversed) {
      if (!own.installed.any((other) => other.url == plugin.url)) {
        own.put(plugin);
      }
    }
    // ignore: invalid_use_of_visible_for_testing_member
    await own.saved;
  }
  say('DONE');
  if (_keeps) await app.main(const []);
}

/// Folder that `check_files.dart` has remembered.
Future<String> _folder() async {
  final memo = File(
    '${(await getApplicationSupportDirectory()).path}/check.json',
  );
  final permit = asJson(jsonDecode(memo.readAsStringSync()))!['permit'];
  final folder = await DesktopWindow.usePermit(base64Decode('$permit'));
  if (folder == null) throw StateError('The folder is not accessible.');
  return folder;
}
