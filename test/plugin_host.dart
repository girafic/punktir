import 'dart:convert';
import 'dart:typed_data';
import 'dart:ui';

import 'package:punktir/editor/editor_controller.dart';
import 'package:punktir/format/json_utils.dart';
import 'package:punktir/model/document.dart';
import 'package:punktir/model/shape.dart';
import 'package:punktir/online/comments.dart';
import 'package:punktir/online/remote_file.dart';
import 'package:punktir/online/versions.dart';
import 'package:punktir/plugins/api/plugin_api.dart';

/// The app the way a plugin finds it in the tests: without a server and
/// windows.
class FakePluginHost implements PluginHost {
  FakePluginHost(this.editor);

  final EditorController editor;
  final List<Json> exports = [];

  @override
  Future<void> prepare() async {}

  @override
  String theme = 'dark';

  @override
  Size get canvasSize => const Size(1200, 800);

  @override
  RemoteDocument? get remote => null;

  @override
  PluginUser? get user => (
    id: '6b1f4a3e-0000-4000-8000-000000000001',
    name: 'Anna',
    avatar: null,
    color: '#ff6fe0',
    sessionId: '6b1f4a3e-0000-4000-8000-000000000002',
    pointer: null,
    selection: const {},
  );

  @override
  List<PluginUser> get others => const [];

  @override
  ({String base, String? team, String file}) get location => (
    base: 'https://penpot.test/',
    team: 'team',
    file: editor.page!.fileId,
  );

  @override
  Future<CommentThread> addComment(Offset at, String content) =>
      throw UnimplementedError();

  @override
  Future<void> refreshComments() async {}

  @override
  Future<List<int>> download(String url) async =>
      url.startsWith('https://fonts.googleapis.com')
      ? utf8.encode("@font-face { font-family: 'Test'; }")
      : const [];

  @override
  Future<List<int>> export(PenpotPage page, Shape shape, Json spec) async {
    exports.add(spec);
    return Uint8List.fromList(const [137, 80, 78, 71]);
  }

  @override
  Future<bool> save() async => true;

  @override
  Future<void> waitForSave(Duration limit) async {}

  @override
  Json? person(String? id) => null;

  @override
  Future<void> restore(FileVersion version) async {}

  @override
  Future<List<Json>> sharedLibraries() async => const [];

  @override
  Future<void> connectLibrary(String id) async {}

  @override
  void openViewer() {}
}
