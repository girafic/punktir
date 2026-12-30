import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math' as math;
import 'dart:ui' as ui;

import 'package:flutter/gestures.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:punktir/editor/editor_controller.dart';
import 'package:punktir/editor/fonts.dart';
import 'package:punktir/editor/grid_cells.dart';
import 'package:punktir/editor/layout_edit.dart';
import 'package:punktir/editor/resize.dart';
import 'package:punktir/editor/shape_factory.dart';
import 'package:punktir/editor/svg_import.dart';
import 'package:punktir/format/document_edit.dart';
import 'package:punktir/format/font_file.dart';
import 'package:punktir/format/json_utils.dart';
import 'package:punktir/format/penpot_package.dart';
import 'package:punktir/main.dart';
import 'package:punktir/mcp/editor_tools.dart';
import 'package:punktir/render/camera.dart';
import 'package:punktir/render/dart_ui_renderer.dart';
import 'package:punktir/render/image_store.dart';
import 'package:punktir/render/png_export.dart';
import 'package:punktir/render/shape_painter.dart';
import 'package:punktir/spec/export_files.dart';
import 'package:punktir/spec/html.dart';
import 'package:punktir/spec/svg_export.dart';
import 'package:punktir/model/document.dart';
import 'package:punktir/model/guide.dart';
import 'package:punktir/model/paint_source.dart';
import 'package:punktir/model/shape.dart';
import 'package:punktir/model/svg_path.dart';
import 'package:punktir/model/tokens.dart';
import 'package:punktir/online/remote_file.dart';
import 'package:punktir/platform/font_store.dart';
import 'package:punktir/platform/settings.dart';
import 'package:punktir/platform/update_check.dart';
import 'package:punktir/ui/controls.dart';
import 'package:punktir/ui/dialogs.dart';
import 'package:punktir/ui/news.dart';
import 'package:punktir/ui/prototype_viewer.dart';
import 'package:punktir/ui/theme.dart';
import 'package:punktir/ui/token_dialog.dart';
import 'package:punktir/ui/design_panel.dart';
import 'package:punktir/ui/inspect_panel.dart';
import 'package:punktir/ui/viewport.dart';

import 'fonts.dart';

/// Stores pictures of the interface under `build/shots/`. No comparison, only
/// for looking at, for example in the result of GitHub Actions.
void main() {
  const frame = Key('Image');

  Future<EditorController> start(
    WidgetTester tester,
    Size size, {
    bool demo = true,
    FontStore? fonts,
    AppSettings? settings,
    UpdateCheck? updates,
    bool showsNews = false,
  }) async {
    tester.view
      ..physicalSize = size
      ..devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    final controller = EditorController();
    addTearDown(controller.dispose);
    if (demo) {
      controller.open(
        PenpotPackage.decode(File('assets/demo.penpot').readAsBytesSync()),
      );
    }
    await tester.runAsync(loadFonts);
    await tester.pumpWidget(
      RepaintBoundary(
        key: frame,
        child: EditorApp(
          controller: controller,
          fonts: fonts,
          settings: settings,
          updates: updates,
          showsNews: showsNews,
        ),
      ),
    );
    return controller;
  }

  /// Small landscape as PNG, so that something can be recognized when cropping.
  Future<Uint8List> landscape(int width, int height) async {
    final size = Size(width.toDouble(), height.toDouble());
    final recorder = ui.PictureRecorder();
    final canvas = ui.Canvas(recorder)
      ..drawRect(
        Offset.zero & size,
        Paint()
          ..shader = ui.Gradient.linear(
            Offset.zero,
            Offset(0, size.height),
            const [Color(0xFF2B1F66), Color(0xFFE5638B), Color(0xFFFFC56B)],
            const [0, 0.55, 0.8],
          ),
      )
      ..drawCircle(
        Offset(size.width * 0.68, size.height * 0.5),
        size.height * 0.13,
        Paint()..color = const Color(0xFFFFF1C4),
      );
    for (final (color, base, wave) in const [
      (Color(0xFF7A3B78), 0.62, 0.09),
      (Color(0xFF4A2A66), 0.74, 0.07),
      (Color(0xFF241A47), 0.87, 0.05),
    ]) {
      final hills = Path()..moveTo(0, size.height);
      for (var x = 0.0; x <= size.width; x += 4) {
        final t = x / size.width * 6.283 * (3 - base * 2);
        hills.lineTo(
          x,
          size.height * (base + wave * math.sin(t + base * 20) * math.cos(t)),
        );
      }
      canvas.drawPath(
        hills..lineTo(size.width, size.height),
        Paint()..color = color,
      );
    }
    final image = await recorder.endRecording().toImage(width, height);
    final data = await image.toByteData(format: ui.ImageByteFormat.png);
    return data!.buffer.asUint8List();
  }

  Future<void> shoot(WidgetTester tester, String name) async {
    // Icons and images load in real time.
    for (var i = 0; i < 4; i++) {
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 150)),
      );
      await tester.pump(const Duration(milliseconds: 200));
    }
    final boundary = tester.renderObject<RenderRepaintBoundary>(
      find.byKey(frame),
    );
    await tester.runAsync(() async {
      final image = await boundary.toImage();
      final data = await image.toByteData(format: ui.ImageByteFormat.png);
      File('build/shots/$name.png')
        ..createSync(recursive: true)
        ..writeAsBytesSync(data!.buffer.asUint8List());
      image.dispose();
    });
  }

  String idOf(EditorController controller, String name) =>
      controller.page!.objects.values.firstWhere((s) => s.name == name).id;

  testWidgets('Start', (tester) async {
    await start(tester, const Size(1280, 800), demo: false);
    await shoot(tester, '1-start');
  });

  testWidgets('Updates', (tester) async {
    final settings = AppSettings()..latestVersion = '99.1.0';
    final updates = UpdateCheck(settings, current: kAppVersion);
    addTearDown(updates.dispose);
    await start(
      tester,
      const Size(1280, 960),
      demo: false,
      settings: settings,
      updates: updates,
    );
    await shoot(tester, '1-updates');
    await tester.tap(find.text('Settings'));
    await tester.pumpAndSettle();
    await shoot(tester, '1-settings');
  });

  testWidgets('News', (tester) async {
    await start(
      tester,
      const Size(1280, 800),
      settings: AppSettings()..seenVersion = '0.1.0',
      showsNews: true,
    );
    await tester.pumpAndSettle();
    await shoot(tester, '1-news-start');
    final pages = allNews.expand((news) => news.pages);
    for (final (index, page) in pages.indexed) {
      await tester.tap(find.text('CONTINUE'));
      await tester.pump();
      await shoot(tester, '1-news-${page.picture}');
      if (index > 1) continue;
      tester.view.physicalSize = index == 0
          ? const Size(500, 800)
          : const Size(860, 520);
      await tester.pump();
      await shoot(tester, '1-news-${page.picture}-narrow');
      tester.view.physicalSize = const Size(1280, 800);
      await tester.pump();
    }
  });

  testWidgets('guides and snapping', (tester) async {
    final controller = await start(tester, const Size(1440, 1000));
    final board = idOf(controller, 'Strokes');
    controller
      ..select([board])
      ..updateSelected(
        'Guides',
        (shape) => shape.patched({
          'grids': [
            for (final type in BoardGridType.values.take(2))
              {
                'type': type.name,
                'display': true,
                'params': {
                  ...BoardGrid.defaultsFor(controller.page!, type),
                  if (type == BoardGridType.column) 'size': 6,
                },
              },
          ],
        }),
      );
    controller.guides
      ..create(const Offset(900, 100), vertical: true)
      ..drop(keep: true)
      ..create(const Offset(900, 240), vertical: false)
      ..drop(keep: true)
      ..create(const Offset(660, 460), vertical: true)
      ..drop(keep: true);
    await tester.pumpAndSettle();
    controller.guides.hovered.value = controller.guides.visible.first.id;
    await tester.ensureVisible(find.bySemanticsLabel('Add guide'));
    await tester.pump();
    await tester.tap(find.bySemanticsLabel('More settings').last);
    await shoot(tester, '27-guides');
  });

  testWidgets('Snapping', (tester) async {
    final controller = await start(tester, const Size(1440, 1000), demo: false);
    controller.open(blankDocument('Snapping', newId));
    for (final (left, top, width, height) in [
      (0.0, 0.0, 160.0, 120.0),
      (200.0, 10.0, 160.0, 140.0),
      (600.0, 300.0, 160.0, 120.0),
    ]) {
      final rect = Rect.fromLTWH(left, top, width, height);
      controller
        ..tool = EditorTool.rect
        ..beginDrawing(rect.topLeft)
        ..drawTo(rect.bottomRight)
        ..finishDrawing(dragged: true);
    }
    await tester.pumpAndSettle();
    controller.camera.value = const Camera(pan: Offset(120, 160));
    final origin = tester.getTopLeft(find.byType(EditorViewport));
    Offset at(Offset world) => origin + controller.camera.value.toScreen(world);
    final gesture = await tester.startGesture(
      at(const Offset(680, 360)),
      kind: PointerDeviceKind.mouse,
    );
    await gesture.moveTo(at(const Offset(600, 200)));
    await gesture.moveTo(at(const Offset(477, 57)));
    await shoot(tester, '28-snapping');
    await gesture.up();
  });

  testWidgets('Library', (tester) async {
    final controller = await start(tester, const Size(1440, 1000));
    final assets = controller.assets;
    for (final (name, hex) in const [
      ('Brand / Blue', '#1345aa'),
      ('Brand / Violet', '#6911d4'),
      ('Brand / Dark / Night', '#18181a'),
      ('Warning', '#ff6432'),
    ]) {
      assets.addColor({'color': hex}, name: name);
    }
    assets
      ..addColor({
        'gradient': {
          'type': 'linear',
          'startX': 0,
          'startY': 0.5,
          'endX': 1,
          'endY': 0.5,
          'width': 1,
          'stops': [
            {'color': '#6911d4', 'opacity': 1, 'offset': 0},
            {'color': '#7efff5', 'opacity': 1, 'offset': 1},
          ],
        },
      }, name: 'Sunset')
      ..addColor({'color': '#00d1b8', 'opacity': 0.5})
      ..addTypography(
        name: 'Web / Title',
        attrs: const {
          'fontId': 'gfont-work-sans',
          'fontFamily': 'Work Sans',
          'fontVariantId': '700',
          'fontWeight': '700',
          'fontSize': '32',
        },
      )
      ..addTypography(name: 'Web / Text');
    for (final name in ['Strokes', 'Text']) {
      controller
        ..select([idOf(controller, name)])
        ..createComponentFromSelection();
    }
    await tester.pumpAndSettle();
    await tester.tap(find.text('ASSETS'));
    await tester.pumpAndSettle();
    await shoot(tester, '29-library-closed');
    for (final section in [
      'TYPOGRAPHIES (2)',
      'COLORS (6)',
      'COMPONENTS (2)',
    ]) {
      await tester.tap(find.text(section));
      await tester.pumpAndSettle();
    }
    await shoot(tester, '29-library');
    await tester.tap(find.bySemanticsLabel('List view'));
    await tester.pumpAndSettle();
    await tester.tap(
      find.textContaining('Title').last,
      buttons: kSecondaryButton,
    );
    await tester.pumpAndSettle();
    await tester.tap(find.text('Edit'));
    await shoot(tester, '30-typography');
  });

  testWidgets('crop an image, and fills of a text selection', (tester) async {
    final controller = await start(tester, const Size(1440, 900), demo: false);
    controller.open(blankDocument('Cropping', newId));
    await tester.pumpAndSettle();
    final bytes = (await tester.runAsync(() => landscape(960, 640)))!;
    controller.insertImages([
      ImageAsset(
        name: 'Evening',
        bytes: bytes,
        mimeType: 'image/png',
        width: 960,
        height: 640,
      ),
    ], Offset.zero);
    controller
      ..rotateEach(-6)
      ..enterSelection();
    for (final (handle, by) in [
      (ResizeHandle.topLeft, const Offset(180, 90)),
      (ResizeHandle.bottomRight, const Offset(-110, -120)),
    ]) {
      controller.crop
        ..begin()
        ..dragFrame(handle, by)
        ..commit();
    }
    controller.camera.value = Camera.fit(
      const Rect.fromLTWH(-540, -400, 1080, 800),
      tester.getSize(find.byType(EditorViewport)),
    );
    await shoot(tester, '31-crop');

    controller
      ..open(PenpotPackage.decode(File('assets/demo.penpot').readAsBytesSync()))
      ..select([idOf(controller, 'Title')]);
    final id = controller.selection.single;
    controller
      ..startTextEditing(id)
      ..selectText(0, 6)
      ..formatText('Fill', {
        'fills': [
          {
            'fillOpacity': 0.7,
            'fillColorGradient': {
              'type': 'linear',
              'startX': 0.5,
              'startY': 0,
              'endX': 0.5,
              'endY': 1,
              'width': 1,
              'stops': [
                {'color': '#7efff5', 'opacity': 1, 'offset': 0},
                {'color': '#7efff5', 'opacity': 0, 'offset': 1},
              ],
            },
          },
          {'fillColor': '#6911d4', 'fillOpacity': 1},
        ],
      });
    await shoot(tester, '32-text-fills');

    controller
      ..stopTextEditing()
      ..select([idOf(controller, 'Gradient')])
      ..formatText('Color', {
        'fontSize': '76',
        'fills': [
          {'fillColor': '#c9a7ff', 'fillOpacity': 1},
        ],
      })
      ..updateSelected(
        'Shadow',
        (shape) => shape.patched({
          'shadow': [
            {
              'id': newId(),
              'style': 'inner-shadow',
              'offsetX': 2,
              'offsetY': 5,
              'blur': 6,
              'spread': 0,
              'hidden': false,
              'color': {'color': '#2b0a57', 'opacity': 0.9},
            },
          ],
        }),
      );
    controller.camera.value = Camera.fit(
      controller.page![idOf(controller, 'Text')]!.selrect.inflate(20),
      tester.getSize(find.byType(EditorViewport)),
    );
    await shoot(tester, '34-text-inner-shadow');

    final pane =
        createShape(
          id: newId(),
          tool: EditorTool.rect,
          rect: const Rect.fromLTWH(80, 110, 480, 220),
          parent: controller.page!.root,
        ).patched({
          'name': 'Frosted glass',
          for (final corner in ['r1', 'r2', 'r3', 'r4']) corner: 20,
          'fills': [
            {'fillColor': '#ffffff', 'fillOpacity': 0.25},
          ],
          'backgroundBlur': {
            'id': newId(),
            'type': 'background-blur',
            'value': 16,
            'hidden': false,
          },
        });
    controller
      ..insert('Frosted glass', pane, controller.page!.root.id)
      ..select([pane.id]);
    controller.camera.value = Camera.fit(
      controller.page![idOf(controller, 'Fills')]!.selrect.inflate(20),
      tester.getSize(find.byType(EditorViewport)),
    );
    await tester.pumpAndSettle();
    await tester.drag(find.byType(DesignPanel), const Offset(0, -500));
    await tester.pumpAndSettle();
    await shoot(tester, '35-frosted-glass');
  });

  testWidgets('document and design tab', (tester) async {
    final controller = await start(tester, const Size(1440, 1000));
    controller.select([idOf(controller, 'Strokes')]);
    await shoot(tester, '2-board');
  });

  testWidgets('menu, text, layout and constraints', (tester) async {
    final controller = await start(tester, const Size(1440, 1000));
    await shoot(tester, '12-no-selection');
    await tester.tap(find.bySemanticsLabel('Main menu'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('File'));
    await shoot(tester, '13-main-menu');
    await tester.tapAt(const Offset(800, 900));
    await tester.pumpAndSettle();
    await tester.sendKeyEvent(LogicalKeyboardKey.slash, character: '?');
    await shoot(tester, '48-shortcuts');
    await tester.tap(find.bySemanticsLabel('Close'));
    await tester.pumpAndSettle();
    await tester.sendKeyDownEvent(LogicalKeyboardKey.control);
    await tester.sendKeyEvent(LogicalKeyboardKey.keyH);
    await tester.sendKeyUpEvent(LogicalKeyboardKey.control);
    await tester.pumpAndSettle();
    await tester.enterText(find.byType(EditableText).first, 'text');
    await tester.enterText(find.byType(EditableText).at(1), 'Word');
    await tester.tap(find.bySemanticsLabel('Next match'));
    await shoot(tester, '50-replace');
    await tester.tap(find.bySemanticsLabel('Close search'));
    await tester.pumpAndSettle();
    controller.select([idOf(controller, 'Title')]);
    await shoot(tester, '14-text');
    await tester.tap(find.bySemanticsLabel('Select color').first);
    await tester.pumpAndSettle();
    await tester.tap(find.bySemanticsLabel('Pick a color from the canvas'));
    await tester.pump();
    await shoot(tester, '51-pipette');
    final mouse = await tester.createGesture(kind: ui.PointerDeviceKind.mouse);
    await mouse.addPointer(location: Offset.zero);
    await mouse.moveTo(const Offset(540, 408));
    await shoot(tester, '51-pipette');
    await mouse.removePointer();
    await tester.sendKeyEvent(LogicalKeyboardKey.escape);
    await tester.pumpAndSettle();
    await tester.sendKeyEvent(LogicalKeyboardKey.escape);
    await tester.pumpAndSettle();
    controller
      ..select([idOf(controller, 'Strokes')])
      ..toggleLayout();
    await shoot(tester, '15-layout');
    controller.select([
      controller.page![idOf(controller, 'Strokes')]!.children.first,
    ]);
    await shoot(tester, '16-flex-element');
  });

  testWidgets('stroke width per side and lists', (tester) async {
    final controller = await start(tester, const Size(1440, 1000));
    Map<String, dynamic> stroke(
      List<num> sides, {
      String align = 'inner',
      String style = 'solid',
      String color = '#1345aa',
    }) => {
      'strokeColor': color,
      'strokeOpacity': 1,
      'strokeAlignment': align,
      'strokeStyle': style,
      'strokeWidth': sides.first,
      for (final (i, side) in sides.indexed) StrokeSpec.sideKeys[i]: side,
    };
    void give(String name, List<Map<String, dynamic>> strokes) => controller
      ..select([idOf(controller, name)])
      ..updateSelected(
        'Strokes',
        (s) => s.patched({
          'strokes': strokes,
          'r1': 24,
          'r2': 24,
          'r3': 0,
          'r4': 0,
        }),
      );
    give('Stroke inner', [
      stroke([2, 10, 18, 6]),
    ]);
    give('Stroke center', [
      stroke([4, 12, 4, 12], align: 'center', style: 'dashed'),
    ]);
    give('Stroke outer', [
      stroke([8, 4, 8, 0], align: 'outer', style: 'dotted'),
    ]);
    give('Corner radii', [
      stroke([12, 0, 12, 0], color: '#ff6fe0'),
      stroke([0, 12, 0, 12], color: '#0e5f06'),
    ]);
    controller.select([idOf(controller, 'Stroke center')]);
    await shoot(tester, '17-strokes');

    final title = idOf(controller, 'Title');
    controller
      ..select([title])
      ..setText(title, 'One\nTwo\nThree')
      ..formatText('List', {'listStyleType': 'disc'});
    await tester.pumpAndSettle();
    await shoot(tester, '18-list');
    controller.startTextEditing(title);
    await shoot(tester, '19-list-typing');
  });

  testWidgets('SVG as shapes', (tester) async {
    final controller = await start(tester, const Size(1440, 1000), demo: false);
    controller.open(blankDocument('SVG', newId));
    const names = [
      'mask-light', 'arrows', 'gradient-figma', 'rules', 'stroke-gradient', //
      'clip', 'gradient-rotated', 'paths',
    ];
    await tester.runAsync(() async {
      for (final (i, name) in names.indexed) {
        controller.insertSvg(
          await SvgFile.read(
            File('test/svg/$name.svg').readAsStringSync(),
            name: name,
            decode: readImage,
          ),
          Offset(50 + i % 4 * 130, 50 + i ~/ 4 * 130),
        );
      }
    });
    await tester.pumpAndSettle();
    await shoot(tester, '20-svg');
  });

  testWidgets('Components', (tester) async {
    final controller = await start(tester, const Size(1440, 1000));
    for (final name in ['Strokes', 'Star']) {
      controller
        ..select([idOf(controller, name)])
        ..createComponentFromSelection();
    }
    await tester.pumpAndSettle();
    await tester.tap(find.text('ASSETS'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('COMPONENTS (2)'));
    await shoot(tester, '3-components');

    final board = controller.page![idOf(controller, 'Strokes')]!;
    controller
      ..select([board.id])
      ..annotations.create();
    await tester.pumpAndSettle();
    const note =
        'Shows every kind of stroke once. Only for reference, please do not '
        'use it in designs.';
    await tester.enterText(
      find.descendant(
        of: find.byType(PpTextArea),
        matching: find.byType(EditableText),
      ),
      note,
    );
    await shoot(tester, '52-annotation-editing');
    await tester.tap(find.bySemanticsLabel('Save annotation'));
    await tester.pumpAndSettle();
    await shoot(tester, '53-annotation');
    await tester.tap(find.text('INSPECT'));
    await tester.pumpAndSettle();
    await tester.scrollUntilVisible(
      find.text(note),
      200,
      scrollable: find
          .descendant(
            of: find.byType(InspectPanel),
            matching: find.byType(Scrollable),
          )
          .first,
    );
    await shoot(tester, '54-annotation-inspect');
  });

  testWidgets('Tokens', (tester) async {
    final controller = await start(tester, const Size(1440, 1000));
    final tokens = controller.tokens;
    void add(String set, String name, TokenType type, Object value) =>
        expect(tokens.save(set, name: name, type: type, value: value), isNull);
    add('Base', 'blue', TokenType.color, '#3355ff');
    add('Base', 'gap.small', TokenType.spacing, '8');
    add('Base', 'gap.medium', TokenType.spacing, '{gap.small} * 2');
    add('Base', 'corner', TokenType.borderRadius, '12');
    add('Base', 'wide', TokenType.sizing, '{nosuchtoken}');
    add('Light', 'accent', TokenType.color, '{blue}');
    add('Light', 'ground', TokenType.color, 'rgba(255, 200, 0, 0.5)');
    for (final (name, sets) in [
      ('Light', {'Base', 'Light'}),
      ('Only base', {'Base'}),
    ]) {
      tokens.edit(
        'Theme',
        (l) => l.withTheme(id: name, group: 'Mode', name: name, sets: sets),
      );
    }
    tokens.edit(
      'Theme',
      (l) => l.withThemeActive(l.themes.first, active: true),
    );
    controller.select([idOf(controller, 'Corner radii')]);
    for (final name in ['accent', 'corner']) {
      tokens.apply(tokens.library.active[name]!);
    }
    await tester.pumpAndSettle();
    await tester.tap(find.text('TOKENS').first);
    await tester.pumpAndSettle();
    await shoot(tester, '8-tokens-closed');
    for (final kind in ['Color', 'Border Radius', 'Spacing', 'Sizing']) {
      await tester.tap(find.text(kind).first);
      await tester.pumpAndSettle();
    }
    await shoot(tester, '8-tokens');
    await tester.tap(find.text('corner'), buttons: kSecondaryButton);
    await shoot(tester, '8-token-menu');
    await tester.tapAt(const Offset(700, 900));
    await tester.pumpAndSettle();
    await tester.tap(find.text('EDIT'));
    await shoot(tester, '8-themes');
    await tester.tap(find.text('1 active sets'));
    await shoot(tester, '8-theme');
    await tester.tap(find.text('CANCEL'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('TOOLS'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Export'));
    await shoot(tester, '33-token-export');
    await tester.tap(find.text('MULTIPLE FILES'));
    await tester.pumpAndSettle();
    expect(find.text(r'$themes.json'), findsOneWidget);
    await tester.tap(find.text('CANCEL'));
    await tester.pumpAndSettle();
    await tester.tap(find.bySemanticsLabel('Add token: Color'));
    await tester.pumpAndSettle();
    final field = find.descendant(
      of: find.byType(TokenDialog),
      matching: find.byType(EditableText),
    );
    await tester.enterText(field.at(0), 'button');
    await tester.enterText(field.at(1), 'lighten({blue}, 0.3)');
    await shoot(tester, '9-token-dialog');
  });

  testWidgets('Variants', (tester) async {
    final controller = await start(tester, const Size(1440, 1000));
    controller
      ..select([idOf(controller, 'Star')])
      ..createComponentFromSelection();
    final main = controller.selection.single;
    controller
      ..rename(controller.page![main]!, 'Star / Small')
      ..variants.create();
    final second = controller.selection.single;
    controller
      ..rename(controller.page![second]!, 'Property 1=Large')
      ..resizeEach('Size', (s) => s.selrect.size * 1.6)
      ..variants.addProperty();
    final set = controller.page![second]!.parentId;
    controller
      ..select([set])
      ..variants.renameProperty(0, 'Size')
      ..variants.renameProperty(1, 'Active')
      ..select([main])
      ..variants.setValue(1, 'yes')
      ..select([second])
      ..variants.setValue(1, 'no')
      ..select([set]);
    await shoot(tester, '10-variants');
    controller.insertComponent(
      controller.variants.components.single.item,
      visible: const Rect.fromLTWH(-100, 0, 100, 300),
    );
    await tester.pumpAndSettle();
    await tester.tap(find.text('ASSETS'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('COMPONENTS (1)'));
    await shoot(tester, '11-variant-copy');
  });

  testWidgets('swap a component', (tester) async {
    final controller = await start(tester, const Size(1440, 1000));
    for (final (shape, name) in const [
      ('Star', 'Shapes / Star'),
      ('Corner radii', 'Shapes / Corners'),
      ('Inner shadow', 'Shapes / Pill'),
      ('Rotated', 'Shapes / Slanted'),
      ('Title', 'Header'),
      ('Image, cropped', 'Image'),
    ]) {
      controller
        ..select([idOf(controller, shape)])
        ..createComponentFromSelection()
        ..rename(controller.selectedShapes.single, name);
    }
    controller.variants.create();
    final set = controller.page![controller.selectedShapes.single.parentId]!;
    controller
      ..rename(set, 'Shapes / Image')
      ..select(const [])
      ..insertComponent(
        controller.library.components.firstWhere((c) => c.name == 'Star'),
        visible: const Rect.fromLTWH(-100, 750, 100, 100),
      );
    await tester.pumpAndSettle();
    await shoot(tester, '36-component-copy');
    await tester.tap(find.text('Shapes • Star'));
    await shoot(tester, '37-component-swap');
    await tester.tap(find.bySemanticsLabel('Grid view').last);
    await shoot(tester, '38-component-swap-grid');
    await tester.tap(find.bySemanticsLabel('Shapes / Pill').last);
    await shoot(tester, '39-component-swapped');
  });

  testWidgets('Update main component', (tester) async {
    final controller = await start(tester, const Size(1440, 1000));
    controller
      ..select([idOf(controller, 'Strokes')])
      ..createComponentFromSelection();
    final item = controller.library.components.single;
    for (final left in const [-560.0, 0.0]) {
      controller
        ..select(const [])
        ..insertComponent(item, visible: Rect.fromLTWH(left, 620, 1200, 260));
    }
    final copy = controller.selectedShapes.single;
    final part = copy.children
        .map((id) => controller.page![id]!)
        .firstWhere((s) => s.type == ShapeType.rect);
    controller
      ..select([part.id])
      ..updateSelected(
        'Color',
        (s) => s.patched({
          'fills': [
            {'fillColor': '#FF6FE0', 'fillOpacity': 1},
          ],
        }, touch: 'fill-group'),
      )
      ..select([copy.id]);
    await tester.pumpAndSettle();
    await tester.tapAt(const Offset(760, 640), buttons: kSecondaryButton);
    await shoot(tester, '40-main-component-update');
    final entry = find.text('Update main component');
    if (entry.evaluate().isNotEmpty) await tester.tap(entry.last);
    await shoot(tester, '41-main-component-updated');
  });

  testWidgets('convert strokes to paths', (tester) async {
    final controller = await start(tester, const Size(1440, 1000), demo: false);
    controller.open(blankDocument('Strokes', newId));
    final root = controller.page!.root;
    final sources = <String>[];
    void add(String d, Json stroke, {double top = 0}) {
      final shape =
          shapeFromPath(
            id: newId(),
            path: parseSvgPath(d).map((p) => p.translate(0, top)),
            parent: root,
          )!.patched({
            'fills': <Json>[],
            'strokes': [
              {
                'strokeOpacity': 1,
                'strokeStyle': 'solid',
                'strokeAlignment': 'center',
                ...stroke,
              },
            ],
          });
      controller.insert('Path', shape, root.id);
      sources.add(shape.id);
    }

    const wave = 'M0 60C60 -40 90 -40 130 40S230 120 280 10';
    const star =
        'M430 -30L455 40L520 45L470 85L490 150L430 110L370 150'
        'L390 85L340 45L405 40Z';
    add(wave, const {
      'strokeColor': '#6911D4',
      'strokeWidth': 18,
      'strokeCapEnd': 'triangle-arrow',
      'strokeCapStart': 'round',
    });
    add(wave, const {
      'strokeColor': '#D1007A',
      'strokeWidth': 14,
      'strokeStyle': 'dashed',
      'strokeCapStart': 'round',
      'strokeCapEnd': 'round',
      'strokeDash': 22,
      'strokeGap': 24,
    }, top: 120);
    add(star, const {
      'strokeColor': '#00A3A3',
      'strokeWidth': 16,
      'strokeAlignment': 'outer',
    });
    controller
      ..select(sources)
      ..duplicateSelection();
    controller
      ..moveSelectionBy(const Offset(0, 300))
      ..select(controller.selection.toList());
    await tester.pumpAndSettle();
    await tester.sendKeyDownEvent(LogicalKeyboardKey.shift);
    await tester.sendKeyEvent(LogicalKeyboardKey.digit1);
    await tester.sendKeyUpEvent(LogicalKeyboardKey.shift);
    await tester.pumpAndSettle();
    controller.outlineStrokes();
    final made = controller.selection.toList();
    await shoot(tester, '42-strokes-to-paths');
    controller.paths.start(made.last);
    await shoot(tester, '43-stroke-points');
    controller.paths.select(controller.paths.path.refs.take(4).toSet());
    await shoot(tester, '44-several-points');
  });

  testWidgets('library from another file', (tester) async {
    final shelf = EditorController()
      ..open(
        PenpotPackage.decode(File('assets/demo.penpot').readAsBytesSync()),
      );
    for (final (shape, name) in const [
      ('Star', 'Shapes / Star'),
      ('Corner radii', 'Shapes / Corners'),
      ('Inner shadow', 'Shapes / Pill'),
      ('Rotated', 'Shapes / Slanted'),
    ]) {
      shelf
        ..select([idOf(shelf, shape)])
        ..createComponentFromSelection()
        ..rename(shelf.selectedShapes.single, name);
    }
    shelf.assets
      ..addColor(const {'color': '#6911D4', 'opacity': 1}, name: 'Purple')
      ..addColor(const {'color': '#00D1B8', 'opacity': 1}, name: 'Turquoise')
      ..addTypography(name: 'Heading');
    final controller = await start(tester, const Size(1440, 1000), demo: false);
    controller.open(blankDocument('Home page', newId));
    late final PenpotDocument library;
    await tester.runAsync(() async {
      library = PenpotPackage.decode(
        await PenpotPackage.write(shelf.document!),
      );
    });
    shelf.dispose();
    controller.libraries.add(library);
    final items = controller
        .libraryOf(controller.libraries.linked.single.id)
        .components;
    for (final (i, item) in items.indexed) {
      controller
        ..select(const [])
        ..insertComponent(
          item,
          visible: Rect.fromLTWH(i % 2 * 260, i ~/ 2 * 220, 220, 180),
        );
    }
    await tester.pumpAndSettle();
    await tester.tap(find.text('ASSETS'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('DEMO'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('COLORS (2)'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('COMPONENTS (4)'));
    await shoot(tester, '45-library');
    await tester.tap(find.text('MANAGE LIBRARY'));
    await shoot(tester, '46-libraries');
  });

  testWidgets('named areas in a grid', (tester) async {
    final controller = await start(tester, const Size(1440, 1000));
    final id = idOf(controller, 'Strokes');
    controller
      ..select([id])
      ..toggleLayout(LayoutKind.grid);
    final grid = controller.page![id]!;
    for (final (child, name) in [
      (grid.children.first, 'Head'),
      (grid.children.last, 'Content'),
    ]) {
      final board = controller.page![id]!;
      controller.editGridOf(
        board,
        'Area',
        (plan) => plan.nameArea(plan.cellOf(child)!.id, name),
      );
    }
    controller.select([grid.children.last]);
    await tester.pumpAndSettle();
    await shoot(tester, '47-grid-area');
  });

  testWidgets('Color picker', (tester) async {
    final controller = await start(tester, const Size(1440, 1000));
    controller.select([idOf(controller, 'Corner radii')]);
    await tester.pumpAndSettle();
    await tester.tap(find.bySemanticsLabel('Select color').first);
    await shoot(tester, '4-color-picker');
  });

  testWidgets('Server', (tester) async {
    await start(tester, const Size(1280, 800), demo: false);
    await tester.tap(find.text('SIGN IN TO PENPOT'));
    await shoot(tester, '5-server');
  });

  testWidgets('light theme', (tester) async {
    final controller = await start(tester, const Size(1440, 1000));
    controller.select([idOf(controller, 'Corner radii')]);
    await tester.pumpAndSettle();
    for (final next in [
      find.bySemanticsLabel('Main menu'),
      find.text('Preferences'),
      find.text('Switch to light theme'),
    ]) {
      await tester.tap(next);
      await tester.pumpAndSettle();
    }
    final center = tester.getCenter(find.byType(EditorViewport));
    await tester.tapAt(center, buttons: kSecondaryButton);
    await shoot(tester, '7-light-menu');
  });

  testWidgets('tablet in portrait', (tester) async {
    final controller = await start(tester, const Size(834, 1194));
    controller.select([idOf(controller, 'Strokes')]);
    await shoot(tester, '6-tablet');
  });

  testWidgets('Prototype', (tester) async {
    final editor = await start(tester, const Size(1440, 900));
    String idOf(String name) =>
        editor.page!.objects.values.firstWhere((s) => s.name == name).id;
    await tester.pumpAndSettle();
    editor.prototype
      ..add(idOf('Fills'), destination: idOf('Strokes'))
      ..add(idOf('Title'), destination: idOf('Nested'))
      ..update(
        idOf('Title'),
        0,
        (link) => link
            .withAction('open-overlay')
            .withDimsBackground(true)
            .withAnimationType('slide'),
      );
    await tester.tap(find.text('PROTOTYPE'));
    await tester.pumpAndSettle();
    await shoot(tester, '21-prototype-flows');
    editor.select([idOf('Title')]);
    await tester.pumpAndSettle();
    await tester.tap(
      find.byWidgetPredicate(
        (w) => w is PpIconButton && w.label == 'Interaction options',
      ),
    );
    await shoot(tester, '22-prototype-interaction');

    await tester.tap(
      find.byWidgetPredicate(
        (w) => w is PpIconButton && w.label == 'View mode (G V)',
      ),
    );
    await tester.pumpAndSettle();
    await shoot(tester, '23-viewer');
    final player = tester.getCenter(find.byType(PrototypeViewer));
    // Beside the title, what can be clicked lights up.
    await tester.tapAt(player + const Offset(0, 80));
    await tester.pump(const Duration(milliseconds: 50));
    await shoot(tester, '24-viewer-click');
    await tester.pumpAndSettle();

    await tester.tap(find.bySemanticsLabel(RegExp('^Show boards')));
    await tester.pumpAndSettle();
    await shoot(tester, '24-viewer-boards');
    await tester.tap(find.bySemanticsLabel('Board “Strokes”'));
    await tester.tap(
      find.byWidgetPredicate(
        (w) => w is PpIconButton && w.label == 'Inspect (G I)',
      ),
    );
    await tester.pumpAndSettle();
    final strokes = editor.page![idOf('Strokes')]!;
    tester
        .widget<PrototypeViewer>(find.byType(PrototypeViewer))
        .controller
        .select([strokes.children.first]);
    await tester.pumpAndSettle();
    await shoot(tester, '24-viewer-inspect');
  });

  testWidgets('inspect tab and palette', (tester) async {
    final editor = await start(tester, const Size(1440, 900));
    Shape shape(String name) =>
        editor.page!.objects.values.firstWhere((s) => s.name == name);
    await tester.pumpAndSettle();
    editor.select([shape('Corner radii').id]);
    await tester.pumpAndSettle();
    await tester.tap(
      find.byWidgetPredicate(
        (w) => w is PpIconButton && w.label == 'Color palette',
      ),
    );
    await tester.pumpAndSettle();
    await shoot(tester, '25-palette');
    // While inspecting there is nothing to apply colors to.
    await tester.tap(find.text('INSPECT'));
    await tester.pumpAndSettle();
    await shoot(tester, '25-inspect');

    editor.select([shape('Fills').id]);
    await tester.pumpAndSettle();
    await tester.tap(find.text('Styles'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Code'));
    await tester.pumpAndSettle();
    await tester.tap(
      find
          .byWidgetPredicate(
            (w) => w is PpIconButton && w.label == 'Widen panel',
          )
          .first,
    );
    await shoot(tester, '26-code');
  });

  test('export as SVG and HTML beside the picture of the canvas', () async {
    final demo = PenpotPackage.decode(
      File('assets/demo.penpot').readAsBytesSync(),
    );
    final editor = EditorController()
      ..open(demo)
      ..fonts = FontCatalog.parse(File('assets/gfonts.txt').readAsStringSync());
    addTearDown(editor.dispose);
    await loadFonts();
    // What is missing in the demo: layouts, strokes per side, caps, lists.
    await EditorTools(
      editor,
      render: (page, area, {shapeId, required scale}) async => const [],
    ).tools.firstWhere((tool) => tool.name == 'create_shapes').run({
      'shapes': [
        {
          'type': 'board',
          'name': 'Flex',
          'x': 1300,
          'width': 360,
          'height': 200,
          'radius': 16,
          'fills': ['#ffffff'],
          'strokes': [
            {'color': '#2e3434', 'width': 2, 'align': 'inner'},
          ],
          'shadows': [
            {'x': 0, 'y': 8, 'blur': 24, 'color': '#000000', 'opacity': 0.2},
          ],
          'layout': {
            'type': 'flex',
            'direction': 'column',
            'gap': 12,
            'padding': [16, 20],
          },
          'sizing': {'height': 'hug'},
          'children': [
            {
              'type': 'text',
              'name': 'Heading',
              'text': 'Card with layout',
              'fontFamily': 'Work Sans',
              'fontWeight': 600,
              'fontSize': 20,
            },
            {
              'type': 'text',
              'name': 'List',
              'text': 'First bullet\nSecond & last',
              'list': 'disc',
              'fontSize': 14,
              'margin': [0, 0, 0, 16],
            },
            {
              'type': 'board',
              'name': 'Row',
              'height': 48,
              'fills': <Object>[],
              'layout': {'type': 'flex', 'gap': 8, 'align': 'center'},
              'sizing': {'width': 'fill'},
              'children': [
                {
                  'type': 'rect',
                  'name': 'Fill',
                  'height': 32,
                  'radius': [16, 4, 16, 4],
                  'sizing': {'width': 'fill'},
                  'fills': [
                    {
                      'gradient': {
                        'type': 'linear',
                        'angle': 90,
                        'stops': [
                          {'color': '#6911d4', 'offset': 0},
                          {'color': '#00d1b8', 'offset': 1},
                        ],
                      },
                    },
                  ],
                },
                {
                  'type': 'rect',
                  'name': 'Rotated',
                  'width': 24,
                  'height': 24,
                  'rotation': 30,
                  'fills': ['#ff9b02'],
                },
                {
                  'type': 'ellipse',
                  'name': 'Dot',
                  'width': 32,
                  'height': 32,
                  'fills': [
                    {'color': '#e5004d', 'opacity': 0.6},
                  ],
                },
              ],
            },
          ],
        },
        {
          'type': 'board',
          'name': 'Grid',
          'x': 1300,
          'y': 400,
          'width': 360,
          'height': 200,
          'fills': ['#e6f0f0'],
          'layout': {
            'type': 'grid',
            'columns': ['2fr', '1fr'],
            'rows': ['1fr', '1fr'],
            'gap': 10,
            'padding': 10,
          },
          'children': [
            {
              'type': 'rect',
              'name': 'Pages',
              'fills': ['#ffffff'],
              'radius': 12,
              'strokes': [
                {
                  'color': '#6911d4',
                  'align': 'inner',
                  'width': {'top': 2, 'right': 2, 'bottom': 8, 'left': 2},
                },
              ],
              'sizing': {'width': 'fill', 'height': 'fill'},
            },
            {
              'type': 'rect',
              'name': 'Dashed',
              'fills': <Object>[],
              'strokes': [
                {
                  'color': '#e5004d',
                  'align': 'outer',
                  'style': 'dashed',
                  'width': {'top': 0, 'right': 3, 'bottom': 3, 'left': 0},
                },
              ],
              'sizing': {'width': 'fill', 'height': 'fill'},
            },
            {
              'type': 'path',
              'name': 'Triangle',
              'd': 'M0 60L60 0L120 60Z',
              'fills': ['#00d1b8'],
              'strokes': [
                {'color': '#121214', 'width': 4, 'align': 'outer'},
              ],
              'shadows': [
                {
                  'x': 0,
                  'y': 4,
                  'blur': 8,
                  'color': '#121214',
                  'opacity': 0.5,
                  'inner': true,
                },
              ],
            },
          ],
        },
        {
          'type': 'board',
          'name': 'Inner shadow',
          'x': 1760,
          'y': 420,
          'width': 420,
          'height': 340,
          'fills': ['#fbf7ff'],
          'children': [
            {
              'type': 'text',
              'name': 'Embossed',
              'text': 'Embossed',
              'x': 24,
              'y': 10,
              'width': 380,
              'fontFamily': 'Work Sans',
              'fontWeight': 700,
              'fontSize': 76,
              'fills': ['#c9a7ff'],
              'shadows': [
                {
                  'x': 2,
                  'y': 4,
                  'blur': 4,
                  'color': '#2b0a57',
                  'opacity': 0.8,
                  'inner': true,
                },
              ],
            },
            {
              'type': 'text',
              'name': 'Both shadows',
              'text': 'Inside + outside',
              'x': 24,
              'y': 100,
              'width': 380,
              'fontFamily': 'Work Sans',
              'fontWeight': 700,
              'fontSize': 46,
              'fills': ['#ffe08a'],
              'shadows': [
                {
                  'x': 0,
                  'y': -3,
                  'blur': 2,
                  'color': '#b34700',
                  'opacity': 0.9,
                  'inner': true,
                },
                {'x': 3, 'y': 6, 'blur': 6, 'color': '#121214', 'opacity': 0.4},
              ],
            },
            {
              'type': 'text',
              'name': 'With stroke',
              'text': 'Stroke',
              'x': 24,
              'y': 160,
              'width': 380,
              'fontFamily': 'Work Sans',
              'fontWeight': 700,
              'fontSize': 64,
              'fills': [
                {'color': '#00d1b8', 'opacity': 0.4},
              ],
              'shadows': [
                {
                  'x': 3,
                  'y': 3,
                  'blur': 0,
                  'spread': 1,
                  'color': '#e5004d',
                  'opacity': 0.7,
                  'inner': true,
                },
              ],
              'strokes': [
                {'color': '#1345aa', 'width': 3, 'align': 'outer'},
              ],
            },
            {
              'type': 'text',
              'name': 'Italic rotated',
              'text': 'Italic',
              'x': 24,
              'y': 246,
              'width': 380,
              'fontFamily': 'Work Sans',
              'fontWeight': 700,
              'fontSize': 56,
              'fills': ['#ffffff'],
              'shadows': [
                {'x': 0, 'y': 3, 'blur': 5, 'color': '#121214', 'inner': true},
              ],
              'italic': true,
              'rotation': -4,
            },
          ],
        },
        {
          'type': 'board',
          'name': 'Frosted glass',
          'x': 1760,
          'y': 800,
          'width': 420,
          'height': 300,
          'fills': ['#1b1035'],
          'children': [
            for (final (x, y, size, color) in const [
              (20.0, 20.0, 150.0, '#ff6fe0'),
              (190.0, 90.0, 180.0, '#31efb8'),
              (60.0, 190.0, 90.0, '#ffcc00'),
            ])
              {
                'type': 'ellipse',
                'name': 'Ball $color',
                'x': x,
                'y': y,
                'width': size,
                'height': size,
                'fills': [color],
              },
            {
              'type': 'rect',
              'name': 'Pane',
              'x': 70,
              'y': 60,
              'width': 280,
              'height': 170,
              'radius': 24,
              'fills': [
                {'color': '#ffffff', 'opacity': 0.18},
              ],
              'strokes': [
                {
                  'color': '#ffffff',
                  'opacity': 0.5,
                  'width': 2,
                  'align': 'inner',
                },
              ],
              'backgroundBlur': 24,
            },
            {
              'type': 'rect',
              'name': 'Rotated',
              'x': 300,
              'y': 30,
              'width': 80,
              'height': 80,
              'rotation': 20,
              'radius': 12,
              'fills': [
                {'color': '#1345aa', 'opacity': 0.25},
              ],
              'backgroundBlur': 8,
            },
            {
              'type': 'text',
              'name': 'Title in the glass',
              'text': 'Frosted glass',
              'x': 100,
              'y': 116,
              'width': 220,
              'fontFamily': 'Work Sans',
              'fontWeight': 600,
              'fontSize': 40,
              'fills': ['#ffffff'],
            },
          ],
        },
        {
          'type': 'board',
          'name': 'Special',
          'x': 1300,
          'y': 420,
          'width': 420,
          'height': 300,
          'fills': ['#fbf7ff'],
          'children': [
            {
              'type': 'text',
              'name': 'Underline',
              'text': 'Äußerst wide letter spacing',
              'x': 20,
              'y': 16,
              'width': 380,
              'fontFamily': 'Work Sans',
              'fontWeight': 500,
              'fontSize': 26,
              'letterSpacing': 2,
              'textDecoration': 'underline',
              'fills': [
                {
                  'gradient': {
                    'type': 'linear',
                    'angle': 90,
                    'stops': [
                      {'color': '#6911d4', 'offset': 0},
                      {'color': '#6911d4', 'opacity': 0.1, 'offset': 1},
                    ],
                  },
                },
              ],
            },
            {
              'type': 'text',
              'name': 'Strikethrough',
              'text': 'const value = "ä" + 3; // AVATAR To',
              'x': 20,
              'y': 64,
              'width': 380,
              'fontFamily': 'Roboto Mono',
              'fontSize': 15,
              'italic': true,
              'textDecoration': 'line-through',
              'fills': ['#121214'],
            },
            {
              'type': 'text',
              'name': 'Foreign characters',
              'text': 'Arrow ➤ and check mark ✔ only exist as an image',
              'x': 20,
              'y': 96,
              'width': 380,
              'fontFamily': 'Work Sans',
              'fontSize': 15,
              'fills': ['#c2004f'],
            },
            {
              'type': 'ellipse',
              'name': 'Dashed outside',
              'x': 40,
              'y': 150,
              'width': 120,
              'height': 90,
              'rotation': 20,
              'fills': [
                {
                  'gradient': {
                    'type': 'radial',
                    'stops': [
                      {'color': '#00d1b8', 'offset': 0},
                      {'color': '#00d1b8', 'opacity': 0, 'offset': 1},
                    ],
                  },
                },
              ],
              'strokes': [
                {
                  'color': '#6911d4',
                  'opacity': 0.6,
                  'width': 6,
                  'align': 'outer',
                  'style': 'dashed',
                },
              ],
            },
            {
              'type': 'rect',
              'name': 'Gradient as a stroke',
              'x': 220,
              'y': 150,
              'width': 160,
              'height': 100,
              'radius': 24,
              'opacity': 0.8,
              'blendMode': 'multiply',
              'fills': ['#ffe08a'],
              'strokes': [
                {
                  'gradient': {
                    'type': 'linear',
                    'angle': 45,
                    'stops': [
                      {'color': '#e5004d', 'offset': 0},
                      {'color': '#1345aa', 'opacity': 0.3, 'offset': 1},
                    ],
                  },
                  'width': 10,
                  'align': 'inner',
                },
              ],
            },
          ],
        },
      ],
    });
    final images = ImageStore(onLoaded: (_) {});
    addTearDown(images.dispose);
    images.attach(demo.entries, demo.mediaToObject);
    String? url(String id) {
      final bytes = demo.entries[demo.mediaToObject[id]];
      return bytes == null
          ? null
          : 'data:image/${demo.mediaToObject[id]!.split('.').last};base64,${base64Encode(bytes)}';
    }

    Directory('build/shots').createSync(recursive: true);
    for (final board in editor.page!.root.children) {
      final shape = editor.page![board]!;
      final area = ShapePainter.boundsForExport(editor.page!, shape);
      final name = 'build/shots/svg-${shape.name}';
      File('$name.svg').writeAsStringSync(
        SvgExport(editor.page!, imageUrl: url).write([shape]),
      );
      File('$name.html').writeAsStringSync(
        htmlPage(editor.page!, [shape], imageUrl: (id) => url(id) ?? ''),
      );
      File('$name.png').writeAsBytesSync(
        await renderPng(editor.page!, area, images, shapeId: shape.id),
      );
    }

    final renderer = DartUiRenderer()..attach(editor.document!);
    addTearDown(renderer.dispose);
    final boards = [
      for (final id in editor.page!.root.children) editor.page![id]!,
    ];
    File('build/shots/boards.pdf').writeAsBytesSync(
      await exportPdf(
        editor.document!,
        editor.page!,
        boards,
        title: 'Boards',
        renderer: renderer,
      ),
    );
    File(
      'build/shots/boards.txt',
    ).writeAsStringSync(boards.map((board) => board.name).join('\n'));
    for (final type in ['jpeg', 'webp']) {
      File('build/shots/format.$type').writeAsBytesSync(
        await exportShape(
          editor.document!,
          editor.page!,
          boards.first,
          ExportSpec({'type': type, 'scale': 2}),
          renderer: renderer,
        ),
      );
    }
  });

  testWidgets('Fonts', (tester) async {
    final folder = Directory.systemTemp.createTempSync('fonts');
    addTearDown(() => folder.deleteSync(recursive: true));
    final store = FontStore(
      folder: () async => folder,
      device: (family) async => [
        if (family == 'Futura')
          FontFile.parse(File('test/fonts/sans.ttf').readAsBytesSync()),
      ],
      list: () async => const [
        (
          family: 'Avenir Next',
          cuts: {
            (weight: 400, italic: false),
            (weight: 700, italic: false),
            (weight: 700, italic: true),
          },
        ),
        (family: 'Futura', cuts: {(weight: 500, italic: false)}),
        (family: 'Helvetica Neue', cuts: {(weight: 400, italic: false)}),
      ],
      fetch: (uri) => throw const SocketException('off'),
    );
    addTearDown(store.dispose);
    // Otherwise the list of fonts waits for an earlier test.
    rootBundle.clear();
    final controller = await start(tester, const Size(1440, 900), fonts: store);
    final texts = [
      for (final shape in controller.page!.objects.values)
        if (shape.type == ShapeType.text) shape.id,
    ];
    for (final (index, (id, family)) in const [
      ('custom-1', 'House font'),
      ('gfont-inter', 'Inter'),
      ('gfont-work-sans', 'Work Sans'),
    ].indexed) {
      controller
        ..select([texts[index]])
        ..formatText('Font', {'fontId': id, 'fontFamily': family});
    }
    for (var i = 0; i < 20; i++) {
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 20)),
      );
      await tester.pump();
    }
    await tester.tap(find.bySemanticsLabel('Main menu'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('File'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Fonts'));
    await shoot(tester, '49-fonts');
    await tester.tap(find.text('DONE'));
    await tester.pumpAndSettle();

    controller.select([texts[0]]);
    await tester.pumpAndSettle();
    final field = find.byWidgetPredicate(
      (widget) => widget is PpSelect && widget.label == 'Font Family',
    );
    await tester.tap(field);
    await tester.pumpAndSettle();
    await shoot(tester, '49-installed-fonts');
    await tester.tap(find.text('Futura'));
    await tester.pumpAndSettle();
    await tester.runAsync(
      () => Future<void>.delayed(const Duration(milliseconds: 300)),
    );
    await tester.pumpAndSettle();
    expect(find.textContaining('Only on devices with this font'), findsOne);
    await shoot(tester, '49-installed-font');
  });

  testWidgets('Pixel grid', (tester) async {
    final controller = await start(tester, const Size(1440, 900));
    await tester.pumpAndSettle();
    final shape = controller.page![idOf(controller, 'Corner radii')]!;
    controller.camera.value = Camera(
      zoom: 16,
      pan: const Offset(300, 300) - shape.bounds.topLeft * 16,
    );
    await tester.pumpAndSettle();
    await shoot(tester, '55-pixel-grid');
  });

  testWidgets('History', (tester) async {
    final controller = await start(tester, const Size(1440, 900));
    await tester.pumpAndSettle();
    await tester.tap(find.bySemanticsLabel('History'));
    await shoot(tester, '56-history-empty');
    controller
      ..select([idOf(controller, 'Corner radii')])
      ..moveSelectionBy(const Offset(12, 0))
      ..formatText('Font Size', const {'fontSize': '20'})
      ..select([idOf(controller, 'Star')])
      ..flipSelection(horizontal: false)
      ..duplicateSelection()
      ..select([idOf(controller, 'Strokes')])
      ..createComponentFromSelection()
      ..select([idOf(controller, 'Strokes'), idOf(controller, 'Corner radii')])
      ..setAllBlocked(controller.selectedShapes, true)
      ..setPageBackground('#D8E2DC')
      ..addPage()
      ..undo()
      ..undo();
    await tester.pumpAndSettle();
    await tester.tap(find.bySemanticsLabel('Show details').first);
    await shoot(tester, '57-history');
  });

  testWidgets('Focus', (tester) async {
    final controller = await start(tester, const Size(1440, 900));
    await tester.pumpAndSettle();
    controller.select([
      idOf(controller, 'Corner radii'),
      idOf(controller, 'Star'),
    ]);
    await tester.pumpAndSettle();
    await tester.sendKeyEvent(LogicalKeyboardKey.keyF);
    await shoot(tester, '58-focus');
  });

  testWidgets('Grid', (tester) async {
    final controller = await start(tester, const Size(1440, 900));
    await tester.pumpAndSettle();
    final board = idOf(controller, 'Strokes');
    controller
      ..select([board])
      ..toggleLayout(LayoutKind.grid)
      ..editGridOf(controller.page![board]!, 'Columns', (plan) {
        plan
          ..setTracks([for (var i = 0; i < 3; i++) kDefaultTrack], column: true)
          ..setDirection(rowFirst: true);
      })
      ..setLayoutAttrs(
        'Margin',
        (_) => {
          'layoutPadding': {'p1': 24, 'p2': 24, 'p3': 24, 'p4': 24},
        },
      );
    await tester.pumpAndSettle();
    controller.camera.value = Camera.fit(
      controller.page![board]!.bounds,
      tester.getSize(find.byType(EditorViewport)),
      padding: 150,
    );
    controller.grids.start(board);
    await tester.pumpAndSettle();
    await shoot(tester, '59-grid');
    final plan = GridPlan(controller.page![board]!);
    controller.grids
      ..pick(plan.cellAt(1, 1)!.id)
      ..pick(plan.cellAt(1, 2)!.id, toggle: true);
    await tester.pumpAndSettle();
    await shoot(tester, '60-cells');
    controller.grids.createArea();
    final area = controller.grids.selection.single;
    controller.editGridOf(
      controller.page![board]!,
      'Name',
      (plan) => plan.nameArea(area, 'Head'),
    );
    await tester.pumpAndSettle();
    await shoot(tester, '61-area');
  });

  testWidgets('line and arrow', (tester) async {
    final controller = await start(tester, const Size(1440, 900));
    await tester.pumpAndSettle();
    final free = controller.contentBounds.bottomLeft + const Offset(0, 60);
    void draw(EditorTool tool, Offset from, Offset to) => controller
      ..tool = tool
      ..beginDrawing(from)
      ..drawTo(to)
      ..finishDrawing(dragged: true);
    draw(EditorTool.line, free, free + const Offset(260, 40));
    draw(
      EditorTool.arrow,
      free + const Offset(300, 40),
      free + const Offset(560, 0),
    );
    controller.camera.value = Camera(
      zoom: 1.5,
      pan: const Offset(300, 400) - free * 1.5,
    );
    await tester.pumpAndSettle();
    final gesture = await tester.createGesture(kind: PointerDeviceKind.mouse);
    await gesture.addPointer(location: Offset.zero);
    await gesture.moveTo(
      tester.getCenter(find.bySemanticsLabel(RegExp('^Rectangle'))),
    );
    await tester.pump(const Duration(milliseconds: 500));
    await shoot(tester, '62-line');
    await gesture.removePointer();
  });

  testWidgets('scaling and distances', (tester) async {
    final controller = await start(tester, const Size(1440, 900));
    controller.select([idOf(controller, 'Corner radii')]);
    await tester.pumpAndSettle();
    controller.scalesContent = true;
    await tester.pumpAndSettle();
    await shoot(tester, '63-scale');

    controller.scalesContent = false;
    await tester.pumpAndSettle();
    final gesture = await tester.createGesture(kind: PointerDeviceKind.mouse);
    await gesture.addPointer(location: Offset.zero);
    Future<void> hover(String name) => gesture.moveTo(
      tester.getTopLeft(find.byType(EditorViewport)) +
          controller.camera.value.toScreen(
            controller.page![idOf(controller, name)]!.bounds.center,
          ),
    );
    await hover('Strokes');
    await tester.sendKeyDownEvent(LogicalKeyboardKey.altLeft);
    await tester.pumpAndSettle();
    await shoot(tester, '64-distances');
    await hover('Corner radii');
    await tester.pumpAndSettle();
    await shoot(tester, '65-distances-board');
    await tester.sendKeyUpEvent(LogicalKeyboardKey.altLeft);
    await gesture.removePointer();
  });

  testWidgets('Color picker', (tester) async {
    final controller = await start(tester, const Size(1440, 960));
    for (final set in const ['base', 'brand/light']) {
      controller.tokens.edit('set', (library) => library.withSet(set));
    }
    for (final (set, name, value) in const [
      ('base', 'color.accent', '#6911d4'),
      ('base', 'color.warning', '#ff9500'),
      ('brand/light', 'ground.card', '#ffffff'),
      ('brand/light', 'ground.page', '#e8e9ea'),
    ]) {
      controller.tokens.save(
        set,
        name: name,
        type: TokenType.color,
        value: value,
      );
    }
    controller.select([idOf(controller, 'Corner radii')]);
    await tester.pumpAndSettle();
    Finder button(String label) =>
        find.byWidgetPredicate((w) => w is PpIconButton && w.label == label);
    Future<void> tap(Finder finder) async {
      await tester.tap(finder);
      await tester.pumpAndSettle();
    }

    await tap(find.bySemanticsLabel('Select color').first);
    await tap(
      find.byWidgetPredicate((w) => w is PpSelect && w.label == 'Color source'),
    );
    await tap(find.text('Colors on this page').last);
    await shoot(tester, '66-color');
    await tap(button('Color wheel'));
    await shoot(tester, '67-color-wheel');
    await tap(button('HSBA'));
    await tap(button('List view'));
    await shoot(tester, '68-hsba');
    await tap(button('Grid view'));
    await tap(button('RGBA'));
    await tap(
      find.byWidgetPredicate((w) => w is PpSelect && w.label == 'Color type'),
    );
    await tap(find.text('Gradient').last);
    await tap(button('Add color stop'));
    await shoot(tester, '69-gradient-color');
    await tap(button('Color tokens'));
    await tap(find.text('color.warning'));
    await shoot(tester, '70-color-tokens');
    await tester.tapAt(const Offset(720, 900));
    await tester.pumpAndSettle();
    await shoot(tester, '71-token-row');
  });

  testWidgets('export dialog and shortcuts', (tester) async {
    final controller = await start(tester, const Size(1440, 960));
    for (final (name, type, scale) in const [
      ('Strokes', 'png', 2),
      ('Star', 'svg', 1),
      ('Corner radii', 'webp', 3),
      ('Nested', 'pdf', 1),
    ]) {
      controller
        ..select([idOf(controller, name)])
        ..updateSelected(
          'Export',
          (s) => s.patched({
            'exports': [
              {'type': type, 'suffix': '', 'scale': scale},
            ],
          }),
        );
    }
    controller.select(const []);
    await tester.pumpAndSettle();
    Future<void> menu(String group, String entry) async {
      for (final next in [
        find.bySemanticsLabel('Main menu'),
        find.text(group),
        find.text(entry),
      ]) {
        await tester.tap(next);
        await tester.pumpAndSettle();
      }
    }

    await menu('File', 'Export');
    await tester.tap(find.text('Star').last);
    await shoot(tester, '72-export');
    await tester.tap(find.text('CANCEL'));
    await tester.pumpAndSettle();
    await menu('Help & info', 'Keyboard shortcuts');
    await tester.tap(find.text('EDIT'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Duplicate'));
    await tester.pumpAndSettle();
    await tester.sendKeyEvent(LogicalKeyboardKey.keyR);
    await shoot(tester, '73-shortcuts');
  });

  testWidgets('confirmation before changing on the server', (tester) async {
    await start(tester, const Size(1440, 960));
    await tester.pumpAndSettle();
    unawaited(
      askAboutRemote(
        tester.element(find.byType(EditorViewport)),
        title: 'Change the file on the server?',
        text: RemoteDocument.question('Demo'),
        update: 'Change file',
      ),
    );
    await tester.pumpAndSettle();
    await shoot(tester, '74-server-confirmation');
  });
}
