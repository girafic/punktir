import 'dart:convert';
import 'dart:io';

import 'package:flutter/gestures.dart';
import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:punktir/editor/editor_controller.dart';
import 'package:punktir/editor/gradient_editor.dart';
import 'package:punktir/editor/grid_cells.dart';
import 'package:punktir/editor/layout_edit.dart';
import 'package:punktir/editor/node_tools.dart';
import 'package:punktir/editor/paint_edit.dart';
import 'package:punktir/editor/fonts.dart';
import 'package:punktir/editor/shape_factory.dart';
import 'package:punktir/editor/text_edit.dart';
import 'package:punktir/editor/token_apply.dart';
import 'package:punktir/format/json_utils.dart';
import 'package:punktir/format/penpot_package.dart';
import 'package:punktir/geometry/combine.dart';
import 'package:punktir/main.dart';
import 'package:punktir/mcp/mcp_server.dart';
import 'package:punktir/model/interaction.dart';
import 'package:punktir/model/shape.dart';
import 'package:punktir/model/tokens.dart';
import 'package:punktir/online/accounts.dart';
import 'package:punktir/online/penpot_client.dart';
import 'package:punktir/platform/image_clipboard.dart';
import 'package:punktir/platform/settings.dart';
import 'package:punktir/render/camera.dart';
import 'package:punktir/ui/canvas_menu.dart';
import 'package:punktir/ui/canvas_scrollbars.dart';
import 'package:punktir/ui/code_view.dart';
import 'package:punktir/ui/color_inputs.dart';
import 'package:punktir/ui/color_picker.dart';
import 'package:punktir/ui/color_sliders.dart';
import 'package:punktir/ui/color_swatches.dart';
import 'package:punktir/ui/color_tokens.dart';
import 'package:punktir/ui/color_row.dart';
import 'package:punktir/ui/component_section.dart';
import 'package:punktir/ui/connect_panel.dart';
import 'package:punktir/ui/controls.dart';
import 'package:punktir/ui/design_panel.dart';
import 'package:punktir/ui/export_dialog.dart';
import 'package:punktir/ui/grid_overlay.dart';
import 'package:punktir/ui/history_panel.dart';
import 'package:punktir/ui/inspect_panel.dart';
import 'package:punktir/ui/layers_panel.dart';
import 'package:punktir/ui/library_panel.dart';
import 'package:punktir/ui/measures.dart';
import 'package:punktir/ui/palette_bar.dart';
import 'package:punktir/ui/pixel_grid.dart';
import 'package:punktir/ui/prototype_viewer.dart';
import 'package:punktir/ui/rulers.dart';
import 'package:punktir/ui/scale_panel.dart';
import 'package:punktir/ui/svg_attrs_section.dart';
import 'package:punktir/ui/text_editor.dart';
import 'package:punktir/ui/theme.dart';
import 'package:punktir/ui/token_dialog.dart';
import 'package:punktir/ui/token_panel.dart';
import 'package:punktir/ui/tool_palette.dart';
import 'package:punktir/ui/typography_fields.dart';
import 'package:punktir/ui/viewport.dart';
import 'package:punktir/ui/viewer_boards.dart';
import 'package:punktir/ui/viewer_inspect.dart';

import 'dash_server.dart';

void main() {
  testWidgets('start screen without a file', (tester) async {
    await tester.pumpWidget(const EditorApp());
    expect(_caps('Open file'), findsOneWidget);
  });

  testWidgets('a page is only drawn once it is in view', (tester) async {
    final controller = EditorController();
    addTearDown(controller.dispose);
    await tester.pumpWidget(EditorApp(controller: controller));
    controller.open(
      PenpotPackage.decode(File('test/sample.penpot').readAsBytesSync()),
    );
    bool isDrawn() => tester
        .widget<Visibility>(
          find
              .descendant(
                of: find.byType(EditorViewport),
                matching: find.byType(Visibility),
              )
              .first,
        )
        .visible;
    await tester.pump();
    expect(isDrawn(), isFalse);
    await tester.pump();
    expect(isDrawn(), isTrue);
    final size = tester.getSize(find.byType(EditorViewport));
    final fitting = Camera.fit(controller.contentBounds, size);
    expect(controller.camera.value.zoom, fitting.zoom);
    expect(controller.camera.value.pan, fitting.pan);
  });

  testWidgets('show a file, click a shape, move it and undo', (tester) async {
    final controller = await _pumpDemo(tester);
    expect(find.text('Shapes'), findsOneWidget);
    expect(find.byType(DesignPanel), findsOneWidget);

    final shape = controller.page!.objects.values.firstWhere(
      (s) => s.name == 'Corner radii',
    );
    final origin = tester.getTopLeft(find.byType(EditorViewport));
    final at = origin + controller.camera.value.toScreen(shape.bounds.center);

    final gesture = await tester.startGesture(
      at,
      kind: PointerDeviceKind.mouse,
    );
    expect(controller.selection, {shape.id});
    await gesture.moveBy(const Offset(20, 0));
    await gesture.moveBy(const Offset(20, 0));
    await gesture.up();
    await tester.pumpAndSettle();
    expect(
      controller.page![shape.id]!.selrect.left,
      greaterThan(shape.selrect.left),
    );
    expect(controller.canUndo, isTrue);

    controller.undo();
    await tester.pumpAndSettle();
    expect(controller.page![shape.id]!.selrect.left, shape.selrect.left);

    await tester.sendKeyEvent(LogicalKeyboardKey.keyL);
    expect(controller.tool, EditorTool.line);
    await tester.sendKeyDownEvent(LogicalKeyboardKey.shiftLeft);
    await tester.sendKeyEvent(LogicalKeyboardKey.keyL);
    await tester.sendKeyUpEvent(LogicalKeyboardKey.shiftLeft);
    expect(controller.tool, EditorTool.arrow);

    // R, drag, Delete.
    final count = controller.page!.objects.length;
    await tester.sendKeyEvent(LogicalKeyboardKey.keyR);
    expect(controller.tool, EditorTool.rect);
    final empty =
        origin + controller.camera.value.toScreen(const Offset(660, 460));
    final drawing = await tester.startGesture(
      empty,
      kind: PointerDeviceKind.mouse,
    );
    await drawing.moveBy(const Offset(10, 10));
    await drawing.moveBy(const Offset(10, 10));
    await drawing.up();
    await tester.pumpAndSettle();
    expect(controller.page!.objects, hasLength(count + 1));
    expect(controller.tool, EditorTool.select);
    await tester.sendKeyEvent(LogicalKeyboardKey.delete);
    await tester.pumpAndSettle();
    expect(controller.page!.objects, hasLength(count));
  });

  testWidgets('click through a shape without a fill, drag the selection', (
    tester,
  ) async {
    final controller = await _pumpDemo(tester);
    Shape named(String name) =>
        controller.page!.objects.values.firstWhere((s) => s.name == name);
    final origin = tester.getTopLeft(find.byType(EditorViewport));
    Offset at(double x, double y) =>
        origin + controller.camera.value.toScreen(Offset(x, y));
    Future<void> click(double x, double y) async {
      await tester.tapAt(at(x, y), kind: PointerDeviceKind.mouse);
      await tester.pumpAndSettle();
    }

    Future<void> drag(double x, double y) async {
      final gesture = await tester.startGesture(
        at(x, y),
        kind: PointerDeviceKind.mouse,
      );
      await gesture.moveBy(const Offset(0, 15));
      await gesture.moveBy(const Offset(0, 15));
      await gesture.up();
      await tester.pumpAndSettle();
    }

    final dashed = named('Stroke dashed');
    expect(dashed.hasFill, isFalse);
    await click(784, 232);
    expect(controller.selection, isEmpty);
    await click(740, 240);
    expect(controller.selection, {dashed.id});

    // Once selected, its middle holds it.
    await click(800, 220);
    expect(controller.selection, {dashed.id});
    await drag(770, 230);
    expect(controller.selection, {dashed.id});
    expect(named('Stroke dashed').selrect.top, greaterThan(dashed.selrect.top));
    controller.undo();
    await tester.pumpAndSettle();

    // Dragging within the selection moves it, a click is about what is there.
    final board = named('Strokes');
    final inner = named('Stroke inner');
    controller.select([board.id]);
    await tester.pumpAndSettle();
    await drag(784, 128);
    expect(controller.selection, {board.id});
    expect(named('Strokes').selrect.top, greaterThan(board.selrect.top));
    expect(
      named('Stroke inner').selrect.top - named('Strokes').selrect.top,
      closeTo(inner.selrect.top - board.selrect.top, 0.01),
    );
    controller.undo();
    await tester.pumpAndSettle();
    await click(800, 140);
    expect(controller.selection, {inner.id});

    // Between two selected shapes there is nothing that ends the selection.
    controller.select([inner.id, named('Stroke center').id]);
    await tester.pumpAndSettle();
    await click(848, 128);
    expect(controller.selection, hasLength(2));
    await click(848, 184);
    expect(controller.selection, isEmpty);
  });

  testWidgets('edit text on the canvas', (tester) async {
    final controller = await _pumpDemo(tester);
    final title = controller.page!.objects.values.firstWhere(
      (s) => s.name == 'Title',
    );
    final origin = tester.getTopLeft(find.byType(EditorViewport));
    final inside = title.bounds.centerLeft + const Offset(10, 0);
    final at = origin + controller.camera.value.toScreen(inside);

    await tester.tapAt(at, kind: PointerDeviceKind.mouse);
    await tester.pump(const Duration(milliseconds: 80));
    expect(controller.editingTextId, isNull);
    await tester.tapAt(at, kind: PointerDeviceKind.mouse);
    await tester.pumpAndSettle();
    expect(controller.editingTextId, title.id);
    expect(find.byType(CanvasTextEditor), findsOneWidget);

    await tester.enterText(
      find.descendant(
        of: find.byType(CanvasTextEditor),
        matching: find.byType(EditableText),
      ),
      'New Title',
    );
    await tester.pumpAndSettle();
    expect(plainText(controller.page![title.id]!), 'New Title');

    // Shortcuts of the canvas must not work while typing.
    await tester.sendKeyEvent(LogicalKeyboardKey.keyR);
    expect(controller.tool, EditorTool.select);

    await tester.sendKeyEvent(LogicalKeyboardKey.escape);
    await tester.pumpAndSettle();
    expect(find.byType(CanvasTextEditor), findsNothing);
    expect(controller.selection, {title.id});

    controller.undo();
    await tester.pumpAndSettle();
    expect(identical(controller.page![title.id], title), isTrue);
  });

  testWidgets('draw with the pen, finish, move a point', (tester) async {
    final controller = await _pumpDemo(tester);
    final origin = tester.getTopLeft(find.byType(EditorViewport));
    Offset at(double x, double y) =>
        origin + controller.camera.value.toScreen(Offset(x, y));
    final count = controller.page!.objects.length;

    await tester.sendKeyEvent(LogicalKeyboardKey.keyP);
    expect(controller.tool, EditorTool.path);
    for (final point in [at(660, 460), at(690, 460), at(690, 490)]) {
      await tester.tapAt(point, kind: PointerDeviceKind.mouse);
      await tester.pump(const Duration(milliseconds: 500));
    }
    expect(controller.page!.objects, hasLength(count + 1));
    expect(controller.paths.path.parts.single.nodes, hasLength(3));

    // First let go of the line, then stop.
    await tester.sendKeyEvent(LogicalKeyboardKey.enter);
    expect(controller.paths.tip, isNull);
    expect(controller.paths.isActive, isTrue);
    await tester.sendKeyEvent(LogicalKeyboardKey.keyM);
    expect(controller.tool, EditorTool.select);
    await tester.pumpAndSettle();
    expect(_caps('Done'), findsOneWidget);

    final before = controller.selectedShapes.single.bounds;
    final gesture = await tester.startGesture(
      at(690, 490),
      kind: PointerDeviceKind.mouse,
    );
    await gesture.moveBy(const Offset(0, 10));
    await gesture.moveBy(const Offset(0, 10));
    await gesture.up();
    await tester.pumpAndSettle();
    expect(
      controller.selectedShapes.single.bounds.height,
      greaterThan(before.height),
    );
    expect(controller.paths.nodes, hasLength(1));

    await tester.sendKeyEvent(LogicalKeyboardKey.escape);
    await tester.pumpAndSettle();
    expect(controller.paths.isActive, isFalse);
    expect(_caps('Done'), findsNothing);
  });

  testWidgets('edit a path with mouse and keys as in Penpot', (tester) async {
    final controller = await _pumpDemo(tester);
    final root = controller.page!.root;
    controller.insert(
      'Path',
      createPath(
        id: 'path',
        d: 'M0 0L60 0L60 60Z',
        origin: const Offset(640, 440),
        parent: root,
      )!,
      root.id,
    );
    controller
      ..select(['path'])
      ..enterSelection();
    await tester.pumpAndSettle();
    final paths = controller.paths;
    final origin = tester.getTopLeft(find.byType(EditorViewport));
    Offset at(double x, double y) =>
        origin + controller.camera.value.toScreen(Offset(640 + x, 440 + y));
    var clock = Duration.zero;
    Future<void> click(
      Offset at, [
      List<LogicalKeyboardKey> keys = const [],
    ]) async {
      for (final key in keys) {
        await tester.sendKeyDownEvent(key);
      }
      // Far enough apart so that it does not become a double click.
      clock += const Duration(seconds: 1);
      final gesture = await tester.createGesture(kind: PointerDeviceKind.mouse);
      await gesture.down(at, timeStamp: clock);
      await gesture.up(timeStamp: clock);
      for (final key in keys) {
        await tester.sendKeyUpEvent(key);
      }
      await tester.pump(const Duration(milliseconds: 500));
    }

    Future<void> drag(Offset from, Offset by, [LogicalKeyboardKey? key]) async {
      if (key != null) await tester.sendKeyDownEvent(key);
      clock += const Duration(seconds: 1);
      final gesture = await tester.createGesture(kind: PointerDeviceKind.mouse);
      await gesture.down(from, timeStamp: clock);
      await gesture.moveBy(by / 2);
      await gesture.moveBy(by / 2);
      await gesture.up();
      if (key != null) await tester.sendKeyUpEvent(key);
      await tester.pump(const Duration(milliseconds: 500));
    }

    const cmd = LogicalKeyboardKey.metaLeft;
    const alt = LogicalKeyboardKey.altLeft;
    final bar = find.bySemanticsLabel(RegExp('^Handle behavior'));

    // Select a point, its position is on the right and can be changed.
    await click(at(60, 0));
    expect(paths.nodes, hasLength(1));
    expect(bar, findsNothing);
    expect(find.bySemanticsLabel(RegExp('^To curve')), findsOneWidget);
    expect(find.bySemanticsLabel(RegExp('^To corner')), findsNothing);

    // With Cmd it becomes a curve, then there is the behavior too.
    await click(at(60, 0), [cmd]);
    expect(paths.path[paths.nodes.single].isCorner, isFalse);
    expect(bar, findsOneWidget);
    await click(at(60, 0), [cmd]);
    expect(paths.path[paths.nodes.single].isCorner, isTrue);

    // Dragging with Cmd bends a line.
    await drag(at(20, 0), const Offset(0, -20), cmd);
    expect(paths.path.segment((part: 0, node: 0)).isLine, isFalse);
    controller.undo();
    await tester.pump();

    // Near the middle a point is created, beside it the click selects the line.
    await click(at(30, 0));
    expect(paths.path.refs, hasLength(4));
    await click(at(30, 0), [alt]);
    expect(paths.path.refs, hasLength(3));
    await click(at(14, 0));
    expect(paths.selection.segments, hasLength(1));

    // Alt duplicates while dragging, that is one step.
    await drag(at(60, 60), const Offset(40, 40), alt);
    expect(paths.path.parts, hasLength(2));
    controller.undo();
    await tester.pump();
    expect(paths.path.parts, hasLength(1));

    // Flip, then clear the selection and continue drawing with P.
    await tester.sendKeyDownEvent(LogicalKeyboardKey.shiftLeft);
    await tester.sendKeyEvent(LogicalKeyboardKey.keyH);
    await tester.sendKeyUpEvent(LogicalKeyboardKey.shiftLeft);
    await tester.pump();
    expect(controller.canUndo, isTrue);
    await tester.sendKeyEvent(LogicalKeyboardKey.keyP);
    expect(controller.tool, EditorTool.path);
    await tester.sendKeyEvent(LogicalKeyboardKey.keyM);
    expect(controller.tool, EditorTool.select);

    // Dragging right after a click is not a double click yet.
    await click(at(60, 0));
    clock -= const Duration(milliseconds: 900);
    await drag(at(60, 0), const Offset(12, -12));
    expect(paths.isActive, isTrue);

    // A double click ends the editing.
    await tester.tapAt(at(-20, 30), kind: PointerDeviceKind.mouse);
    await tester.pump(const Duration(milliseconds: 50));
    await tester.tapAt(at(-20, 30), kind: PointerDeviceKind.mouse);
    await tester.pump(const Duration(milliseconds: 500));
    expect(paths.isActive, isFalse);
  });

  testWidgets('combine shapes in the design tab', (tester) async {
    final controller = await _pumpDemo(tester);
    final shapes = controller.page!.objects.values
        .where((s) => s.type == ShapeType.rect && !s.isCopy)
        .take(2)
        .toList();
    controller.select([for (final shape in shapes) shape.id]);
    await tester.pumpAndSettle();
    await tester.tap(
      find.byWidgetPredicate(
        (w) => w is PpIconButton && w.label.startsWith('Union'),
      ),
    );
    await tester.pumpAndSettle();
    expect(controller.selectedBool, BoolKind.union);
    expect(controller.selectedShapes.single.children, hasLength(2));
  });

  testWidgets('going to the dashboard asks about unsaved changes', (
    tester,
  ) async {
    final controller = await _pumpDemo(tester);
    controller.addPage();
    await tester.pumpAndSettle();
    await _choose(tester, 'File', 'Go to dashboard');
    expect(_caps('Save changes?'), findsOneWidget);
    await tester.tap(_caps('Cancel'));
    await tester.pumpAndSettle();
    expect(controller.document!.name, 'Demo');

    await _choose(tester, 'File', 'Go to dashboard');
    await tester.tap(_caps('Discard'));
    await tester.pumpAndSettle();
    expect(controller.document, isNull);
  });

  testWidgets('color picker: dragging is one step', (tester) async {
    final controller = await _pumpDemo(tester);
    final shape = controller.page!.objects.values.firstWhere(
      (s) => s.name == 'Corner radii',
    );
    controller.select([shape.id]);
    await tester.pumpAndSettle();
    final row = find.byType(PpColorRow).first;
    await tester.tapAt(tester.getTopLeft(row) + const Offset(18, 16));
    await tester.pumpAndSettle();
    expect(find.byType(ColorPicker), findsOneWidget);

    final field =
        tester.getTopLeft(find.byType(ColorPicker)) + const Offset(40, 100);
    final gesture = await tester.startGesture(field);
    await gesture.moveBy(const Offset(40, 30));
    await gesture.moveBy(const Offset(40, 30));
    await gesture.up();
    await tester.pumpAndSettle();
    expect(controller.page![shape.id]!.rawFills, isNot(shape.rawFills));
    controller.undo();
    expect(controller.page![shape.id]!.rawFills, shape.rawFills);
    expect(controller.canUndo, isFalse);
  });

  testWidgets('several components at once, show one in the assets', (
    tester,
  ) async {
    final controller = await _pumpDemo(tester);
    final before = controller.library.components.length;
    final names = ['Corner radii', 'Strokes'];
    controller.select([
      for (final shape in controller.page!.objects.values)
        if (names.contains(shape.name)) shape.id,
    ]);
    expect(controller.createComponentFromSelection(each: true), isNull);
    expect(controller.library.components, hasLength(before + 2));
    expect(controller.selection, hasLength(2));
    expect(controller.canShowAsset, isFalse);

    final main = controller.selectedShapes.first;
    controller.select([main.id]);
    controller.showAsset();
    await tester.pumpAndSettle();
    expect(controller.shownAsset.value, isNull);
    expect(
      find.descendant(
        of: find.byType(LibraryPanel),
        matching: find.text(main.name),
      ),
      findsOneWidget,
    );
    // Both were one step.
    controller.undo();
    expect(controller.library.components, hasLength(before));
  });

  testWidgets('create a component, insert it and detach it again', (
    tester,
  ) async {
    final controller = await _pumpDemo(tester);
    final board = controller.page!.objects.values.firstWhere(
      (s) => s.name == 'Strokes',
    );
    controller.select([board.id]);
    await tester.pumpAndSettle();
    await tester.sendKeyDownEvent(LogicalKeyboardKey.controlLeft);
    await tester.sendKeyEvent(LogicalKeyboardKey.keyK);
    await tester.sendKeyUpEvent(LogicalKeyboardKey.controlLeft);
    await tester.pumpAndSettle();
    expect(controller.page![board.id]!.isMainComponent, isTrue);

    await tester.tap(_caps('Assets'));
    await tester.pumpAndSettle();
    await tester.tap(_caps('Components (1)'));
    await tester.pumpAndSettle();
    final item = find.descendant(
      of: find.byType(LibraryPanel),
      matching: find.text('Strokes'),
    );
    await tester.tap(item);
    await tester.pumpAndSettle();
    final copy = controller.selectedShapes.single;
    expect(copy.json['shapeRef'], board.id);

    await tester.tap(_button('Component options'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Detach instance'));
    await tester.pumpAndSettle();
    expect(controller.page![copy.id]!.isCopy, isFalse);
  });

  testWidgets(
    'open a file from the Penpot server, change it there and upload it as a new file',
    (tester) async {
      const file = '04377985-4e79-56ad-b635-2cde926070bc';
      const object = '0f9e1c2a-1111-4222-8333-444455556666';
      final demo = File('assets/demo.penpot').readAsBytesSync();
      final asks = <HttpAsk>[];
      Future<HttpAnswer> send(HttpAsk ask) async {
        asks.add(ask);
        final body = switch (ask.uri.pathSegments.last) {
          'get-profile' => '{"id": "$object", "fullname": "Ada"}',
          'get-all-projects' =>
            '[{"id": "p1", "name": "App", "teamName": "Studio"}]',
          'get-project-files' =>
            '[{"id": "$file", "name": "Home page", "revn": 1, "vern": 0}]',
          'create-file-snapshot' => '{}',
          'update-file' => '{"revn": 1, "lagged": []}',
          'export-binfile' =>
            'event: end\ndata: "https://a.example/assets/by-id/$object"\n\n',
          'import-binfile' => 'event: end\ndata: {}\n\n',
          final command => switch (singleFile(
            command,
            team: 't1',
            project: 'p1',
            file: {'id': file, 'name': 'Home page', 'revn': 1, 'vern': 0},
          )) {
            final answer? => jsonEncode(answer),
            null => null,
          },
        };
        return HttpAnswer(200, body == null ? demo : utf8.encode(body));
      }

      tester.view
        ..physicalSize = const Size(1600, 1200)
        ..devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      final controller = EditorController();
      addTearDown(controller.dispose);
      final accounts = PenpotAccounts(send: send, store: _NoStore());
      addTearDown(accounts.dispose);
      await tester.pumpWidget(
        EditorApp(controller: controller, accounts: accounts),
      );
      // First the app checks whether it has remembered a login.
      await tester.pumpAndSettle();
      await tester.tap(_caps('Sign in to Penpot'));
      await tester.pumpAndSettle();
      await tester.tap(_caps('Access token'));
      await tester.pumpAndSettle();
      await tester.enterText(find.byType(EditableText).last, 'secret');
      await tester.tap(_caps('Connect'));
      await tester.pumpAndSettle();
      expect(asks.first.headers['authorization'], 'Token secret');
      expect(find.textContaining('Ada'), findsOneWidget);
      expect(find.text('App'), findsOneWidget);

      // The package is read in an isolate, that only runs in real time.
      await tester.runAsync(() async {
        await tester.tap(find.text('Home page'));
        await tester.pump();
        await Future<void>.delayed(const Duration(seconds: 2));
      });
      await tester.pumpAndSettle();
      expect(controller.document?.name, 'Demo');

      controller.addPage();
      await tester.pumpAndSettle();
      // Where the file comes from is above the name.
      expect(_caps('App'), findsOneWidget);

      // Saving changes the file where it comes from, but only after a
      // confirmation.
      await _choose(tester, 'File', 'Save');
      expect(
        asks.map((ask) => ask.uri.pathSegments.last),
        isNot(contains('update-file')),
      );
      await tester.tap(_caps('Change file'));
      await tester.pumpAndSettle();
      expect(asks.last.uri.pathSegments.last, 'update-file');
      expect(controller.isDirty, isFalse);
      expect(find.textContaining('saved on the server'), findsOneWidget);

      controller.addPage();
      await tester.pumpAndSettle();
      expect(controller.isDirty, isTrue);
      await _choose(tester, 'File', 'Save as a new file on the server');
      expect(find.textContaining('new file'), findsOneWidget);
      await tester.tap(find.text('App'));
      await tester.pumpAndSettle();
      await tester.runAsync(() async {
        await tester.tap(_caps('Save here'));
        await tester.pump();
        await Future<void>.delayed(const Duration(seconds: 2));
      });
      await tester.pumpAndSettle();
      expect(asks.last.uri.pathSegments.last, 'import-binfile');
      expect(controller.isDirty, isFalse);
      // The hint disappears by itself.
      await tester.pump(const Duration(seconds: 6));
    },
  );

  testWidgets('the toolbar has plugins and the connection for AI tools', (
    tester,
  ) async {
    final controller = EditorController();
    addTearDown(controller.dispose);
    controller.open(
      PenpotPackage.decode(File('assets/demo.penpot').readAsBytesSync()),
    );
    final server = _FakeServer();
    addTearDown(server.dispose);
    var opened = 0;
    await tester.pumpWidget(
      Directionality(
        textDirection: TextDirection.ltr,
        child: PpTheme(
          colors: PpColors.dark,
          child: Overlay(
            initialEntries: [
              OverlayEntry(
                builder: (context) => Align(
                  alignment: Alignment.topCenter,
                  child: ListenableBuilder(
                    listenable: controller,
                    builder: (context, _) => ToolPalette(
                      controller: controller,
                      onImage: () {},
                      onNotice: (_) {},
                      onPlugins: () => opened++,
                      mcp: server,
                    ),
                  ),
                ),
              ),
            ],
          ),
        ),
      ),
    );
    final puzzle = find.byWidgetPredicate(
      (w) => w is PpIconButton && w.icon == 'puzzle',
    );
    final pen = find.byWidgetPredicate(
      (w) => w is PpIconButton && w.icon == 'path',
    );
    expect(
      tester.getTopLeft(puzzle).dx,
      greaterThan(tester.getTopRight(pen).dx + 20),
    );
    await tester.tap(puzzle);
    expect(opened, 1);

    // Nobody uses it yet, so there is no button for it.
    expect(_caps('MCP'), findsNothing);
    await server.start();
    await tester.pumpAndSettle();
    await tester.tap(_caps('MCP'));
    await tester.pumpAndSettle();
    expect(find.text('MCP connected'), findsOneWidget);
    await tester.tap(find.text('Disconnect'));
    await tester.pumpAndSettle();
    expect(server.isRunning, isFalse);
    expect(find.text('Disconnect'), findsNothing);
    // It stays, to turn it on again.
    await tester.tap(_caps('MCP'));
    await tester.pumpAndSettle();
    expect(find.text('MCP connected'), findsNothing);
    await tester.tap(find.text('Connect'));
    await tester.pumpAndSettle();
    expect(server.isRunning, isTrue);

    // While a path is being edited, its own bar takes the place.
    final star = controller.page!.objects.values.firstWhere(
      (s) => s.name == 'Star',
    );
    controller
      ..select([star.id])
      ..paths.start(star.id);
    await tester.pumpAndSettle();
    expect(puzzle, findsNothing);
    expect(
      find.byWidgetPredicate((w) => w is PpIconButton && w.icon == 'snap'),
      findsOneWidget,
    );
    controller.paths.stop();
    await tester.pumpAndSettle();
    expect(puzzle, findsOneWidget);

    // Between two sidebars there is not enough room for everything.
    tester.view.physicalSize =
        const Size(240, 600) * tester.view.devicePixelRatio;
    addTearDown(tester.view.resetPhysicalSize);
    await tester.pumpAndSettle();
    final select = find.byWidgetPredicate(
      (w) => w is PpIconButton && w.icon == 'move',
    );
    expect(tester.getTopLeft(select).dx, greaterThan(0));
    expect(tester.getTopRight(_caps('MCP')).dx, lessThan(240));
    await tester.tap(puzzle);
    expect(opened, 2);
    controller.paths.start(star.id);
    await tester.pumpAndSettle();
    final snap = find.byWidgetPredicate(
      (w) => w is PpIconButton && w.icon == 'snap',
    );
    expect(tester.getTopRight(snap).dx, lessThan(240));
    await tester.pumpWidget(const SizedBox());
  }, skip: !McpServer.isSupported);

  testWidgets('the AI connection is off until someone turns it on', (
    tester,
  ) async {
    await _pumpDemo(tester);
    await tester.tap(_button('Main menu'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('MCP server'));
    await tester.pumpAndSettle();
    expect(find.byType(ConnectPanel), findsOneWidget);
    expect(_caps('Turn on'), findsOneWidget);
    expect(_caps('Copy command for Claude Code'), findsNothing);
    expect(
      tester.widget<ConnectPanel>(find.byType(ConnectPanel)).server.isRunning,
      isFalse,
    );

    // In a small window it stays on the canvas.
    tester.view.physicalSize =
        const Size(905, 609) * tester.view.devicePixelRatio;
    await tester.pumpAndSettle();
    final canvas = tester.getRect(find.byType(EditorViewport));
    final panel = tester.getRect(find.byType(ConnectPanel));
    expect(canvas.width, lessThan(340));
    expect(panel.left, greaterThan(canvas.left));
    expect(panel.right, lessThan(canvas.right));
  }, skip: !McpServer.isSupported);

  testWidgets('drag a layer above another one in the list', (tester) async {
    final controller = await _pumpDemo(tester);
    List<String> order() => [
      for (final id in controller.page!.root.children)
        controller.page![id]!.name,
    ];
    expect(order(), ['Fills', 'Strokes', 'Text', 'Nested']);

    // “Fills” is at the bottom of the list and should go above “Nested”.
    final from = tester.getCenter(_layer('Fills'));
    final to = tester.getTopLeft(_layer('Nested')) + const Offset(10, 1);
    final gesture = await tester.startGesture(
      from,
      kind: PointerDeviceKind.mouse,
    );
    await gesture.moveBy(const Offset(0, -20));
    await tester.pump();
    await gesture.moveTo(to);
    await tester.pump();
    await gesture.up();
    await tester.pumpAndSettle();
    expect(order(), ['Strokes', 'Text', 'Nested', 'Fills']);

    // Ctrl+Shift+arrow down: all the way to the back again.
    await tester.sendKeyDownEvent(LogicalKeyboardKey.controlLeft);
    await tester.sendKeyDownEvent(LogicalKeyboardKey.shiftLeft);
    await tester.sendKeyEvent(LogicalKeyboardKey.arrowDown);
    await tester.sendKeyUpEvent(LogicalKeyboardKey.shiftLeft);
    await tester.sendKeyUpEvent(LogicalKeyboardKey.controlLeft);
    await tester.pumpAndSettle();
    expect(order(), ['Fills', 'Strokes', 'Text', 'Nested']);
  }, variant: TargetPlatformVariant.only(TargetPlatform.windows));

  testWidgets('a right click opens the menu for the element below', (
    tester,
  ) async {
    final controller = await _pumpDemo(tester);
    final shape = controller.page!.objects.values.firstWhere(
      (s) => s.name == 'Corner radii',
    );
    final origin = tester.getTopLeft(find.byType(EditorViewport));
    final at = origin + controller.camera.value.toScreen(shape.bounds.center);

    await tester.tapAt(
      at,
      kind: PointerDeviceKind.mouse,
      buttons: kSecondaryButton,
    );
    await tester.pumpAndSettle();
    expect(controller.selection, {shape.id});
    await tester.tap(find.text('Duplicate'));
    await tester.pumpAndSettle();
    expect(find.byType(CanvasMenu), findsNothing);
    expect(controller.selection, isNot({shape.id}));
    expect(controller.selectedShapes.single.name, 'Corner radii');

    // A click beside it only closes the menu.
    final chosen = controller.selection;
    await tester.tapAt(
      at,
      kind: PointerDeviceKind.mouse,
      buttons: kSecondaryButton,
    );
    await tester.pumpAndSettle();
    await tester.tapAt(
      origin + const Offset(5, 5),
      kind: PointerDeviceKind.mouse,
    );
    await tester.pumpAndSettle();
    expect(find.byType(CanvasMenu), findsNothing);
    expect(controller.selection, chosen);
  });

  testWidgets('the menu lists everything below the mouse', (tester) async {
    final controller = await _pumpDemo(tester);
    final top = _idOf(controller, 'Multiply top');
    final bottom = _idOf(controller, 'Multiply bottom');
    final board = _idOf(controller, 'Fills');
    final origin = tester.getTopLeft(find.byType(EditorViewport));
    await tester.tapAt(
      origin + controller.camera.value.toScreen(const Offset(238, 368)),
      kind: PointerDeviceKind.mouse,
      buttons: kSecondaryButton,
    );
    await tester.pumpAndSettle();
    expect(controller.selection, {top});
    await tester.tap(find.text('Select layer'));
    await tester.pumpAndSettle();
    Finder entry(String name) =>
        find.descendant(of: find.byType(CanvasMenu), matching: find.text(name));
    // Topmost first.
    final ys = [
      for (final name in ['Multiply top', 'Multiply bottom', 'Fills'])
        tester.getTopLeft(entry(name)).dy,
    ];
    expect(ys, [...ys]..sort());
    await tester.tap(entry('Multiply bottom'));
    await tester.pumpAndSettle();
    expect(find.byType(CanvasMenu), findsNothing);
    expect(controller.selection, {bottom});

    // A board alone needs no list.
    controller.select([board]);
    await tester.tapAt(
      origin + controller.camera.value.toScreen(const Offset(620, 425)),
      kind: PointerDeviceKind.mouse,
      buttons: kSecondaryButton,
    );
    await tester.pumpAndSettle();
    expect(find.byType(CanvasMenu), findsOneWidget);
    expect(find.text('Select layer'), findsNothing);
  });

  testWidgets('the layer list has the same menu', (tester) async {
    final controller = await _pumpDemo(tester);
    await tester.tap(_layer('Strokes'), buttons: kSecondaryButton);
    await tester.pumpAndSettle();
    expect(controller.selectedShapes.single.name, 'Strokes');
    expect(find.text('Select layer'), findsNothing);
    await tester.tap(find.text('Hide'));
    await tester.pumpAndSettle();
    expect(find.byType(CanvasMenu), findsNothing);
    expect(controller.selectedShapes.single.hidden, isTrue);
  });

  testWidgets('filter layers and assets by kind', (tester) async {
    final controller = await _pumpDemo(tester);
    controller
      ..select([_idOf(controller, 'Strokes')])
      ..createComponentFromSelection();
    await tester.tap(_button('Search'));
    await tester.pumpAndSettle();
    Finder filter() => find.byWidgetPredicate(
      (w) => w is Semantics && w.properties.label == 'Filter',
    );
    await tester.tap(filter());
    await tester.pumpAndSettle();
    await tester.tap(find.text('Masks'));
    await tester.pumpAndSettle();
    expect(_layer('Mask'), findsOneWidget);
    expect(find.text('Nested'), findsNothing);
    // The tag below the field takes it away again.
    await tester.tap(find.text('Masks'));
    await tester.pumpAndSettle();
    expect(find.text('Nested'), findsOneWidget);

    await tester.tap(_caps('Assets'));
    await tester.pumpAndSettle();
    final panel = find.byType(LibraryPanel);
    Finder inPanel(String text) =>
        find.descendant(of: panel, matching: find.textContaining(text));
    expect(inPanel('COLORS'), findsOneWidget);
    expect(inPanel('COMPONENTS'), findsOneWidget);
    await tester.tap(filter());
    await tester.pumpAndSettle();
    await tester.tap(find.text('Colors').last);
    await tester.pumpAndSettle();
    expect(inPanel('COLORS'), findsOneWidget);
    expect(inPanel('COMPONENTS'), findsNothing);
    expect(inPanel('TYPOGRAPHIES'), findsNothing);
    await tester.tap(filter());
    await tester.pumpAndSettle();
    await tester.tap(find.text('All assets'));
    await tester.pumpAndSettle();
    expect(inPanel('COMPONENTS'), findsOneWidget);
  });

  testWidgets('groups of tokens: fold, rename, duplicate, delete', (
    tester,
  ) async {
    final controller = await _pumpDemo(tester);
    final tokens = controller.tokens;
    for (final (name, value) in [
      ('color.brand.main', '#ff0080'),
      ('color.brand.soft', '{color.brand.main}'),
      ('plain', '#000000'),
    ]) {
      tokens.save('Global', name: name, type: TokenType.color, value: value);
    }
    await tester.tap(_caps('tokens'));
    await tester.pumpAndSettle();
    Finder inPanel(String text) =>
        find.descendant(of: find.byType(TokenPanel), matching: find.text(text));
    // The kinds are closed at first.
    expect(inPanel('plain'), findsNothing);
    await tester.tap(inPanel('Color'));
    await tester.pumpAndSettle();
    // Only the last part of the name, the groups are above it.
    expect(inPanel('plain'), findsOneWidget);
    expect(inPanel('main'), findsOneWidget);
    expect(inPanel('color.brand.main'), findsNothing);
    await tester.tap(inPanel('brand'));
    await tester.pumpAndSettle();
    expect(inPanel('main'), findsNothing);
    await tester.tap(inPanel('brand'));
    await tester.pumpAndSettle();
    expect(inPanel('main'), findsOneWidget);

    Future<void> menu(String entry) async {
      await tester.tap(inPanel('brand'), buttons: kSecondaryButton);
      await tester.pumpAndSettle();
      await tester.tap(find.text(entry));
      await tester.pumpAndSettle();
    }

    final field = find.descendant(
      of: find.byType(TokenGroupDialog),
      matching: find.byType(EditableText),
    );
    await menu('Duplicate');
    await tester.enterText(field, 'other');
    await tester.pumpAndSettle();
    await tester.tap(_caps('Duplicate').last);
    await tester.pumpAndSettle();
    expect(tokens.library['Global']!.tokens.keys, contains('color.other.soft'));

    // Something refers to it, so there is a question.
    await menu('Rename');
    await tester.enterText(field, 'house');
    await tester.pumpAndSettle();
    expect(find.textContaining('color.house.(suffix)'), findsOneWidget);
    await tester.tap(_caps('Rename').last);
    await tester.pumpAndSettle();
    await tester.tap(_caps('Remap tokens'));
    await tester.pumpAndSettle();
    expect(find.byType(TokenGroupDialog), findsNothing);
    expect(
      tokens.library['Global']!.tokens['color.house.soft']!.value,
      '{color.house.main}',
    );

    await tester.tap(inPanel('other'), buttons: kSecondaryButton);
    await tester.pumpAndSettle();
    await tester.tap(find.text('Delete'));
    await tester.pumpAndSettle();
    expect(tokens.library['Global']!.tokens.keys, {
      'plain', 'color.house.main', 'color.house.soft', //
    });
  });

  testWidgets('rotate beside the corner', (tester) async {
    final controller = await _pumpDemo(tester);
    final shape = controller.page!.objects.values.firstWhere(
      (s) => s.name == 'Corner radii',
    );
    controller.select([shape.id]);
    await tester.pumpAndSettle();
    final origin = tester.getTopLeft(find.byType(EditorViewport));
    final camera = controller.camera.value;
    final center = origin + camera.toScreen(shape.bounds.center);
    final arm =
        origin +
        camera.toScreen(shape.bounds.topRight) +
        const Offset(12, -12) -
        center;

    final gesture = await tester.startGesture(
      center + arm,
      kind: PointerDeviceKind.mouse,
    );
    await gesture.moveTo(center + Offset(-arm.dy, arm.dx));
    await tester.pump();
    await gesture.up();
    await tester.pumpAndSettle();
    expect(controller.selectedShapes.single.rotation, 90);
    controller.undo();
    expect(identical(controller.page![shape.id], shape), isTrue);
  });

  testWidgets('add and remove fills and strokes', (tester) async {
    final controller = await _pumpDemo(tester);
    final shape = controller.page!.objects.values.firstWhere(
      (s) => s.name == 'Corner radii',
    );
    Shape now() => controller.page![shape.id]!;
    Finder button(String label) =>
        find.byWidgetPredicate((w) => w is PpIconButton && w.label == label);
    Future<void> tap(Finder finder) async {
      await tester.ensureVisible(finder);
      await tester.tap(finder);
      await tester.pumpAndSettle();
    }

    controller.select([shape.id]);
    await tester.pumpAndSettle();
    await tap(button('Add fill'));
    expect(now().rawFills, hasLength(shape.rawFills.length + 1));
    expect(_sortable, findsOneWidget);
    await tap(button('Remove color').first);
    expect('${now().rawFills}', '${shape.rawFills}');

    await tap(button('Add stroke color'));
    await tap(
      find.byWidgetPredicate(
        (w) => w is PpSelect && w.label == 'Stroke position',
      ),
    );
    await tap(find.text('Outside'));
    expect(now().rawStrokes.first['strokeAlignment'], 'outer');
    await tap(button('Toggle stroke').first);
    expect(now().rawStrokes.first['hidden'], isTrue);
  });

  testWidgets('font, size and alignment in the design tab', (tester) async {
    final controller = await _pumpDemo(tester);
    controller.fonts = FontCatalog.parse(
      File('assets/gfonts.txt').readAsStringSync(),
    );
    final title = controller.page!.objects.values.firstWhere(
      (s) => s.name == 'Title',
    );
    Object? value(String key) =>
        commonTextAttrs(controller.selectedContents)[key];
    Finder select(String label) =>
        find.byWidgetPredicate((w) => w is PpSelect && w.label == label);

    controller.select([title.id]);
    await tester.pumpAndSettle();
    await tester.tap(
      find.descendant(
        of: find.byWidgetPredicate(
          (w) => w is TextChoice && w.attr == 'textAlign',
        ),
        matching: find.byWidgetPredicate(
          (w) => w is PpIconButton && w.label == 'Align right',
        ),
      ),
    );
    await tester.pumpAndSettle();
    expect(value('textAlign'), 'right');

    // Search and choose a font.
    await tester.tap(select('Font Family'));
    await tester.pumpAndSettle();
    await tester.enterText(
      find.descendant(
        of: select('Font Family'),
        matching: find.byType(EditableText),
      ),
      'dm mon',
    );
    await tester.pumpAndSettle();
    await tester.tap(find.text('DM Mono'));
    await tester.pumpAndSettle();
    expect(value('fontId'), 'gfont-dm-mono');

    // A field in the sidebar keeps the selected part of the text.
    controller
      ..startTextEditing(title.id)
      ..selectText(0, 2);
    await tester.pumpAndSettle();
    controller.selectText(0, 2);
    final size = find.descendant(
      of: find.byWidgetPredicate(
        (w) => w is PpNumberField && w.label == 'Font Size',
      ),
      matching: find.byType(EditableText),
    );
    await tester.showKeyboard(size);
    await tester.pumpAndSettle();
    expect(controller.editingTextId, title.id);
    await tester.enterText(size, '44');
    await tester.testTextInput.receiveAction(TextInputAction.done);
    await tester.pumpAndSettle();
    expect(value('fontSize'), 44);
    controller.selectText(0, 5);
    expect(value('fontSize'), isNull);
  });

  testWidgets('create a layout, adjust it and remove it again', (tester) async {
    final controller = await _pumpDemo(tester);
    final board = controller.page!.objects.values.firstWhere(
      (s) => s.name == 'Strokes',
    );
    Object? attr(String key) => controller.page![board.id]!.json[key];
    Future<void> tap(String label) async {
      await tester.tap(
        find.byWidgetPredicate((w) => w is PpIconButton && w.label == label),
      );
      await tester.pumpAndSettle();
    }

    controller.select([board.id]);
    await tester.pumpAndSettle();
    await tap('Add layout');
    await tester.tap(find.text('Flex layout'));
    await tester.pumpAndSettle();
    expect(attr('layout'), 'flex');
    await tap('Column');
    expect(attr('layoutFlexDir'), 'column');
    await tap('Height: fit content');
    expect(attr('layoutItemVSizing'), 'auto');

    // Children show their own settings.
    controller.select([controller.page![board.id]!.children.first]);
    await tester.pumpAndSettle();
    await tap('Width: fill');
    expect(controller.selectedShapes.single.json['layoutItemHSizing'], 'fill');
    expect(controller.selectedShapes.single.selrect.width, greaterThan(100));

    controller.select([board.id]);
    await tester.pumpAndSettle();
    await tester.sendKeyDownEvent(LogicalKeyboardKey.shiftLeft);
    await tester.sendKeyEvent(LogicalKeyboardKey.keyA);
    await tester.sendKeyUpEvent(LogicalKeyboardKey.shiftLeft);
    await tester.pumpAndSettle();
    expect(attr('layout'), isNull);
  });

  testWidgets('create a grid, adjust columns and cells', (tester) async {
    final controller = await _pumpDemo(tester);
    final board = controller.page!.objects.values.firstWhere(
      (s) => s.name == 'Strokes',
    );
    GridPlan plan() => GridPlan(controller.page![board.id]!);
    Future<void> tap(String label) async {
      final button = find.byWidgetPredicate(
        (w) => w is PpIconButton && w.label == label,
      );
      await tester.ensureVisible(button.first);
      await tester.tap(button.first);
      await tester.pumpAndSettle();
    }

    controller.select([board.id]);
    await tester.pumpAndSettle();
    await tap('Add layout');
    await tester.tap(find.text('Grid layout'));
    await tester.pumpAndSettle();
    final columns = plan().columns.length;
    // Columns and rows are only there when the grid is open.
    expect(_button('Add column'), findsNothing);
    await tester.tap(_caps('Edit grid'));
    await tester.pumpAndSettle();
    await tap('Add column');
    expect(plan().columns, hasLength(columns + 1));
    await tap('Remove column');
    expect(plan().columns, hasLength(columns));
    await tap('Select column');
    expect(controller.grids.completes(column: true), isTrue);
    controller.grids.clear();
    await tester.pumpAndSettle();
    await tester.tap(_caps('Exit'));
    await tester.pumpAndSettle();
    expect(controller.grids.isActive, isFalse);

    final child = controller.page![board.id]!.children.last;
    controller.select([child]);
    await tester.pumpAndSettle();
    await tap('Horizontal center');
    expect(plan().cellOf(child)!.json['justifySelf'], 'center');
    await tap('Horizontal center');
    expect(plan().cellOf(child)!.json.containsKey('justifySelf'), isFalse);
    // Fixed cells have a start and an end.
    await tester.tap(_caps('Manual'));
    await tester.pumpAndSettle();
    final span = find.descendant(
      of: find.byWidgetPredicate(
        (w) => w is PpNumberField && w.label == 'Row to',
      ),
      matching: find.byType(EditableText),
    );
    await tester.ensureVisible(span);
    await tester.showKeyboard(span);
    await tester.enterText(span, '${plan().cellOf(child)!.row + 2}');
    await tester.testTextInput.receiveAction(TextInputAction.done);
    await tester.pumpAndSettle();
    expect(plan().cellOf(child)!.rowSpan, 2);

    // An area with a name, afterwards without one again.
    final area = _caps('Area');
    await tester.ensureVisible(area);
    await tester.tap(area);
    await tester.pumpAndSettle();
    final name = find.descendant(
      of: find.byWidgetPredicate(
        (w) => w is PpTextField && w.hint == 'Area name',
      ),
      matching: find.byType(EditableText),
    );
    await tester.enterText(name, 'Head');
    await tester.testTextInput.receiveAction(TextInputAction.done);
    await tester.pumpAndSettle();
    expect(plan().cellOf(child)!.areaName, 'Head');
    expect(plan().cellOf(child)!.rowSpan, 2);
    await tester.tap(_caps('Auto'));
    await tester.pumpAndSettle();
    expect(plan().cellOf(child)!.position, 'auto');
    expect(name, findsNothing);
  });

  testWidgets('edit a grid on the canvas', (tester) async {
    final controller = await _pumpDemo(tester);
    final board = controller.page!.objects.values.firstWhere(
      (s) => s.name == 'Strokes',
    );
    controller
      ..select([board.id])
      ..toggleLayout(LayoutKind.grid)
      ..editGridOf(controller.page![board.id]!, 'Columns', (plan) {
        plan.setTracks([
          for (var i = 0; i < 3; i++) kDefaultTrack,
        ], column: true);
      });
    await tester.pumpAndSettle();
    final viewport = find.byType(EditorViewport);
    controller.camera.value = Camera.fit(
      controller.page![board.id]!.bounds,
      tester.getSize(viewport),
      padding: 180,
    );
    await tester.pumpAndSettle();
    GridPlan plan() => GridPlan(controller.page![board.id]!);
    GridFrame frame() => GridFrame.of(controller)!;
    Offset onScreen(Offset at) =>
        tester.getTopLeft(viewport) +
        MatrixUtils.transformPoint(
          Matrix4.fromFloat64List(frame().transform),
          at,
        );
    Future<void> click(Offset at, {int buttons = kPrimaryButton}) async {
      await tester.tapAt(
        onScreen(at),
        kind: PointerDeviceKind.mouse,
        buttons: buttons,
      );
      await tester.pumpAndSettle(const Duration(milliseconds: 400));
    }

    Offset cell(int row, int column) =>
        frame().cellRect(plan().cellAt(row, column)!)!.center;

    // Double click into empty space, here into the padding of the board.
    controller.setLayoutAttrs(
      'Margin',
      (_) => {
        'layoutPadding': {'p1': 24, 'p2': 24, 'p3': 24, 'p4': 24},
      },
    );
    await tester.pumpAndSettle();
    final edge =
        tester.getTopLeft(viewport) +
        controller.camera.value.toScreen(
          controller.page![board.id]!.bounds.topLeft + const Offset(8, 8),
        );
    await tester.tapAt(edge, kind: PointerDeviceKind.mouse);
    await tester.pump(const Duration(milliseconds: 80));
    await tester.tapAt(edge, kind: PointerDeviceKind.mouse);
    await tester.pumpAndSettle();
    expect(controller.grids.board?.id, board.id);
    expect(find.byType(GridOverlay), findsOneWidget);
    expect(_caps('Locate'), findsOneWidget);

    await click(cell(1, 1));
    expect(controller.grids.selection, {plan().cellAt(1, 1)!.id});
    expect(_caps('Grid Cell'), findsOneWidget);
    await tester.sendKeyDownEvent(LogicalKeyboardKey.shiftLeft);
    await click(cell(1, plan().columns.length));
    await tester.sendKeyUpEvent(LogicalKeyboardKey.shiftLeft);
    expect(controller.grids.completes(column: false), isTrue);

    // The menu applies to the selection, on another cell only to that one.
    await click(cell(1, 1), buttons: kSecondaryButton);
    expect(find.text('Copy rows'), findsOneWidget);
    await tester.tap(find.text('Merge cells'));
    await tester.pumpAndSettle();
    expect(plan().cellAt(1, 1)!.columnSpan, greaterThan(1));
    controller.undo();
    await tester.pumpAndSettle();
    await click(cell(1, 2), buttons: kSecondaryButton);
    expect(find.text('Create area'), findsOneWidget);
    await tester.sendKeyEvent(LogicalKeyboardKey.escape);
    await tester.pumpAndSettle();
    expect(controller.grids.isActive, isTrue, reason: 'only the menu closed');

    // The size is above the column and can be typed there.
    await click(frame().headRect((index: 0, column: true)).center);
    final field = find.descendant(
      of: find.byType(GridOverlay),
      matching: find.byType(EditableText),
    );
    expect(field, findsOneWidget);
    await tester.enterText(field, '80');
    await tester.testTextInput.receiveAction(TextInputAction.done);
    await tester.pumpAndSettle();
    expect(plan().columns.first, {'type': 'fixed', 'value': 80});
    expect(field, findsNothing);

    // Drag a boundary, then append a column.
    final columns = plan().columns.length;
    final drag = await tester.startGesture(
      onScreen(frame().markerCenter((index: 1, column: true))),
      kind: PointerDeviceKind.mouse,
    );
    await drag.moveBy(Offset(10 * controller.camera.value.zoom, 0));
    await drag.moveBy(Offset(10 * controller.camera.value.zoom, 0));
    await drag.up();
    await tester.pumpAndSettle();
    expect(plan().columns.first, {'type': 'fixed', 'value': 100});
    await click(frame().addRect(column: true).center);
    expect(plan().columns, hasLength(columns + 1));

    await tester.sendKeyEvent(LogicalKeyboardKey.escape);
    await tester.pumpAndSettle();
    expect(controller.grids.isActive, isFalse);
    expect(controller.selection, {board.id});
  });

  testWidgets('alignment, shadow, blur and gradient', (tester) async {
    final controller = await _pumpDemo(tester);
    final id = controller.page!.objects.values
        .firstWhere((s) => s.name == 'Corner radii')
        .id;
    Shape shape() => controller.page![id]!;
    Future<void> tap(String label) async {
      final button = find.byWidgetPredicate(
        (w) => w is PpIconButton && w.label.startsWith(label),
      );
      await tester.scrollUntilVisible(
        button.first,
        120,
        scrollable: find
            .descendant(
              of: find.byType(DesignPanel),
              matching: find.byType(Scrollable),
            )
            .first,
      );
      await tester.tap(button.first);
      await tester.pumpAndSettle();
    }

    controller.select([id]);
    await tester.pumpAndSettle();
    await tap('Align left');
    expect(
      shape().bounds.left,
      controller.page![shape().parentId]!.bounds.left,
    );
    await tester.tap(find.bySemanticsLabel('Pin top'));
    await tester.pumpAndSettle();
    expect(shape().json['constraintsV'], 'scale');

    // The kind of fill is in the color picker.
    await tester.tap(find.bySemanticsLabel('Select color').first);
    await tester.pumpAndSettle();
    await tester.tap(
      find.byWidgetPredicate((w) => w is PpSelect && w.label == 'Color type'),
    );
    await tester.pumpAndSettle();
    await tester.tap(find.text('Gradient').last);
    await tester.pumpAndSettle();
    List<Json> stops() =>
        gradientStops(gradientOf(shape().rawFills.first, 'fill')!);
    await tester.tap(_button('Add color stop'));
    await tester.pumpAndSettle();
    expect(stops(), hasLength(3));
    // The new stop is chosen, the color field only changes that one.
    final first = stops().first['color'];
    await tester.enterText(
      find.descendant(
        of: find.byType(ColorInputs),
        matching: find.byWidgetPredicate(
          (w) => w is EditableText && w.controller.text.length == 6,
        ),
      ),
      '12ab34',
    );
    await tester.testTextInput.receiveAction(TextInputAction.done);
    await tester.pumpAndSettle();
    expect(stops()[1]['color'], '#12ab34');
    expect(stops().first['color'], first);
    final marker = find.bySemanticsLabel('Color stop 2');
    final depth = controller.historyDepth;
    await tester.drag(marker, const Offset(300, 0));
    await tester.pumpAndSettle();
    // Dragged all the way to the right, in one step. At the same position the
    // order stays.
    expect(stops()[1]['color'], '#12ab34');
    expect(stops()[1]['offset'], 1);
    expect(controller.historyDepth, depth + 1);

    // The same stops on the canvas. The picker stays open.
    final corner = tester.getTopLeft(find.byType(EditorViewport));
    GradientHandles handles() => controller.gradients.handles!;
    controller.camera.value = Camera(
      pan: const Offset(150, 150) - shape().selrect.topLeft,
    );
    await tester.pumpAndSettle();
    Offset at(Offset point) => corner + controller.camera.value.toScreen(point);
    expect(handles().stops, hasLength(3));
    expect(handles().width, isNull);
    await tester.tapAt(at(Offset.lerp(handles().start, handles().end, 0.5)!));
    await tester.pumpAndSettle();
    expect(find.byType(PickerFrame), findsOneWidget);
    expect(stops(), hasLength(4));
    expect(controller.gradients.stop, 1);
    expect(controller.historyDepth, depth + 2);
    final end = handles().end;
    await tester.dragFrom(at(end), const Offset(30, 20));
    await tester.pumpAndSettle();
    expect((handles().end - end).dx, closeTo(30, 0.1));
    expect((handles().end - end).dy, closeTo(20, 0.1));
    expect(controller.gradients.stop, 3);
    // A click beside it closes it as always.
    await tester.tapAt(corner + const Offset(20, 20));
    await tester.pumpAndSettle();
    expect(find.byType(PickerFrame), findsNothing);
    expect(controller.gradients.handles, isNull);

    await tap('Add shadow');
    expect(shape().shadows, hasLength(1));
    await tap('Add blur');
    expect(shape().layerBlur, 4);
    await tap('Add blur');
    expect((shape().layerBlur, shape().backgroundBlur), (4, 4));
    expect(_button('Add blur'), findsNothing);
    await tap('Remove blur');
    expect((shape().layerBlur, shape().backgroundBlur), (0, 4));
  });

  testWidgets('create, apply, change and detach a token', (tester) async {
    final controller = await _pumpDemo(tester);
    final id = controller.page!.objects.values
        .firstWhere((s) => s.name == 'Corner radii')
        .id;
    Shape shape() => controller.page![id]!;
    controller.select([id]);
    await tester.pumpAndSettle();
    await tester.tap(_caps('tokens'));
    await tester.pumpAndSettle();
    await tester.tap(_button('Add token: Color'));
    await tester.pumpAndSettle();

    Finder field(int index) => find
        .descendant(
          of: find.byType(TokenDialog),
          matching: find.byType(EditableText),
        )
        .at(index);
    await tester.enterText(field(0), 'accent');
    await tester.enterText(field(1), '#ff0080');
    await tester.pumpAndSettle();
    expect(find.text('Resolved value: #ff0080'), findsOneWidget);
    await tester.tap(_caps('Save').last);
    await tester.pumpAndSettle();
    expect(find.byType(TokenDialog), findsNothing);
    expect(controller.tokens.library.active['accent']!.value, '#ff0080');

    final pill = find.descendant(
      of: find.byType(TokenPanel),
      matching: find.text('accent'),
    );
    await tester.tap(pill);
    await tester.pumpAndSettle();
    expect(shape().rawFills.first['fillColor'], '#ff0080');
    expect(appliedTokens(shape()), {'fill': 'accent'});

    // In the menu the places have a check mark or not.
    MenuEntry place(String label) => tester
        .widgetList<CanvasMenu>(find.byType(CanvasMenu))
        .single
        .entries
        .firstWhere((entry) => entry.label == label);
    await tester.tap(pill, buttons: kSecondaryButton);
    await tester.pumpAndSettle();
    expect((place('Fill').checked, place('Stroke').checked), (true, false));
    await tester.tap(find.text('Stroke').last);
    await tester.pumpAndSettle();
    expect(appliedTokens(shape()), {'fill': 'accent', 'strokeColor': 'accent'});
    controller.undo();
    await tester.pumpAndSettle();

    await tester.tap(pill, buttons: kSecondaryButton);
    await tester.pumpAndSettle();
    await tester.tap(find.text('Edit token'));
    await tester.pumpAndSettle();
    await tester.enterText(field(1), '{nosuchtoken}');
    await tester.pumpAndSettle();
    expect(find.textContaining('nosuchtoken'), findsWidgets);
    await tester.enterText(field(1), 'rgba(0, 0, 255, 0.5)');
    await tester.tap(_caps('Save').last);
    await tester.pumpAndSettle();
    expect(shape().rawFills.first['fillColor'], '#0000ff');

    await tester.tap(pill);
    await tester.pumpAndSettle();
    expect(appliedTokens(shape()), isEmpty);
    expect(shape().rawFills.first['fillOpacity'], 0.5);
  });

  testWidgets('create variants, name them and switch on a copy', (
    tester,
  ) async {
    final controller = await _pumpDemo(tester);
    controller
      ..select([
        controller.page!.objects.values
            .firstWhere((s) => s.name == 'Strokes')
            .id,
      ])
      ..createComponentFromSelection();
    final first = controller.selection.single;
    await tester.pumpAndSettle();
    await tester.tap(_button('Create variant'));
    await tester.pumpAndSettle();
    final second = controller.selection.single;
    expect(second, isNot(first));
    expect(_layer('Value 1'), findsOneWidget);

    final section = find.byType(ComponentSection);
    Finder field(int index) => find
        .descendant(of: section, matching: find.byType(EditableText))
        .at(index);
    // First the name of the property, then its value.
    await tester.enterText(field(1), 'off');
    await tester.testTextInput.receiveAction(TextInputAction.done);
    await tester.pumpAndSettle();
    expect(controller.page![second]!.json['variantName'], 'off');
    controller.select([controller.page![second]!.parentId]);
    await tester.pumpAndSettle();
    await tester.enterText(field(0), 'Size');
    await tester.testTextInput.receiveAction(TextInputAction.done);
    await tester.pumpAndSettle();
    expect(controller.variants.selectedSet!.names, ['Size']);

    controller.insertComponent(
      controller.variants.components.single.item,
      visible: const Rect.fromLTWH(0, 1000, 500, 500),
    );
    final copy = controller.selection.single;
    await tester.pumpAndSettle();
    await tester.tap(
      find.descendant(of: section, matching: find.text('Value 1')),
    );
    await tester.pumpAndSettle();
    await tester.tap(find.text('off').last);
    await tester.pumpAndSettle();
    expect(controller.page![copy]!.json['shapeRef'], second);
  });

  testWidgets('write, read, change and delete an annotation', (tester) async {
    final controller = await _pumpDemo(tester);
    controller.select([
      controller.page!.objects.values.firstWhere((s) => s.name == 'Strokes').id,
    ]);
    expect(controller.createComponentFromSelection(), isNull);
    final main = controller.selectedShapes.single;
    String? note() => controller.annotations.of(controller.page![main.id]!);
    final field = find.descendant(
      of: find.byType(PpTextArea),
      matching: find.byType(EditableText),
    );
    await tester.pumpAndSettle();

    // From the menu of the component in the design tab.
    await tester.tap(_button('Component options'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Create annotation'));
    await tester.pumpAndSettle();
    expect(find.text('0/300'), findsOneWidget);
    // It cannot be saved empty.
    await tester.tap(_button('Save annotation'));
    await tester.pumpAndSettle();
    expect(field, findsOneWidget);
    await tester.enterText(field, 'a' * 310);
    await tester.pump();
    expect(find.text('300/300'), findsOneWidget);
    await tester.enterText(field, 'First Version');
    await tester.pump();
    await tester.tap(_button('Save annotation'));
    await tester.pumpAndSettle();
    expect(note(), 'First Version');
    expect(field, findsNothing);
    expect(find.text('First Version'), findsOneWidget);

    // Collapsed, only the heading remains.
    await tester.tap(find.text('Annotation'));
    await tester.pumpAndSettle();
    expect(find.text('First Version'), findsNothing);
    await tester.tap(find.text('Annotation'));
    await tester.pumpAndSettle();

    // Escape discards, a click beside it saves.
    await tester.tap(_button('Edit annotation'));
    await tester.pumpAndSettle();
    await tester.enterText(field, 'Discarded');
    await tester.sendKeyEvent(LogicalKeyboardKey.escape);
    await tester.pumpAndSettle();
    expect(note(), 'First Version');
    await tester.tap(_button('Edit annotation'));
    await tester.pumpAndSettle();
    await tester.enterText(field, 'Second Version');
    await tester.tapAt(
      tester.getTopLeft(find.byType(EditorViewport)) + const Offset(40, 700),
      kind: PointerDeviceKind.mouse,
    );
    await tester.pumpAndSettle();
    expect(note(), 'Second Version');
    expect(controller.selection, isEmpty);

    controller.select([main.id]);
    await tester.pumpAndSettle();
    // Deleting only happens after the confirmation.
    await tester.tap(_button('Delete annotation'));
    await tester.pumpAndSettle();
    await tester.tap(_caps('Cancel'));
    await tester.pumpAndSettle();
    expect(note(), 'Second Version');
    await tester.tap(_button('Delete annotation'));
    await tester.pumpAndSettle();
    await tester.sendKeyEvent(LogicalKeyboardKey.enter);
    await tester.pumpAndSettle();
    expect(note(), isNull);
    expect(find.text('Annotation'), findsNothing);
    controller.undo();
    await tester.pumpAndSettle();
    expect(find.text('Second Version'), findsOneWidget);
  });

  testWidgets('toggle the pixel grid and snapping to it', (tester) async {
    final controller = await _pumpDemo(tester);
    expect(controller.shows(ViewFlag.pixelGrid), isTrue);
    expect(controller.shows(ViewFlag.snapToPixels), isTrue);
    await tester.tapAt(
      tester.getTopLeft(find.byType(EditorViewport)) + const Offset(40, 700),
      kind: PointerDeviceKind.mouse,
    );
    await tester.pumpAndSettle();
    await tester.sendKeyEvent(LogicalKeyboardKey.comma);
    expect(controller.shows(ViewFlag.snapToPixels), isFalse);
    expect(controller.shows(ViewFlag.pixelGrid), isTrue);

    // Without snapping, dragging keeps what the mouse gives.
    controller.camera.value = const Camera(zoom: 4);
    final shape = controller.page!.objects.values.firstWhere(
      (s) => s.name == 'Corner radii',
    );
    controller.toggleView(ViewFlag.alignment);
    await tester.pumpAndSettle();
    final gesture = await tester.startGesture(
      tester.getTopLeft(find.byType(EditorViewport)) +
          controller.camera.value.toScreen(shape.bounds.center),
      kind: PointerDeviceKind.mouse,
    );
    await gesture.moveBy(const Offset(21, 0));
    await gesture.moveBy(const Offset(20, 0));
    await gesture.up();
    await tester.pumpAndSettle();
    expect(
      controller.page![shape.id]!.selrect.left - shape.selrect.left,
      closeTo(10.25, 1e-9),
    );

    Finder grid() => find.byWidgetPredicate(
      (w) => w is CustomPaint && w.painter is PixelGridPainter,
    );
    expect(grid(), findsOneWidget);
    await tester.sendKeyDownEvent(LogicalKeyboardKey.shiftLeft);
    await tester.sendKeyEvent(LogicalKeyboardKey.comma);
    await tester.sendKeyUpEvent(LogicalKeyboardKey.shiftLeft);
    await tester.pumpAndSettle();
    expect(controller.shows(ViewFlag.pixelGrid), isFalse);
    expect(controller.shows(ViewFlag.snapToPixels), isFalse);
    expect(grid(), findsNothing);

    // Without a selection, color and opacity are in the design tab.
    controller.select(const []);
    await tester.pumpAndSettle();
    expect(find.text('0E9BE9'), findsOneWidget);
    await tester.enterText(find.text('20').last, '50');
    await tester.testTextInput.receiveAction(TextInputAction.done);
    await tester.pumpAndSettle();
    expect(controller.page!.meta['pixelGridOpacity'], 0.5);
    expect(controller.page!.meta['pixelGridColor'], '#0E9BE9');
  });

  testWidgets('focus mode on and off', (tester) async {
    final controller = await _pumpDemo(tester);
    final shape = controller.page!.objects.values.firstWhere(
      (s) => s.name == 'Corner radii',
    );
    await tester.tapAt(
      tester.getTopLeft(find.byType(EditorViewport)) + const Offset(40, 700),
      kind: PointerDeviceKind.mouse,
    );
    controller.select([shape.id]);
    await tester.pumpAndSettle();
    final camera = controller.camera.value;
    await tester.sendKeyEvent(LogicalKeyboardKey.keyF);
    await tester.pumpAndSettle();
    expect(controller.focus.isActive, isTrue);
    expect(controller.camera.value.zoom, greaterThan(camera.zoom));
    expect(find.text('Focus mode'), findsOneWidget);
    // Only the one layer is in the list, with its name above.
    expect(find.text('Corner radii'), findsNWidgets(2));
    expect(find.text('Strokes'), findsNothing);

    final origin = tester.getTopLeft(find.byType(EditorViewport));
    await tester.tapAt(
      origin + controller.camera.value.toScreen(shape.bounds.center),
      kind: PointerDeviceKind.mouse,
    );
    await tester.pumpAndSettle();
    expect(controller.selection, {shape.id});

    await tester.tap(find.text('Focus mode'));
    await tester.pumpAndSettle();
    expect(controller.focus.isActive, isFalse);
    expect(controller.camera.value, camera);
    expect(find.text('Strokes'), findsOneWidget);
    expect(find.text('Focus mode'), findsNothing);
  });

  testWidgets('show the history, jump in it and close it', (tester) async {
    final controller = await _pumpDemo(tester);
    await tester.tap(_button('History'));
    await tester.pumpAndSettle();
    expect(find.byType(DesignPanel), findsNothing);
    expect(find.text('There are no history changes so far'), findsOneWidget);

    String id(String name) =>
        controller.page!.objects.values.firstWhere((s) => s.name == name).id;
    controller
      ..select([id('Corner radii')])
      ..moveSelectionBy(const Offset(3, 0))
      ..select([id('Strokes')])
      ..flipSelection(horizontal: true)
      ..select([id('Corner radii'), id('Strokes')])
      ..setAllHidden(controller.selectedShapes, true);
    await tester.pumpAndSettle();
    double top(String label) => tester.getTopLeft(find.text(label)).dy;
    expect(top('Hide'), lessThan(top('Flip horizontal')));
    expect(top('Flip horizontal'), lessThan(top('Move')));
    expect(find.text('Corner radii · just now'), findsOneWidget);
    expect(find.text('2 layers · just now'), findsOneWidget);
    await tester.tap(_button('Show details'));
    await tester.pumpAndSettle();
    expect(find.textContaining('\n'), findsOneWidget);
    expect(controller.historyDepth, 3);

    await tester.tap(find.text('Move'));
    await tester.pumpAndSettle();
    expect(controller.historyDepth, 1);
    expect(controller.page![id('Strokes')]!.hidden, isFalse);
    expect(find.text('Hide'), findsOneWidget);
    await tester.tap(find.text('Hide'));
    await tester.pumpAndSettle();
    expect(controller.historyDepth, 3);
    expect(controller.page![id('Strokes')]!.hidden, isTrue);

    // Escape first clears the selection, then it closes the history.
    await tester.tapAt(
      tester.getTopLeft(find.byType(EditorViewport)) + const Offset(40, 700),
      kind: PointerDeviceKind.mouse,
    );
    controller.select([id('Star')]);
    await tester.pumpAndSettle();
    await tester.sendKeyEvent(LogicalKeyboardKey.escape);
    await tester.pumpAndSettle();
    expect(controller.selection, isEmpty);
    expect(find.byType(HistoryPanel), findsOneWidget);
    await tester.sendKeyEvent(LogicalKeyboardKey.escape);
    await tester.pumpAndSettle();
    expect(find.byType(HistoryPanel), findsNothing);
    expect(find.byType(DesignPanel), findsOneWidget);

    await tester.sendKeyDownEvent(LogicalKeyboardKey.controlLeft);
    await tester.sendKeyDownEvent(LogicalKeyboardKey.altLeft);
    await tester.sendKeyEvent(LogicalKeyboardKey.keyH);
    await tester.sendKeyUpEvent(LogicalKeyboardKey.altLeft);
    await tester.sendKeyUpEvent(LogicalKeyboardKey.controlLeft);
    await tester.pumpAndSettle();
    expect(find.byType(HistoryPanel), findsOneWidget);
    await tester.tap(_button('Close history'));
    await tester.pumpAndSettle();
    expect(find.byType(HistoryPanel), findsNothing);
  });

  testWidgets('swap components in the design tab', (tester) async {
    final controller = await _pumpDemo(tester);
    for (final (shape, name) in const [
      ('Star', 'Shapes / Star'),
      ('Corner radii', 'Shapes / Corners'),
      ('Title', 'Header'),
    ]) {
      controller
        ..select([
          controller.page!.objects.values.firstWhere((s) => s.name == shape).id,
        ])
        ..createComponentFromSelection()
        ..rename(controller.selectedShapes.single, name);
    }
    controller.insertComponent(
      controller.library.components.firstWhere((c) => c.name == 'Star'),
      visible: const Rect.fromLTWH(0, 1000, 500, 500),
    );
    final copy = controller.selection.single;
    await tester.pumpAndSettle();
    final panel = find.byType(DesignPanel);
    Finder inPanel(Finder finder) =>
        find.descendant(of: panel, matching: finder);
    // Where the copy comes from is below the name.
    expect(inPanel(find.text('Shapes • Star')), findsOneWidget);

    await tester.tap(inPanel(find.text('Shapes • Star')));
    await tester.pumpAndSettle();
    // The rest of the sidebar makes room, the list starts in the same folder.
    expect(_button('Clip content'), findsNothing);
    expect(inPanel(find.text('Corners')), findsOneWidget);
    expect(inPanel(find.text('Header')), findsNothing);
    await tester.tap(inPanel(find.text('Shapes')));
    await tester.pumpAndSettle();
    expect(inPanel(find.text('Header')), findsOneWidget);
    expect(inPanel(find.text('Corners')), findsNothing);

    await tester.enterText(inPanel(find.byType(EditableText)), 'corn');
    await tester.pumpAndSettle();
    await tester.tap(inPanel(find.text('Shapes • Corners')));
    await tester.pumpAndSettle();
    expect(controller.selection, {copy});
    expect(inPanel(find.text('Shapes • Corners')), findsOneWidget);
    expect(_button('Clip content'), findsOneWidget);

    // A different selection ends swapping.
    await tester.tap(inPanel(find.text('Shapes • Corners')));
    await tester.pumpAndSettle();
    expect(inPanel(_caps('Swap component')), findsOneWidget);
    controller.select(const []);
    await tester.pumpAndSettle();
    controller.select([copy]);
    await tester.pumpAndSettle();
    expect(inPanel(_caps('Swap component')), findsNothing);
  });

  testWidgets('narrow windows only show one sidebar', (tester) async {
    final controller = await _pumpDemo(tester);
    // iPad in portrait.
    tester.view.physicalSize = const Size(834, 1194);
    await tester.pumpAndSettle();
    expect(find.byType(DesignPanel), findsOneWidget);
    expect(find.byType(LayersList), findsNothing);
    await tester.tap(find.bySemanticsLabel('Show left sidebar'));
    await tester.pumpAndSettle();
    expect(find.byType(DesignPanel), findsNothing);
    expect(find.byType(LayersList), findsOneWidget);
    // Undo and saving are at the bottom right of the canvas then.
    expect(_button('Undo'), findsOneWidget);
    await _choose(tester, 'View', 'Hide rulers');
    expect(controller.shows(ViewFlag.rulers), isFalse);
    await tester.tap(_button('Hide left sidebar'));
    await tester.pumpAndSettle();
    expect(find.byType(LayersList), findsNothing);
  });

  testWidgets('search layers, hide rulers and sidebars', (tester) async {
    final controller = await _pumpDemo(tester);
    await tester.tap(_button('Search'));
    await tester.pumpAndSettle();
    await tester.enterText(find.byType(EditableText).first, 'corner rad');
    await tester.pumpAndSettle();
    await tester.tap(_layer('Corner radii'));
    await tester.pumpAndSettle();
    expect(controller.selectedShapes.single.name, 'Corner radii');
    expect(find.text('Title'), findsNothing);
    await tester.tap(_button('Close search'));
    await tester.pumpAndSettle();
    expect(find.text('Title'), findsWidgets);

    // With the keyboard: search, step through, replace, close.
    Future<void> press(LogicalKeyboardKey key) async {
      await tester.sendKeyDownEvent(LogicalKeyboardKey.control);
      await tester.sendKeyEvent(key);
      await tester.sendKeyUpEvent(LogicalKeyboardKey.control);
      await tester.pumpAndSettle();
    }

    await press(LogicalKeyboardKey.keyH);
    final fields = find.descendant(
      of: find.byType(LayersTab),
      matching: find.byType(EditableText),
    );
    expect(fields, findsNWidgets(2));
    await tester.enterText(fields.first, 'strokes');
    await tester.pumpAndSettle();
    expect(find.text('1 match'), findsOneWidget);
    await tester.testTextInput.receiveAction(TextInputAction.done);
    await tester.pumpAndSettle();
    expect(find.text('1 / 1'), findsOneWidget);
    final title = controller.selectedShapes.single;
    expect(title.type, ShapeType.text);
    await tester.enterText(fields.last, 'Lines');
    await tester.tap(_caps('Replace all'));
    await tester.pumpAndSettle();
    expect(
      plainContent(asJson(controller.page![title.id]!.json['content'])),
      'Lines',
    );
    expect(find.text('No matches'), findsOneWidget);
    expect(find.text('Replaced in one layer.'), findsOneWidget);
    await press(LogicalKeyboardKey.keyF);
    expect(fields, findsOneWidget);
    await tester.sendKeyEvent(LogicalKeyboardKey.escape);
    await tester.pumpAndSettle();
    expect(fields, findsNothing);
    controller.undo();
    await tester.pumpAndSettle();

    await _choose(tester, 'View', 'Hide rulers');
    expect(tester.widget<Rulers>(find.byType(Rulers)).visible, isFalse);
    await _choose(tester, 'View', 'Show / Hide UI');
    expect(find.byType(DesignPanel), findsNothing);
    expect(find.byType(LayersList), findsNothing);
  });

  testWidgets('without a selection the design tab shows the background', (
    tester,
  ) async {
    final controller = await _pumpDemo(tester);
    final field = find.descendant(
      of: find.byType(DesignPanel),
      matching: find.byType(EditableText),
    );
    await tester.enterText(field.first, '112233');
    await tester.testTextInput.receiveAction(TextInputAction.done);
    await tester.pumpAndSettle();
    expect(controller.page!.background, '#112233');
    controller.undo();
    expect(controller.page!.background, isNot('#112233'));
  });

  testWidgets('select several pages, delete them together and reorder them', (
    tester,
  ) async {
    final controller = await _pumpDemo(tester);
    controller
      ..addPage()
      ..addPage()
      ..selectPage(0);
    await tester.pumpAndSettle();
    final list = find.byType(PagesList);
    Finder row(String name) =>
        find.descendant(of: list, matching: find.text(name));
    Future<void> tapWith(LogicalKeyboardKey key, String name) async {
      await tester.sendKeyDownEvent(key);
      await tester.tap(row(name));
      await tester.sendKeyUpEvent(key);
      await tester.pumpAndSettle(const Duration(milliseconds: 400));
    }

    // Both ways only select, the open page stays.
    await tapWith(LogicalKeyboardKey.shiftLeft, 'Page 3');
    await tapWith(LogicalKeyboardKey.controlLeft, 'Shapes');
    expect(controller.pageIndex, 0);
    await tester.tap(row('Second page'), buttons: kSecondaryMouseButton);
    await tester.pumpAndSettle();
    expect(find.text('Rename'), findsNothing);
    await tester.tap(find.text('Delete pages'));
    await tester.pumpAndSettle();
    expect(find.textContaining('the 2 selected pages'), findsOneWidget);
    await tester.sendKeyEvent(LogicalKeyboardKey.enter);
    await tester.pumpAndSettle();
    List<String> names() => [
      for (final page in controller.document!.pages) page.name,
    ];
    expect(names(), ['Shapes', 'Page 4']);
    expect(controller.pageIndex, 0);

    // Dragging reorders, what was open stays open.
    final drag = await tester.startGesture(
      tester.getCenter(row('Page 4')),
      kind: PointerDeviceKind.mouse,
    );
    await drag.moveBy(const Offset(0, -20));
    await tester.pump();
    await drag.moveBy(const Offset(0, -30));
    await tester.pumpAndSettle();
    await drag.up();
    await tester.pumpAndSettle();
    expect(names(), ['Page 4', 'Shapes']);
    expect(controller.page!.name, 'Shapes');

    // An empty page “---” is a line that cannot be opened.
    controller.renamePage(0, '---');
    await tester.pumpAndSettle();
    expect(row('---'), findsNothing);
    await tester.tapAt(tester.getTopLeft(list) + const Offset(60, 16));
    await tester.pumpAndSettle(const Duration(milliseconds: 400));
    expect(controller.page!.name, 'Shapes');
  }, variant: TargetPlatformVariant.only(TargetPlatform.windows));

  testWidgets('size presets and portrait for boards', (tester) async {
    final controller = await _pumpDemo(tester);
    controller.select([
      controller.page!.objects.values.firstWhere((s) => s.name == 'Strokes').id,
    ]);
    await tester.pumpAndSettle();
    Size size() => controller.selectedShapes.single.selrect.size;
    await tester.tap(
      find.byWidgetPredicate((w) => w is PpSelect && w.label == 'Size presets'),
    );
    await tester.pumpAndSettle();
    await tester.tap(find.textContaining('iPhone 16 Pro  '));
    await tester.pumpAndSettle();
    expect(size(), const Size(402, 874));
    await tester.tap(_button('Landscape'));
    await tester.pumpAndSettle();
    expect(size(), const Size(874, 402));
  });

  testWidgets('position and rulers count from the board', (tester) async {
    final controller = await _pumpDemo(tester);
    final board = controller.page!.objects.values.firstWhere(
      (s) => s.name == 'Strokes',
    );
    final child = controller.page![board.children.first]!;
    expect(board.selrect.left, isNonZero);
    controller.select([child.id]);
    await tester.pumpAndSettle();
    final x = find.byWidgetPredicate(
      (w) => w is PpNumberField && w.label == 'X',
    );
    expect(
      tester.widget<PpNumberField>(x).value,
      child.bounds.left - board.selrect.left,
    );
    expect(Rulers.originOf(controller), board.selrect.topLeft);

    await tester.enterText(
      find.descendant(of: x, matching: find.byType(EditableText)),
      '50',
    );
    await tester.testTextInput.receiveAction(TextInputAction.done);
    await tester.pumpAndSettle();
    expect(
      controller.page![child.id]!.bounds.left,
      closeTo(board.selrect.left + 50, 0.01),
    );
  });

  testWidgets('stroke width per side and custom dashes', (tester) async {
    final controller = await _pumpDemo(tester);
    final shape = controller.page!.objects.values.firstWhere(
      (s) => s.name == 'Corner radii',
    );
    controller.select([shape.id]);
    await tester.pumpAndSettle();
    controller.updateSelected(
      'Stroke',
      (s) => addPaint(clearPaints(s, PaintKind.stroke), PaintKind.stroke),
    );
    await tester.pumpAndSettle();
    Json stroke() => controller.page![shape.id]!.rawStrokes.single;
    Finder field(String label) =>
        find.byWidgetPredicate((w) => w is PpNumberField && w.label == label);
    Future<void> enter(String label, String value) async {
      await tester.enterText(
        find.descendant(of: field(label), matching: find.byType(EditableText)),
        value,
      );
      await tester.testTextInput.receiveAction(TextInputAction.done);
      await tester.pumpAndSettle();
    }

    expect(field('Left (inline start)'), findsNothing);
    await tester.tap(_button('Stroke per side'));
    await tester.pumpAndSettle();
    await enter('Left (inline start)', '6');
    expect(stroke()['strokeWidthLeft'], 6);
    expect(stroke()['strokeWidthTop'], 1);
    expect(stroke()['strokeWidth'], 1);
    expect(tester.widget<PpNumberField>(field('Stroke width')).value, isNull);
    await enter('Stroke width', '3');
    expect(stroke()['strokeWidthLeft'], 3);

    expect(field('Dash'), findsNothing);
    controller.updateSelected(
      'Stroke style',
      (s) => patchPaint(
        s,
        PaintKind.stroke,
        0,
        (e) => {...e, 'strokeStyle': 'dashed'},
      ),
    );
    await tester.pumpAndSettle();
    expect(tester.widget<PpNumberField>(field('Dash')).value, 13);
    await enter('Gap', '4');
    expect(stroke()['strokeGap'], 4);

    // Circles have no sides.
    final circle = controller.page!.objects.values.firstWhere(
      (s) => s.type == ShapeType.circle,
    );
    controller.select([circle.id]);
    await tester.pumpAndSettle();
    expect(_button('Stroke per side'), findsNothing);
  });

  testWidgets('a list while typing', (tester) async {
    final controller = await _pumpDemo(tester);
    final title = controller.page!.objects.values.firstWhere(
      (s) => s.name == 'Title',
    );
    controller
      ..select([title.id])
      ..formatText('List', {'listStyleType': 'disc'});
    await tester.pumpAndSettle();
    expect(
      controller.page![title.id]!.text.paragraphs.every((p) => p.isListItem),
      isTrue,
    );
    controller.startTextEditing(title.id);
    await tester.pumpAndSettle();
    expect(find.byType(CanvasTextEditor), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  test('scrollbars have the right proportions', () {
    expect(ScrollThumb.of(20, 700, 800), isNull);
    // The content is twice as long and only sticks out on the right.
    final right = ScrollThumb.of(0, 1572, 800)!;
    expect(right.start, 26);
    expect(right.length, closeTo(393, 0.5));
    expect(right.factor, closeTo(2, 0.01));
    final left = ScrollThumb.of(-786, 786, 800)!;
    expect(left.start + left.length, closeTo(786, 0.01));
  });

  testWidgets('create a prototype, link on the canvas and play it', (
    tester,
  ) async {
    final controller = await _pumpDemo(tester);
    String idOf(String name) =>
        controller.page!.objects.values.firstWhere((s) => s.name == name).id;
    Shape board() => controller.page![idOf('Fills')]!;
    List<Interaction> links() => Interaction.of(board());
    await tester.tap(_caps('Prototype'));
    await tester.pumpAndSettle();
    expect(controller.prototype.isActive, isTrue);
    expect(_caps('Flow starts'), findsOneWidget);
    controller.select([board().id]);
    await tester.pumpAndSettle();

    // Drag the handle at the right edge onto another board.
    final origin = tester.getTopLeft(find.byType(EditorViewport));
    Offset at(Offset world) => origin + controller.camera.value.toScreen(world);
    final gesture = await tester.startGesture(
      at(board().selrect.centerRight),
      kind: PointerDeviceKind.mouse,
    );
    await gesture.moveTo(at(const Offset(100, 700)));
    await gesture.moveTo(at(const Offset(200, 720)));
    await gesture.up();
    await tester.pumpAndSettle();
    expect(links().single.destination, idOf('Text'));
    expect(controller.prototype.flows.single.board, board().id);

    // Switch to mouse enter in the sidebar.
    await tester.tap(_button('Interaction options'));
    await tester.pumpAndSettle();
    await tester.tap(
      find.byWidgetPredicate((w) => w is PpSelect && w.label == 'Animation'),
    );
    await tester.pumpAndSettle();
    await tester.tap(find.text('Slide'));
    await tester.pumpAndSettle();
    expect(links().single.animation!.type, 'slide');
    await tester.tap(find.text('Offset effect'));
    await tester.pumpAndSettle();
    expect(links().single.animation!.hasOffsetEffect, isTrue);

    await tester.tap(_button('View mode (G V)'));
    await tester.pumpAndSettle();
    expect(find.text('1 / 5'), findsOneWidget);
    expect(find.text('Flow-1'), findsOneWidget);
    await tester.tapAt(
      tester.getCenter(find.byType(PrototypeViewer)),
      kind: PointerDeviceKind.mouse,
    );
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 150));
    await tester.pumpAndSettle();
    expect(find.text('3 / 5'), findsOneWidget);
    await tester.sendKeyEvent(LogicalKeyboardKey.arrowLeft);
    await tester.pumpAndSettle();
    expect(find.text('2 / 5'), findsOneWidget);
    await tester.sendKeyEvent(LogicalKeyboardKey.escape);
    await tester.pumpAndSettle();
    expect(find.byType(PrototypeViewer), findsNothing);

    // The tag above the board plays it too.
    await tester.tapAt(
      at(board().selrect.topLeft) + const Offset(10, -40),
      kind: PointerDeviceKind.mouse,
    );
    await tester.pumpAndSettle();
    expect(find.byType(PrototypeViewer), findsOneWidget);
    await tester.tap(_button('Edit'));
    await tester.pumpAndSettle();

    await tester.tap(_button('Remove interaction'));
    await tester.tap(_button('Remove flow start'));
    await tester.pumpAndSettle();
    expect(links(), isEmpty);
    expect(controller.prototype.flows, isEmpty);
    await tester.tap(_caps('Design'));
    await tester.pumpAndSettle();
    expect(controller.prototype.isActive, isFalse);
  });

  testWidgets('viewer: boards, pages, inspect and full screen', (tester) async {
    var controller = await _pumpDemo(tester);
    String shown() => tester
        .widgetList<Text>(find.byType(Text))
        .map((text) => text.data ?? '')
        .firstWhere((text) => RegExp(r'^\d+ / \d+$').hasMatch(text));
    await tester.tap(_button('View mode (G V)'));
    await tester.pumpAndSettle();
    expect(shown(), '1 / 5');

    // Boards as pictures, a click opens one.
    await tester.tap(find.bySemanticsLabel(RegExp('^Show boards')));
    await tester.pumpAndSettle();
    expect(find.text('5 boards'), findsOneWidget);
    await tester.tap(find.bySemanticsLabel('Board “Strokes”'));
    await tester.pumpAndSettle();
    expect(shown(), '2 / 5');
    expect(find.byType(ViewerBoards), findsOneWidget);
    await tester.tap(_button('Expand'));
    await tester.pumpAndSettle();
    await tester.tap(find.bySemanticsLabel('Board “Text”'));
    await tester.pumpAndSettle();
    expect(shown(), '3 / 5');
    expect(find.byType(ViewerBoards), findsNothing);
    await tester.sendKeyEvent(LogicalKeyboardKey.space);
    await tester.pumpAndSettle();
    expect(shown(), '4 / 5');
    await tester.sendKeyEvent(LogicalKeyboardKey.arrowUp);
    await tester.sendKeyEvent(LogicalKeyboardKey.arrowUp);
    await tester.pumpAndSettle();
    expect(shown(), '2 / 5');

    // The viewer has a copy, the canvas keeps its page and selection.
    final editor = controller;
    controller = tester
        .widget<PrototypeViewer>(find.byType(PrototypeViewer))
        .controller;
    expect(identical(controller, editor), isFalse);

    // Inspect: the layers on the left, the values on the right, distances in
    // between.
    await tester.sendKeyEvent(LogicalKeyboardKey.keyG);
    await tester.sendKeyEvent(LogicalKeyboardKey.keyI);
    await tester.pumpAndSettle();
    expect(find.byType(ViewerLayers), findsOneWidget);
    expect(find.byType(InspectPanel), findsOneWidget);
    final board = controller.page!.objects.values.firstWhere(
      (shape) => shape.name == 'Strokes',
    );
    expect(controller.selection, {board.id});
    final layer = controller.page![board.children.last]!;
    await tester.tap(
      find.descendant(
        of: find.byType(ViewerLayers),
        matching: find.text(layer.name),
      ),
    );
    await tester.pumpAndSettle();
    expect(controller.selection, {layer.id});
    // A click on the board hits the same layer.
    controller.select([board.id]);
    await tester.pumpAndSettle();
    final marks = tester.widget<ViewerMarks>(find.byType(ViewerMarks));
    final origin = tester.getTopLeft(find.byType(ViewerMarks));
    final hit = inspectedAt(
      controller.page!,
      board,
      layer.bounds.center,
      zoom: 1,
    );
    await tester.tapAt(
      origin + marks.camera.value.toScreen(layer.bounds.center),
      kind: PointerDeviceKind.mouse,
    );
    await tester.pumpAndSettle();
    expect(controller.selection, {hit.id});
    expect(hit.id, isNot(board.id));

    // Shift selects everything in between, Ctrl+A all of it.
    final row = find.descendant(
      of: find.byType(ViewerLayers),
      matching: find.text(board.name),
    );
    await tester.sendKeyDownEvent(LogicalKeyboardKey.shiftLeft);
    await tester.tap(row);
    await tester.sendKeyUpEvent(LogicalKeyboardKey.shiftLeft);
    await tester.pumpAndSettle();
    expect(controller.selection, containsAll([board.id, hit.id]));
    await tester.sendKeyDownEvent(LogicalKeyboardKey.controlLeft);
    await tester.sendKeyEvent(LogicalKeyboardKey.keyA);
    await tester.sendKeyUpEvent(LogicalKeyboardKey.controlLeft);
    await tester.pumpAndSettle();
    expect(controller.selection, {
      for (final id in ViewerLayers.idsIn(controller.page!, board)) id,
    });

    // The menu for the zoom stays open while changing it.
    await tester.tap(find.bySemanticsLabel(RegExp(r'^Zoom\n')));
    await tester.pumpAndSettle();
    expect(find.text('100%'), findsNWidgets(2));
    await tester.tap(_button('Zoom in'));
    await tester.pumpAndSettle();
    expect(find.text('130%'), findsNWidgets(2));
    await tester.tap(_caps('Reset'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Fill - Scale to fill'));
    await tester.pumpAndSettle();
    expect(find.text('100%'), findsNothing);
    await tester.sendKeyEvent(LogicalKeyboardKey.keyF);
    await tester.pumpAndSettle();

    // Full screen: header and buttons disappear, Escape ends only that at
    // first.
    await tester.sendKeyEvent(LogicalKeyboardKey.keyG);
    await tester.sendKeyEvent(LogicalKeyboardKey.keyV);
    await tester.sendKeyDownEvent(LogicalKeyboardKey.shiftLeft);
    await tester.sendKeyEvent(LogicalKeyboardKey.keyF);
    await tester.sendKeyUpEvent(LogicalKeyboardKey.shiftLeft);
    await tester.pumpAndSettle();
    expect(find.text('2 / 5'), findsNothing);
    await tester.sendKeyEvent(LogicalKeyboardKey.escape);
    await tester.pumpAndSettle();
    expect(find.text('2 / 5'), findsOneWidget);

    // The other page, only here.
    await tester.tap(find.bySemanticsLabel(RegExp(r'^Page\n')));
    await tester.pumpAndSettle();
    await tester.tap(find.text(controller.document!.pages[1].name).last);
    await tester.pumpAndSettle();
    expect(shown(), '1 / 1');
    await tester.sendKeyEvent(LogicalKeyboardKey.escape);
    await tester.pumpAndSettle();
    expect(find.byType(PrototypeViewer), findsNothing);
    expect(find.byType(EditorViewport), findsOneWidget);
    expect(editor.pageIndex, 0);
    expect(editor.selection, isEmpty);
  });

  testWidgets('inspect: copy values and code, set up an export', (
    tester,
  ) async {
    String? copied;
    tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
      SystemChannels.platform,
      (call) async {
        if (call.method == 'Clipboard.setData') {
          copied = (call.arguments as Map)['text'] as String;
        }
        return null;
      },
    );
    addTearDown(
      () => tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
        SystemChannels.platform,
        null,
      ),
    );
    final controller = await _pumpDemo(tester);
    final board = controller.page!.objects.values.firstWhere(
      (s) => s.name == 'Fills',
    );
    await tester.tap(_caps('Inspect'));
    await tester.pumpAndSettle();
    expect(find.byType(InspectPanel), findsOneWidget);
    controller.select([board.id]);
    await tester.pumpAndSettle();
    // Nothing changes by hand in the meantime, a bar says so.
    expect(find.byType(ViewOnlyBar), findsOneWidget);
    expect(find.byType(ToolPalette), findsNothing);
    expect(find.text('View only'), findsOneWidget);
    await tester.sendKeyEvent(LogicalKeyboardKey.delete);
    await tester.sendKeyEvent(LogicalKeyboardKey.keyR);
    await tester.sendKeyEvent(LogicalKeyboardKey.arrowLeft);
    await tester.pumpAndSettle();
    expect(controller.isDirty, isFalse);
    expect(controller.tool, EditorTool.select);
    await tester.sendKeyDownEvent(LogicalKeyboardKey.controlLeft);
    await tester.sendKeyEvent(LogicalKeyboardKey.keyA);
    await tester.sendKeyUpEvent(LogicalKeyboardKey.controlLeft);
    await tester.pumpAndSettle();
    expect(controller.selection.length, greaterThan(1));
    controller.select([board.id]);
    await tester.pumpAndSettle();
    await tester.tap(find.text('640px'));
    expect(copied, 'width: 640px;');
    await tester.pumpAndSettle(const Duration(seconds: 1));

    await tester.tap(find.text('Styles'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Code'));
    await tester.pumpAndSettle();
    expect(find.byType(CodeView), findsNWidgets(2));
    await tester.tap(_button('Copy CSS'));
    expect(copied, contains('.fills-'));
    await tester.tap(_caps('SVG'));
    await tester.pumpAndSettle();
    await tester.tap(_button('Copy SVG'));
    expect(copied, startsWith('<svg '));
    // The image is in it completely, only its name is visible.
    expect(copied, contains('data:image/'));
    await tester.tap(_caps('Copy all code'));
    expect(copied, startsWith('<!DOCTYPE html>'));
    await tester.pumpAndSettle(const Duration(seconds: 1));

    // The setting is on the shape in the file.
    await tester.tap(_caps('Done'));
    await tester.pumpAndSettle();
    expect(find.byType(ToolPalette), findsOneWidget);
    expect(controller.isReadOnly, isFalse);
    await tester.scrollUntilVisible(
      _button('Add export'),
      200,
      scrollable: find
          .descendant(
            of: find.byType(DesignPanel),
            matching: find.byType(Scrollable),
          )
          .first,
    );
    await tester.tap(_button('Add export'));
    await tester.pumpAndSettle();
    expect(controller.page![board.id]!.json['exports'], [
      {'type': 'png', 'suffix': '', 'scale': 1},
    ]);
  });

  testWidgets('open, apply and hide the color palette', (tester) async {
    final controller = await _pumpDemo(tester);
    final shape = controller.page!.objects.values.firstWhere(
      (s) => s.name == 'Corner radii',
    );
    controller.select([shape.id]);
    await tester.pumpAndSettle();
    await tester.sendKeyDownEvent(LogicalKeyboardKey.altLeft);
    await tester.sendKeyEvent(LogicalKeyboardKey.keyP);
    await tester.sendKeyUpEvent(LogicalKeyboardKey.altLeft);
    await tester.pumpAndSettle();
    final swatch = find.descendant(
      of: find.byType(PaletteBar),
      matching: find.text('#7efff5'),
    );
    expect(swatch, findsOneWidget);
    await tester.tap(swatch);
    await tester.pumpAndSettle();
    expect(hexOf(controller.page![shape.id]!.fills.first.color!), '#7efff5');
    await tester.longPress(swatch);
    await tester.pumpAndSettle();
    expect(
      hexOf(controller.page![shape.id]!.strokes.first.source.color!),
      '#7efff5',
    );

    await tester.tap(_button('Typographies'));
    await tester.pumpAndSettle();
    expect(find.textContaining('no typographies'), findsOneWidget);
    await tester.tap(_button('Typographies'));
    await tester.pumpAndSettle();
    await tester.tap(find.bySemanticsLabel('Hide palettes'));
    await tester.pumpAndSettle();
    expect(_button('Color palette'), findsNothing);
    await tester.tap(find.bySemanticsLabel('Show palettes'));
    await tester.pumpAndSettle();
    expect(_button('Color palette'), findsOneWidget);
  });

  testWidgets('related tools fold out', (tester) async {
    final controller = await _pumpDemo(tester);
    final group = find.byType(ToolGroup).first;
    await tester.tap(group);
    await tester.pumpAndSettle();
    expect(controller.tool, EditorTool.rect);
    await tester.tap(group);
    await tester.pumpAndSettle();
    await tester.tap(
      find.byWidgetPredicate((w) => w is PpIconButton && w.icon == 'ellipse'),
    );
    await tester.pumpAndSettle();
    expect(controller.tool, EditorTool.ellipse);
  });

  testWidgets('copy, paste and group with the keyboard', (tester) async {
    // There is no clipboard in the test.
    Object? clipboard;
    final messenger = tester.binding.defaultBinaryMessenger;
    messenger.setMockMethodCallHandler(SystemChannels.platform, (call) async {
      if (call.method == 'Clipboard.setData') clipboard = call.arguments;
      return call.method == 'Clipboard.getData' ? clipboard : null;
    });
    messenger.setMockMethodCallHandler(
      ImageClipboard.channel,
      (call) async => null,
    );
    addTearDown(
      () => messenger
        ..setMockMethodCallHandler(SystemChannels.platform, null)
        ..setMockMethodCallHandler(ImageClipboard.channel, null),
    );
    final controller = await _pumpDemo(tester);
    final shape = controller.page!.objects.values.firstWhere(
      (s) => s.name == 'Corner radii',
    );
    controller.select([shape.id]);
    await tester.pumpAndSettle();

    Future<void> command(LogicalKeyboardKey key) async {
      await tester.sendKeyDownEvent(LogicalKeyboardKey.controlLeft);
      await tester.sendKeyEvent(key);
      await tester.sendKeyUpEvent(LogicalKeyboardKey.controlLeft);
      await tester.pumpAndSettle();
    }

    await command(LogicalKeyboardKey.keyC);
    await command(LogicalKeyboardKey.keyV);
    final copy = controller.selectedShapes.single;
    expect(copy.id, isNot(shape.id));
    controller.select([shape.id, copy.id]);
    await command(LogicalKeyboardKey.keyG);
    expect(controller.selectedShapes.single.children, hasLength(2));

    // SVG from another program becomes shapes, other text becomes text.
    clipboard = {
      'text':
          '<svg viewBox="0 0 9 9"><circle id="dot" cx="4" cy="4" r="4"/></svg>',
    };
    await command(LogicalKeyboardKey.keyV);
    final svg = controller.selectedShapes.single;
    expect(svg.type, ShapeType.group);
    expect(controller.page![svg.children.last]!.name, 'dot');
    clipboard = {'text': 'Hello'};
    await command(LogicalKeyboardKey.keyV);
    expect(controller.selectedShapes.single.type, ShapeType.text);

    // With Alt only the properties, without a new shape.
    Future<void> withAlt(LogicalKeyboardKey key) async {
      await tester.sendKeyDownEvent(LogicalKeyboardKey.altLeft);
      await command(key);
      await tester.sendKeyUpEvent(LogicalKeyboardKey.altLeft);
      await tester.pumpAndSettle();
    }

    final star = controller.page!.objects.values.firstWhere(
      (s) => s.name == 'Star',
    );
    controller.select([star.id]);
    await tester.pumpAndSettle();
    await withAlt(LogicalKeyboardKey.keyC);
    expect('$clipboard', contains('~:copied-props'));
    controller.select([shape.id]);
    await tester.pumpAndSettle();
    final count = controller.page!.objects.length;
    await withAlt(LogicalKeyboardKey.keyV);
    expect(controller.page!.objects, hasLength(count));
    expect(
      controller.selectedShapes.single.rawFills.single['fillColor'],
      star.rawFills.single['fillColor'],
    );
  }, variant: TargetPlatformVariant.only(TargetPlatform.windows));

  testWidgets('K scales with content and shows its own sidebar', (
    tester,
  ) async {
    final controller = await _pumpDemo(tester);
    final id = _idOf(controller, 'Corner radii');
    controller.select([id]);
    await tester.pumpAndSettle();
    final before = controller.page![id]!;
    await tester.sendKeyEvent(LogicalKeyboardKey.keyK);
    await tester.pumpAndSettle();
    expect(controller.scalesContent, isTrue);
    expect(find.byType(ScalePanel), findsOneWidget);
    expect(find.byType(DesignPanel), findsNothing);

    final field = find.descendant(
      of: _field('Scale'),
      matching: find.byType(EditableText),
    );
    await tester.tap(field);
    await tester.pump();
    await tester.enterText(field, '2');
    await tester.testTextInput.receiveAction(TextInputAction.done);
    await tester.pumpAndSettle();
    final after = controller.page![id]!;
    expect(after.selrect.width, closeTo(before.selrect.width * 2, 0.01));
    expect(after.selrect.center.dx, closeTo(before.selrect.center.dx, 0.01));
    expect(after.json['r1'], asDouble(before.json['r1'])! * 2);

    // After Enter the shortcuts work again, Escape only ends the mode.
    await tester.sendKeyEvent(LogicalKeyboardKey.keyK);
    await tester.pumpAndSettle();
    expect(controller.scalesContent, isFalse);
    await tester.sendKeyEvent(LogicalKeyboardKey.keyK);
    await tester.pumpAndSettle();
    await tester.tap(_button('Stop scaling'));
    await tester.pumpAndSettle();
    expect(find.byType(DesignPanel), findsOneWidget);
    await tester.sendKeyEvent(LogicalKeyboardKey.keyK);
    await tester.pumpAndSettle();
    expect(controller.scalesContent, isTrue);
    await tester.sendKeyEvent(LogicalKeyboardKey.escape);
    await tester.pumpAndSettle();
    expect(controller.scalesContent, isFalse);
    expect(controller.selection, {id});
  });

  testWidgets('color picker: color wheel, HSL and file library', (
    tester,
  ) async {
    final controller = await _pumpDemo(tester);
    final id = _idOf(controller, 'Corner radii');
    controller.select([id]);
    await tester.pumpAndSettle();
    HSVColor now() => HSVColor.fromColor(
      parseHexColor(controller.page![id]!.rawFills.first['fillColor'])!,
    );
    await tester.tap(find.bySemanticsLabel('Select color').first);
    await tester.pumpAndSettle();
    expect(find.byType(ColorRamp), findsOneWidget);

    await tester.tap(_button('Color wheel'));
    await tester.pumpAndSettle();
    final wheel = tester.getRect(find.bySemanticsLabel('Harmony'));
    // Red is on the right, counterclockwise it continues with yellow.
    await tester.tapAt(wheel.centerRight - const Offset(2, 0));
    await tester.pumpAndSettle();
    expect(now().hue % 360, closeTo(0, 2));
    await tester.tapAt(wheel.topCenter + const Offset(0, 2));
    await tester.pumpAndSettle();
    expect(now().hue, closeTo(90, 2));
    expect(now().saturation, closeTo(1, 0.05));
    // The point opposite is the complementary color.
    await tester.tapAt(wheel.bottomCenter - const Offset(3, 2));
    await tester.pumpAndSettle();
    expect(now().hue, closeTo(270, 2));

    await tester.tap(_button('HSBA'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('HSL'));
    await tester.pumpAndSettle();
    final field = find.descendant(
      of: _field('Brightness'),
      matching: find.byType(EditableText),
    );
    await tester.tap(field);
    await tester.pump();
    await tester.enterText(field, '100');
    await tester.testTextInput.receiveAction(TextInputAction.done);
    await tester.pumpAndSettle();
    expect(controller.page![id]!.rawFills.first['fillColor'], '#ffffff');
    // White has no hue, it is remembered anyway.
    await tester.tap(field);
    await tester.pump();
    await tester.enterText(field, '50');
    await tester.testTextInput.receiveAction(TextInputAction.done);
    await tester.pumpAndSettle();
    expect(now().hue, closeTo(270, 2));

    await tester.tap(
      find.byWidgetPredicate((w) => w is PpSelect && w.label == 'Color source'),
    );
    await tester.pumpAndSettle();
    await tester.tap(find.text('File library').last);
    await tester.pumpAndSettle();
    await tester.tap(_button('Add color to library'));
    await tester.pumpAndSettle();
    final added = controller.library.colors.last;
    expect(controller.page![id]!.rawFills.first['fillColorRefId'], added.id);
    await tester.tap(_button('List view'));
    await tester.pumpAndSettle();
    expect(
      find.descendant(
        of: find.byType(ColorSwatches),
        matching: find.text(added.name, findRichText: true),
      ),
      findsOneWidget,
    );
    await tester.tap(_button('Grid view'));
    await tester.tap(_button('RGBA'));
    await tester.pumpAndSettle();
  });

  testWidgets('color picker: apply and detach tokens', (tester) async {
    final controller = await _pumpDemo(tester);
    for (final (set, name, value) in const [
      ('base', 'color.accent', '#ff0080'),
      ('brand/light', 'color.ground', '{color.accent}'),
    ]) {
      controller.tokens.edit('set', (library) => library.withSet(set));
      controller.tokens.save(
        set,
        name: name,
        type: TokenType.color,
        value: value,
      );
    }
    final id = _idOf(controller, 'Corner radii');
    controller.select([id]);
    await tester.pumpAndSettle();
    await tester.tap(find.bySemanticsLabel('Select color').first);
    await tester.pumpAndSettle();
    await tester.tap(_button('Color tokens'));
    await tester.pumpAndSettle();
    expect(find.text('brand (light)'), findsOneWidget);
    await tester.tap(find.text('color.ground'));
    await tester.pumpAndSettle();
    expect(controller.page![id]!.rawFills.first['fillColor'], '#ff0080');
    expect(appliedTokens(controller.page![id]!)['fill'], 'color.ground');
    await tester.tapAt(const Offset(700, 1500));
    await tester.pumpAndSettle();
    expect(find.byType(ColorTokenList), findsNothing);

    // The token is in the sidebar now instead of the color.
    final row = find.byType(ColorTokenRow);
    expect(row, findsOneWidget);
    await tester.tap(
      find.descendant(of: row, matching: _button('Detach token')),
    );
    await tester.pumpAndSettle();
    expect(appliedTokens(controller.page![id]!)['fill'], isNull);
    expect(controller.page![id]!.rawFills.first['fillColor'], '#ff0080');
    expect(row, findsNothing);
  });

  testWidgets('Alt shows distances as long as the key is held', (tester) async {
    final controller = await _pumpDemo(tester);
    final target = controller.page![_idOf(controller, 'Strokes')]!;
    controller.select([_idOf(controller, 'Corner radii')]);
    await tester.pumpAndSettle();
    final origin = tester.getTopLeft(find.byType(EditorViewport));
    final mouse = await tester.createGesture(kind: PointerDeviceKind.mouse);
    await mouse.addPointer(location: Offset.zero);
    addTearDown(mouse.removePointer);
    await mouse.moveTo(
      origin + controller.camera.value.toScreen(target.bounds.center),
    );
    await tester.pump();
    MeasurePainter painter() => tester
        .widgetList<CustomPaint>(
          find.descendant(
            of: find.byType(EditorViewport),
            matching: find.byType(CustomPaint),
          ),
        )
        .expand((paint) => [paint.painter, paint.foregroundPainter])
        .whereType<MeasurePainter>()
        .single;
    expect(painter().state.measures, isFalse);
    await tester.sendKeyDownEvent(LogicalKeyboardKey.altLeft);
    await tester.pump();
    expect(painter().state.measures, isTrue);
    final measured = painter().state.measured!;
    expect([
      measured,
      for (final above in controller.page!.ancestorsOf(measured)) above.id,
    ], contains(target.id));
    await tester.sendKeyUpEvent(LogicalKeyboardKey.altLeft);
    await tester.pump();
    expect(painter().state.measures, isFalse);

    // Under “Inspect” they are always there.
    await tester.tap(_caps('Inspect'));
    await tester.pumpAndSettle();
    expect(painter().state.measures, isTrue);
  });

  testWidgets('shortcuts as in Penpot', (tester) async {
    final controller = await _pumpDemo(tester);
    final id = _idOf(controller, 'Corner radii');
    Shape shape() => controller.page![id]!;
    Future<void> press(
      LogicalKeyboardKey key, {
      List<LogicalKeyboardKey> held = const [],
    }) async {
      for (final modifier in held) {
        await tester.sendKeyDownEvent(modifier);
      }
      await tester.sendKeyEvent(key);
      for (final modifier in held.reversed) {
        await tester.sendKeyUpEvent(modifier);
      }
      await tester.pumpAndSettle();
    }

    const ctrl = LogicalKeyboardKey.controlLeft;
    const shift = LogicalKeyboardKey.shiftLeft;
    const alt = LogicalKeyboardKey.altLeft;
    controller.select([id]);
    await tester.pumpAndSettle();

    await press(LogicalKeyboardKey.keyH, held: [ctrl, shift]);
    expect(shape().hidden, isTrue);
    await press(LogicalKeyboardKey.keyH, held: [ctrl, shift]);
    expect(shape().hidden, isFalse);
    await press(LogicalKeyboardKey.keyL, held: [ctrl, shift]);
    expect(shape().blocked, isTrue);
    await press(LogicalKeyboardKey.keyL, held: [ctrl, shift]);
    expect(shape().blocked, isFalse);

    await press(LogicalKeyboardKey.keyI, held: [alt]);
    expect(find.byType(LibraryPanel), findsOneWidget);
    await press(LogicalKeyboardKey.keyL, held: [alt]);
    expect(find.byType(LibraryPanel), findsNothing);

    await press(LogicalKeyboardKey.keyN, held: [alt]);
    final name = find.descendant(
      of: find.byType(LayersList),
      matching: find.byType(EditableText),
    );
    expect(
      tester.widget<EditableText>(name.last).controller.text,
      'Corner radii',
    );
    await tester.enterText(name.last, 'Round corners');
    await tester.testTextInput.receiveAction(TextInputAction.done);
    await tester.pumpAndSettle();
    expect(shape().name, 'Round corners');
    expect(controller.renaming, isNull);

    await press(LogicalKeyboardKey.keyG);
    await press(LogicalKeyboardKey.keyI);
    expect(find.byType(PrototypeViewer), findsOneWidget);
    expect(find.byType(InspectPanel), findsOneWidget);
    await press(LogicalKeyboardKey.escape);
    expect(find.byType(PrototypeViewer), findsNothing);

    await press(LogicalKeyboardKey.keyQ, held: [alt]);
    expect(controller.canUndo, isFalse);

    await press(LogicalKeyboardKey.keyA);
    expect(controller.tool, EditorTool.board);
    await press(LogicalKeyboardKey.escape);

    // Distribute three layers evenly.
    String draw(Rect rect) {
      controller
        ..tool = EditorTool.rect
        ..beginDrawing(rect.topLeft)
        ..drawTo(rect.bottomRight)
        ..finishDrawing(dragged: true);
      return controller.selectedShapes.single.id;
    }

    final row = [
      for (final x in [-900.0, -860.0, -700.0])
        draw(Rect.fromLTWH(x, -900, 20, 20)),
    ];
    controller.select(row);
    await tester.pumpAndSettle();
    await press(LogicalKeyboardKey.keyH, held: [ctrl, alt, shift]);
    expect(controller.page![row[1]]!.selrect.left, -800);
  });

  testWidgets('assign an own shortcut', (tester) async {
    final controller = await _pumpDemo(tester);
    final id = _idOf(controller, 'Corner radii');
    controller.select([id]);
    await _choose(tester, 'Help & info', 'Keyboard shortcuts');
    // They are in the left sidebar, by groups.
    expect(find.byType(LayersTab), findsNothing);
    expect(find.text('Duplicate'), findsNothing);
    await tester.tap(_caps('Edit'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Duplicate'));
    await tester.pumpAndSettle();
    await tester.sendKeyEvent(LogicalKeyboardKey.keyR);
    await tester.pumpAndSettle();
    expect(
      find.textContaining('So far it triggers “Rectangle”'),
      findsOneWidget,
    );
    // The shortcut is only recorded, not carried out.
    expect(controller.tool, EditorTool.select);
    await tester.tap(_caps('Save'));
    await tester.pumpAndSettle();
    // The rectangle has lost its key.
    await tester.tap(_caps('Edit'));
    await tester.pumpAndSettle();
    await tester.tap(_caps('Tools'));
    await tester.pumpAndSettle();
    expect(find.text('off'), findsOneWidget);
    await tester.tap(_button('Close'));
    await tester.pumpAndSettle();
    expect(find.byType(LayersTab), findsOneWidget);

    final count = controller.page!.objects.length;
    await tester.sendKeyEvent(LogicalKeyboardKey.keyR);
    await tester.pumpAndSettle();
    expect(controller.tool, EditorTool.select);
    expect(controller.page!.objects, hasLength(count + 1));
    await tester.sendKeyDownEvent(LogicalKeyboardKey.controlLeft);
    await tester.sendKeyEvent(LogicalKeyboardKey.keyD);
    await tester.sendKeyUpEvent(LogicalKeyboardKey.controlLeft);
    await tester.pumpAndSettle();
    expect(controller.page!.objects, hasLength(count + 1));

    await tester.sendKeyEvent(LogicalKeyboardKey.slash, character: '?');
    await tester.pumpAndSettle();
    await tester.tap(_caps('Restore all'));
    await tester.pumpAndSettle();
    await tester.tap(_button('Close'));
    await tester.pumpAndSettle();
    await tester.sendKeyEvent(LogicalKeyboardKey.keyR);
    expect(controller.tool, EditorTool.rect);
  });

  testWidgets('export dialog with everything that has an export set up', (
    tester,
  ) async {
    final controller = await _pumpDemo(tester);
    for (final (name, exports) in const [
      (
        'Strokes',
        [
          {'type': 'png', 'suffix': '@2x', 'scale': 2},
          {'type': 'svg', 'suffix': '', 'scale': 1},
        ],
      ),
      (
        'Corner radii',
        [
          {'type': 'webp', 'suffix': '', 'scale': 1},
        ],
      ),
    ]) {
      controller
        ..select([_idOf(controller, name)])
        ..updateSelected('Export', (s) => s.patched({'exports': exports}));
    }
    controller.select(const []);
    await tester.pumpAndSettle();
    await tester.sendKeyDownEvent(LogicalKeyboardKey.controlLeft);
    await tester.sendKeyDownEvent(LogicalKeyboardKey.shiftLeft);
    await tester.sendKeyEvent(LogicalKeyboardKey.keyE);
    await tester.sendKeyUpEvent(LogicalKeyboardKey.shiftLeft);
    await tester.sendKeyUpEvent(LogicalKeyboardKey.controlLeft);
    await tester.pumpAndSettle();
    final dialog = find.byType(ExportDialog);
    expect(find.text('3 of 3 elements selected'), findsOneWidget);
    expect(find.text('Strokes@2x'), findsOneWidget);
    await tester.tap(find.text('Strokes@2x'));
    await tester.pumpAndSettle();
    expect(find.text('2 of 3 elements selected'), findsOneWidget);
    // At the top first all, then none.
    await tester.tap(find.text('2 of 3 elements selected'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('3 of 3 elements selected'));
    await tester.pumpAndSettle();
    expect(find.text('0 of 3 elements selected'), findsOneWidget);
    await tester.tap(find.descendant(of: dialog, matching: _caps('Export')));
    await tester.pumpAndSettle();
    expect(dialog, findsOneWidget);
    await tester.tap(_caps('Cancel'));
    await tester.pumpAndSettle();
    expect(dialog, findsNothing);
  });

  testWidgets('change and remove imported SVG attributes', (tester) async {
    final controller = await _pumpDemo(tester);
    final id = _idOf(controller, 'Corner radii');
    controller
      ..select([id])
      ..updateSelected(
        'SVG',
        (s) => s.patched({
          'svgAttrs': {
            'fillRule': 'evenodd',
            'style': {'mixBlendMode': 'multiply'},
          },
        }),
      );
    await tester.pumpAndSettle();
    Object? attrs() => controller.page![id]!.json['svgAttrs'];
    final section = find.byType(SvgAttrsSection);
    expect(section, findsOneWidget);
    expect(find.text('fill-rule'), findsOneWidget);
    expect(find.text('mix-blend-mode'), findsOneWidget);
    final field = find.descendant(
      of: section,
      matching: find.byType(EditableText),
    );
    await tester.enterText(field.first, 'nonzero');
    await tester.testTextInput.receiveAction(TextInputAction.done);
    await tester.pumpAndSettle();
    expect(attrs(), {
      'fillRule': 'nonzero',
      'style': {'mixBlendMode': 'multiply'},
    });
    await tester.tap(_button('Remove attribute mix-blend-mode'));
    await tester.pumpAndSettle();
    expect(attrs(), {'fillRule': 'nonzero'});
    await tester.tap(_button('Remove attribute fill-rule'));
    await tester.pumpAndSettle();
    expect(attrs(), isNull);
    expect(section, findsNothing);
  });

  testWidgets('settings apply to arrow keys, theme and sidebars', (
    tester,
  ) async {
    tester.view
      ..physicalSize = const Size(1600, 1000)
      ..devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    final controller = EditorController();
    addTearDown(controller.dispose);
    controller.open(
      PenpotPackage.decode(File('assets/demo.penpot').readAsBytesSync()),
    );
    final settings = AppSettings()
      ..rulers = false
      ..boardNames = false
      ..palette = 'colors'
      ..nudgeBig = 8;
    await tester.pumpWidget(
      EditorApp(controller: controller, settings: settings),
    );
    await tester.pumpAndSettle();
    expect(controller.shows(ViewFlag.rulers), isFalse);
    expect(controller.shows(ViewFlag.boardNames), isFalse);
    expect(tester.widget<PaletteBar>(find.byType(PaletteBar)).kind, isNotNull);

    final id = _idOf(controller, 'Corner radii');
    controller.select([id]);
    await tester.pumpAndSettle();
    final left = controller.page![id]!.selrect.left;
    await tester.sendKeyDownEvent(LogicalKeyboardKey.shiftLeft);
    await tester.sendKeyEvent(LogicalKeyboardKey.arrowRight);
    await tester.sendKeyUpEvent(LogicalKeyboardKey.shiftLeft);
    await tester.pumpAndSettle();
    expect(controller.page![id]!.selrect.left, left + 8);

    await _choose(tester, 'View', 'Show board names');
    expect(settings.boardNames, isTrue);
    await _choose(tester, 'Preferences', 'Switch to light theme');
    expect(settings.theme, ThemeChoice.light);
    PpColors colors() =>
        PpTheme.of(tester.element(find.byType(EditorViewport))).colors;
    expect(colors(), same(PpColors.light));

    await _choose(tester, 'Preferences', 'Nudge amount');
    final field = find.descendant(
      of: _field('Small nudge'),
      matching: find.byType(EditableText),
    );
    await tester.tap(field);
    await tester.pump();
    await tester.enterText(field, '0,5');
    await tester.testTextInput.receiveAction(TextInputAction.done);
    await tester.pumpAndSettle();
    expect(settings.nudgeSmall, 0.5);
  });
}

/// Headings, tabs and buttons are in capital letters.
Finder _caps(String text) => find.text(text.toUpperCase());

String _idOf(EditorController controller, String name) =>
    controller.page!.objects.values.firstWhere((s) => s.name == name).id;

Finder _field(String label) =>
    find.byWidgetPredicate((w) => w is PpNumberField && w.label == label);

/// Reorderable list in the design tab, on the left there is that of the pages.
final Finder _sortable = find.descendant(
  of: find.byType(DesignPanel),
  matching: find.byType(ReorderableList),
);

/// Turns on and off without a network.
class _FakeServer extends ChangeNotifier implements McpServer {
  @override
  bool isRunning = false;
  @override
  bool isInUse = false;

  @override
  Future<void> start() async {
    isRunning = isInUse = true;
    notifyListeners();
  }

  @override
  Future<void> stop() async {
    isRunning = false;
    notifyListeners();
  }

  @override
  Object? noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

Finder _button(String label) =>
    find.byWidgetPredicate((w) => w is PpIconButton && w.label == label);

/// Chooses [entry] from the submenu [group] of the main menu.
Future<void> _choose(WidgetTester tester, String group, String entry) async {
  await tester.tap(_button('Main menu'));
  await tester.pumpAndSettle();
  await tester.tap(find.text(group));
  await tester.pumpAndSettle();
  await tester.tap(find.text(entry));
  await tester.pumpAndSettle();
}

/// Row of the layer list. Board titles on the canvas are no widgets.
Finder _layer(String name) => find
    .ancestor(of: find.text(name), matching: find.byType(GestureDetector))
    .first;

class _NoStore implements LoginStore {
  @override
  Future<List<ServerLogin>> read() async => const [];

  @override
  Future<void> write(List<ServerLogin> logins) async {}
}

Future<EditorController> _pumpDemo(WidgetTester tester) async {
  tester.view
    // High enough for the whole design tab to be visible.
    ..physicalSize = const Size(1600, 1800)
    ..devicePixelRatio = 1;
  addTearDown(tester.view.reset);
  final controller = EditorController();
  addTearDown(controller.dispose);
  controller.open(
    PenpotPackage.decode(File('assets/demo.penpot').readAsBytesSync()),
  );
  await tester.pumpWidget(EditorApp(controller: controller));
  await tester.pumpAndSettle();
  return controller;
}
