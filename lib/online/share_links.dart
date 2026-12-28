import 'dart:convert';

import 'package:flutter/foundation.dart';

import '../format/json_utils.dart';
import '../format/transit.dart';
import '../l10n/l10n.dart';
import 'penpot_client.dart';

/// Who may do something through a share link.
enum ShareScope {
  team('Only team members'),
  all('All Penpot users');

  const ShareScope(this._label);

  final String _label;
  String get label => tr(_label);

  static ShareScope _of(Object? value) => value == 'all' ? all : team;
}

/// Access to pages of a file for everyone who knows the link. They see the
/// prototype there, even without an account.
class ShareLink {
  const ShareLink({
    required this.id,
    required this.pages,
    required this.comment,
    required this.inspect,
  });

  /// [json] with the keys as they are in JSON.
  factory ShareLink.fromJson(Json json) => ShareLink(
    id: '${json['id']}',
    pages: asStringList(json['pages']).toSet(),
    comment: ShareScope._of(json['whoComment']),
    inspect: ShareScope._of(json['whoInspect']),
  );

  final String id;
  final Set<String> pages;
  final ShareScope comment;
  final ShareScope inspect;

  /// There is one link per combination, as in Penpot.
  bool isFor(Set<String> pages, ShareScope comment, ShareScope inspect) =>
      setEquals(this.pages, pages) &&
      this.comment == comment &&
      this.inspect == inspect;
}

/// Commands for share links.
extension ShareCommands on PenpotClient {
  /// All links of the file [fileId]. Penpot only names them together with the
  /// whole file.
  Future<List<ShareLink>> shareLinks(String fileId) async =>
      compute(readShareLinks, await viewerInTransit(fileId));

  Future<ShareLink> createShareLink(
    String fileId, {
    required Set<String> pages,
    required ShareScope comment,
    required ShareScope inspect,
  }) async => ShareLink.fromJson(
    asJson(
          await ask('create-share-link', {
            'fileId': fileId,
            'pages': [...pages],
            'whoComment': comment.name,
            'whoInspect': inspect.name,
          }),
        ) ??
        const {},
  );

  Future<void> deleteShareLink(String id) =>
      ask('delete-share-link', {'id': id});

  /// Address under which Penpot shows the page [pageId] through [link].
  Uri shared(ShareLink link, {required String fileId, required String pageId}) =>
      server.replace(
        fragment: Uri(
          path: '/view',
          queryParameters: {
            'file-id': fileId,
            'page-id': pageId,
            'section': 'interactions',
            'index': '0',
            'share-id': link.id,
          },
        ).toString(),
      );
}

/// Finds the links in the answer to `get-view-only-bundle`.
@visibleForTesting
List<ShareLink> readShareLinks(String text) => [
  for (final json in asJsonList(
    transitValue(asJson(jsonDecode(text))?['~:share-links']),
  ))
    ShareLink.fromJson(json),
];
