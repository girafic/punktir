import '../l10n/l10n.dart';
import '../model/document.dart';
import '../model/tokens.dart';
import 'document_edit.dart';
import 'json_utils.dart';

/// Where the tokens of the file [fileId] come from and which of them are
/// active.
///
/// Usually they are in the file itself. Penpot can use the tokens of a library
/// instead (`tokensSource`). What is active has since been stored for every
/// file in `tokens-status.json` and no longer with the tokens.
class TokenStore {
  TokenStore(this.document, this.fileId);

  final PenpotDocument document;
  final String fileId;

  /// File whose tokens apply.
  late final String sourceId = switch (document.jsonOf(
    'files/$fileId.json',
  )?['tokensSource']) {
    final String id when id.isNotEmpty => id,
    _ => fileId,
  };

  bool get isOwn => sourceId == fileId;

  /// The library with the tokens is not in the package.
  bool get isMissing =>
      !isOwn && !document.entries.containsKey('files/$sourceId.json');

  /// For older files, Penpot reads the status from `tokens.json`, even if the
  /// other file exists.
  bool get _hasStatus =>
      !isOwn || document.hasMigration(fileId, '0027-separate-tokens-status');

  String get _statusPath => 'files/$fileId/tokens-status.json';

  late final TokenLibrary library = () {
    final tokens = _tokensOf(document, sourceId);
    if (!_hasStatus || tokens.isEmpty) return tokens;
    final status = document.jsonOf(_statusPath);
    return tokens.withStatus(
      themes: asStringList(status?['activeThemes']),
      sets: asStringList(status?['activeSets']),
    );
  }();

  static TokenLibrary _tokensOf(PenpotDocument document, String fileId) =>
      TokenLibrary(document.jsonOf('files/$fileId/tokens.json') ?? const {});

  /// Other files in the package that have tokens of their own.
  late final List<String> candidates = [
    for (final path in document.entries.keys)
      if (_file.firstMatch(path)?[1] case final id? when id != fileId)
        if (TokenStore(document, id).isOwn && !_tokensOf(document, id).isEmpty)
          id,
  ];

  static final RegExp _file = RegExp(r'^files/([^/]+)\.json$');

  /// Files in the package that get their tokens from here.
  late final List<String> users = [
    for (final path in document.entries.keys)
      if (_file.firstMatch(path)?[1] case final id? when id != fileId)
        if (TokenStore(document, id).sourceId == fileId) id,
  ];

  /// Writes [next]. If the tokens come from a library, only what is active
  /// changes.
  PenpotDocument write(TokenLibrary next) => _writeTo(document, next);

  PenpotDocument _writeTo(PenpotDocument document, TokenLibrary next) {
    final path = 'files/$fileId/tokens.json';
    final result =
        isOwn && (!next.isEmpty || document.entries.containsKey(path))
        ? withJsonEntry(document, path, next.json, feature: 'design-tokens/v1')
        : document;
    return _hasStatus || document.entries.containsKey(_statusPath)
        ? withJsonEntry(result, _statusPath, next.status)
        : result;
  }

  /// What speaks against [source] as the source.
  String? sourceBlocker(String source) =>
      source == fileId ||
          document.hasMigration(fileId, '0027-separate-tokens-status') ||
          !document.entries.containsKey('files/$fileId/tokens.json')
      ? null
      : tr(
          'This file comes from an older Penpot version. Open it there once '
          'and export it again, then it works.',
        );

  /// Uses the tokens of the file [source] from now on. The sets and themes
  /// active there are active here. The own ones stay where they are, with their
  /// status.
  PenpotDocument withSource(String source) {
    final path = 'files/$fileId.json';
    var next = isOwn ? write(library) : document;
    next = withJsonEntry(next, path, {
      for (final MapEntry(:key, :value) in next.jsonOf(path)!.entries)
        if (key != 'tokensSource') key: value,
      if (source != fileId) 'tokensSource': source,
    });
    if (source != fileId) next = _related(next, source);
    final now = source == fileId
        ? _tokensOf(next, fileId)
        : TokenStore(next, source).library;
    return TokenStore(next, fileId)._writeTo(next, now);
  }

  /// The library has to be linked to the file.
  PenpotDocument _related(PenpotDocument document, String source) {
    final manifest = document.jsonOf('manifest.json');
    final relations = manifest?['relations'];
    if (manifest == null || relations is! List) return document;
    final known = relations.any(
      (pair) =>
          pair is List &&
          pair.length > 1 &&
          pair[0] == fileId &&
          pair[1] == source,
    );
    return known
        ? document
        : withJsonEntry(document, 'manifest.json', {
            ...manifest,
            'relations': [
              ...relations,
              [fileId, source],
            ],
          });
  }
}
