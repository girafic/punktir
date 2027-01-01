import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter/gestures.dart';
import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:punktir/editor/editor_controller.dart';
import 'package:punktir/format/penpot_package.dart';
import 'package:punktir/main.dart';
import 'package:punktir/model/shape.dart';
import 'package:punktir/platform/desktop_window.dart';
import 'package:punktir/platform/documents.dart';
import 'package:punktir/platform/file_gateway.dart';
import 'package:punktir/platform/held_keys.dart';
import 'package:punktir/platform/recent_files.dart';
import 'package:punktir/platform/settings.dart';
import 'package:punktir/render/camera.dart';
import 'package:punktir/ui/above_keyboard.dart';
import 'package:punktir/ui/controls.dart';
import 'package:punktir/ui/design_panel.dart';
import 'package:punktir/ui/kept_tabs.dart';
import 'package:punktir/ui/layers_panel.dart';
import 'package:punktir/ui/tab_host.dart';
import 'package:punktir/ui/tab_pack.dart';
import 'package:punktir/ui/theme.dart';
import 'package:punktir/ui/touch_bar.dart';
import 'package:punktir/ui/viewport.dart';

final _onPad = TargetPlatformVariant.only(TargetPlatform.iOS);

final _demo = File('assets/demo.penpot').readAsBytesSync();

/// The iPad with 11 inches, lying on its side.
const _pad = Size(1210, 834);

Finder _button(String label) => find.descendant(
  of: find.byType(TouchBar),
  matching: find.bySemanticsLabel(label),
);

void main() {
  late EditorController controller;
  late AppSettings settings;

  setUp(() {
    controller = EditorController()..open(PenpotPackage.decode(_demo));
    settings = AppSettings();
  });
  tearDown(() {
    HeldKeys.instance.release();
    controller.dispose();
    settings.dispose();
  });

  Future<void> start(WidgetTester tester, {Size size = _pad}) async {
    tester.view
      ..physicalSize = size
      ..devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    final messenger = tester.binding.defaultBinaryMessenger;
    messenger.setMockMethodCallHandler(Documents.channel, (_) async => null);
    addTearDown(
      () => messenger.setMockMethodCallHandler(Documents.channel, null),
    );
    await tester.pumpWidget(
      EditorApp(controller: controller, settings: settings),
    );
    await tester.pumpAndSettle();
  }

  String idOf(String name) => controller.page!.objects.values
      .firstWhere((shape) => shape.name == name)
      .id;

  Offset middleOf(WidgetTester tester, String name) =>
      tester.getTopLeft(find.byType(EditorViewport)) +
      controller.camera.value.toScreen(
        controller.page![idOf(name)]!.bounds.center,
      );

  Future<void> tap(WidgetTester tester, Finder finder) async {
    await tester.tap(finder);
    await tester.pumpAndSettle();
  }

  /// Taps the canvas with this many fingers at once.
  Future<void> tapWith(WidgetTester tester, int count, Offset at) async {
    final fingers = [
      for (var i = 0; i < count; i++)
        await tester.startGesture(at + Offset(40.0 * i, 0), pointer: 20 + i),
    ];
    for (final finger in fingers) {
      await finger.up();
    }
    await tester.pumpAndSettle();
  }

  testWidgets('the touch bar holds the keys', (tester) async {
    await start(tester);
    controller.select([idOf('Fills')]);
    await tester.pumpAndSettle();
    final shift = _button('Shift: held until tapped again');
    expect(shift, findsOneWidget);
    expect(_button('Option: held until tapped again'), findsOneWidget);
    expect(_button('Command: held until tapped again'), findsOneWidget);

    await tester.tapAt(middleOf(tester, 'Corner radii'));
    await tester.pumpAndSettle();
    expect(controller.selection, {idOf('Corner radii')});
    await tap(tester, shift);
    expect(HeldKeys.instance.isShiftPressed, isTrue);
    await tester.tapAt(middleOf(tester, 'Star'));
    await tester.pump(const Duration(milliseconds: 400));
    expect(controller.selection, {idOf('Corner radii'), idOf('Star')});
    // A second time takes it out again, but only when the finger is gone.
    final finger = await tester.startGesture(middleOf(tester, 'Star'));
    expect(controller.selection, hasLength(2));
    await finger.up();
    await tester.pumpAndSettle();
    expect(controller.selection, {idOf('Corner radii')});
    await tap(tester, shift);
    expect(HeldKeys.instance.isShiftPressed, isFalse);

    // Nothing stays held when the bar goes.
    await tap(tester, shift);
    controller.close();
    await tester.pumpAndSettle();
    expect(find.byType(TouchBar), findsNothing);
    expect(HeldKeys.instance.isShiftPressed, isFalse);
  }, variant: _onPad);

  testWidgets('a dragged rectangle adds with Shift and takes away with Cmd', (
    tester,
  ) async {
    await start(tester);
    // Enough room around the boards to begin beside them.
    controller.camera.value = const Camera(pan: Offset(150, 160), zoom: 0.25);
    await tester.pumpAndSettle();
    final origin = tester.getTopLeft(find.byType(EditorViewport));
    Offset at(Offset point) => origin + controller.camera.value.toScreen(point);
    final fills = controller.page![idOf('Fills')]!.bounds;
    final strokes = controller.page![idOf('Strokes')]!.bounds;
    Future<void> drag(Offset from, Offset to) async {
      await tester.dragFrom(at(from), at(to) - at(from));
      await tester.pumpAndSettle();
    }

    await drag(const Offset(-80, -80), fills.bottomRight + const Offset(9, 9));
    expect(controller.selection, {idOf('Fills')});
    HeldKeys.instance.toggle(HeldKey.shift);
    // Not from a corner beside the selection, a finger rotates it there.
    await drag(
      strokes.bottomRight + const Offset(60, 60),
      strokes.topLeft - const Offset(12, 12),
    );
    expect(controller.selection, {idOf('Fills'), idOf('Strokes')});
    HeldKeys.instance.toggle(HeldKey.command);
    await drag(const Offset(-240, -240), fills.bottomRight);
    expect(controller.selection, {idOf('Strokes')});
  }, variant: _onPad);

  testWidgets('undo, redo and delete, also with fingers', (tester) async {
    await start(tester);
    final id = idOf('Corner radii');
    expect(_button('Delete'), findsNothing);
    controller.select([id]);
    await tester.pumpAndSettle();
    await tap(tester, _button('Delete'));
    expect(controller.page![id], isNull);
    await tap(tester, _button('Undo'));
    expect(controller.page![id], isNotNull);
    await tap(tester, _button('Redo'));
    expect(controller.page![id], isNull);

    controller.select([idOf('Star')]);
    await tester.pumpAndSettle();
    final empty =
        tester.getTopLeft(find.byType(EditorViewport)) + const Offset(120, 110);
    await tapWith(tester, 2, empty);
    expect(controller.page![id], isNotNull);
    await tapWith(tester, 3, empty);
    expect(controller.page![id], isNull);
    // Two fingers that move only move the canvas.
    final before = controller.camera.value;
    final first = await tester.startGesture(empty, pointer: 30);
    final second = await tester.startGesture(
      empty + const Offset(60, 0),
      pointer: 31,
    );
    await first.moveBy(const Offset(0, 40));
    await second.moveBy(const Offset(0, 40));
    await first.up();
    await second.up();
    await tester.pumpAndSettle();
    expect(controller.page![id], isNull);
    expect(controller.camera.value, isNot(before));
  }, variant: _onPad);

  testWidgets('what the first finger hit does not count with a second one', (
    tester,
  ) async {
    await start(tester);
    controller.select([idOf('Strokes')]);
    await tester.pumpAndSettle();
    final at = middleOf(tester, 'Corner radii');
    final first = await tester.startGesture(at, pointer: 40);
    expect(controller.selection, {idOf('Corner radii')});
    final second = await tester.startGesture(
      at + const Offset(30, 0),
      pointer: 41,
    );
    expect(controller.selection, {idOf('Strokes')});
    await first.up();
    await second.up();
    await tester.pumpAndSettle();
  }, variant: _onPad);

  testWidgets('a tapped guide can be deleted', (tester) async {
    await start(tester);
    controller.guides
      ..create(const Offset(300, -60), vertical: true)
      ..drop(keep: true);
    await tester.pumpAndSettle();
    final guide = controller.guides.visible.single;
    final at =
        tester.getTopLeft(find.byType(EditorViewport)) +
        Offset(controller.camera.value.toScreen(const Offset(300, 0)).dx, 620);
    await tester.tapAt(at);
    await tester.pumpAndSettle();
    expect(controller.guides.hovered.value, guide.id);
    await tap(tester, _button('Delete'));
    expect(controller.guides.visible, isEmpty);
    expect(_button('Delete'), findsNothing);
  }, variant: _onPad);

  testWidgets('after a pen, a finger moves the canvas', (tester) async {
    await start(tester);
    const pen = 'Only the pen draws, a finger moves the canvas';
    expect(_button(pen), findsNothing);
    final at = middleOf(tester, 'Corner radii');
    await tester.tapAt(at, kind: PointerDeviceKind.stylus);
    await tester.pumpAndSettle();
    expect(controller.selection, {idOf('Corner radii')});
    expect(settings.penSeen, isTrue);
    expect(_button(pen), findsOneWidget);

    final before = controller.camera.value;
    await tester.dragFrom(at, const Offset(50, 60));
    await tester.pumpAndSettle();
    expect(controller.camera.value, isNot(before));
    expect(controller.canUndo, isFalse);

    await tap(tester, _button(pen));
    expect(settings.fingersPan, isFalse);
    await tester.dragFrom(
      middleOf(tester, 'Corner radii'),
      const Offset(50, 60),
    );
    await tester.pumpAndSettle();
    expect(controller.canUndo, isTrue);
  }, variant: _onPad);

  testWidgets('a finger puts the touch bar elsewhere and turns it', (
    tester,
  ) async {
    await start(tester);
    final bar = find.descendant(
      of: find.byType(TouchBar),
      matching: find.byType(Flex),
    );
    final canvas = tester.getRect(find.byType(EditorViewport));
    expect(tester.getRect(bar).bottom, lessThan(canvas.bottom));
    expect(tester.getRect(bar).height, lessThan(60));

    // From a button too, that does nothing then.
    await tester.drag(_button('Turn the bar'), const Offset(-160, -300));
    await tester.pumpAndSettle();
    expect(settings.touchBarUpright, isFalse);
    final place = settings.touchBarPlace!;
    final moved = tester.getRect(bar);
    expect(moved.center.dx, closeTo(place.dx * _pad.width, 1));
    expect(moved.center.dy, closeTo(place.dy * _pad.height, 1));
    expect(moved.center.dy, lessThan(canvas.bottom - 250));

    await tap(tester, _button('Turn the bar'));
    expect(settings.touchBarUpright, isTrue);
    final upright = tester.getRect(bar);
    expect(upright.height, greaterThan(upright.width * 4));
    expect((upright.center - moved.center).distance, lessThan(2));

    // Never beyond the edge.
    await tester.drag(_button('Turn the bar'), const Offset(2000, 2000));
    await tester.pumpAndSettle();
    final corner = tester.getRect(bar);
    expect(corner.right, lessThanOrEqualTo(_pad.width));
    expect(corner.bottom, lessThanOrEqualTo(_pad.height));
  }, variant: _onPad);

  testWidgets('it makes room for the menu of the canvas', (tester) async {
    await start(tester);
    controller.select([idOf('Fills')]);
    await tester.pumpAndSettle();
    await tap(tester, _button('Shift: held until tapped again'));
    await tester.longPressAt(middleOf(tester, 'Corner radii'));
    await tester.pumpAndSettle();
    final delete = find.text('Delete');
    expect(delete, findsOneWidget);
    expect(find.byType(TouchBar), findsNothing);
    await tap(tester, delete);
    expect(find.byType(TouchBar), findsOneWidget);
    expect(HeldKeys.instance.isShiftPressed, isTrue, reason: 'still held');
  }, variant: _onPad);

  testWidgets('in a narrow window it opens the sidebars', (tester) async {
    await start(tester, size: const Size(834, 1210));
    expect(find.byType(DesignPanel), findsOneWidget);
    await tap(tester, _button('Layers'));
    expect(find.byType(LayersList), findsOneWidget);
    expect(find.byType(DesignPanel), findsNothing);
    await tap(tester, _button('Layers'));
    expect(find.byType(LayersList), findsNothing);
    await tap(tester, _button('Design'));
    expect(find.byType(DesignPanel), findsOneWidget);
    await tap(tester, _button('Show or hide the panels'));
    expect(find.byType(DesignPanel), findsNothing);
    expect(find.byType(TouchBar), findsOneWidget);
  }, variant: _onPad);

  testWidgets('what is being typed stays above the keyboard', (tester) async {
    await start(tester);
    controller.select([idOf('Corner radii')]);
    await tester.pumpAndSettle();
    final field = find.descendant(
      of: find.byType(DesignPanel),
      matching: find.byType(EditableText),
    );
    double bottomOf(Finder finder) => tester.getRect(finder).bottom;
    const keyboard = 420.0;
    const visible = 834 - keyboard;
    final last = field.last;
    expect(bottomOf(last), greaterThan(visible));

    await tester.tap(last);
    tester.view.viewInsets = const FakeViewPadding(bottom: keyboard);
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 200));
    await tester.pumpAndSettle();
    expect(bottomOf(last), lessThan(visible));
    expect(
      tester
          .getRect(
            find
                .descendant(
                  of: find.byType(TouchBar),
                  matching: find.byType(FittedBox),
                )
                .first,
          )
          .bottom,
      lessThanOrEqualTo(visible),
    );

    // Afterwards everything is back in its place.
    tester.view.viewInsets = FakeViewPadding.zero;
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 200));
    await tester.pumpAndSettle();
    expect(tester.getTopLeft(find.byType(AboveKeyboard)), Offset.zero);
    expect(bottomOf(last), greaterThan(visible));
  }, variant: _onPad);

  testWidgets('the Tab key on the screen leads to the next field', (
    tester,
  ) async {
    await start(tester);
    controller.select([idOf('Corner radii')]);
    await tester.pumpAndSettle();
    final fields = find.descendant(
      of: find.byType(DesignPanel),
      matching: find.byType(PpTextField),
    );
    bool hasFocus(Finder field) => tester
        .widget<EditableText>(
          find.descendant(of: field, matching: find.byType(EditableText)),
        )
        .focusNode
        .hasFocus;
    await tester.tap(fields.at(1));
    await tester.pumpAndSettle();
    expect(hasFocus(fields.at(1)), isTrue);
    final width = controller.selectedShapes.single.selrect.width;
    tester.testTextInput.updateEditingValue(
      const TextEditingValue(
        text: '\t',
        selection: TextSelection.collapsed(offset: 1),
      ),
    );
    await tester.pumpAndSettle();
    expect(hasFocus(fields.at(1)), isFalse);
    expect(controller.selectedShapes.single.selrect.width, width);
  }, variant: _onPad);

  group('files of tablets', () {
    late Map<String, Uint8List> files;
    late List<MethodCall> calls;
    late RecentFiles recent;
    late Directory folder;
    String? saveTo;
    List<String> picked = const [];

    setUp(() {
      debugDefaultTargetPlatformOverride = TargetPlatform.iOS;
      folder = Directory.systemTemp.createTempSync('pp-touch-');
      files = {'/cloud/Work/Home.penpot': _demo};
      calls = [];
      saveTo = null;
      picked = const [];
      recent = RecentFiles(
        file: () async => File('${folder.path}/recent.json'),
      );
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(Documents.channel, (call) async {
            calls.add(call);
            final values = call.arguments;
            switch (call.method) {
              case 'pick':
                return picked;
              case 'read':
                return files[values] ??
                    (throw PlatformException(code: 'gone', message: 'Gone'));
              case 'write':
                files['${(values as Map)['path']}'] =
                    values['bytes'] as Uint8List;
              case 'save':
                if (saveTo case final to?) {
                  files[to] = (values as Map)['bytes'] as Uint8List;
                }
                return saveTo;
              case 'share':
                return true;
              case 'permit':
                return utf8.encode('$values');
              case 'usePermit':
                return utf8.decode(values as Uint8List);
            }
            return null;
          });
    });
    tearDown(() {
      debugDefaultTargetPlatformOverride = null;
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(Documents.channel, null);
      recent.dispose();
      folder.deleteSync(recursive: true);
    });

    test('are opened and saved where they are', () async {
      picked = ['/cloud/Work/Home.penpot'];
      final file = (await FileGateway.open())!;
      expect(file.name, 'Home.penpot');
      expect(file.path, '/cloud/Work/Home.penpot');
      expect(file.bytes, _demo);
      await FileGateway.write(file.path!, Uint8List(3));
      expect(files[file.path], hasLength(3));
      expect(FileGateway.shown(file.path!), 'Home.penpot');

      picked = const [];
      expect(await FileGateway.open(), isNull);
      await expectLater(
        FileGateway.openAt('/cloud/gone.penpot'),
        throwsA(isA<PathNotFoundException>()),
      );
    });

    test('new ones ask for a place, exports go to other apps', () async {
      expect(await FileGateway.save('New', Uint8List(2)), isNull);
      saveTo = '/cloud/New.penpot';
      expect(await FileGateway.save('New', Uint8List(2)), saveTo);
      expect(
        await FileGateway.save('Logo', Uint8List(2), kind: FileKind.png),
        'Logo.png',
      );
      expect(
        [for (final call in calls) call.method],
        ['save', 'save', 'share'],
      );
    });

    test('on Android, their address ends in the name', () async {
      debugDefaultTargetPlatformOverride = TargetPlatform.android;
      const work = 'content://files/document/33#/Work/Home.penpot';
      const other = 'content://files/document/primary%3AHome.penpot#';
      files[work] = _demo;
      picked = [work];
      final file = (await FileGateway.open())!;
      expect(file.name, 'Home.penpot');
      expect(file.path, work);
      expect(FileGateway.keepsPlaces, isTrue);

      // The system asks for the location of exports too.
      saveTo = 'content://files/document/34#/Work/Logo.png';
      final saved = await FileGateway.save(
        'Logo',
        Uint8List(2),
        kind: FileKind.png,
      );
      expect(FileGateway.shown(saved!), 'Logo.png');
      expect([for (final call in calls) call.method], ['pick', 'read', 'save']);

      await recent.add(work);
      expect(recent.labelOf(work), 'Home.penpot');
      await recent.add('$other/Home.penpot');
      expect(recent.labelOf(work), 'Home.penpot – Work');
      expect(recent.labelOf('$other/Home.penpot'), 'Home.penpot');
    });

    test('can still be reached after a restart', () async {
      await recent.add('/cloud/Work/Home.penpot');
      final next = RecentFiles(
        file: () async => File('${folder.path}/recent.json'),
      );
      await next.load();
      expect(next.paths, ['/cloud/Work/Home.penpot']);
      expect(await next.locate(next.paths.single), '/cloud/Work/Home.penpot');
      expect(calls.last.method, 'usePermit');
      next.dispose();
    });
  });

  test('unsaved work is there again after a restart', () async {
    final folder = Directory.systemTemp.createTempSync('pp-kept-');
    addTearDown(() => folder.deleteSync(recursive: true));
    final kept = KeptTabs(folder: () async => folder);
    expect(await kept.read(), isEmpty);
    await kept.keep([
      TabPack(title: 'One', bytes: _demo, isEdited: true),
      const TabPack(title: 'Two', path: '/x/two.penpot', isEdited: true),
    ]);
    final next = KeptTabs(folder: () async => folder);
    final packs = await next.read();
    expect([for (final pack in packs) pack.title], ['One', 'Two']);
    expect(packs.first.bytes, _demo);
    expect(packs.last.path, '/x/two.penpot');
    expect(await next.read(), hasLength(2));
    await next.keep(const []);
    expect(await next.read(), isEmpty);
    expect(folder.listSync(), isEmpty);
  });

  test('what a closed window has left behind goes to the next one', () async {
    final folder = Directory.systemTemp.createTempSync('pp-kept-');
    addTearDown(() => folder.deleteSync(recursive: true));
    KeptTabs window(String name, Set<String> known) =>
        KeptTabs(window: name, known: known, folder: () async => folder);
    Future<List<String?>> titles(KeptTabs kept) async => [
      for (final pack in await kept.read()) pack.title,
    ];
    final a = window('A', {'A', 'B'});
    await a.keep([const TabPack(title: 'One', isEdited: true)]);
    final b = window('B', {'A', 'B'});
    await b.keep([const TabPack(title: 'Two', isEdited: true)]);
    // Both can come back, so each one keeps its own.
    expect(await titles(window('A', {'A', 'B'})), ['One']);
    expect(await titles(window('B', {'A', 'B'})), ['Two']);

    // B is gone for good. Only one of the others gets its tab.
    final next = window('A', {'A', 'C'});
    expect(await titles(next), ['One', 'Two']);
    expect(await titles(window('C', {'A', 'C'})), isEmpty);
    // Still there if the app ends right away.
    expect(await titles(window('A', {'A', 'C'})), ['One', 'Two']);
    await next.keep([const TabPack(title: 'One', isEdited: true)]);
    expect(await titles(window('A', {'A', 'C'})), ['One']);
  });

  group('several windows', () {
    final calls = <MethodCall>[];

    Future<void> send(WidgetTester tester, String method, Object? arguments) =>
        tester.binding.defaultBinaryMessenger.handlePlatformMessage(
          DesktopWindow.channel.name,
          DesktopWindow.channel.codec.encodeMethodCall(
            MethodCall(method, arguments),
          ),
          (_) {},
        );

    Future<void> receive(
      WidgetTester tester,
      String method,
      Object? arguments,
    ) async {
      await send(tester, method, arguments);
      await tester.pumpAndSettle();
    }

    Future<void> open(WidgetTester tester) async {
      calls.clear();
      final messenger = tester.binding.defaultBinaryMessenger
        ..setMockMethodCallHandler(DesktopWindow.channel, (call) async {
          calls.add(call);
          return call.method == 'newWindow' ? true : null;
        });
      addTearDown(() {
        messenger.setMockMethodCallHandler(DesktopWindow.channel, null);
        DesktopWindow.others.value = const [];
      });
      await start(tester);
      // The recent files are read first, and that takes real time.
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 200)),
      );
      await tester.pump(const Duration(milliseconds: 200));
      await tester.pumpAndSettle();
    }

    List<Map<Object?, Object?>> menus() => [
      for (final menu
          in calls.lastWhere((call) => call.method == 'menus').arguments
              as List<Object?>)
        menu! as Map<Object?, Object?>,
    ];

    /// The entry [label] in the menu [menu] of the menu bar.
    Map<Object?, Object?> entry(String menu, String label) =>
        (menus().firstWhere((m) => m['label'] == menu)['items']!
                as List<Object?>)
            .cast<Map<Object?, Object?>>()
            .firstWhere((entry) => entry['label'] == label);

    testWidgets('the menu bar has the same menus as on the Mac', (
      tester,
    ) async {
      await open(tester);
      expect(
        [for (final menu in menus()) menu['label']],
        [
          ...[kAppName, 'File', 'Edit', 'Object', 'Text', 'View', 'Plugins'],
          ...['Window', 'Help'],
        ],
      );
      expect(
        [menus().first['kind'], menus()[7]['kind'], menus().last['kind']],
        ['app', 'window', 'help'],
      );
      final all = entry('Edit', 'Select all');
      expect((all['key'], all['shift'], all['alt']), ('A', false, false));
      expect(entry('Edit', 'Undo')['on'], isFalse);

      await receive(tester, 'menu', all['id']);
      expect(controller.selection, isNotEmpty);
      controller.select(const []);
      await tester.pumpAndSettle();

      // The key has been here already.
      await tester.sendKeyDownEvent(LogicalKeyboardKey.keyA);
      await receive(tester, 'menu', all['id']);
      expect(controller.selection, isEmpty);
      await tester.sendKeyUpEvent(LogicalKeyboardKey.keyA);
    }, variant: _onPad);

    testWidgets('a text gets its shortcuts before the menu bar', (
      tester,
    ) async {
      await open(tester);
      final text = controller.page!.objects.values.firstWhere(
        (shape) => shape.type == ShapeType.text,
      );
      controller.startTextEditing(text.id);
      await tester.pumpAndSettle();
      // Flutter only remembers a state for undo after a while.
      await tester.pump(const Duration(seconds: 1));
      final field = tester.state<EditableTextState>(
        find.byWidgetPredicate(
          (widget) => widget is EditableText && widget.focusNode.hasFocus,
        ),
      );
      final before = field.textEditingValue.text;
      field.userUpdateTextEditingValue(
        const TextEditingValue(
          text: 'Changed',
          selection: TextSelection.collapsed(offset: 7),
        ),
        SelectionChangedCause.keyboard,
      );
      await tester.pump(const Duration(seconds: 1));

      await tester.sendKeyDownEvent(LogicalKeyboardKey.metaLeft);
      await receive(tester, 'menu', entry('Edit', 'Undo')['id']);
      expect(field.textEditingValue.text, before);
      expect(controller.editingTextId, text.id);
      await receive(tester, 'menu', entry('Edit', 'Select all')['id']);
      expect(field.textEditingValue.selection.end, before.length);
      // The canvas has nothing for this one, so the menu does it.
      final tabs = find.byType(TabStrip);
      expect(tabs, findsNothing);
      await receive(tester, 'menu', entry('File', 'New tab')['id']);
      expect(tabs, findsOneWidget);
      await tester.sendKeyUpEvent(LogicalKeyboardKey.metaLeft);
      await tester.pump(const Duration(milliseconds: 200));
    }, variant: _onPad);

    testWidgets('a tab gets a window of its own', (tester) async {
      await open(tester);
      await receive(tester, 'menu', entry('File', 'New tab')['id']);
      expect(find.byType(TabStrip), findsOneWidget);
      await tester.pump(const Duration(milliseconds: 200));
      final move = entry('Window', 'Move tab to a new window')['id'];
      await tester.runAsync(() async {
        await send(tester, 'menu', move);
        for (var i = 0; i < 100; i++) {
          if (calls.any((call) => call.method == 'newWindow')) break;
          await Future<void>.delayed(const Duration(milliseconds: 20));
        }
      });
      await tester.pumpAndSettle();
      expect(find.byType(TabStrip), findsNothing);
      final folder =
          (calls.firstWhere((call) => call.method == 'newWindow').arguments
                  as Map<Object?, Object?>)['tab']!
              as String;
      expect(await tester.runAsync(() => TabPack.take(folder)), isA<TabPack>());
    }, variant: _onPad);

    testWidgets('closing the last tab closes the window', (tester) async {
      await open(tester);
      List<String> closed() => [
        for (final call in calls)
          if (call.method == 'leave') call.method,
      ];
      Future<void> close() async {
        await tester.sendKeyDownEvent(LogicalKeyboardKey.metaLeft);
        await tester.sendKeyEvent(LogicalKeyboardKey.keyW);
        await tester.sendKeyUpEvent(LogicalKeyboardKey.metaLeft);
        await tester.pumpAndSettle();
      }

      await close();
      expect(closed(), isEmpty, reason: 'it is the only one');
      await receive(tester, 'others', [
        {'id': 7, 'title': 'Other file'},
      ]);
      // Otherwise there would be nothing to drag it by.
      expect(find.byType(TabStrip), findsOneWidget);
      await close();
      expect(closed(), ['leave']);
      await tester.tapAt(const Offset(600, 500));
      await tester.pump(const Duration(seconds: 1));
      expect(calls.map((call) => call.method), contains('front'));
    }, variant: _onPad);

    Finder chip(String title) =>
        find.descendant(of: find.byType(TabStrip), matching: find.text(title));

    testWidgets('iPadOS drags the tabs', (tester) async {
      await open(tester);
      await receive(tester, 'menu', entry('File', 'New tab')['id']);
      await tester.pump(const Duration(milliseconds: 200));

      Map<Object?, Object?> bar() =>
          calls.lastWhere((call) => call.method == 'tabBar').arguments
              as Map<Object?, Object?>;
      List<Map<Object?, Object?>> tabs() =>
          (bar()['tabs']! as List<Object?>).cast();
      double left(String title) =>
          tabs().firstWhere((tab) => tab['title'] == title)['left']! as double;
      const other = 'On this device';
      expect([for (final tab in tabs()) tab['title']], ['Demo', other]);
      final strip = tester.getRect(find.byType(TabStrip));
      expect((bar()['top'], bar()['bottom']), (strip.top, strip.bottom));
      // The system finds a tab exactly where it is drawn.
      for (final tab in tabs()) {
        final text = tester.getRect(chip('${tab['title']}'));
        expect(tab['left'], lessThan(text.left));
        expect(tab['right'], greaterThan(text.right));
      }

      // Along the bar.
      double opacity(String title) => tester
          .widgetList<Opacity>(
            find.ancestor(of: chip(title), matching: find.byType(Opacity)),
          )
          .fold(1, (all, one) => all * one.opacity);
      await receive(tester, 'liftTab', 0);
      expect(opacity('Demo'), lessThan(0.5));
      await receive(tester, 'moveTab', left(other) + 10);
      expect(left(other), lessThan(left('Demo')));
      await receive(tester, 'endTab', null);
      expect(opacity('Demo'), 1);

      // Held without moving it.
      await receive(tester, 'liftTab', 1);
      await receive(tester, 'endTab', null);
      await receive(tester, 'tabMenu', {
        'x': left('Demo') + 20,
        'y': strip.center.dy,
      });
      expect(find.text('Move tab to a new window'), findsOneWidget);
      await tester.tapAt(const Offset(600, 500));
      await tester.pumpAndSettle();

      // Into another window, which only answers after the finger is gone.
      var hasIt = false;
      tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
        DesktopWindow.channel,
        (call) async {
          calls.add(call);
          return call.method == 'giveTab' ? hasIt : null;
        },
      );
      Future<Object?> give() async {
        await receive(tester, 'liftTab', 1);
        await receive(tester, 'endTab', null);
        final reply = await tester.runAsync(
          () => tester.binding.defaultBinaryMessenger.handlePlatformMessage(
            DesktopWindow.channel.name,
            DesktopWindow.channel.codec.encodeMethodCall(
              const MethodCall('sendTab', {'to': 7, 'x': 30.0}),
            ),
            null,
          ),
        );
        await tester.pumpAndSettle();
        return DesktopWindow.channel.codec.decodeEnvelope(reply!);
      }

      expect(await give(), isFalse);
      expect(chip('Demo'), findsOneWidget);
      hasIt = true;
      expect(await give(), isTrue);
      expect(find.byType(TabStrip), findsNothing);
      final given =
          calls.lastWhere((call) => call.method == 'giveTab').arguments
              as Map<Object?, Object?>;
      expect((given['to'], given['x']), (7, 30.0));
      final pack = await tester.runAsync(
        () => TabPack.take(given['tab']! as String),
      );
      expect(pack!.title, 'Demo');
      // Without a bar, there is nothing to lift.
      expect(
        calls.lastWhere((call) => call.method == 'tabBar').arguments,
        isNull,
      );
    }, variant: _onPad);

    testWidgets('a finger moves a tab along the bar on Android', (
      tester,
    ) async {
      await start(tester);
      await tester.sendKeyDownEvent(LogicalKeyboardKey.controlLeft);
      await tester.sendKeyEvent(LogicalKeyboardKey.keyT);
      await tester.sendKeyUpEvent(LogicalKeyboardKey.controlLeft);
      await tester.pumpAndSettle();
      final titles = [
        for (final text in tester.widgetList<Text>(
          find.descendant(
            of: find.byType(TabStrip),
            matching: find.byType(Text),
          ),
        ))
          text.data!,
      ];
      expect(titles, hasLength(2));
      double left(int index) => tester.getTopLeft(chip(titles[index])).dx;
      expect(left(0), lessThan(left(1)));

      final finger = await tester.startGesture(
        tester.getCenter(chip(titles.first)),
      );
      await tester.pump(const Duration(seconds: 1));
      await finger.moveTo(tester.getCenter(chip(titles.last)));
      await tester.pump();
      await finger.up();
      await tester.pumpAndSettle();
      expect(left(1), lessThan(left(0)));
      expect(find.text('Close tab'), findsNothing);

      await tester.longPress(chip(titles.first));
      await tester.pumpAndSettle();
      expect(find.text('Close tab'), findsOneWidget);
      await tester.tapAt(const Offset(600, 500));
      await tester.pumpAndSettle();
    }, variant: TargetPlatformVariant.only(TargetPlatform.android));
  });

  testWidgets('the window buttons of iPadOS get a strip of their own', (
    tester,
  ) async {
    await start(tester);
    addTearDown(() => Documents.buttonsAbove.value = 0);
    await tester.pumpAndSettle();
    final menu = find.bySemanticsLabel('Main menu');
    final before = tester.getTopLeft(menu);
    final messenger = tester.binding.defaultBinaryMessenger;
    // What was open last time is read first, and that takes real time.
    for (var i = 0; i < 50 && Documents.buttonsAbove.value == 0; i++) {
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 100)),
      );
      await tester.pump();
      await messenger.handlePlatformMessage(
        Documents.channel.name,
        Documents.channel.codec.encodeMethodCall(
          const MethodCall('buttons', 34.0),
        ),
        (_) {},
      );
    }
    await tester.pumpAndSettle();
    expect(tester.getTopLeft(menu), before + const Offset(0, 34));
  }, variant: _onPad);

  testWidgets('a window as wide as a phone keeps the canvas free', (
    tester,
  ) async {
    await start(tester, size: const Size(375, 700));
    final design = find.byType(DesignPanel);
    final layers = find.byType(LayersList);
    expect(design, findsNothing);
    expect(layers, findsNothing);
    controller.select([idOf('Corner radii')]);
    await tester.pumpAndSettle();
    expect(design, findsNothing);
    await tap(tester, _button('Design'));
    expect(design, findsOneWidget);
    await tap(tester, _button('Layers'));
    expect(design, findsNothing);
    expect(layers, findsOneWidget);
    await tap(tester, _button('Layers'));
    expect(design, findsNothing);
    expect(layers, findsNothing);
    await tap(tester, find.bySemanticsLabel('Show right sidebar'));
    expect(design, findsOneWidget);
    await tap(tester, find.bySemanticsLabel('Hide right sidebar'));
    expect(design, findsNothing);
    expect(layers, findsNothing);
  }, variant: _onPad);

  testWidgets('images come from the photos and from other apps', (
    tester,
  ) async {
    await start(tester);
    MethodCall? asked;
    final messenger = tester.binding.defaultBinaryMessenger
      ..setMockMethodCallHandler(Documents.channel, (call) async {
        if (call.method != 'images') return null;
        asked = call;
        return ['test/svg/paths.png'];
      });
    Future<void> settle(int count) async {
      for (var i = 0; i < 100; i++) {
        if (controller.page!.objects.length > count) break;
        await tester.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 20)),
        );
        await tester.pump(const Duration(milliseconds: 20));
      }
      expect(controller.page!.objects, hasLength(count + 1));
      await tester.pumpAndSettle();
    }

    final count = controller.page!.objects.length;
    final tool = find.bySemanticsLabel(RegExp('^Image'));
    final finger = tester.getCenter(tool);
    await tester.tap(tool);
    await settle(count);
    final {'photos': photos, 'files': files, 'x': x, 'y': y} =
        asked!.arguments as Map;
    expect((photos, files), ('Photo library', 'Choose files'));
    expect((x, y), (finger.dx, finger.dy), reason: 'the menu opens there');

    final view = find.byType(EditorViewport);
    final at = tester.getCenter(view) + const Offset(80, 40);
    await messenger.handlePlatformMessage(
      Documents.channel.name,
      Documents.channel.codec.encodeMethodCall(
        MethodCall('dropped', {
          'paths': ['test/svg/paths.png'],
          'x': at.dx,
          'y': at.dy,
        }),
      ),
      (_) {},
    );
    await settle(count + 1);
    final world = tester
        .state<EditorViewportState>(view)
        .toWorld(at - tester.getTopLeft(view));
    final image = controller.selectedShapes.single;
    expect((image.selrect.center - world).distance, lessThan(1));
  }, variant: _onPad);

  testWidgets('memory running out leaves everything as it is', (tester) async {
    await start(tester);
    tester.binding.handleMemoryPressure();
    await tester.pumpAndSettle();
    expect(tester.takeException(), isNull);
    expect(find.byType(EditorViewport), findsOneWidget);
  }, variant: _onPad);

  test('the bar keeps clear of the corner and the keyboard', () {
    const bar = Size(400, 60);
    const room = Size(1210, 780);
    Offset at(BarPlace place) => place.getPositionForChild(room, bar);
    const canvas = Rect.fromLTWH(318, 0, 574, 780);
    expect(at(const BarPlace(canvas: canvas)), const Offset(405, 708));
    // Not enough room beside it, so above it.
    expect(
      at(const BarPlace(canvas: canvas, corner: Size(200, 76))).dy,
      lessThan(708),
    );
    expect(
      at(
        const BarPlace(
          canvas: Rect.fromLTWH(0, 0, 700, 780),
          corner: Size(160, 76),
        ),
      ),
      const Offset(168, 708),
    );
    expect(at(const BarPlace(canvas: canvas, covered: 400)).dy, 308);
    expect(
      at(const BarPlace(canvas: canvas, place: Offset(1, 1), covered: 400)),
      const Offset(802, 312),
    );
  });
}
