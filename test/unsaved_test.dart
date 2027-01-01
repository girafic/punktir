import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:punktir/main.dart';
import 'package:punktir/mcp/protocol.dart';
import 'package:punktir/platform/desktop_window.dart';
import 'package:punktir/platform/recent_files.dart';
import 'package:punktir/ui/kept_tabs.dart';
import 'package:punktir/ui/tab_host.dart';
import 'package:punktir/ui/tab_pack.dart';
import 'package:punktir/ui/tabs.dart';
import 'package:punktir/ui/unsaved_keeper.dart';

/// Unsaved work on the desktop after a crash.
void main() {
  final demo = File('assets/demo.penpot').readAsBytesSync();
  late Directory folder;

  /// Windows that are still there. A lock does not say so within one process.
  final alive = <String>{};

  KeptTabs window(String name) => KeptTabs.locked(
    window: name,
    folder: () async => folder,
    isOwnProcess: alive.contains,
  );

  List<String> left() {
    while (folder.existsSync()) {
      try {
        return [
          for (final entry in folder.listSync(recursive: true))
            entry.path.substring(folder.path.length + 1),
        ];
      } on PathNotFoundException {
        // Something was being deleted in that moment.
      }
    }
    return const [];
  }

  setUp(() {
    folder = Directory.systemTemp.createTempSync('pp-unsaved-');
    alive.clear();
  });
  tearDown(() => folder.deleteSync(recursive: true));

  group('What windows leave behind', () {
    TabPack pack(String title) =>
        TabPack(title: title, bytes: demo, isEdited: true);

    test('goes to the next one, once, and is asked about after that', () async {
      final a = window('1-a');
      await a.put('tab-0', pack('One'));
      await a.put('tab-1', pack('Two'));
      await a.put('tab-0', pack('One again'));
      alive.add('1-a');
      expect(await window('2-b').rescue(), isEmpty);

      alive.clear();
      final c = window('3-c');
      final found = await c.rescue();
      expect(
        [for (final tab in found) (tab.pack.title, tab.wasOpening)],
        [('One again', false), ('Two', false)],
      );
      expect(found.first.pack.bytes, demo);

      // The app ends again. Only the first one was open by then.
      await c.opened(found.first.key);
      final next = window('5-e');
      expect(
        [
          for (final tab in await next.rescue())
            (tab.pack.title, tab.wasOpening),
        ],
        [('One again', false), ('Two', true)],
      );
      await next.clear();
      expect(left(), isEmpty);
    });

    test('is only there if it was written to the end', () async {
      final a = window('1-a');
      await a.put('tab-0', pack('One'));
      final root = '${folder.path}/kept-tabs';
      Directory('$root/1-a.tab-1.new/0').createSync(recursive: true);
      Directory('$root/1-a.tab-2/0').createSync(recursive: true);
      final b = window('2-b');
      expect([for (final tab in await b.rescue()) tab.pack.title], ['One']);
      expect(left().where((path) => path.contains('1-a')), isEmpty);
      await b.clear(except: {'rescued-0'});
      expect(
        [for (final tab in await window('3-c').rescue()) tab.pack.title],
        ['One'],
      );
    });
  });

  group('While someone works', () {
    late KeptTabs kept;
    late List<EditorTab> tabs;
    late _View view;
    late UnsavedKeeper keeper;

    setUp(() {
      kept = window('1-a');
      view = _View();
      tabs = [EditorTab(const DashboardStart())..view = view];
      keeper = UnsavedKeeper(kept, () => tabs);
    });
    tearDown(() => keeper.dispose());

    Future<List<String?>> written() async => [
      for (final path in left())
        if (path.endsWith('tab.json'))
          (await TabPack.read(File('${folder.path}/$path').parent))?.title,
    ];

    test('it waits for a pause and writes nothing twice', () async {
      await keeper.look();
      view.unsaved = 'A';
      await keeper.look();
      view.unsaved = 'B';
      await keeper.look();
      expect(await written(), isEmpty);
      await keeper.look();
      expect(await written(), ['B']);
      await keeper.look();
      await keeper.look();
      expect(view.packed, 1);

      // Saved, so there is nothing to keep.
      view.unsaved = null;
      await keeper.look();
      expect(await written(), isEmpty);
    });

    test('a closed tab and a closed window leave nothing', () async {
      view.unsaved = 'A';
      await keeper.look();
      await keeper.look();
      final other = _View()..unsaved = 'X';
      tabs.add(EditorTab(const DashboardStart())..view = other);
      await keeper.look();
      await keeper.look();
      expect(await written(), unorderedEquals(['A', 'X']));
      tabs.removeLast();
      await keeper.look();
      expect(await written(), ['A']);
      await keeper.leave();
      expect(left(), isEmpty);

      // It stays after all. What was given up does not come back, what comes
      // now does.
      await keeper.look();
      await keeper.look();
      expect(left(), isEmpty);
      view.unsaved = 'B';
      // It rests longer after a slow write.
      for (var i = 0; i < 100 && left().isEmpty; i++) {
        await Future<void>.delayed(const Duration(milliseconds: 50));
        await keeper.look();
      }
      expect(await written(), ['B']);
    });

    test('files on a server get time to save themselves', () async {
      view
        ..unsaved = 'A'
        ..savesItself = true;
      await keeper.look();
      await keeper.look();
      expect(await written(), isEmpty);
    });

    test('a rescued tab stays until it is open', () async {
      await kept.put('tab-0', const TabPack(title: 'Old', isEdited: true));
      kept = window('2-b');
      keeper = UnsavedKeeper(kept, () => tabs);
      final tab = (await keeper.rescue()).single;
      keeper.adopt(tabs.single, tab.key);
      await keeper.look();
      await keeper.leave();
      expect(await written(), ['Old']);
      // Nobody has seen it, but it did not end the app either.
      expect(left().where((path) => path.endsWith('opening')), isEmpty);

      view.unsaved = 'Old and new';
      await keeper.look();
      expect(await written(), ['Old']);
      view.unsaved = null;
      await keeper.look();
      expect(await written(), isEmpty);
    });
  });

  testWidgets(
    'comes back at the start, and again only if asked',
    (tester) async {
      tester.view
        ..physicalSize = const Size(1440, 900)
        ..devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      final asked = <String>[];
      final messenger = tester.binding.defaultBinaryMessenger
        ..setMockMethodCallHandler(DesktopWindow.channel, (call) async {
          asked.add(call.method);
          return call.method == 'usePermit' ? '/new/Home.penpot' : null;
        });
      addTearDown(
        () => messenger.setMockMethodCallHandler(DesktopWindow.channel, null),
      );
      const path = '/old/Home.penpot';
      File('${folder.path}/recent').writeAsStringSync(
        jsonEncode([
          {'path': path, 'permit': 'YQ=='},
        ]),
      );
      await tester.runAsync(
        () => window('1-a').put(
          'tab-0',
          TabPack(title: 'Home', path: path, bytes: demo, isEdited: true),
        ),
      );

      Future<void> run(bool Function() isDone) async {
        for (var i = 0; i < 200 && !isDone(); i++) {
          await tester.runAsync(
            () => Future<void>.delayed(const Duration(milliseconds: 20)),
          );
          await tester.pump(const Duration(milliseconds: 20));
        }
        expect(
          isDone(),
          isTrue,
          reason: [
            ...left(),
            for (final text in find.byType(Text).evaluate())
              (text.widget as Text).data,
          ].join('\n'),
        );
      }

      Future<void> open(String name) async {
        await tester.pumpWidget(const SizedBox());
        await tester.pumpWidget(
          EditorApp(
            key: ValueKey(name),
            kept: window(name),
            recent: RecentFiles(
              file: () async => File('${folder.path}/recent'),
            ),
          ),
        );
      }

      bool shows(String text) =>
          find.textContaining(text).evaluate().isNotEmpty;
      await open('2-b');
      await run(() => shows('Your unsaved changes are back.'));
      expect(find.byType(TabStrip), findsOneWidget);
      // The sandbox of macOS only lets the app save there after that.
      expect(
        asked.contains('usePermit'),
        defaultTargetPlatform == TargetPlatform.macOS,
      );

      // The app ends before it could note that everything is fine.
      await tester.pumpWidget(const SizedBox());
      File('${folder.path}/kept-tabs/2-b.rescued-0/opening').createSync();
      await open('3-c');
      await run(() => shows('OPEN UNSAVED CHANGES?'));
      await tester.tap(find.text('DISCARD'));
      await run(
        () => left().where((path) => path.contains('3-c.rescued')).isEmpty,
      );
      await tester.pumpWidget(const SizedBox());
      await tester.pump(const Duration(seconds: 10));
    },
    variant: const TargetPlatformVariant({
      TargetPlatform.linux,
      TargetPlatform.macOS,
    }),
  );
}

class _View implements TabView {
  int packed = 0;

  @override
  Object? unsaved;

  @override
  bool savesItself = false;

  @override
  Future<TabPack?> packUnsaved() async {
    packed++;
    return TabPack(
      title: '$unsaved',
      bytes: Uint8List.fromList([1]),
      isEdited: true,
    );
  }

  @override
  List<McpTool> get tools => const [];

  @override
  Object? noSuchMethod(Invocation invocation) => null;
}
