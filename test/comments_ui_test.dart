import 'dart:io';
import 'dart:ui' as ui;

import 'package:flutter/gestures.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:punktir/editor/editor_controller.dart';
import 'package:punktir/editor/shape_factory.dart';
import 'package:punktir/format/penpot_package.dart';
import 'package:punktir/main.dart';
import 'package:punktir/model/shape.dart';
import 'package:punktir/online/accounts.dart';
import 'package:punktir/platform/key_map.dart';
import 'package:punktir/ui/comments.dart';
import 'package:punktir/ui/controls.dart';
import 'package:punktir/ui/prototype_viewer.dart';
import 'package:punktir/ui/tab_host.dart';
import 'package:punktir/ui/viewport.dart';

import 'comment_server.dart';
import 'fonts.dart';

class _NoStore implements LoginStore {
  @override
  Future<List<ServerLogin>> read() async => const [];

  @override
  Future<void> write(List<ServerLogin> logins) async {}
}

Finder _caps(String text) => find.text(text.toUpperCase());

Finder _button(String label) => find.byWidgetPredicate(
  (widget) => widget is PpIconButton && widget.label == label,
);

void main() {
  const frame = Key('Image');
  late CommentServer server;
  late EditorController controller;

  /// Opens the demo file as if it were on a server.
  Future<void> open(WidgetTester tester) async {
    tester.view
      ..physicalSize = const Size(1600, 1200)
      ..devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    final bytes = File('assets/demo.penpot').readAsBytesSync();
    server = CommentServer()
      ..file = bytes
      ..fileId = PenpotPackage.decode(bytes).mainFileId;
    controller = EditorController();
    addTearDown(controller.dispose);
    final accounts = PenpotAccounts(send: server.send, store: _NoStore());
    addTearDown(accounts.dispose);
    await tester.runAsync(loadFonts);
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
    await tester.tap(_caps('Access token'));
    await tester.pumpAndSettle();
    await tester.enterText(find.byType(EditableText).last, 'secret');
    await tester.tap(_caps('Connect'));
    await tester.pumpAndSettle();
    // Typing happens outside of `runAsync`, otherwise the timers of the open
    // file would continue in real time instead of that of the test.
    await tester.tap(find.text('Home page'));
    await tester.pump();
    // The package is read in an isolate, that needs real time.
    await tester.runAsync(
      () => Future<void>.delayed(const Duration(seconds: 2)),
    );
    await tester.pumpAndSettle();
    expect(controller.document, isNotNull);
  }

  Shape named(String name) =>
      controller.page!.objects.values.firstWhere((s) => s.name == name);

  /// Clicks on a position of the page with the mouse.
  Future<void> press(WidgetTester tester, Offset at) async {
    final origin = tester.getTopLeft(find.byType(EditorViewport));
    await tester.tapAt(
      origin + controller.camera.value.toScreen(at),
      kind: PointerDeviceKind.mouse,
    );
    await tester.pumpAndSettle();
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

  /// Types into the field opened last.
  Future<void> write(WidgetTester tester, String text) async {
    await tester.enterText(find.byType(EditableText).last, text);
    await tester.pumpAndSettle();
  }

  testWidgets('comment, mention someone, reply and delete', (
    tester,
  ) async {
    await open(tester);
    await tester.tap(_button('Comments (C)'));
    await tester.pumpAndSettle();
    expect(controller.tool, EditorTool.comment);
    expect(find.byType(CommentPanel), findsOneWidget);
    expect(find.textContaining('all caught up'), findsOneWidget);

    final board = named('Strokes');
    await press(tester, board.selrect.center);
    expect(find.text('Write new comment'), findsOneWidget);
    expect(controller.selection, isEmpty);
    await write(tester, 'Does this fit, @ben');
    expect(find.text('ben@b.example'), findsOneWidget);
    expect(find.text('a@b.example'), findsNothing);
    await tester.tap(find.text('ben@b.example'));
    await tester.pumpAndSettle();
    final field = tester.widget<EditableText>(find.byType(EditableText).last);
    expect(field.controller.text, 'Does this fit, @Ben ');
    await tester.tap(_caps('Post'));
    await tester.pumpAndSettle();
    expect(
      server.comments.values.single.single['content'],
      'Does this fit, @[Ben]($ben)',
    );
    expect(server.threads.values.single['frameId'], board.id);
    expect(find.text('#1'), findsOneWidget);
    expect(find.text('Write new comment'), findsNothing);

    await write(tester, 'Yes');
    // In the text field only the key of the platform applies.
    final command = usesCmdKey
        ? LogicalKeyboardKey.metaLeft
        : LogicalKeyboardKey.controlLeft;
    await tester.sendKeyDownEvent(command);
    await tester.sendKeyEvent(LogicalKeyboardKey.enter);
    await tester.sendKeyUpEvent(command);
    await tester.pumpAndSettle();
    expect(server.comments.values.single, hasLength(2));
    expect(find.text('1 reply'), findsOneWidget);

    // There is no deleting on the first comment, that is for the thread.
    await tester.tap(_button('Options').at(1));
    await tester.pumpAndSettle();
    expect(find.text('Delete comment'), findsNothing);
    await tester.tap(find.text('Edit'));
    await tester.pumpAndSettle();
    await tester.enterText(find.byType(EditableText).first, 'Does it fit?');
    await tester.pumpAndSettle();
    await tester.tap(_caps('Post').first);
    await tester.pumpAndSettle();
    expect(server.comments.values.single.first['content'], 'Does it fit?');

    await tester.tap(find.bySemanticsLabel('Resolved'));
    await tester.pumpAndSettle();
    expect(server.threads.values.single['isResolved'], isTrue);
    await tester.tap(_button('Options').first);
    await tester.pumpAndSettle();
    await tester.tap(find.text('Delete thread'));
    await tester.pumpAndSettle();
    await tester.tap(_caps('OK'));
    await tester.pumpAndSettle();
    expect(server.threads, isEmpty);
    expect(find.text('#1'), findsNothing);
  });

  testWidgets('list, bubble, Escape and hiding', (tester) async {
    await open(tester);
    await tester.tap(_button('Comments (C)'));
    await tester.pumpAndSettle();
    await press(tester, named('Star').selrect.center);
    await write(tester, 'Larger');
    await tester.tap(_caps('Post'));
    await tester.pumpAndSettle();
    final bubble = find.bySemanticsLabel('Comment 1');
    expect(bubble, findsOneWidget);

    // First the thread, then the tool.
    await tester.sendKeyEvent(LogicalKeyboardKey.escape);
    await tester.pumpAndSettle();
    expect(find.text('#1'), findsNothing);
    expect(controller.tool, EditorTool.comment);
    await press(tester, const Offset(-60, -60));
    await tester.sendKeyEvent(LogicalKeyboardKey.escape);
    await tester.pumpAndSettle();
    await tester.sendKeyEvent(LogicalKeyboardKey.escape);
    await tester.pumpAndSettle();
    expect(controller.tool, EditorTool.select);
    expect(find.byType(CommentPanel), findsNothing);

    // While editing the bubble stays, a click opens it.
    await tester.tap(bubble, kind: PointerDeviceKind.mouse);
    await tester.pumpAndSettle();
    expect(find.text('#1'), findsOneWidget);
    // Continuing to work on the canvas closes it.
    await press(tester, named('Title').selrect.center);
    expect(find.text('#1'), findsNothing);
    expect(controller.selection, isNotEmpty);

    // Dragging attaches it elsewhere.
    final board = named('Strokes');
    final from = tester.getCenter(bubble);
    final to =
        tester.getTopLeft(find.byType(EditorViewport)) +
        controller.camera.value.toScreen(board.selrect.center);
    final drag = await tester.startGesture(
      from,
      kind: PointerDeviceKind.mouse,
    );
    await drag.moveBy((to - from) / 2);
    await tester.pump();
    await drag.moveTo(to);
    await drag.up();
    await tester.pumpAndSettle();
    expect(server.threads.values.single['frameId'], board.id);
    expect((tester.getCenter(bubble) - to).distance, lessThan(2));

    await tester.sendKeyDownEvent(LogicalKeyboardKey.controlLeft);
    await tester.sendKeyDownEvent(LogicalKeyboardKey.shiftLeft);
    await tester.sendKeyEvent(LogicalKeyboardKey.keyC);
    await tester.sendKeyUpEvent(LogicalKeyboardKey.shiftLeft);
    await tester.sendKeyUpEvent(LogicalKeyboardKey.controlLeft);
    await tester.pumpAndSettle();
    expect(bubble, findsNothing);
    // With the tool they are always there, and the list leads to them.
    await tester.sendKeyEvent(LogicalKeyboardKey.keyC);
    await tester.pumpAndSettle();
    expect(bubble, findsOneWidget);
    await tester.tap(
      find.descendant(
        of: find.byType(CommentPanel),
        matching: find.text('Larger'),
      ),
    );
    await tester.pumpAndSettle();
    expect(find.text('#1'), findsOneWidget);
  });

  testWidgets('in the prototype viewer', (tester) async {
    await open(tester);
    final board = named('Strokes');
    controller.select([board.id]);
    await tester.pumpAndSettle();
    await tester.tap(_button('View mode (G V)'));
    await tester.pumpAndSettle();
    expect(find.byType(PrototypeViewer), findsOneWidget);
    await tester.tap(_button('Comments (G C)'));
    await tester.pumpAndSettle();
    // The list is only there on request.
    expect(find.byType(CommentPanel), findsNothing);
    await tester.tap(find.bySemanticsLabel(RegExp('^Filter comments')));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Show comments list'));
    await tester.pumpAndSettle();
    expect(find.byType(CommentPanel), findsOneWidget);

    // The board is centered below the tabs and the header, the list lies above
    // it.
    final area = tester.getRect(find.byType(PrototypeViewer));
    final center = Offset(
      area.center.dx,
      area.center.dy + 24 + TabStrip.height / 2,
    );
    await tester.tapAt(center + const Offset(-60, -40));
    await tester.pumpAndSettle();
    expect(find.text('Write new comment'), findsOneWidget);
    // Arrows and letters belong to the text now.
    await write(tester, 'From the viewer');
    await tester.sendKeyEvent(LogicalKeyboardKey.arrowRight);
    await tester.pumpAndSettle();
    expect(find.text('From the viewer'), findsOneWidget);
    await tester.tap(_caps('Post'));
    await tester.pumpAndSettle();
    final thread = server.threads.values.single;
    expect(thread['frameId'], board.id);
    final position = thread['position'] as Map;
    expect(position['x'], closeTo(board.selrect.center.dx - 60, 1));
    expect(position['y'], closeTo(board.selrect.center.dy - 40, 1));
    expect(find.text('#1'), findsOneWidget);
    expect(find.bySemanticsLabel('Comment 1'), findsOneWidget);
    await shoot(tester, 'viewer-comments');

    // Escape first closes the thread, then the viewer.
    await tester.tapAt(center + const Offset(100, 120));
    await tester.pumpAndSettle();
    expect(find.text('#1'), findsNothing);
    // On the next board it is not visible.
    await tester.sendKeyEvent(LogicalKeyboardKey.arrowRight);
    await tester.pumpAndSettle();
    expect(find.bySemanticsLabel('Comment 1'), findsNothing);
    await tester.sendKeyEvent(LogicalKeyboardKey.arrowLeft);
    await tester.pumpAndSettle();
    expect(find.bySemanticsLabel('Comment 1'), findsOneWidget);
    await tester.sendKeyEvent(LogicalKeyboardKey.keyG);
    await tester.sendKeyEvent(LogicalKeyboardKey.keyV);
    await tester.pumpAndSettle();
    expect(find.byType(CommentPanel), findsNothing);
    expect(find.bySemanticsLabel('Comment 1'), findsNothing);
    await tester.tap(find.bySemanticsLabel(RegExp('^Show boards')));
    await tester.pumpAndSettle();
    await shoot(tester, 'viewer-boards');
    await tester.tap(_button('Close'));
    await tester.tap(_button('Inspect (G I)'));
    await tester.pumpAndSettle();
    tester
        .widget<PrototypeViewer>(find.byType(PrototypeViewer))
        .controller
        .select([board.children.first]);
    await tester.pumpAndSettle();
    await shoot(tester, 'viewer-inspect');
    await tester.sendKeyEvent(LogicalKeyboardKey.escape);
    await tester.pumpAndSettle();
    expect(find.byType(PrototypeViewer), findsNothing);
  });

  testWidgets('what others save can be taken over', (tester) async {
    await open(tester);
    controller
      ..select([named('Title').id])
      ..rename(controller.selectedShapes.single, 'My star');
    await tester.pumpAndSettle();

    // Someone else has renamed the star.
    final other = EditorController()..open(PenpotPackage.decode(server.file!));
    addTearDown(other.dispose);
    final star = named('Star').id;
    other
      ..select([star])
      ..rename(other.selectedShapes.single, 'Comet');
    await tester.runAsync(
      () async => server.file = await PenpotPackage.write(other.document!),
    );
    server.revn = 5;
    // After a few seconds it arrives by itself.
    await tester.runAsync(() async {
      await tester.pump(const Duration(seconds: 6));
      await Future<void>.delayed(const Duration(seconds: 2));
    });
    await tester.pumpAndSettle();
    expect(_caps('Update'), findsNothing);
    expect(controller.page![star]!.name, 'Comet');
    expect(named('My star').id, isNotEmpty);
    expect(controller.isDirty, isTrue);
    controller.undo();
    await tester.pumpAndSettle();
    expect(named('Title').id, isNotEmpty);
    expect(controller.page![star]!.name, 'Comet');
  });

  testWidgets('without a server there are no comments', (tester) async {
    tester.view
      ..physicalSize = const Size(1600, 1200)
      ..devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    controller = EditorController();
    addTearDown(controller.dispose);
    controller.open(
      PenpotPackage.decode(File('assets/demo.penpot').readAsBytesSync()),
    );
    await tester.pumpWidget(EditorApp(controller: controller));
    await tester.pumpAndSettle();
    await tester.tap(_button('Comments (C)'));
    await tester.pump();
    expect(controller.tool, EditorTool.select);
    expect(find.textContaining('only exist in files from the Penpot'), findsOneWidget);
    await tester.pump(const Duration(seconds: 6));
  });
}
