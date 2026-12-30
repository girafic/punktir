import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:ui' show AppExitResponse;

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:punktir/editor/editor_controller.dart';
import 'package:punktir/editor/fonts.dart';
import 'package:punktir/editor/text_edit.dart';
import 'package:punktir/format/json_utils.dart';
import 'package:punktir/format/penpot_package.dart';
import 'package:punktir/main.dart';
import 'package:punktir/model/shape.dart';
import 'package:punktir/platform/desktop_window.dart';
import 'package:punktir/platform/font_sources.dart';
import 'package:punktir/platform/font_store.dart';
import 'package:punktir/platform/recent_files.dart';
import 'package:punktir/ui/controls.dart';
import 'package:punktir/ui/native_menu.dart';
import 'package:punktir/ui/shell.dart';
import 'package:punktir/ui/theme.dart';
import 'package:punktir/ui/viewport.dart';

/// Window, menu bar and files from the system. The test plays the other side of
/// the channel.
void main() {
  late Directory folder;
  late File file;
  late EditorController controller;
  late List<Map<Object?, Object?>> window;
  late List<Object?> menus;
  late RecentFiles recent;

  /// Files that macOS finds elsewhere by now.
  late Map<String, String> moved;

  setUp(() {
    folder = Directory.systemTemp.createTempSync('punktir');
    file = File('${folder.path}/Draft.penpot')
      ..writeAsBytesSync(File('assets/demo.penpot').readAsBytesSync());
    controller = EditorController();
    window = [];
    menus = [];
    moved = {};
    recent = RecentFiles(file: () async => File('${folder.path}/list.json'));
  });
  tearDown(() {
    controller.dispose();
    recent.dispose();
    folder.deleteSync(recursive: true);
  });

  Future<void> start(
    WidgetTester tester, {
    List<String> files = const [],
    FontStore? fonts,
    List<Object?> waiting = const [],
  }) async {
    tester.view
      ..physicalSize = const Size(1440, 900)
      ..devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    final messenger = tester.binding.defaultBinaryMessenger;
    messenger.setMockMethodCallHandler(DesktopWindow.channel, (call) async {
      final arguments = call.arguments;
      switch (call.method) {
        case 'ready':
          return waiting;
        case 'window':
          window.add(arguments as Map<Object?, Object?>);
        case 'permit':
          return Uint8List.fromList(utf8.encode(arguments as String));
        case 'usePermit':
          final path = utf8.decode(arguments as Uint8List);
          return moved[path] ?? path;
      }
      return null;
    });
    messenger.setMockMethodCallHandler(SystemChannels.menu, (call) async {
      if (call.method == 'Menu.setMenus') menus.add(call.arguments);
      return null;
    });
    addTearDown(() {
      messenger
        ..setMockMethodCallHandler(DesktopWindow.channel, null)
        ..setMockMethodCallHandler(SystemChannels.menu, null);
    });
    await tester.pumpWidget(
      EditorApp(
        controller: controller,
        recent: recent,
        fonts: fonts,
        files: files,
      ),
    );
    await tester.pump();
  }

  /// In a test, reading and writing files only works in real time.
  Future<void> settle(WidgetTester tester, bool Function() done) async {
    for (var i = 0; i < 100 && !done(); i++) {
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 20)),
      );
      await tester.pump(const Duration(milliseconds: 20));
    }
    expect(done(), isTrue);
    await tester.pump();
  }

  Future<void> drop(List<String> paths, Offset? at) =>
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .handlePlatformMessage(
            DesktopWindow.channel.name,
            const StandardMethodCodec().encodeMethodCall(
              MethodCall('files', {'paths': paths, 'x': ?at?.dx, 'y': ?at?.dy}),
            ),
            (_) {},
          );

  void edit() {
    final shape = controller.page!.objects.values.firstWhere(
      (s) => s.name == 'Corner radii',
    );
    controller
      ..select([shape.id])
      ..moveSelectionBy(const Offset(33, 0));
  }

  Future<void> command(WidgetTester tester, LogicalKeyboardKey key) async {
    final modifier = defaultTargetPlatform == TargetPlatform.macOS
        ? LogicalKeyboardKey.metaLeft
        : LogicalKeyboardKey.controlLeft;
    await tester.sendKeyDownEvent(modifier);
    await tester.sendKeyEvent(key);
    await tester.sendKeyUpEvent(modifier);
  }

  final everywhere = TargetPlatformVariant.desktop();
  final onMac = TargetPlatformVariant.only(TargetPlatform.macOS);

  testWidgets('opens files from the command line and saves there', (
    tester,
  ) async {
    await start(tester, files: [file.path]);
    await settle(tester, () => controller.document != null);
    final name = controller.document!.name;
    final isMac = defaultTargetPlatform == TargetPlatform.macOS;
    expect(window.last['title'], isMac ? name : '$name – $kAppName');
    expect(window.last['edited'], isFalse);

    edit();
    await tester.pump();
    expect(window.last['edited'], isTrue);
    final moved = controller.selectedShapes.single;
    await command(tester, LogicalKeyboardKey.keyS);
    await settle(tester, () => !controller.isDirty);
    expect(window.last['edited'], isFalse);

    final saved = PenpotPackage.decode(file.readAsBytesSync());
    expect(saved.pages.first[moved.id]!.selrect, moved.selrect);
    await tester.pump(const Duration(seconds: 6));
  }, variant: everywhere);

  testWidgets('accepts files that were there before the start', (tester) async {
    await start(
      tester,
      waiting: [
        {
          'paths': [file.path],
        },
      ],
    );
    await settle(tester, () => controller.document != null);
  }, variant: onMac);

  testWidgets('loses no file while another one loads', (tester) async {
    final others = [
      for (final name in ['b', 'c'])
        file.copySync('${file.parent.path}/$name.penpot').path,
    ];
    await start(tester, files: [file.path]);
    // Three double clicks in a row, one of them on what is loading already.
    await drop([others.first], null);
    await drop([file.path], null);
    await drop([others.last], null);
    int tabs() =>
        find.byType(EditorShell, skipOffstage: false).evaluate().length;
    await settle(tester, () => controller.document != null && tabs() == 3);
    await tester.runAsync(
      () => Future<void>.delayed(const Duration(milliseconds: 100)),
    );
    await tester.pump();
    expect(tabs(), 3);
    await tester.pump(const Duration(seconds: 6));
  }, variant: everywhere);

  testWidgets('puts dropped images and SVG in their place', (tester) async {
    await start(tester, files: [file.path]);
    await settle(tester, () => controller.document != null);
    await tester.pumpAndSettle();
    final view = find.byType(EditorViewport);
    final at = tester.getCenter(view) + const Offset(120, 60);
    final world = tester
        .state<EditorViewportState>(view)
        .toWorld(at - tester.getTopLeft(view));

    final count = controller.page!.objects.length;
    await drop(['test/svg/paths.png'], at);
    await settle(tester, () => controller.page!.objects.length > count);
    final image = controller.selectedShapes.single;
    expect(image.rawFills.single['fillImage'], isNotNull);
    expect((image.selrect.center - world).distance, lessThan(1));

    final more = controller.page!.objects.length;
    await drop(['test/svg/paths.svg'], at);
    await settle(tester, () => controller.page!.objects.length > more);
    expect(controller.selectedShapes.single.type, ShapeType.group);

    // Other things notify but change nothing.
    final last = controller.page;
    await drop(['README.md'], at);
    await tester.pump();
    expect(find.textContaining('.penpot files'), findsOneWidget);
    expect(identical(controller.page, last), isTrue);
    await tester.pump(const Duration(seconds: 6));
  }, variant: onMac);

  testWidgets('asks about unsaved changes before quitting', (tester) async {
    await start(tester, files: [file.path]);
    await settle(tester, () => controller.document != null);
    expect(await tester.binding.handleRequestAppExit(), AppExitResponse.exit);

    edit();
    await tester.pump();
    Future<AppExitResponse> ask(String answer) async {
      AppExitResponse? response;
      unawaited(
        tester.binding.handleRequestAppExit().then((r) => response = r),
      );
      await tester.pumpAndSettle();
      // A second attempt does not open a second dialog.
      expect(
        await tester.binding.handleRequestAppExit(),
        AppExitResponse.cancel,
      );
      expect(find.textContaining('unsaved changes'), findsOneWidget);
      await tester.tap(find.text(answer));
      await settle(tester, () => response != null);
      return response!;
    }

    expect(await ask('CANCEL'), AppExitResponse.cancel);
    expect(controller.isDirty, isTrue);
    expect(await ask('DISCARD'), AppExitResponse.exit);
    expect(await ask('SAVE'), AppExitResponse.exit);
    expect(controller.isDirty, isFalse);
    await tester.pump(const Duration(seconds: 6));
  }, variant: everywhere);

  List<Map<Object?, Object?>> bar() =>
      ((menus.last! as Map)['0'] as List).cast();

  /// The entry at [path] in the menu bar.
  Map<Object?, Object?> entry(List<String> path) {
    var items = bar();
    for (final label in path.take(path.length - 1)) {
      items =
          (items.firstWhere((item) => item['label'] == label)['children']!
                  as List)
              .cast();
    }
    return items.firstWhere(
      (item) => item['label'] == path.last,
      orElse: () => fail('$path is missing'),
    );
  }

  /// First a frame with the change, then the menu bar follows.
  Future<void> rest(WidgetTester tester) async {
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 200));
  }

  /// Chooses the entry at [path], as macOS would do it.
  Future<void> choose(WidgetTester tester, List<String> path) async {
    // After every change the entries get new numbers.
    await rest(tester);
    final item = entry(path);
    expect(item['enabled'], isTrue, reason: '$path');
    await tester.binding.defaultBinaryMessenger.handlePlatformMessage(
      SystemChannels.menu.name,
      SystemChannels.menu.codec.encodeMethodCall(
        MethodCall('Menu.selectedCallback', item['id']),
      ),
      (_) {},
    );
    await rest(tester);
  }

  testWidgets('shows a menu bar on the Mac', (tester) async {
    await start(tester);
    expect(
      [for (final menu in bar()) menu['label']],
      [kAppName, 'File', 'Window', 'Help'],
    );

    await choose(tester, ['Help', 'Show demo']);
    await settle(tester, () => controller.document != null);
    await rest(tester);
    expect(
      [for (final menu in bar()) menu['label']],
      [
        kAppName,
        'File',
        'Edit',
        'Object',
        'Text',
        'View',
        'Plugins',
        'Window',
        'Help',
      ],
    );
    expect(entry([kAppName, 'MCP server'])['enabled'], isTrue);
    expect(entry(['Edit', 'Undo'])['enabled'], isFalse);
    expect(entry(['Object', 'Group'])['enabled'], isFalse);
    expect(entry(['Text', 'Bold'])['enabled'], isFalse);

    // Moving on the canvas does not rewrite the menu bar all the time.
    edit();
    final written = menus.length;
    for (var i = 0; i < 20; i++) {
      controller.moveSelectionBy(const Offset(5, 0));
      await tester.pump(const Duration(milliseconds: 16));
    }
    expect(menus, hasLength(written));
    await rest(tester);
    expect(menus, hasLength(written + 1));

    for (var i = 0; i < 30 && controller.canUndo; i++) {
      await choose(tester, ['Edit', 'Undo']);
    }
    expect(controller.isDirty, isFalse);
    await tester.pump(const Duration(seconds: 6));
  }, variant: onMac);

  testWidgets('operates selection, objects and text from the menu bar', (
    tester,
  ) async {
    await start(tester, files: [file.path]);
    await settle(tester, () => controller.document != null);
    Shape named(String name) =>
        controller.page!.objects.values.firstWhere((s) => s.name == name);

    // Without a selection everything on the page, otherwise everything beside
    // it.
    await choose(tester, ['Edit', 'Select all']);
    expect(controller.selection, controller.page!.root.children.toSet());
    final shape = named('Corner radii');
    controller.select([shape.id]);
    await choose(tester, ['Edit', 'Select all']);
    expect(
      controller.selection,
      controller.page![shape.parentId]!.children.toSet(),
    );
    await choose(tester, ['Edit', 'Clear selection']);
    expect(controller.selection, isEmpty);

    controller.select([shape.id]);
    await choose(tester, ['Object', 'Group']);
    final group = controller.selectedShapes.single;
    expect(group.type, ShapeType.group);
    await choose(tester, ['Object', 'Hide']);
    expect(controller.selectedShapes.single.hidden, isTrue);
    await choose(tester, ['Object', 'Show']);
    expect(controller.selectedShapes.single.hidden, isFalse);

    controller
      ..fonts = FontCatalog.parse(File('assets/gfonts.txt').readAsStringSync())
      ..select([named('Title').id]);
    await rest(tester);
    Json style() => commonTextAttrs(controller.selectedContents);
    expect(entry(['Text', '✓ Bold']), isNotNull);
    await choose(tester, ['Text', 'Italic']);
    expect(style()['fontVariantId'], '600italic');
    await choose(tester, ['Text', '✓ Bold']);
    expect(style()['fontVariantId'], 'italic');
    await choose(tester, ['Text', 'Align center']);
    expect(entry(['Text', '✓ Align center'])['enabled'], isTrue);

    // In a text field, “Select all” applies to the text.
    final selected = controller.selection;
    final field = find.byType(EditableText).first;
    await tester.tap(field);
    await tester.pump();
    final state = tester.state<EditableTextState>(field);
    state.userUpdateTextEditingValue(
      const TextEditingValue(
        text: 'Hello',
        selection: TextSelection.collapsed(offset: 5),
      ),
      SelectionChangedCause.keyboard,
    );
    await choose(tester, ['Edit', 'Select all']);
    expect(state.textEditingValue.selection.textInside('Hello'), 'Hello');
    expect(controller.selection, selected);
    await tester.pump(const Duration(seconds: 6));
  }, variant: onMac);

  testWidgets('shows which fonts are missing, and accepts own ones', (
    tester,
  ) async {
    final asked = <Uri>[];
    final searched = <Set<String>>[];
    final store = FontStore(
      folder: () async => folder,
      device: (_) async => const [],
      list: () async => const [],
      ask: (families) async {
        searched.add(families);
        return const {};
      },
      fetch: (uri) {
        asked.add(uri);
        throw const SocketException('off');
      },
    );
    addTearDown(store.dispose);
    // Otherwise the list of fonts waits for an earlier test.
    rootBundle.clear();
    await start(tester, files: [file.path], fonts: store);
    await settle(tester, () => controller.document != null);
    final titles = [
      for (final shape in controller.page!.objects.values)
        if (shape.type == ShapeType.text) shape.id,
    ];
    void use(String id, String fontId, String family) {
      controller
        ..select([id])
        ..formatText('Font', {
          'fontId': fontId,
          'fontFamily': family,
          'fontVariantId': 'regular',
          'fontWeight': '400',
          'fontStyle': 'normal',
        });
    }

    use(titles[0], 'custom-1', 'House font');
    use(titles[1], 'gfont-lato', 'Lato');
    await settle(tester, () => asked.isNotEmpty);
    await choose(tester, ['File', 'Fonts']);
    await tester.pumpAndSettle();
    expect(find.text('FONTS'), findsOneWidget);
    expect(find.text('House font (team)'), findsOneWidget);
    expect(find.text(FontState.missing.label), findsOneWidget);
    expect(find.text(FontState.offline.label), findsOneWidget);

    await tester.tap(find.text('SEARCH THIS DEVICE'));
    await settle(tester, () => searched.isNotEmpty);
    await tester.pump();
    expect(searched.single, {'House font', 'Lato'});
    expect(find.textContaining('None of the missing fonts'), findsOneWidget);

    final bytes = File('assets/fonts/RobotoMono-400.ttf').readAsBytesSync();
    unawaited(store.addOwn([bytes], family: 'House font'));
    await settle(
      tester,
      () => find.text(FontState.own.label).evaluate().isNotEmpty,
    );
    expect(find.text(FontState.missing.label), findsNothing);

    await tester.tap(
      find.byWidgetPredicate(
        (w) => w is PpSelect && w.label == 'Download fonts from',
      ),
    );
    await tester.pumpAndSettle();
    await tester.tap(find.text(FontSource.none.label));
    await settle(
      tester,
      () => find.text(FontState.switchedOff.label).evaluate().isNotEmpty,
    );
    expect(store.source, FontSource.none);
    await tester.tap(find.text('DONE'));
    await tester.pumpAndSettle();
    await tester.pump(const Duration(seconds: 6));
  }, variant: onMac);

  testWidgets('locks the menu bar below a dialog', (tester) async {
    await start(tester, files: [file.path]);
    await settle(tester, () => controller.document != null);
    edit();
    await choose(tester, [kAppName, 'Nudge amount']);
    await tester.pumpAndSettle();
    expect(find.text('NUDGE AMOUNT'), findsOneWidget);
    await rest(tester);
    expect(entry(['Object', 'Group'])['enabled'], isFalse);
    expect(entry(['File', 'New File'])['enabled'], isFalse);
    // A text field in the dialog would still need it, but the selection stays.
    final count = controller.page!.objects.length;
    await choose(tester, ['Edit', 'Delete']);
    expect(controller.page!.objects, hasLength(count));

    await tester.tap(find.text('DONE'));
    await tester.pumpAndSettle();
    await rest(tester);
    expect(entry(['Object', 'Group'])['enabled'], isTrue);
    await tester.pump(const Duration(seconds: 6));
  }, variant: onMac);

  testWidgets('remembers recently used files', (tester) async {
    await start(tester, files: [file.path]);
    await settle(tester, () => controller.document != null);
    final list = File('${folder.path}/list.json');
    await settle(
      tester,
      () => list.existsSync() && list.readAsStringSync().contains('permit'),
    );
    await rest(tester);
    expect(entry(['File', 'Recent files', 'Draft.penpot']), isNotNull);

    // At the next start it is still there, even if it has moved.
    await tester.pumpWidget(const SizedBox());
    controller.dispose();
    recent.dispose();
    controller = EditorController();
    recent = RecentFiles(file: () async => list);
    final there = '${folder.path}/Renamed.penpot';
    file.renameSync(there);
    moved[file.path] = there;
    await start(tester);
    await settle(tester, () => recent.paths.isNotEmpty);
    expect(find.text('Draft.penpot'), findsOneWidget);
    await choose(tester, ['File', 'Recent files', 'Draft.penpot']);
    await settle(tester, () => controller.document != null);
    expect(recent.paths, [there]);

    // It is open already, so nothing has to be read.
    final document = controller.document;
    await choose(tester, ['File', 'Recent files', 'Renamed.penpot']);
    expect(identical(controller.document, document), isTrue);

    // If it is gone, it disappears from the list.
    File(there).deleteSync();
    await choose(tester, ['File', 'Go to dashboard']);
    await choose(tester, ['File', 'Recent files', 'Renamed.penpot']);
    final notice = find.textContaining('is no longer there');
    await settle(tester, () => notice.evaluate().isNotEmpty);
    expect(recent.paths, isEmpty);
    expect(controller.document, isNull);
    expect(entry(['File', 'Recent files', 'Clear list']), isNotNull);
    await tester.pump(const Duration(seconds: 6));
  }, variant: onMac);

  test('keeps ten files and tells equal names apart', () async {
    debugDefaultTargetPlatformOverride = TargetPlatform.linux;
    addTearDown(() => debugDefaultTargetPlatformOverride = null);
    for (var i = 0; i < 12; i++) {
      await recent.add('/a/$i.penpot');
    }
    await recent.add('/b/11.penpot');
    await recent.add(r'C:\Drafts\New.penpot');
    expect(recent.paths, hasLength(RecentFiles.limit));
    expect(recent.labelOf(r'C:\Drafts\New.penpot'), 'New.penpot');
    expect(recent.labelOf('/a/11.penpot'), '11.penpot – a');
    expect(recent.labelOf('/b/11.penpot'), '11.penpot – b');

    final again = RecentFiles(
      file: () async => File('${folder.path}/list.json'),
    );
    await again.load();
    expect(again.paths, recent.paths);
    await again.clear();
    expect(again.paths, isEmpty);
    await recent.load();
    expect(recent.paths, hasLength(RecentFiles.limit));
    again.dispose();
  });

  test('only takes shortcuts with Cmd into the menu bar', () {
    final copy = NativeMenu.shortcutOf('⌥⌘C')!;
    expect(copy.trigger, LogicalKeyboardKey.keyC);
    expect([copy.meta, copy.alt, copy.shift], [true, true, false]);
    final front = NativeMenu.shortcutOf('⌘⇧↑')!;
    expect(front.trigger, LogicalKeyboardKey.arrowUp);
    expect([front.meta, front.alt, front.shift], [true, false, true]);
    for (final keys in ['⇧K', '+', '⌫', "⌘'", r'⌘\', '', '⌥A']) {
      expect(NativeMenu.shortcutOf(keys), isNull, reason: keys);
    }
  });
}
