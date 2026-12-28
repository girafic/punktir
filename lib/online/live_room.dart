import 'dart:async';
import 'dart:convert';
import 'dart:ui';

import 'package:flutter/foundation.dart';

import '../format/json_utils.dart';
import '../format/transit.dart';
import '../model/document.dart';
import 'penpot_client.dart';
import 'remote_file.dart';
import 'teams.dart';

/// Someone who has the same file open. Whoever has it open in two windows
/// occurs twice.
class LivePerson {
  LivePerson({
    required this.session,
    required this.profileId,
    required this.color,
  });

  final String session;

  /// `null` stands for the own account.
  final String? profileId;
  final Color color;

  /// Position of the cursor on the page [pageId]. Missing if it has not moved
  /// for a while.
  Offset? get point => _point;
  Offset? _point;
  String? get pageId => _pageId;
  String? _pageId;
  Timer? _fade;
}

/// What the account may do with a file has changed.
sealed class LiveRight {
  const LiveRight();
}

/// It has a different role in the team.
final class LiveRole extends LiveRight {
  const LiveRole(this.role);

  final TeamRole role;
}

/// It is no longer in the team.
final class LiveRemoval extends LiveRight {
  const LiveRemoval(this.team);

  /// Name of the team.
  final String team;
}

/// Someone has deleted the file.
final class LiveDeletion extends LiveRight {
  const LiveDeletion();
}

/// Live connection to an open file: who else is there, where the cursors are
/// and what others save.
///
/// Messages and colors follow `data/workspace/notifications.cljs`. The server
/// does not report own things back, it recognizes them by [session].
class LiveRoom extends ChangeNotifier {
  LiveRoom({
    required this.client,
    required this.file,
    required this.session,
    required this.onOpen,
    required this.onChange,
    required this.onLibrary,
    required this.onRestored,
    required this.onRight,
  }) {
    // As in Penpot, one is part of the row oneself.
    _people[session] = LivePerson(
      session: session,
      profileId: null,
      color: _nextColor(),
    );
    unawaited(_connect());
  }

  final PenpotClient client;
  final RemoteFile file;
  final String session;

  /// The connection is up, for the first time or again. Something can have been
  /// missed before.
  final VoidCallback onOpen;

  /// Someone has saved.
  final ValueChanged<LiveChange> onChange;

  /// Someone has changed something in a shared file of the team that belongs to
  /// its library.
  final void Function(String fileId, LiveChange change) onLibrary;

  /// Someone has restored an earlier version.
  final VoidCallback onRestored;

  /// Something has happened to what the account may do with the file.
  final ValueChanged<LiveRight> onRight;

  static const List<Color> _palette = [
    Color(0xFFF49EF7),
    Color(0xFF75CAFC),
    Color(0xFFFDCF79),
    Color(0xFFA9BDFA),
    Color(0xFFFAA6B7),
    Color(0xFFCBAAFF),
    Color(0xFFF9B489),
    Color(0xFFDEE563),
    Color(0xFFB1E96F),
  ];

  /// A cursor that no longer moves stays visible this long.
  static const Duration _pointerLife = Duration(seconds: 5);

  final Map<String, LivePerson> _people = {};

  /// Everyone who is there, the own window first.
  List<LivePerson> get people => [..._people.values];

  /// Notifies with every movement of a cursor.
  Listenable get pointers => _pointers;
  final _Pointers _pointers = _Pointers();

  bool get isConnected => _channel != null;

  LiveChannel? _channel;
  bool _isClosed = false;
  int _attempts = 0;
  Timer? _retry;

  Color _nextColor() {
    final used = {for (final person in _people.values) person.color};
    return _palette.firstWhere(
      (color) => !used.contains(color),
      orElse: () => const Color(0xFFDEE563),
    );
  }

  /// Cursors of others on a page.
  List<LivePerson> pointersOn(String pageId) => [
    for (final person in _people.values)
      if (person.point != null && person.pageId == pageId) person,
  ];

  // --- Connection -----------------------------------------------------------

  Future<void> _connect() async {
    try {
      final channel = await client.connectLive(session);
      if (_isClosed) return await channel.close();
      _channel = channel;
      _send({
        '~:type': '~:subscribe-file',
        '~:file-id': '~u${file.id}',
      });
      _send({
        '~:type': '~:subscribe-team',
        '~:team-id': '~u${file.teamId}',
      });
      channel.messages.listen(
        _receive,
        onDone: _lost,
        onError: (Object _) {},
        cancelOnError: false,
      );
      _attempts = 0;
      notifyListeners();
      onOpen();
    } on Object catch (error) {
      debugPrint('Live connection: $error');
      _lost();
    }
  }

  void _lost() {
    _channel = null;
    if (_isClosed) return;
    for (final person in people.skip(1)) {
      _remove(person.session);
    }
    notifyListeners();
    _attempts++;
    // Wait half a minute at most.
    final seconds = _attempts > 5 ? 30 : 1 << (_attempts - 1);
    _retry = Timer(Duration(seconds: seconds), () => unawaited(_connect()));
  }

  bool _remove(String session) {
    final person = _people.remove(session);
    person?._fade?.cancel();
    return person != null;
  }

  void _send(Json message) => _channel?.send(jsonEncode(message));

  @override
  void dispose() {
    _isClosed = true;
    _retry?.cancel();
    _pointerTimer?.cancel();
    for (final person in _people.values) {
      person._fade?.cancel();
    }
    _send({'~:type': '~:unsubscribe-file', '~:file-id': '~u${file.id}'});
    if (_channel case final channel?) unawaited(channel.close());
    _channel = null;
    _pointers.dispose();
    super.dispose();
  }

  // --- Incoming -------------------------------------------------------------

  void _receive(String text) {
    if (_isClosed) return;
    final Json? message;
    try {
      message = asJson(jsonDecode(text));
    } on FormatException {
      return;
    }
    if (message == null) return;
    Object? of(String key) => transitValue(message!['~:$key']);
    // The channel also brings messages about other files of the team.
    final fileId = of('file-id');
    if (of('team-id') == file.teamId) {
      switch (of('type')) {
        case 'team-role-change':
          return onRight(LiveRole(TeamRole.of(of('role'))));
        case 'team-membership-change' when of('change') == 'removed':
          return onRight(LiveRemoval('${of('team-name') ?? ''}'));
      }
    }
    LiveChange change() {
      final sent = message!['~:changes'];
      // For libraries, Penpot sends a different kind of list.
      final changes = asJson(sent)?['~#list'] ?? sent;
      return (
        revision: (
          revn: doubleOr(of('revn'), -1).toInt(),
          vern: doubleOr(of('vern'), 0).toInt(),
        ),
        changes: changes is List ? changes : const [null],
      );
    }

    if (of('type') == 'library-change') {
      if (fileId is String && fileId != file.id) onLibrary(fileId, change());
      return;
    }
    if (fileId != null && fileId != file.id) return;
    final from = '${of('session-id')}';
    switch (of('type')) {
      case 'join-file' || 'presence':
        if (_people.containsKey(from)) return;
        _people[from] = LivePerson(
          session: from,
          profileId: '${of('profile-id')}',
          color: _nextColor(),
        );
        notifyListeners();
      case 'leave-file' || 'disconnect':
        if (from != session && _remove(from)) notifyListeners();
      case 'pointer-update':
        final at = asJson(of('position'));
        final x = asDouble(at?['x']);
        final y = asDouble(at?['y']);
        if (x == null || y == null || from == session) return;
        var person = _people[from];
        if (person == null) {
          person = _people[from] = LivePerson(
            session: from,
            profileId: '${of('profile-id')}',
            color: _nextColor(),
          );
          notifyListeners();
        }
        _show(person, Offset(x, y), '${of('page-id')}');
      case 'file-change':
        onChange(change());
      case 'file-restored':
        onRestored();
      case 'file-deleted':
        onRight(const LiveDeletion());
    }
  }

  void _show(LivePerson person, Offset at, String pageId) {
    person
      .._point = at
      .._pageId = pageId
      .._fade?.cancel()
      .._fade = Timer(_pointerLife, () {
        person._point = null;
        _pointers.changed();
      });
    _pointers.changed();
  }

  // --- Own cursor -----------------------------------------------------------

  Timer? _pointerTimer;
  (String, Offset, double)? _pending;

  /// Shows the others where the mouse is, at most every 50 milliseconds.
  ///
  /// When alone, once a second is enough. It does not stop completely: if two
  /// people open the file at the same moment, this is sometimes the only way
  /// they learn about each other.
  void movePointer(PenpotPage page, Offset at, double zoom) {
    if (_channel == null || page.fileId != file.id) return;
    _pending = (page.id, at, zoom);
    if (_pointerTimer != null) return;
    _flushPointer();
  }

  void _flushPointer() {
    final pending = _pending;
    _pending = null;
    _pointerTimer = null;
    if (pending == null || _isClosed) return;
    final (pageId, at, zoom) = pending;
    _send({
      '~:type': '~:pointer-update',
      '~:file-id': '~u${file.id}',
      '~:page-id': '~u$pageId',
      '~:zoom': zoom,
      '~:zoom-inverse': 1 / zoom,
      '~:position': {
        '~#point': {'~:x': at.dx, '~:y': at.dy},
      },
    });
    _pointerTimer = Timer(
      Duration(milliseconds: _people.length < 2 ? 1000 : 50),
      _flushPointer,
    );
  }
}

class _Pointers extends ChangeNotifier {
  void changed() => notifyListeners();
}
