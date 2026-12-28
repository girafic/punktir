import 'dart:async';
import 'dart:ui';

import '../editor/editor_controller.dart';
import '../format/json_utils.dart';
import '../model/document.dart';
import '../model/shape.dart';
import '../online/comment_desk.dart';
import '../online/comments.dart';
import '../online/library_desk.dart';
import '../online/live_room.dart';
import '../online/live_sync.dart';
import '../online/remote_file.dart';
import '../online/version_desk.dart';
import '../online/versions.dart';
import '../render/canvas_renderer.dart';
import '../spec/export_files.dart';
import 'api/plugin_api.dart';
import 'api/wire.dart';
import 'plugin_network.dart';

/// The editor as a plugin finds it.
class EditorPluginHost implements PluginHost {
  EditorPluginHost({
    required this.editor,
    required this.renderer,
    required this.comments,
    required this.sync,
    required this.libraries,
    required this.versions,
    required this.remoteOf,
    required this.isDark,
    required this.canvasOf,
    required this.ready,
    required this.onSave,
    required this.onPlay,
  });

  final EditorController editor;
  final CanvasRenderer renderer;
  final CommentDesk comments;
  final LiveSync sync;
  final LibraryDesk libraries;
  final VersionDesk versions;
  final RemoteDocument? Function() remoteOf;
  final bool Function() isDark;
  final Size? Function() canvasOf;

  /// Waits for fonts that [Shape]s of the page are still missing.
  final Future<void> Function(PenpotPage page, Iterable<Shape> shapes) ready;
  final Future<bool> Function() onSave;
  final VoidCallback onPlay;

  @override
  Future<void> prepare() => sync.loadPluginData();

  @override
  String get theme => isDark() ? 'dark' : 'light';

  @override
  Size get canvasSize => canvasOf() ?? const Size(1000, 800);

  @override
  RemoteDocument? get remote => remoteOf();

  // --- People ---------------------------------------------------------------

  /// Without a server there is nobody, but plugins expect someone.
  static const PluginUser _nobody = (
    id: kRootId,
    name: 'Offline',
    avatar: null,
    color: '#7efff5',
    sessionId: kRootId,
    pointer: null,
    selection: {},
  );

  static String _hex(Color color) =>
      '#${(color.toARGB32() & 0xFFFFFF).toRadixString(16).padLeft(6, '0')}';

  String? _photo(CommentPerson? person) => person?.photoId == null
      ? null
      : '${remote?.client.server.resolve('assets/by-id/${person!.photoId}')}';

  PluginUser _userOf(CommentPerson? person, LivePerson? live) => (
    id: person?.id ?? live?.profileId ?? kRootId,
    name: person?.name ?? '',
    avatar: _photo(person),
    color: live == null ? _nobody.color : _hex(live.color),
    sessionId: live?.session ?? kRootId,
    pointer: live?.pageId == editor.page?.id ? live?.point : null,
    selection: const {},
  );

  @override
  PluginUser get user {
    if (remote == null) return _nobody;
    return _userOf(
      comments.me,
      sync.room?.people.where((one) => one.profileId == null).firstOrNull,
    );
  }

  @override
  List<PluginUser> get others => [
    for (final live in sync.room?.people ?? const <LivePerson>[])
      if (live.profileId != null)
        _userOf(comments.personWith(live.profileId), live),
  ];

  @override
  Json? person(String? id) {
    final person = comments.personWith(id);
    return person == null
        ? null
        : {
            'id': person.id,
            'name': person.name,
            'avatarUrl': _photo(person) ?? '',
          };
  }

  // --- File -----------------------------------------------------------------

  @override
  ({String base, String? team, String file}) get location {
    final remote = this.remote;
    return (
      base: '${remote?.client.server ?? 'https://design.penpot.app/'}',
      team: remote?.file.teamId,
      file: remote?.file.id ?? editor.page!.fileId,
    );
  }

  @override
  Future<CommentThread> addComment(Offset at, String content) =>
      comments.add(at, content);

  @override
  Future<void> refreshComments() => comments.refresh();

  @override
  Future<List<int>> download(String url) async {
    final uri = Uri.tryParse(url);
    if (uri == null || !(uri.isScheme('http') || uri.isScheme('https'))) {
      throw PluginError('Not a valid URL: $url');
    }
    return PluginNetwork(uri).load(uri);
  }

  @override
  Future<List<int>> export(PenpotPage page, Shape shape, Json spec) async {
    await ready(page, [shape]);
    return exportShape(
      editor.document!,
      page,
      shape,
      ExportSpec(spec),
      renderer: renderer,
    );
  }

  @override
  Future<bool> save() => onSave();

  @override
  Future<void> waitForSave(Duration limit) async {
    if (remote == null || !editor.isDirty) return;
    if (!sync.savesItself) {
      await onSave();
      return;
    }
    final done = Completer<void>();
    void look() {
      if (!editor.isDirty && !done.isCompleted) done.complete();
    }

    editor.addListener(look);
    try {
      await done.future.timeout(
        limit,
        onTimeout: () => throw const PluginError(
          'Timeout waiting for the changes to be saved',
        ),
      );
    } finally {
      editor.removeListener(look);
    }
  }

  @override
  Future<void> restore(FileVersion version) async {
    if (!await versions.restore(version)) {
      throw const PluginError('The version could not be restored');
    }
  }

  // --- Libraries ------------------------------------------------------------

  @override
  Future<List<Json>> sharedLibraries() async {
    if (remote == null) return const [];
    await libraries.loadShared();
    return [
      for (final library in libraries.shared ?? const [])
        {
          'id': library.id,
          'name': library.name,
          'numComponents': library.components,
          'numColors': library.colors,
          'numTypographies': library.typographies,
        },
    ];
  }

  @override
  Future<void> connectLibrary(String id) => libraries.link(id);

  @override
  void openViewer() => onPlay();
}
