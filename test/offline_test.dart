import 'dart:async';
import 'dart:io';
import 'dart:ui' as ui;

import 'package:flutter/rendering.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:punktir/editor/editor_controller.dart';
import 'package:punktir/format/penpot_package.dart';
import 'package:punktir/main.dart';
import 'package:punktir/model/document.dart';
import 'package:punktir/model/shape.dart';
import 'package:punktir/online/accounts.dart';
import 'package:punktir/online/live_sync.dart';
import 'package:punktir/online/penpot_client.dart';
import 'package:punktir/online/remote_file.dart';
import 'package:punktir/online/team_fonts.dart';
import 'package:punktir/platform/offline_files.dart';
import 'package:punktir/platform/desktop_window.dart';
import 'package:punktir/platform/settings.dart';
import 'package:punktir/ui/kept_tabs.dart';

import 'fonts.dart';
import 'live_server.dart';

class _Store implements LoginStore {
  List<ServerLogin> logins = const [];

  @override
  Future<List<ServerLogin>> read() async => logins;

  @override
  Future<void> write(List<ServerLogin> logins) async => this.logins = logins;
}

/// Files from the server that go on without it.
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  final bytes = File('assets/demo.penpot').readAsBytesSync();
  late LiveServer server;
  late Directory folder;
  late _Store store;
  late bool isOn;

  setUp(() {
    server = LiveServer(PenpotPackage.decode(bytes));
    folder = Directory.systemTemp.createTempSync('pp-offline-');
    store = _Store();
    isOn = true;
  });
  tearDown(() => folder.deleteSync(recursive: true));

  OfflineFiles files() {
    final files = OfflineFiles(folder: () async => folder, isOn: () => isOn);
    addTearDown(files.dispose);
    return files;
  }

  PenpotAccounts accounts() {
    final accounts = PenpotAccounts(
      send: server.send,
      store: store,
      open: server.open,
    );
    addTearDown(accounts.dispose);
    return accounts;
  }

  Future<PenpotAccount> login(PenpotAccounts accounts) async =>
      accounts.add(await server.client(), keep: true);

  Future<RemoteDocument> download(PenpotClient client) async {
    final file = (await client.files(
      const RemoteProject(
        id: LiveServer.project,
        name: 'Drafts',
        team: 'Personal Projects',
        teamId: LiveServer.team,
      ),
    )).single;
    return RemoteDocument(
      client: client,
      file: file,
      document: await PenpotPackage.read(await client.download(file.id)),
    );
  }

  Shape named(PenpotDocument document, String name) => document
      .pages
      .first
      .objects
      .values
      .firstWhere((shape) => shape.name == name);

  /// [document] with [name] moved by [by].
  PenpotDocument moved(PenpotDocument document, String name, Offset by) {
    final editor = EditorController()..open(document);
    editor
      ..select([named(document, name).id])
      ..nudgeSelection(by);
    final result = editor.document!;
    editor.dispose();
    return result;
  }

  double left(PenpotDocument document, String name) =>
      named(document, name).selrect.left;

  /// Somebody else moves [name].
  void someoneMoves(String name, double by) {
    final shape = named(server.document, name);
    final rect = shape.selrect.translate(by, 0);
    server.change([
      {
        'type': 'mod-obj',
        'pageId': server.document.pages.first.id,
        'id': shape.id,
        'operations': [
          {'type': 'set', 'attr': 'name', 'val': '$name!'},
          {'type': 'set', 'attr': 'x', 'val': rect.left},
          {
            'type': 'set',
            'attr': 'selrect',
            'val': {
              'x': rect.left,
              'y': rect.top,
              'width': rect.width,
              'height': rect.height,
              'x1': rect.left,
              'y1': rect.top,
              'x2': rect.right,
              'y2': rect.bottom,
            },
          },
        ],
      },
    ], from: 'other');
  }

  group('What stays on the device', () {
    late PenpotAccounts logins;
    late PenpotAccount account;
    late RemoteDocument remote;

    setUp(() async {
      logins = accounts();
      account = await login(logins);
      remote = await download(account.client);
    });

    test('is the state of the server and what it does not have', () async {
      final mine = moved(remote.base, 'Star', const Offset(30, 0));
      final copy = files().copyOf(remote, account: account, origin: 'Drafts')!
        ..pageId = 'page'
        ..mayEdit = false
        ..fonts = const [
          TeamFont(
            id: 'f',
            family: 'House font',
            cuts: [
              TeamFontCut(id: 'c', weight: 700, italic: true, fileId: 'x'),
            ],
          ),
        ];
      await copy.write(bytes: bytes);
      await copy.write(mine: mine);

      final found = files();
      await found.load();
      final file = found.of(logins.all).single;
      expect(
        (file.name, file.origin, file.pageId, file.mayEdit, file.hasChanges),
        ('Demo', 'Drafts', 'page', false, true),
      );
      expect(file.fonts.single.asFamily.variants.single.id, 'italic-700');
      expect(file.size, greaterThan(bytes.length));
      final content = (await found.read(file))!;
      expect(left(content.stand.base, 'Star'), left(remote.base, 'Star'));
      expect(
        left(content.mine!, 'Star'),
        closeTo(left(remote.base, 'Star') + 30, 0.01),
      );

      // Everything has arrived, and only what is needed is left.
      await copy.settle();
      await found.follow();
      expect(found.all.single.hasChanges, isFalse);
      expect(
        folder
            .listSync(recursive: true)
            .where((file) => file.path.endsWith('.penpot')),
        hasLength(1),
      );
    });

    test('knows what the server knows', () async {
      await remote.save(moved(remote.base, 'Star', const Offset(5, 0)));
      final copy = files().copyOf(remote, account: account, origin: null)!;
      await copy.write();
      final found = files();
      await found.load();
      final stand = (await found.read(found.all.single))!.stand;
      final again = RemoteDocument.kept(
        client: account.client,
        file: found.all.single.file.remote,
        stand: stand,
      );
      expect(await again.hasNews(), isFalse);
      expect(again.isAgreed, isTrue);
      expect(again.differs(stand.base), isFalse);
      someoneMoves('Mask', 10);
      expect(await again.hasNews(), isTrue);
    });

    test('is nothing if someone does not want that', () async {
      final other = PenpotAccount(client: account.client, id: 'x#y');
      final all = files();
      expect(all.copyOf(remote, account: other, origin: null), isNull);
      expect(all.copyOf(remote, account: null, origin: null), isNull);
      final copy = all.copyOf(remote, account: account, origin: null)!;
      isOn = false;
      expect(copy.isBehind, isFalse);
      await expectLater(copy.write(), throwsA(isA<OfflineOff>()));
      expect(all.copyOf(remote, account: account, origin: null), isNull);
      expect(folder.listSync(), isEmpty);
    });

    test('goes with the login, except for changes', () async {
      final all = files();
      final copy = all.copyOf(remote, account: account, origin: null)!;
      await copy.write();
      await all.forget(account);
      expect(all.all, isEmpty);

      // The next time, everything is written again.
      await copy.write(mine: moved(remote.base, 'Star', const Offset(1, 0)));
      await all.forget(account);
      expect(all.all.single.hasChanges, isTrue);
      expect(all.of(const []), isEmpty);
      await all.clear();
      expect(all.all, hasLength(1));

      await all.discard(account.id, remote.file.id);
      expect(all.all.single.hasChanges, isFalse);
      await copy.drop();
      expect(all.all, isEmpty);
      await copy.write();
      expect(all.all, isEmpty);
    });

    test('are the latest files', () async {
      final all = files();
      for (var i = 0; i < OfflineFiles.limit + 3; i++) {
        final file = RemoteDocument(
          client: account.client,
          file: RemoteFile(
            id: '${'$i'.padLeft(8, '0')}-0000-4000-8000-000000000000',
            name: 'File $i',
            projectId: LiveServer.project,
            teamId: LiveServer.team,
            modified: null,
            revision: (revn: 0, vern: 0),
          ),
          document: remote.base,
        );
        await all
            .copyOf(file, account: account, origin: null)!
            .write(bytes: bytes, mine: i == 1 ? remote.base : null);
      }
      // The one with changes stays in any case.
      expect(all.all, hasLength(OfflineFiles.limit + 1));
      expect(all.all.last.hasChanges, isTrue);
      expect(all.find(account.id, all.all.first.file.id), all.all.first);
      // Names from the server do not lead anywhere else.
      final odd = RemoteDocument(
        client: account.client,
        file: const RemoteFile(
          id: '../../x',
          name: 'x',
          projectId: '',
          teamId: '',
          modified: null,
          revision: (revn: 0, vern: 0),
        ),
        document: remote.base,
      );
      expect(all.copyOf(odd, account: account, origin: null), isNull);
    });
  });

  group('Changes of a closed file', () {
    late PenpotAccounts logins;
    late PenpotAccount account;
    late RemoteDocument remote;
    late OfflineFiles all;
    late List<(String, Set<String>)> sent;

    setUp(() async {
      logins = accounts();
      account = await login(logins);
      remote = await download(account.client);
      all = files();
      sent = [];
    });

    Future<void> leave(PenpotDocument mine, {bool isClosed = true}) => all
        .copyOf(remote, account: account, origin: null)!
        .write(mine: mine, isClosed: isClosed);

    Future<void> send() => all.send(
      logins,
      onSent: (file, overruled) => sent.add((file.name, overruled)),
    );

    test('go to the server with what others have done', () async {
      final star = left(remote.base, 'Star');
      remote.agree();
      await leave(moved(remote.base, 'Star', const Offset(30, 0)));
      server.isDown = true;
      await send();
      expect(sent, isEmpty);
      expect(all.all.single.hasChanges, isTrue);

      server.isDown = false;
      someoneMoves('Mask', 12);
      await send();
      expect(sent.single.$1, 'Demo');
      expect(sent.single.$2, isEmpty);
      expect(left(server.document, 'Star'), closeTo(star + 30, 0.01));
      expect(named(server.document, 'Mask!').name, 'Mask!');
      // There is a version to go back to.
      expect(server.versions, hasLength(1));
      expect(all.all.single.hasChanges, isFalse);

      // The copy is what the server has now.
      final content = (await all.read(all.all.single))!;
      expect(left(content.stand.base, 'Star'), closeTo(star + 30, 0.01));
      final again = RemoteDocument.kept(
        client: account.client,
        file: remote.file,
        stand: content.stand,
      );
      expect(await again.hasNews(), isFalse);
      await send();
      expect(sent, hasLength(1));
    });

    test('win if someone else has changed the same', () async {
      final star = left(remote.base, 'Star');
      remote.agree();
      await leave(moved(remote.base, 'Star', const Offset(30, 0)));
      someoneMoves('Star', -50);
      await send();
      expect(sent.single.$2, {'Star'});
      expect(left(server.document, 'Star!'), closeTo(star + 30, 0.01));
    });

    test('wait if someone has to decide or still works on it', () async {
      final mine = moved(remote.base, 'Star', const Offset(30, 0));
      // Nobody has agreed to changing the file on the server.
      await leave(mine);
      await send();
      expect(server.commands, isNot(contains('update-file')));

      remote.agree();
      await leave(mine, isClosed: false);
      await send();
      expect(server.commands, isNot(contains('update-file')));

      await leave(mine);
      server.refusals = 1;
      await send();
      expect(all.all.single.problem, contains('does not accept'));
      expect(all.all.single.hasChanges, isTrue);
      // Not again right away, and not without a login.
      server.commands.clear();
      await send();
      expect(server.commands, isEmpty);
      expect(sent, isEmpty);
    });
  });

  group('An open file', () {
    late EditorController editor;
    late RemoteDocument remote;
    late LiveSync sync;
    late List<bool> lines;

    Future<void> settle([int milliseconds = 60]) =>
        Future<void>.delayed(Duration(milliseconds: milliseconds));

    Future<void> attach(RemoteDocument document) async {
      remote = document;
      sync.attach(remote);
      await settle();
    }

    setUp(() async {
      lines = [];
      editor = EditorController();
      sync = LiveSync(
        editor,
        onNotice: (_) {},
        onSaved: (_, _) {},
        onLoaded: () {},
        onLibrary: () {},
        onQuestion: (_) async => true,
        isBusy: () => false,
        onLine: () => lines.add(sync.isOffline),
      );
      addTearDown(() {
        sync.dispose();
        editor.dispose();
      });
    });

    test('from the device catches up before it is saved', () async {
      final client = await server.client();
      final before = await download(client);
      final star = left(before.base, 'Star');
      final mine = moved(before.base, 'Star', const Offset(30, 0));
      final stand = before.stand;
      someoneMoves('Mask', 12);
      server.isDown = true;

      editor.openEdited(mine);
      await attach(
        RemoteDocument.kept(
          client: client,
          file: before.file,
          stand: RemoteStand(
            base: stand.base,
            name: stand.name,
            revision: stand.revision,
            isAgreed: true,
          ),
        ),
      );
      sync.resume(isOffline: true);
      expect(sync.isOffline, isTrue);
      expect(lines, [true]);
      await settle(900);
      expect(editor.isDirty, isTrue);

      server
        ..isDown = false
        ..commands.clear();
      // The live connection tries again after a second.
      await settle(2500);
      expect(sync.isOffline, isFalse);
      expect(lines, [true, false]);
      expect(editor.isDirty, isFalse);
      expect(left(server.document, 'Star'), closeTo(star + 30, 0.01));
      expect(named(editor.document!, 'Mask!').name, 'Mask!');
      expect(
        server.commands.indexOf('create-file-snapshot'),
        lessThan(server.commands.indexOf('update-file')),
      );
    });

    test('goes on with a new login', () async {
      final client = await server.client();
      final document = await download(client);
      editor.open(document.base);
      await attach(document);
      final room = sync.room;
      final next = await server.client();
      sync.renew(next);
      await settle();
      expect(remote.client, next);
      expect(sync.room, isNot(room));
      expect(sync.room!.isConnected, isTrue);
      expect(server.channels, hasLength(1));
    });
  });

  group('In the app', () {
    const size = Size(1440, 900);
    const frame = Key('Image');

    /// Puts a picture with the others from `shots_test.dart`.
    Future<void> shoot(WidgetTester tester, String name) async {
      final box = tester.renderObject<RenderRepaintBoundary>(find.byKey(frame));
      await tester.runAsync(() async {
        final image = await box.toImage();
        final bytes = await image.toByteData(format: ui.ImageByteFormat.png);
        image.dispose();
        File('build/shots/$name.png')
          ..createSync(recursive: true)
          ..writeAsBytesSync(bytes!.buffer.asUint8List());
      });
    }

    Future<EditorController> start(
      WidgetTester tester,
      OfflineFiles offline, {
      KeptTabs? kept,
    }) async {
      tester.view
        ..physicalSize = size
        ..devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      await tester.runAsync(loadFonts);
      final controller = EditorController();
      addTearDown(controller.dispose);
      await tester.pumpWidget(
        RepaintBoundary(
          key: frame,
          child: EditorApp(
            key: UniqueKey(),
            controller: controller,
            accounts: accounts(),
            settings: AppSettings(),
            offline: offline,
            kept: kept,
          ),
        ),
      );
      return controller;
    }

    /// Files and packages need real time, the timers that of the test. Every
    /// step of a file needs both.
    Future<void> work(WidgetTester tester, bool Function() isDone) async {
      for (var i = 0; i < 300 && !isDone(); i++) {
        await tester.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 20)),
        );
        await tester.pump(const Duration(milliseconds: 20));
      }
      expect(isDone(), isTrue);
      await tester.pump();
    }

    bool sees(String text) => find.textContaining(text).evaluate().isNotEmpty;

    Future<void> leave(WidgetTester tester) async {
      await tester.pumpWidget(const SizedBox());
      await tester.pump(const Duration(seconds: 1));
    }

    testWidgets('someone goes on without the server', (tester) async {
      await tester.runAsync(() async {
        await server.pack();
        final logins = accounts();
        final account = await login(logins);
        final remote = await download(account.client);
        remote.agree();
        await files()
            .copyOf(remote, account: account, origin: 'Drafts')!
            .write(bytes: bytes);
      });
      server.isDown = true;

      var controller = await start(tester, files());
      await work(tester, () => sees('Available offline'));
      await tester.tap(find.text('Demo'));
      await work(tester, () => controller.document != null);
      await work(tester, () => sees('You are offline'));
      expect(find.text('Offline'), findsOneWidget);
      await shoot(tester, 'offline-file');

      final star = left(controller.document!, 'Star');
      controller
        ..select([named(controller.document!, 'Star').id])
        ..nudgeSelection(const Offset(30, 0));
      await tester.pump(const Duration(seconds: 1));
      expect(controller.isDirty, isTrue);
      // Back to the dashboard, without a question.
      await tester.tap(find.bySemanticsLabel('Go to dashboard'));
      await work(tester, () => controller.document == null);
      await work(tester, () => sees('Waiting for the server'));
      await shoot(tester, 'offline-dashboard');
      await leave(tester);

      // The next day.
      controller = await start(tester, files());
      await work(tester, () => sees('Waiting for the server'));
      await tester.tap(find.text('Demo'));
      await work(tester, () => controller.isDirty);
      expect(left(controller.document!, 'Star'), closeTo(star + 30, 0.01));

      server.isDown = false;
      for (var i = 0; i < 15; i++) {
        await tester.pump(const Duration(seconds: 1));
      }
      await work(tester, () => !controller.isDirty);
      expect(left(server.document, 'Star'), closeTo(star + 30, 0.01));
      expect(find.text('Offline'), findsNothing);
      await leave(tester);
    });

    /// The file with the state of the server is on the device already.
    Future<void> keep(WidgetTester tester) => tester.runAsync(() async {
      final logins = accounts();
      final remote = await download((await login(logins)).client);
      remote.agree();
      await files()
          .copyOf(remote, account: logins.all.single, origin: 'Drafts')!
          .write(bytes: bytes);
    });

    testWidgets(
      'nothing is lost in a crash or when quitting',
      (tester) async {
        final messenger = tester.binding.defaultBinaryMessenger
          ..setMockMethodCallHandler(DesktopWindow.channel, (_) async => null);
        addTearDown(
          () => messenger.setMockMethodCallHandler(DesktopWindow.channel, null),
        );
        KeptTabs window(String name) => KeptTabs.locked(
          window: name,
          folder: () async => folder,
          isOwnProcess: (_) => false,
        );
        await keep(tester);
        server.isDown = true;
        var offline = files();
        var controller = await start(tester, offline, kept: window('1-a'));
        await work(tester, () => sees('Available offline'));
        await tester.tap(find.text('Demo'));
        await work(tester, () => controller.document != null);
        await work(tester, () => sees('You are offline'));
        final star = left(controller.document!, 'Star');
        controller
          ..select([named(controller.document!, 'Star').id])
          ..nudgeSelection(const Offset(30, 0));
        for (var i = 0; i < 4; i++) {
          await tester.pump(const Duration(seconds: 2));
        }
        await work(tester, () => offline.all.single.hasChanges);
        // Its tab was still open.
        expect(offline.all.single.isClosed, isFalse);
        // Which file it was is noted beside the other tabs.
        final tabs = Directory('${folder.path}/kept-tabs');
        await work(
          tester,
          () => tabs
              .listSync(recursive: true)
              .any((it) => it.path.endsWith('1-a.tab-0/0/tab.json')),
        );
        await leave(tester);

        offline = files();
        await start(tester, offline, kept: window('2-b'));
        await work(tester, () => sees('Your unsaved changes are back.'));
        await work(tester, () => sees('Offline'));
        await leave(tester);

        // This time, someone quits properly.
        offline = files();
        controller = await start(tester, offline, kept: window('3-c'));
        await work(tester, () => sees('Your unsaved changes are back.'));
        ui.AppExitResponse? answer;
        unawaited(
          tester.binding.handleRequestAppExit().then((it) => answer = it),
        );
        await work(tester, () => answer != null);
        expect(answer, ui.AppExitResponse.exit);
        expect(offline.all.single.isClosed, isTrue);
        await leave(tester);

        // The next day, it goes to the server by itself.
        server.isDown = false;
        await start(tester, files(), kept: window('4-d'));
        await work(tester, () => sees('has your changes to “Demo” now'));
        expect(left(server.document, 'Star'), closeTo(star + 30, 0.01));
        await leave(tester);
      },
      variant: const TargetPlatformVariant({
        TargetPlatform.linux,
        TargetPlatform.macOS,
      }),
    );

    testWidgets('the settings turn it off', (tester) async {
      await keep(tester);
      server.isDown = true;
      final offline = files();
      await start(tester, offline);
      await work(tester, () => sees('Available offline'));
      await tester.tap(find.text('Settings'));
      await work(tester, () => sees('Keep files from the server'));
      expect(find.textContaining('They take up'), findsOneWidget);
      await shoot(tester, 'offline-settings');
      await tester.tap(find.textContaining('Keep files from the server'));
      await work(tester, () => offline.all.isEmpty);
      await leave(tester);
    });

    testWidgets('changes arrive without opening the file', (tester) async {
      late double star;
      await tester.runAsync(() async {
        final logins = accounts();
        final account = await login(logins);
        final remote = await download(account.client);
        star = left(remote.base, 'Star');
        remote.agree();
        await files()
            .copyOf(remote, account: account, origin: null)!
            .write(
              mine: moved(remote.base, 'Star', const Offset(30, 0)),
              isClosed: true,
            );
      });
      final offline = files();
      await start(tester, offline);
      await work(tester, () => sees('has your changes to “Demo” now'));
      expect(left(server.document, 'Star'), closeTo(star + 30, 0.01));
      expect(offline.all.single.hasChanges, isFalse);
      await leave(tester);
    });
  });
}
