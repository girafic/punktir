import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:ui' show AppExitResponse;

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:punktir/format/ed25519.dart';
import 'package:punktir/main.dart';
import 'package:punktir/platform/android_updater.dart';
import 'package:punktir/platform/desktop_window.dart';
import 'package:punktir/platform/linux_packages.dart';
import 'package:punktir/platform/mac_updater.dart';
import 'package:punktir/platform/recent_files.dart';
import 'package:punktir/platform/settings.dart';
import 'package:punktir/platform/update_check.dart';
import 'package:punktir/platform/update_feed.dart';
import 'package:punktir/platform/updater.dart';
import 'package:punktir/platform/windows_updater.dart';
import 'package:punktir/ui/controls.dart';
import 'package:punktir/ui/kept_tabs.dart';
import 'package:punktir/ui/tab_host.dart';
import 'package:punktir/ui/updates.dart';
import 'package:punktir/ui/viewport.dart';

/// Installing newer versions. tool/updates/feed.py has made the list, with a
/// key that is only for this.
const String _key = 'enek7ae55/UZZjYWx3UcTijhpFG0rKgTcdYqSqiA1ic=';

final Uint8List _feed = File('test/updates/appcast.xml').readAsBytesSync();
final Uint8List _setup = utf8.encode(
  'An installer for Punktir 0.56.0\n' * 4000,
);

/// Bytes with a different one at [index].
Uint8List _changed(Uint8List bytes, int index) =>
    Uint8List.fromList(bytes)..[index] ^= 1;

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  final messenger =
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;

  group('A signature', () {
    Uint8List hex(String text) => Uint8List.fromList([
      for (var i = 0; i < text.length; i += 2)
        int.parse(text.substring(i, i + 2), radix: 16),
    ]);

    // From RFC 8032.
    const cases = [
      (
        'd75a980182b10ab7d54bfed3c964073a0ee172f3daa62325af021a68f707511a',
        '',
        'e5564300c360ac729086e2cc806e828a84877f1eb8e5d974d873e06522490155'
            '5fb8821590a33bacc61e39701cf9b46bd25bf5f0595bbe24655141438e7a100b',
      ),
      (
        '3d4017c3e843895a92b70aa74d1b7ebc9c982ccf2ec4968cc0cd55f12af4660c',
        '72',
        '92a009a9f0d4cab8720e820b5f642540a2b27b5416503f8fb3762223ebdb69da'
            '085ac1e43e15996e458f3613d0f11d8c387b2eaeb4302aeeb00d291612bb0c00',
      ),
      (
        'fc51cd8e6218a1a38da47ed00230f0580816ed13ba3303ac5deb911548908025',
        'af82',
        '6291d657deec24024827e69c3abe01a30ce548a284743a445e3680d7db5ac3ac'
            '18ff9b538d16f290ae67f760984dc6594a7c15e9716ed28dc027beceea1ec40a',
      ),
    ];

    test('belongs to one message and one key', () {
      for (final (key, message, signature) in cases) {
        final (k, m, s) = (hex(key), hex(message), hex(signature));
        expect(isSignedWith(k, m, s), isTrue, reason: message);
        for (var i = 0; i < 64; i += 7) {
          expect(isSignedWith(k, m, _changed(s, i)), isFalse);
        }
        expect(isSignedWith(k, Uint8List.fromList([...m, 0]), s), isFalse);
        expect(isSignedWith(_changed(k, 3), m, s), isFalse);
      }
      final (key, message, signature) = cases[1];
      expect(
        isSignedWith(hex(cases[0].$1), hex(message), hex(signature)),
        isFalse,
      );
      expect(isSignedWith(hex(key), hex(message), Uint8List(0)), isFalse);
      expect(isSignedWith(Uint8List(0), hex(message), hex(signature)), isFalse);
    });

    test('has only one form', () {
      // The same number once more around.
      final order =
          (BigInt.one << 252) +
          BigInt.parse('27742317777372353535851937790883648493');
      final (key, message, signature) = cases[0];
      final bytes = hex(signature);
      var number = order;
      for (var i = 0; i < 32; i++) {
        number += BigInt.from(bytes[32 + i]) << (8 * i);
      }
      for (var i = 0; i < 32; i++) {
        bytes[32 + i] = ((number >> (8 * i)) & BigInt.from(0xff)).toInt();
      }
      expect(isSignedWith(hex(key), hex(message), bytes), isFalse);
    });
  });

  group('The list', () {
    UpdateFile? read(Uint8List feed, [String system = 'windows']) =>
        UpdateFile.read(feed, key: base64Decode(_key), system: system);

    test('has a file for each system', () {
      final file = read(_feed)!;
      expect(file.version, '0.56.0');
      expect('${file.url}', endsWith('punktir-0.56.0-windows-x64-setup.exe'));
      expect(file.size, _setup.length);
      expect(isSignedWith(base64Decode(_key), _setup, file.signature), isTrue);
      expect('${read(_feed, 'macos')!.url}', endsWith('.dmg'));
      expect('${read(_feed, 'android')!.url}', endsWith('-android.apk'));
      expect(read(_feed, 'linux'), isNull);
    });

    test('is right the way Sparkle signs it too', () {
      // From a run of tool/live/updates.sh on a Mac.
      final file = UpdateFile.read(
        File('test/updates/sparkle.xml').readAsBytesSync(),
        key: base64Decode('NOqRJnVb4Hfud8WCAFxo1TEQ882ELLJXj9g86CI/9s4='),
        system: 'macos',
      )!;
      expect(file.version, '99.0.0');
      expect('${file.url}', endsWith('/punktir-99.0.0-macos.dmg'));
    });

    test('counts only with its signature', () {
      final text = utf8.decode(_feed);
      for (final wrong in [
        text.replaceAll('0.56.0', '0.57.0'),
        text.substring(0, text.indexOf('<!--')),
        '',
        text.replaceFirst('edSignature: ', 'edSignature: AAAA'),
      ]) {
        expect(
          () => read(utf8.encode(wrong)),
          throwsFormatException,
          reason: wrong,
        );
      }
      // What comes after it is of no interest to anyone.
      expect(read(utf8.encode('$text<rss/>'))!.version, '0.56.0');
    });
  });

  group('From a release', () {
    late Directory folder;
    late HttpServer server;

    /// What the server has, and what it was asked for.
    late Map<String, Uint8List> files;
    late List<String> asked;
    late String? owner;

    /// The windows of the app beside this one.
    late int others;
    late List<List<String>> started;
    late AppExitResponse answer;

    /// Runs in the middle of the installer.
    Completer<void>? pause;

    WindowsUpdater updater({String current = '0.55.0', String key = _key}) {
      late final WindowsUpdater result;
      result = WindowsUpdater(
        current: current,
        key: key,
        feed: Uri.parse('http://127.0.0.1:${server.port}/new/appcast.xml'),
        folder: () async => folder,
        run: (program, arguments) async => started.add([program, ...arguments]),
        quit: () async {
          if (answer == AppExitResponse.exit) await result.leave();
          return answer;
        },
      );
      addTearDown(result.dispose);
      return result;
    }

    Future<WindowsUpdater> ready() async {
      final result = updater();
      await result.start();
      await result.fetch('0.56.0');
      expect(
        result.state,
        const UpdateState(UpdateStep.ready, version: '0.56.0'),
      );
      return result;
    }

    setUp(() async {
      final overrides = HttpOverrides.current;
      HttpOverrides.global = null;
      addTearDown(() => HttpOverrides.global = overrides);
      folder = Directory.systemTemp.createTempSync('punktir');
      server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      files = {
        '/new/appcast.xml': _feed,
        '/new/punktir-0.56.0-windows-x64-setup.exe': _setup,
        '/new/punktir-0.56.0-android.apk': _setup,
      };
      asked = [];
      started = [];
      owner = 'me';
      others = 0;
      answer = AppExitResponse.exit;
      pause = null;
      server.listen((request) async {
        asked.add(request.uri.path);
        final file = files[request.uri.path];
        final response = request.response;
        if (file == null) {
          response.statusCode = HttpStatus.notFound;
          return response.close();
        }
        try {
          response.contentLength = file.length;
          response.add(Uint8List.sublistView(file, 0, file.length ~/ 2));
          if (file.length > 9000 && pause != null) {
            await response.flush();
            await pause!.future;
          }
          response.add(Uint8List.sublistView(file, file.length ~/ 2));
          await response.close();
        } on IOException {
          // Canceled.
        }
      });
      messenger.setMockMethodCallHandler(WindowsUpdater.channel, (call) async {
        switch (call.method) {
          case 'installed':
            return owner;
          case 'others':
            return others;
          case 'closeOthers':
            Timer(const Duration(milliseconds: 400), () => others = 0);
        }
        return null;
      });
    });
    tearDown(() async {
      messenger.setMockMethodCallHandler(WindowsUpdater.channel, null);
      await server.close(force: true);
      folder.deleteSync(recursive: true);
    });

    test('only an installed app updates itself, and only with a key', () async {
      owner = null;
      final zip = updater();
      await zip.start();
      expect(zip.isAble, isFalse);
      await zip.fetch('0.56.0');
      expect(asked, isEmpty);

      owner = 'me';
      final keyless = updater(key: '');
      await keyless.start();
      expect(keyless.isAble, isFalse);

      final installed = updater();
      await installed.start();
      expect(installed.isAble, isTrue);
      expect(installed.state, UpdateState.none);
      expect(folder.listSync(), isEmpty);
    });

    test('it loads the installer and starts it at the end', () async {
      final windows = updater();
      final seen = <double?>[];
      await windows.start();
      windows.addListener(() => seen.add(windows.state.progress));
      await windows.fetch('0.56.0');
      expect(windows.state.step, UpdateStep.ready);
      expect(windows.state.version, '0.56.0');
      expect(seen, contains(1));
      expect(asked, hasLength(2));

      // Another window, or the next start.
      final next = updater();
      await next.start();
      expect(next.state.step, UpdateStep.ready);
      expect(asked, hasLength(2));

      await next.leave();
      final [program, ...arguments] = started.single;
      expect(File(program).readAsBytesSync(), _setup);
      expect(arguments, [
        '/VERYSILENT',
        '/SUPPRESSMSGBOXES',
        '/NORESTART',
        '/NOCANCEL',
        '/CURRENTUSER',
        '/UPDATE=${Platform.resolvedExecutable}',
      ]);

      // Afterwards nobody needs it.
      final updated = updater(current: '0.56.0');
      await updated.start();
      expect(updated.state, UpdateState.none);
      expect(
        [
          for (final file in Directory('${folder.path}/updates').listSync())
            file.uri.pathSegments.last,
        ],
        ['lock'],
      );
    });

    test('a restart closes the other windows first', () async {
      final windows = await ready();
      others = 2;
      final done = windows.restart();
      await pumpEventQueue();
      expect(windows.state.step, UpdateStep.restarting);
      expect(started, isEmpty);
      await done;
      expect(others, 0);
      expect(started.single, contains('/SILENT'));
      expect(started.single.last, '/OPEN=yes');
    });

    test('nothing happens if a window wants to stay', () async {
      final windows = await ready();
      answer = AppExitResponse.cancel;
      await windows.restart();
      expect(windows.state.step, UpdateStep.ready);
      expect(started, isEmpty);

      // Another one does not close at all.
      messenger.setMockMethodCallHandler(
        WindowsUpdater.channel,
        (call) async => call.method == 'others' ? 1 : null,
      );
      final done = windows.restart();
      await pumpEventQueue();
      windows.cancel();
      await done;
      expect(windows.state.step, UpdateStep.ready);
      // The last one does it.
      answer = AppExitResponse.exit;
      await windows.leave();
      expect(started, isEmpty);
    });

    test('for everyone it takes a restart', () async {
      owner = 'everyone';
      final windows = await ready();
      expect(windows.installsOnQuit, isFalse);
      await windows.leave();
      expect(started, isEmpty);
      await windows.restart();
      expect(started.single, contains('/ALLUSERS'));
    });

    test('nothing gets in that is not signed', () async {
      const setup = '/new/punktir-0.56.0-windows-x64-setup.exe';
      final windows = updater();
      await windows.start();
      Future<String?> problem() async {
        await windows.fetch('0.56.0');
        expect(windows.state.step, UpdateStep.failed);
        expect(
          folder
              .listSync(recursive: true)
              .where((file) => file.path.contains('setup')),
          isEmpty,
        );
        return windows.state.problem;
      }

      files[setup] = _changed(_setup, 70000);
      expect(await problem(), 'The signature is not right.');
      files[setup] = Uint8List.fromList([..._setup, 0]);
      expect(await problem(), 'The signature is not right.');
      files[setup] = _setup;
      files['/new/appcast.xml'] = _changed(_feed, 700);
      expect(await problem(), 'The signature is not right.');
      files.remove('/new/appcast.xml');
      expect(await problem(), 'This release has nothing for your system.');
      await server.close(force: true);
      expect(await problem(), 'GitHub cannot be reached.');
      windows.forget();
      expect(windows.state, UpdateState.none);
    });

    test('what someone changes later does not start either', () async {
      final windows = await ready();
      final file = folder
          .listSync(recursive: true)
          .whereType<File>()
          .singleWhere((file) => file.path.endsWith('setup.exe'));
      file.writeAsBytesSync(_changed(_setup, 5));
      await windows.leave();
      expect(started, isEmpty);
      expect(file.existsSync(), isFalse);
    });

    test('an old version is none', () async {
      final windows = updater(current: '0.56.0');
      await windows.start();
      await windows.fetch('0.57.0');
      expect(
        windows.state.problem,
        'This release has nothing for your system.',
      );
      // Quiet attempts say nothing.
      windows.forget();
      await windows.fetch('0.57.0', isQuiet: true);
      expect(windows.state, UpdateState.none);
    });

    test('loading can be stopped', () async {
      pause = Completer<void>();
      final windows = updater();
      await windows.start();
      final done = windows.fetch('0.56.0');
      for (var i = 0; i < 100 && windows.state.progress == null; i++) {
        await Future<void>.delayed(const Duration(milliseconds: 20));
      }
      expect(windows.state.progress, inExclusiveRange(0, 0.9));
      windows.cancel();
      expect(windows.state, UpdateState.none);
      await done;
      expect(windows.state, UpdateState.none);
      pause!.complete();
      pause = null;
      await windows.fetch('0.56.0');
      expect(windows.state.step, UpdateStep.ready);
    });

    test('Android asks before it installs something', () async {
      var isAble = false;
      final given = <String>[];
      messenger.setMockMethodCallHandler(AndroidUpdater.channel, (call) async {
        if (call.method == 'isAble') return isAble;
        given.add(call.arguments as String);
        return given.length > 1
            ? throw PlatformException(code: 'failed', message: 'Nobody does it')
            : null;
      });
      AndroidUpdater updater() {
        final result = AndroidUpdater(
          current: '0.55.0',
          key: _key,
          feed: Uri.parse('http://127.0.0.1:${server.port}/new/appcast.xml'),
          folder: () async => folder,
        );
        addTearDown(result.dispose);
        return result;
      }

      // From an app store.
      final other = updater();
      await other.start();
      expect(other.isAble, isFalse);

      isAble = true;
      final android = updater();
      await android.start();
      expect(android.installsOnQuit, isFalse);
      await android.restart();
      expect(given, isEmpty);
      await android.fetch('0.56.0');
      expect(android.state.step, UpdateStep.ready);
      await android.restart();
      // UpdateFiles in the Android project only hands out what is in there.
      expect(given, ['${folder.path}/updates/punktir-0.56.0-android.apk']);
      expect(File(given.single).readAsBytesSync(), _setup);
      // Someone may say no, and then yes.
      expect(android.state.step, UpdateStep.ready);
      await android.restart();
      expect(android.state.step, UpdateStep.failed);
      expect(android.state.problem, 'Nobody does it');

      await android.fetch('0.56.0');
      File(given.first).writeAsBytesSync(_changed(_setup, 9));
      await android.restart();
      expect(given, hasLength(2));
      expect(android.state.problem, 'The signature is not right.');
      expect(File(given.first).existsSync(), isFalse);
    });
  });

  test('on Linux, the packages have a source of updates', () {
    debugDefaultTargetPlatformOverride = TargetPlatform.linux;
    addTearDown(() => debugDefaultTargetPlatformOverride = null);
    final folder = Directory.systemTemp.createTempSync('punktir');
    addTearDown(() => folder.deleteSync(recursive: true));
    final source = File('${folder.path}/punktir.sources');
    bool isUpdated([String program = '/usr/lib/punktir/punktir']) =>
        isUpdatedBySystem(program: program, sources: ['none', source.path]);
    expect(isUpdated(), isFalse);
    source.writeAsStringSync('Enabled: yes\nTypes: deb\n');
    expect(isUpdated(), isTrue);
    expect(isUpdated('/home/me/punktir/punktir'), isFalse);
    source.writeAsStringSync('Types: deb\nenabled:no\n');
    expect(isUpdated(), isFalse);
    source.writeAsStringSync('[punktir]\nenabled=0\nrepo_gpgcheck=1\n');
    expect(isUpdated(), isFalse);
    source.writeAsStringSync('[punktir]\nenabled=1\ngpgcheck=0\n');
    expect(isUpdated(), isTrue);
    debugDefaultTargetPlatformOverride = TargetPlatform.windows;
    expect(isUpdated(), isFalse);
  });

  test('on the Mac Sparkle says how far it is', () async {
    final asked = <Object?>[];
    messenger.setMockMethodCallHandler(MacUpdater.channel, (call) async {
      asked.add([call.method, ?call.arguments]);
      return call.method == 'start' ? {'step': 'none'} : null;
    });
    addTearDown(
      () => messenger.setMockMethodCallHandler(MacUpdater.channel, null),
    );
    final mac = MacUpdater();
    addTearDown(mac.dispose);
    await mac.start();
    expect(mac.isAble, isTrue);
    await mac.fetch('0.56.0', isQuiet: true);
    Future<void> tell(Map<String, Object?> state) =>
        messenger.handlePlatformMessage(
          'punktir/update',
          const StandardMethodCodec().encodeMethodCall(
            MethodCall('state', state),
          ),
          null,
        );
    await tell({'step': 'loading', 'version': '0.56.0', 'progress': 0.5});
    expect(
      mac.state,
      const UpdateState(UpdateStep.loading, version: '0.56.0', progress: 0.5),
    );
    await tell({'step': 'ready', 'version': '0.56.0'});
    await mac.restart();
    expect(asked, [
      ['start'],
      [
        'fetch',
        {'version': '0.56.0', 'isQuiet': true},
      ],
      ['restart'],
    ]);
  });

  test('without a key, the Mac does not update itself', () async {
    messenger.setMockMethodCallHandler(
      MacUpdater.channel,
      (call) async => null,
    );
    addTearDown(
      () => messenger.setMockMethodCallHandler(MacUpdater.channel, null),
    );
    final mac = MacUpdater();
    addTearDown(mac.dispose);
    await mac.start();
    expect(mac.isAble, isFalse);
  });

  test('both systems trust the same key and the same list', () {
    final plist = File('macos/Runner/Info.plist').readAsStringSync();
    String value(String key) => RegExp(
      '<key>$key</key>\\s*<string>(.*)</string>',
    ).firstMatch(plist)![1]!;
    expect(value('SUPublicEDKey'), updateKey);
    expect(value('SUFeedURL'), '$updateFeed');
    expect(base64Decode(updateKey), hasLength(32));
  });

  group('In the app', () {
    late AppSettings settings;
    late _Updater updater;

    setUp(() {
      settings = AppSettings()
        ..seenVersion = '99.0'
        ..lookedForUpdates = DateTime.now();
      updater = _Updater();
    });

    UpdateCheck check({bool isManaged = false}) => UpdateCheck(
      settings,
      current: '0.55.0',
      updater: isManaged ? null : updater,
      isManaged: isManaged,
      ask: (_) async => settings.latestVersion ?? '0.55.0',
    );

    test('it loads by itself only if someone wants that', () async {
      final updates = check()..start();
      addTearDown(updates.dispose);
      settings.latestVersion = '0.56.0';
      await pumpEventQueue();
      expect(updater.log, ['start']);
      settings.installsUpdates = true;
      await pumpEventQueue();
      expect(updater.log, ['start', 'fetch 0.56.0 quietly']);
      // It did not work. Not again and again.
      updater.set(UpdateStep.none);
      settings.theme = ThemeChoice.light;
      await pumpEventQueue();
      expect(updater.log, hasLength(2));
      settings.latestVersion = '0.57.0';
      expect(updater.log.last, 'fetch 0.57.0 quietly');
    });

    Future<UpdateCheck> start(
      WidgetTester tester, {
      bool isManaged = false,
    }) async {
      tester.view
        ..physicalSize = const Size(1280, 800)
        ..devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      settings.latestVersion = '0.56.0';
      final updates = check(isManaged: isManaged);
      addTearDown(updates.dispose);
      await tester.pumpWidget(EditorApp(settings: settings, updates: updates));
      await tester.pumpAndSettle();
      return updates;
    }

    testWidgets('the dashboard goes along from the first click to the end', (
      tester,
    ) async {
      await start(tester);
      Future<void> tap(String label) async {
        await tester.tap(
          find.descendant(
            of: find.byType(UpdateNote),
            matching: find.byWidgetPredicate(
              (widget) =>
                  widget is PpButton && widget.label == label ||
                  widget is PpIconButton && widget.label == label,
            ),
          ),
        );
        await tester.pumpAndSettle();
      }

      await tap('Install');
      expect(updater.log.last, 'fetch 0.56.0');
      updater.set(UpdateStep.loading, progress: 0.25);
      await tester.pumpAndSettle();
      expect(find.text('Loading Punktir 0.56.0…'), findsOneWidget);
      await tap('Cancel');
      expect(updater.log.last, 'cancel');
      updater.set(UpdateStep.ready);
      await tester.pumpAndSettle();
      expect(find.text('Punktir 0.56.0 is ready'), findsOneWidget);
      await tap('Restart now');
      expect(updater.log.last, 'restart');
      updater.set(UpdateStep.failed, problem: 'Full');
      await tester.pumpAndSettle();
      expect(find.text('Full'), findsOneWidget);
      await tap('Close');
      expect(find.text('Punktir 0.56.0 is available'), findsOneWidget);
      // A copy that cannot replace itself leads to the page.
      updater
        ..isAble = false
        ..set(UpdateStep.ready)
        ..set(UpdateStep.none);
      await tester.pumpAndSettle();
      expect(find.text('INSTALL'), findsNothing);
    });

    testWidgets('the menu shows the same', (tester) async {
      await start(tester);
      final context = tester.element(find.byType(UpdateNote));
      unawaited(lookForUpdates(context));
      await tester.pumpAndSettle();
      Finder button(String label) => find.byWidgetPredicate(
        (widget) => widget is PpButton && widget.label == label,
      );
      // The note has one too.
      await tester.tap(button('Install').last);
      expect(updater.log.last, 'fetch 0.56.0');
      updater.set(UpdateStep.loading, progress: 0.5);
      await tester.pumpAndSettle();
      expect(button('Go on working'), findsOneWidget);
      updater.set(UpdateStep.ready);
      await tester.pumpAndSettle();
      await tester.tap(button('Later'));
      await tester.pumpAndSettle();
      expect(button('Later'), findsNothing);
      expect(updater.log.last, 'fetch 0.56.0');
    });

    testWidgets('on Linux, the system does it', (tester) async {
      await start(tester, isManaged: true);
      const text = 'Your system installs it together with its other updates.';
      expect(find.text(text), findsOneWidget);
      expect(find.text('DOWNLOAD'), findsNothing);
      unawaited(lookForUpdates(tester.element(find.byType(UpdateNote))));
      await tester.pumpAndSettle();
      expect(find.text(text), findsNWidgets(2));
    });

    testWidgets('on Android, the last step is another one', (tester) async {
      updater.comesBack = false;
      await start(tester);
      updater.set(UpdateStep.ready);
      await tester.pumpAndSettle();
      await tester.tap(
        find.byWidgetPredicate(
          (widget) => widget is PpButton && widget.label == 'Install now',
        ),
      );
      expect(updater.log.last, 'restart');
      expect(find.textContaining('Android asks'), findsOneWidget);
      await tester.tap(find.text('Settings'));
      await tester.pumpAndSettle();
      expect(find.text('Load new versions automatically'), findsOneWidget);
    });

    testWidgets('the settings can let it do everything', (tester) async {
      await start(tester);
      await tester.tap(find.text('Settings'));
      await tester.pumpAndSettle();
      final box = find.text('Install new versions automatically');
      await tester.ensureVisible(box);
      await tester.tap(box);
      await tester.pumpAndSettle();
      expect(settings.installsUpdates, isTrue);
      updater.isAble = false;
      updater.set(UpdateStep.ready);
      updater.set(UpdateStep.none);
      await tester.pumpAndSettle();
      expect(box, findsNothing);
    });

    testWidgets('files open again after the restart', (tester) async {
      tester.view
        ..physicalSize = const Size(1440, 900)
        ..devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      final folder = Directory.systemTemp.createTempSync('pp-updates-');
      addTearDown(() => folder.deleteSync(recursive: true));
      final path = '${folder.path}/Home.penpot';
      File('assets/demo.penpot').copySync(path);
      var title = '';
      messenger.setMockMethodCallHandler(DesktopWindow.channel, (call) async {
        if (call.method == 'window') {
          title = '${(call.arguments as Map<Object?, Object?>)['title']}';
        }
        return null;
      });
      addTearDown(
        () => messenger.setMockMethodCallHandler(DesktopWindow.channel, null),
      );

      Future<void> run(bool Function() isDone) async {
        for (var i = 0; i < 200 && !isDone(); i++) {
          await tester.runAsync(
            () => Future<void>.delayed(const Duration(milliseconds: 20)),
          );
          await tester.pump(const Duration(milliseconds: 20));
        }
        expect(isDone(), isTrue);
      }

      Future<void> open(String name, {List<String> files = const []}) async {
        await tester.pumpWidget(const SizedBox());
        updater = _Updater();
        final updates = check();
        addTearDown(updates.dispose);
        await tester.pumpWidget(
          EditorApp(
            key: ValueKey(name),
            settings: settings,
            updates: updates,
            files: files,
            kept: KeptTabs.locked(
              window: name,
              folder: () async => folder,
              isOwnProcess: (_) => false,
            ),
            recent: RecentFiles(
              file: () async => File('${folder.path}/recent'),
            ),
          ),
        );
      }

      Future<void> quit() async {
        AppExitResponse? answer;
        unawaited(
          tester.binding.handleRequestAppExit().then((a) => answer = a),
        );
        await run(() => answer != null);
        expect(answer, AppExitResponse.exit);
      }

      // The file is called “Home.penpot”, its content “Demo”.
      bool hasFile() =>
          title.startsWith('Demo') &&
          find.byType(EditorViewport).evaluate().isNotEmpty;

      await open('1-a', files: [path]);
      await run(hasFile);
      updater.set(UpdateStep.restarting);
      await quit();
      expect(updater.log.last, 'leave');
      expect(
        folder
            .listSync(recursive: true)
            .where((file) => file.path.endsWith('.penpot')),
        hasLength(1),
        reason: 'only the place, not the content',
      );

      title = '';
      await open('2-b');
      await run(hasFile);
      expect(find.byType(TabStrip), findsOneWidget);
      // Without a restart nothing comes back.
      await quit();
      title = '';
      await open('3-c');
      await run(() => title.isNotEmpty);
      for (var i = 0; i < 20; i++) {
        await tester.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 20)),
        );
        await tester.pump(const Duration(milliseconds: 20));
      }
      expect(hasFile(), isFalse);
      await tester.pumpWidget(const SizedBox());
      await tester.pump(const Duration(seconds: 10));
    }, variant: TargetPlatformVariant.only(TargetPlatform.windows));
  });
}

/// Only notes what the app wants from it.
class _Updater extends Updater {
  final List<String> log = [];

  @override
  bool isAble = true;

  @override
  bool comesBack = true;

  @override
  bool get installsOnQuit => comesBack;

  void set(UpdateStep step, {double? progress, String? problem}) => show(
    UpdateState(
      step,
      version: step == UpdateStep.none ? null : '0.56.0',
      progress: progress,
      problem: problem,
    ),
  );

  @override
  Future<void> start() async => log.add('start');

  @override
  Future<void> fetch(String version, {bool isQuiet = false}) async {
    log.add('fetch $version${isQuiet ? ' quietly' : ''}');
    set(UpdateStep.loading);
  }

  @override
  void cancel() {
    log.add('cancel');
    set(UpdateStep.none);
  }

  @override
  Future<void> restart() async => log.add('restart');

  @override
  Future<void> leave() async => log.add('leave');
}
