import 'dart:io';
import 'dart:ui';

import 'package:flutter_test/flutter_test.dart';
import 'package:punktir/editor/editor_controller.dart';
import 'package:punktir/editor/prototype_editor.dart';
import 'package:punktir/editor/prototype_player.dart';
import 'package:punktir/editor/shape_factory.dart';
import 'package:punktir/format/penpot_package.dart';
import 'package:punktir/model/document.dart';
import 'package:punktir/model/interaction.dart';
import 'package:punktir/model/shape.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late EditorController editor;
  PenpotPage page() => editor.page!;
  Shape shape(String id) => page()[id]!;
  List<Interaction> links(String id) => Interaction.of(shape(id));

  /// Boards `start` and `target`, 300 × 600, beside them `menu`, 200 × 100.
  /// `button` is in `start`, `close` is in `menu`. `free` is in no board.
  setUp(() {
    final demo = PenpotPackage.decode(
      File('assets/demo.penpot').readAsBytesSync(),
    );
    final root = demo.pages.first.root;
    Shape make(
      String id,
      EditorTool tool,
      Rect rect,
      Shape parent, [
      List<String>? children,
    ]) => createShape(
      id: id,
      tool: tool,
      rect: rect,
      parent: parent,
    ).patched({'name': id, 'shapes': ?children});
    final start = make(
      'start',
      EditorTool.board,
      const Rect.fromLTWH(0, 0, 300, 600),
      root,
      ['button'],
    );
    final menu = make(
      'menu',
      EditorTool.board,
      const Rect.fromLTWH(800, 0, 200, 100),
      root,
      ['close'],
    );
    final all = [
      root.patched({
        'shapes': ['start', 'target', 'menu', 'free'],
      }),
      start,
      make(
        'target',
        EditorTool.board,
        const Rect.fromLTWH(400, 0, 300, 600),
        root,
      ),
      menu,
      make(
        'button',
        EditorTool.rect,
        const Rect.fromLTWH(20, 500, 100, 40),
        start,
      ),
      make(
        'close',
        EditorTool.rect,
        const Rect.fromLTWH(810, 10, 20, 20),
        menu,
      ),
      make(
        'free',
        EditorTool.rect,
        const Rect.fromLTWH(0, 700, 100, 100),
        root,
      ),
    ];
    editor = EditorController()
      ..open(
        PenpotDocument(
          name: 'Test',
          pages: [
            PenpotPage(
              fileId: demo.pages.first.fileId,
              meta: {...demo.pages.first.meta}..remove('flows'),
              objects: {for (final shape in all) shape.id: shape},
            ),
          ],
          entries: demo.entries,
          mediaToObject: demo.mediaToObject,
        ),
      );
  });
  tearDown(() => editor.dispose());

  group('Links', () {
    test('create a flow the first time', () {
      editor.prototype.add('button', destination: 'target');
      expect(links('button').single.json, {
        'eventType': 'click',
        'actionType': 'navigate',
        'preserveScroll': false,
        'positionRelativeTo': 'button',
        'destination': 'target',
      });
      final flow = editor.prototype.flows.single;
      expect((flow.name, flow.board), ('Flow-1', 'start'));

      // From the target on it is the same flow.
      editor.prototype.add('target', destination: 'menu');
      expect(editor.prototype.flows, hasLength(1));

      editor.undo();
      editor.undo();
      expect(links('button'), isEmpty);
      expect(editor.prototype.flows, isEmpty);
    });

    test('only start from boards', () {
      expect(PrototypeEditor.canLink(shape('free')), isFalse);
      expect(PrototypeEditor.canLink(shape('button')), isTrue);
      expect(
        editor.prototype.targetsFor(shape('button')).map((s) => s.id),
        unorderedEquals(['target', 'menu']),
      );
    });

    test('keep values when the action changes', () {
      final prototype = editor.prototype..add('button', destination: 'target');
      prototype.update('button', 0, (l) => l.withAnimationType('push'));
      expect(links('button').single.animation!.type, 'push');
      prototype.update('button', 0, (l) => l.withAction('open-overlay'));
      final overlay = links('button').single;
      expect(overlay.animation, isNull, reason: 'there is no push there');
      expect(overlay.overlayPosType, 'center');
      prototype.update('button', 0, (l) => l.withAction('prev-screen'));
      expect(links('button').single.target, isNull);
      prototype.update('button', 0, (l) => l.withAction('navigate'));
      expect(links('button').single.target, 'target');
    });

    test('drag on the canvas', () {
      final prototype = editor.prototype..isActive = true;
      prototype
        ..beginLink('button', null, const Offset(120, 520))
        ..moveLink(const Offset(500, 300));
      expect(prototype.draft!.boardId, 'target');
      // Nothing leads to the own board.
      prototype.moveLink(const Offset(100, 100));
      expect(prototype.draft!.boardId, isNull);
      prototype
        ..moveLink(const Offset(900, 50))
        ..finishLink(moved: true);
      expect(links('button').single.destination, 'menu');

      prototype
        ..beginLink('button', 0, Offset.zero)
        ..moveLink(const Offset(500, 300))
        ..finishLink(moved: true);
      expect(links('button').single.destination, 'target');

      // A click changes nothing, releasing in empty space detaches the link.
      prototype
        ..beginLink('button', 0, Offset.zero)
        ..finishLink(moved: false);
      expect(links('button'), hasLength(1));
      prototype
        ..beginLink('button', 0, Offset.zero)
        ..moveLink(const Offset(500, 900))
        ..finishLink(moved: true);
      expect(links('button'), isEmpty);
    });

    test('are still there after saving', () async {
      editor.open(
        PenpotPackage.decode(File('assets/demo.penpot').readAsBytesSync()),
      );
      String idOf(String name) =>
          page().objects.values.firstWhere((s) => s.name == name).id;
      final from = idOf('Title');
      final to = idOf('Strokes');
      editor.prototype.add(from, destination: to);
      final saved = PenpotPackage.decode(
        await PenpotPackage.write(editor.document!),
      ).pages.first;
      expect(Interaction.of(saved[from]!).single.destination, to);
      expect(flowsOf(saved).single.board, saved[from]!.json['frameId']);
    });
  });

  test('rename, sort and remove flows', () {
    final prototype = editor.prototype
      ..addFlow('start', name: 'Flow-10')
      ..addFlow('target', name: 'Flow-9')
      ..addFlow('target');
    expect(prototype.flows.map((f) => f.name), ['Flow-9', 'Flow-10']);
    final id = prototype.flowFrom('target')!.id;
    prototype
      ..renameFlow(id, '  ')
      ..renameFlow(id, 'Login ');
    expect(prototype.flowFrom('target')!.name, 'Login');
    prototype.removeFlow(id);
    expect(prototype.flows.single.board, 'start');
  });

  test('web addresses', () {
    expect(Interaction.normalizeUrl('penpot.app'), 'http://penpot.app');
    expect(Interaction.normalizeUrl('localhost:3000'), 'http://localhost:3000');
    expect(Interaction.normalizeUrl(' https://a.de/b '), 'https://a.de/b');
    for (final bad in ['', 'a b', 'javascript:alert(1)', 'file:///etc']) {
      expect(Interaction.normalizeUrl(bad), isNull, reason: bad);
    }
  });

  group('Playing', () {
    void link(String id, Interaction Function(Interaction link) edit) {
      final index = links(id).length;
      editor.prototype
        ..add(id)
        ..update(id, index, edit);
    }

    late List<String> opened;
    PrototypePlayer play([String board = 'start']) {
      opened = [];
      final player = PrototypePlayer(page(), boardId: board, onUrl: opened.add);
      addTearDown(player.dispose);
      return player;
    }

    const onButton = Offset(50, 520);

    test('leads to the target and back', () {
      link('button', (l) => l.withDestination('target'));
      link('target', (l) => l.withAction('prev-screen'));
      final player = play();
      expect(player.boards.map((b) => b.id), ['start', 'target', 'menu']);
      expect(player.isActionable(player.board, onButton), isTrue);
      expect(player.press(player.board, const Offset(250, 100)), isFalse);
      expect(player.press(player.board, onButton), isTrue);
      expect(player.board.id, 'target');
      expect(player.change, isNull);
      expect(player.press(player.board, const Offset(500, 100)), isTrue);
      expect(player.board.id, 'start');
    });

    test('remembers the transition until it is done', () {
      link(
        'button',
        (l) => l
            .withDestination('target')
            .withAnimationType('slide')
            .withAnimation({'direction': 'up', 'way': 'out'}),
      );
      final player = play()..press(shape('start'), onButton);
      final change = player.change!;
      expect(change.from.id, 'start');
      expect(change.animation.isOut, isTrue);
      expect(change.animation.vector, const Offset(0, -1));
      expect(change.animation.reversed.direction, 'down');
      player.changed();
      expect(player.change, isNull);
    });

    test('opens overlays in their place', () {
      Offset placeFor(String type) {
        editor.prototype.replace('button', const []);
        link(
          'button',
          (l) => l
              .withAction('open-overlay')
              .withDestination('menu')
              .withOverlayPosType(type, shape('button'), page())
              .withRelativeTo(type == 'manual' ? 'button' : null),
        );
        final player = play()..press(shape('start'), onButton);
        return player.overlays.single.at;
      }

      expect(placeFor('center'), const Offset(50, 250));
      expect(placeFor('top-left'), Offset.zero);
      expect(placeFor('bottom-right'), const Offset(100, 500));
      expect(placeFor('manual'), const Offset(50, 250));
    });

    test('closes overlays from inside and outside', () {
      link(
        'button',
        (l) => l
            .withAction('open-overlay')
            .withDestination('menu')
            .withClosesOutside(true)
            .withAnimationType('slide'),
      );
      link('close', (l) => l.withAction('close-overlay'));
      final player = play()..press(shape('start'), onButton);
      expect(player.overlays, hasLength(1));
      // It does not open a second time.
      player.press(shape('start'), onButton);
      expect(player.overlays, hasLength(1));
      player.press(shape('menu'), const Offset(815, 15));
      expect(player.overlays, isEmpty);

      player.press(shape('start'), onButton);
      final overlay = player.overlays.single;
      player.clickOutside(overlay);
      expect(overlay.closing!.direction, 'left');
      expect(
        player.overlays,
        hasLength(1),
        reason: 'the movement is still running',
      );
      player.closed(overlay);
      expect(player.overlays, isEmpty);
    });

    test('entering with the mouse and leaving again', () {
      link(
        'button',
        (l) => l
            .withEvent('mouse-enter')
            .withAction('open-overlay')
            .withDestination('menu'),
      );
      link(
        'button',
        (l) => l
            .withEvent('mouse-leave')
            .withAction('close-overlay')
            .withDestination('menu'),
      );
      final player = play()..hover(shape('start'), onButton);
      expect(player.overlays, hasLength(1));
      player.hover(shape('start'), const Offset(250, 100));
      expect(player.overlays, isEmpty);
    });

    testWidgets('waits for delays and cancels them', (tester) async {
      link(
        'start',
        (l) =>
            l.withEvent('after-delay').withDelay(400).withDestination('target'),
      );
      final player = PrototypePlayer(page(), boardId: 'start', onUrl: (_) {});
      await tester.pump(const Duration(milliseconds: 390));
      expect(player.board.id, 'start');
      await tester.pump(const Duration(milliseconds: 20));
      expect(player.board.id, 'target');

      player
        ..goTo('start')
        ..goTo('menu');
      await tester.pump(const Duration(seconds: 1));
      expect(player.board.id, 'menu');
      player.dispose();
    });

    test('only opens web addresses', () {
      link('button', (l) => l.withAction('open-url').withUrl('penpot.app'));
      play().press(shape('start'), onButton);
      expect(opened, ['http://penpot.app']);
      editor.prototype.update('button', 0, (l) => l.withUrl('file:///etc'));
      play().press(shape('start'), onButton);
      expect(opened, isEmpty);
    });

    test('only shows hidden boards on purpose', () {
      editor.apply('Test', {
        'target': shape('target').patched({'hideInViewer': true}),
      });
      expect(play().boards.map((b) => b.id), ['start', 'menu']);
      expect(play('target').board.id, 'target');
    });

    test('separates what stays in place when scrolling', () {
      expect(scrollLayers(page(), shape('start')).fixed, isNull);
      editor.apply('Test', {
        'button': shape('button').patched({'fixedScroll': true}),
      });
      final layers = scrollLayers(page(), shape('start'));
      expect(layers.scrolling['button']!.hidden, isTrue);
      expect(layers.fixed!['button']!.hidden, isFalse);
      expect(layers.fixed!['start']!.rawFills, isEmpty);
      expect(isFixed(page(), 'start'), isTrue);
      expect(isFixed(page(), 'target'), isFalse);
    });
  });
}
