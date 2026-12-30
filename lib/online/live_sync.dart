import 'dart:async';

import 'package:flutter/foundation.dart';

import '../editor/editor_controller.dart';
import '../l10n/l10n.dart';
import '../model/document.dart';
import 'file_merge.dart';
import 'live_room.dart';
import 'penpot_client.dart';
import 'remote_file.dart';

/// Keeps the editor and a file on the server in the same state.
///
/// What others save appears by itself, at once with a live connection,
/// otherwise after a few seconds. The editor saves own changes by itself as
/// soon as the user has confirmed that once.
class LiveSync extends ChangeNotifier {
  LiveSync(
    this._editor, {
    required this.onNotice,
    required this.onSaved,
    required this.onLoaded,
    required this.onLibrary,
    required this.onQuestion,
    required this.isBusy,
    this.onRight,
    this.onLine,
  }) {
    _editor.addListener(_onEdit);
  }

  final EditorController _editor;
  final ValueChanged<String> onNotice;

  /// On the server before, and there now.
  final void Function(PenpotDocument before, PenpotDocument after) onSaved;

  /// The whole file came anew.
  final VoidCallback onLoaded;

  /// Something has happened to a linked library.
  final VoidCallback onLibrary;

  /// Asks whether changes to shared libraries may go to the server.
  final Future<bool> Function(Set<String> libraries) onQuestion;

  /// Something has happened to what the account may do with the file.
  final ValueChanged<LiveRight>? onRight;

  /// The server cannot be reached any more, or again.
  final VoidCallback? onLine;

  /// Whether something is running that needs the file.
  final bool Function() isBusy;

  static const Duration _poll = Duration(seconds: 5);
  static const Duration _saveDelay = Duration(milliseconds: 500);
  static const Duration _retryDelay = Duration(seconds: 10);

  /// The editor does not report every release of the mouse.
  static const Duration _waitDelay = Duration(milliseconds: 250);

  RemoteDocument? _remote;

  /// Who is there. Missing without a live connection.
  LiveRoom? get room => _room;
  LiveRoom? _room;

  bool get _isLive => _room?.isConnected ?? false;

  /// Whether own changes go to the server by themselves.
  bool get savesItself => _savesItself;
  bool _savesItself = true;
  set savesItself(bool value) {
    if (value == _savesItself) return;
    _savesItself = value;
    _planSave();
    notifyListeners();
  }

  /// Someone wanted to save while the server could not be reached. That counts
  /// even if the editor does not save by itself.
  bool _isOwed = false;
  void owe() => _isOwed = true;

  /// Whether the changes go to the server without anybody doing something.
  bool get willSave =>
      (_savesItself || _isOwed) &&
      (_remote?.isAgreed ?? false) &&
      _editor.mayEdit &&
      _editor.isDirty;

  /// There is something new on the server that did not arrive by itself.
  bool get isBehind => _hasFailed && _hasNews && !_isOffline;
  bool _hasFailed = false;

  /// Whether the server cannot be reached. The work goes on here meanwhile.
  bool get isOffline => _isOffline;
  bool _isOffline = false;

  /// A single request can always get lost.
  int _misses = 0;

  /// The state here can be from long ago. Before saving, the editor has to know
  /// what the others have done since then.
  bool _isUnsure = false;

  final List<LiveNews> _incoming = [];
  bool _needsReload = false;
  bool get _hasNews => _needsReload || _incoming.isNotEmpty;

  bool _isWorking = false;
  Timer? _pollTimer;
  Timer? _saveTimer;
  Timer? _retryTimer;
  Timer? _waitTimer;

  /// Until then the editor does not ask. Large files need time.
  DateTime _quietUntil = DateTime(0);

  /// The server does not accept something. The editor only reports this once.
  bool _isRefused = false;

  void _refuse(PenpotServerException error) {
    if (!_isRefused) onNotice(error.message);
    _isRefused = true;
  }

  /// Libraries whose change the user does not want to save. As long as they are
  /// changed, the editor saves nothing by itself.
  final Set<String> _declined = {};
  bool _isAsking = false;

  void attach(RemoteDocument? remote) {
    if (identical(remote, _remote)) return;
    _remote = remote;
    _room?.dispose();
    _room = null;
    _incoming.clear();
    _declined.clear();
    _needsReload = _hasFailed = _isRefused = _isOffline = _isUnsure = false;
    _isOwed = false;
    _misses = 0;
    _quietUntil = DateTime(0);
    _pollTimer?.cancel();
    _saveTimer?.cancel();
    _retryTimer?.cancel();
    _waitTimer?.cancel();
    if (remote != null) {
      _openRoom(remote);
      _pollTimer = Timer.periodic(_poll, (_) => unawaited(_look()));
    }
    notifyListeners();
  }

  void _openRoom(RemoteDocument remote) {
    if (!remote.client.isLive) return;
    _room = LiveRoom(
      client: remote.client,
      file: remote.file,
      session: remote.session,
      onChange: (change) {
        _incoming.add((library: null, change: change));
        unawaited(_catchUp());
      },
      onLibrary: (id, change) {
        if (!remote.base.entries.containsKey('files/$id.json')) return;
        _incoming.add((library: id, change: change));
        unawaited(_catchUp());
      },
      onOpen: () => unawaited(_check()),
      onRestored: () => unawaited(_check()),
      onRight: (right) => onRight?.call(right),
    );
  }

  /// The attached file comes from this device. With [isOffline] that is because
  /// its server cannot be reached.
  void resume({required bool isOffline}) {
    if (_remote == null) return;
    _isUnsure = true;
    if (isOffline) {
      _cut();
    } else {
      unawaited(_check());
    }
  }

  /// Someone has logged in again.
  void renew(PenpotClient client) {
    final remote = _remote;
    if (remote == null || identical(remote.client, client)) return;
    remote.client = client;
    _room?.dispose();
    _room = null;
    _openRoom(remote);
    _isRefused = false;
    notifyListeners();
    unawaited(_check());
  }

  void _missed() {
    if (++_misses > 1) _cut();
  }

  void _cut() {
    _isUnsure = true;
    if (_isOffline) return;
    _isOffline = true;
    _saveTimer?.cancel();
    notifyListeners();
    onLine?.call();
  }

  void _reached() {
    _misses = 0;
    _isUnsure = false;
    if (_isOffline) {
      _isOffline = false;
      notifyListeners();
      onLine?.call();
    }
    _planSave();
  }

  @override
  void dispose() {
    _editor.removeListener(_onEdit);
    _pollTimer?.cancel();
    _saveTimer?.cancel();
    _retryTimer?.cancel();
    _waitTimer?.cancel();
    _room?.dispose();
    _remote = null;
    super.dispose();
  }

  /// In the middle of dragging, typing or drawing, changes of others wait.
  bool get _isFree =>
      !isBusy() &&
      !_editor.isInteracting &&
      _editor.editingTextId == null &&
      !_editor.paths.isActive &&
      _editor.paths.sketch == null;

  void _onEdit() {
    if (_remote == null) return;
    if (_hasNews && !_hasFailed && _isFree) unawaited(_catchUp());
    _planSave();
  }

  // --- From the others ------------------------------------------------------

  /// Every few seconds.
  Future<void> _look() async {
    if (_isWorking || isBusy()) return;
    if (_hasNews) {
      if (!_hasFailed && _isFree) await _catchUp();
    } else if ((!_isLive || _isOffline || _isUnsure) &&
        !DateTime.now().isBefore(_quietUntil)) {
      await _check();
    }
  }

  /// Until then it is not worthwhile to load the whole file again.
  DateTime get quietUntil => _quietUntil;

  /// Reloads the whole file as soon as it is convenient.
  void refresh() {
    if (_remote == null) return;
    _needsReload = true;
    unawaited(_catchUp());
  }

  bool _isRestoring = false;

  /// Restores the version [id] of the file and reloads it. The steps in the
  /// history no longer fit afterwards, Penpot forgets them too.
  Future<void> restore(String id) async {
    final remote = _remote;
    if (remote == null) return;
    _isRestoring = true;
    try {
      await remote.restore(id);
      if (!identical(remote, _remote)) return;
      await reload();
    } finally {
      _isRestoring = false;
    }
    _editor.clearHistory();
  }

  /// Asks whether there is a different state by now.
  Future<void> _check() async {
    final remote = _remote;
    if (remote == null || _isRestoring) return;
    try {
      final hasNews = await remote.hasNews();
      if (!identical(remote, _remote)) return;
      if (hasNews) _needsReload = true;
      _reached();
      if (hasNews) await _catchUp();
    } on ServerUnreachable {
      if (identical(remote, _remote)) _missed();
    } on LoginRefused catch (error) {
      if (identical(remote, _remote)) _refuse(error);
    } on Object {
      // It will be noticed when saving anyway.
    }
  }

  /// Catches up on what is pending.
  Future<void> _catchUp() async {
    final remote = _remote;
    if (remote == null || _isWorking) return;
    _isWorking = true;
    try {
      while (_hasNews && _isFree && identical(remote, _remote)) {
        if (_needsReload) {
          _needsReload = false;
          final watch = Stopwatch()..start();
          final isTaken = await remote.reload(
            (news) => identical(remote, _remote) && _apply(news),
          );
          _quietUntil = DateTime.now().add(watch.elapsed * 4);
          if (!isTaken) {
            _needsReload = true;
            break;
          }
          onLoaded();
        } else {
          final next = _incoming.first;
          final (:library, :change) = next;
          bool apply(FileMerge news) =>
              identical(remote, _remote) && _apply(news);
          switch (await (library == null
              ? remote.take(change, apply)
              : remote.takeLibrary(library, change, apply))) {
            case Taken.yes:
              _incoming.remove(next);
              if (library != null) onLibrary();
            case Taken.later:
              break;
            case Taken.no:
              // The file then also contains everything that came afterwards.
              _incoming.clear();
              _needsReload = true;
          }
        }
      }
      if (_hasFailed) {
        _hasFailed = false;
        notifyListeners();
      }
      if (_isOffline && !_hasNews) _reached();
    } on Object catch (error) {
      debugPrint('Applying changes: $error');
      if (!identical(remote, _remote)) return;
      _needsReload = _hasFailed = true;
      if (error is ServerUnreachable) _missed();
      notifyListeners();
      _retryTimer?.cancel();
      _retryTimer = Timer(_retryDelay, () => unawaited(_catchUp()));
    } finally {
      _isWorking = false;
    }
    if (_hasNews && !_hasFailed) {
      _waitTimer?.cancel();
      _waitTimer = Timer(_waitDelay, () => unawaited(_catchUp()));
    }
    _planSave();
  }

  bool _apply(FileMerge news) {
    if (!_isFree || _editor.document == null) return false;
    final wasDirty = _editor.isDirty;
    _merge(news);
    final names = news.overruled.toList();
    if (wasDirty && names.isNotEmpty) {
      onNotice(
        tr(
          'For {0}{1} your version applies, both of you had changed something '
          'there.',
          [
            names.take(3).map((name) => tr('“{0}”', [name])).join(', '),
            names.length > 3 ? tr(' and {0} more', [names.length - 3]) : '',
          ],
        ),
      );
    }
    return true;
  }

  void _merge(FileMerge news) {
    final before = _editor.document!;
    _editor.takeOver(news.merge(before), news.carry);
    _editor.tokens.follow(before);
  }

  /// Catches up on what plugins have stored with the file.
  Future<void> loadPluginData() async {
    final remote = _remote;
    await remote?.loadPluginData(
      (news) => identical(remote, _remote) && _apply(news),
    );
  }

  /// Takes over the state of the server now. Throws if that is not possible.
  Future<void> reload() async {
    final remote = _remote;
    if (remote == null) return;
    _incoming.clear();
    _needsReload = false;
    final isTaken = await remote.reload((news) {
      if (!identical(remote, _remote) || _editor.document == null) return false;
      _merge(news);
      return true;
    });
    if (!isTaken) return;
    _hasFailed = false;
    onLoaded();
    notifyListeners();
    _reached();
  }

  // --- Own things -----------------------------------------------------------

  void _planSave() {
    final remote = _remote;
    if (remote == null || _isOffline || _isUnsure || !willSave) {
      _saveTimer?.cancel();
      return;
    }
    _saveTimer?.cancel();
    _saveTimer = Timer(_saveDelay, () => unawaited(_save(remote)));
  }

  Future<void> _save(RemoteDocument remote) async {
    if (!identical(remote, _remote) || !_editor.isDirty) return;
    if (!_isFree || _isWorking || _needsReload || _isUnsure) return _planSave();
    final document = _editor.document!;
    final before = remote.base;
    _isWorking = true;
    try {
      await remote.save(
        document,
        isLive: _isLive,
        approved: _editor.libraries.approved,
      );
      if (!identical(remote, _remote)) return;
      _isRefused = false;
      _declined.clear();
      onSaved(before, document);
      // What was changed in the meantime is not up there yet.
      if (identical(_editor.document, document)) {
        _editor.markSaved();
        _isOwed = false;
      }
      if (remote.isStale) _needsReload = true;
    } on RemoteQuestion catch (question) {
      unawaited(_ask(remote, question.libraries));
      return;
    } on RemoteConflict {
      _needsReload = true;
    } on RemoteRefusal catch (error) {
      return _refuse(error);
    } on Object catch (error) {
      debugPrint('Saving: $error');
      if (!identical(remote, _remote)) return;
      if (error is ServerUnreachable) _missed();
      if (error is LoginRefused) _refuse(error);
      _retryTimer?.cancel();
      _retryTimer = Timer(_retryDelay, _planSave);
      return;
    } finally {
      _isWorking = false;
    }
    if (!identical(remote, _remote)) return;
    if (_hasNews) await _catchUp();
    _planSave();
  }

  Future<void> _ask(RemoteDocument remote, Set<String> libraries) async {
    if (_isAsking || _declined.containsAll(libraries)) return;
    _isAsking = true;
    final isAgreed = await onQuestion(libraries);
    _isAsking = false;
    if (!identical(remote, _remote)) return;
    if (isAgreed) {
      _editor.libraries.approved.addAll(libraries);
      _planSave();
    } else {
      _declined.addAll(libraries);
    }
  }

  /// Saved by hand, afterwards it continues by itself.
  void saved() {
    _isRefused = _isOwed = false;
    _declined.clear();
    _reached();
    if (_remote?.isStale ?? false) {
      _needsReload = true;
      unawaited(_catchUp());
    }
  }
}
