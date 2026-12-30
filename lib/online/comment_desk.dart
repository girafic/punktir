import 'dart:async';
import 'dart:math' as math;
import 'dart:ui';

import 'package:flutter/foundation.dart';

import '../editor/editor_controller.dart';
import '../format/json_utils.dart';
import '../l10n/l10n.dart';
import '../model/document.dart';
import '../model/matrix2d.dart';
import '../model/shape.dart';
import 'comments.dart';
import 'penpot_client.dart';
import 'remote_file.dart';

enum CommentScope {
  all('Show all comments'),
  yours('Show only your comments'),
  mentions('Show only your mentions');

  const CommentScope(this._label);

  final String _label;
  String get label => tr(_label);
}

/// Comments of the open file on the server, after Penpot's
/// `data/comments.cljs`. They do not belong to the document and are on the
/// server at once.
class CommentDesk extends ChangeNotifier implements PersonPhotos {
  CommentDesk(this._editor, {required this.onError});

  final EditorController _editor;

  /// Gets every error. If something lies above the editor, such as the
  /// prototype viewer, that one shows it in the meantime.
  ValueChanged<String> onError;

  RemoteDocument? _remote;

  /// Whether there can be comments for the open file.
  bool get isAvailable => _remote != null;

  Map<String, CommentThread> _threads = const {};
  Map<String, List<Comment>> _comments = {};
  CommentPerson? _me;
  List<CommentPerson> _members = const [];

  /// The own account, once it is known.
  CommentPerson? get me => _me;

  /// Someone from the team, `null` stands for oneself.
  CommentPerson? personWith(String? id) => id == null || id == _me?.id
      ? _me
      : _members.where((person) => person.id == id).firstOrNull;

  /// Who can be mentioned.
  List<CommentPerson> get members => _members;

  bool get hasUnread => _threads.values.any((thread) => thread.unread > 0);

  // --- What is visible ------------------------------------------------------

  CommentScope _scope = CommentScope.all;
  CommentScope get scope => _scope;
  set scope(CommentScope value) {
    _scope = value;
    notifyListeners();
  }

  bool _hidesResolved = false;
  bool get hidesResolved => _hidesResolved;
  set hidesResolved(bool value) {
    _hidesResolved = value;
    notifyListeners();
  }

  /// All after filtering, the latest change first.
  List<CommentThread> get visible => [
    for (final thread in _threads.values)
      if (_isShown(thread)) thread,
  ]..sort((a, b) => b.modified.compareTo(a.modified));

  bool _isShown(CommentThread thread) =>
      !(_hidesResolved && thread.isResolved) &&
      switch (_scope) {
        CommentScope.all => true,
        CommentScope.yours => thread.participants.contains(_me?.id),
        CommentScope.mentions => thread.mentions.contains(_me?.id),
      };

  /// Those of the open page.
  List<CommentThread> get onPage {
    final page = _editor.page;
    return [
      for (final thread in visible)
        if (page != null &&
            thread.pageId == page.id &&
            page.fileId == _remote?.file.id)
          thread,
    ];
  }

  /// The open thread.
  CommentThread? get open => switch (_threads[_openId]) {
    final thread? when _isShown(thread) => thread,
    _ => null,
  };
  String? _openId;

  List<Comment> commentsOf(CommentThread thread) =>
      _comments[thread.id] ?? const [];

  /// Position where a new comment is being written.
  Offset? get draft => _draft;
  Offset? _draft;

  /// Threads whose common bubble is currently fanned out.
  Set<String> get expanded => _expanded;
  Set<String> _expanded = const {};

  void expand(Iterable<CommentThread> threads) {
    _openId = null;
    _draft = null;
    _expanded = {for (final thread in threads) thread.id};
    notifyListeners();
  }

  void collapse() {
    if (_expanded.isEmpty) return;
    _expanded = const {};
    notifyListeners();
  }

  void startDraft(Offset at) {
    _openId = null;
    _expanded = const {};
    _draft = at;
    notifyListeners();
  }

  /// Closes one after the other, like Escape in Penpot. `false` if nothing was
  /// open.
  bool close() {
    if (_draft == null && _openId == null && _expanded.isEmpty) return false;
    if (_draft != null || _openId != null) {
      _draft = null;
      _openId = null;
    } else {
      _expanded = const {};
    }
    notifyListeners();
    return true;
  }

  // --- Loading --------------------------------------------------------------

  /// Switches to the file [remote], without one everything is empty.
  void attach(RemoteDocument? remote) {
    if (identical(remote, _remote)) return;
    _remote = remote;
    _threads = const {};
    _comments = {};
    _members = const [];
    _me = null;
    _openId = null;
    _draft = null;
    _expanded = const {};
    _photos.clear();
    notifyListeners();
    if (remote != null) unawaited(_start(remote));
  }

  Future<void> _start(RemoteDocument remote) async {
    _isCut = false;
    // One can still work without comments, so it stays silent.
    try {
      final others = remote.client.members(remote.file.teamId)..ignore();
      final me = await remote.client.me();
      final members = await others;
      if (!identical(remote, _remote)) return;
      _me = me;
      _members = members;
      await refresh();
    } on Object catch (error) {
      debugPrint('Comments: $error');
      _isCut = _me == null && error is ServerUnreachable;
    }
  }

  /// There was no connection when the file was opened.
  bool _isCut = false;

  /// Loads the state of the threads again, that of the open one too.
  Future<void> refresh() async {
    final remote = _remote;
    if (remote == null) return;
    final threads = await remote.client.commentThreads(remote.file.id);
    final openId = _openId;
    final open = threads.where((thread) => thread.id == openId).firstOrNull;
    final hasNews = open != null && open.modified != _threads[openId]?.modified;
    if (hasNews) {
      _comments = {
        ..._comments,
        open.id: await remote.client.comments(open.id),
      };
    }
    if (!identical(remote, _remote)) return;
    _threads = {for (final thread in threads) thread.id: thread};
    if (open == null && openId != null && openId == _openId) _openId = null;
    notifyListeners();
  }

  /// Like [refresh], without a network everything stays the same.
  Future<void> poll() async {
    final remote = _remote;
    if (remote != null && _isCut) return _start(remote);
    try {
      await refresh();
    } on Object catch (error) {
      debugPrint('Comments: $error');
    }
  }

  final Map<String, Future<Uint8List?>> _photos = {};

  @override
  Future<Uint8List?> photoOf(CommentPerson person) => switch (person.photoId) {
    null => Future.value(),
    final id => _photos[id] ??= () async {
      try {
        return await _remote?.client.asset(id);
      } on Object {
        return null;
      }
    }(),
  };

  // --- Changing -------------------------------------------------------------

  /// Runs [action] on the server and shows its state afterwards.
  Future<bool> _change(
    Future<void> Function(RemoteDocument remote) action,
  ) async {
    final remote = _remote;
    if (remote == null) return false;
    try {
      await action(remote);
      await refresh();
      return true;
    } on PenpotServerException catch (error) {
      onError(error.message);
    } on Object catch (error) {
      onError(tr('This did not work: {0}', [error]));
    }
    return false;
  }

  /// Opens a thread and marks it as seen.
  Future<void> show(CommentThread thread) async {
    _openId = thread.id;
    _draft = null;
    _expanded = const {};
    notifyListeners();
    await _change((remote) async {
      final comments = await remote.client.comments(thread.id);
      _comments = {..._comments, thread.id: comments};
      notifyListeners();
      await remote.client.markThreadRead(thread.id);
    });
  }

  /// Creates a thread at the draft.
  Future<bool> submitDraft(String content) async {
    final at = _draft;
    if (_editor.page == null || at == null) return false;
    return _change((remote) async {
      final id = await _create(remote, at, content);
      // Afterwards it is open, so one can keep writing.
      _comments = {..._comments, id: await remote.client.comments(id)};
      _draft = null;
      _openId = id;
    });
  }

  Future<String> _create(
    RemoteDocument remote,
    Offset at,
    String content,
  ) async {
    final page = _editor.page!;
    final place = _placeOf(remote, page, at);
    if (place == null) {
      throw PenpotServerException(
        tr('This page does not exist on the server yet. Please save first.'),
      );
    }
    final id = await remote.client.createThread(
      fileId: remote.file.id,
      pageId: page.id,
      boardId: place.boardId,
      position: place.position,
      content: content,
    );
    await remote.client.markThreadRead(id);
    await remote.pin([
      (id: id, pageId: page.id, boardId: place.boardId, at: place.position),
    ]);
    return id;
  }

  /// Creates a comment at [at] without opening it, for plugins.
  Future<CommentThread> add(Offset at, String content) async {
    final id = await _create(_remote!, at, content);
    await refresh();
    return _threads[id]!;
  }

  Future<bool> reply(CommentThread thread, String content) =>
      _change((remote) => remote.client.addComment(thread.id, content));

  Future<bool> edit(Comment comment, String content) =>
      _change((remote) => remote.client.editComment(comment.id, content));

  Future<bool> remove(CommentThread thread, Comment comment) =>
      _change((remote) async {
        await remote.client.deleteComment(comment.id);
        _comments = {
          ..._comments,
          thread.id: [
            for (final other in commentsOf(thread))
              if (other.id != comment.id) other,
          ],
        };
      });

  Future<bool> removeThread(CommentThread thread) => _change((remote) async {
    if (_openId == thread.id) _openId = null;
    await remote.client.deleteThread(thread.id);
  });

  Future<bool> resolve(CommentThread thread, {required bool isResolved}) {
    _threads = {
      ..._threads,
      thread.id: thread.copyWith(isResolved: isResolved),
    };
    notifyListeners();
    return _change(
      (remote) =>
          remote.client.resolveThread(thread.id, isResolved: isResolved),
    );
  }

  /// Moves a thread to the position [to] of the open page.
  Future<bool> move(CommentThread thread, Offset to) async {
    final page = _editor.page;
    final place = page == null ? null : _placeOf(_remote, page, to);
    if (place == null) return false;
    _threads = {
      ..._threads,
      thread.id: thread.copyWith(
        position: place.position,
        boardId: place.boardId,
      ),
    };
    _expanded = const {};
    notifyListeners();
    return _change((remote) async {
      await remote.client.moveThread(
        thread.id,
        position: place.position,
        boardId: place.boardId,
      );
      await remote.pin([
        (
          id: thread.id,
          pageId: thread.pageId,
          boardId: place.boardId,
          at: place.position,
        ),
      ]);
    });
  }

  // --- Position -------------------------------------------------------------

  /// Where [thread] is on the open page. If the board has moved since it was
  /// last saved, the thread moves along.
  Offset placeOn(PenpotPage page, CommentThread thread) =>
      _carried(_remote?.pageOf(thread.pageId), page, thread);

  /// Whether [thread] is visible on [board] in the prototype viewer.
  bool isOn(Shape board, PenpotPage page, CommentThread thread) {
    if (thread.pageId != page.id) return false;
    final isInside =
        thread.boardId == board.id ||
        page.ancestorsOf(thread.boardId).any((shape) => shape.id == board.id);
    return isInside &&
        board.selrect.contains(
          board.inverseMatrix.apply(placeOn(page, thread)),
        );
  }

  static Offset _carried(
    PenpotPage? before,
    PenpotPage now,
    CommentThread thread,
  ) {
    final from = before?[thread.boardId];
    final to = now[thread.boardId];
    if (from == null || to == null || from.isRoot || identical(from, to)) {
      return thread.position;
    }
    return _pin(from, to).apply(thread.position);
  }

  /// Follows moving and rotating of a board, but not its size, like
  /// `frame-pin-transform` in Penpot.
  static Matrix2D _pin(Shape from, Shape to) {
    Matrix2D move(Offset by) => Matrix2D(1, 0, 0, 1, by.dx, by.dy);
    final a = from.selrect.center;
    final b = to.selrect.center;
    return move(b)
        .multiply(to.transform)
        .multiply(move(-b))
        .multiply(move(to.selrect.topLeft - from.selrect.topLeft))
        .multiply(move(a))
        .multiply(from.transform.inverted())
        .multiply(move(-a));
  }

  /// Board at the position [at] and the position as the server knows it. `null`
  /// if the page does not exist there yet.
  static ({String boardId, Offset position})? _placeOf(
    RemoteDocument? remote,
    PenpotPage page,
    Offset at,
  ) {
    final before = remote?.pageOf(page.id);
    if (before == null) return null;
    String board(Shape parent) {
      for (final id in parent.children.reversed) {
        final child = page[id];
        if (child == null || child.hidden) continue;
        if (child.type == ShapeType.frame) {
          final inside = child.selrect.contains(child.inverseMatrix.apply(at));
          if (!inside) continue;
          // The server does not know new boards yet.
          return before[id] == null ? parent.id : board(child);
        }
        if (child.type == ShapeType.group) {
          final inner = board(child);
          if (inner != child.id) return inner;
        }
      }
      return parent.id;
    }

    final id = board(page.root);
    final from = before[id];
    final to = page[id];
    if (from == null || to == null || from.isRoot) {
      return (boardId: kRootId, position: at);
    }
    return (boardId: id, position: _pin(from, to).inverted().apply(at));
  }

  /// After saving: threads in moved boards get their new position on the
  /// server, those from deleted ones belong to the page afterwards.
  Future<void> follow(PenpotDocument before, PenpotDocument after) async {
    final remote = _remote;
    if (remote == null) return;
    if (_isCut) await _start(remote);
    if (!identical(remote, _remote)) return;
    final moved = movedIn(before, after, remote.file.id, _threads.values);
    if (moved.isEmpty) return;
    _threads = {
      ..._threads,
      for (final (:id, pageId: _, :boardId, :at) in moved)
        id: _threads[id]!.copyWith(position: at, boardId: boardId),
    };
    notifyListeners();
    await _change((remote) => moveThreads(remote, moved));
  }

  /// Which [threads] of the file [fileId] are elsewhere in [after].
  static List<PinnedThread> movedIn(
    PenpotDocument before,
    PenpotDocument after,
    String fileId,
    Iterable<CommentThread> threads,
  ) {
    PenpotPage? pageIn(PenpotDocument document, String id) => document.pages
        .where((page) => page.id == id && page.fileId == fileId)
        .firstOrNull;
    final moved = <PinnedThread>[];
    for (final thread in threads) {
      final now = pageIn(after, thread.pageId);
      if (now == null || thread.boardId == kRootId) continue;
      final board = now[thread.boardId] == null ? kRootId : thread.boardId;
      final at = _carried(pageIn(before, thread.pageId), now, thread);
      if (board == thread.boardId && (at - thread.position).distance < 0.01) {
        continue;
      }
      moved.add((id: thread.id, pageId: thread.pageId, boardId: board, at: at));
    }
    return moved;
  }

  // --- Bubbles --------------------------------------------------------------

  static const double _touching = 32;
  static const double _ringGap = 44;

  /// Combines threads whose bubbles overlap at [zoom], `group-bubbles` in
  /// Penpot.
  static List<List<CommentThread>> grouped(
    Iterable<CommentThread> threads,
    double zoom,
    Offset Function(CommentThread thread) placeOf,
  ) {
    final groups = <List<CommentThread>>[];
    for (final thread in threads) {
      final at = placeOf(thread);
      final group = groups
          .where(
            (group) => group.any(
              (other) => (placeOf(other) - at).distance * zoom < _touching,
            ),
          )
          .firstOrNull;
      group == null ? groups.add([thread]) : group.add(thread);
    }
    return groups;
  }

  /// Distance of bubble [index] from the center when a group is fanned out. Six
  /// fit on the inside, more further out.
  static Offset ringOffset(int index) {
    var ring = 1;
    var slot = index;
    while (slot >= 6 * ring) {
      slot -= 6 * ring;
      ring++;
    }
    final capacity = 6 * ring;
    final angle =
        slot / capacity * 2 * math.pi -
        math.pi / 2 +
        (ring.isEven ? math.pi / capacity : 0);
    return Offset.fromDirection(angle, ring * _ringGap);
  }
}

/// Tells the server where the threads [moved] are now.
Future<void> moveThreads(
  RemoteDocument remote,
  List<PinnedThread> moved,
) async {
  for (final (:id, pageId: _, :boardId, :at) in moved) {
    await remote.client.moveThread(id, position: at, boardId: boardId);
  }
  await remote.pin(moved);
}
