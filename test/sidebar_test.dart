import 'dart:io';

import 'package:flutter/gestures.dart';
import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:punktir/editor/editor_controller.dart';
import 'package:punktir/editor/layout_edit.dart';
import 'package:punktir/editor/library_editor.dart';
import 'package:punktir/editor/token_apply.dart';
import 'package:punktir/format/penpot_package.dart';
import 'package:punktir/main.dart';
import 'package:punktir/model/shape.dart';
import 'package:punktir/model/tokens.dart';
import 'package:punktir/ui/controls.dart';
import 'package:punktir/ui/design_panel.dart';
import 'package:punktir/ui/dialogs.dart';
import 'package:punktir/ui/library_panel.dart';
import 'package:punktir/ui/theme_dialog.dart';
import 'package:punktir/ui/token_panel.dart';
import 'package:punktir/ui/token_sets.dart';
import 'package:punktir/ui/tooltip.dart';

/// Both sidebars, section by section like in Penpot.
void main() {
  // --- Tooltips -------------------------------------------------------------

  testWidgets('a tooltip after a while, only the innermost one', (
    tester,
  ) async {
    await _pumpDemo(tester);
    final mouse = await tester.createGesture(kind: PointerDeviceKind.mouse);
    await mouse.addPointer(location: Offset.zero);
    addTearDown(mouse.removePointer);
    await mouse.moveTo(tester.getCenter(_button('Add page')));
    await tester.pump(const Duration(milliseconds: 300));
    expect(find.text('Add page'), findsNothing);
    await tester.pump(PpTooltip.delay);
    expect(find.text('Add page'), findsOneWidget);
    await mouse.moveTo(Offset.zero);
    await tester.pumpAndSettle();
    expect(find.text('Add page'), findsNothing);
  });

  test('a tooltip stays within the window', () {
    PpTip tip(Rect trigger) => PpTip.beside(
      trigger,
      within: const Size(400, 300),
      text: 'Some words that need a bit of room',
      style: const TextStyle(fontSize: 12),
    );
    final middle = tip(const Rect.fromLTWH(190, 150, 20, 20));
    expect(middle.side, TipSide.above);
    expect(middle.box.center.dx, moreOrLessEquals(200, epsilon: 1));
    expect(tip(const Rect.fromLTWH(190, 2, 20, 20)).side, TipSide.below);
    for (final x in [0.0, 380.0]) {
      final box = tip(Rect.fromLTWH(x, 150, 20, 20)).box;
      expect(box.left, greaterThanOrEqualTo(0));
      expect(box.right, lessThanOrEqualTo(400));
    }
  });

  // --- Tokens in the fields -------------------------------------------------

  testWidgets('type a brace to put a token into a field', (tester) async {
    final controller = await _pumpDemo(tester);
    controller.tokens
      ..save('Global', name: 'size.big', type: TokenType.sizing, value: '240')
      ..save('Global', name: 'size.small', type: TokenType.sizing, value: '20')
      ..save('Global', name: 'round', type: TokenType.borderRadius, value: '9');
    final id = _idOf(controller, 'Corner radii');
    Shape shape() => controller.page![id]!;
    controller.select([id]);
    await tester.pumpAndSettle();
    final width = _field('Width');
    final input = find.descendant(
      of: width,
      matching: find.byType(EditableText),
    );

    // Only what fits the field and what was typed.
    await tester.tap(input);
    await tester.enterText(input, '{');
    await tester.pumpAndSettle();
    expect(find.text('size.big'), findsOneWidget);
    expect(find.text('round'), findsNothing);
    await tester.enterText(input, '{sma');
    await tester.pumpAndSettle();
    expect(find.text('size.big'), findsNothing);
    await tester.tap(find.text('size.small'));
    await tester.pumpAndSettle();
    expect(shape().selrect.width, 20);
    expect(appliedTokens(shape()), {'width': 'size.small'});

    // The token is in the field now, the button beside it detaches it.
    expect(input, findsNothing);
    await tester.tap(
      find.descendant(of: width, matching: _button('Detach token')),
    );
    await tester.pumpAndSettle();
    expect(appliedTokens(shape()), isEmpty);
    expect(shape().selrect.width, 20);

    // With the closing brace at once.
    await tester.tap(input);
    await tester.enterText(input, '{size.big}');
    await tester.pumpAndSettle();
    expect(appliedTokens(shape()), {'width': 'size.big'});
    expect(shape().selrect.width, 240);

    // All corners have their own field.
    final radius = find.descendant(
      of: _field('Radius'),
      matching: find.byType(EditableText),
    );
    await tester.tap(radius);
    await tester.enterText(radius, '{round}');
    await tester.pumpAndSettle();
    expect(shape().json['r1'], 9);
    expect(appliedTokens(shape())['r3'], 'round');
  });

  // --- Several layers and groups --------------------------------------------

  testWidgets('a group shows the fills of what is in it', (tester) async {
    final controller = await _pumpDemo(tester);
    controller.select([_idOf(controller, 'Group 50 %')]);
    await tester.pumpAndSettle();
    expect(_inDesign(_caps('Group fill')), findsOneWidget);
    // A and B have different ones.
    expect(_inDesign(find.textContaining('Mixed')), findsWidgets);
    // As in Penpot, first the mixed ones have to go.
    expect(_inDesign(_button('Add fill')), findsNothing);
    await tester.tap(_inDesign(_button('Remove fill')));
    await tester.pumpAndSettle();
    await tester.tap(_inDesign(_button('Add fill')));
    await tester.pumpAndSettle();
    for (final name in ['A', 'B']) {
      final fills = controller.page![_idOf(controller, name)]!.rawFills;
      expect(fills, hasLength(1), reason: name);
    }
    controller
      ..undo()
      ..undo();
    controller.select([
      _idOf(controller, 'Corner radii'),
      _idOf(controller, 'Star'),
    ]);
    await tester.pumpAndSettle();
    expect(_inDesign(_caps('Selection fill')), findsOneWidget);
  });

  test('move and resize several, each to the same value', () {
    final controller = _demo();
    final ids = [_idOf(controller, 'Corner radii'), _idOf(controller, 'Star')];
    controller
      ..select(ids)
      ..moveEachTo(x: 40);
    for (final id in ids) {
      expect(controller.positionOf(controller.page![id]!).dx, closeTo(40, .01));
    }
  });

  testWidgets('switch a layout to a grid and back', (tester) async {
    final controller = await _pumpDemo(tester);
    final id = _idOf(controller, 'Strokes');
    controller
      ..select([id])
      ..toggleLayout();
    expect(controller.page![id]!.isFlex, isTrue);
    controller.setLayout(LayoutKind.grid);
    expect(controller.page![id]!.isGrid, isTrue);
    await tester.pumpAndSettle();
    // Rows and columns have their own view.
    expect(_inDesign(_caps('Edit grid')), findsOneWidget);
    controller.setLayout(LayoutKind.flex);
    expect(controller.page![id]!.isFlex, isTrue);
  });

  // --- Text -----------------------------------------------------------------

  testWidgets('bold, italic, lines and size by keyboard', (tester) async {
    final controller = await _pumpDemo(tester);
    controller.select([_idOf(controller, 'Left')]);
    await tester.pumpAndSettle();
    final styles = controller.textStyles;
    final was = styles.isBold;
    controller.textStyles.toggleBold();
    expect(styles.isBold, !was);
    styles.toggleBold();
    expect(styles.isBold, was);
    styles.toggleLine('underline');
    expect(styles.hasLine('underline'), isTrue);
    styles.toggleLine('line-through');
    expect(styles.hasLine('underline'), isFalse);
    expect(styles.hasLine('line-through'), isTrue);
  });

  testWidgets('the blend mode is only tried while the mouse is on it', (
    tester,
  ) async {
    final controller = await _pumpDemo(tester);
    final id = _idOf(controller, 'Corner radii');
    controller
      ..select([id])
      ..trySelected((shape) => shape.patched({'blendMode': 'multiply'}));
    expect(controller.shownPage![id]!.json['blendMode'], 'multiply');
    controller.stopTrying();
    expect(controller.page![id]!.json['blendMode'], isNot('multiply'));
    expect(controller.history, isEmpty);
  });

  // --- Assets ---------------------------------------------------------------

  testWidgets('assets: closed at first, duplicate and delete components', (
    tester,
  ) async {
    final controller = await _pumpDemo(tester);
    for (final name in ['Corner radii', 'Star']) {
      controller
        ..select([_idOf(controller, name)])
        ..createComponentFromSelection();
    }
    controller.select(const []);
    await tester.tap(_caps('Assets'));
    await tester.pumpAndSettle();
    Finder inPanel(Finder finder) =>
        find.descendant(of: find.byType(LibraryPanel), matching: finder);
    expect(inPanel(_caps('Local library')), findsOneWidget);
    expect(inPanel(_caps('Components (2)')), findsOneWidget);
    expect(inPanel(find.text('Star')), findsNothing);
    await tester.tap(inPanel(_caps('Components (2)')));
    await tester.pumpAndSettle();
    expect(inPanel(find.text('Star')), findsOneWidget);

    Future<void> menu(String entry) async {
      await tester.tap(
        inPanel(find.text('Star')).first,
        buttons: kSecondaryButton,
      );
      await tester.pumpAndSettle();
      await tester.tap(find.text(entry));
      await tester.pumpAndSettle();
    }

    await menu('Duplicate main');
    final assets = controller.assets;
    expect(assets.of(AssetKind.components), hasLength(3));
    final mains = [
      for (final item in assets.of(AssetKind.components))
        if (item.name == 'Star') controller.mainOf(item)!.shape,
    ];
    expect(mains, hasLength(2));
    expect(mains.first.id, isNot(mains.last.id));
    expect(
      mains.first.json['componentId'],
      isNot(mains.last.json['componentId']),
    );
    controller.undo();

    await menu('Delete');
    expect(
      [for (final i in assets.of(AssetKind.components)) i.name],
      ['Corner radii'],
    );
    expect(
      controller.page!.objects.values.where((s) => s.name == 'Star'),
      isEmpty,
    );
    controller.undo();
    expect(assets.of(AssetKind.components), hasLength(2));
  });

  test('combine components of one page as variants from the assets', () {
    final controller = _demo();
    for (final name in ['Corner radii', 'Star']) {
      controller
        ..select([_idOf(controller, name)])
        ..createComponentFromSelection();
    }
    final assets = controller.assets;
    final items = assets.of(AssetKind.components);
    expect(assets.canCombine(items.take(1)), isNull);
    expect(assets.canCombine(items), isTrue);
    assets.combine(items);
    expect(controller.variants.components.single.variants, 2);
    expect(assets.canCombine(assets.of(AssetKind.components)), isNull);
  });

  // --- Sets and themes ------------------------------------------------------

  testWidgets('sets: create in a group, rename, turn on, delete', (
    tester,
  ) async {
    final controller = await _pumpDemo(tester);
    final tokens = controller.tokens;
    await tester.tap(_caps('tokens'));
    await tester.pumpAndSettle();
    Finder inPanel(Finder finder) =>
        find.descendant(of: find.byType(TokenPanel), matching: finder);
    final name = find.descendant(
      of: find.byType(SetTree),
      matching: find.byType(EditableText),
    );
    Future<void> enter(String text) async {
      await tester.enterText(name, text);
      await tester.testTextInput.receiveAction(TextInputAction.done);
      await tester.pumpAndSettle();
    }

    List<String> sets() => [for (final s in tokens.library.sets) s.name];

    expect(inPanel(find.text('There are no themes.')), findsOneWidget);
    expect(inPanel(find.text('There are no sets yet.')), findsOneWidget);
    await tester.tap(inPanel(find.text('Create one.')).last);
    await tester.pumpAndSettle();
    await enter('mode/light');
    expect(sets(), ['mode/light']);
    // It does not apply yet, and the panel says so.
    expect(tokens.library.activeSets, isEmpty);
    expect(inPanel(_caps('TOKENS - mode/light')), findsOneWidget);
    expect(inPanel(find.text('Inactive')), findsOneWidget);

    Future<void> menu(String row, String entry) async {
      await tester.tap(inPanel(find.text(row)), buttons: kSecondaryButton);
      await tester.pumpAndSettle();
      await tester.tap(find.text(entry));
      await tester.pumpAndSettle();
    }

    await menu('mode', 'Add set to this group');
    await enter('dark');
    expect(sets(), ['mode/light', 'mode/dark']);
    await tester.tap(find.bySemanticsLabel('Turn on “mode”'));
    await tester.pumpAndSettle();
    expect(tokens.library.activeSets, {'mode/light', 'mode/dark'});
    expect(inPanel(find.text('Inactive')), findsNothing);

    await menu('mode', 'Rename');
    await enter('theme');
    expect(sets(), ['theme/light', 'theme/dark']);
    expect(inPanel(_caps('TOKENS - theme/dark')), findsOneWidget);
    await menu('dark', 'Duplicate');
    expect(sets(), ['theme/light', 'theme/dark', 'theme/dark-copy']);
    await menu('theme', 'Delete');
    expect(sets(), isEmpty);
  });

  testWidgets('themes: create, switch in the list, edit, delete', (
    tester,
  ) async {
    final controller = await _pumpDemo(tester);
    final tokens = controller.tokens
      ..edit('sets', (library) => library.withSet('light').withSet('dark'));
    await tester.tap(_caps('tokens'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Create one.'));
    await tester.pumpAndSettle();
    final dialog = find.byType(ThemesDialog);
    Finder field(int index) => find
        .descendant(of: dialog, matching: find.byType(EditableText))
        .at(index);
    // Without a theme, the form for the first one is open.
    await tester.enterText(field(0), 'Mode');
    await tester.enterText(field(1), 'Night');
    await tester.pumpAndSettle();
    await tester.tap(
      find.descendant(
        of: dialog,
        matching: find.bySemanticsLabel('Turn on “dark”'),
      ),
    );
    await tester.pumpAndSettle();
    await tester.tap(_caps('Save theme'));
    await tester.pumpAndSettle();
    final theme = tokens.library.themes.single;
    expect(theme.path, 'Mode/Night');
    expect(theme.sets, {'dark'});
    expect(find.text('1 active sets'), findsOneWidget);

    await tester.tap(find.byType(PpSwitch).last);
    await tester.pumpAndSettle();
    expect(tokens.library.activeSets, {'dark'});
    await tester.tap(_caps('Close'));
    await tester.pumpAndSettle();
    expect(find.text('Mode / Night'), findsOneWidget);

    // The list in the sidebar turns it off again.
    await tester.tap(find.text('Mode / Night'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Night'));
    await tester.pumpAndSettle();
    expect(find.text('No theme active'), findsOneWidget);
    await tester.tap(
      find.descendant(of: find.byType(TokenPanel), matching: _caps('Edit')),
    );
    await tester.pumpAndSettle();
    await tester.tap(_button('Delete theme'));
    await tester.pumpAndSettle();
    expect(tokens.library.themes, isEmpty);
    expect(find.text('You currently have no themes.'), findsOneWidget);
    expect(find.byType(PpDialog), findsOneWidget);
  });

  // --- Context menu ---------------------------------------------------------

  testWidgets('the menu of a board starts a flow and clears its guides', (
    tester,
  ) async {
    final controller = await _pumpDemo(tester);
    final board = _idOf(controller, 'Fills');
    Future<void> openMenu() async {
      await tester.tapAt(
        tester.getCenter(find.text('Fills').first),
        buttons: kSecondaryButton,
        kind: PointerDeviceKind.mouse,
      );
      await tester.pumpAndSettle();
    }

    Future<void> choose(String entry) async {
      await tester.tap(find.text(entry).last);
      await tester.pumpAndSettle();
    }

    await openMenu();
    expect(controller.selection, {board});
    expect(find.text('Copy/Paste as…'), findsOneWidget);
    // Only in the “Prototype” tab, and only where there are guides.
    expect(find.text('Flow start'), findsNothing);
    expect(find.text('Clear board guides'), findsNothing);
    await tester.sendKeyEvent(LogicalKeyboardKey.escape);
    await tester.pumpAndSettle();

    await tester.tap(_caps('Prototype'));
    controller.guides
      ..create(controller.page![board]!.bounds.center, vertical: true)
      ..drop(keep: true);
    await tester.pumpAndSettle();
    await openMenu();
    await choose('Flow start');
    expect(controller.prototype.flowFrom(board), isNotNull);
    await openMenu();
    await choose('Delete flow start');
    expect(controller.prototype.flows, isEmpty);
    await openMenu();
    await choose('Clear board guides');
    expect(controller.guides.selectionHasGuides, isFalse);
  });
}

/// Headings, tabs and buttons are in capital letters.
Finder _caps(String text) => find.text(text.toUpperCase());

Finder _button(String label) =>
    find.byWidgetPredicate((w) => w is PpIconButton && w.label == label);

Finder _field(String label) =>
    find.byWidgetPredicate((w) => w is PpNumberField && w.label == label);

Finder _inDesign(Finder finder) =>
    find.descendant(of: find.byType(DesignPanel), matching: finder);

String _idOf(EditorController controller, String name) =>
    controller.page!.objects.values.firstWhere((s) => s.name == name).id;

EditorController _demo() => EditorController()
  ..open(PenpotPackage.decode(File('assets/demo.penpot').readAsBytesSync()));

Future<EditorController> _pumpDemo(WidgetTester tester) async {
  tester.view
    ..physicalSize = const Size(1600, 1800)
    ..devicePixelRatio = 1;
  addTearDown(tester.view.reset);
  final controller = _demo();
  addTearDown(controller.dispose);
  await tester.pumpWidget(EditorApp(controller: controller));
  await tester.pumpAndSettle();
  return controller;
}
