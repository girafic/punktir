import 'package:flutter/foundation.dart';

import '../l10n/l10n.dart';
import '../model/document.dart';
import 'live_sync.dart';
import 'penpot_client.dart';
import 'remote_file.dart';
import 'versions.dart';

/// Versions of the open file on the server, after Penpot's
/// `data/workspace/versions.cljs`.
class VersionDesk extends ChangeNotifier {
  VersionDesk(this._sync, {required this.onNotice, required this.onSave});

  final LiveSync _sync;
  final ValueChanged<String> onNotice;

  /// Brings unsaved changes to the server. `false` if that was not possible.
  final Future<bool> Function() onSave;

  RemoteDocument? _remote;

  bool get isAvailable => _remote != null;

  /// `null` as long as they have not been loaded.
  List<FileVersion>? get versions => _versions;
  List<FileVersion>? _versions;

  /// Why there is no list.
  String? get problem => _problem;
  String? _problem;

  /// Version whose name is being changed.
  String? get editing => _editing;
  String? _editing;
  set editing(String? id) {
    if (id == _editing) return;
    _editing = id;
    notifyListeners();
  }

  /// Only versions of this person, all if not given.
  String? get author => _author;
  String? _author;
  set author(String? id) {
    _author = id;
    notifyListeners();
  }

  /// Who has created versions by hand.
  Set<String> get authors => {
    for (final version in _versions ?? const <FileVersion>[])
      if (version.isPinned) ?version.authorId,
  };

  List<VersionEntry> get entries => VersionEntry.of([
    for (final version in _versions ?? const <FileVersion>[])
      if (_author == null || version.isPinned && version.authorId == _author)
        version,
  ]);

  void attach(RemoteDocument? remote) {
    if (identical(remote, _remote)) return;
    _remote = remote;
    _versions = null;
    _problem = _editing = _author = null;
    notifyListeners();
  }

  @override
  void dispose() {
    _remote = null;
    super.dispose();
  }

  Future<void> refresh() async {
    final remote = _remote;
    if (remote == null) return;
    try {
      final versions = await remote.client.versions(remote.file.id);
      if (!identical(remote, _remote)) return;
      _versions = versions;
      _problem = null;
    } on PenpotServerException catch (error) {
      if (!identical(remote, _remote)) return;
      // What is there already stays.
      if (_versions == null) _problem = error.message;
    }
    notifyListeners();
  }

  /// Does something on the server and shows what applies afterwards.
  Future<void> _run(
    Future<void> Function(PenpotClient client, String fileId) action,
  ) async {
    final remote = _remote;
    if (remote == null) return;
    try {
      await action(remote.client, remote.file.id);
    } on PenpotServerException catch (error) {
      onNotice(error.message);
    }
    if (identical(remote, _remote)) await refresh();
  }

  /// Keeps the current state. The version gets its name afterwards.
  Future<void> create() async {
    if (!await onSave()) {
      return onNotice(
        tr('The version is created once your changes are saved.'),
      );
    }
    await _run((client, fileId) async {
      _editing = await client.createVersion(
        fileId,
        FileVersion.dayOf(DateTime.now()),
      );
    });
  }

  Future<void> rename(FileVersion version, String label) => _run(
    (client, fileId) => client.renameVersion(fileId, version.id, label),
  );

  /// Keeps an automatically saved version.
  Future<void> pin(FileVersion version) => _run((client, fileId) async {
    await client.renameVersion(
      fileId,
      version.id,
      FileVersion.dayOf(version.created),
    );
    _editing = version.id;
  });

  Future<void> delete(FileVersion version) =>
      _run((client, fileId) => client.deleteVersion(fileId, version.id));

  Future<void> lock(FileVersion version, {required bool isLocked}) => _run(
    (client, fileId) =>
        client.lockVersion(fileId, version.id, isLocked: isLocked),
  );

  /// Loads [version] for viewing.
  Future<PenpotDocument> open(FileVersion version) {
    final remote = _remote!;
    return remote.client.version(
      version.id,
      fileId: remote.file.id,
      current: remote.base,
    );
  }

  /// Restores [version] of the file. The server keeps the current state as an
  /// automatically saved version. `false` if it did not come to that.
  Future<bool> restore(FileVersion version) async {
    if (_remote == null) return false;
    if (!await onSave()) return false;
    await _sync.restore(version.id);
    await refresh();
    return true;
  }
}
