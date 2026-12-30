// Checks saving against a real Penpot on the own computer. Starts as an app of
// its own:
//
//   flutter run -d macos --release -t tool/check_server.dart
//
// `--dart-define=SERVER=http://localhost:3450` names the address. Demo accounts
// have to be allowed there (`enable-demo-users`) and access tokens
// (`enable-access-tokens`). The app creates a demo account, edits copies of the
// demo file in it, reloads each one after saving and compares.
//
// `--dart-define=TESTS=svg` only checks how Penpot draws pasted SVG, the name
// of a case such as `Plugins` only that one.
//
// `--dart-define=OUT=/some/folder` writes the results there, also from the
// simulator of the iPad.
//
// `--dart-define=KEEP=true` leaves the editor logged in with this account
// afterwards, so that the interface can be tried out too. A login that it
// already had gets lost.
import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:ui' as ui;

import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';
import 'package:path_provider/path_provider.dart';
import 'package:punktir/editor/editor_controller.dart';
import 'package:punktir/editor/layout_edit.dart';
import 'package:punktir/editor/library_editor.dart';
import 'package:punktir/editor/shape_factory.dart';
import 'package:punktir/editor/svg_import.dart';
import 'package:punktir/format/document_edit.dart';
import 'package:punktir/format/font_file.dart';
import 'package:punktir/format/json_utils.dart';
import 'package:punktir/format/penpot_package.dart';
import 'package:punktir/format/token_store.dart';
import 'package:punktir/geometry/combine.dart';
import 'package:punktir/model/document.dart';
import 'package:punktir/model/shape.dart';
import 'package:punktir/model/tokens.dart';
import 'package:punktir/online/account.dart';
import 'package:punktir/online/accounts.dart';
import 'package:punktir/online/comment_desk.dart';
import 'package:punktir/online/comments.dart';
import 'package:punktir/online/connection.dart';
import 'package:punktir/online/dashboard.dart';
import 'package:punktir/online/dashboard_desk.dart';
import 'package:punktir/online/imports.dart';
import 'package:punktir/online/library_desk.dart';
import 'package:punktir/online/live_sync.dart';
import 'package:punktir/online/penpot_client.dart';
import 'package:punktir/online/remote_file.dart';
import 'package:punktir/online/share_links.dart';
import 'package:punktir/online/team_fonts.dart';
import 'package:punktir/online/teams.dart';
import 'package:punktir/online/thumbnails.dart';
import 'package:punktir/online/version_desk.dart';
import 'package:punktir/online/webhooks.dart';
import 'package:punktir/platform/desktop_window.dart';
import 'package:punktir/platform/offline_files.dart';
import 'package:punktir/platform/server_access.dart';
import 'package:punktir/render/dart_ui_renderer.dart';
import 'package:punktir/render/font_files.dart';
import 'package:punktir/render/image_store.dart';

import '../test/plugin_data.dart';

const _address = String.fromEnvironment(
  'SERVER',
  defaultValue: 'http://localhost:3450',
);

const _remember = bool.fromEnvironment('KEEP');
const _only = String.fromEnvironment('TESTS');
const _out = String.fromEnvironment('OUT');

const _visible = Rect.fromLTWH(-200, 900, 800, 600);

Future<void> main() async {
  WidgetsFlutterBinding.ensureInitialized();
  await FontFiles.load();
  runApp(const _CheckApp());
}

class _CheckApp extends StatefulWidget {
  const _CheckApp();

  @override
  State<_CheckApp> createState() => _CheckAppState();
}

class _CheckAppState extends State<_CheckApp> {
  final List<String> _log = [];
  File? _file;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((_) => _start());
  }

  void _say(String line) {
    debugPrint('SERVER $line');
    _file?.writeAsStringSync('$line\n', mode: FileMode.append);
    if (mounted) setState(() => _log.add(line));
  }

  Future<void> _start() async {
    // The same permission for a folder as with `check_files.dart`.
    final memo = File(
      '${(await getApplicationSupportDirectory()).path}/check.json',
    );
    if (_out.isNotEmpty) {
      _file = File('$_out/server.txt')..writeAsStringSync('');
    } else if (memo.existsSync()) {
      final permit = asJson(jsonDecode(memo.readAsStringSync()))?['permit'];
      final folder = permit is String && permit.isNotEmpty
          ? await DesktopWindow.usePermit(base64Decode(permit))
          : null;
      if (folder != null) {
        _file = File('$folder/server.txt')..writeAsStringSync('');
      }
    }
    try {
      await _ServerCheck(_say, folder: _file?.parent.path).run();
    } on Object catch (error, stack) {
      _say('ABORTED $error\n$stack');
    }
    _say('DONE');
  }

  @override
  Widget build(BuildContext context) => Directionality(
    textDirection: TextDirection.ltr,
    child: ColoredBox(
      color: const Color(0xFF18181A),
      child: ListView(
        reverse: true,
        padding: const EdgeInsets.all(40),
        children: [
          for (final line in _log.reversed)
            Text(
              line,
              style: const TextStyle(fontSize: 13, color: Color(0xFFFFFFFF)),
            ),
        ],
      ),
    ),
  );
}

/// Remembers logins until the check ends.
class _KnownStore implements LoginStore {
  List<ServerLogin> _logins = const [];

  @override
  Future<List<ServerLogin>> read() async => _logins;

  @override
  Future<void> write(List<ServerLogin> logins) async => _logins = logins;
}

class _NoStore implements LoginStore {
  const _NoStore();

  @override
  Future<List<ServerLogin>> read() async => const [];

  @override
  Future<void> write(List<ServerLogin> logins) async {}
}

/// A window with a file from the server, with everything that belongs to it.
class _Window {
  _Window._(this.window, this.remote, void Function(String line) say) {
    sync = LiveSync(
      editor,
      onNotice: (text) => say('     $text'),
      onSaved: (_, _) => desk.saved(),
      onLoaded: () {
        loads++;
        desk.checkSoon();
      },
      onLibrary: () => desk.checkSoon(),
      onQuestion: (_) async => true,
      isBusy: () => false,
    )..attach(remote);
    desk = LibraryDesk(editor, sync)..attach(remote);
  }

  static Future<_Window> open(
    PenpotClient client,
    RemoteFile file,
    void Function(String line) say,
  ) async {
    final document = await PenpotPackage.read(await client.download(file.id));
    final window = _Desk();
    window.editor.open(document);
    return _Window._(
      window,
      RemoteDocument(client: client, file: file, document: document),
      say,
    );
  }

  final _Desk window;
  final RemoteDocument remote;
  late final LiveSync sync;
  late final LibraryDesk desk;
  int loads = 0;

  EditorController get editor => window.editor;

  /// From now on it saves by itself.
  void confirm() {
    editor.markSaved();
    sync.saved();
    desk.saved();
  }

  void dispose() {
    desk.dispose();
    sync.dispose();
    editor.dispose();
  }
}

class _ServerCheck {
  _ServerCheck(this.say, {this.folder});

  /// Pictures for looking at go here.
  final String? folder;
  final void Function(String line) say;
  final Uri server = PenpotClient.parseServer(_address);
  final List<Cookie> _cookies = [];

  late final PenpotConnection _connection;
  late final PenpotClient client;

  /// The same account, logged in as in the browser.
  late final PenpotClient live;
  late final RemoteProject drafts;
  late final Uint8List demo;
  int _failed = 0;

  /// Access to the demo account of this check.
  late final ({String email, String password}) _login;

  /// Commands that the editor itself does not know, as the account that is
  /// logged in.
  Future<Object?> _call(String command, Json params) async {
    final http = HttpClient();
    try {
      final request = await http.postUrl(
        server.resolve('api/main/methods/$command'),
      );
      request.headers
        ..set('accept', 'application/json')
        ..set('content-type', 'application/json')
        ..set('x-client', 'punktir');
      request
        ..cookies.addAll(_cookies)
        ..add(utf8.encode(jsonEncode(params)));
      final answer = await request.close();
      _cookies.addAll(answer.cookies);
      final text = await utf8.decodeStream(answer);
      if (answer.statusCode >= 300) {
        throw StateError('$command: ${answer.statusCode} $text');
      }
      return text.isEmpty ? null : jsonDecode(text);
    } finally {
      http.close();
    }
  }

  Future<HttpAnswer> _send(HttpAsk ask) async {
    final answer = await sendOverNetwork(ask);
    if (answer.status >= 400) {
      final text = answer.text.replaceAll(RegExp(r'\s+'), ' ');
      say(
        '     ${answer.status} ${ask.uri.pathSegments.last}: '
        '${text.length > 1500 ? text.substring(0, 1500) : text}',
      );
    }
    return answer;
  }

  Future<void> run() async {
    if (!const ['localhost', '127.0.0.1'].contains(server.host)) {
      throw StateError('This check only creates demo accounts locally.');
    }
    final account = asJson(
      await _call('create-demo-profile', {'skipOnboarding': true}),
    )!;
    final (email, password) = ('${account['email']}', '${account['password']}');
    _login = (email: email, password: password);
    await _call('login-with-password', {'email': email, 'password': password});
    final token = asJson(
      await _call('create-access-token', {'name': 'Punktir check'}),
    )!['token'];
    final connection = _connection = PenpotConnection(
      PenpotAccounts(
        send: _send,
        store: _remember ? deviceLoginStore : const _NoStore(),
        open: openLiveChannel,
      ),
    );
    await connection.connect(_address, '$token', remember: false);
    client = connection.client!;
    say('Signed in as ${connection.account}');
    await connection.login(_address, email, password, remember: _remember);
    live = connection.client!;
    _expect('with a password too', isRight: live.isLive);
    final projects = await client.projects();
    drafts = projects.first;
    say('Projects: ${projects.map((p) => '${p.team}/${p.name}').join(', ')}');
    final data = await rootBundle.load('assets/demo.penpot');
    demo = data.buffer.asUint8List(data.offsetInBytes, data.lengthInBytes);
    await _Desk.prepare(demo);

    if (_only == 'svg') return _drawings();
    if (_cases[_only] case final steps?) {
      await _case(_only, steps);
      return _live();
    }
    for (final MapEntry(key: name, value: steps) in _cases.entries) {
      try {
        await _case(name, steps);
      } on Object catch (error, stack) {
        _failed++;
        say('  ERROR $error\n${'$stack'.split('\n').take(6).join('\n')}');
      }
    }
    final others = [
      _conflict,
      _librarySource,
      _sharing,
      _versions,
      _links,
      _drawings,
      _dashboard,
      _teamFonts,
      _teams,
      _comments,
      _follow,
      _live,
      _offline,
      _accounts,
      // Last, a different password applies afterwards.
      _account,
    ];
    for (final check in others) {
      try {
        await check();
      } on Object catch (error, stack) {
        _failed++;
        say('  ERROR $error\n${'$stack'.split('\n').take(6).join('\n')}');
      }
    }
    say(
      'RESULT ${_cases.length + others.length} cases, $_failed with findings',
    );
  }

  Future<RemoteFile> _upload(String name) async {
    // The name is in the package, the interface stores it like this too.
    final desk = _Desk();
    desk.editor
      ..open(await PenpotPackage.read(demo))
      ..renameDocument(name);
    final bytes = await PenpotPackage.write(desk.editor.document!);
    desk.editor.dispose();
    await client.upload(projectId: drafts.id, name: name, bytes: bytes);
    final files = await client.files(drafts);
    return files.firstWhere(
      (f) => f.name == name,
      orElse: () => throw StateError(
        'Not found: $name in ${files.map((f) => f.name).toList()}',
      ),
    );
  }

  Future<void> _case(String name, List<void Function(_Desk desk)> steps) async {
    say('CASE $name');
    final file = await _upload('Check $name');
    final desk = _Desk();
    final start = await PenpotPackage.read(await client.download(file.id));
    desk.editor.open(start);
    final remote = RemoteDocument(client: client, file: file, document: start);
    for (final (index, step) in steps.indexed) {
      step(desk);
      await _saveAndCompare(desk, remote, 'Step ${index + 1}');
    }
    // And everything back.
    while (desk.editor.canUndo) {
      desk.editor.undo();
    }
    await _saveAndCompare(desk, remote, 'Undone');
    desk.editor.dispose();
    await _call('delete-file', {'id': file.id});
  }

  Future<void> _saveAndCompare(
    _Desk desk,
    RemoteDocument remote,
    String label,
  ) async {
    final document = desk.editor.document!;
    final changes = remote.changesIn(document);
    final watch = Stopwatch()..start();
    await remote.save(document);
    final ms = watch.elapsedMilliseconds;
    final id = remote.file.id;
    final now = withJsonEntry(
      await PenpotPackage.read(await client.download(id)),
      'files/$id/plugin-data.json',
      await client.pluginDataOf(id),
    );
    final found = _Comparison(document, now, remote.uploaded).run();
    if (remote.isStale) found.add('counts as outdated');
    say(
      '  $label: ${changes.changes.length} changes, $ms ms, ${found.isEmpty ? 'equal' : '${found.length} DEVIATIONS'}',
    );
    found.take(12).forEach((line) => say('     $line'));
    if (found.isNotEmpty) _failed++;
  }

  /// Inserts the references from `test/svg` and lets Penpot's exporter draw
  /// them. The pictures go to the results as `penpot-….png`.
  Future<void> _drawings() async {
    say('CASE SVG, drawn by Penpot');
    final samples = Directory('$folder/test/svg');
    if (folder == null || !samples.existsSync()) {
      return say('  without references');
    }
    final file = await _upload('Check SVG');
    final desk = _Desk();
    final start = await PenpotPackage.read(await client.download(file.id));
    desk.editor.open(start);
    final remote = RemoteDocument(client: client, file: file, document: start);
    final drawn = <String, String>{};
    for (final sample in samples.listSync().whereType<File>()) {
      final name = sample.uri.pathSegments.last;
      if (!name.endsWith('.svg')) continue;
      final svg = await SvgFile.read(
        sample.readAsStringSync(),
        name: name.replaceFirst('.svg', ''),
        decode: readImage,
      );
      desk.editor.insertSvg(svg, Offset(5000.0 + drawn.length * 200, 0));
      drawn[svg.name] = desk.editor.selectedShapes.single.id;
    }
    await _saveAndCompare(desk, remote, '${drawn.length} references');
    final page = desk.editor.page!.id;
    for (final MapEntry(key: name, value: id) in drawn.entries) {
      final picture = await _exported(file.id, page, id);
      File('$folder/penpot-$name.png').writeAsBytesSync(picture);
    }
    _expect('drawn', isRight: true);
    desk.editor.dispose();
    await _call('delete-file', {'id': file.id});
  }

  /// PNG at twice the size, drawn by Penpot.
  Future<Uint8List> _exported(String file, String page, String shape) async {
    final http = HttpClient();
    try {
      final profile = asJson(await _call('get-profile', const {}))!['id'];
      final ask = await http.postUrl(server.resolve('api/export'));
      ask.headers.set('content-type', 'application/transit+json');
      ask
        ..cookies.addAll(_cookies)
        ..add(
          utf8.encode(
            jsonEncode({
              '~:cmd': '~:export-shapes',
              '~:wait': true,
              '~:profile-id': '~u$profile',
              '~:exports': [
                {
                  '~:file-id': '~u$file',
                  '~:page-id': '~u$page',
                  '~:object-id': '~u$shape',
                  '~:type': '~:png',
                  '~:suffix': '',
                  '~:scale': 2,
                  '~:name': 'image',
                },
              ],
            }),
          ),
        );
      final answer = await ask.close();
      final text = await utf8.decodeStream(answer);
      final uri = RegExp(r'https?://[^"\s]+').firstMatch(text)?[0];
      if (answer.statusCode != 200 || uri == null) {
        throw StateError('Export: ${answer.statusCode} $text');
      }
      final load = await http.getUrl(server.resolve(Uri.parse(uri).path));
      load.cookies.addAll(_cookies);
      final picture = await load.close();
      if (picture.statusCode != 200) {
        throw StateError('Image: ${picture.statusCode} $uri');
      }
      return Uint8List.fromList([await for (final part in picture) ...part]);
    } finally {
      http.close();
    }
  }

  /// Reports a deviation if [isRight] is not true.
  void _expect(String label, {required bool isRight}) {
    if (!isRight) _failed++;
    say('  $label: ${isRight ? 'right' : 'DEVIATION'}');
  }

  /// Two editors with the same file.
  Future<void> _conflict() async {
    say('CASE Two editors');
    final file = await _upload('Check conflict');
    final bytes = await client.download(file.id);
    final desks = [_Desk(), _Desk()];
    final remotes = <RemoteDocument>[];
    for (final desk in desks) {
      final document = await PenpotPackage.read(bytes);
      desk.editor.open(document);
      remotes.add(
        RemoteDocument(client: client, file: file, document: document),
      );
    }
    final [first, second] = desks;
    // Own, common and new things on both sides.
    first
      ..rename('Star', 'Star 1')
      ..rename('Title', 'Title 1')
      ..draw(EditorTool.rect, const Rect.fromLTWH(3000, 0, 100, 80))
      ..rename('Rectangle', 'New 1')
      ..saveToken('brand.red', TokenType.color, '#ff0000')
      ..editor.assets.addColor({'color': '#FF0000', 'opacity': 1}, name: 'Red');
    second
      ..editor.select([second.id('Star')])
      ..editor.moveSelectionBy(const Offset(40, 0))
      ..rename('Title', 'Title 2')
      ..draw(EditorTool.rect, const Rect.fromLTWH(3200, 0, 100, 80))
      ..rename('Rectangle', 'New 2')
      ..saveToken('brand.blue', TokenType.color, '#0000ff')
      ..editor.assets.addColor({
        'color': '#0000FF',
        'opacity': 1,
      }, name: 'Blue');
    await remotes.first.save(first.editor.document!);
    _expect('new state noticed', isRight: await remotes.last.hasNews());
    _expect('not the own one', isRight: !await remotes.first.hasNews());
    try {
      await remotes.last.save(second.editor.document!);
      _expect('Conflict', isRight: false);
    } on RemoteConflict catch (error) {
      say('  erkannt: ${error.message}');
    }
    final steps = second.editor.historyDepth;
    final news = await remotes.last.fetchNews();
    second.editor.takeOver(news.merge(second.editor.document!), news.carry);
    remotes.last.accept(news);
    say('  overruled: ${news.overruled}');
    _expect(
      'merged',
      isRight:
          {'Star 1', 'Title 2', 'New 1', 'New 2'}.every(second.has) &&
          second.editor.assets.of(AssetKind.colors).length == 2 &&
          second.editor.tokens.library['Base']!.tokens.length >= 2 &&
          second.editor.historyDepth == steps,
    );
    await _saveAndCompare(second, remotes.last, 'Saved merged');
    while (second.editor.canUndo) {
      second.editor.undo();
    }
    _expect(
      'Undo only takes back own changes',
      isRight:
          {'Star 1', 'Title 1', 'New 1'}.every(second.has) &&
          !second.has('New 2'),
    );
    await _saveAndCompare(second, remotes.last, 'Undone');
    final versions = asJsonList(
      await _call('get-file-snapshots', {'fileId': file.id}),
    );
    say('  versions: ${versions.map((v) => v['label']).join(', ')}');
    await _call('delete-file', {'id': file.id});
  }

  /// After uploading it continues in the new file, with the history.
  Future<void> _follow() async {
    say('CASE Upload and continue');
    final desk = _Desk();
    desk.editor
      ..open(await PenpotPackage.read(demo))
      ..renameDocument('Check upload');
    desk
      ..rename('Star', 'Comet')
      ..draw(EditorTool.rect, const Rect.fromLTWH(3000, 0, 100, 80));
    desk.editor
      ..select([desk.id('Mask')])
      ..deleteSelection();
    final document = desk.editor.document!;
    final ids = await live.upload(
      projectId: drafts.id,
      name: document.name,
      bytes: await PenpotPackage.write(document),
    );
    final upload = await RemoteDocument.follow(
      client: live,
      project: drafts,
      uploaded: document,
      ids: ids,
    );
    _expect('file found', isRight: upload != null);
    final remote = upload!.remote;
    desk.editor.takeOver(upload.merge(document), upload.carry);
    _expect('nothing pending', isRight: !remote.differs(desk.editor.document!));
    while (desk.editor.canUndo) {
      desk.editor.undo();
    }
    _expect(
      'Undo',
      isRight: desk.has('Star') && desk.has('Mask') && !desk.has('Rectangle'),
    );
    await _saveAndCompare(desk, remote, 'Undone');
    desk.editor.dispose();
    await _call('delete-file', {'id': remote.file.id});
  }

  /// Two windows with a live connection. The first one edits, everything has to
  /// appear by itself in the second one.
  Future<void> _live() async {
    say('CASE Live');
    for (final MapEntry(key: name, value: steps) in _cases.entries) {
      if (_cases.containsKey(_only) && name != _only) continue;
      final file = await _upload('Check live $name');
      final bytes = await live.download(file.id);
      final desks = [_Desk(), _Desk()];
      final remotes = <RemoteDocument>[];
      final syncs = <LiveSync>[];
      var loads = 0;
      for (final desk in desks) {
        final document = await PenpotPackage.read(bytes);
        desk.editor.open(document);
        final remote = RemoteDocument(
          client: live,
          file: file,
          document: document,
        );
        remotes.add(remote);
        syncs.add(
          LiveSync(
            desk.editor,
            onNotice: (text) => say('     $text'),
            onSaved: (_, _) {},
            onLoaded: () {
              loads++;
              // Like the editor as long as a plugin is running in it.
              if (name == 'Plugins') syncs.last.loadPluginData().ignore();
            },
            onLibrary: () {},
            onQuestion: (_) async => true,
            isBusy: () => false,
          )..attach(remote),
        );
        // If both come at the same moment, they do not always learn about each
        // other.
        await _until(() => syncs.last.room!.isConnected);
        await Future<void>.delayed(const Duration(milliseconds: 200));
      }
      final [first, second] = desks;
      await _until(() => syncs.every((sync) => sync.room!.people.length == 2));
      _expect(
        '$name: both there',
        isRight: syncs.every((sync) => sync.room!.people.length == 2),
      );
      if (_cases.keys.first == name) {
        final page = first.editor.page!;
        syncs.first.room!.movePointer(page, const Offset(12.5, -40), 2);
        await _until(() => syncs.last.room!.pointersOn(page.id).isNotEmpty);
        _expect(
          'cursor',
          isRight:
              syncs.last.room!.pointersOn(page.id).firstOrNull?.point ==
              const Offset(12.5, -40),
        );
      }
      // Penpot does not report a new name to the others.
      Iterable<String> differences() => _Comparison(
        first.editor.document!,
        second.editor.document!,
        remotes.first.uploaded,
      ).run().where((line) => !line.startsWith('Name:'));
      final found = <String>[];
      final waits = <int>[];
      for (final (index, step) in steps.indexed) {
        step(first);
        if (index == 0) {
          await remotes.first.save(first.editor.document!);
          first.editor.markSaved();
        }
        final watch = Stopwatch()..start();
        await _until(() => !first.editor.isDirty && differences().isEmpty);
        waits.add(watch.elapsedMilliseconds);
        found.addAll(differences().map((line) => 'Step ${index + 1}: $line'));
        if (found.isNotEmpty) break;
      }
      say(
        '  $name: ${waits.join(', ')} ms, loaded completely $loads times, ${found.isEmpty ? 'equal' : '${found.length} DEVIATIONS'}',
      );
      found.take(8).forEach((line) => say('     $line'));
      if (found.isNotEmpty) _failed++;
      for (final sync in syncs) {
        sync.dispose();
      }
      for (final desk in desks) {
        desk.editor.dispose();
      }
      await _call('delete-file', {'id': file.id});
    }
  }

  /// Waits until [isDone] is true, at most ten seconds.
  static Future<void> _until(bool Function() isDone) async {
    for (var i = 0; i < 100 && !isDone(); i++) {
      await Future<void>.delayed(const Duration(milliseconds: 100));
    }
  }

  /// A file that takes its tokens from a library, and back.
  Future<void> _librarySource() async {
    say('CASE Tokens from a library');
    final app = blankDocument('Check app', newId);
    final brand = blankDocument('Check brand', newId);
    TokenLibrary library(String value) => TokenLibrary({
      'ground': {
        'tint': {r'$type': 'color', r'$value': value},
      },
      'extra': {
        'radius': {r'$type': 'borderRadius', r'$value': '4'},
      },
      r'$themes': [
        {
          'id': newId(),
          'name': 'Light',
          'group': 'Mode',
          'description': '',
          'selectedTokenSets': {'ground': 'enabled'},
        },
      ],
      r'$metadata': {
        'tokenSetOrder': ['ground', 'extra'],
        'activeThemes': ['Mode/Light'],
        'activeSets': ['ground'],
      },
    });
    var both = app.copyWith(
      pages: [...app.pages, ...brand.pages],
      entries: {...brand.entries, ...app.entries},
    );
    final manifest = both.jsonOf('manifest.json')!;
    both = withJsonEntry(both, 'manifest.json', {
      ...manifest,
      'files': [
        ...asJsonList(manifest['files']),
        ...asJsonList(brand.jsonOf('manifest.json')!['files']),
      ],
      'relations': [
        [app.mainFileId, brand.mainFileId],
      ],
    });
    both = TokenStore(both, brand.mainFileId).write(library('#ff0000'));
    both = TokenStore(both, app.mainFileId).write(library('#00ff00'));
    await client.upload(
      projectId: drafts.id,
      name: app.name,
      bytes: await PenpotPackage.write(both),
    );
    final file = (await client.files(
      drafts,
    )).firstWhere((f) => f.name == app.name);
    final desk = _Desk();
    final start = await PenpotPackage.read(await client.download(file.id));
    desk.editor.open(start);
    final remote = RemoteDocument(client: client, file: file, document: start);
    final tokens = desk.editor.tokens;
    final source = tokens.store.candidates.single;
    String? shown() => tokens.resolved['tint']?.token.value as String?;
    _expect('own tokens', isRight: shown() == '#00ff00');
    say('  ${tokens.takeFrom(source) ?? 'converted'}');
    await _saveAndCompare(desk, remote, 'From the library');
    _expect('its tokens', isRight: shown() == '#ff0000');
    tokens.edit('set', (l) => l.withSetActive('extra', active: true));
    await _saveAndCompare(desk, remote, 'Other Set');
    tokens.takeFrom(file.id);
    await _saveAndCompare(desk, remote, 'Own again');
    _expect('own again', isRight: shown() == '#00ff00');
    desk.editor.dispose();
  }

  /// A shared library and a file that uses it, both open.
  Future<void> _sharing() async {
    say('CASE Shared library');
    final windows = <_Window>[];
    Future<_Window> open(RemoteFile file) async {
      final window = await _Window.open(live, file, say);
      windows.add(window);
      return window;
    }

    Future<RemoteFile> put(String name, void Function(EditorController) draw) {
      final editor = EditorController()..open(blankDocument(name, newId));
      draw(editor);
      return PenpotPackage.write(editor.document!).then((bytes) async {
        editor.dispose();
        await client.upload(projectId: drafts.id, name: name, bytes: bytes);
        return (await client.files(drafts)).firstWhere((f) => f.name == name);
      });
    }

    Shape add(EditorController to, String name, Rect rect, String hex) {
      final shape =
          createShape(
            id: newId(),
            tool: EditorTool.rect,
            rect: rect,
            parent: to.page!.root,
          ).patched({
            'name': name,
            'fills': [
              {'fillColor': hex, 'fillOpacity': 1},
            ],
          });
      to.insert(name, shape, kRootId);
      return to.page![shape.id]!;
    }

    final shelfFile = await put('Check blocks', (editor) {
      final box = add(
        editor,
        'Box',
        const Rect.fromLTWH(0, 0, 100, 60),
        '#112233',
      );
      editor.select([box.id]);
      editor
        ..createComponentFromSelection()
        ..assets.addColor(const {'color': '#FF0000', 'opacity': 1}, name: 'Red')
        ..assets.addTypography(name: 'Title');
    });
    final appFile = await put('Check page', (editor) {
      add(editor, 'Fill', const Rect.fromLTWH(0, 300, 50, 50), '#000000');
    });
    final shelf = await open(shelfFile);
    final app = await open(appFile);
    final id = shelfFile.id;
    Shape named(_Window window, String name) => window
        .editor
        .page!
        .objects
        .values
        .firstWhere((shape) => shape.name == name);
    String fillOf(String name) =>
        '${named(app, name).rawFills.last['fillColor']}';

    try {
      await app.desk.loadShared();
      _expect(
        'not shared yet',
        isRight: app.desk.shared!.every((library) => library.id != id),
      );
      await shelf.desk.share(isShared: true);
      await app.desk.loadShared();
      final listed = app.desk.shared!.where((l) => l.id == id).firstOrNull;
      say(
        '  List: ${listed?.name}, ${listed?.components} components, ${listed?.colors} colors, ${listed?.typographies} typographies',
      );
      _expect(
        'shared',
        isRight:
            listed?.components == 1 &&
            listed?.colors == 1 &&
            listed?.typographies == 1,
      );

      await app.desk.link(id);
      _expect(
        'linked',
        isRight:
            app.desk.links.any((link) => link.id == id && !link.isIndirect) &&
            app.editor.libraries.linked.any((library) => library.id == id) &&
            app.desk.updates.isEmpty,
      );
      final library = app.editor.libraryOf(id);
      app.editor
        ..select([named(app, 'Fill').id])
        ..applyPaletteColor(item: library.colors.single, fileId: id)
        ..select(const [])
        ..insertComponent(library.components.single, visible: _visible);
      final copy = app.editor.selectedShapes.single.id;
      await _saveAndCompare(app.window, app.remote, 'Color and component');
      app.confirm();

      // After an import, Penpot offers nothing new for five seconds.
      await Future<void>.delayed(const Duration(seconds: 6));

      // Someone works on the library.
      await shelf.remote.save(shelf.editor.document!);
      Future<void> recolor(String box, String color) async {
        shelf.editor
          ..select([named(shelf, 'Box').id])
          ..updateSelected(
            'Color',
            (shape) => shape.patched({
              'fills': [
                {'fillColor': box, 'fillOpacity': 1},
              ],
            }),
          )
          ..assets.updateColor(
            shelf.editor.assets.of(AssetKind.colors).single,
            {'color': color, 'opacity': 1},
          );
        await shelf.remote.save(shelf.editor.document!);
        shelf.editor.markSaved();
      }

      app.loads = 0;
      await recolor('#ABCDEF', '#0000FF');
      final watch = Stopwatch()..start();
      await _until(() => app.desk.updates.isNotEmpty);
      final update = app.desk.updates.firstOrNull;
      say(
        '  Updates after ${watch.elapsedMilliseconds} ms, loaded completely ${app.loads} times: ${update?.name}, ${update?.components.length} components, ${update?.colors.length} colors',
      );
      _expect(
        'updates are offered',
        isRight: update?.components.length == 1 && update?.colors.length == 1,
      );
      _expect('not taken over yet', isRight: fillOf('Fill') == '#FF0000');

      app.desk.update();
      _expect('taken over', isRight: fillOf('Fill') == '#0000FF');
      _expect(
        'in the copy too',
        isRight: app.editor.page!
            .subtreeOf(copy)
            .any(
              (shape) => shape.rawFills.any((f) => f['fillColor'] == '#ABCDEF'),
            ),
      );
      await _until(() => !app.editor.isDirty);
      await Future<void>.delayed(const Duration(seconds: 1));
      await _saveAndCompare(app.window, app.remote, 'Afterwards');
      final link = (await live.librariesOf(appFile.id)).single;
      _expect(
        'counts as taken over',
        isRight: link.synced!.isAfter(link.modified!),
      );
      final again = await open(appFile);
      await again.desk.check();
      _expect('no more updates', isRight: again.desk.updates.isEmpty);

      // The other way round, the copy changes its main component in the
      // library. The board of the component has the name of the rectangle in
      // it.
      List<String> colorsIn(_Window window, String name) => [
        for (final shape in window.editor.page!.objects.values)
          if (shape.name == name)
            for (final fill in shape.rawFills) '${fill['fillColor']}',
      ];
      shelf.loads = app.loads = 0;
      final part = app.editor.page!
          .subtreeOf(copy)
          .firstWhere(
            (shape) => shape.json['shapeRef'] != null && shape.id != copy,
          );
      app.editor
        ..select([part.id])
        ..updateSelected(
          'Color',
          (shape) => shape.patched({
            'fills': [
              {'fillColor': '#AA00AA', 'fillOpacity': 1},
            ],
          }, touch: 'fill-group'),
        )
        ..select([copy]);
      _expect('template known', isRight: app.editor.libraryOfMain == id);
      app.editor.updateMainComponent();
      watch.reset();
      await _until(() => colorsIn(shelf, 'Box').contains('#AA00AA'));
      say(
        '  In the library after ${watch.elapsedMilliseconds} ms, loaded completely ${shelf.loads} times',
      );
      _expect(
        'main component changed',
        isRight: colorsIn(shelf, 'Box').contains('#AA00AA'),
      );
      await _until(() => !app.editor.isDirty);
      await Future<void>.delayed(const Duration(seconds: 3));
      _expect('not reloaded here', isRight: app.loads == 0);
      _expect('nothing to offer', isRight: app.desk.updates.isEmpty);
      await _saveAndCompare(app.window, app.remote, 'Afterwards');
      final stand = (await live.librariesOf(appFile.id)).single;
      _expect(
        'counts as taken over',
        isRight: stand.synced!.isAfter(stand.modified!),
      );
      final labels = [
        for (final version in asJsonList(
          await _call('get-file-snapshots', {'fileId': id}),
        ))
          '${version['label']}',
      ];
      _expect(
        'version of the library',
        isRight: labels.contains(RemoteDocument.versionLabel),
      );
      app.editor.undo();
      await _until(() => !colorsIn(shelf, 'Box').contains('#AA00AA'));
      _expect('back too', isRight: !colorsIn(shelf, 'Box').contains('#AA00AA'));
      await _until(() => !app.editor.isDirty);

      await recolor('#00FF00', '#FFFF00');
      await _until(() => app.desk.updates.isNotEmpty);
      _expect('updates again', isRight: app.desk.updates.isNotEmpty);
      await app.desk.ignore();
      say('  ignored until ${await live.ignoredUntil(appFile.id)}');
      final third = await open(appFile);
      await third.desk.check();
      _expect(
        'ignored',
        isRight: third.desk.links.isNotEmpty && third.desk.updates.isEmpty,
      );

      var refusal = '';
      try {
        await app.desk.share(isShared: true);
        await shelf.desk.link(appFile.id);
      } on PenpotServerException catch (error) {
        refusal = error.message;
      }
      _expect('not in a circle', isRight: refusal.contains('in a circle'));
      _expect(
        'who uses it',
        isRight: (await shelf.desk.users()).contains(appFile.name),
      );

      await app.desk.unlink(id);
      await _until(() => !app.editor.isDirty);
      await _saveAndCompare(app.window, app.remote, 'Unlinked');
      _expect(
        'unlinked',
        isRight:
            app.editor.libraries.linked.isEmpty &&
            fillOf('Fill') == '#0000FF' &&
            !named(app, 'Fill').rawFills.last.containsKey('fillColorRefFile') &&
            app.editor.page![copy] != null,
      );
      await shelf.desk.share(isShared: false);
      await app.desk.loadShared();
      _expect(
        'no longer shared',
        isRight: app.desk.shared!.every((library) => library.id != id),
      );
    } finally {
      for (final window in windows) {
        window.dispose();
      }
    }
    for (final file in [appFile, shelfFile]) {
      await _call('delete-file', {'id': file.id});
    }
  }

  Future<void> _versions() async {
    say('CASE Versions');
    final file = await _upload('Check versions');
    final windows = [
      await _Window.open(live, file, say),
      await _Window.open(live, file, say),
    ];
    final [here, there] = windows;
    final notices = <String>[];
    final desk = VersionDesk(
      here.sync,
      onNotice: notices.add,
      onSave: () async {
        await here.remote.save(here.editor.document!);
        here.confirm();
        return true;
      },
    )..attach(here.remote);
    try {
      final start = here.editor.document!;
      final watch = Stopwatch()..start();
      await desk.create();
      final first = desk.versions!.firstWhere((v) => v.isPinned);
      _expect('created', isRight: desk.editing == first.id);
      await desk.rename(first, 'Beginning');
      await desk.lock(first, isLocked: true);
      final named = desk.versions!.firstWhere((v) => v.id == first.id);
      _expect(
        'named and locked',
        isRight:
            named.title == 'Beginning' &&
            named.isLocked &&
            named.lockedBy == named.authorId &&
            named.created.difference(DateTime.now()).inMinutes.abs() < 5,
      );
      await desk.lock(first, isLocked: false);
      _expect(
        'unlocked',
        isRight: !desk.versions!.firstWhere((v) => v.id == first.id).isLocked,
      );

      here.window
        ..rename('Star', 'Comet')
        ..draw(EditorTool.rect, const Rect.fromLTWH(3000, 0, 100, 80));
      here.editor
        ..select([here.window.id('Mask')])
        ..deleteSelection()
        ..assets.addColor({'color': '#FF0000', 'opacity': 1}, name: 'Red');
      await _saveAndCompare(here.window, here.remote, 'Changed');
      here.confirm();
      await _until(() => there.window.has('Comet'));

      watch.reset();
      final old = await desk.open(first);
      final found = _Comparison(start, old, const {}).run();
      say(
        '  Preview after ${watch.elapsedMilliseconds} ms: ${found.isEmpty ? 'equal' : '${found.length} DEVIATIONS'}',
      );
      found.take(12).forEach((line) => say('     $line'));
      if (found.isNotEmpty) _failed++;
      _expect('still new here', isRight: here.window.has('Comet'));

      here.loads = there.loads = 0;
      watch.reset();
      _expect('restored', isRight: await desk.restore(first));
      say('  after ${watch.elapsedMilliseconds} ms');
      _expect(
        'as at the beginning',
        isRight:
            here.window.has('Star') &&
            here.window.has('Mask') &&
            !here.window.has('Comet') &&
            !here.editor.canUndo &&
            !here.editor.isDirty,
      );
      await _until(() => there.window.has('Star'));
      _expect('in the other window too', isRight: there.window.has('Star'));
      await Future<void>.delayed(const Duration(seconds: 3));
      say('  loaded: ${here.loads} and ${there.loads} times');
      _expect('only loaded once', isRight: here.loads == 1);
      await desk.refresh();
      say('  List: ${desk.versions!.map((v) => v.title).join(', ')}');
      final backup = desk.versions!.where((v) => !v.isPinned).firstOrNull;
      _expect('state before kept', isRight: backup != null);
      if (backup != null) {
        final before = await desk.open(backup);
        _expect(
          'it contains what is new',
          isRight: before.pages.first.objects.values.any(
            (shape) => shape.name == 'Comet',
          ),
        );
        await desk.pin(backup);
        _expect(
          'pinned',
          isRight: desk.versions!.firstWhere((v) => v.id == backup.id).isPinned,
        );
        await desk.delete(backup);
        _expect(
          'deleted',
          isRight: desk.versions!.every((v) => v.id != backup.id),
        );
      }
      here.window.rename('Star', 'Star afterwards');
      await _saveAndCompare(here.window, here.remote, 'Afterwards');
      here.confirm();
      _expect('without a message', isRight: notices.isEmpty);
      notices.forEach(say);
    } finally {
      desk.dispose();
      for (final window in windows) {
        window.dispose();
      }
    }
    await _call('delete-file', {'id': file.id});
  }

  Future<void> _links() async {
    say('CASE Share links');
    final file = await _upload('Check links');
    final document = await PenpotPackage.read(await client.download(file.id));
    final pages = [for (final page in document.pages) page.id];
    _expect('none yet', isRight: (await client.shareLinks(file.id)).isEmpty);
    final link = await client.createShareLink(
      file.id,
      pages: {pages.last},
      comment: ShareScope.team,
      inspect: ShareScope.all,
    );
    final known = await client.shareLinks(file.id);
    _expect(
      'created',
      isRight:
          known.length == 1 &&
          known.single.id == link.id &&
          known.single.isFor({pages.last}, ShareScope.team, ShareScope.all),
    );
    say('  ${client.shared(link, fileId: file.id, pageId: pages.last)}');

    // Without logging in, like someone who only has the link.
    Future<List<String>?> open(String? shareId) async {
      final answer = await _send(
        HttpAsk(
          'POST',
          server.resolve('api/main/methods/get-view-only-bundle'),
          headers: const {
            'accept': 'application/json',
            'content-type': 'application/json',
          },
          body: utf8.encode(
            jsonEncode({'fileId': file.id, 'shareId': ?shareId}),
          ),
        ),
      );
      if (answer.status != 200) return null;
      final json = asJson(jsonDecode(answer.text));
      return asStringList(asJson(asJson(json?['file'])?['data'])?['pages']);
    }

    _expect('closed without a link', isRight: await open(null) == null);
    final seen = await open(link.id);
    _expect(
      'with a link only the one page',
      isRight: seen != null && seen.length == 1 && seen.single == pages.last,
    );
    await client.deleteShareLink(link.id);
    _expect(
      'deleted',
      isRight:
          (await client.shareLinks(file.id)).isEmpty &&
          await open(link.id) == null,
    );
    await _call('delete-file', {'id': file.id});
  }

  /// Everything the dashboard can do, the way a click triggers it.
  Future<void> _dashboard() async {
    say('CASE Dashboard');
    final desk = DashboardDesk(
      _connection,
      onNotice: (text) => say('     $text'),
      draw: _drawThumbnail,
    );
    Future<void> visit(DashSection section, {String? projectId}) async {
      desk.go(section, projectId: projectId);
      await desk.refresh();
    }

    DashFile? named(List<DashFile>? files, String name) =>
        files?.where((file) => file.name == name).firstOrNull;

    await visit(DashSection.projects);
    final own = desk.team!;
    _expect('own team', isRight: own.isDefault && own.canEdit);
    final drafts = desk.visibleProjects.firstWhere((p) => p.isDefault);

    // Projects.
    await desk.createProject();
    await desk.createProject();
    final names = {for (final project in desk.visibleProjects) project.name};
    _expect(
      'two projects',
      isRight: names.containsAll({'New Project 1', 'New Project 2'}),
    );
    DashProject project(String name) =>
        desk.visibleProjects.firstWhere((project) => project.name == name);
    await desk.renameProject(project('New Project 1'), 'Fair');
    await desk.pin(project('Fair'));
    _expect('pinned', isRight: desk.pinned.single.name == 'Fair');

    // Files.
    final blank = await desk.createFile(project('Fair'));
    final empty = await PenpotPackage.read(await client.download(blank!.id));
    _expect(
      'new file opens',
      isRight: empty.name == 'New File 1' && empty.pages.length == 1,
    );
    // With a component, otherwise its card as a library would be empty.
    final editor = EditorController()..open(await PenpotPackage.read(demo));
    editor
      ..select([
        editor.page!.root.children.firstWhere(
          (id) => editor.page![id]!.type == ShapeType.frame,
        ),
      ])
      ..createComponentFromSelection();
    final filled = await PenpotPackage.write(editor.document!);
    editor.dispose();
    final package = ImportPackage('Check dashboard', filled)..check();
    await desk.import(drafts, package);
    _expect(
      'imported',
      isRight: package.isFine && package.files.single.name == 'Demo',
    );
    await visit(DashSection.project, projectId: drafts.id);
    // The name comes from the package.
    final demoName = (await PenpotPackage.read(demo)).name;
    final source =
        named(desk.filesIn(drafts.id), 'Check dashboard') ??
        named(desk.filesIn(drafts.id), demoName)!;
    say('  uploaded as “${source.name}”');
    await desk.renameFile(source, 'Check tile');
    await desk.duplicateFiles([named(desk.filesIn(drafts.id), 'Check tile')!]);
    final copy = named(desk.filesIn(drafts.id), 'Check tile (copy)');
    _expect('renamed and duplicated', isRight: copy != null);
    final watch = Stopwatch()..start();
    final picture = await desk.thumbnailOf(source);
    _expect('Thumbnail', isRight: (picture?.length ?? 0) > 1000);
    say('  drawn in ${watch.elapsedMilliseconds} ms');
    if (folder != null && picture != null) {
      File('$folder/preview.png').writeAsBytesSync(picture);
    }
    desk
      ..select(source)
      ..select(copy!, toggle: true);
    await desk.moveFiles(desk.selected, project('Fair'));
    await visit(DashSection.project, projectId: project('Fair').id);
    _expect(
      'moved',
      isRight:
          desk.project!.count == 3 &&
          desk.filesIn(desk.project!.id)!.length == 3,
    );

    // Library and search.
    await desk.share([copy], isShared: true);
    await visit(DashSection.libraries);
    _expect(
      'Library',
      isRight: named(desk.libraries, copy.name)?.summary != null,
    );
    if (named(desk.libraries, copy.name) case final library?) {
      final samples = library.summary!.componentSamples;
      final pictures = [
        for (final (:id, name: _) in samples)
          await desk.componentPicture(library, id),
      ];
      _expect(
        'its components have pictures',
        isRight:
            pictures.isNotEmpty &&
            pictures.every((picture) => (picture?.length ?? 0) > 100),
      );
      if (pictures.firstOrNull case final first? when folder != null) {
        File('$folder/component.png').writeAsBytesSync(first);
      }
    }
    desk.search('tile');
    await desk.refresh();
    _expect('found', isRight: desk.found?.length == 2);
    final found = desk.found!.first;
    _expect(
      'match can be opened',
      isRight: (await client.filesOf(
        found.projectId,
        teamId: found.teamId,
      )).any((file) => file.id == found.id),
    );

    // A second team.
    await _call('create-team', {'name': 'Check team'});
    await desk.reload();
    await visit(DashSection.projects);
    final other = desk.teams.firstWhere((team) => !team.isDefault);
    _expect('two teams', isRight: desk.teams.first.isDefault);
    await desk.moveProject(project('New Project 2'), other);
    await desk.refresh();
    _expect(
      'project in the other team',
      isRight:
          desk.team?.id == other.id &&
          desk.visibleProjects.any((p) => p.name == 'New Project 2'),
    );
    desk.chooseTeam(own);
    await desk.refresh();
    await visit(DashSection.project, projectId: project('Fair').id);
    bool isTarget(DashProject project) =>
        project.teamId == other.id && project.isDefault;
    await _until(() => desk.everywhere.any(isTarget));
    final target = desk.everywhere.firstWhere(isTarget);
    await desk.moveFiles([
      named(desk.filesIn(desk.project!.id), 'New File 1')!,
    ], target);
    _expect(
      'file in the other team',
      isRight:
          desk.team?.id == other.id &&
          named(desk.filesIn(target.id), 'New File 1') != null,
    );

    // Trash.
    desk.chooseTeam(own);
    await desk.refresh();
    await desk.duplicateProject(project('Fair'));
    _expect(
      'project duplicated',
      isRight:
          desk.project?.name == 'Fair (copy)' &&
          desk.filesIn(desk.project!.id)?.length == 2,
    );
    await desk.deleteFiles(desk.filesIn(desk.project!.id)!);
    await visit(DashSection.projects);
    await desk.deleteProject(project('Fair'));
    await visit(DashSection.deleted);
    _expect(
      'in the trash',
      isRight:
          (desk.deleted?.length ?? 0) >= 4 &&
          desk.deleted!.every((file) => file.deletedFrom != null),
    );
    final lost = named(desk.deleted, 'Check tile')!;
    await desk.restoreFiles([lost]);
    _expect(
      'back again',
      isRight: (await client.filesOf(
        lost.projectId,
        teamId: own.id,
      )).any((file) => file.id == lost.id),
    );
    final count = desk.deleted!.length;
    await desk.purgeFiles([desk.deleted!.first]);
    _expect('gone for good', isRight: desk.deleted!.length == count - 1);
    _expect('without errors', isRight: desk.problem == null);
    desk.dispose();
  }

  Future<void> _teamFonts() async {
    say('CASE Team fonts');
    final desk = DashboardDesk(
      _connection,
      onNotice: (text) => say('     $text'),
      draw: (_) async => null,
    )..go(DashSection.fonts);
    await desk.refresh();
    _expect('none yet', isRight: desk.fonts?.isEmpty ?? false);
    Future<(String, Uint8List)> asset(String name) async {
      final data = await rootBundle.load('assets/fonts/$name.ttf');
      return ('$name.ttf', Uint8List.sublistView(data));
    }

    desk.addFonts([
      await asset('sourcesanspro-bold'),
      await asset('sourcesanspro-italic'),
      await asset('WorkSans-400'),
    ]);
    _expect('three read', isRight: desk.uploads.length == 3);
    final watch = Stopwatch()..start();
    await desk.uploadFonts(desk.uploads);
    say('  uploaded in ${watch.elapsedMilliseconds} ms');
    TeamFont? named(String family) =>
        desk.fonts?.where((font) => font.family == family).firstOrNull;
    final sans = named('Source Sans Pro');
    _expect(
      'two fonts, three styles',
      isRight:
          desk.uploads.isEmpty &&
          desk.fonts?.length == 2 &&
          sans?.cuts.length == 2 &&
          sans!.cuts.first.style == (weight: 400, italic: true) &&
          sans.cuts.last.style == (weight: 700, italic: false),
    );
    if (sans == null) return;
    final bytes = await client.asset(sans.cuts.last.fileId!);
    final back = FontFile.parse(bytes);
    _expect(
      'comes back as a readable file',
      isRight: back.family == 'Source Sans Pro' && back.weight == 700,
    );
    final all = await client.teamFontFile(sans);
    final single = await client.teamFontFile(named('Work Sans')!);
    say('  downloads: ${all.name}, ${single.name}');
    _expect(
      'download',
      isRight:
          all.name.endsWith('.zip') &&
          all.bytes[0] == 0x50 &&
          FontFile.parse(single.bytes).family == 'Work Sans',
    );
    await desk.renameFont(sans, 'House font check');
    _expect('renamed', isRight: named('House font check')?.cuts.length == 2);
    // A second file of the same family joins the same font.
    desk.addFonts([await asset('WorkSans-500')]);
    await desk.uploadFonts(desk.uploads);
    _expect('style added', isRight: named('Work Sans')?.cuts.length == 2);
    await desk.deleteFontCut(
      named('House font check')!,
      named('House font check')!.cuts.first,
    );
    _expect(
      'style deleted',
      isRight: named('House font check')?.cuts.length == 1,
    );
    await desk.deleteFont(named('House font check')!);
    _expect(
      'font deleted',
      isRight: desk.fonts?.length == 1 && desk.problem == null,
    );
    desk.dispose();
  }

  /// Invitations only go to addresses of `example.com`, which belong to nobody.
  Future<void> _teams() async {
    say('CASE Team');
    final desk = DashboardDesk(
      _connection,
      onNotice: (text) => say('     $text'),
      draw: (_) async => null,
    );
    await desk.refresh();
    final before = desk.teams.length;
    await desk.createTeam('Check members');
    _expect(
      'created',
      isRight:
          desk.teams.length == before + 1 &&
          desk.team?.name == 'Check members' &&
          desk.team!.isOwner,
    );
    desk.go(DashSection.members);
    await desk.refresh();
    _expect(
      'only me',
      isRight:
          desk.members?.single.id == desk.me &&
          desk.members!.single.role == TeamRole.owner,
    );
    desk.go(DashSection.invitations);
    await desk.refresh();
    _expect('no invitation', isRight: desk.invitations?.isEmpty ?? false);
    await desk.invite({
      'punktir-one@example.com',
      'punktir-two@example.com',
    }, TeamRole.viewer);
    _expect(
      'two invitations',
      isRight:
          desk.invitations?.length == 2 &&
          desk.invitations!.every(
            (open) => open.role == TeamRole.viewer && !open.isExpired,
          ),
    );
    if (desk.invitations?.isNotEmpty ?? false) {
      final open = desk.invitations!.first;
      await desk.setInvitationRole(open, TeamRole.admin);
      _expect(
        'role changed',
        isRight: desk.invitations!.any(
          (it) => it.email == open.email && it.role == TeamRole.admin,
        ),
      );
      final link = await desk.linkTo(open);
      _expect(
        'Link',
        isRight: (link ?? '').contains('#/auth/verify-token?token=ey'),
      );
      await desk.inviteAgain([open]);
      _expect('sent again', isRight: desk.invitations!.length == 2);
      await desk.withdraw(desk.invitations!);
      _expect('withdrawn', isRight: desk.invitations!.isEmpty);
    }
    await desk.renameTeam(desk.team!, 'Check renamed');
    _expect('renamed', isRight: desk.team?.name == 'Check renamed');
    await desk.setTeamPhoto(desk.team!, await _picture(), 'image/png');
    final photo = desk.team?.photoId;
    _expect(
      'Image',
      isRight: photo != null && (await desk.photoOf(photo))!.isNotEmpty,
    );
    desk.go(DashSection.webhooks);
    await desk.refresh();
    _expect('no webhook', isRight: desk.webhooks?.isEmpty ?? false);
    // Nobody listens there. The server tries that before it says yes.
    final reason = await desk.saveWebhook(
      null,
      address: 'https://punktir.invalid/hook',
      type: Webhook.types.first,
      isActive: true,
    );
    say('  webhook: $reason');
    _expect('reason for a webhook', isRight: reason != null);
    desk.go(DashSection.settings);
    await desk.refresh();
    _expect('Number', isRight: desk.stats == (projects: 0, files: 0));
    await desk.deleteTeam(desk.team!);
    _expect(
      'deleted',
      isRight: desk.teams.length == before && desk.team!.isDefault,
    );
    desk.dispose();
  }

  Future<Uint8List> _picture() async {
    final recorder = ui.PictureRecorder();
    Canvas(recorder).drawColor(const Color(0xFF31EFB8), BlendMode.src);
    final picture = await recorder.endRecording().toImage(64, 64);
    final png = await picture.toByteData(format: ui.ImageByteFormat.png);
    return Uint8List.sublistView(png!);
  }

  /// Two accounts at the same time, each in a tab of its own.
  /// Goes on without the server: once in a closed file, once in an open one.
  /// Somebody else works in it at the same time.
  Future<void> _offline() async {
    say('CASE Without the server');
    var isDown = false;
    final accounts = PenpotAccounts(
      send: (ask) => isDown ? throw ServerUnreachable() : _send(ask),
      store: _KnownStore(),
      open: (uri, headers) =>
          isDown ? throw ServerUnreachable() : openLiveChannel(uri, headers),
    );
    final account = await accounts.add(
      await PenpotClient.login(
        server: server,
        email: _login.email,
        password: _login.password,
        send: accounts.send,
        open: accounts.open,
      ),
      keep: true,
    );
    final folder = await Directory.systemTemp.createTemp('punktir-offline-');
    final kept = OfflineFiles(folder: () async => folder);
    final file = await _upload('Check offline');
    final other = _Desk();
    Future<void> elsewhere(void Function(_Desk desk) step) async {
      final document = await PenpotPackage.read(await client.download(file.id));
      other.editor.open(document);
      step(other);
      await RemoteDocument(
        client: client,
        file: file,
        document: document,
      ).save(other.editor.document!);
    }

    try {
      final window = await _Window.open(account.client, file, say);
      await window.remote.save(window.editor.document!);
      window.remote.agree();
      final copy = kept.copyOf(window.remote, account: account, origin: null)!;
      await copy.write();

      isDown = true;
      window.window
        ..editor.select([window.window.id('Star')])
        ..editor.moveSelectionBy(const Offset(40, 0))
        ..rename('Title', 'Title offline')
        ..draw(EditorTool.rect, const Rect.fromLTWH(3000, 0, 100, 80))
        ..rename('Rectangle', 'New offline');
      final mine = window.editor.document!;
      await copy.write(mine: mine, isClosed: true);
      window.dispose();
      await elsewhere(
        (desk) => desk
          ..rename('Mask', 'Mask online')
          ..draw(EditorTool.rect, const Rect.fromLTWH(3200, 0, 100, 80))
          ..rename('Rectangle', 'New online'),
      );
      final sent = <String>[];
      Future<void> send() =>
          kept.send(accounts, onSent: (file, _) => sent.add(file.name));
      await send();
      _expect(
        'waits as long as it is down',
        isRight: sent.isEmpty && kept.all.single.hasChanges,
      );
      isDown = false;
      await send();
      _expect(
        'sent afterwards',
        isRight: sent.length == 1 && !kept.all.single.hasChanges,
      );
      final there = _Desk();
      there.editor.open(
        await PenpotPackage.read(await client.download(file.id)),
      );
      _expect(
        'both are there',
        isRight: {
          'Title offline',
          'New offline',
          'Mask online',
          'New online',
        }.every(there.has),
      );
      there.editor.dispose();

      // Now from the copy, and it stays open.
      final content = (await kept.read(kept.all.single))!;
      final desk = _Desk();
      final lines = <bool>[];
      late final LiveSync sync;
      sync = LiveSync(
        desk.editor,
        onNotice: (text) => say('     $text'),
        onSaved: (_, _) {},
        onLoaded: () {},
        onLibrary: () {},
        onQuestion: (_) async => true,
        isBusy: () => false,
        onLine: () => lines.add(sync.isOffline),
      );
      desk.editor.open(content.stand.base);
      isDown = true;
      final remote = RemoteDocument.kept(
        client: account.client,
        file: file,
        stand: content.stand,
      );
      sync
        ..attach(remote)
        ..resume(isOffline: true);
      desk
        ..rename('Title offline', 'Title again')
        ..editor.select([desk.id('Star')])
        ..editor.moveSelectionBy(const Offset(0, 25));
      await elsewhere((desk) => desk.rename('Mask online', 'Mask again'));
      await Future<void>.delayed(const Duration(seconds: 3));
      _expect('nothing sent', isRight: desk.editor.isDirty);
      isDown = false;
      final watch = Stopwatch()..start();
      await _until(() => !desk.editor.isDirty && desk.has('Mask again'));
      say('  back after ${watch.elapsedMilliseconds} ms, $lines');
      await _saveAndCompare(desk, remote, 'Merged');
      _expect(
        'caught up',
        isRight:
            desk.has('Title again') &&
            desk.has('Mask again') &&
            lines.length == 2,
      );
      sync.dispose();
      desk.editor.dispose();
    } finally {
      other.editor.dispose();
      kept.dispose();
      accounts.dispose();
      await folder.delete(recursive: true);
      await _call('delete-file', {'id': file.id});
    }
  }

  Future<void> _accounts() async {
    say('CASE Several accounts');
    final second = asJson(
      await _call('create-demo-profile', {'skipOnboarding': true}),
    )!;
    final accounts = _connection.accounts;
    final tab = PenpotConnection(accounts);
    await tab.login(
      _address,
      '${second['email']}',
      '${second['password']}',
      remember: false,
    );
    final own = await live.projects();
    final others = await tab.client!.projects();
    _expect(
      'each with its own projects',
      isRight:
          accounts.all.length == 2 &&
          others.isNotEmpty &&
          !own.any((project) => project.id == others.first.id),
    );
    await tab.switchTo(_connection.current!);
    _expect('switched', isRight: identical(tab.client, live));
    await tab.switchTo(accounts.all.last);
    await tab.client!.deleteAccount();
    await tab.disconnect();
    _expect(
      'the first one is left',
      isRight:
          accounts.all.single == _connection.current &&
          await live.account() == _connection.account,
    );
    tab.dispose();
  }

  Future<void> _account() async {
    say('CASE Account');
    final desk = DashboardDesk(
      _connection,
      onNotice: (text) => say('     $text'),
      draw: (_) async => null,
    )..go(DashSection.profile);
    await desk.refresh();
    _expect('address', isRight: desk.profile?.email == _login.email);
    await desk.renameAccount('Check account');
    _expect(
      'Name',
      isRight:
          desk.profile?.name == 'Check account' &&
          desk.account == 'Check account',
    );
    await desk.setAccountPhoto(await _picture(), 'image/png');
    final photo = desk.profile?.photoId;
    _expect(
      'Image',
      isRight: photo != null && (await desk.photoOf(photo))!.isNotEmpty,
    );
    await desk.deleteAccountPhoto();
    _expect('picture deleted', isRight: desk.profile!.photoId == null);
    const wish = (
      comments: NotifyAbout.partial,
      mailedComments: NotifyAbout.none,
      mailsInvitations: false,
    );
    await desk.setNotifications(wish);
    _expect('Notifications', isRight: desk.profile!.notifications == wish);

    // A new access token has to be valid, a deleted one no longer.
    desk.go(DashSection.accessKeys);
    await desk.refresh();
    final before = desk.accessKeys!.length;
    final token = await desk.createAccessKey('Check', days: 30);
    final key = desk.accessKeys!.where((key) => key.name == 'Check').single;
    _expect(
      'token in the list',
      isRight:
          desk.accessKeys!.length == before + 1 &&
          !key.isExpired &&
          key.expires!.difference(DateTime.now()).inDays >= 29,
    );
    final guest = PenpotClient(server: server, token: token!, send: _send);
    _expect(
      'token is valid',
      isRight: await guest.account() == 'Check account',
    );
    await desk.deleteAccessKey(key);
    var isGone = false;
    try {
      await guest.account();
    } on PenpotServerException {
      isGone = true;
    }
    _expect('token deleted', isRight: isGone);

    // First with a wrong old password, then too weak, then right.
    const next = 'Check-2027!x';
    _expect(
      'wrong old password',
      isRight: !await desk.changePassword(old: 'wrong-123', password: next),
    );
    _expect(
      'weak password',
      isRight: !await desk.changePassword(
        old: _login.password,
        password: 'abc',
      ),
    );
    _expect(
      'password changed',
      isRight: await desk.changePassword(old: _login.password, password: next),
    );
    final other = await PenpotClient.login(
      server: server,
      email: _login.email,
      password: next,
      send: _send,
    );
    _expect(
      'new password is valid',
      isRight: await other.account() == 'Check account',
    );
    // The own session stays.
    _expect('still signed in', isRight: await live.account() == desk.account);
    // This check has created the account, so nothing stays behind.
    if (!_remember) {
      final last = live;
      await desk.deleteAccount();
      var isGone = false;
      try {
        await last.account();
      } on PenpotServerException {
        isGone = true;
      }
      _expect('account deleted', isRight: isGone && !desk.isConnected);
    }
    desk.dispose();
  }

  Future<Uint8List?> _drawThumbnail(ThumbnailSource source) async {
    final renderer = DartUiRenderer()..attach(source.document);
    try {
      return await renderer.renderPng(
        source.document.pages.single,
        source.area,
        scale: 504 / source.area.width,
      );
    } finally {
      renderer.dispose();
    }
  }

  Future<void> _comments() async {
    say('CASE Comments');
    final file = await _upload('Check comments');
    final desk = _Desk();
    final start = await PenpotPackage.read(await client.download(file.id));
    desk.editor.open(start);
    final remote = RemoteDocument(client: client, file: file, document: start);
    final comments = CommentDesk(
      desk.editor,
      onError: (error) {
        _failed++;
        say('  ERROR $error');
      },
    )..attach(remote);
    for (var i = 0; i < 100 && comments.me == null; i++) {
      await Future<void>.delayed(const Duration(milliseconds: 50));
    }
    final me = comments.me!;
    say(
      '  Account ${me.name}, can be mentioned: ${comments.members.map((m) => m.name).join(', ')}',
    );
    final board = desk.editor.page![desk.id('Strokes')]!;
    final at = board.selrect.topLeft + const Offset(30, 40);
    comments.startDraft(at);
    await comments.submitDraft('Hello @[${me.name}](${me.id}), does this fit?');
    final thread = comments.open!;
    _expect(
      'created on the board',
      isRight:
          thread.boardId == board.id &&
          thread.mentions.contains(me.id) &&
          (thread.position - at).distance < 0.01,
    );
    // Nobody else has written anything, so there is nothing new.
    final teamId = remote.file.teamId;
    _expect(
      'notifications',
      isRight: (await remote.client.unreadThreads(teamId)).isEmpty,
    );
    await remote.client.markAllRead([thread.id]);
    await comments.reply(thread, 'Yes');
    final reply = comments.commentsOf(thread).last;
    await comments.edit(reply, 'Yes, it fits');
    _expect(
      'reply',
      isRight:
          comments.open!.count == 2 &&
          comments.commentsOf(thread).last.content == 'Yes, it fits',
    );
    await comments.resolve(comments.open!, isResolved: true);
    _expect('resolved', isRight: comments.open!.isResolved);

    /// Position that Penpot remembers in the page.
    Future<Json?> pinned() async {
      final data = asJson(
        asJson(await _call('get-file', {'id': file.id}))?['data'],
      );
      final page = asJson(data?['pagesIndex'])?[desk.editor.page!.id];
      return asJson(
        asJson(asJson(page)?['commentThreadPositions'])?[thread.id],
      );
    }

    say('  In the page: ${await pinned()}');
    desk.editor
      ..select([board.id])
      ..moveSelectionBy(const Offset(100, 50));
    final before = remote.base;
    await _saveAndCompare(desk, remote, 'Board moved');
    await comments.follow(before, desk.editor.document!);
    await comments.refresh();
    _expect(
      'moved along',
      isRight:
          (comments.open!.position - at - const Offset(100, 50)).distance <
          0.01,
    );
    say('  In the page: ${await pinned()}');
    _expect('state known', isRight: !await remote.hasNews());
    await comments.move(comments.open!, const Offset(9000, 9000));
    _expect('dragged freely', isRight: comments.open!.boardId == kRootId);
    await comments.remove(comments.open!, reply);
    _expect('reply deleted', isRight: comments.open!.count == 1);
    await comments.removeThread(comments.open!);
    _expect('deleted', isRight: comments.visible.isEmpty);
    // Stays for trying it out in the interface.
    comments.startDraft(at + const Offset(100, 50));
    await comments.submitDraft(
      'Something is still missing here, @[${me.name}](${me.id})',
    );
    await comments.reply(comments.open!, 'See https://penpot.app');
    comments.startDraft(const Offset(5000, 5000));
    await comments.submitDraft('Beside the boards');
    comments.dispose();
    desk.editor.dispose();
  }

  static final Map<String, List<void Function(_Desk desk)>> _cases = {
    'Move, draw, delete': [
      (d) => d
        ..rename('Star', 'Little star')
        ..editor.moveSelectionBy(const Offset(12, 8)),
      (d) {
        d
          ..draw(EditorTool.board, const Rect.fromLTWH(3000, 0, 400, 300))
          ..draw(EditorTool.rect, const Rect.fromLTWH(3020, 20, 100, 80))
          ..draw(EditorTool.ellipse, const Rect.fromLTWH(3140, 20, 100, 80));
        d.editor
          ..select([d.id('Mask')])
          ..duplicateSelection()
          ..select([d.id('Group 50 %')])
          ..deleteSelection();
      },
    ],
    'Drag a large board': [
      (d) {
        d
          ..draw(EditorTool.board, const Rect.fromLTWH(3000, 1000, 900, 700))
          ..draw(EditorTool.rect, const Rect.fromLTWH(3010, 1010, 30, 20));
        final small = d.editor.selectedShapes.single;
        final board = d.editor.page![small.parentId]!;
        final more = [
          for (var i = 1; i < 350; i++)
            Shape({
              ...small.translated(i % 20 * 40.0, i ~/ 20 * 30.0).json,
              'id': newId(),
              'name': 'Small $i',
            }),
        ];
        d.editor
          ..apply('Fill', {
            board.id: board.patched({
              'shapes': [...board.children, for (final shape in more) shape.id],
            }),
            for (final shape in more) shape.id: shape,
          })
          ..rename(d.editor.page![board.id]!, 'Large');
      },
      (d) {
        final base = d.editor.page!;
        d.editor
          ..select([d.id('Large')])
          ..beginInteraction()
          ..dragSelectionBy(
            const Offset(40, 10),
            pointer: const Offset(3040, 1010),
          )
          ..dragSelectionBy(
            const Offset(75, -32),
            pointer: const Offset(3075, 1010),
          );
        if (d.editor.page!.glideSince(base) == null) {
          throw StateError('Every step was worked out.');
        }
        d.editor.commitInteraction('Move');
      },
      (d) => d.editor
        ..select([d.id('Small 7')])
        ..moveSelectionBy(const Offset(5, 5)),
    ],
    'Plugins': [
      (d) {
        final board = d.id('Strokes');
        addOneOfEach(d.editor, board);
        keepPluginData(d.editor, board, 'one');
      },
      (d) => keepPluginData(d.editor, d.id('Strokes'), 'two'),
      (d) => keepPluginData(d.editor, d.id('Strokes'), null),
    ],
    'Move elsewhere and group': [
      (d) {
        d.editor
          ..select([d.id('A')])
          ..relocateSelection(d.id('Strokes'), 0)
          ..select([d.id('Group 50 %')])
          ..deleteSelection();
      },
      (d) => d.editor
        ..select([d.id('Mask')])
        ..ungroupSelection()
        ..select([d.id('Star'), d.id('Corner radii')])
        ..groupSelection(),
      (d) => d.editor
        ..select([d.id('Blurred')])
        ..updateSelected(
          'Remove blur',
          (shape) => shape.patched(const {}, remove: const {'blur'}),
        ),
    ],
    'Pages': [
      (d) {
        d.editor
          ..setPageBackground('#112233')
          ..guides.create(const Offset(40, 40), vertical: true)
          ..guides.drop(keep: true)
          ..prototype.addFlow(d.id('Text'))
          ..duplicatePage(0);
        d.editor
          ..renamePage(1, 'Second version')
          ..movePage(1, 0);
      },
      (d) => d.editor
        ..deletePage(1)
        ..addPage(),
    ],
    'Library': [
      (d) {
        d.editor.assets
          ..addColor({'color': '#FF0000', 'opacity': 1}, name: 'Red')
          ..addTypography(name: 'Body text');
        d.editor
          ..select([d.id('Strokes')])
          ..createComponentFromSelection()
          ..insertComponent(
            d.editor.library.components.single,
            visible: _visible,
          );
      },
      (d) {
        final assets = d.editor.assets;
        assets.rename(
          AssetKind.colors,
          assets.of(AssetKind.colors).single,
          'Brand / Red',
        );
        d.editor
          ..renameComponent(d.editor.library.components.single, 'Cards / Edge')
          ..annotations.write(d.main, 'Only for cards');
      },
      (d) {
        final assets = d.editor.assets;
        assets.delete(AssetKind.colors, assets.of(AssetKind.colors));
        d.editor
          ..select([d.main.id])
          ..deleteSelection();
      },
      (d) => d.editor.undo(),
    ],
    'Layouts and shapes': [
      (d) => d.editor
        ..select([d.id('Strokes')])
        ..toggleLayout(),
      (d) => d.editor
        ..select([d.id('Text')])
        ..toggleLayout(LayoutKind.grid),
      (d) => d.editor
        ..select([d.id('A'), d.id('B')])
        ..combineSelection(BoolKind.union)
        ..setText(d.id('Title'), 'New Title')
        ..prototype.add(d.id('Star'), destination: d.id('Strokes')),
      (d) => d.editor
        ..select([d.id('Union')])
        ..flattenSelection(),
    ],
    'Text as a path': [
      (d) => d.editor
        ..select([d.id('Stroke text')])
        ..outlineStrokes(),
      (d) => d.editor
        ..select([d.id('Gradient')])
        ..flattenSelection(),
      (d) => d.editor
        ..select([d.id('Title 2'), d.id('Stroke inner')])
        ..combineSelection(BoolKind.union),
      (d) => d.editor.setText(d.id('Title 2'), 'Text in a shape'),
    ],
    'Copies and variants': [
      (d) {
        d.editor
          ..select([d.id('Strokes')])
          ..createComponentFromSelection()
          ..insertComponent(
            d.editor.library.components.single,
            visible: _visible,
          );
        d.copy = d.editor.selection.single;
      },
      (d) {
        final part = d.editor.page![d.editor.page![d.copy]!.children.first]!;
        d.editor
          ..setAllHidden([part], true)
          ..select([d.main.id])
          ..updateSelected(
            'Opacity',
            (shape) => shape.patched({'opacity': 0.5}),
          );
      },
      (d) => d.editor
        ..select([d.main.id])
        ..variants.create(),
      (d) => d.editor
        ..select([d.copy])
        ..detachSelection(),
    ],
    'Design tokens': [
      (d) => d
        ..saveToken('brand.red', TokenType.color, '#ff0000')
        ..saveToken('brand.blue', TokenType.color, '#0000ff')
        ..saveToken('text.family', TokenType.fontFamily, 'Work Sans, Arial')
        ..saveToken('text.style', TokenType.typography, {
          'fontFamilies': ['Work Sans'],
          'fontSizes': '16',
          'fontWeights': '700',
          'lineHeights': '1.5',
        })
        ..saveToken('shadow', TokenType.shadow, [
          {
            'offsetX': '0',
            'offsetY': '2',
            'blur': '4',
            'spread': '0',
            'color': '#00000080',
            'inset': false,
          },
        ])
        ..saveToken('radius', TokenType.borderRadius, '8'),
      (d) {
        final tokens = d.editor.tokens;
        d
          ..saveToken('brand.red', TokenType.color, '#ee1111')
          ..renameToken('brand.blue', 'brand.sea')
          ..editor.select([d.id('Star')]);
        tokens
          ..apply(tokens.library['Base']!.tokens['brand.sea']!)
          ..remove(tokens.library['Base']!.tokens['radius']!);
      },
      (d) => d.editor.tokens.edit(
        'sets',
        (l) => l
            .withSet('mode/light', {
              'ground': {r'$type': 'color', r'$value': '#ffffff'},
            })
            .withSet('mode/dark', {
              'ground': {r'$type': 'color', r'$value': '#101010'},
            })
            .withSet('mode/deep/night')
            .withSet('otherwise'),
      ),
      (d) => d.editor.tokens.edit(
        'Themes',
        (l) => l
            .withTheme(
              id: newId(),
              group: 'Mode',
              name: 'Light',
              sets: {'Base', 'mode/light'},
            )
            .withTheme(
              id: newId(),
              group: 'Mode',
              name: 'Dark',
              sets: {'Base', 'mode/dark'},
            ),
      ),
      (d) => d.editor.tokens.edit(
        'Theme on',
        (l) => l.withThemeActive(l.themes.last, active: true),
      ),
      (d) => d.editor.tokens.edit(
        'Restructuring',
        (l) => _withSetBefore(
          l.withRenamedSet('mode/dark', 'night'),
          'otherwise',
          'Base',
        ).withoutSet('mode/deep/night'),
      ),
      (d) => d.editor.tokens.edit(
        'Order',
        (l) => _withSetBefore(_withSetBefore(l, 'Base'), 'night', 'mode'),
      ),
      (d) => d.editor.tokens.edit(
        'Theme gone',
        (l) => l
            .withoutTheme(l.themes.first)
            .withSetActive('otherwise', active: true),
      ),
    ],
    'Images, SVG and name': [
      (d) => d.editor.insertImages([_Desk.photo], const Offset(4000, 0)),
      (d) => d.editor
        ..duplicateSelection()
        ..insertSvg(_Desk.drawing, const Offset(4000, 600)),
      (d) => d.editor.renameDocument('Check with a new name'),
    ],
  };
}

/// Moves the set [name] at the top in front of [before] there, or to the end.
TokenLibrary _withSetBefore(
  TokenLibrary library,
  String name, [
  String? before,
]) {
  final nodes = {for (final node in library.setTree) node.path: node};
  return library.withMovedSets(nodes[name]!, '', nodes[before]);
}

/// An editor and shortcuts for the cases.
class _Desk {
  final EditorController editor = EditorController();
  String copy = '';

  static late final ImageAsset photo;
  static late final SvgFile drawing;

  /// Gets image and drawing for the cases, the image from the demo.
  static Future<void> prepare(Uint8List demo) async {
    final entries = PenpotPackage.decode(demo).entries;
    photo = (await readImage(
      'Photo',
      entries.entries.firstWhere((e) => e.key.endsWith('.png')).value,
    ))!;
    drawing = await SvgFile.read(
      '<svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 120 '
      '80"><defs><linearGradient id="g"><stop offset="0" '
      'stop-color="#f06"/><stop offset="1" '
      'stop-color="#06f"/></linearGradient></defs><rect width="120" '
      'height="80" rx="8" fill="url(#g)"/><g transform="rotate(20 60 '
      '40)"><path d="M20 60L60 10L100 60Z" fill="none" stroke="#fff" '
      'stroke-width="4"/></g><text x="10" y="70" '
      'font-size="12">Drawing</text></svg>',
      name: 'Drawing',
      decode: readImage,
    );
  }

  String id(String name) =>
      editor.page!.objects.values.firstWhere((s) => s.name == name).id;

  bool has(String name) =>
      editor.page!.objects.values.any((shape) => shape.name == name);

  void saveToken(String name, TokenType type, Object value) {
    final old = editor.tokens.library['Base']?.tokens[name];
    final error = editor.tokens.save(
      'Base',
      name: name,
      type: type,
      value: value,
      old: old,
    );
    if (error != null) throw StateError('$name: $error');
  }

  void renameToken(String from, String to) {
    final old = editor.tokens.library['Base']!.tokens[from]!;
    final error = editor.tokens.save(
      'Base',
      name: to,
      type: old.type!,
      value: old.value!,
      old: old,
    );
    if (error != null) throw StateError('$from: $error');
  }

  Shape get main =>
      editor.page!.objects.values.firstWhere((s) => s.isMainComponent);

  void rename(String from, String to) => editor
    ..select([id(from)])
    ..rename(editor.selectedShapes.single, to);

  void draw(EditorTool tool, Rect rect) => editor
    ..tool = tool
    ..beginDrawing(rect.topLeft)
    ..drawTo(rect.bottomRight)
    ..finishDrawing(dragged: true)
    ..stopTextEditing();
}

/// Compares the state in the editor with what the server outputs afterwards.
class _Comparison {
  _Comparison(this.mine, this.theirs, this.ids);

  final PenpotDocument mine;
  final PenpotDocument theirs;

  /// Images have different names on the server.
  final Map<String, String> ids;
  final List<String> _found = [];

  List<String> run() {
    if (mine.name != theirs.name) {
      _found.add('Name: ${mine.name} / ${theirs.name}');
    }
    final names = [for (final page in mine.pages) page.name];
    final others = [for (final page in theirs.pages) page.name];
    if (names.join('|') != others.join('|')) {
      _found.add('Pages: $names / $others');
    }
    for (final page in mine.pages) {
      final other = theirs.pages.where((p) => p.id == page.id).firstOrNull;
      if (other == null) continue;
      _map('Page ${page.name}', page.meta, other.meta, const {
        'index',
        'options',
        // Penpot records there where comments are.
        'commentThreadPositions',
      });
      for (final shape in page.objects.values) {
        final twin = other[shape.id];
        if (twin == null) {
          _found.add('missing: ${shape.name}');
        } else if (shape.isRoot) {
          _map(
            'Root',
            {'shapes': shape.children},
            {'shapes': twin.children},
            const {},
          );
        } else {
          _map('${shape.type.name} ${shape.name}', shape.json, twin.json, {
            'pageId',
            if (shape.isPathLike) 'content',
          });
          if (shape.isPathLike) _path(shape, twin);
        }
      }
      for (final shape in other.objects.values) {
        if (page[shape.id] == null) _found.add('too much: ${shape.name}');
      }
    }
    for (final kind in const ['colors', 'typographies', 'components']) {
      final a = _entries(mine, kind);
      final b = _entries(theirs, kind);
      for (final id in {...a.keys, ...b.keys}) {
        final x = a[id];
        final y = b[id];
        // Deleted for good, or only marked as deleted.
        if ((x == null || x['deleted'] == true) &&
            (y == null || y['deleted'] == true)) {
          continue;
        }
        _map('$kind ${x?['name'] ?? y?['name']}', x ?? {}, y ?? {}, const {
          'modifiedAt',
          'objects',
        });
      }
    }
    Json data(PenpotDocument document) =>
        document.jsonOf('files/${document.mainFileId}/plugin-data.json') ??
        const {};
    _map('Plugins on the file', data(mine), data(theirs), const {});
    _tokens();
    return _found;
  }

  /// Design tokens of the file and what is active of them.
  void _tokens() {
    final id = mine.mainFileId;
    final (a, b) = (TokenStore(mine, id), TokenStore(theirs, id));
    if (a.sourceId != b.sourceId) {
      _found.add('Source of the tokens: ${a.sourceId} / ${b.sourceId}');
    }
    final (p, q) = (a.library, b.library);
    final names = _treeOrder([for (final set in p.sets) set.name]);
    final others = [for (final set in q.sets) set.name];
    if (names.join('|') != others.join('|')) {
      _found.add('Sets: $names / $others');
    }
    for (final set in p.sets) {
      final twin = q[set.name];
      _map(
        'Set ${set.name}',
        {for (final t in set.tokens.values) t.name: _token(t)},
        {
          for (final t in twin?.tokens.values ?? const <DesignToken>[])
            t.name: _token(t),
        },
        const {},
      );
    }
    Json themes(TokenLibrary library) => {
      for (final theme in library.themes)
        theme.id: {'path': theme.path, 'sets': theme.sets.toList()..sort()},
    };
    _map('Theme', themes(p), themes(q), const {});
    Json status(TokenLibrary library) => {
      for (final MapEntry(:key, :value) in library.status.entries)
        key: asStringList(value)..sort(),
    };
    _map('Active', status(p), status(q), const {});
  }

  static Json _token(DesignToken token) => {
    'type': token.typeName,
    'value': token.type == TokenType.fontFamily && token.value is String
        ? '${token.value}'.split(',').map((part) => part.trim()).toList()
        : token.value,
    'description': token.description,
  };

  /// Penpot keeps sets as a tree, a folder is with its first set.
  static List<String> _treeOrder(List<String> names) {
    final result = <String>[];
    void visit(String prefix) {
      final heads = {
        for (final name in names)
          if (name.startsWith(prefix))
            name.substring(prefix.length).contains('/')
                ? '$prefix${name.substring(prefix.length).split('/').first}/'
                : name,
      };
      for (final head in heads) {
        head.endsWith('/') ? visit(head) : result.add(head);
      }
    }

    visit('');
    return result;
  }

  static Map<String, Json> _entries(PenpotDocument document, String kind) => {
    for (final path in document.entries.keys)
      if (path.startsWith('files/${document.mainFileId}/$kind/'))
        path: document.jsonOf(path)!,
  };

  void _path(Shape a, Shape b) {
    final p = a.pathData?.segments ?? const [];
    final q = b.pathData?.segments ?? const [];
    var worst = p.length == q.length ? 0.0 : double.infinity;
    for (var i = 0; i < p.length && worst.isFinite; i++) {
      for (final (x, y) in [
        (p[i].x, q[i].x),
        (p[i].y, q[i].y),
        (p[i].c1x, q[i].c1x),
        (p[i].c1y, q[i].c1y),
        (p[i].c2x, q[i].c2x),
        (p[i].c2y, q[i].c2y),
      ]) {
        if ((x - y).abs() > worst) worst = (x - y).abs();
      }
    }
    if (worst > 0.01) _found.add('Path ${a.name}: $worst off');
  }

  void _map(String label, Json a, Json b, Set<String> ignored) {
    for (final key in {...a.keys, ...b.keys}) {
      if (ignored.contains(key) || _same(a[key], b[key])) continue;
      _found.add('$label.$key: ${_short(a[key])} / ${_short(b[key])}');
    }
  }

  static String _short(Object? value) {
    final text = jsonEncode(value);
    return text.length > 260 ? '${text.substring(0, 260)} …' : text;
  }

  bool _same(Object? a, Object? b) {
    // Penpot leaves out empty values.
    if (a is String) return (ids[a] ?? a) == (b ?? '');
    if (a is num && b is num) return (a - b).abs() < 1e-3;
    if (a is List && b is List) {
      return a.length == b.length &&
          a.indexed.every((entry) => _same(entry.$2, b[entry.$1]));
    }
    if (a is Map || b is Map) {
      if (a is! Map? || b is! Map?) return false;
      return {...?a?.keys, ...?b?.keys}.every((key) => _same(a?[key], b?[key]));
    }
    return a == b;
  }
}
