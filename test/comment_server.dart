import 'dart:convert';
import 'dart:typed_data';

import 'package:punktir/format/json_utils.dart';
import 'package:punktir/online/penpot_client.dart';

import 'dash_server.dart';

const anna = 'aaaaaaaa-0000-4000-8000-000000000001';
const ben = 'bbbbbbbb-0000-4000-8000-000000000002';

/// Keeps threads like `rpc/commands/comments.clj`.
class CommentServer {
  final Map<String, Json> threads = {};
  final Map<String, List<Json>> comments = {};
  final List<(String, Json)> asks = [];
  int revn = 1;

  /// What arrives when loading the file.
  Uint8List? file;
  int _clock = 0;
  String fileId = '';

  String get _now => DateTime.utc(2026, 1, 1, 0, 0, _clock++).toIso8601String();

  Json _comment(String content) => {
    'id': 'comment-${_clock++}',
    'ownerId': anna,
    'ownerFullname': 'Anna Sample',
    'content': content,
    'createdAt': _now,
    'modifiedAt': _now,
  };

  Future<HttpAnswer> send(HttpAsk ask) async {
    final command = ask.uri.pathSegments.last;
    // Only the file itself comes without arguments.
    if (ask.body == null) return HttpAnswer(200, file!);
    final body = asJson(jsonDecode(utf8.decode(ask.body!)))!;
    asks.add((command, body));
    final id = '${body['id']}';
    Object? answer;
    switch (command) {
      case 'get-profile':
        answer = {
          'id': anna,
          'fullname': 'Anna Sample',
          'email': 'a@b.example',
        };
      case 'get-all-projects':
        answer = [
          {'id': 'p', 'name': 'App', 'teamId': 't', 'teamName': 'Team'},
        ];
      case 'export-binfile':
        return HttpAnswer(
          200,
          utf8.encode(
            'event: end\ndata: "https://x.example/assets/by-id/$anna"\n\n',
          ),
        );
      case 'get-team-members':
        answer = [
          {'id': anna, 'name': 'Anna Sample', 'email': 'a@b.example'},
          {'id': ben, 'name': 'Ben', 'email': 'ben@b.example'},
        ];
      case 'get-project-files':
        answer = [
          {'id': fileId, 'name': 'Home page', 'revn': revn, 'vern': 0},
        ];
      case 'create-file-snapshot':
        answer = <String, dynamic>{};
      case 'update-file':
        answer = {'revn': revn++, 'lagged': <Object>[]};
      case 'get-comment-threads':
        answer = [
          for (final thread in threads.values)
            {
              ...thread,
              'content': comments[thread['id']]!.first['content'],
              'countComments': comments[thread['id']]!.length,
            },
        ];
      case 'get-comments':
        answer = comments[body['threadId']];
      case 'create-comment-thread':
        final id = 'thread-${threads.length + 1}';
        threads[id] = answer = {
          'id': id,
          'seqn': threads.length + 1,
          'pageId': body['pageId'],
          'pageName': 'Page',
          'frameId': body['frameId'],
          'position': body['position'],
          'ownerId': anna,
          'ownerFullname': 'Anna Sample',
          'participants': [anna],
          'mentions': body['mentions'],
          'isResolved': false,
          'countUnreadComments': 0,
          'modifiedAt': _now,
        };
        comments[id] = [_comment('${body['content']}')];
      case 'create-comment':
        comments[body['threadId']]!.add(_comment('${body['content']}'));
        threads[body['threadId']]!['modifiedAt'] = _now;
      case 'update-comment':
        for (final list in comments.values) {
          for (final comment in list) {
            if (comment['id'] == id) comment['content'] = body['content'];
          }
        }
        threads.values.first['modifiedAt'] = _now;
      case 'delete-comment':
        for (final list in comments.values) {
          list.removeWhere((comment) => comment['id'] == id);
        }
      case 'update-comment-thread':
        threads[id]!['isResolved'] = body['isResolved'];
      case 'delete-comment-thread':
        threads.remove(id);
      case 'update-comment-thread-position':
        threads[id]!
          ..['position'] = body['position']
          ..['frameId'] = body['frameId'];
      case 'update-comment-thread-status':
        threads[id]!['countUnreadComments'] = 0;
      default:
        answer = singleFile(
          command,
          team: 't',
          project: 'p',
          file: {'id': fileId, 'name': 'Home page', 'revn': revn, 'vern': 0},
        );
        if (answer == null) {
          return HttpAnswer(404, utf8.encode('{"code":"not-found"}'));
        }
    }
    return HttpAnswer(200, utf8.encode(jsonEncode(answer)));
  }
}
