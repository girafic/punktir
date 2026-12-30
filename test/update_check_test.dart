import 'dart:io';

import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:punktir/main.dart';
import 'package:punktir/platform/settings.dart';
import 'package:punktir/platform/update_check.dart';
import 'package:punktir/ui/controls.dart';
import 'package:punktir/ui/updates.dart';

/// Looking for newer versions. The test answers for GitHub.
void main() {
  late AppSettings settings;
  late int asked;
  late DateTime now;
  late String? latest;

  UpdateCheck checkWith({String current = '0.51.0'}) {
    final check = UpdateCheck(
      settings,
      current: current,
      now: () => now,
      ask: (uri) async {
        asked++;
        expect(uri.toString(), endsWith('/girafic/punktir/releases/latest'));
        return latest ?? (throw const SocketException('off'));
      },
    );
    addTearDown(check.dispose);
    return check;
  }

  setUp(() {
    settings = AppSettings();
    asked = 0;
    now = DateTime.utc(2027, 1, 10, 12);
    latest = '0.52.0';
  });

  test('knows which version is newer', () {
    for (final (current, latest, isNewer) in const [
      ('0.51.0', '0.52.0', true),
      ('0.51.0', '0.51.1', true),
      ('0.51.0', '1.0', true),
      ('0.9.0', '0.10.0', true),
      ('0.51.0', '0.51.0', false),
      ('0.51.0', '0.51', false),
      // Built from the sources, ahead of the release.
      ('0.52.0', '0.51.0', false),
    ]) {
      settings.latestVersion = latest;
      expect(
        checkWith(current: current).newer,
        isNewer ? latest : null,
        reason: '$current, $latest',
      );
    }
  });

  test('reads the version from the address of the release', () {
    const start = 'https://github.com/girafic/punktir/releases';
    expect(UpdateCheck.versionIn('$start/tag/v0.52.0'), '0.52.0');
    // No release at all, a trial version, no answer.
    expect(UpdateCheck.versionIn(start), isNull);
    expect(UpdateCheck.versionIn('$start/tag/v0.52.0-beta'), isNull);
    expect(UpdateCheck.versionIn(null), isNull);
  });

  test('only takes the address, without following it', () async {
    // The test environment answers on its own otherwise.
    final overrides = HttpOverrides.current;
    HttpOverrides.global = null;
    addTearDown(() => HttpOverrides.global = overrides);
    final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    addTearDown(() => server.close(force: true));
    final seen = <String>[];
    server.listen((request) {
      seen.add('${request.method} ${request.uri.path}');
      expect(request.headers.value('user-agent'), 'Punktir');
      request.response
        ..statusCode = HttpStatus.found
        ..headers.set('location', '/girafic/punktir/releases/tag/v0.52.0')
        ..close();
    });
    final latest = Uri.parse('http://127.0.0.1:${server.port}/latest');
    expect(await UpdateCheck.askGitHub(latest), '0.52.0');
    expect(seen, ['HEAD /latest']);
  });

  test('asks once a day', () async {
    final check = checkWith();
    await check.lookIfDue();
    await check.lookIfDue();
    expect(asked, 1);
    expect(check.newer, '0.52.0');
    // Another window or the next start.
    await checkWith().lookIfDue();
    expect(asked, 1);
    now = now.add(const Duration(hours: 25));
    await check.lookIfDue();
    expect(asked, 2);
    // The clock was wrong the last time.
    now = now.subtract(const Duration(days: 400));
    await check.lookIfDue();
    expect(asked, 3);
  });

  test('does not ask when it is turned off, only on request', () async {
    settings.looksForUpdates = false;
    final check = checkWith();
    await check.lookIfDue();
    expect(asked, 0);
    await check.look();
    expect(asked, 1);
  });

  test('stays quiet without a connection, but not on request', () async {
    latest = null;
    final check = checkWith();
    await check.lookIfDue();
    await check.lookIfDue();
    expect(asked, 1);
    expect(check.newer, isNull);
    await expectLater(check.look(), throwsA(isA<IOException>()));
  });

  test('a skipped version comes back with the next one', () async {
    final check = checkWith();
    var told = 0;
    check.addListener(() => told++);
    await check.look();
    expect(check.isNews, isTrue);
    check.skip();
    expect(check.isNews, isFalse);
    expect(check.newer, '0.52.0');
    expect(told, 2);
    settings.latestVersion = '0.53.0';
    expect(check.isNews, isTrue);
  });

  test('what came out is there after a restart', () async {
    final folder = Directory.systemTemp.createTempSync('punktir');
    addTearDown(() => folder.deleteSync(recursive: true));
    Future<File> file() async => File('${folder.path}/settings.json');
    settings = AppSettings(file: file);
    await checkWith().look();
    await settings.saved;
    settings = AppSettings(file: file);
    await settings.load();
    final check = checkWith();
    expect(check.newer, '0.52.0');
    await check.lookIfDue();
    expect(asked, 1);
  });

  group('In the app', () {
    Future<void> start(WidgetTester tester, {UpdateCheck? updates}) async {
      tester.view
        ..physicalSize = const Size(1280, 800)
        ..devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      await tester.pumpWidget(EditorApp(settings: settings, updates: updates));
      await tester.pumpAndSettle();
    }

    testWidgets('the dashboard points to it until someone skips it', (
      tester,
    ) async {
      final check = checkWith();
      await start(tester, updates: check);
      expect(find.text('Punktir 0.52.0 is available'), findsNothing);
      await check.look();
      await tester.pumpAndSettle();
      expect(find.text('Punktir 0.52.0 is available'), findsOneWidget);
      await tester.tap(find.bySemanticsLabel('Skip this version'));
      await tester.pumpAndSettle();
      expect(find.text('Punktir 0.52.0 is available'), findsNothing);
      expect(settings.skippedVersion, '0.52.0');
    });

    testWidgets('the settings look for it on request', (tester) async {
      final check = checkWith(current: '0.52.0');
      await start(tester, updates: check);
      await tester.tap(find.text('Settings'));
      await tester.pumpAndSettle();
      final button = find.byWidgetPredicate(
        (widget) => widget is PpButton && widget.label == 'Check for updates',
      );
      await tester.ensureVisible(button);
      await tester.tap(button);
      await tester.pumpAndSettle();
      expect(
        find.text('Punktir 0.52.0 is the latest version.'),
        findsOneWidget,
      );
      latest = null;
      await tester.tap(button);
      await tester.pumpAndSettle();
      expect(find.text('GitHub cannot be reached.'), findsOneWidget);
      latest = '0.53.0';
      await tester.tap(button);
      await tester.pumpAndSettle();
      expect(find.text('Punktir 0.53.0 is available'), findsNWidgets(2));
      expect(button, findsNothing);

      await tester.tap(find.text('Look for a new version once a day'));
      await tester.pumpAndSettle();
      expect(settings.looksForUpdates, isFalse);
    });

    testWidgets('without it nothing about updates shows up', (tester) async {
      settings.latestVersion = '99.0';
      await start(tester);
      expect(find.byType(UpdateNote), findsOneWidget);
      expect(find.textContaining('is available'), findsNothing);
      await tester.tap(find.text('Settings'));
      await tester.pumpAndSettle();
      expect(find.byType(UpdateField), findsNothing);
    });
  });
}
