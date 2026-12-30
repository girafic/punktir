// Runs the tests in the app, without Flutter's command line and without GitHub,
// for example from Xcode:
//
//   flutter run -d macos -t tool/run_tests.dart --dart-define=TESTS=comments,token
//
// Without `TESTS` all of them run. On Windows, `FLUTTER_TEST=true` has to be in
// the environment for this, otherwise the program sets it itself. It reads the
// files from the folder that `check_files.dart` was given once. Copies of
// `assets` and `test` have to be there, the result is beside them in
// `tests.txt` afterwards.
//
// What `flutter test` does not have is missing for the tests here too:
// clipboard, dialogs and windows of the system stay untouched. The font
// `FlutterTest`, however, only exists there, and Impeller does the drawing. So
// tests that calculate single pixels from it fail.
import 'dart:async';
import 'dart:convert';
import 'dart:ffi' hide Size;
import 'dart:io';
import 'dart:ui' show Size;

import 'package:flutter_test/flutter_test.dart';
import 'package:path_provider/path_provider.dart';
import 'package:punktir/format/json_utils.dart';
import 'package:punktir/platform/desktop_window.dart';

import '../test/accounts_test.dart' as accounts_test;
import '../test/arrange_test.dart' as arrange_test;
import '../test/background_blur_test.dart' as background_blur_test;
import '../test/bool_test.dart' as bool_test;
import '../test/clipboard_writer_test.dart' as clipboard_writer_test;
import '../test/comments_test.dart' as comments_test;
import '../test/comments_ui_test.dart' as comments_ui_test;
import '../test/component_test.dart' as component_test;
import '../test/constraints_test.dart' as constraints_test;
import '../test/crop_test.dart' as crop_test;
import '../test/dashboard_test.dart' as dashboard_test;
import '../test/dashboard_ui_test.dart' as dashboard_ui_test;
import '../test/desktop_test.dart' as desktop_test;
import '../test/document_test.dart' as document_test;
import '../test/duplicate_test.dart' as duplicate_test;
import '../test/editor_test.dart' as editor_test;
import '../test/expression_test.dart' as expression_test;
import '../test/file_merge_test.dart' as file_merge_test;
import '../test/file_rename_test.dart' as file_rename_test;
import '../test/flex_test.dart' as flex_test;
import '../test/focus_test.dart' as focus_test;
import '../test/font_store_test.dart' as font_store_test;
import '../test/grid_test.dart' as grid_test;
import '../test/guide_test.dart' as guide_test;
import '../test/history_test.dart' as history_test;
import '../test/inner_shadow_test.dart' as inner_shadow_test;
import '../test/key_map_test.dart' as key_map_test;
import '../test/l10n_test.dart' as l10n_test;
import '../test/layer_search_test.dart' as layer_search_test;
import '../test/library_files_test.dart' as library_files_test;
import '../test/library_test.dart' as library_test;
import '../test/live_test.dart' as live_test;
import '../test/live_ui_test.dart' as live_ui_test;
import '../test/main_update_test.dart' as main_update_test;
import '../test/mcp_test.dart' as mcp_test;
import '../test/news_test.dart' as news_test;
import '../test/online_test.dart' as online_test;
import '../test/package_test.dart' as package_test;
import '../test/paint_test.dart' as paint_test;
import '../test/path_data_test.dart' as path_data_test;
import '../test/path_editor_test.dart' as path_editor_test;
import '../test/pdf_test.dart' as pdf_test;
import '../test/pipette_test.dart' as pipette_test;
import '../test/plugin_desk_test.dart' as plugin_desk_test;
import '../test/plugin_test.dart' as plugin_test;
import '../test/pixel_grid_test.dart' as pixel_grid_test;
import '../test/props_test.dart' as props_test;
import '../test/prototype_test.dart' as prototype_test;
import '../test/quick_edit_test.dart' as quick_edit_test;
import '../test/readme_test.dart' as readme_test;
import '../test/remote_file_test.dart' as remote_file_test;
import '../test/render_cases_test.dart' as render_cases_test;
import '../test/render_test.dart' as render_test;
import '../test/scale_test.dart' as scale_test;
import '../test/selection_survey_test.dart' as selection_survey_test;
import '../test/settings_test.dart' as settings_test;
import '../test/shape_map_test.dart' as shape_map_test;
import '../test/shapes_test.dart' as shapes_test;
import '../test/shared_library_test.dart' as shared_library_test;
import '../test/shots_test.dart' as shots_test;
import '../test/sidebar_test.dart' as sidebar_test;
import '../test/spec_test.dart' as spec_test;
import '../test/stroke_path_test.dart' as stroke_path_test;
import '../test/stroke_test.dart' as stroke_test;
import '../test/structure_test.dart' as structure_test;
import '../test/styled_text_test.dart' as styled_text_test;
import '../test/svg_import_test.dart' as svg_import_test;
import '../test/svg_path_test.dart' as svg_path_test;
import '../test/swap_test.dart' as swap_test;
import '../test/system_page_test.dart' as system_page_test;
import '../test/tabs_test.dart' as tabs_test;
import '../test/text_edit_test.dart' as text_edit_test;
import '../test/text_format_test.dart' as text_format_test;
import '../test/text_outline_test.dart' as text_outline_test;
import '../test/tiles_test.dart' as tiles_test;
import '../test/token_changes_test.dart' as token_changes_test;
import '../test/token_files_test.dart' as token_files_test;
import '../test/token_source_test.dart' as token_source_test;
import '../test/token_test.dart' as token_test;
import '../test/touch_test.dart' as touch_test;
import '../test/transfer_test.dart' as transfer_test;
import '../test/unsaved_test.dart' as unsaved_test;
import '../test/update_check_test.dart' as update_check_test;
import '../test/variant_test.dart' as variant_test;
import '../test/versions_test.dart' as versions_test;
import '../test/widget_test.dart' as widget_test;

const _wanted = String.fromEnvironment('TESTS');

final Map<String, void Function()> _tests = {
  'accounts': accounts_test.main,
  'arrange': arrange_test.main,
  'background_blur': background_blur_test.main,
  'bool': bool_test.main,
  'clipboard_writer': clipboard_writer_test.main,
  'comments': comments_test.main,
  'comments_ui': comments_ui_test.main,
  'component': component_test.main,
  'constraints': constraints_test.main,
  'crop': crop_test.main,
  'dashboard': dashboard_test.main,
  'dashboard_ui': dashboard_ui_test.main,
  'desktop': desktop_test.main,
  'document': document_test.main,
  'duplicate': duplicate_test.main,
  'editor': editor_test.main,
  'expression': expression_test.main,
  'file_merge': file_merge_test.main,
  'file_rename': file_rename_test.main,
  'flex': flex_test.main,
  'focus': focus_test.main,
  'font_store': font_store_test.main,
  'grid': grid_test.main,
  'guide': guide_test.main,
  'history': history_test.main,
  'inner_shadow': inner_shadow_test.main,
  'key_map': key_map_test.main,
  'l10n': l10n_test.main,
  'layer_search': layer_search_test.main,
  'library_files': library_files_test.main,
  'library': library_test.main,
  'live': live_test.main,
  'live_ui': live_ui_test.main,
  'main_update': main_update_test.main,
  'mcp': mcp_test.main,
  'news': news_test.main,
  'online': online_test.main,
  'package': package_test.main,
  'paint': paint_test.main,
  'path_data': path_data_test.main,
  'path_editor': path_editor_test.main,
  'pdf': pdf_test.main,
  'pipette': pipette_test.main,
  'plugin': plugin_test.main,
  'plugin_desk': plugin_desk_test.main,
  'pixel_grid': pixel_grid_test.main,
  'props': props_test.main,
  'prototype': prototype_test.main,
  'quick_edit': quick_edit_test.main,
  'readme': readme_test.main,
  'remote_file': remote_file_test.main,
  'render_cases': render_cases_test.main,
  'render': render_test.main,
  'scale': scale_test.main,
  'selection_survey': selection_survey_test.main,
  'settings': settings_test.main,
  'shape_map': shape_map_test.main,
  'shapes': shapes_test.main,
  'shared_library': shared_library_test.main,
  'shots': shots_test.main,
  'sidebar': sidebar_test.main,
  'spec': spec_test.main,
  'stroke_path': stroke_path_test.main,
  'stroke': stroke_test.main,
  'structure': structure_test.main,
  'styled_text': styled_text_test.main,
  'svg_import': svg_import_test.main,
  'svg_path': svg_path_test.main,
  'swap': swap_test.main,
  'system_page': system_page_test.main,
  'tabs': tabs_test.main,
  'text_edit': text_edit_test.main,
  'text_format': text_format_test.main,
  'text_outline': text_outline_test.main,
  'tiles': tiles_test.main,
  'token_changes': token_changes_test.main,
  'token_files': token_files_test.main,
  'token_source': token_source_test.main,
  'token': token_test.main,
  'touch': touch_test.main,
  'transfer': transfer_test.main,
  'unsaved': unsaved_test.main,
  'update_check': update_check_test.main,
  'variant': variant_test.main,
  'versions': versions_test.main,
  'widget': widget_test.main,
};

Future<void> main() async {
  if (!Platform.isWindows) _setEnvironment('FLUTTER_TEST', 'true');
  final binding = TestWidgetsFlutterBinding.ensureInitialized();
  final folder = await _folder();
  Directory.current = folder;
  final log = File('$folder/tests.txt')..writeAsStringSync('');
  final wanted = _wanted.isEmpty ? _tests.keys : _wanted.split(',');
  runZoned(
    () {
      // The window of `flutter test`, otherwise it would be the real one here.
      setUp(() {
        binding.platformDispatcher.implicitView!
          ..physicalSize = const Size(2400, 1800)
          ..devicePixelRatio = 3;
        final messenger = binding.defaultBinaryMessenger;
        messenger.allMessagesHandler = (channel, handler, message) {
          if (handler != null) return handler(message);
          return channel == 'flutter/assets'
              ? messenger.delegate.send(channel, message)
              : null;
        };
      });
      for (final name in wanted) {
        group(name, _tests[name]!);
      }
    },
    zoneSpecification: ZoneSpecification(
      print: (self, parent, zone, line) {
        parent.print(zone, 'TEST $line');
        log.writeAsStringSync('$line\n', mode: FileMode.append);
      },
    ),
  );
}

/// This tells `flutter_test` that it should run with an artificial clock, and
/// Flutter that it should take itself for Android. Has to be there before both.
void _setEnvironment(String name, String value) {
  final process = DynamicLibrary.process();
  final reserve = process
      .lookupFunction<
        Pointer<Uint8> Function(UintPtr),
        Pointer<Uint8> Function(int)
      >('malloc');
  final set = process
      .lookupFunction<
        Int32 Function(Pointer<Uint8>, Pointer<Uint8>, Int32),
        int Function(Pointer<Uint8>, Pointer<Uint8>, int)
      >('setenv');
  Pointer<Uint8> text(String value) {
    final bytes = [...utf8.encode(value), 0];
    return reserve(bytes.length)..asTypedList(bytes.length).setAll(0, bytes);
  }

  set(text(name), text(value), 1);
}

/// Folder that `check_files.dart` has remembered.
Future<String> _folder() async {
  final memo = File(
    '${(await getApplicationSupportDirectory()).path}/check.json',
  );
  final permit = asJson(jsonDecode(memo.readAsStringSync()))!['permit'];
  // Not through `usePermit`, in tests the app takes itself for a tablet.
  final folder = await DesktopWindow.channel.invokeMethod<String>(
    'usePermit',
    base64Decode(permit! as String),
  );
  if (folder == null) throw StateError('The folder is not accessible.');
  return folder;
}
