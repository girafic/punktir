import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:path_provider/path_provider.dart';

import '../format/json_utils.dart';
import '../format/penpot_package.dart';
import '../model/document.dart';
import '../online/accounts.dart';
import '../online/dashboard.dart';
import '../online/penpot_client.dart';
import '../online/remote_file.dart';
import '../online/team_fonts.dart';
import 'desktop_window.dart';
import 'offline_sender.dart';

/// What is known about a file from a Penpot server that is on this device.
@immutable
class OfflineFile {
  const OfflineFile({
    required this.account,
    required this.file,
    required this.opened,
    required this.stand,
    required this.server,
    this.mine,
    this.origin,
    this.pageId,
    this.mayEdit = true,
    this.isClosed = true,
    this.problem,
    this.fonts = const [],
    this.size = 0,
  });

  /// Identifier of the account that has opened it, see [PenpotAccount.id].
  final String account;
  final DashFile file;

  /// When it was open for the last time.
  final DateTime opened;

  /// The state of the server without its content, which is in [server].
  final RemoteFacts stand;

  /// Name of the package with the state of the server.
  final String server;

  /// The same with the changes that the server does not have yet.
  final String? mine;

  /// Name of the project.
  final String? origin;
  final String? pageId;
  final bool mayEdit;

  /// Whether nobody works in it any more. Otherwise its tab sends the changes.
  final bool isClosed;

  /// Why the changes could not be sent by themselves.
  final String? problem;

  /// The fonts of its team.
  final List<TeamFont> fonts;

  /// In bytes.
  final int size;

  String get name => file.name;

  /// Whether there are changes that the server does not have yet.
  bool get hasChanges => mine != null;

  OfflineFile copyWith({
    bool? isClosed,
    String? problem,
    int? size,
    bool keepsChanges = true,
  }) => OfflineFile(
    account: account,
    file: file,
    opened: opened,
    stand: stand,
    server: server,
    mine: keepsChanges ? mine : null,
    origin: origin,
    pageId: pageId,
    mayEdit: mayEdit,
    isClosed: isClosed ?? this.isClosed,
    problem: problem,
    fonts: fonts,
    size: size ?? this.size,
  );

  Json toJson() => {
    'account': account,
    'file': {
      'id': file.id,
      'name': file.name,
      'projectId': file.projectId,
      'teamId': file.teamId,
      'modifiedAt': ?file.modified?.toUtc().toIso8601String(),
      'revn': file.revision.revn,
      'vern': file.revision.vern,
      'isShared': file.isShared,
    },
    'opened': opened.toUtc().toIso8601String(),
    'stand': stand.toJson(),
    'server': server,
    'mine': ?mine,
    'origin': ?origin,
    'pageId': ?pageId,
    'mayEdit': mayEdit,
    'isClosed': isClosed,
    'problem': ?problem,
    'fonts': TeamFont.rowsOf(fonts),
  };

  /// `null` if something important is missing.
  static OfflineFile? fromJson(Json json, {int size = 0}) {
    final file = asJson(json['file']);
    final server = json['server'];
    final account = json['account'];
    if (file == null || server is! String || account is! String) return null;
    return OfflineFile(
      account: account,
      file: DashFile.fromJson(file, teamId: ''),
      opened: DateTime.tryParse('${json['opened']}') ?? DateTime(0),
      stand: RemoteFacts.fromJson(asJson(json['stand']) ?? const {}),
      server: server,
      mine: json['mine'] as String?,
      origin: json['origin'] as String?,
      pageId: json['pageId'] as String?,
      mayEdit: json['mayEdit'] != false,
      isClosed: json['isClosed'] == true,
      problem: json['problem'] as String?,
      fonts: TeamFont.of(asJsonList(json['fonts'])),
      size: size,
    );
  }
}

/// A [RemoteStand] without its content.
@immutable
class RemoteFacts {
  const RemoteFacts({
    required this.name,
    required this.revision,
    this.libraries = const {},
    this.uploaded = const {},
    this.missing = const {},
    this.isAgreed = false,
  });

  RemoteFacts.of(RemoteStand stand)
    : name = stand.name,
      revision = stand.revision,
      libraries = stand.libraries,
      uploaded = stand.uploaded,
      missing = stand.missing,
      isAgreed = stand.isAgreed;

  final String name;
  final FileRevision revision;
  final Map<String, FileRevision> libraries;
  final Map<String, String> uploaded;
  final Set<String> missing;
  final bool isAgreed;

  RemoteStand on(PenpotDocument base) => RemoteStand(
    base: base,
    name: name,
    revision: revision,
    libraries: libraries,
    uploaded: uploaded,
    missing: missing,
    isAgreed: isAgreed,
  );

  static Json _json(FileRevision revision) => {
    'revn': revision.revn,
    'vern': revision.vern,
  };

  static FileRevision _revision(Object? value) {
    final json = asJson(value);
    return (
      // Unknown means that the server has something newer.
      revn: doubleOr(json?['revn'], -1).toInt(),
      vern: doubleOr(json?['vern'], 0).toInt(),
    );
  }

  Json toJson() => {
    'name': name,
    'revision': _json(revision),
    'libraries': {
      for (final MapEntry(:key, :value) in libraries.entries) key: _json(value),
    },
    'uploaded': uploaded,
    'missing': [...missing],
    'isAgreed': isAgreed,
  };

  static RemoteFacts fromJson(Json json) => RemoteFacts(
    name: '${json['name'] ?? ''}',
    revision: _revision(json['revision']),
    libraries: {
      for (final MapEntry(:key, :value)
          in (asJson(json['libraries']) ?? const {}).entries)
        key: _revision(value),
    },
    uploaded: {
      for (final MapEntry(:key, :value)
          in (asJson(json['uploaded']) ?? const {}).entries)
        key: '$value',
    },
    missing: asStringList(json['missing']).toSet(),
    isAgreed: json['isAgreed'] == true,
  );
}

/// What was read from this device.
typedef OfflineContent = ({RemoteStand stand, PenpotDocument? mine});

/// Copies of the files that were opened from a Penpot server last. With them,
/// the work goes on without a connection.
///
/// Every file has a folder of its own in `offline`, with its state on the
/// server, the changes that are not there yet, and `about.json`, which names
/// both. That one is written last, so there is always something that fits
/// together, even if the app ends in between.
class OfflineFiles extends ChangeNotifier {
  OfflineFiles({Future<Directory> Function()? folder, bool Function()? isOn})
    : _support = folder ?? getApplicationSupportDirectory,
      _isOn = isOn ?? _always;

  static bool _always() => true;

  /// This many files stay, and together they take up at most [maxSize]. Files
  /// with changes always stay.
  static const int limit = 20;
  static const int maxSize = 500 << 20;

  final Future<Directory> Function() _support;
  final bool Function() _isOn;

  static const String _name = 'offline';
  static const String _about = 'about.json';

  /// Windows see in the data folder that this one has changed.
  static const String mark = 'offline-files.json';

  /// The one opened last comes first.
  List<OfflineFile> get all => _all;
  List<OfflineFile> _all = const [];

  int get size => _all.fold(0, (sum, file) => sum + file.size);

  /// Files that one of [accounts] can open.
  List<OfflineFile> of(Iterable<PenpotAccount> accounts) {
    final ids = {for (final account in accounts) account.id};
    return [
      for (final file in _all)
        if (ids.contains(file.account)) file,
    ];
  }

  OfflineFile? find(String? account, String fileId) => _all
      .where((it) => it.account == account && it.file.id == fileId)
      .firstOrNull;

  bool _isDisposed = false;

  @override
  void dispose() {
    _isDisposed = true;
    super.dispose();
  }

  Future<void> _work = Future.value();

  /// Done as soon as everything is written.
  Future<void> get idle => _work;

  /// One after the other. Without a place to write to, the app goes on without
  /// copies.
  Future<T> _queue<T>(Future<T> Function() step) {
    final result = _work.then((_) => step());
    _work = result.then<void>((_) {}, onError: (Object _) {});
    return result;
  }

  Future<Directory> get _root async =>
      Directory('${(await _support()).path}/$_name');

  static final RegExp _id = RegExp(r'^[0-9a-fA-F-]{36}$');

  /// `null` if the server names files in a way that is not fit for a path.
  static String? _folderOf(String account, String fileId) {
    if (!_id.hasMatch(fileId)) return null;
    // The account is an address, and the same file can be open for several.
    var hash = 0x811c9dc5;
    for (final unit in utf8.encode(account)) {
      hash = ((hash ^ unit) * 0x01000193) & 0xffffffff;
    }
    return '$fileId-${hash.toRadixString(16)}';
  }

  Future<Directory?> _place(OfflineFile file) async {
    final name = _folderOf(file.account, file.file.id);
    return name == null ? null : Directory('${(await _root).path}/$name');
  }

  // --- Reading --------------------------------------------------------------

  /// Reads what is there, only once.
  Future<void> load() => _loading ??= follow();
  Future<void>? _loading;

  /// The same again, another window has changed something.
  Future<void> follow() => _queue(_read);

  Future<void> _read() async {
    final found = <OfflineFile>[];
    try {
      final root = await _root;
      if (root.existsSync()) {
        for (final folder in root.listSync().whereType<Directory>()) {
          final file = await _readIn(folder);
          if (file != null) found.add(file);
        }
      }
    } on FileSystemException catch (error) {
      debugPrint('Offline files: $error');
    }
    _show(found);
  }

  static Future<OfflineFile?> _readIn(Directory folder) async {
    try {
      final about = File('${folder.path}/$_about');
      if (!about.existsSync()) return null;
      final json = asJson(jsonDecode(await about.readAsString()));
      if (json == null) return null;
      var size = 0;
      for (final file in folder.listSync().whereType<File>()) {
        size += file.lengthSync();
      }
      return OfflineFile.fromJson(json, size: size);
    } on Object catch (error) {
      debugPrint('Offline file: $error');
      return null;
    }
  }

  void _show(List<OfflineFile> files) {
    if (_isDisposed) return;
    _all = List.unmodifiable(
      files..sort((a, b) => b.opened.compareTo(a.opened)),
    );
    notifyListeners();
  }

  void _replace(OfflineFile file) => _show([
    for (final other in _all)
      if (other.account != file.account || other.file.id != file.file.id) other,
    file,
  ]);

  /// The content of [file]. `null` if it cannot be read any more.
  Future<OfflineContent?> read(OfflineFile file) => _queue(() async {
    try {
      final folder = await _place(file);
      // Someone may have written it anew in the meantime.
      final now = folder == null ? null : await _readIn(folder);
      if (now == null) return null;
      Future<PenpotDocument> open(String name) async =>
          PenpotPackage.read(await File('${folder!.path}/$name').readAsBytes());
      final base = await open(now.server);
      return (
        stand: now.stand.on(base),
        mine: now.mine == null ? null : await open(now.mine!),
      );
    } on Object catch (error) {
      debugPrint('Offline file: $error');
      return null;
    }
  });

  // --- Writing --------------------------------------------------------------

  /// Follows an open file, see [OfflineCopy]. `null` if nothing of it is to
  /// stay on this device.
  OfflineCopy? copyOf(
    RemoteDocument remote, {
    required PenpotAccount? account,
    required String? origin,
  }) {
    // Whoever does not want to stay signed in does not want this either.
    if (!_isOn() || account == null || !account.isKept || account.id.isEmpty) {
      return null;
    }
    if (_folderOf(account.id, remote.file.id) == null) return null;
    return OfflineCopy._(this, remote, account.id, origin);
  }

  /// Writes [about] and the packages in it that are not there yet. Everything
  /// else in the folder goes.
  Future<OfflineFile> _write(
    OfflineFile about,
    Map<String, Future<Uint8List> Function()> packages,
  ) async {
    final folder = (await _place(about))!;
    if (!folder.existsSync()) {
      final root = await _root;
      if (!root.existsSync()) {
        await root.create(recursive: true);
        // On multi-user systems, others should not read them.
        if (Platform.isMacOS || Platform.isLinux) {
          await Process.run('chmod', ['700', root.path]);
        }
      }
      await folder.create(recursive: true);
    }
    for (final MapEntry(:key, :value) in packages.entries) {
      await File(
        '${folder.path}/$key',
      ).writeAsBytes(await value(), flush: true);
    }
    for (final name in [about.server, ?about.mine]) {
      final file = File('${folder.path}/$name');
      // Another window was faster, or someone has removed it.
      if (!file.existsSync()) throw FileSystemException('', file.path);
    }
    final fresh = File('${folder.path}/$_about.new');
    await fresh.writeAsString(jsonEncode(about.toJson()), flush: true);
    await fresh.rename('${folder.path}/$_about');
    var size = 0;
    for (final file in folder.listSync().whereType<File>()) {
      final name = file.path.split(RegExp(r'[/\\]')).last;
      if (name == about.server || name == about.mine || name == _about) {
        size += file.lengthSync();
      } else if (name.endsWith(_ending)) {
        try {
          await file.delete();
        } on FileSystemException {
          // Windows does not allow that while someone reads it. The next one
          // tries again.
        }
      }
    }
    return about.copyWith(size: size, problem: about.problem);
  }

  static const String _ending = '.penpot';

  Future<OfflineFile> _put(
    OfflineFile about,
    Map<String, Future<Uint8List> Function()> packages,
  ) => _queue(() async {
    final written = await _write(about, packages);
    _replace(written);
    await _prune();
    await _tell();
    return written;
  });

  /// Removes the oldest ones if there are too many.
  Future<void> _prune() async {
    var count = 0;
    var size = 0;
    for (final file in _all) {
      count++;
      size += file.size;
      // The latest one stays, no matter how large it is.
      if (file.hasChanges || count == 1) continue;
      if (count > limit || size > maxSize) {
        await _delete(file);
        count--;
        size -= file.size;
      }
    }
  }

  Future<void> _delete(OfflineFile file) async {
    final folder = await _place(file);
    if (folder != null && folder.existsSync()) {
      try {
        await folder.delete(recursive: true);
      } on FileSystemException catch (error) {
        debugPrint('Offline files: $error');
      }
    }
    _show([
      for (final other in _all)
        if (!identical(other, file)) other,
    ]);
  }

  Future<void> _tell() async {
    // Other windows read everything again then.
    await File(
      '${(await _support()).path}/$mark',
    ).writeAsString('{"files":${_all.length}}');
    DesktopWindow.wrote(mark);
  }

  Future<void> _remove(
    bool Function(OfflineFile file) isMeant, {
    bool all = false,
  }) => _queue(() async {
    try {
      final gone = [
        for (final file in _all)
          if (isMeant(file) && (all || !file.hasChanges)) file,
      ];
      if (gone.isEmpty) return;
      for (final file in gone) {
        await _delete(file);
      }
      await _tell();
    } on FileSystemException catch (error) {
      debugPrint('Offline files: $error');
    }
  });

  /// Removes [file], with its changes too.
  Future<void> remove(OfflineFile file) => _remove(
    (it) => it.account == file.account && it.file.id == file.file.id,
    all: true,
  );

  /// Drops the changes to the file [fileId] that the server does not have.
  Future<void> discard(String? account, String fileId) => _queue(() async {
    if (_all.isEmpty) await _read();
    final file = find(account, fileId);
    if (file == null || !file.hasChanges) return;
    _replace(await _write(file.copyWith(keepsChanges: false), const {}));
    await _tell();
  });

  /// Someone has logged out of [account]. What the server does not have yet
  /// stays until the next login there.
  Future<void> forget(PenpotAccount account) =>
      _remove((file) => file.account == account.id);

  /// Removes every file that the server has too.
  Future<void> clear() => _remove((_) => true);

  // --- Sending --------------------------------------------------------------

  static const Duration _pause = Duration(seconds: 30);

  /// After an answer that will not be different in a moment.
  static const Duration _longPause = Duration(minutes: 10);

  Timer? _timer;
  bool _isSending = false;
  final Map<String, DateTime> _notBefore = {};
  void Function()? _unfollow;

  /// Sends the changes to files that nobody has open, as soon as their server
  /// is there. [onSent] gets the file and what both sides had changed.
  void start(
    PenpotAccounts accounts, {
    required void Function(OfflineFile file, Set<String> overruled) onSent,
  }) {
    void look() => unawaited(send(accounts, onSent: onSent));
    void again() {
      // Someone may have logged in again.
      _notBefore.clear();
      look();
    }

    stop();
    _timer = Timer.periodic(_pause, (_) => look());
    accounts.addListener(again);
    _unfollow = () => accounts.removeListener(again);
    unawaited(load().then((_) => look()));
  }

  void stop() {
    _timer?.cancel();
    _timer = null;
    _unfollow?.call();
    _unfollow = null;
  }

  Future<void> send(
    PenpotAccounts accounts, {
    required void Function(OfflineFile file, Set<String> overruled) onSent,
  }) async {
    if (_isSending || _isDisposed) return;
    _isSending = true;
    try {
      for (final file in _all) {
        if (!file.hasChanges || !file.isClosed || !file.stand.isAgreed) {
          continue;
        }
        await accounts.load();
        final account = accounts.byId(file.account);
        final key = _folderOf(file.account, file.file.id);
        if (account == null || key == null) continue;
        if (_notBefore[key]?.isAfter(DateTime.now()) ?? false) continue;
        _notBefore.remove(key);
        try {
          final overruled = await _sendOne(file, account.client);
          if (overruled != null) onSent(file, overruled);
        } on ServerUnreachable {
          continue;
        } on PenpotServerException catch (error) {
          _notBefore[key] = DateTime.now().add(_longPause);
          await _note(file, error.message);
        } on Object catch (error) {
          debugPrint('Sending “${file.name}”: $error');
          _notBefore[key] = DateTime.now().add(_longPause);
        }
      }
    } finally {
      _isSending = false;
    }
  }

  static const String _claim = 'sending';

  /// `null` if there was nothing to do.
  Future<Set<String>?> _sendOne(OfflineFile file, PenpotClient client) async {
    final folder = await _place(file);
    if (folder == null || !folder.existsSync()) return null;
    final claim = File('${folder.path}/$_claim');
    if (claim.existsSync()) {
      final age = DateTime.now().difference(claim.lastModifiedSync());
      // Another window is at it, unless it ended there.
      if (age < const Duration(minutes: 5)) return null;
      claim.deleteSync();
    }
    try {
      await claim.create(exclusive: true);
    } on FileSystemException {
      return null;
    }
    try {
      final now = await _readIn(folder);
      if (now == null || !now.hasChanges || !now.isClosed) return null;
      final content = await read(now);
      final mine = content?.mine;
      if (content == null || mine == null) return null;
      final sender = OfflineSender(
        RemoteDocument.kept(
          client: client,
          file: now.file.remote,
          stand: content.stand,
        ),
        mine,
      );
      await sender.send();
      final stand = sender.remote.stand;
      final bytes = await PenpotPackage.write(stand.base);
      return await _queue(() async {
        // Someone may have opened it in the meantime, then its tab goes on.
        final later = await _readIn(folder);
        if (later == null || later.mine != now.mine || !later.isClosed) {
          return null;
        }
        final server = _fresh('server');
        _replace(
          await _write(
            OfflineFile(
              account: now.account,
              file: now.file,
              opened: now.opened,
              stand: RemoteFacts.of(stand),
              server: server,
              origin: now.origin,
              pageId: now.pageId,
              mayEdit: now.mayEdit,
              fonts: now.fonts,
            ),
            {server: () async => bytes},
          ),
        );
        await _tell();
        return sender.overruled;
      });
    } finally {
      if (claim.existsSync()) await claim.delete();
    }
  }

  /// Someone has to open [file] to go on.
  Future<void> _note(OfflineFile file, String problem) => _queue(() async {
    final folder = await _place(file);
    final now = folder == null ? null : await _readIn(folder);
    if (now == null || now.problem == problem) return;
    _replace(await _write(now.copyWith(problem: problem), const {}));
    await _tell();
  });

  static int _count = 0;

  static String _fresh(String kind) =>
      '${DateTime.now().microsecondsSinceEpoch}-${_count++}-$kind$_ending';
}

/// Nothing is to stay on this device.
class OfflineOff implements Exception {
  const OfflineOff();
}

/// Keeps the copy of an open file up to date.
class OfflineCopy {
  OfflineCopy._(this._files, this._remote, this._account, this._origin);

  final OfflineFiles _files;
  final RemoteDocument _remote;
  final String _account;
  final String? _origin;

  /// The fonts of the team, once they are known.
  List<TeamFont> fonts = const [];
  String? pageId;
  bool mayEdit = true;

  /// What has been written, or is on its way.
  OfflineFile? _about;
  PenpotDocument? _base;
  PenpotDocument? _mine;

  /// Nothing more is written, for example because the file is gone.
  bool _isOver = false;

  /// Goes on with [about], which has been read as [content].
  void resume(OfflineFile about, OfflineContent content) {
    _about = about;
    _base = content.stand.base;
    _mine = content.mine;
    fonts = about.fonts;
    pageId = about.pageId;
    mayEdit = about.mayEdit;
  }

  /// Whether the server had something new since the last time.
  bool get isBehind =>
      !_isOver && _files._isOn() && !identical(_base, _remote.base);

  /// Writes what is new. [mine] is the document with changes that the server
  /// does not have yet. If the package with the state of the server is at hand,
  /// it is [bytes].
  Future<void> write({
    PenpotDocument? mine,
    Uint8List? bytes,
    bool isClosed = false,
  }) async {
    try {
      await _write(mine, bytes, isClosed);
    } on FileSystemException {
      // The files from before may be gone, now everything is written again.
      await _write(mine, null, isClosed);
    }
  }

  Future<void> _write(PenpotDocument? mine, Uint8List? bytes, bool isClosed) {
    if (_isOver) return Future.value();
    if (!_files._isOn()) throw const OfflineOff();
    final stand = _remote.stand;
    final file = _remote.file;
    final packages = <String, Future<Uint8List> Function()>{};
    final isKnown = identical(stand.base, _base) && _about != null;
    final server = isKnown ? _about!.server : OfflineFiles._fresh('server');
    if (!isKnown) {
      packages[server] = () async =>
          bytes ?? await PenpotPackage.write(stand.base);
    }
    String? own;
    if (mine != null) {
      own = identical(mine, _mine) ? _about?.mine : null;
      if (own == null) {
        own = OfflineFiles._fresh('mine');
        packages[own] = () => PenpotPackage.write(mine);
      }
    }
    return _put(
      OfflineFile(
        account: _account,
        file: DashFile(
          id: file.id,
          name: mine?.name ?? stand.name,
          projectId: file.projectId,
          teamId: file.teamId,
          modified: file.modified,
          revision: stand.revision,
          isShared: _remote.isShared,
        ),
        opened: DateTime.now(),
        stand: RemoteFacts.of(stand),
        server: server,
        mine: own,
        origin: _origin,
        pageId: pageId,
        mayEdit: mayEdit,
        isClosed: isClosed,
        fonts: fonts,
      ),
      packages,
      stand.base,
      mine,
    );
  }

  /// The server has everything now. That is noted at once, otherwise the
  /// changes would come again after a crash. Its new state takes longer and can
  /// wait, see [write].
  Future<void> settle() {
    final about = _about;
    if (_isOver || about == null || !about.hasChanges) return Future.value();
    return _put(about.copyWith(keepsChanges: false), const {}, _base, null);
  }

  Future<void> _put(
    OfflineFile about,
    Map<String, Future<Uint8List> Function()> packages,
    PenpotDocument? base,
    PenpotDocument? mine,
  ) async {
    _about = about;
    _base = base;
    _mine = mine;
    try {
      await _files._put(about, packages);
    } on Object {
      // The next one writes everything again.
      _about = null;
      _base = _mine = null;
      rethrow;
    }
  }

  /// The file is not for this account any more.
  Future<void> drop() async {
    _isOver = true;
    await _files.idle;
    if (_files.find(_account, _remote.file.id) case final file?) {
      await _files.remove(file);
    }
  }
}
