import '../model/document.dart';
import '../online/comment_desk.dart';
import '../online/comments.dart';
import '../online/penpot_client.dart';
import '../online/remote_file.dart';
import '../l10n/l10n.dart';

/// Sends changes that were made without a connection, for a file that is not
/// open. If it is, its `LiveSync` does the same.
class OfflineSender {
  OfflineSender(this.remote, this._mine);

  final RemoteDocument remote;
  PenpotDocument _mine;

  /// Names of the layers that others have changed too. The own version applies
  /// there.
  final Set<String> overruled = {};

  /// Someone else can always be faster, but not forever.
  static const int _tries = 4;

  Future<void> send() async {
    if (await remote.hasNews()) await _catchUp();
    for (var i = 1; ; i++) {
      final before = remote.base;
      try {
        await remote.save(_mine);
      } on RemoteConflict {
        if (i == _tries) rethrow;
        await _catchUp();
        continue;
      } on RemoteQuestion {
        // Other files use it too, so someone has to say yes.
        throw PenpotServerException(
          tr('Open the file to confirm the changes to its libraries.'),
        );
      }
      await _moveComments(before, _mine);
      if (!remote.isStale) return;
      // Someone has saved at the same moment.
      await _catchUp();
    }
  }

  Future<void> _catchUp() => remote.reload((news) {
    _mine = news.merge(_mine);
    overruled.addAll(news.overruled);
    return true;
  });

  Future<void> _moveComments(
    PenpotDocument before,
    PenpotDocument after,
  ) async {
    try {
      await moveThreads(
        remote,
        CommentDesk.movedIn(
          before,
          after,
          remote.file.id,
          await remote.client.commentThreads(remote.file.id),
        ),
      );
    } on PenpotServerException {
      // The changes are there, that matters more.
    }
  }
}
