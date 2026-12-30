import 'dart:io';
import 'dart:ui' as ui;

import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:punktir/main.dart';
import 'package:punktir/platform/settings.dart';
import 'package:punktir/ui/controls.dart';
import 'package:punktir/ui/news.dart';
import 'package:punktir/ui/theme.dart';

/// The window after an update. If a test in the first group fails, the news of
/// a version are missing: CONTRIBUTING.md says how to make them.
void main() {
  group('Every version', () {
    test('has its news', () {
      expect(allNews.first.version, kAppVersion);
      expect(allNews.first.summary, isNotEmpty);
      for (final news in allNews) {
        expect(news.pages, isNotEmpty, reason: news.version);
        expect(
          File('CHANGELOG.md').readAsStringSync(),
          contains('## ${news.version}\n'),
        );
      }
    });

    test('has pictures that move, and no others are left', () async {
      final names = {
        // Only the latest version is shown with a start.
        '${allNews.first.version}-start',
        for (final news in allNews)
          for (final page in news.pages) '${news.version}-${page.picture}',
      };
      var size = 0;
      for (final name in names) {
        for (final isStill in [false, true]) {
          final file = File('assets/news/$name${isStill ? '-still' : ''}.webp');
          expect(file.existsSync(), isTrue, reason: file.path);
          size += file.lengthSync();
          final codec = await ui.instantiateImageCodec(file.readAsBytesSync());
          expect(
            codec.frameCount,
            isStill ? 1 : greaterThan(20),
            reason: file.path,
          );
          if (!isStill) expect(codec.repetitionCount, -1, reason: file.path);
          final image = (await codec.getNextFrame()).image;
          // Twice the size of the picture in Penpot, for sharp screens.
          expect((image.width, image.height), (648, 992), reason: file.path);
          image.dispose();
          codec.dispose();
        }
      }
      expect({
        for (final file in Directory('assets/news').listSync())
          file.uri.pathSegments.last.replaceAll(
            RegExp(r'(-still)?\.webp$'),
            '',
          ),
      }, names);
      // Everyone downloads them. Older versions have to go at some point.
      expect(size, lessThan(5 << 20));
    });

    test('is only news for older ones', () {
      expect(newsSince(kAppVersion), isEmpty);
      expect(newsSince('999.0'), isEmpty);
      expect(newsSince('0.1.0'), hasLength(allNews.length));
      expect(newsSince(null), hasLength(allNews.length));
    });
  });

  test('knows whether the app has run here before', () async {
    final folder = Directory.systemTemp.createTempSync('punktir');
    addTearDown(() => folder.deleteSync(recursive: true));
    expect(await AppSettings.isFirstStart(folder: folder), isTrue);
    // Android puts files of its own there.
    File('${folder.path}/profileInstalled').createSync();
    expect(await AppSettings.isFirstStart(folder: folder), isTrue);
    Directory('${folder.path}/fonts').createSync();
    expect(await AppSettings.isFirstStart(folder: folder), isFalse);
  });

  group('The window', () {
    late AppSettings settings;
    setUp(() => settings = AppSettings());
    const onDesktop = TargetPlatformVariant({
      TargetPlatform.linux,
      TargetPlatform.macOS,
    });

    final title = find.text('What’s new in Punktir?');

    Future<void> start(
      WidgetTester tester, {
      Size size = const Size(1280, 800),
      bool showsNews = true,
    }) async {
      tester.view
        ..physicalSize = size
        ..devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      await tester.pumpWidget(
        EditorApp(key: UniqueKey(), settings: settings, showsNews: showsNews),
      );
      await tester.pumpAndSettle();
    }

    Finder button(String label) => find.byWidgetPredicate(
      (widget) => widget is PpButton && widget.label == label,
    );

    String pictureOf(WidgetTester tester) => [
      for (final image in tester.widgetList<Image>(find.byType(Image)))
        if (image.image case AssetImage(:final assetName)) assetName,
    ].singleWhere((name) => name.startsWith('assets/news/'));

    testWidgets('comes once after an update', (tester) async {
      settings.seenVersion = '0.50.1';
      await start(tester);
      expect(title, findsOneWidget);
      expect(settings.seenVersion, kAppVersion);
      expect(pictureOf(tester), 'assets/news/$kAppVersion-start.webp');

      final pages = allNews.expand((news) => news.pages).toList();
      for (final page in pages) {
        await tester.tap(button('Continue'));
        await tester.pumpAndSettle();
        expect(find.text(page.title), findsOneWidget);
        expect(pictureOf(tester), endsWith('-${page.picture}.webp'));
      }
      // A dot leads back, the arrow keys do too.
      await tester.tap(find.bySemanticsLabel(pages.first.title));
      await tester.pumpAndSettle();
      expect(find.text(pages.first.title), findsOneWidget);
      await tester.sendKeyEvent(LogicalKeyboardKey.arrowRight);
      await tester.pumpAndSettle();
      expect(find.text(pages[1].title), findsOneWidget);
      await tester.tap(find.bySemanticsLabel(pages.last.title));
      await tester.pumpAndSettle();
      await tester.tap(button('Let’s go'));
      await tester.pumpAndSettle();
      expect(find.text(pages.last.title), findsNothing);

      await start(tester);
      expect(title, findsNothing);
    }, variant: onDesktop);

    testWidgets('comes after versions that did not have it', (tester) async {
      await start(tester);
      expect(title, findsOneWidget);
      await tester.sendKeyEvent(LogicalKeyboardKey.escape);
      await tester.pumpAndSettle();
      expect(title, findsNothing);
    }, variant: onDesktop);

    testWidgets('can be closed on every page', (tester) async {
      final close = find.byWidgetPredicate(
        (widget) => widget is PpIconButton && widget.label == 'Close',
      );
      final count = allNews.expand((news) => news.pages).length;
      for (var pages = 0; pages <= count; pages++) {
        settings.seenVersion = '0.50.1';
        await start(tester, size: Size(pages.isEven ? 1280 : 500, 800));
        for (var i = 0; i < pages; i++) {
          await tester.tap(button('Continue'));
          await tester.pumpAndSettle();
        }
        await tester.tap(close);
        await tester.pumpAndSettle();
        expect(close, findsNothing);
        await start(tester);
        expect(close, findsNothing, reason: 'it does not come back');
      }
      // A click beside it does the same.
      settings.seenVersion = '0.50.1';
      await start(tester);
      await tester.tapAt(const Offset(20, 400));
      await tester.pumpAndSettle();
      expect(title, findsNothing);
    }, variant: onDesktop);

    testWidgets('does not come to someone who is new', (tester) async {
      settings.seenVersion = kAppVersion;
      await start(tester);
      expect(title, findsNothing);
    }, variant: onDesktop);

    testWidgets('fits into small windows, without animation too', (
      tester,
    ) async {
      tester.platformDispatcher.accessibilityFeaturesTestValue =
          const FakeAccessibilityFeatures(disableAnimations: true);
      addTearDown(
        tester.platformDispatcher.clearAccessibilityFeaturesTestValue,
      );
      await start(tester, size: const Size(500, 480));
      expect(pictureOf(tester), 'assets/news/$kAppVersion-start-still.webp');
      while (button('Continue').evaluate().isNotEmpty) {
        await tester.tap(button('Continue'));
        await tester.pumpAndSettle();
      }
      expect(button('Let’s go'), findsOneWidget);
    }, variant: onDesktop);
  });
}
