import 'dart:io';
import 'dart:ui' as ui;

import 'package:flutter/gestures.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:punktir/editor/editor_controller.dart';
import 'package:punktir/editor/shape_factory.dart';
import 'package:punktir/format/document_edit.dart';
import 'package:punktir/format/json_utils.dart';
import 'package:punktir/format/penpot_package.dart';
import 'package:punktir/main.dart';
import 'package:punktir/model/document.dart';
import 'package:punktir/online/accounts.dart';
import 'package:punktir/online/file_changes.dart';
import 'package:punktir/ui/inspect_panel.dart';
import 'package:punktir/ui/live.dart';
import 'package:punktir/ui/tool_palette.dart';
import 'package:punktir/ui/viewport.dart';

import 'fonts.dart';
import 'live_server.dart';

class _Store implements LoginStore {
  List<ServerLogin> logins = const [];

  @override
  Future<List<ServerLogin>> read() async => logins;

  @override
  Future<void> write(List<ServerLogin> logins) async => this.logins = logins;
}

Finder _caps(String text) => find.text(text.toUpperCase());

void main() {
  const frame = Key('Image');
  late LiveServer server;
  late EditorController controller;
  late _Store store;

  Future<void> open(WidgetTester tester, {PenpotDocument? library}) async {
    tester.view
      ..physicalSize = const Size(1600, 1200)
      ..devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    server = LiveServer(
      PenpotPackage.decode(File('assets/demo.penpot').readAsBytesSync()),
      library: library,
    )..isLinked = library != null;
    await tester.runAsync(server.pack);
    await tester.runAsync(loadFonts);
    store = _Store();
    controller = EditorController();
    addTearDown(controller.dispose);
    final accounts = PenpotAccounts(
      send: server.send,
      store: store,
      open: server.open,
    );
    addTearDown(accounts.dispose);
    await tester.pumpWidget(
      RepaintBoundary(
        key: frame,
        child: EditorApp(controller: controller, accounts: accounts),
      ),
    );
    // First the app checks whether it has remembered a login.
    await tester.pumpAndSettle();
    await tester.tap(_caps('Sign in to Penpot'));
    await tester.pumpAndSettle();
    final fields = find.byType(EditableText);
    await tester.enterText(fields.at(1), 'anna@b.example');
    await tester.enterText(fields.at(2), 'wrong');
    await tester.tap(_caps('Connect'));
    await tester.pumpAndSettle();
    expect(find.textContaining('password is incorrect'), findsOneWidget);
    await tester.enterText(fields.at(2), 'secret');
    await tester.tap(find.textContaining('Stay signed in'));
    await tester.pumpAndSettle();
    await tester.tap(_caps('Connect'));
    await tester.pumpAndSettle();
    // Typing happens outside of `runAsync`, otherwise the timers of the open
    // file would continue in real time instead of that of the test.
    await tester.tap(find.text('Demo'));
    await tester.pump();
    // The package is read in an isolate, that needs real time.
    await tester.runAsync(
      () => Future<void>.delayed(const Duration(seconds: 2)),
    );
    await tester.pumpAndSettle();
    expect(controller.document, isNotNull);
  }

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

  /// Clears away the open connection, otherwise timers are left behind.
  Future<void> leave(WidgetTester tester) async {
    await tester.pumpWidget(const SizedBox());
    await tester.pump(const Duration(seconds: 1));
  }

  testWidgets('others are visible with name and cursor', (tester) async {
    await open(tester);
    // The session is what gets remembered.
    expect(store.logins.single.isSession, isTrue);
    expect(store.logins.single.token, 'auth-token=session-1');
    expect(find.bySemanticsLabel('Only you have the file open'), findsOne);

    server.broadcast(
      server.hello('window-2', from: LiveServer.ben),
      from: 'window-2',
    );
    await tester.pumpAndSettle();
    expect(find.bySemanticsLabel('2 have the file open'), findsOne);
    expect(find.text('BS'), findsOneWidget);
    expect(find.byType(LiveCursors), findsOneWidget);
    expect(find.text('Ben Sample'), findsNothing);

    final board = controller.page!.objects.values.firstWhere(
      (shape) => shape.name == 'Strokes',
    );
    final at = board.selrect.center;
    server.broadcast({
      ...server.hello('window-2', type: 'pointer-update', from: LiveServer.ben),
      '~:page-id': '~u${controller.page!.id}',
      '~:position': {
        '~#point': {'~:x': at.dx, '~:y': at.dy},
      },
    }, from: 'window-2');
    await tester.pump();
    await tester.pump();
    expect(find.text('Ben Sample'), findsOneWidget);
    final origin = tester.getTopLeft(find.byType(EditorViewport));
    final tip = origin + controller.camera.value.toScreen(at);
    final name = tester.getTopLeft(find.text('Ben Sample'));
    expect((name - tip).distance, lessThan(40));
    await shoot(tester, 'live');

    // We report our own mouse too.
    final mouse = await tester.createGesture(kind: PointerDeviceKind.mouse);
    await mouse.addPointer(location: tip);
    await mouse.moveTo(tip + const Offset(1, 0));
    await tester.pump(const Duration(milliseconds: 100));
    expect(server.pointer, isNotNull);
    expect(asDouble(server.pointer!['~:x']), closeTo(at.dx, 2));

    // Whoever no longer moves disappears.
    await tester.pump(const Duration(seconds: 6));
    await tester.pump();
    expect(find.text('Ben Sample'), findsNothing);
    await leave(tester);
  });

  testWidgets('changes of others appear by themselves', (tester) async {
    await open(tester);
    final star = controller.page!.objects.values.firstWhere(
      (shape) => shape.name == 'Star',
    );
    final view = controller.camera.value.panned(const Offset(120, 80));
    controller.camera.value = view;
    server.change([
      {
        'type': 'mod-obj',
        'pageId': controller.page!.id,
        'id': star.id,
        'operations': [
          {
            'type': 'assign',
            'value': {'name': 'Comet'},
          },
        ],
      },
    ], from: 'window-2');
    await tester.pumpAndSettle();
    expect(controller.page![star.id]!.name, 'Comet');
    expect(controller.isDirty, isFalse);
    // The visible part stays in place.
    expect(controller.camera.value, same(view));
    expect(find.textContaining('Somebody has changed this file on the server'), findsNothing);
    await leave(tester);
  });

  testWidgets('who may only view changes nothing', (tester) async {
    await open(tester);
    void tell(Json message) => server.broadcast({
      '~:team-id': '~u${LiveServer.team}',
      ...message,
    }, from: '');
    void setRole(String role) =>
        tell({'~:type': '~:team-role-change', '~:role': '~:$role'});

    expect(find.byType(ToolPalette), findsOneWidget);
    setRole('viewer');
    await tester.pumpAndSettle();
    expect(find.text('You are now a viewer on this team.'), findsOneWidget);
    expect(controller.mayEdit, isFalse);
    expect(find.byType(ToolPalette), findsNothing);
    expect(find.byType(ViewOnlyBar), findsNothing);
    // Only inspecting is left, without the other tabs.
    expect(find.byType(InspectPanel), findsOneWidget);
    expect(_caps('Design'), findsNothing);
    expect(find.bySemanticsLabel('Add page'), findsNothing);
    final board = controller.page!.objects.values.firstWhere(
      (shape) => shape.name == 'Fills',
    );
    controller
      ..select([board.id])
      ..deleteSelection();
    expect(controller.isDirty, isFalse);
    await shoot(tester, 'viewer-role');
    await tester.tapAt(
      tester.getCenter(find.byType(EditorViewport)),
      buttons: kSecondaryButton,
    );
    await tester.pumpAndSettle();
    expect(find.text('Show / Hide UI'), findsOneWidget);
    expect(find.text('Delete'), findsNothing);
    await tester.sendKeyEvent(LogicalKeyboardKey.escape);
    await tester.pumpAndSettle();

    setRole('editor');
    await tester.pumpAndSettle();
    expect(controller.mayEdit, isTrue);
    expect(find.byType(ToolPalette), findsOneWidget);
    expect(_caps('Design'), findsOneWidget);

    tell({
      '~:type': '~:team-membership-change',
      '~:change': '~:removed',
      '~:team-name': 'Team',
    });
    await tester.pumpAndSettle();
    expect(controller.document, isNull);
    expect(
      find.text('You are not part of the team “Team“ anymore.'),
      findsOneWidget,
    );
    await tester.pump(const Duration(seconds: 6));
    await leave(tester);
  });

  testWidgets('view and restore versions', (tester) async {
    await open(tester);
    server.keep(at: DateTime.now().subtract(const Duration(days: 1)));
    final star = controller.page!.objects.values.firstWhere(
      (shape) => shape.name == 'Star',
    );
    server
      ..change([
        {
          'type': 'mod-obj',
          'pageId': controller.page!.id,
          'id': star.id,
          'operations': [
            {
              'type': 'assign',
              'value': {'name': 'Comet'},
            },
          ],
        },
      ], from: 'window-2')
      ..keep(label: 'Done', by: 'user', author: LiveServer.ben);
    await tester.pumpAndSettle();
    await tester.tap(find.bySemanticsLabel('History'));
    await tester.pumpAndSettle();
    expect(find.text('Done'), findsOneWidget);
    expect(find.textContaining('Autosaved '), findsOneWidget);
    await tester.tap(find.text('1 autosaved version'));
    await tester.pumpAndSettle();
    await shoot(tester, 'versions');

    await tester.tap(find.bySemanticsLabel('Open version menu').last);
    await tester.pumpAndSettle();
    await tester.runAsync(() async {
      await tester.tap(find.text('Preview version'));
      await tester.pump();
      await Future<void>.delayed(const Duration(seconds: 2));
    });
    await tester.pumpAndSettle();
    expect(find.textContaining('Preview of the version:'), findsOneWidget);
    final viewer = tester.widget<EditorViewport>(find.byType(EditorViewport));
    expect(viewer.controller.isReadOnly, isTrue);
    expect(viewer.controller.page![star.id]!.name, 'Star');
    expect(controller.page![star.id]!.name, 'Comet');
    // Selecting works, moving does not.
    final at =
        tester.getTopLeft(find.byType(EditorViewport)) +
        viewer.controller.camera.value.toScreen(star.selrect.center);
    await tester.dragFrom(
      at,
      const Offset(80, 40),
      kind: PointerDeviceKind.mouse,
    );
    await tester.pumpAndSettle();
    expect(viewer.controller.selection, isNotEmpty);
    expect(viewer.controller.page![star.id]!.selrect, star.selrect);
    await shoot(tester, 'version-preview');

    await tester.tap(_caps('Restore'));
    await tester.pumpAndSettle();
    expect(_caps('Restore version'), findsOneWidget);
    await tester.runAsync(() async {
      await tester.tap(_caps('Restore').last);
      await tester.pump();
      await Future<void>.delayed(const Duration(milliseconds: 500));
      await tester.pump();
      await Future<void>.delayed(const Duration(seconds: 3));
    });
    await tester.pumpAndSettle();
    expect(find.textContaining('Preview of the version:'), findsNothing);
    expect(controller.page![star.id]!.name, 'Star');
    expect(find.textContaining('has been restored'), findsOneWidget);
    await leave(tester);
  });

  testWidgets('share links from the viewer', (tester) async {
    await open(tester);
    String? copied;
    final messenger = tester.binding.defaultBinaryMessenger;
    messenger.setMockMethodCallHandler(SystemChannels.platform, (call) async {
      if (call.method == 'Clipboard.setData') {
        copied = asJson(call.arguments)!['text'] as String;
      }
      return null;
    });
    addTearDown(
      () => messenger.setMockMethodCallHandler(SystemChannels.platform, null),
    );
    final pages = [for (final page in controller.document!.pages) page.id];
    // This one exists already.
    server.links.add({
      'id': newId(),
      'whoComment': 'team',
      'whoInspect': 'team',
      'pages': pages,
    });
    await tester.tap(find.bySemanticsLabel('View mode (G V)'));
    await tester.pumpAndSettle();
    // The answer is read in an isolate.
    await tester.runAsync(() async {
      await tester.tap(_caps('Share'));
      await tester.pump();
      await Future<void>.delayed(const Duration(seconds: 2));
    });
    await tester.pumpAndSettle();
    expect(find.textContaining('Anyone with link'), findsOneWidget);
    await tester.tap(_caps('Get link'));
    await tester.pumpAndSettle();
    expect(server.links, hasLength(2));
    expect(server.links.last['pages'], [pages.first]);
    await tester.tap(find.bySemanticsLabel('Copy link'));
    await tester.pump();
    expect(
      copied,
      'https://design.penpot.app/#/view?file-id=${server.fileId}'
      '&page-id=${pages.first}&section=interactions&index=0'
      '&share-id=${server.links.last['id']}',
    );
    expect(find.textContaining('copied successfully'), findsOneWidget);

    // With all pages comes the one that existed already.
    await tester.tap(_caps('Manage permissions'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Select All'));
    await tester.pumpAndSettle();
    expect(find.text('2 pages shared'), findsOneWidget);
    expect(find.textContaining('${server.links.first['id']}'), findsOneWidget);
    await shoot(tester, 'share-link');
    await tester.tap(_caps('Destroy link'));
    await tester.pumpAndSettle();
    expect(server.links, hasLength(2));
    await tester.tap(_caps('Destroy link'));
    await tester.pumpAndSettle();
    expect(server.links, hasLength(1));
    expect(_caps('Get link'), findsOneWidget);
    await tester.tap(find.bySemanticsLabel('Close').last);
    await tester.pumpAndSettle();
    await leave(tester);
  });

  testWidgets('libraries of the team', (tester) async {
    final shelf = EditorController()..open(blankDocument('Blocks', newId));
    addTearDown(shelf.dispose);
    final button = createShape(
      id: newId(),
      tool: EditorTool.rect,
      rect: const Rect.fromLTWH(0, 0, 160, 48),
      parent: shelf.page!.root,
    ).patched({'name': 'Button'});
    shelf
      ..insert('Button', button, kRootId)
      ..select([button.id]);
    expect(shelf.createComponentFromSelection(), isNull);
    shelf.assets
      ..addColor(const {'color': '#7B2FF7', 'opacity': 1}, name: 'Brand')
      ..addColor(const {'color': '#00D1B8', 'opacity': 1}, name: 'Accent');
    await open(tester, library: shelf.document);

    await tester.tap(_caps('Assets'));
    await tester.pumpAndSettle();
    await tester.tap(_caps('Manage library'));
    await tester.pumpAndSettle();
    expect(find.text('File library'), findsOneWidget);
    expect(find.text('1 component · 2 colors'), findsOneWidget);
    await shoot(tester, 'libraries-file');
    await tester.tap(_caps('Publish'));
    await tester.pumpAndSettle();
    // The demo has no assets of its own.
    expect(find.textContaining('library is empty'), findsOneWidget);
    await tester.tap(_caps('Publish').last);
    await tester.pumpAndSettle();
    expect(server.isShared, isTrue);
    expect(_caps('Unpublish'), findsOneWidget);
    await tester.tap(_caps('Libraries').last);
    await tester.pumpAndSettle();
    expect(find.text('Added'), findsOneWidget);
    await shoot(tester, 'libraries-team');
    await tester.tap(_caps('Done'));
    await tester.pumpAndSettle();

    // Use something from it, then the library changes.
    final library = controller.libraryOf(server.libraryId);
    expect(
      controller.insertComponent(
        library.components.single,
        visible: const Rect.fromLTWH(0, 0, 400, 300),
      ),
      isNull,
    );
    final copy = controller.selectedShapes.single;
    final before = shelf.document!;
    shelf
      ..select([button.id])
      ..updateSelected(
        'Color',
        (shape) => shape.patched({
          'fills': [
            {'fillColor': '#7B2FF7', 'fillOpacity': 1},
          ],
        }),
      );
    server.changeLibrary(
      FileChanges.between(before, shelf.document!, server.libraryId).changes,
    );
    await tester.pump(const Duration(milliseconds: 100));
    await tester.pump(const Duration(seconds: 2));
    // As long as a message is there, the hint waits.
    await tester.pump(const Duration(seconds: 10));
    await tester.pumpAndSettle();
    expect(
      find.text('There are updates in shared libraries'),
      findsOneWidget,
    );
    await shoot(tester, 'libraries-hint');
    await tester.tap(_caps('More info'));
    await tester.pumpAndSettle();
    expect(find.text('Button'), findsWidgets);
    await tester.runAsync(
      () => Future<void>.delayed(const Duration(milliseconds: 300)),
    );
    await tester.pumpAndSettle();
    await shoot(tester, 'libraries-updates');
    await tester.tap(_caps('Update').last);
    await tester.pumpAndSettle();
    expect(
      controller.page!
          .subtreeOf(copy.id)
          .any(
            (shape) => shape.rawFills.any(
              (fill) => fill['fillColor'] == '#7B2FF7',
            ),
          ),
      isTrue,
    );
    expect(find.textContaining('that need update'), findsOneWidget);
    await tester.tap(_caps('Done'));
    await tester.pumpAndSettle();

    // The other way round, a copy changes the library after a confirmation.
    final part = controller.page!
        .subtreeOf(copy.id)
        .firstWhere((shape) => shape.json['shapeRef'] == button.id);
    controller
      ..select([part.id])
      ..updateSelected(
        'Color',
        (shape) => shape.patched({
          'fills': [
            {'fillColor': '#00D1B8', 'fillOpacity': 1},
          ],
        }, touch: 'fill-group'),
      )
      ..select([copy.id]);
    await tester.pumpAndSettle();
    Future<void> give() async {
      final at = controller.camera.value.toScreen(
        controller.page![copy.id]!.selrect.center,
      );
      await tester.tapAt(
        tester.getTopLeft(find.byType(EditorViewport)) + at,
        buttons: kSecondaryButton,
      );
      await tester.pumpAndSettle();
      await tester.tap(find.text('Update main component'));
      await tester.pumpAndSettle();
      expect(
        _caps('Update a component in a shared library'),
        findsOneWidget,
      );
    }

    await give();
    await shoot(tester, 'libraries-change');
    await tester.tap(_caps('Cancel'));
    await tester.pumpAndSettle();
    expect(controller.canUpdateMain, isTrue);
    await give();
    await tester.tap(_caps('Update').last);
    await tester.pumpAndSettle();
    expect(controller.canUpdateMain, isFalse);
    expect(controller.libraries.approved, {server.libraryId});
    await leave(tester);
  });
}
