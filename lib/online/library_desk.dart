import 'dart:async';

import 'package:flutter/foundation.dart';

import '../editor/editor_controller.dart';
import '../editor/library_update.dart';
import '../l10n/l10n.dart';
import '../model/document.dart';
import 'live_sync.dart';
import 'penpot_client.dart';
import 'remote_file.dart';

/// Libraries of a file on the server: link, unlink, publish the file itself and
/// take over what is new from them.
///
/// Only the server knows which file uses which library. As in Penpot, linking
/// and publishing take effect at once and do not belong to the history.
class LibraryDesk extends ChangeNotifier {
  LibraryDesk(this._editor, this._sync);

  final EditorController _editor;
  final LiveSync _sync;
  RemoteDocument? _remote;

  /// Updates in libraries often come in bursts.
  static const Duration _delay = Duration(seconds: 1);

  /// Without a live connection, the editor asks this often.
  static const Duration _poll = Duration(seconds: 30);

  Timer? _timer;
  Timer? _pollTimer;

  bool get isAvailable => _remote != null;
  bool get isShared => _remote?.isShared ?? false;

  /// Shared files of the team. `null` as long as they are not there yet.
  List<SharedLibrary>? get shared => _shared;
  List<SharedLibrary>? _shared;

  /// Libraries of the open file.
  List<LibraryLink> get links => _links;
  List<LibraryLink> _links = const [];

  /// What can be taken over.
  List<LibraryUpdate> get updates => _updates;
  List<LibraryUpdate> _updates = const [];

  /// Times that the server does not know yet.
  final Map<String, DateTime> _synced = {};
  DateTime? _ignored;
  bool _knowsIgnored = false;

  /// Libraries whose update has not been saved yet.
  final Set<String> _unmarked = {};

  /// Versions for which the editor has already reloaded.
  final Map<String, FileRevision> _fetched = {};

  void attach(RemoteDocument? remote) {
    if (identical(remote, _remote)) return;
    _remote = remote;
    _timer?.cancel();
    _timer = null;
    _pollTimer?.cancel();
    _shared = null;
    _links = const [];
    _updates = const [];
    _synced.clear();
    _unmarked.clear();
    _fetched.clear();
    _ignored = null;
    _knowsIgnored = false;
    if (remote != null) {
      if (!remote.client.isLive) {
        _pollTimer = Timer.periodic(_poll, (_) => unawaited(_quietly(check)));
      }
      checkSoon();
    }
    notifyListeners();
  }

  @override
  void dispose() {
    _timer?.cancel();
    _pollTimer?.cancel();
    _remote = null;
    super.dispose();
  }

  /// Checks right away whether there is anything new.
  void checkSoon() {
    if (_remote == null) return;
    // Not again immediately after loading a large file.
    final wait = _sync.quietUntil.difference(DateTime.now());
    _timer ??= Timer(wait > _delay ? wait : _delay, () {
      _timer = null;
      unawaited(_quietly(check));
    });
  }

  /// What fails in the background is tried again later by the editor.
  Future<void> _quietly(Future<void> Function() action) async {
    try {
      await action();
    } on Object catch (error) {
      debugPrint('Libraries: $error');
    }
  }

  Set<String> _filesIn(PenpotDocument document) => {
    for (final page in document.pages) page.fileId,
  };

  /// Asks the server for the libraries of the file and works out what can be
  /// taken over from them.
  Future<void> check() async {
    final remote = _remote;
    if (remote == null) return;
    if (_filesIn(remote.base).length < 2 && _links.isEmpty) {
      return _show(const [], const []);
    }
    final links = await remote.client.librariesOf(remote.file.id);
    if (!identical(remote, _remote)) return;
    if (_isOutdated(remote.base, links)) {
      _links = links;
      notifyListeners();
      // Afterwards it starts here once more.
      return _sync.refresh();
    }
    final fresh = [
      for (final link in links)
        if (link.modified?.isAfter(_sinceOf(link)) ?? false) link,
    ];
    if (fresh.isNotEmpty && !_knowsIgnored) {
      final ignored = await remote.client.ignoredUntil(remote.file.id);
      if (!identical(remote, _remote)) return;
      _knowsIgnored = true;
      if (ignored != null && ignored.isAfter(_ignored ?? _never)) {
        _ignored = ignored;
      }
    }
    final document = _editor.document;
    if (document == null) return;
    _show(links, [
      for (final link in fresh)
        ?libraryUpdate(
          document,
          remote.file.id,
          link.id,
          _sinceOf(link),
          fonts: _editor.fonts.fonts,
        ),
    ]);
  }

  void _show(List<LibraryLink> links, List<LibraryUpdate> updates) {
    if (_links.isEmpty &&
        links.isEmpty &&
        _updates.isEmpty &&
        updates.isEmpty) {
      return;
    }
    _links = links;
    _updates = updates;
    notifyListeners();
  }

  static final DateTime _never = DateTime.fromMillisecondsSinceEpoch(0);

  /// From when on a change to [link] is new.
  DateTime _sinceOf(LibraryLink link) => [
    link.synced ?? _never,
    _synced[link.id] ?? _never,
    _ignored ?? _never,
  ].reduce((a, b) => a.isAfter(b) ? a : b);

  /// Whether a library is missing in the package, is not needed or is older
  /// than on the server.
  bool _isOutdated(PenpotDocument document, List<LibraryLink> links) {
    final known = _filesIn(document)..remove(_remote!.file.id);
    var isOutdated = !setEquals(known, {for (final link in links) link.id});
    for (final link in links) {
      if (_remote!.libraryRevision(link.id) != link.revision) isOutdated = true;
    }
    // If loading does not help, it stays that way.
    final asked = {for (final link in links) link.id: link.revision};
    if (!isOutdated || mapEquals(asked, _fetched)) return false;
    _fetched
      ..clear()
      ..addAll(asked);
    return true;
  }

  // --- Linking --------------------------------------------------------------

  /// Loads the list of shared libraries.
  Future<void> loadShared() async {
    final remote = _remote;
    if (remote == null) return;
    final shared = await remote.client.sharedLibraries(remote.file.teamId);
    if (!identical(remote, _remote)) return;
    _shared = shared;
    notifyListeners();
  }

  Future<void> link(String id) async {
    final remote = _remote;
    if (remote == null) return;
    await remote.client.linkLibrary(remote.file.id, id);
    await _reload(remote);
  }

  /// Unlinks the library [id] from the file. Colors and typographies keep their
  /// appearance and lose the reference. Copies stay as they are.
  Future<void> unlink(String id) async {
    final remote = _remote;
    if (remote == null) return;
    await remote.client.unlinkLibrary(remote.file.id, id);
    if (!identical(remote, _remote)) return;
    if (_editor.page?.fileId == id) _editor.selectPage(0);
    if (_editor.libraryOf(remote.file.id).tokenStore.sourceId == id) {
      _editor.tokens.takeFrom(remote.file.id);
    }
    _editor.replaceDocument(
      tr('Disconnect library'),
      (document) => detachedFrom(document, remote.file.id, id),
    );
    await _reload(remote);
  }

  Future<void> _reload(RemoteDocument remote) async {
    if (!identical(remote, _remote)) return;
    await _sync.reload();
    await check();
  }

  /// Publishes the open file as a library or takes that back.
  Future<void> share({required bool isShared}) async {
    final remote = _remote;
    if (remote == null) return;
    await remote.client.share(remote.file.id, isShared: isShared);
    remote.isShared = isShared;
    if (identical(remote, _remote)) notifyListeners();
  }

  /// Names of the files that use the open one as a library.
  Future<List<String>> users() async {
    final remote = _remote;
    return remote == null ? const [] : remote.client.usersOf(remote.file.id);
  }

  // --- Taking over updates --------------------------------------------------

  /// Takes over the current state of the libraries [ids], if not given
  /// everything that is pending. One step in the history.
  void update([List<String>? ids]) {
    final remote = _remote;
    if (remote == null) return;
    final wanted = ids ?? [for (final update in _updates) update.id];
    final fileId = remote.file.id;
    _editor.replaceDocument(tr('Update library'), (document) {
      final fonts = [
        ..._editor.fonts.fonts,
        ..._editor.fonts.usedIn(document),
      ];
      var next = document;
      for (final id in wanted) {
        next = updatedFrom(next, fileId, id, fonts: fonts);
      }
      return looksDifferent(document, next, fileId) ? next : document;
    });
    // The clock here can differ from the one on the server.
    for (final link in _links) {
      if (!wanted.contains(link.id)) continue;
      _synced[link.id] = link.modified ?? DateTime.now();
      _unmarked.add(link.id);
    }
    _updates = [
      for (final update in _updates)
        if (!wanted.contains(update.id)) update,
    ];
    notifyListeners();
  }

  /// Does not want to know about what is currently pending. Penpot in the
  /// browser respects this too.
  Future<void> ignore() async {
    final remote = _remote;
    if (remote == null) return;
    final now = _ignored = [
      DateTime.now(),
      for (final link in _links) ?link.modified,
    ].reduce((a, b) => a.isAfter(b) ? a : b);
    _updates = const [];
    notifyListeners();
    await _quietly(() => remote.client.ignoreUpdates(remote.file.id, now));
  }

  /// The file is saved. Now it counts as up to date on the server too.
  void saved() {
    final remote = _remote;
    if (remote == null) return;
    // Whoever changes a library from here has its latest state. Unless someone
    // else has changed something there too.
    _unmarked.addAll(
      remote.takeSavedLibraries().where(
        (id) => _updates.every((update) => update.id != id),
      ),
    );
    for (final id in _unmarked) {
      unawaited(_quietly(() => remote.client.markSynced(remote.file.id, id)));
    }
    _unmarked.clear();
  }
}
