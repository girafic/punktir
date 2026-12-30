import 'dart:async';
import 'dart:typed_data';
import 'dart:ui';

import '../editor/history.dart';
import '../editor/shape_factory.dart';
import '../format/document_edit.dart';
import '../format/json_utils.dart';
import '../format/penpot_package.dart';
import '../l10n/l10n.dart';
import '../model/document.dart';
import 'change_replay.dart';
import 'file_changes.dart';
import 'file_merge.dart';
import 'file_rename.dart';
import 'penpot_client.dart';
import 'versions.dart';

/// Thread with the position where it is.
typedef PinnedThread = ({String id, String pageId, String boardId, Offset at});

/// What someone else has just saved. [changes] are the way they arrive in
/// Transit.
typedef LiveChange = ({FileRevision revision, List<Object?> changes});

/// A change to the open file or to its library [library].
typedef LiveNews = ({String? library, LiveChange change});

/// Whether a change by someone else has arrived in the editor.
enum Taken {
  yes,

  /// It is not convenient right now, for example in the middle of dragging.
  later,

  /// This needs the whole file.
  no,
}

/// A file that was just uploaded, in which the work continues.
class ContinuedUpload {
  ContinuedUpload._(this.remote, this._rename, this._merge);

  final RemoteDocument remote;
  final FileRename _rename;
  final FileMerge _merge;

  /// [document] with the identifiers from the server. What was added since
  /// uploading stays.
  PenpotDocument merge(PenpotDocument document) =>
      _merge.merge(_rename.document(document));

  HistoryStand carry(HistoryStand stand) => _merge.carry(_rename.stand(stand));
}

/// The changes reach into [libraries], and nobody has agreed to that yet. Other
/// files use them too.
class RemoteQuestion implements Exception {
  const RemoteQuestion(this.libraries);

  final Set<String> libraries;
}

/// What is known about the state that the server has. With it, the work on a
/// file goes on after a restart, even without a connection.
class RemoteStand {
  const RemoteStand({
    required this.base,
    required this.name,
    required this.revision,
    this.libraries = const {},
    this.uploaded = const {},
    this.missing = const {},
    this.isAgreed = false,
  });

  /// See [RemoteDocument.base].
  final PenpotDocument base;

  /// Name of the file there. The one in [base] can be newer.
  final String name;

  /// The one in [base] can be older.
  final FileRevision revision;
  final Map<String, FileRevision> libraries;

  /// See [RemoteDocument.uploaded].
  final Map<String, String> uploaded;

  /// Images in [base] that the server does not have.
  final Set<String> missing;

  /// See [RemoteDocument.isAgreed].
  final bool isAgreed;
}

/// An open file that is on a Penpot server.
///
/// It remembers the state that the server has. Only the difference to it is
/// saved, the way Penpot in the browser does it too.
class RemoteDocument {
  RemoteDocument({
    required this.client,
    required this.file,
    required PenpotDocument document,
    bool isNew = false,
  }) : _isAgreed = isNew,
       _isBackupFresh = isNew {
    _adopt(document);
  }

  /// Goes on with what this device has kept of [file]. Before the first save,
  /// there is a new version to go back to.
  RemoteDocument.kept({
    required this.client,
    required this.file,
    required RemoteStand stand,
  }) : _isAgreed = stand.isAgreed,
       _isBackupFresh = false {
    _adopt(stand.base);
    _name = stand.name;
    _revision = stand.revision;
    _libraries.addAll(stand.libraries);
    _uploaded.addAll(stand.uploaded);
    _media = _media.difference(stand.missing);
  }

  /// Everything that [RemoteDocument.kept] needs.
  RemoteStand get stand => RemoteStand(
    base: _base,
    name: _name,
    revision: _revision,
    libraries: {..._libraries},
    uploaded: {..._uploaded},
    missing: _mediaOf(
      _base,
    ).difference(_media).difference(_uploaded.keys.toSet()),
    isAgreed: _isAgreed,
  );

  /// Continues the work on [uploaded] in the file that was created by
  /// uploading. The server has handed out [ids] for it.
  ///
  /// `null` if it cannot be told which file is which. The own one needs no
  /// version to go back to, there was nothing before it after all.
  static Future<ContinuedUpload?> follow({
    required PenpotClient client,
    required RemoteProject project,
    required PenpotDocument uploaded,
    required List<String> ids,
  }) async {
    final manifest = uploaded.jsonOf('manifest.json');
    final local = [
      for (final file in asJsonList(manifest?['files'])) '${file['id']}',
    ];
    final at = local.indexOf(uploaded.mainFileId);
    if (at < 0 || ids.length != local.length) return null;
    final file = (await client.files(
      project,
    )).where((file) => file.id == ids[at]).firstOrNull;
    if (file == null) return null;
    final now = await PenpotPackage.read(await client.download(file.id));
    final rename = FileRename(Map.fromIterables(local, ids));
    return ContinuedUpload._(
      RemoteDocument(client: client, file: file, document: now, isNew: true),
      rename,
      FileMerge(base: rename.document(uploaded), theirs: now, fileId: file.id),
    );
  }

  /// Remembers [document] as what the server has.
  void _adopt(PenpotDocument document) {
    final json = document.jsonOf('files/${file.id}.json');
    // The state in the package certainly belongs to the content, the one from
    // the list can be outdated already.
    _revision = (
      revn: doubleOr(json?['revn'], file.revision.revn.toDouble()).toInt(),
      vern: doubleOr(json?['vern'], file.revision.vern.toDouble()).toInt(),
    );
    _base = document;
    _name = document.name;
    _media = _mediaOf(document);
    isShared = json?['isShared'] == true;
    _libraries.clear();
    for (final id in {for (final page in document.pages) page.fileId}) {
      if (id == file.id) continue;
      final json = document.jsonOf('files/$id.json');
      _libraries[id] = (
        revn: doubleOr(json?['revn'], 0).toInt(),
        vern: doubleOr(json?['vern'], 0).toInt(),
      );
    }
  }

  /// State of the libraries in the package.
  final Map<String, FileRevision> _libraries = {};

  FileRevision? libraryRevision(String id) => _libraries[id];

  /// Libraries that have a version to go back to.
  final Set<String> _securedLibraries = {};

  /// Libraries that this window has saved. The list is empty afterwards.
  Set<String> takeSavedLibraries() {
    final result = {..._savedLibraries};
    _savedLibraries.clear();
    return result;
  }

  final Set<String> _savedLibraries = {};

  /// Whether the team can use the file as a library.
  bool isShared = false;

  /// Changes if one logs out and in again in between.
  PenpotClient client;
  final RemoteFile file;

  /// Name of the version that is created before the first save.
  static String get versionLabel => tr('Before the changes in the editor');

  static String question(String name) => tr(
    '“{0}” gets your changes, for everyone who uses it there. Before '
    'that, Penpot creates the version “{1}”, which you can go back to. '
    'After that the editor saves by itself, like Penpot in the browser. '
    'You can turn this off in the “File” menu.',
    [name, versionLabel],
  );

  late PenpotDocument _base;
  late String _name;
  late FileRevision _revision;

  /// Images that the server knows already.
  late Set<String> _media;

  /// The server hands out its own identifiers when uploading, the ones here →
  /// its own.
  final Map<String, String> _uploaded = {};

  /// Identifies this window when saving and in the live connection.
  final String session = newId();

  /// Whether the user has agreed to changing the file on the server. From then
  /// on, it is saved by itself.
  bool get isAgreed => _isAgreed;
  bool _isAgreed;

  /// The server cannot be reached to save now, but the user wants to.
  void agree() => _isAgreed = true;

  /// Whether the last version contains everything that others have saved.
  bool _isBackupFresh;

  /// Whether someone else saved at the same moment. The server has merged both,
  /// their part is missing here then.
  bool get isStale =>
      _revision.revn < 0 || _libraries.values.any((it) => it.revn < 0);

  /// Identifiers of uploaded images, the one here → the one on the server.
  Map<String, String> get uploaded => Map.unmodifiable(_uploaded);

  Uri address(String pageId, Iterable<String> boardIds) => client.workspace(
    teamId: file.teamId,
    fileId: file.id,
    pageId: pageId,
    boardIds: boardIds,
  );

  /// What the server last got from us or we from it.
  PenpotDocument get base => _base;

  /// The same page the way the server knows it.
  PenpotPage? pageOf(String id) => _base.pages
      .where((page) => page.id == id && page.fileId == file.id)
      .firstOrNull;

  static final RegExp _mediaPath = RegExp(r'^files/[^/]+/media/([^/]+)\.json$');

  /// Images in the package. Those of the libraries too, because it does not
  /// matter to the server where an image is.
  static Set<String> _mediaOf(PenpotDocument document) => {
    for (final path in document.entries.keys) ?_mediaPath.firstMatch(path)?[1],
  };

  /// What was added since the last save.
  FileChanges changesIn(PenpotDocument document) =>
      FileChanges.between(_base, document, file.id);

  /// The same for the libraries in the package. What others use comes first.
  Map<String, FileChanges> libraryChangesIn(PenpotDocument document) {
    final changes = {
      for (final id in FileChanges.otherFiles(_base, document, file.id))
        if (_libraries.containsKey(id))
          id: FileChanges.between(_base, document, id),
    }..removeWhere((_, changes) => changes.isEmpty);
    if (changes.length < 2) return changes;
    final uses = <String, Set<String>>{};
    if (document.jsonOf('manifest.json')?['relations']
        case final List<Object?> links) {
      for (final link in links) {
        if (link case [final String id, final String library, ...]) {
          uses.putIfAbsent(id, () => {}).add(library);
        }
      }
    }
    final result = <String, FileChanges>{};
    void visit(String id, Set<String> path) {
      if (path.contains(id) || result.containsKey(id)) return;
      for (final library in uses[id] ?? const <String>{}) {
        visit(library, {...path, id});
      }
      if (changes[id] case final own?) result[id] = own;
    }

    for (final id in changes.keys) {
      visit(id, const {});
    }
    return result;
  }

  /// Libraries that [document] changes.
  Set<String> librariesIn(PenpotDocument document) =>
      libraryChangesIn(document).keys.toSet();

  /// What cannot be saved this way in [document].
  Set<String> blockersIn(PenpotDocument document) => {
    ...changesIn(document).blockers,
    for (final changes in libraryChangesIn(document).values)
      ...changes.blockers,
  };

  /// Whether there is something to save in [document].
  bool differs(PenpotDocument document) =>
      document.name != _name ||
      !changesIn(document).isEmpty ||
      libraryChangesIn(document).isNotEmpty;

  /// Transfers [document]. The first time, the server keeps its state as a
  /// version before.
  ///
  /// Throws [RemoteConflict] if there is a different state by now. The server
  /// takes over all or nothing.
  ///
  /// With [isLive], the question in advance is skipped. If someone was faster,
  /// the server reports it with the answer, see [isStale].
  ///
  /// Changes to libraries go to their files. If one of them is missing in
  /// [approved], this throws [RemoteQuestion], and nothing is saved.
  Future<void> save(
    PenpotDocument document, {
    void Function(String message)? onProgress,
    bool isLive = false,
    Set<String> approved = const {},
  }) => _exclusively(() => _save(document, onProgress, isLive, approved));

  Future<void>? _running;

  /// Lets nothing run at the same time that reads or changes the state on the
  /// server. Otherwise own changes would look like those of others.
  Future<T> _exclusively<T>(Future<T> Function() action) async {
    while (_running != null) {
      await _running;
    }
    final done = Completer<void>();
    _running = done.future;
    try {
      return await action();
    } finally {
      _running = null;
      done.complete();
    }
  }

  Future<void> _save(
    PenpotDocument document,
    void Function(String message)? onProgress,
    bool isLive,
    Set<String> approved,
  ) async {
    var changes = changesIn(document);
    final libraries = libraryChangesIn(document);
    final blockers = {
      ...changes.blockers,
      for (final changes in libraries.values) ...changes.blockers,
    };
    if (blockers.isNotEmpty) {
      throw RemoteRefusal(
        tr('This does not work yet: {0}.', [blockers.join(', ')]),
      );
    }
    final open = libraries.keys.toSet().difference(approved);
    if (open.isNotEmpty) throw RemoteQuestion(open);
    final renamed = document.name != _name;
    if (changes.isEmpty && libraries.isEmpty && !renamed) {
      _base = document;
      return;
    }
    if (isStale ||
        !isLive &&
            (await client.revisionOf(file) != _revision ||
                libraries.isNotEmpty && await _hasOutdated(libraries.keys))) {
      throw RemoteConflict();
    }
    // What the file uses from a library has to exist there already.
    for (final MapEntry(:key, :value) in libraries.entries) {
      await _saveLibrary(key, document, value, onProgress);
    }
    if (changes.isEmpty && !renamed) {
      _base = document;
      return;
    }
    changes = await _withTokens(changes, document, file.id);
    if (!_isBackupFresh) {
      onProgress?.call(tr('Creating version…'));
      await client.createVersion(file.id, versionLabel);
      _isAgreed = _isBackupFresh = true;
    }
    if (changes.changes.isNotEmpty) {
      await _upload(document, changes.changes, onProgress);
      onProgress?.call(tr('Sending changes…'));
      final (:revn, :isShared) = await client.update(
        file.id,
        session: session,
        revision: _revision,
        changes: [
          for (final change in changes.changes)
            asJson(_translated(change, _uploaded))!,
        ],
      );
      // If someone still got in between at this moment, the next save counts as
      // a conflict.
      _revision = (revn: isShared ? -1 : revn, vern: _revision.vern);
      _base = document;
    }
    if (renamed) {
      await client.rename(file.id, document.name);
      _name = document.name;
    }
  }

  /// Adds what cannot be said without the server.
  Future<FileChanges> _withTokens(
    FileChanges changes,
    PenpotDocument document,
    String fileId,
  ) async => changes.missing.isEmpty
      ? changes
      : FileChanges.between(
          _base,
          document,
          fileId,
          tokens: {
            for (final id in changes.missing) id: await client.tokensOf(id),
          },
        );

  /// Whether someone else has saved in one of the libraries [ids].
  Future<bool> _hasOutdated(Iterable<String> ids) async {
    final now = {
      for (final link in await client.librariesOf(file.id))
        link.id: link.revision,
    };
    return ids.any((id) => now[id] != _libraries[id]);
  }

  /// Transfers [found] to the library [id]. A version is created before that
  /// there too.
  Future<void> _saveLibrary(
    String id,
    PenpotDocument document,
    FileChanges found,
    void Function(String message)? onProgress,
  ) async {
    final name = document.fileName(id);
    final changes = await _withTokens(found, document, id);
    if (!_securedLibraries.contains(id)) {
      onProgress?.call(tr('Creating a version of “{0}”…', [name]));
      await client.createVersion(id, versionLabel);
      _securedLibraries.add(id);
    }
    await _upload(document, changes.changes, onProgress);
    onProgress?.call(tr('Sending “{0}”…', [name]));
    final revision = _libraries[id]!;
    final (:revn, :isShared) = await client.update(
      id,
      session: session,
      revision: revision,
      changes: [
        for (final change in changes.changes)
          asJson(_translated(change, _uploaded))!,
      ],
    );
    _libraries[id] = (revn: isShared ? -1 : revn, vern: revision.vern);
    _base = _withFile(_base, document, id);
    _savedLibraries.add(id);
  }

  /// [document] with the file [id] from [other].
  static PenpotDocument _withFile(
    PenpotDocument document,
    PenpotDocument other,
    String id,
  ) {
    bool isIn(String path) =>
        path == 'files/$id.json' || path.startsWith('files/$id/');
    return document.copyWith(
      pages: [
        for (final page in document.pages)
          if (page.fileId != id) page,
        for (final page in other.pages)
          if (page.fileId == id) page,
      ],
      entries: {
        for (final MapEntry(:key, :value) in document.entries.entries)
          if (!isIn(key)) key: value,
        for (final MapEntry(:key, :value) in other.entries.entries)
          if (isIn(key)) key: value,
      },
    );
  }

  /// Writes into the pages where [threads] are. Only then Penpot takes them
  /// along if someone moves the board there.
  ///
  /// If someone else has saved in the meantime, it is left out. The threads
  /// themselves have their position already.
  Future<void> pin(List<PinnedThread> threads) =>
      _exclusively(() => _pin(threads));

  Future<void> _pin(List<PinnedThread> threads) async {
    final known = _revision;
    if (threads.isEmpty || await client.revisionOf(file) != known) return;
    try {
      final (:revn, :isShared) = await client.update(
        file.id,
        session: session,
        revision: known,
        changes: [
          for (final (:id, :pageId, :boardId, :at) in threads)
            {
              'type': 'set-comment-thread-position',
              'commentThreadId': id,
              'pageId': pageId,
              'frameId': boardId,
              'position': {'x': at.dx, 'y': at.dy},
            },
        ],
      );
      _revision = (revn: isShared ? -1 : revn, vern: known.vern);
    } on RemoteConflict {
      // Then it is noticed at the next check.
    } on RemoteRejection {
      // Older servers do not know this.
    }
  }

  /// Restores the version [id] of the file on the server. The state before
  /// stays there as an automatically saved version.
  Future<void> restore(String id) =>
      _exclusively(() => client.restoreVersion(file.id, id));

  /// Whether someone else has saved there in the meantime.
  Future<bool> hasNews() =>
      _exclusively(() async => await client.revisionOf(file) != _revision);

  /// Loads the current state. [FileMerge.merge] puts on top what was added here
  /// since the last save.
  Future<FileMerge> fetchNews() async {
    final now = await PenpotPackage.read(await client.download(file.id));
    // The server does not hand them out this way, that does not mean they are
    // gone.
    final known = _base.jsonOf(_pluginData);
    return FileMerge(
      base: _base,
      theirs: known == null || now.entries.containsKey(_pluginData)
          ? now
          : withJsonEntry(now, _pluginData, known),
      fileId: file.id,
    );
  }

  /// What plugins have stored with the file itself.
  String get _pluginData => 'files/${file.id}/plugin-data.json';

  /// Fetches the data of plugins. [apply] puts them in.
  Future<void> loadPluginData(bool Function(FileMerge news) apply) =>
      _exclusively(() async {
        final data = await client.pluginDataOf(file.id);
        if (sameJson(data, _base.jsonOf(_pluginData) ?? const {})) return;
        final theirs = withJsonEntry(_base, _pluginData, data);
        final news = FileMerge(base: _base, theirs: theirs, fileId: file.id);
        if (apply(news)) _base = theirs;
      });

  /// Brings the editor to the current state. [apply] puts it in and tells
  /// whether it was convenient.
  Future<bool> reload(bool Function(FileMerge news) apply) =>
      _exclusively(() async {
        final news = await fetchNews();
        if (!apply(news)) return false;
        _adopt(news.theirs);
        return true;
      });

  /// Applies what someone else has just saved.
  Future<Taken> take(LiveChange change, bool Function(FileMerge news) apply) =>
      _exclusively(() async {
        final (:revn, :vern) = change.revision;
        if (isStale || vern != _revision.vern) return Taken.no;
        // Was already part of what was loaded last.
        if (revn <= _revision.revn) return Taken.yes;
        if (revn != _revision.revn + 1) return Taken.no;
        final theirs = ChangeReplay.run(_base, file.id, change.changes);
        if (theirs == null) return Taken.no;
        final news = FileMerge(base: _base, theirs: theirs, fileId: file.id);
        if (!apply(news)) return Taken.later;
        _base = theirs;
        _revision = change.revision;
        return Taken.yes;
      });

  /// The same for the library [id].
  Future<Taken> takeLibrary(
    String id,
    LiveChange change,
    bool Function(FileMerge news) apply,
  ) => _exclusively(() async {
    final known = _libraries[id];
    if (known == null) return Taken.yes;
    if (known.revn < 0) return Taken.no;
    final revn = change.revision.revn;
    if (revn <= known.revn) return Taken.yes;
    if (revn != known.revn + 1) return Taken.no;
    final theirs = ChangeReplay.run(_base, id, change.changes);
    if (theirs == null) return Taken.no;
    final news = FileMerge(base: _base, theirs: theirs, fileId: file.id);
    if (!apply(news)) return Taken.later;
    _base = theirs;
    _libraries[id] = (revn: revn, vern: known.vern);
    return Taken.yes;
  });

  /// From now on, what [news] has loaded counts as the state of the server.
  void accept(FileMerge news) {
    _adopt(news.theirs);
    _isBackupFresh = false;
  }

  /// Uploads the images that occur in [changes] and that the server is missing.
  Future<void> _upload(
    PenpotDocument document,
    List<Json> changes,
    void Function(String message)? onProgress,
  ) async {
    final missing = _mediaOf(
      document,
    ).difference(_media).difference(_uploaded.keys.toSet());
    if (missing.isEmpty) return;
    final wanted = <String>{};
    void visit(Object? value) {
      switch (value) {
        case final String text when missing.contains(text):
          wanted.add(text);
        case final Map<Object?, Object?> map:
          map.values.forEach(visit);
        case final List<Object?> list:
          list.forEach(visit);
      }
    }

    changes.forEach(visit);
    for (final (index, id) in wanted.indexed) {
      onProgress?.call(tr('Image {0} of {1}…', [index + 1, wanted.length]));
      final json = document.entries.keys
          .where((path) => _mediaPath.firstMatch(path)?[1] == id)
          .map(document.jsonOf)
          .firstOrNull;
      final Uint8List? bytes = document.entries[document.mediaToObject[id]];
      if (json == null || bytes == null) {
        throw PenpotServerException(tr('An image is missing in the file.'));
      }
      _uploaded[id] = await client.uploadImage(
        file.id,
        name: json['name'] as String? ?? tr('Image'),
        type: json['mtype'] as String? ?? 'image/png',
        bytes: bytes,
      );
    }
  }

  /// Replaces the identifiers from [ids] in [value], deep inside too.
  static Object? _translated(Object? value, Map<String, String> ids) =>
      ids.isEmpty
      ? value
      : switch (value) {
          final String text => ids[text] ?? text,
          final Map<String, Object?> map => {
            for (final MapEntry(:key, value: inner) in map.entries)
              key: _translated(inner, ids),
          },
          final List<Object?> list => [
            for (final inner in list) _translated(inner, ids),
          ],
          _ => value,
        };
}
