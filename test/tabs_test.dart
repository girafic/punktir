import 'dart:io';
import 'dart:ui' as ui;

import 'package:flutter/foundation.dart';
import 'package:flutter/gestures.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:punktir/editor/editor_controller.dart';
import 'package:punktir/format/penpot_package.dart';
import 'package:punktir/main.dart';
import 'package:punktir/online/dashboard.dart';
import 'package:punktir/platform/desktop_window.dart';
import 'package:punktir/platform/settings.dart';
import 'package:punktir/ui/controls.dart';
import 'package:punktir/ui/prototype_viewer.dart';
import 'package:punktir/ui/tab_host.dart';
import 'package:punktir/ui/tab_pack.dart';
import 'package:punktir/ui/tabs.dart';
import 'package:punktir/ui/viewport.dart';

import 'fonts.dart';

/// Several files at once, like Penpot in the tabs of a browser.
void main() {
  group('Desk', () {
    late TabDesk desk;
    late EditorTab first;
    var changes = 0;

    setUp(() {
      first = EditorTab(const DashboardStart());
      changes = 0;
      desk = TabDesk(first)..addListener(() => changes++);
    });
    tearDown(() => desk.dispose());

    test('opens beside the tab it comes from, in the order of opening', () {
      final last = desk.open(const DashboardStart());
      final a = desk.open(const NewFileStart(), from: first);
      final b = desk.open(const NewFileStart(), from: first);
      expect(desk.tabs, [first, a, b, last]);
      expect(desk.active, b);
      final back = desk.open(const DemoStart(), from: b, inBack: true);
      expect(desk.tabs, [first, a, b, back, last]);
      expect(desk.active, b);
    });

    test('closing leads back to where the tab was opened', () {
      final a = desk.open(const NewFileStart(), from: first);
      final b = desk.open(const NewFileStart(), from: a);
      desk.remove(b);
      expect(desk.active, a);
      final c = desk.open(const NewFileStart());
      desk
        ..select(a)
        ..remove(c);
      expect(desk.active, a);
      desk
        ..remove(a)
        ..remove(first);
      // The last one stays.
      expect(desk.tabs, [first]);
      expect(desk.active, first);
    });

    test('goes round, moves and finds what is open', () {
      final a = desk.open(const NewFileStart());
      final b = desk.open(const NewFileStart());
      desk.step(1);
      expect(desk.active, first);
      desk.step(-1);
      expect(desk.active, b);
      desk.move(b, 0);
      expect(desk.tabs, [b, first, a]);
      expect(desk.active, b);

      expect(desk.showAt('device:/x.penpot'), isFalse);
      a.show(
        file: 'x',
        title: 'x',
        isEdited: false,
        place: DeviceFileStart.placeOf('/x.penpot'),
      );
      expect(desk.showAt('device:/x.penpot'), isTrue);
      expect(desk.active, a);
      // New files have no place, there can be several.
      expect(desk.showAt(null), isFalse);
    });

    test('only what changes is reported', () {
      final before = changes;
      void show() => first.show(
        file: null,
        title: 'Projects',
        isEdited: false,
        place: null,
      );
      show();
      show();
      expect(changes, before + 1);
    });

    test('who has not been in front for long gives pictures back', () {
      final a = desk.open(const NewFileStart());
      final b = desk.open(const NewFileStart());
      expect(desk.cold, isEmpty);
      desk.open(const NewFileStart());
      expect(desk.cold, [first]);
      desk.select(first);
      expect(desk.cold, [a]);
      expect(desk.cold, isNot(contains(b)));
    });
  });

  group('Other windows', () {
    test('a tab arrives there complete, the folder is gone', () async {
      final path = await TabPack(
        title: 'Demo',
        path: '/x/Demo.penpot',
        origin: 'Shop',
        bytes: Uint8List.fromList([1, 2, 3]),
        isEdited: true,
        pageId: 'page',
        file: DashFile.fromJson(const {
          'id': 'file',
          'name': 'Demo',
          'projectId': 'shop',
          'revn': 7,
          'vern': 2,
        }, teamId: 'team'),
      ).write();
      final pack = (await TabPack.take(path))!;
      expect(Directory(path).existsSync(), isFalse);
      expect((pack.title, pack.path), ('Demo', '/x/Demo.penpot'));
      expect((pack.origin, pack.pageId), ('Shop', 'page'));
      expect(pack.bytes, [1, 2, 3]);
      expect((pack.isEdited, pack.isViewer), (true, false));
      expect((pack.file!.id, pack.file!.teamId), ('file', 'team'));
      expect(pack.file!.revision, (revn: 7, vern: 2));
      // Whatever else is passed does not become a tab.
      expect(await TabPack.take(path), isNull);
    });

    test('arguments are files or a tab', () {
      final read = readArguments(['a.penpot', '--tab=/tmp/x']);
      expect(read.files, ['a.penpot']);
      expect(read.tab, '/tmp/x');
    });

    test('settings follow what another window writes', () async {
      final folder = Directory.systemTemp.createTempSync('pp-tabs');
      addTearDown(() => folder.deleteSync(recursive: true));
      AppSettings window() =>
          AppSettings(file: () async => File('${folder.path}/settings.json'));
      final a = window();
      final b = window();
      a
        ..nudgeBig = 20
        ..rulers = false;
      await a.saved;
      await b.follow();
      expect((b.nudgeBig, b.rulers), (20, false));
      var calls = 0;
      b.addListener(() => calls++);
      // Its own file is no news.
      b.nudgeBig = 30;
      await b.saved;
      await b.follow();
      expect(calls, 1);
      await a.follow();
      expect((a.nudgeBig, a.rulers), (30, false));
    });

    testWidgets('gives a tab away and goes on with it there', (tester) async {
      final messenger = tester.binding.defaultBinaryMessenger;
      final opened = <Map<Object?, Object?>>[];
      messenger.setMockMethodCallHandler(DesktopWindow.channel, (call) async {
        if (call.method == 'ready') return const <Object?>[];
        if (call.method != 'newWindow') return null;
        opened.add(call.arguments as Map<Object?, Object?>);
        return true;
      });
      addTearDown(
        () => messenger.setMockMethodCallHandler(DesktopWindow.channel, null),
      );
      final controller = await _pump(tester);
      controller.addPage();
      final pages = controller.document!.pages.length;
      final page = controller.page!.id;
      await _choose(tester, 'File', 'New File');
      await tester.tap(
        _chip('Demo'),
        buttons: kSecondaryButton,
        kind: PointerDeviceKind.mouse,
      );
      await tester.pumpAndSettle();
      await tester.runAsync(() async {
        await tester.tap(find.text('Move tab to a new window'));
        for (var i = 0; i < 100 && opened.isEmpty; i++) {
          await Future<void>.delayed(const Duration(milliseconds: 20));
        }
      });
      await tester.pumpAndSettle();
      // Only the new file is left, so no bar either.
      expect(find.byType(TabStrip), findsNothing);
      final pack = await tester.runAsync(
        () => TabPack.take(opened.single['tab']! as String),
      );
      expect((pack!.title, pack.isEdited), ('Demo', true));

      final other = EditorController();
      addTearDown(other.dispose);
      await tester.pumpWidget(const SizedBox());
      await tester.pumpWidget(EditorApp(controller: other, pack: pack));
      await tester.runAsync(() async {
        for (var i = 0; i < 100 && other.document == null; i++) {
          await tester.pump();
          await Future<void>.delayed(const Duration(milliseconds: 20));
        }
      });
      await tester.pumpAndSettle();
      expect(other.document!.pages, hasLength(pages));
      expect(other.page!.id, page);
      expect(other.isDirty, isTrue);
      expect(other.canUndo, isFalse);
    }, variant: TargetPlatformVariant.only(TargetPlatform.macOS));
  });

  testWidgets('drag a tab into another window', (tester) async {
    final messenger = tester.binding.defaultBinaryMessenger;
    final calls = <(String, Object?)>[];
    var isOver = true;
    messenger.setMockMethodCallHandler(DesktopWindow.channel, (call) async {
      calls.add((call.method, call.arguments));
      return switch (call.method) {
        'ready' => const <Object?>[],
        'dropTab' => isOver,
        'giveTab' => true,
        _ => null,
      };
    });
    Future<Object?> receive(String method, Object? arguments) async {
      final reply = await messenger.handlePlatformMessage(
        DesktopWindow.channel.name,
        const StandardMethodCodec().encodeMethodCall(
          MethodCall(method, arguments),
        ),
        null,
      );
      return const StandardMethodCodec().decodeEnvelope(reply!);
    }

    addTearDown(() {
      messenger.setMockMethodCallHandler(DesktopWindow.channel, null);
      DesktopWindow.others.value = const [];
    });
    Object? argumentsOf(String method) =>
        calls.where((call) => call.$1 == method).lastOrNull?.$2;
    Future<void> dragOut(String title, {required String until}) async {
      calls.clear();
      final drag = await tester.startGesture(
        tester.getCenter(_chip(title)),
        kind: PointerDeviceKind.mouse,
      );
      for (var i = 0; i < 8; i++) {
        await drag.moveBy(const Offset(0, 25));
        await tester.pump(const Duration(milliseconds: 16));
      }
      expect(argumentsOf('dragTab'), title);
      await tester.runAsync(() async {
        await drag.up();
        for (
          var i = 0;
          i < 100 && calls.every((call) => call.$1 != until);
          i++
        ) {
          await Future<void>.delayed(const Duration(milliseconds: 20));
        }
      });
      await tester.pumpAndSettle();
    }

    await _pump(tester);
    expect(find.byType(TabStrip), findsNothing);
    // With a second window, there has to be something to drag.
    await receive('others', [
      {'id': 7, 'title': 'Other file'},
    ]);
    await tester.pumpAndSettle();
    expect(find.byType(TabStrip), findsOneWidget);

    // One arrives, first only as a place in front of the others.
    final before = tester.getTopLeft(_chip('Demo')).dx;
    await receive('tabOver', 20.0);
    await tester.pumpAndSettle();
    expect(tester.getTopLeft(_chip('Demo')).dx, greaterThan(before));
    await _shoot(tester, 'tabs-landing');
    final hasIt = await tester.runAsync(
      () async =>
          receive('takeTab', {'tab': await const TabPack().write(), 'x': 20.0}),
    );
    await tester.pumpAndSettle();
    expect(hasIt, isTrue);
    expect(_chip('On this device'), findsOneWidget);
    expect(
      tester.getTopLeft(_chip('On this device')).dx,
      lessThan(tester.getTopLeft(_chip('Demo')).dx),
    );

    // Let go of nowhere, it gets a window of its own.
    isOver = false;
    await dragOut('Demo', until: 'newWindow');
    expect(argumentsOf('giveTab'), isNull);
    expect(_chip('Demo'), findsOneWidget);

    isOver = true;
    await dragOut('Demo', until: 'giveTab');
    final given = argumentsOf('giveTab')! as Map;
    expect(given.containsKey('to'), isFalse);
    final pack = await tester.runAsync(
      () => TabPack.take(given['tab']! as String),
    );
    expect(pack!.title, 'Demo');
    expect(_chip('Demo'), findsNothing);
    expect(argumentsOf('leave'), isNull);
    expect(calls.map((call) => call.$1), isNot(contains('leave')));

    // The menu knows the other window by its name. With its last tab, this one
    // closes.
    calls.clear();
    await tester.tap(
      _chip('On this device'),
      buttons: kSecondaryButton,
      kind: PointerDeviceKind.mouse,
    );
    await tester.pumpAndSettle();
    await tester.tap(find.text('Move tab to another window'));
    await tester.pumpAndSettle();
    await tester.runAsync(() async {
      await tester.tap(find.text('Other file'));
      for (
        var i = 0;
        i < 100 && calls.every((call) => call.$1 != 'leave');
        i++
      ) {
        await Future<void>.delayed(const Duration(milliseconds: 20));
      }
    });
    await tester.pumpAndSettle();
    expect((argumentsOf('giveTab')! as Map)['to'], 7);
    expect(calls.map((call) => call.$1), contains('leave'));
  }, variant: TargetPlatformVariant.only(TargetPlatform.macOS));

  testWidgets('every file has its own tab with its history', (tester) async {
    final controller = await _pump(tester);
    // As long as there is only one, everything looks like before.
    expect(find.byType(TabStrip), findsNothing);
    final top = tester.getTopLeft(find.byType(EditorViewport)).dy;
    controller.addPage();
    await tester.pumpAndSettle();
    final pages = controller.document!.pages.length;

    await _choose(tester, 'File', 'New File');
    expect(find.byType(TabStrip), findsOneWidget);
    expect(_chip('Demo'), findsOneWidget);
    expect(_chip('New File'), findsOneWidget);
    // Nothing was asked and nothing is lost.
    expect(controller.document!.name, 'Demo');
    expect(controller.isDirty, isTrue);
    final other = tester
        .widget<EditorViewport>(find.byType(EditorViewport))
        .controller;
    expect(identical(other, controller), isFalse);
    expect(other.document!.name, 'New File');
    // The bar has its own room.
    expect(
      tester.getTopLeft(find.byType(EditorViewport)).dy,
      top + TabStrip.height,
    );
    await _shoot(tester, 'tabs');

    // Keys only reach the tab in front.
    await tester.sendKeyEvent(LogicalKeyboardKey.keyB);
    expect(other.tool.name, 'board');
    expect(controller.tool.name, 'select');
    await tester.sendKeyEvent(LogicalKeyboardKey.keyV);

    await tester.tap(_chip('Demo'));
    await tester.pumpAndSettle();
    expect(
      tester.widget<EditorViewport>(find.byType(EditorViewport)).controller,
      controller,
    );
    await tester.sendKeyDownEvent(LogicalKeyboardKey.controlLeft);
    await tester.sendKeyEvent(LogicalKeyboardKey.keyZ);
    await tester.sendKeyUpEvent(LogicalKeyboardKey.controlLeft);
    await tester.pumpAndSettle();
    expect(controller.document!.pages, hasLength(pages - 1));
    expect(controller.isDirty, isFalse);
  }, variant: _onLinux);

  testWidgets('opens, changes and closes with the keys of a browser', (
    tester,
  ) async {
    final controller = await _pump(tester);
    Future<void> press(LogicalKeyboardKey key, {bool back = false}) async {
      await tester.sendKeyDownEvent(LogicalKeyboardKey.controlLeft);
      if (back) await tester.sendKeyDownEvent(LogicalKeyboardKey.shiftLeft);
      await tester.sendKeyEvent(key);
      if (back) await tester.sendKeyUpEvent(LogicalKeyboardKey.shiftLeft);
      await tester.sendKeyUpEvent(LogicalKeyboardKey.controlLeft);
      await tester.pumpAndSettle();
    }

    // With a selection, Tab alone goes to the next layer.
    controller.select([controller.page!.root.children.first]);
    final selection = controller.selection;
    await press(LogicalKeyboardKey.keyT);
    expect(_chip('On this device'), findsOneWidget);
    expect(find.byType(EditorViewport), findsNothing);
    await press(LogicalKeyboardKey.tab);
    expect(find.byType(EditorViewport), findsOneWidget);
    expect(controller.selection, selection);
    await press(LogicalKeyboardKey.tab, back: true);
    expect(find.byType(EditorViewport), findsNothing);
    await press(LogicalKeyboardKey.keyW);
    expect(find.byType(TabStrip), findsNothing);
    expect(find.byType(EditorViewport), findsOneWidget);
    // The last one stays.
    await press(LogicalKeyboardKey.keyW);
    expect(controller.document, isNotNull);
  }, variant: _onLinux);

  testWidgets('the last tab closes the window if it is not the only one', (
    tester,
  ) async {
    final calls = <String>[];
    final messenger =
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    messenger.setMockMethodCallHandler(DesktopWindow.channel, (call) async {
      calls.add(call.method);
      return call.method == 'ready' ? const <Object?>[] : null;
    });
    addTearDown(
      () => messenger.setMockMethodCallHandler(DesktopWindow.channel, null),
    );
    final controller = await _pump(tester);
    expect(calls, isNot(contains('closeSpare')));
    await tester.sendKeyDownEvent(LogicalKeyboardKey.metaLeft);
    await tester.sendKeyEvent(LogicalKeyboardKey.keyW);
    await tester.sendKeyUpEvent(LogicalKeyboardKey.metaLeft);
    await tester.pumpAndSettle();
    // The launcher decides whether there is another one.
    expect(calls, contains('closeSpare'));
    expect(controller.document, isNotNull);

    // The menu only offers it if there is.
    calls.clear();
    addTearDown(() => DesktopWindow.others.value = const []);
    DesktopWindow.others.value = const [(id: 7, title: 'Other')];
    await tester.pumpAndSettle();
    await _choose(tester, 'File', 'Close tab');
    expect(calls, contains('closeSpare'));
  }, variant: TargetPlatformVariant.only(TargetPlatform.macOS));

  testWidgets('closing asks about unsaved changes in the tab itself', (
    tester,
  ) async {
    final controller = await _pump(tester);
    controller.addPage();
    await _choose(tester, 'File', 'New File');
    Future<void> close(String title) async {
      final chip = _chip(title);
      final mouse = await tester.createGesture(kind: PointerDeviceKind.mouse);
      await mouse.addPointer(location: tester.getCenter(chip));
      await tester.pumpAndSettle();
      await tester.tap(
        find.descendant(of: chip, matching: _button('Close tab')),
      );
      await mouse.removePointer();
      await tester.pumpAndSettle();
    }

    await close('Demo');
    expect(find.text('SAVE CHANGES?'), findsOneWidget);
    // It came to the front for that. The question only covers this tab.
    expect(find.byType(TabStrip), findsOneWidget);
    await tester.tap(_chip('New File'));
    await tester.pumpAndSettle();
    expect(find.text('SAVE CHANGES?'), findsNothing);
    await tester.tap(_chip('Demo'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('CANCEL'));
    await tester.pumpAndSettle();
    expect(find.byType(TabStrip), findsOneWidget);

    await close('Demo');
    await tester.tap(find.text('DISCARD'));
    await tester.pumpAndSettle();
    expect(find.byType(TabStrip), findsNothing);
    expect(
      tester
          .widget<EditorViewport>(find.byType(EditorViewport))
          .controller
          .document!
          .name,
      'New File',
    );
  }, variant: _onLinux);

  testWidgets('drag a tab to another place', (tester) async {
    await _pump(tester);
    await _choose(tester, 'File', 'New File');
    double left(String title) => tester.getTopLeft(_chip(title)).dx;
    expect(left('Demo'), lessThan(left('New File')));
    final drag = await tester.startGesture(
      tester.getCenter(_chip('Demo')),
      kind: PointerDeviceKind.mouse,
    );
    for (var i = 0; i < 8; i++) {
      await drag.moveBy(const Offset(25, 0));
      await tester.pump(const Duration(milliseconds: 16));
    }
    await drag.up();
    await tester.pumpAndSettle();
    expect(left('Demo'), greaterThan(left('New File')));
  }, variant: _onLinux);

  testWidgets('the viewer has one tab per file', (tester) async {
    final controller = await _pump(tester);
    PrototypeViewer viewer() =>
        tester.widget<PrototypeViewer>(find.byType(PrototypeViewer));
    await tester.tap(_button('View mode (G V)'));
    await tester.pumpAndSettle();
    expect(viewer().controller.page!.id, controller.page!.id);
    await _shoot(tester, 'tabs-viewer');
    expect(_chip('Demo'), findsNWidgets(2));

    await tester.tap(_chip('Demo').first);
    await tester.pumpAndSettle();
    expect(find.byType(PrototypeViewer), findsNothing);
    controller
      ..selectPage(1)
      ..renamePage(1, 'Second');
    await tester.pumpAndSettle();
    await tester.tap(_button('View mode (G V)'));
    await tester.pumpAndSettle();
    // The same tab with the current state.
    expect(_chip('Demo'), findsNWidgets(2));
    expect(viewer().controller.page!.name, 'Second');
    // It is a copy, only the file itself has to be saved.
    await tester.sendKeyEvent(LogicalKeyboardKey.escape);
    await tester.pumpAndSettle();
    expect(find.byType(TabStrip), findsNothing);
    expect(controller.isDirty, isTrue);
  }, variant: _onLinux);
}

final _onLinux = TargetPlatformVariant.only(TargetPlatform.linux);

const _frame = Key('Image');

Finder _chip(String title) => find.descendant(
  of: find.byType(TabStrip),
  matching: find.ancestor(
    of: find.text(title),
    matching: find.byType(DragTarget<EditorTab>),
  ),
);

Finder _button(String label) =>
    find.byWidgetPredicate((w) => w is PpIconButton && w.label == label);

Future<void> _choose(WidgetTester tester, String group, String entry) async {
  await tester.tap(_button('Main menu'));
  await tester.pumpAndSettle();
  await tester.tap(find.text(group));
  await tester.pumpAndSettle();
  await tester.tap(find.text(entry).last);
  await tester.pumpAndSettle();
}

Future<void> _shoot(WidgetTester tester, String name) async {
  final box = tester.renderObject<RenderRepaintBoundary>(find.byKey(_frame));
  await tester.runAsync(() async {
    final image = await box.toImage();
    final bytes = await image.toByteData(format: ui.ImageByteFormat.png);
    image.dispose();
    File('build/shots/$name.png')
      ..createSync(recursive: true)
      ..writeAsBytesSync(bytes!.buffer.asUint8List());
  });
}

Future<EditorController> _pump(WidgetTester tester) async {
  tester.view
    ..physicalSize = const Size(1440, 900)
    ..devicePixelRatio = 1;
  addTearDown(tester.view.reset);
  await tester.runAsync(loadFonts);
  final controller = EditorController()
    ..open(PenpotPackage.decode(File('assets/demo.penpot').readAsBytesSync()));
  addTearDown(controller.dispose);
  await tester.pumpWidget(
    RepaintBoundary(
      key: _frame,
      child: EditorApp(controller: controller),
    ),
  );
  await tester.pumpAndSettle();
  return controller;
}
