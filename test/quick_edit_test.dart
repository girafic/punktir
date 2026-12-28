import 'dart:io';
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:punktir/editor/editor_controller.dart';
import 'package:punktir/editor/grid_cells.dart';
import 'package:punktir/editor/layout_edit.dart';
import 'package:punktir/editor/shape_factory.dart';
import 'package:punktir/format/document_edit.dart';
import 'package:punktir/format/json_utils.dart';
import 'package:punktir/format/penpot_package.dart';
import 'package:punktir/model/shape.dart';
import 'package:punktir/platform/image_clipboard.dart';
import 'package:punktir/render/png_export.dart';

import 'component_checks.dart';

/// Small manipulations while editing: stepping through layers, opacity by
/// digit, board from a selection, pasting and replacing, images on the
/// clipboard.
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  final bytes = File('assets/demo.penpot').readAsBytesSync();

  late EditorController editor;
  setUp(() => editor = EditorController()..open(PenpotPackage.decode(bytes)));
  tearDown(() => editor.dispose());

  Shape named(String name) =>
      editor.page!.objects.values.firstWhere((s) => s.name == name);
  Shape at(String id) => editor.page![id]!;
  Shape only() => editor.selectedShapes.single;
  const visible = Rect.fromLTWH(3000, 0, 800, 600);

  /// New rectangle on the page, far away from everything else.
  String rect(double x, {double y = 0, double side = 100}) {
    editor
      ..select(const [])
      ..tool = EditorTool.rect
      ..beginDrawing(Offset(5000 + x, y))
      ..drawTo(Offset(5000 + x + side, y + side))
      ..finishDrawing(dragged: true);
    return only().id;
  }

  test('steps through the neighboring layers with Tab', () {
    final around = at(named('Corner radii').parentId).children;
    expect(around.length, greaterThan(2));
    editor.select([around[1]]);
    editor.selectSibling();
    expect(editor.selection, {around[0]});
    // At the end it starts again from the beginning.
    editor.selectSibling();
    expect(editor.selection, {around.last});
    editor.selectSibling(back: true);
    expect(editor.selection, {around[0]});
    editor.select([around[2], around[1]]);
    editor.selectSibling();
    expect(editor.selection, {around[2]});
    editor
      ..select(const [])
      ..selectSibling();
    expect(editor.selection, isEmpty);
  });

  test('sets the opacity with digits', () {
    final id = named('Corner radii').id;
    editor.select([id]);
    var now = Duration.zero;
    void press(int digit, {int after = 100}) {
      now += Duration(milliseconds: after);
      editor.pressOpacity(digit, now);
    }

    press(4);
    expect(at(id).opacity, 0.4);
    press(5);
    expect(at(id).opacity, 0.45);
    // After a pause a new number and a new step begin.
    press(0, after: 700);
    expect(at(id).opacity, 1);
    press(0);
    expect(at(id).opacity, 0);
    press(0, after: 700);
    press(5);
    expect(at(id).opacity, 0.05);
    editor.undo();
    expect(at(id).opacity, 0);
    editor.undo();
    expect(at(id).opacity, 0.45);
    editor.undo();
    expect(at(id).opacity, 1);

    editor
      ..setAllBlocked([at(id)], true)
      ..pressOpacity(3, now + const Duration(seconds: 2));
    expect(at(id).opacity, 1);
  });

  group('Board from a selection', () {
    test('on the page as drawn', () {
      final a = rect(0);
      final b = rect(200, y: 50);
      final before = at(a).selrect;
      editor.select([a, b]);
      expect(editor.boardFromSelection(), isNull);
      final board = only();
      expect(board.type, ShapeType.frame);
      expect(board.name, 'Board');
      expect(board.selrect, const Rect.fromLTRB(5000, 0, 5300, 150));
      expect(board.rawFills.single['fillColor'], '#FFFFFF');
      expect(board.json, isNot(contains('hideInViewer')));
      expect(board.json, isNot(contains('showContent')));
      expect(board.children, [a, b]);
      expect(at(a).selrect, before);
      expect(at(a).json['frameId'], board.id);
      editor.undo();
      expect(at(a).parentId, kRootId);
    });

    test('transparent inside a board and in the same place', () {
      final shape = named('Corner radii');
      final home = at(shape.parentId);
      final index = home.children.indexOf(shape.id);
      editor.select([shape.id]);
      expect(editor.boardFromSelection(), isNull);
      final board = only();
      expect(board.parentId, home.id);
      expect(at(home.id).children.indexOf(board.id), index);
      expect(board.rawFills, isEmpty);
      expect(board.json['hideInViewer'], isTrue);
      expect(board.json['showContent'], isTrue);
    });

    test('takes the cell in a grid', () {
      final ids = [for (var i = 0; i < 4; i++) rect(i * 150)];
      editor
        ..select(ids)
        ..toggleLayout(LayoutKind.grid);
      final grid = only().id;
      int cellOf(String id) => GridPlan(
        at(grid),
      ).sorted.indexWhere((cell) => cell.shapes.contains(id));
      final cell = cellOf(ids[1]);
      final tracks = GridPlan(at(grid)).rows.length;
      editor.select([ids[1]]);
      expect(editor.boardFromSelection(), isNull);
      expect(only().parentId, grid);
      expect(cellOf(only().id), cell);
      expect(GridPlan(at(grid)).rows, hasLength(tracks));
    });

    test('leaves copies and variants alone', () {
      editor.select([named('Corner radii').id]);
      expect(editor.createComponentFromSelection(), isNull);
      final item = editor.library.components.firstWhere(
        (c) => c.id == only().json['componentId'],
      );
      editor.select(const []);
      expect(editor.insertComponent(item, visible: visible), isNull);
      final copy = only();
      final inner = copy.children.isEmpty ? null : copy.children.first;
      if (inner != null) {
        editor.select([inner]);
        expect(editor.boardFromSelection(), contains('component copy'));
      }
      // The whole copy may go into a board.
      editor.select([copy.id]);
      expect(editor.boardFromSelection(), isNull);
      expect(only().children, [copy.id]);
      expectValidCopies(editor);
    });
  });

  group('Paste and replace', () {
    String? swap() => editor.paste(at: null, visible: visible, replace: true);

    test('puts the copy at the place and level of the old one', () {
      final star = named('Star');
      final old = named('Corner radii');
      final home = at(old.parentId);
      final index = home.children.indexOf(old.id);
      editor
        ..select([star.id])
        ..copySelection()
        ..select([old.id]);
      expect(swap(), isNull);
      final fresh = only();
      expect(fresh.name, 'Star');
      expect(editor.page![old.id], isNull);
      expect(at(home.id).children.indexOf(fresh.id), index);
      expect(at(home.id).children, hasLength(home.children.length));
      expect(
        (fresh.bounds.center - old.bounds.center).distance,
        lessThanOrEqualTo(1),
      );
      editor.undo();
      expect(editor.page![old.id], isNotNull);
      expect(editor.page![fresh.id], isNull);
    });

    test('keeps the cells of the others in a grid', () {
      final ids = [for (var i = 0; i < 4; i++) rect(i * 150)];
      editor
        ..select(ids)
        ..toggleLayout(LayoutKind.grid);
      final grid = only().id;
      List<String?> seats() => [
        for (final cell in GridPlan(at(grid)).sorted) cell.shapes.firstOrNull,
      ];
      final before = seats();
      editor
        ..select([named('Star').id])
        ..copySelection()
        ..select([ids[2]]);
      expect(swap(), isNull);
      expect(seats(), [for (final id in before) id == ids[2] ? only().id : id]);
    });

    test('if a main component disappears, its entry stays', () {
      editor.select([named('Corner radii').id]);
      expect(editor.createComponentFromSelection(), isNull);
      final main = only();
      editor
        ..select([named('Star').id])
        ..copySelection()
        ..select([main.id]);
      expect(swap(), isNull);
      expect(editor.page![main.id], isNull);
      final entry = editor.document!.jsonOf(
        'files/${editor.page!.fileId}/components/${main.json['componentId']}.json',
      );
      expect(entry?['deleted'], isTrue);
    });

    test('leaves locked ones and pastes normally without a selection', () {
      final old = named('Corner radii');
      editor
        ..select([named('Star').id])
        ..copySelection()
        ..setAllBlocked([old], true)
        ..select([old.id]);
      expect(swap(), contains('locked'));
      expect(editor.page![old.id], isNotNull);
      editor.select(const []);
      expect(swap(), isNull);
      expect(only().name, 'Star');
    });
  });

  test('only takes the words from copied layers', () {
    editor
      ..pasteText('Hello', at: const Offset(5000, 0), visible: visible)
      ..copySelection();
    final own = editor.clipboardText!;
    expect(editor.wordsIn(own), 'Hello');
    // The same clipboard, but from another program.
    final other = EditorController()..open(PenpotPackage.decode(bytes));
    addTearDown(other.dispose);
    expect(other.wordsIn(own), 'Hello');
    editor
      ..select([named('Star').id])
      ..copySelection();
    expect(editor.wordsIn(editor.clipboardText!), '');
    editor.copyProps();
    expect(editor.wordsIn(editor.clipboardText!), '');
    expect(editor.wordsIn('<svg/>'), '<svg/>');
    expect(editor.wordsIn(''), '');
  });

  group('Images on the clipboard', () {
    // Red, half transparent green, transparent and blue.
    final pixels = Pixels(
      Uint8List.fromList(const [
        255, 0, 0, 255, 0, 255, 0, 128, //
        0, 0, 0, 0, 0, 0, 255, 255,
      ]),
      2,
      2,
    );
    final messenger =
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    void answer(Object? Function(MethodCall call) reply) {
      messenger.setMockMethodCallHandler(
        ImageClipboard.channel,
        (call) async => reply(call),
      );
      addTearDown(
        () => messenger.setMockMethodCallHandler(ImageClipboard.channel, null),
      );
    }

    test('reads bitmaps from Windows', () async {
      final dib = dibOf(pixels);
      expect(dib, hasLength(124 + 16));
      // From bottom to top, blue first. Transparent parts are white.
      expect(dib.sublist(124, 132), [255, 255, 255, 0, 255, 0, 0, 255]);
      expect(isDib(dib), isTrue);
      answer((_) => dib);
      final png = await ImageClipboard.read();
      expect(ImageAsset.formatOf(png!)?.$2, 'png');
      final back = await Pixels.decode(png);
      expect((back!.width, back.height), (2, 2));
      expect(back.rgba.sublist(0, 4), [255, 0, 0, 255]);
      expect(back.rgba.sublist(12), [0, 0, 255, 255]);
    });

    test('reads short headers with masks and a color table', () {
      Uint8List head(int bits, int compression, {int used = 0}) {
        final head = Uint8List(60);
        ByteData.sublistView(head)
          ..setUint32(0, 40, Endian.little)
          ..setUint16(14, bits, Endian.little)
          ..setUint32(16, compression, Endian.little)
          ..setUint32(32, used, Endian.little);
        return head;
      }

      int offset(Uint8List dib) =>
          ByteData.sublistView(bmpOf(dib)).getUint32(10, Endian.little);
      expect(offset(head(32, 0)), 54);
      expect(offset(head(32, 3)), 66);
      expect(offset(head(8, 0)), 54 + 1024);
      expect(offset(head(4, 0, used: 3)), 54 + 12);
      expect(bmpOf(head(32, 0)).sublist(0, 2), 'BM'.codeUnits);
    });

    test('leaves known ones unchanged and swallows unreadable ones', () async {
      final recorder = ui.PictureRecorder();
      Canvas(recorder).drawColor(const Color(0xFF00FF00), BlendMode.src);
      final image = await recorder.endRecording().toImage(3, 2);
      final data = await image.toByteData(format: ui.ImageByteFormat.png);
      final png = Uint8List.sublistView(data!);
      MethodCall? written;
      answer((call) {
        if (call.method == 'read') return png;
        written = call;
        return true;
      });
      expect(await ImageClipboard.read(), png);
      expect(await ImageClipboard.write(png), isTrue);
      expect((written!.arguments as Map)['png'], png);
      answer((_) => Uint8List.fromList(const [1, 2, 3]));
      expect(await ImageClipboard.read(), isNull);
      answer((_) => throw PlatformException(code: 'close'));
      expect(await ImageClipboard.write(png), isFalse);
      messenger.setMockMethodCallHandler(ImageClipboard.channel, null);
      expect(await ImageClipboard.read(), isNull);
      expect(await ImageClipboard.write(png), isFalse);
    });
  });
}
