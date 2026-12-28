import 'dart:convert';

import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:punktir/ui/system_page.dart';

/// A single pixel.
final Uint8List _png = base64Decode(
  'iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAADUlEQVR42mNk+M9QDwADhgGA'
  'WjR9awAAAABJRU5ErkJggg==',
);

void main() {
  late List<MethodCall> calls;
  late bool isMissing;

  setUp(() {
    calls = [];
    isMissing = false;
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(SystemPage.channel, (call) async {
          calls.add(call);
          if (call.method == 'create' && isMissing) {
            throw PlatformException(code: 'missing');
          }
          return call.method == 'picture' ? _png : null;
        });
  });
  tearDown(
    () => TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(SystemPage.channel, null),
  );

  Map<Object?, Object?> place() =>
      calls.lastWhere((call) => call.method == 'place').arguments as Map;

  Widget app(Widget home) => Directionality(
    textDirection: TextDirection.ltr,
    child: MediaQuery(
      data: const MediaQueryData(),
      child: Navigator(
        onGenerateRoute: (_) =>
            PageRouteBuilder<void>(pageBuilder: (_, _, _) => home),
      ),
    ),
  );

  testWidgets('follows its place and goes for what is above it', (
    tester,
  ) async {
    final left = ValueNotifier(10.0);
    addTearDown(left.dispose);
    int? id;
    await tester.pumpWidget(
      app(
        ValueListenableBuilder(
          valueListenable: left,
          builder: (context, left, child) => Stack(
            children: [
              Positioned(
                left: left,
                top: 20,
                width: 300,
                height: 200,
                child: child!,
              ),
            ],
          ),
          child: SystemPage(
            options: const {'html': 'Hello'},
            onCreated: (value) => id = value,
            problem: (_) => const Text('Missing'),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
    expect(calls.first.method, 'create');
    expect(calls.first.arguments, {'id': id, 'html': 'Hello'});
    expect(place(), {
      'id': id,
      'x': 10.0,
      'y': 20.0,
      'width': 300.0,
      'height': 200.0,
      'visible': true,
    });

    left.value = 50;
    await tester.pump();
    expect(place()['x'], 50.0);

    // The page itself reaches nothing of this click.
    await tester.tapAt(const Offset(700, 500));
    expect(calls.last.method, 'keyboard');

    final navigator = tester.state<NavigatorState>(find.byType(Navigator));
    navigator
        .push(
          RawDialogRoute<void>(
            transitionDuration: Duration.zero,
            pageBuilder: (_, _, _) => const Text('Menu'),
          ),
        )
        .ignore();
    await tester.pump();
    // Until the picture is there, the page stays.
    expect(place()['visible'], isTrue);
    for (var i = 0; i < 20 && place()['visible'] == true; i++) {
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 20)),
      );
      await tester.pump();
    }
    expect(find.byType(Image), findsOneWidget);
    expect(place()['visible'], isFalse);

    navigator.pop();
    await tester.pumpAndSettle();
    expect(place()['visible'], isTrue);
    expect(find.byType(Image), findsNothing);

    await tester.pumpWidget(const SizedBox());
    expect(calls.last.method, 'close');
    expect(calls.last.arguments, id);
  });

  testWidgets('is hidden in a tab at the back', (tester) async {
    final isActive = ValueNotifier(true);
    addTearDown(isActive.dispose);
    await tester.pumpWidget(
      app(
        ValueListenableBuilder(
          valueListenable: isActive,
          builder: (context, isActive, child) => Offstage(
            offstage: !isActive,
            child: TickerMode(enabled: isActive, child: child!),
          ),
          child: SystemPage(
            options: const {},
            onCreated: (_) {},
            problem: (_) => const SizedBox(),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
    expect(place()['visible'], isTrue);
    isActive.value = false;
    await tester.pump();
    expect(place()['visible'], isFalse);
    isActive.value = true;
    await tester.pump();
    expect(place()['visible'], isTrue);
  });

  testWidgets('says so if the system cannot show pages', (tester) async {
    isMissing = true;
    await tester.pumpWidget(
      app(
        SystemPage(
          options: const {},
          onCreated: (_) {},
          problem: (_) => const Text('Missing'),
        ),
      ),
    );
    await tester.pumpAndSettle();
    expect(find.text('Missing'), findsOneWidget);
    expect(calls.where((call) => call.method == 'place'), isEmpty);
  });
}
