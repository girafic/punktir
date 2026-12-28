import 'dart:async';
import 'dart:io';
import 'dart:ui' as ui;

import 'package:flutter/foundation.dart';
import 'package:flutter/gestures.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:punktir/editor/editor_controller.dart';
import 'package:punktir/format/document_edit.dart';
import 'package:punktir/format/penpot_package.dart';
import 'package:punktir/main.dart';
import 'package:punktir/online/accounts.dart';
import 'package:punktir/online/imports.dart';
import 'package:punktir/online/penpot_client.dart';
import 'package:punktir/platform/desktop_window.dart';
import 'package:punktir/platform/recent_files.dart';
import 'package:punktir/platform/settings.dart';
import 'package:punktir/ui/dashboard.dart';
import 'package:punktir/ui/dashboard_files.dart';
import 'package:punktir/ui/import_dialog.dart';
import 'package:punktir/ui/loader.dart';
import 'package:punktir/ui/tab_host.dart';
import 'package:punktir/ui/tabs.dart';
import 'package:punktir/ui/viewport.dart';

import 'dash_server.dart';
import 'fonts.dart';

class _Store implements LoginStore {
  const _Store({this.hasTwo = false});

  /// Accounts on two servers.
  final bool hasTwo;

  @override
  Future<List<ServerLogin>> read() async => [
    for (final host in ['penpot.example', if (hasTwo) 'docker.example'])
      (
        server: 'https://$host/',
        token: 'secret',
        isSession: false,
        id: '',
        name: '',
        email: '',
      ),
  ];

  @override
  Future<void> write(List<ServerLogin> logins) async {}
}

Finder _caps(String text) => find.text(text.toUpperCase());

/// With mouse, double click and dragging. On tablets a tap already opens it.
final _onDesktop = TargetPlatformVariant.only(TargetPlatform.linux);

void main() {
  const frame = Key('Image');
  late DashServer server;
  late EditorController controller;
  late AppSettings settings;
  late Directory folder;
  late Uint8List demo;

  /// The server only packs a file once this is done.
  Future<void>? packing;

  /// Has the second account, if there is one.
  DashServer? other;

  setUp(() {
    packing = null;
    other = null;
    server = DashServer();
    demo = File('assets/demo.penpot').readAsBytesSync();
    folder = Directory.systemTemp.createTempSync('pp-dashboard');
  });
  tearDown(() => folder.deleteSync(recursive: true));

  Future<HttpAnswer> send(HttpAsk ask) async {
    final command = ask.uri.pathSegments.last;
    if (command == 'export-binfile') {
      await packing;
      return HttpAnswer(
        200,
        Uint8List.fromList(
          'event: end\ndata: "https://x.example/assets/by-id/'
                  'aaaaaaaa-0000-4000-8000-000000000009"\n\n'
              .codeUnits,
        ),
      );
    }
    return (ask.uri.host == 'docker.example' ? other! : server).send(ask);
  }

  Future<void> start(WidgetTester tester) async {
    tester.view
      ..physicalSize = const Size(1600, 1000)
      ..devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    await tester.runAsync(loadFonts);
    server.assets['aaaaaaaa-0000-4000-8000-000000000009'] = demo;
    final messenger = tester.binding.defaultBinaryMessenger;
    messenger.setMockMethodCallHandler(
      DesktopWindow.channel,
      (call) async => call.method == 'ready' ? const <Object?>[] : null,
    );
    addTearDown(
      () => messenger.setMockMethodCallHandler(DesktopWindow.channel, null),
    );
    controller = EditorController();
    addTearDown(controller.dispose);
    settings = AppSettings();
    final accounts = PenpotAccounts(
      send: send,
      store: _Store(hasTwo: other != null),
    );
    addTearDown(accounts.dispose);
    final recent = RecentFiles(
      file: () async => File('${folder.path}/list.json'),
    );
    addTearDown(recent.dispose);
    await tester.pumpWidget(
      RepaintBoundary(
        key: frame,
        child: EditorApp(
          controller: controller,
          accounts: accounts,
          recent: recent,
          settings: settings,
        ),
      ),
    );
    await tester.pumpAndSettle();
  }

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

  /// Images are only read in real time.
  Future<void> loadImages(WidgetTester tester) async {
    await tester.runAsync(
      () => Future<void>.delayed(const Duration(milliseconds: 300)),
    );
    await tester.pumpAndSettle();
  }

  /// Picture of a page as a thumbnail.
  Future<void> addPictures(WidgetTester tester) => tester.runAsync(() async {
    for (final (index, color) in const [
      Color(0xFF7B2FF7),
      Color(0xFF00D1B8),
      Color(0xFFFF8A3D),
    ].indexed) {
      final recorder = ui.PictureRecorder();
      Canvas(recorder)
        ..drawColor(const Color(0xFFE8E9EA), BlendMode.src)
        ..drawRect(
          const Rect.fromLTWH(120, 60, 264, 216),
          Paint()..color = color,
        );
      final image = await recorder.endRecording().toImage(504, 336);
      final data = await image.toByteData(format: ui.ImageByteFormat.png);
      server.assets['image-$index'] = data!.buffer.asUint8List();
    }
  });

  Future<void> rightClick(WidgetTester tester, Finder target) async {
    await tester.tap(
      target,
      buttons: kSecondaryButton,
      kind: PointerDeviceKind.mouse,
    );
    await tester.pumpAndSettle();
  }

  Finder tile(String name) => find.byWidgetPredicate(
    (widget) => widget is DashTile && widget.file.name == name,
  );

  testWidgets('projects, files and menus', (tester) async {
    await addPictures(tester);
    server
      ..addProject('fair', 'Spring Fair', isPinned: true)
      ..addProject('shop', 'Online-Shop')
      ..addFile('Sketches', thumbnail: 'image-2')
      ..addFile('Blocks', thumbnail: 'image-1', isShared: true);
    for (var i = 1; i <= 7; i++) {
      server.addFile(
        i == 7 ? 'Home page' : 'Draft $i',
        project: 'shop',
        thumbnail: 'image-${i % 3}',
      );
    }
    await start(tester);
    await loadImages(tester);
    // Pinned ones are on the left once more.
    expect(find.text('Spring Fair'), findsNWidgets(2));
    expect(find.text('Online-Shop'), findsOneWidget);
    expect(find.text('Drafts'), findsNWidgets(2));
    expect(find.textContaining('7 files, '), findsOneWidget);
    // Not all fit into one row.
    expect(tile('Home page'), findsOneWidget);
    expect(tile('Draft 1'), findsNothing);
    expect(find.text('Show all files'), findsOneWidget);
    await shoot(tester, 'dashboard');

    settings.listsFiles = true;
    await tester.pumpAndSettle();
    await shoot(tester, 'dashboard-list');
    settings.listsFiles = false;

    await tester.tap(find.text('Show all files'));
    await tester.pumpAndSettle();
    expect(tile('Draft 1'), findsOneWidget);
    expect(_caps('+ New File'), findsOneWidget);

    // A right click selects and opens the menu.
    await rightClick(tester, tile('Home page'));
    expect(find.text('Rename'), findsOneWidget);
    await loadImages(tester);
    await shoot(tester, 'dashboard-menu');
    await tester.tap(find.text('Rename'));
    await tester.pumpAndSettle();
    await tester.enterText(
      find.descendant(
        of: tile('Home page'),
        matching: find.byType(EditableText),
      ),
      'Start new',
    );
    await tester.testTextInput.receiveAction(TextInputAction.done);
    await tester.pumpAndSettle();
    expect(tile('Start new'), findsOneWidget);
    expect(server.namesIn('shop'), contains('Start new'));

    await rightClick(tester, tile('Start new'));
    await tester.tap(find.text('Delete'));
    await tester.pumpAndSettle();
    expect(find.textContaining('want to delete “Start new”'), findsOneWidget);
    await tester.tap(_caps('Delete'));
    await tester.pumpAndSettle();
    expect(tile('Start new'), findsNothing);

    // Afterwards it is in the trash.
    await tester.tap(find.text('Projects'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Deleted'));
    await tester.pumpAndSettle();
    expect(tile('Start new'), findsOneWidget);
    expect(find.text('Gone in 6 days'), findsOneWidget);
    await loadImages(tester);
    await shoot(tester, 'dashboard-deleted');
    await tester.pump(const Duration(seconds: 6));
  }, variant: _onDesktop);

  testWidgets('switch between accounts', (tester) async {
    server.addFile('Poster');
    final second = other = DashServer()..addFile('Sketch');
    second.profile['fullname'] = 'Ben Sample';
    await start(tester);
    expect(tile('Poster'), findsOneWidget);
    Future<void> openMenu() async {
      await tester.tap(find.bySemanticsLabel(RegExp('^Account')));
      await tester.pumpAndSettle();
    }

    // The second one was never asked yet, so only its server is known.
    await openMenu();
    expect(find.text('Anna Sample · penpot.example'), findsOneWidget);
    await shoot(tester, 'dashboard-accounts');
    await tester.tap(find.text('docker.example'));
    await tester.pumpAndSettle();
    expect(find.text('Ben Sample'), findsOneWidget);
    expect(tile('Sketch'), findsOneWidget);
    expect(tile('Poster'), findsNothing);

    // Another tab begins with the same account, and changing it there leaves
    // this one alone.
    await tester.sendKeyDownEvent(LogicalKeyboardKey.controlLeft);
    await tester.sendKeyEvent(LogicalKeyboardKey.keyT);
    await tester.sendKeyUpEvent(LogicalKeyboardKey.controlLeft);
    await tester.pumpAndSettle();
    expect(find.text('Ben Sample'), findsOneWidget);
    await openMenu();
    await tester.tap(find.text('Anna Sample · penpot.example'));
    await tester.pumpAndSettle();
    expect(tile('Poster'), findsOneWidget);
    await tester.tap(
      find
          .descendant(
            of: find.byType(TabStrip),
            matching: find.text('Projects'),
          )
          .first,
    );
    await tester.pumpAndSettle();
    expect(tile('Sketch'), findsOneWidget);

    // Whoever logs out goes on with the one that is left.
    await openMenu();
    await tester.tap(find.text('Logout'));
    await tester.pumpAndSettle();
    expect(find.text('Anna Sample'), findsOneWidget);
    expect(tile('Poster'), findsOneWidget);
    await openMenu();
    expect(find.text('Anna Sample · penpot.example'), findsNothing);
    await tester.tap(find.text('Add account'));
    await tester.pumpAndSettle();
    expect(_caps('Add account'), findsOneWidget);
    expect(_caps('Connect'), findsOneWidget);
    await shoot(tester, 'account-add');
    await tester.tap(_caps('Cancel'));
    await tester.pump(const Duration(seconds: 6));
    await tester.pumpAndSettle();
  }, variant: _onDesktop);

  testWidgets('a double click opens, the header leads back', (tester) async {
    server.addFile(
      'Home page',
      id: PenpotPackage.decode(demo).mainFileId,
    );
    await start(tester);
    await tester.tap(tile('Home page'));
    await tester.pump(const Duration(milliseconds: 50));
    // A click only selects.
    expect(controller.document, isNull);
    await tester.runAsync(() async {
      await tester.tap(tile('Home page'));
      await tester.pump();
      await Future<void>.delayed(const Duration(seconds: 2));
    });
    await tester.pumpAndSettle();
    expect(controller.document, isNotNull);
    expect(find.byType(EditorViewport), findsOneWidget);
    // The project is above the name.
    expect(_caps('Drafts'), findsOneWidget);
    await shoot(tester, 'file-from-dashboard');

    await tester.tap(find.bySemanticsLabel('Go to dashboard'));
    await tester.pumpAndSettle();
    expect(controller.document, isNull);
    expect(tile('Home page'), findsOneWidget);
    await tester.pump(const Duration(seconds: 6));
  }, variant: _onDesktop);

  testWidgets('files and projects in a new tab', (tester) async {
    server
      ..addProject('fair', 'Spring Fair', isPinned: true)
      ..addFile('Home page', id: PenpotPackage.decode(demo).mainFileId)
      ..addFile('Poster', project: 'fair');
    await start(tester);
    Finder chip(String title) =>
        find.descendant(of: find.byType(TabStrip), matching: find.text(title));
    Future<void> withControl(Finder target) async {
      await tester.sendKeyDownEvent(LogicalKeyboardKey.controlLeft);
      await tester.runAsync(() async {
        await tester.tap(target, kind: PointerDeviceKind.mouse);
        await tester.pump();
        await Future<void>.delayed(const Duration(seconds: 2));
      });
      await tester.sendKeyUpEvent(LogicalKeyboardKey.controlLeft);
      await tester.pumpAndSettle();
    }

    // Like in Penpot with Cmd or Ctrl.
    await withControl(tile('Home page'));
    expect(find.byType(EditorViewport), findsOneWidget);
    expect(controller.document, isNull);
    expect(_caps('Drafts'), findsOneWidget);
    expect(chip('Projects'), findsOneWidget);
    await shoot(tester, 'tabs-server');

    // Whoever opens it again gets to the same tab.
    await tester.tap(chip('Projects'));
    await tester.pumpAndSettle();
    await rightClick(tester, tile('Home page'));
    await tester.tap(find.text('Open file in a new tab'));
    await tester.pumpAndSettle();
    expect(find.byType(EditorViewport), findsOneWidget);
    expect(find.byType(DragTarget<EditorTab>), findsNWidgets(2));

    await tester.tap(chip('Projects'));
    await tester.pumpAndSettle();
    await withControl(find.text('Spring Fair').first);
    expect(chip('Spring Fair'), findsOneWidget);
    expect(tile('Poster'), findsOneWidget);
    expect(tile('Home page'), findsNothing);
    await tester.pump(const Duration(seconds: 6));
  }, variant: _onDesktop);

  testWidgets('a shared file in a team, with an invitation', (tester) async {
    final document = PenpotPackage.decode(demo);
    final entry = 'files/${document.mainFileId}.json';
    final shared = await tester.runAsync(
      () => PenpotPackage.write(
        withJsonEntry(document, entry, {
          ...document.jsonOf(entry)!,
          'isShared': true,
        }),
      ),
    );
    server
      ..addMember('me', 'Anna Sample', role: 'owner')
      ..addProject('app', 'App', team: DashServer.studio)
      ..addFile(
        'Blocks',
        id: document.mainFileId,
        project: 'app',
        isShared: true,
      );
    await start(tester);
    server.assets['aaaaaaaa-0000-4000-8000-000000000009'] = shared!;
    await tester.tap(find.bySemanticsLabel(RegExp('Switch team')));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Studio'));
    await tester.pumpAndSettle();
    await tester.tap(tile('Blocks'));
    await tester.pump(const Duration(milliseconds: 50));
    await tester.runAsync(() async {
      await tester.tap(tile('Blocks'));
      await tester.pump();
      await Future<void>.delayed(const Duration(seconds: 2));
    });
    await tester.pumpAndSettle();
    expect(find.byType(EditorViewport), findsOneWidget);
    expect(find.bySemanticsLabel('Shared library'), findsOneWidget);
    await shoot(tester, 'file-of-a-team');

    await tester.tap(find.bySemanticsLabel('Share'));
    await tester.pumpAndSettle();
    await tester.enterText(find.byType(EditableText).last, 'dan@example.com');
    await tester.pumpAndSettle();
    await shoot(tester, 'invite-from-the-file');
    await tester.tap(_caps('Send invitation'));
    await tester.pumpAndSettle();
    expect(server.invitations.single['email'], 'dan@example.com');
    // The hint disappears by itself.
    await tester.pump(const Duration(seconds: 6));
  }, variant: _onDesktop);

  testWidgets('shows that a file is on its way', (tester) async {
    server.addFile(
      'Home page',
      id: PenpotPackage.decode(demo).mainFileId,
    );
    await start(tester);
    Future<void> open() async {
      await tester.tap(tile('Home page'));
      await tester.pump(const Duration(milliseconds: 50));
      await tester.tap(tile('Home page'));
      await tester.pump();
    }

    final packed = Completer<void>();
    packing = packed.future;
    await open();
    expect(find.byType(LoadingScreen), findsOneWidget);
    expect(find.text('Loading “Home page”…'), findsOneWidget);
    expect(find.text('Cancel'.toUpperCase()), findsOneWidget);
    // However long it takes. Penpot's tips pass the time.
    await tester.pump(const Duration(seconds: 1));
    await tester.pump(const Duration(seconds: 30));
    expect(find.byType(LoadingScreen), findsOneWidget);
    expect(find.byType(PpLoader), findsOneWidget);
    await shoot(tester, 'file-loading');

    // What still arrives after canceling does not open any more.
    await tester.tap(_caps('Cancel'));
    await tester.pumpAndSettle();
    expect(find.byType(LoadingScreen), findsNothing);
    expect(tile('Home page'), findsOneWidget);
    await tester.runAsync(() async {
      packed.complete();
      await Future<void>.delayed(const Duration(seconds: 1));
    });
    await tester.pumpAndSettle();
    expect(controller.document, isNull);

    packing = Completer<void>().future;
    await open();
    await tester.sendKeyEvent(LogicalKeyboardKey.escape);
    await tester.pumpAndSettle();
    expect(find.byType(LoadingScreen), findsNothing);

    packing = null;
    other = null;
    await tester.runAsync(() async {
      await open();
      await Future<void>.delayed(const Duration(seconds: 2));
    });
    await tester.pumpAndSettle();
    expect(find.byType(LoadingScreen), findsNothing);
    expect(controller.document, isNotNull);
    await tester.pump(const Duration(seconds: 6));
  }, variant: _onDesktop);

  testWidgets('drag files onto a project in the sidebar', (tester) async {
    server
      ..addProject('fair', 'Fair', isPinned: true)
      ..addFile('Poster')
      ..addFile('Flyer');
    await start(tester);
    await tester.tap(tile('Poster'));
    await tester.pump(const Duration(milliseconds: 50));
    final target = find.text('Fair').first;
    final gesture = await tester.startGesture(
      tester.getCenter(tile('Poster')),
      kind: PointerDeviceKind.mouse,
    );
    await tester.pump();
    await gesture.moveBy(const Offset(-30, 0));
    await tester.pump();
    await gesture.moveTo(tester.getCenter(target));
    await tester.pump();
    await shoot(tester, 'dashboard-drag');
    await gesture.up();
    await tester.pumpAndSettle();
    expect(server.namesIn('fair'), ['Poster']);
    expect(server.namesIn('drafts'), ['Flyer']);
    expect(find.textContaining('is now in “Fair”'), findsOneWidget);
    await tester.pump(const Duration(seconds: 6));
  }, variant: _onDesktop);

  testWidgets('comments of the team', (tester) async {
    final file = server.addFile('Home page');
    server
      ..addThread(file, 'Should the button be larger?')
      ..addThread(file, 'The color does not fit yet.', number: 2);
    await start(tester);
    await tester.tap(find.bySemanticsLabel('View notifications'));
    await tester.pumpAndSettle();
    expect(find.text('#2 Home page, Page 1'), findsOneWidget);
    expect(
      find.text('Should the button be larger?', findRichText: true),
      findsOneWidget,
    );
    await shoot(tester, 'dashboard-notifications');
    await tester.tap(find.bySemanticsLabel('Mark all as read'));
    await tester.pumpAndSettle();
    expect(find.textContaining("You're all caught up!"), findsOneWidget);
    expect(server.threads, isEmpty);
    await tester.tap(find.bySemanticsLabel('Close').last);
    await tester.pumpAndSettle();
    expect(find.textContaining("You're all caught up!"), findsNothing);
    await tester.pump(const Duration(seconds: 6));
  }, variant: _onDesktop);

  testWidgets('switch team, search, libraries', (tester) async {
    server
      ..addFile('Checkout')
      ..addProject('app', 'App', team: DashServer.studio)
      ..addFile('Blocks', project: 'app', isShared: true);
    await start(tester);
    await tester.tap(find.bySemanticsLabel(RegExp('Switch team')));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Studio'));
    await tester.pumpAndSettle();
    expect(find.text('App'), findsOneWidget);
    expect(tile('Blocks'), findsOneWidget);
    expect(tile('Checkout'), findsNothing);

    await tester.tap(find.text('Libraries').first);
    await tester.pumpAndSettle();
    expect(find.text('Button'), findsOneWidget);
    expect(find.text('COMPONENTS (3)'), findsOneWidget);
    await shoot(tester, 'dashboard-libraries');

    await tester.enterText(find.byType(EditableText), 'does not exist');
    await tester.pump(const Duration(milliseconds: 600));
    await tester.pumpAndSettle();
    expect(find.textContaining('No matches found'), findsOneWidget);
    await tester.enterText(find.byType(EditableText), 'block');
    await tester.pump(const Duration(milliseconds: 600));
    await tester.pumpAndSettle();
    expect(tile('Blocks'), findsOneWidget);
    await shoot(tester, 'dashboard-search');
  }, variant: _onDesktop);

  testWidgets('fonts of the team', (tester) async {
    server
      ..addFont('Bureau font', 400)
      ..addFont('Bureau font', 700)
      ..addFont('House font', 400, italic: true);
    await start(tester);
    await tester.tap(find.text('Fonts'));
    await tester.pumpAndSettle();
    expect(find.text('Bureau font'), findsOneWidget);
    expect(find.text('Regular Italic'), findsOneWidget);
    final desk = tester.widget<Dashboard>(find.byType(Dashboard)).desk;
    desk.addFonts([
      for (final name in ['WorkSans-600', 'WorkSans-700'])
        ('$name.ttf', File('assets/fonts/$name.ttf').readAsBytesSync()),
    ]);
    await tester.pumpAndSettle();
    expect(find.text('2 fonts added'), findsOneWidget);
    await shoot(tester, 'dashboard-fonts');
    await tester.tap(_caps('Upload').first);
    await tester.pumpAndSettle();
    expect(server.fonts, hasLength(4));
    expect(find.text('WorkSans-600.ttf'), findsNothing);

    await tester.tap(
      find.bySemanticsLabel('Options for “Bureau font”'),
    );
    await tester.pumpAndSettle();
    await tester.tap(find.text('Delete'));
    await tester.pumpAndSettle();
    expect(find.textContaining('want to delete this font?'), findsOne);
    await tester.tap(_caps('Delete'));
    await tester.pumpAndSettle();
    expect(find.text('Bureau font'), findsNothing);
    await tester.pump(const Duration(seconds: 6));
  }, variant: _onDesktop);

  testWidgets('team: members, invitations and settings', (
    tester,
  ) async {
    server
      ..addMember('me', 'Anna Sample', role: 'owner')
      ..addMember('ben', 'Ben Sample')
      ..addMember('cleo', 'Cleo Sample', role: 'viewer');
    await start(tester);
    Future<void> menu(String button, String entry) async {
      await tester.tap(find.bySemanticsLabel(RegExp(button)));
      await tester.pumpAndSettle();
      if (entry == 'Studio') await shoot(tester, 'dashboard-teams');
      await tester.tap(find.text(entry).last);
      await tester.pumpAndSettle();
    }

    await menu('Switch team', 'Studio');
    expect(find.text('Team up!'), findsOneWidget);
    await shoot(tester, 'dashboard-team');
    await tester.tap(find.bySemanticsLabel('Close'));
    await tester.pumpAndSettle();
    expect(find.text('Team up!'), findsNothing);
    expect(settings.teamHero, isFalse);
    await menu('^Team management', 'Members');
    expect(find.text('Ben Sample'), findsOneWidget);
    expect(find.textContaining('(you)', findRichText: true), findsOneWidget);
    await shoot(tester, 'team-members');
    await tester.tap(find.bySemanticsLabel(RegExp('Role of Ben')));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Admin').last);
    await tester.pumpAndSettle();
    expect(server.members[DashServer.studio]![1]['isAdmin'], isTrue);
    await tester.tap(find.bySemanticsLabel('Options for Cleo Sample'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Remove member'));
    await tester.pumpAndSettle();
    await tester.tap(_caps('Delete member'));
    await tester.pumpAndSettle();
    expect(find.text('Cleo Sample'), findsNothing);

    // Without open invitations, the button is only on their page.
    expect(_caps('Invite people'), findsNothing);
    await tester.tap(find.text('Invitations'));
    await tester.pumpAndSettle();
    expect(find.textContaining('No pending invitations.'), findsOneWidget);
    await tester.tap(_caps('Invite people'));
    await tester.pumpAndSettle();
    await tester.enterText(
      find.byType(EditableText).last,
      'dan@example.com, ben@penpot.example, eva@example.com',
    );
    await tester.pumpAndSettle();
    expect(find.textContaining('are already on the team'), findsOneWidget);
    expect(find.bySemanticsLabel(RegExp('^Remove ')), findsNWidgets(3));
    await tester.sendKeyEvent(LogicalKeyboardKey.backspace);
    await tester.pumpAndSettle();
    expect(find.text('eva@example.com'), findsNothing);
    await tester.enterText(find.byType(EditableText).last, 'eva@example.com');
    await tester.pumpAndSettle();
    await shoot(tester, 'team-invite');
    await tester.tap(_caps('Send invitation'));
    await tester.pumpAndSettle();
    expect(find.text('eva@example.com'), findsOneWidget);
    server.invitations.last['expired'] = true;
    await tester.tap(find.text('dan@example.com'));
    await tester.pumpAndSettle();
    expect(find.text('1 invitation selected'), findsOneWidget);
    await tester.tap(_caps('Resend invitation'));
    await tester.pumpAndSettle();
    await tester.tap(_caps('Resend'));
    await tester.pumpAndSettle();
    expect(find.text('Expired'), findsOneWidget);
    await shoot(tester, 'team-invitations');

    await tester.tap(find.text('Webhooks'));
    await tester.pumpAndSettle();
    expect(find.textContaining('No webhooks created so far.'), findsOneWidget);
    await tester.tap(_caps('Create webhook'));
    await tester.pumpAndSettle();
    await tester.enterText(
      find.byType(EditableText).last,
      'https://example.com/hook',
    );
    await tester.tap(find.text('Is active'));
    await tester.pumpAndSettle();
    await shoot(tester, 'team-webhook');
    await tester.tap(_caps('Create webhook').last);
    await tester.pumpAndSettle();
    expect(server.webhooks.single['isActive'], isTrue);
    expect(find.text('https://example.com/hook'), findsOneWidget);
    await shoot(tester, 'team-webhooks');

    await tester.tap(find.text('Settings'));
    await tester.pumpAndSettle();
    expect(find.text('2 members'), findsOneWidget);
    await shoot(tester, 'team-settings');

    // Hand over and leave.
    await menu('^Team management', 'Leave team');
    await tester.tap(find.text('Select a member to promote'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Ben Sample').last);
    await tester.pumpAndSettle();
    await tester.tap(_caps('Promote and leave'));
    await tester.pumpAndSettle();
    expect(server.teams, hasLength(1));

    await menu('Switch team', 'Create new team');
    await tester.enterText(find.byType(EditableText).last, 'Fair');
    await tester.pumpAndSettle();
    await tester.testTextInput.receiveAction(TextInputAction.done);
    await tester.pumpAndSettle();
    expect(server.teams.last['name'], 'Fair');
    expect(find.text('Fair'), findsOneWidget);
    await tester.pump(const Duration(seconds: 6));
  }, variant: _onDesktop);

  testWidgets('account: profile, notifications and access tokens', (
    tester,
  ) async {
    String? copied;
    tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
      SystemChannels.platform,
      (call) async {
        if (call.method == 'Clipboard.setData') {
          copied = '${(call.arguments as Map)['text']}';
        }
        return null;
      },
    );
    await start(tester);
    await tester.tap(find.bySemanticsLabel(RegExp('^Account')));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Your account'));
    await tester.pumpAndSettle();
    expect(find.text('me@penpot.example'), findsOneWidget);
    expect(find.text('Projects'), findsNothing);
    await tester.enterText(find.byType(EditableText), 'Anna New');
    await tester.pumpAndSettle();
    await shoot(tester, 'account-profile');
    await tester.tap(_caps('Save settings'));
    await tester.pumpAndSettle();
    expect(server.profile['fullname'], 'Anna New');
    expect(find.text('Anna New'), findsWidgets);

    // Two different addresses are not sent.
    await tester.tap(find.text('Change email'));
    await tester.pumpAndSettle();
    final fields = find.byType(EditableText);
    await tester.enterText(fields.at(1), 'a@penpot.example');
    await tester.enterText(fields.at(2), 'b@penpot.example');
    await tester.pumpAndSettle();
    // Both stay visible, whichever field is being typed in.
    expect(find.text('a@penpot.example'), findsOneWidget);
    await tester.tap(_caps('Change email'));
    await tester.pumpAndSettle();
    expect(server.profile['email'], 'me@penpot.example');
    await tester.enterText(fields.at(2), 'a@penpot.example');
    await tester.pumpAndSettle();
    await tester.tap(_caps('Change email'));
    await tester.pumpAndSettle();
    expect(server.profile['email'], 'a@penpot.example');

    await tester.tap(find.text('Notifications'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('None').at(1));
    await tester.pumpAndSettle();
    await shoot(tester, 'account-notifications');
    await tester.tap(_caps('Update settings'));
    await tester.pumpAndSettle();
    expect(server.profile['props'], {
      'notifications': {
        'dashboardComments': 'all',
        'emailComments': 'none',
        'emailInvites': 'all',
      },
    });

    // Logged in with an access token, the password does not work.
    await tester.tap(find.text('Password'));
    await tester.pumpAndSettle();
    expect(find.textContaining('with an access token'), findsOneWidget);

    await tester.tap(find.text('Integrations'));
    await tester.pumpAndSettle();
    expect(find.textContaining('You have no tokens so far.'), findsOneWidget);
    await tester.tap(_caps('Create new access token'));
    await tester.pumpAndSettle();
    await tester.enterText(find.byType(EditableText), 'Script');
    await tester.pumpAndSettle();
    await tester.tap(find.text('Never'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('90 days'));
    await tester.pumpAndSettle();
    await tester.tap(_caps('Create access token').last);
    await tester.pumpAndSettle();
    expect(find.text('new-token'), findsOneWidget);
    await shoot(tester, 'account-token-new');
    await tester.tap(find.bySemanticsLabel('Copy token'));
    await tester.pumpAndSettle();
    expect(copied, 'new-token');
    await tester.tap(_caps('Close'));
    await tester.pumpAndSettle();
    expect(find.text('new-token'), findsNothing);
    expect(find.textContaining('Expires on'), findsOneWidget);
    await shoot(tester, 'account-token');
    await tester.tap(find.bySemanticsLabel('Options for “Script”'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Delete'));
    await tester.pumpAndSettle();
    await tester.tap(_caps('Delete token').last);
    await tester.pumpAndSettle();
    expect(find.text('Script'), findsNothing);

    await tester.tap(find.text('Dashboard'));
    await tester.pumpAndSettle();
    expect(find.text('Drafts'), findsWidgets);
    await tester.pump(const Duration(seconds: 6));
  }, variant: _onDesktop);

  testWidgets('import files and choose their libraries', (tester) async {
    server.missing = [
      {
        'id': 'old-blocks',
        'name': 'Blocks',
        'candidates': [
          {'id': 'lib-1', 'name': 'Blocks', 'projectName': 'App'},
          {'id': 'lib-2', 'name': 'Blocks', 'projectName': 'Shop'},
        ],
      },
    ];
    await start(tester);
    final desk = tester.widget<Dashboard>(find.byType(Dashboard)).desk;
    unawaited(
      showImportDialog(
        tester.element(find.byType(Dashboard)),
        desk: desk,
        project: desk.visibleProjects.single,
        packages: [
          ImportPackage('Demo', demo),
          ImportPackage('Broken', Uint8List(4)),
          ImportPackage('Other', demo),
        ],
      ),
    );
    await tester.pumpAndSettle();
    expect(find.text('FILES READY'), findsOneWidget);
    expect(find.text('This file appears to be damaged.'), findsOneWidget);
    await shoot(tester, 'dashboard-import');
    await tester.tap(find.bySemanticsLabel('Delete “Other”'));
    await tester.pumpAndSettle();
    await tester.tap(_caps('Continue'));
    await tester.pumpAndSettle();
    expect(
      find.text('1 file has been imported successfully.'),
      findsOneWidget,
    );
    expect(
      find.text('1 library was automatically linked by name.'),
      findsOneWidget,
    );
    expect(find.text('Not all files have been imported'), findsOneWidget);
    await tester.tap(_caps('Accept'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Blocks (App)'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Blocks (Shop)'));
    await tester.pumpAndSettle();
    await shoot(tester, 'dashboard-import-library');
    await tester.tap(_caps('Connect selected libraries'));
    await tester.pumpAndSettle();
    expect(find.text('auto-linked'), findsOneWidget);
    await tester.tap(_caps('Confirm library links'));
    await tester.pumpAndSettle();
    final (_, link) = server.asks.lastWhere(
      (ask) => ask.$1 == 'link-file-to-library',
    );
    expect(link, {'fileId': server.files.single['id'], 'libraryId': 'lib-2'});
    expect(tile('Demo'), findsOneWidget);
    await tester.pump(const Duration(seconds: 6));
  }, variant: _onDesktop);

  testWidgets('the first time and on the device', (tester) async {
    await start(tester);
    expect(find.text('Import a file'), findsOneWidget);
    await shoot(tester, 'dashboard-empty');
    await tester.tap(find.text('On this device'));
    await tester.pumpAndSettle();
    expect(_caps('Open file'), findsOneWidget);
    await shoot(tester, 'dashboard-device');

    // When narrow, the sidebar lies above the page.
    tester.view.physicalSize = const Size(600, 900);
    await tester.pumpAndSettle();
    expect(find.text('Projects'), findsNothing);
    await tester.tap(find.bySemanticsLabel('Expand sidebar'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Projects'));
    await tester.pumpAndSettle();
    expect(find.text('Import a file'), findsOneWidget);
    expect(find.text('On this device'), findsNothing);
    await shoot(tester, 'dashboard-narrow');
  }, variant: _onDesktop);
}
