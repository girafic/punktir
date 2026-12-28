import 'dart:typed_data';
import 'dart:ui';

import '../format/json_utils.dart';
import '../l10n/l10n.dart';
import 'penpot_client.dart';

/// Someone who has commented or can be mentioned.
class CommentPerson {
  const CommentPerson({
    required this.id,
    required this.name,
    this.email = '',
    this.photoId,
  });

  final String id;
  final String name;
  final String email;
  final String? photoId;

  /// One or two letters if there is no picture.
  String get initials {
    final words = [
      for (final word in name.toUpperCase().split(_gap))
        if (word.isNotEmpty) word,
    ];
    return [
      for (final word in words.take(2)) String.fromCharCode(word.runes.first),
    ].join();
  }

  static final RegExp _gap = RegExp(r'[^\p{L}\p{N}]+', unicode: true);

  static CommentPerson _owner(Json json) => CommentPerson(
    id: '${json['ownerId']}',
    name: json['ownerFullname'] as String? ?? tr('Deleted account'),
    email: json['ownerEmail'] as String? ?? '',
    photoId: json['ownerPhotoId'] as String?,
  );
}

/// Knows what people look like.
abstract interface class PersonPhotos {
  /// Picture of [person], if there is one.
  Future<Uint8List?> photoOf(CommentPerson person);
}

/// Thread at a position of the page.
class CommentThread {
  const CommentThread({
    required this.id,
    required this.number,
    required this.pageId,
    required this.pageName,
    required this.boardId,
    required this.position,
    required this.content,
    required this.owner,
    required this.participants,
    required this.mentions,
    required this.isResolved,
    required this.count,
    required this.unread,
    required this.modified,
    this.fileId = '',
    this.fileName = '',
    this.projectId = '',
    this.teamId = '',
  });

  factory CommentThread.fromJson(Json json) {
    final position = asJson(json['position']) ?? const {};
    return CommentThread(
      id: '${json['id']}',
      number: doubleOr(json['seqn'], 0).toInt(),
      pageId: '${json['pageId']}',
      pageName: json['pageName'] as String? ?? '',
      boardId: json['frameId'] as String? ?? kRootId,
      position: Offset(doubleOr(position['x'], 0), doubleOr(position['y'], 0)),
      content: json['content'] as String? ?? '',
      owner: CommentPerson._owner(json),
      participants: {...asStringList(json['participants'])},
      mentions: {...asStringList(json['mentions'])},
      isResolved: json['isResolved'] == true,
      count: doubleOr(json['countComments'], 1).toInt(),
      unread: doubleOr(json['countUnreadComments'], 0).toInt(),
      modified: _time(json['modifiedAt']),
      fileId: json['fileId'] as String? ?? '',
      fileName: json['fileName'] as String? ?? '',
      projectId: json['projectId'] as String? ?? '',
      teamId: json['teamId'] as String? ?? '',
    );
  }

  final String id;

  /// Consecutive number in the file.
  final int number;
  final String pageId;
  final String pageName;

  /// Board that the thread belongs to, otherwise the page root.
  final String boardId;

  /// Position on the page as the server knows it.
  final Offset position;

  /// Text of the first comment.
  final String content;
  final CommentPerson owner;
  final Set<String> participants;
  final Set<String> mentions;
  final bool isResolved;
  final int count;
  final int unread;

  /// Only where threads of several files are together, otherwise empty.
  final String fileId;
  final String fileName;
  final String projectId;
  final String teamId;
  final DateTime modified;

  /// Replies that have not been seen yet.
  int get unreadReplies => unread == count ? unread - 1 : unread;

  CommentThread copyWith({
    bool? isResolved,
    int? unread,
    Offset? position,
    String? boardId,
  }) => CommentThread(
    id: id,
    number: number,
    pageId: pageId,
    pageName: pageName,
    boardId: boardId ?? this.boardId,
    position: position ?? this.position,
    content: content,
    owner: owner,
    participants: participants,
    mentions: mentions,
    isResolved: isResolved ?? this.isResolved,
    count: count,
    unread: unread ?? this.unread,
    modified: modified,
  );
}

class Comment {
  const Comment({
    required this.id,
    required this.owner,
    required this.content,
    required this.created,
    required this.modified,
  });

  factory Comment.fromJson(Json json) => Comment(
    id: '${json['id']}',
    owner: CommentPerson._owner(json),
    content: json['content'] as String? ?? '',
    created: _time(json['createdAt']),
    modified: _time(json['modifiedAt']),
  );

  final String id;
  final CommentPerson owner;
  final String content;
  final DateTime created;
  final DateTime modified;
}

DateTime _time(Object? value) =>
    DateTime.tryParse('$value')?.toLocal() ?? DateTime.now();

/// Text of a comment. Mentions are in it as `@[Name](identifier)`.
abstract final class CommentText {
  /// Penpot accepts this many characters, identifiers count too.
  static const int maxLength = 750;

  static final RegExp _mention = RegExp(r'@\[([^\]]*)\]\(([^)]*)\)');
  static final RegExp _link = RegExp(r'https?://[^\s)\]]+[^\s)\].,;:!?]');

  /// Parts in the order of the text.
  static List<CommentPart> partsOf(String content) {
    final result = <CommentPart>[];
    void plain(String text) {
      var at = 0;
      for (final match in _link.allMatches(text)) {
        if (match.start > at) {
          result.add((text: text.substring(at, match.start), kind: null));
        }
        result.add((text: match[0]!, kind: CommentPartKind.link));
        at = match.end;
      }
      if (at < text.length) result.add((text: text.substring(at), kind: null));
    }

    var at = 0;
    for (final match in _mention.allMatches(content)) {
      plain(content.substring(at, match.start));
      result.add((text: match[1]!, kind: CommentPartKind.mention));
      at = match.end;
    }
    plain(content.substring(at));
    return result;
  }

  /// Identifiers of everyone mentioned.
  static List<String> mentionsIn(String content) => {
    for (final match in _mention.allMatches(content)) match[2]!,
  }.toList();

  /// For editing, mentions appear as `@Name`. Plus whom they mean.
  static (String, Map<String, String>) editable(String content) {
    final people = <String, String>{};
    final text = content.replaceAllMapped(_mention, (match) {
      people[match[1]!] = match[2]!;
      return '@${match[1]}';
    });
    return (text, people);
  }

  /// Counterpart of [editable], [people] are names → identifiers.
  static String encoded(String text, Map<String, String> people) {
    if (people.isEmpty) return text.trim();
    return text
        .trim()
        .replaceAllMapped(
          mentionsOf(people.keys),
          (match) => '@[${match[1]}](${people[match[1]]})',
        );
  }

  /// Finds `@Name` for [names], longer ones first.
  static RegExp mentionsOf(Iterable<String> names) {
    final sorted = [...names]..sort((a, b) => b.length.compareTo(a.length));
    return RegExp('@(${sorted.map(RegExp.escape).join('|')})');
  }
}

enum CommentPartKind { mention, link }

typedef CommentPart = ({String text, CommentPartKind? kind});

/// Commands for comments.
extension CommentCommands on PenpotClient {
  /// The account that is logged in.
  Future<CommentPerson> me() async {
    final json = asJson(await ask('get-profile')) ?? const {};
    return CommentPerson(
      id: '${json['id']}',
      name: json['fullname'] as String? ?? '',
      email: json['email'] as String? ?? '',
      photoId: json['photoId'] as String?,
    );
  }

  /// Everyone who can be mentioned in a file of the team.
  Future<List<CommentPerson>> members(String teamId) async => [
    for (final json in asJsonList(
      await ask('get-team-members', {'teamId': teamId}),
    ))
      CommentPerson(
        id: '${json['id'] ?? json['profileId']}',
        name: '${json['fullname'] ?? json['name'] ?? ''}',
        email: json['email'] as String? ?? '',
        photoId: json['photoId'] as String?,
      ),
  ];

  Future<List<CommentThread>> commentThreads(String fileId) async => [
    for (final json in asJsonList(
      await ask('get-comment-threads', {'fileId': fileId}),
    ))
      CommentThread.fromJson(json),
  ];

  /// All comments of a thread, the oldest first.
  Future<List<Comment>> comments(String threadId) async => [
    for (final json in asJsonList(
      await ask('get-comments', {'threadId': threadId}),
    ))
      Comment.fromJson(json),
  ]..sort((a, b) => a.created.compareTo(b.created));

  /// Identifier of the new thread.
  Future<String> createThread({
    required String fileId,
    required String pageId,
    required String boardId,
    required Offset position,
    required String content,
  }) async {
    final json = asJson(
      await ask('create-comment-thread', {
        'fileId': fileId,
        'pageId': pageId,
        'frameId': boardId,
        'position': {'x': position.dx, 'y': position.dy},
        'content': content,
        'mentions': CommentText.mentionsIn(content),
      }),
    );
    return '${json?['id']}';
  }

  Future<void> addComment(String threadId, String content) =>
      ask('create-comment', {
        'threadId': threadId,
        'content': content,
        'mentions': CommentText.mentionsIn(content),
      });

  Future<void> editComment(String id, String content) => ask('update-comment', {
    'id': id,
    'content': content,
    'mentions': CommentText.mentionsIn(content),
  });

  Future<void> deleteComment(String id) => ask('delete-comment', {'id': id});

  Future<void> resolveThread(String id, {required bool isResolved}) =>
      ask('update-comment-thread', {'id': id, 'isResolved': isResolved});

  Future<void> deleteThread(String id) =>
      ask('delete-comment-thread', {'id': id});

  Future<void> moveThread(
    String id, {
    required Offset position,
    required String boardId,
  }) => ask('update-comment-thread-position', {
    'id': id,
    'position': {'x': position.dx, 'y': position.dy},
    'frameId': boardId,
  });

  /// Threads in all files of a team that have something new for the account. In
  /// its settings, it says which ones it wants to know about.
  Future<List<CommentThread>> unreadThreads(String teamId) async => [
    for (final json in asJsonList(
      await ask('get-unread-comment-threads', {'teamId': teamId}),
    ))
      CommentThread.fromJson(json),
  ];

  /// Penpot takes up to 500 at once.
  Future<void> markAllRead(List<String> ids) async {
    for (var i = 0; i < ids.length; i += 500) {
      await ask('mark-all-threads-as-read', {
        'threads': ids.skip(i).take(500).toList(),
      });
    }
  }

  /// Remembers that the account has seen the thread.
  Future<void> markThreadRead(String id) =>
      ask('update-comment-thread-status', {'id': id});
}
