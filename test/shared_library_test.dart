import 'dart:ui';

import 'package:flutter_test/flutter_test.dart';
import 'package:punktir/editor/editor_controller.dart';
import 'package:punktir/editor/library_editor.dart';
import 'package:punktir/editor/shape_factory.dart';
import 'package:punktir/format/document_edit.dart';
import 'package:punktir/format/json_utils.dart';
import 'package:punktir/format/penpot_package.dart';
import 'package:punktir/model/shape.dart';
import 'package:punktir/online/file_changes.dart';
import 'package:punktir/online/library_desk.dart';
import 'package:punktir/online/live_sync.dart';
import 'package:punktir/online/penpot_client.dart';
import 'package:punktir/online/remote_file.dart';

import 'live_server.dart';

const _visible = Rect.fromLTWH(0, 0, 800, 600);

Shape _add(EditorController to, String name, Rect rect, String hex) {
  final shape =
      createShape(
        id: newId(),
        tool: EditorTool.rect,
        rect: rect,
        parent: to.page!.root,
      ).patched({
        'name': name,
        'fills': [
          {'fillColor': hex, 'fillOpacity': 1},
        ],
      });
  to.insert(name, shape, kRootId);
  return to.page![shape.id]!;
}

/// A file on the server and a shared library in the same team.
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late EditorController shelf;
  late EditorController editor;
  late LiveServer server;
  late RemoteDocument remote;
  late LiveSync sync;
  late LibraryDesk desk;
  late String box;
  late int loads;

  /// What the editor has asked, and what it gets as an answer.
  late List<Set<String>> asked;
  late bool agrees;

  Future<void> settle([int milliseconds = 60]) =>
      Future<void>.delayed(Duration(milliseconds: milliseconds));

  /// The editor waits this long before saving or checking, plus some room.
  Future<void> later() => settle(1500);

  setUp(() async {
    shelf = EditorController()..open(blankDocument('Blocks', newId));
    box = _add(
      shelf,
      'Box',
      const Rect.fromLTWH(0, 0, 100, 60),
      '#112233',
    ).id;
    shelf.select([box]);
    expect(shelf.createComponentFromSelection(), isNull);
    shelf.assets.addColor(const {'color': '#FF0000', 'opacity': 1}, name: 'Red');

    final page = EditorController()..open(blankDocument('Page', newId));
    _add(page, 'Fill', const Rect.fromLTWH(0, 300, 50, 50), '#000000');
    server = LiveServer(page.document!, library: shelf.document);
    page.dispose();

    final client = await server.client();
    final file = (await client.files(
      const RemoteProject(
        id: LiveServer.project,
        name: 'App',
        team: 'Team',
        teamId: LiveServer.team,
      ),
    )).single;
    final document = await PenpotPackage.read(await client.download(file.id));
    editor = EditorController()..open(document);
    remote = RemoteDocument(client: client, file: file, document: document);
    loads = 0;
    asked = [];
    agrees = true;
    sync = LiveSync(
      editor,
      onNotice: (_) {},
      onSaved: (_, _) => desk.saved(),
      onLoaded: () {
        loads++;
        desk.checkSoon();
      },
      onLibrary: () => desk.checkSoon(),
      onQuestion: (libraries) async {
        asked.add(libraries);
        return agrees;
      },
      isBusy: () => false,
    )..attach(remote);
    desk = LibraryDesk(editor, sync)..attach(remote);
    await settle();
  });
  tearDown(() {
    desk.dispose();
    sync.dispose();
    editor.dispose();
    shelf.dispose();
  });

  Shape named(String name) =>
      editor.page!.objects.values.firstWhere((shape) => shape.name == name);

  /// Uses the color and the component of the library and saves.
  Future<Shape> use() async {
    await desk.link(server.libraryId);
    final library = editor.libraryOf(server.libraryId);
    editor
      ..select([named('Fill').id])
      ..applyPaletteColor(
        item: library.colors.single,
        fileId: server.libraryId,
      )
      ..select(const []);
    expect(
      editor.insertComponent(library.components.single, visible: _visible),
      isNull,
    );
    final copy = editor.selectedShapes.single;
    await remote.save(editor.document!);
    editor.markSaved();
    sync.saved();
    desk.saved();
    await settle();
    return copy;
  }

  /// Changes the library the way another editor would save it.
  void changeShelf(void Function() edit) {
    final before = shelf.document!;
    edit();
    server.changeLibrary(
      FileChanges.between(before, shelf.document!, server.libraryId).changes,
    );
  }

  void recolor() => changeShelf(
    () => shelf
      ..assets.updateColor(shelf.assets.of(AssetKind.colors).single, {
        'color': '#0000FF',
        'opacity': 1,
      })
      ..select([box])
      ..updateSelected(
        'Color',
        (shape) => shape.patched({
          'fills': [
            {'fillColor': '#ABCDEF', 'fillOpacity': 1},
          ],
        }),
      ),
  );

  Shape boxIn(Shape copy) => editor.page!
      .subtreeOf(copy.id)
      .firstWhere((shape) => shape.json['shapeRef'] == box);

  test('link, use and save', () async {
    await desk.loadShared();
    expect(desk.shared!.single.name, 'Blocks');
    expect(desk.shared!.single.components, 1);
    expect(editor.libraries.linked, isEmpty);

    final copy = await use();
    expect(server.isLinked, isTrue);
    expect(desk.links.single.name, 'Blocks');
    expect(editor.libraries.linked.single.id, server.libraryId);
    expect(copy.json['componentFile'], server.libraryId);
    // It has arrived on the server.
    final there = server.document.pages.first;
    expect(there[copy.id], isNotNull);
    expect(
      there[named('Fill').id]!.rawFills.last['fillColorRefFile'],
      server.libraryId,
    );
    expect(editor.isDirty, isFalse);
    expect(desk.updates, isEmpty);
  });

  test('updates from the library wait until they are taken over', () async {
    final copy = await use();
    loads = 0;
    recolor();
    await later();
    // The whole file does not have to come anew for this.
    expect(loads, 0);
    expect(
      editor.libraryOf(server.libraryId).colors.single.json['color'],
      '#0000FF',
    );
    final update = desk.updates.single;
    expect(update.name, 'Blocks');
    expect(update.colors.single.name, 'Red');
    expect(update.components, hasLength(1));
    expect(named('Fill').rawFills.last['fillColor'], '#FF0000');
    expect(boxIn(copy).rawFills.single['fillColor'], '#112233');

    desk.update();
    expect(desk.updates, isEmpty);
    expect(named('Fill').rawFills.last['fillColor'], '#0000FF');
    expect(boxIn(copy).rawFills.single['fillColor'], '#ABCDEF');
    await later();
    expect(server.commands, contains('update-file-library-sync-status'));
    final there = server.document.pages.first;
    expect(
      there[named('Fill').id]!.rawFills.last['fillColor'],
      '#0000FF',
    );
    await desk.check();
    expect(desk.updates, isEmpty);
    editor.undo();
    expect(named('Fill').rawFills.last['fillColor'], '#FF0000');
  });

  test('what one ignores does not come back', () async {
    await use();
    recolor();
    await later();
    expect(desk.updates, hasLength(1));
    await desk.ignore();
    expect(desk.updates, isEmpty);
    expect(server.ignored, isNotNull);

    // Not in a new window either.
    final other = LibraryDesk(editor, sync)..attach(remote);
    addTearDown(other.dispose);
    await other.check();
    expect(other.links, hasLength(1));
    expect(other.updates, isEmpty);

    // New things after that do.
    await settle(20);
    changeShelf(
      () => shelf.assets.updateColor(
        shelf.assets.of(AssetKind.colors).single,
        {'color': '#00FF00', 'opacity': 1},
      ),
    );
    await later();
    expect(desk.updates.single.colors, hasLength(1));
  });

  test('unlinking keeps the look', () async {
    final copy = await use();
    await desk.unlink(server.libraryId);
    expect(server.isLinked, isFalse);
    expect(editor.libraries.linked, isEmpty);
    expect(desk.links, isEmpty);
    final paint = named('Fill').rawFills.last;
    expect(paint['fillColor'], '#FF0000');
    expect(paint.containsKey('fillColorRefId'), isFalse);
    expect(editor.page![copy.id]!.json['componentFile'], server.libraryId);
    await later();
    expect(
      server.document.pages.first[named('Fill').id]!.rawFills.last
          .containsKey('fillColorRefId'),
      isFalse,
    );
  });

  void paint(Shape shape, String hex) => editor
    ..select([shape.id])
    ..updateSelected(
      'Color',
      (shape) => shape.patched({
        'fills': [
          {'fillColor': hex, 'fillOpacity': 1},
        ],
      }, touch: 'fill-group'),
    );

  /// Gives the color of the copy to its main component.
  void give(Shape copy, String hex) {
    paint(boxIn(copy), hex);
    editor.select([copy.id]);
    expect(editor.libraryOfMain, server.libraryId);
    editor.updateMainComponent();
  }

  Shape boxThere() => server.library!.pages.first[box]!;

  test('a copy changes the library on the server', () async {
    final copy = await use();
    server.versions.clear();
    loads = 0;
    give(copy, '#ABCDEF');
    await later();
    // The editor asks before that, and only once.
    expect(asked, [
      {server.libraryId},
    ]);
    await later();
    expect(boxThere().rawFills.single['fillColor'], '#ABCDEF');
    Iterable<Json> versions() => server.versions.where(
      (version) => version['fileId'] == server.libraryId,
    );
    expect(versions(), hasLength(1));
    expect(editor.isDirty, isFalse);
    expect(loads, 0);
    expect(
      asStringList(
        server.document.pages.first[boxIn(copy).id]!.json['touched'],
      ),
      isEmpty,
    );
    // This is nothing new here.
    expect(server.commands, contains('update-file-library-sync-status'));
    await desk.check();
    expect(desk.updates, isEmpty);
    expect(loads, 0);

    give(copy, '#00FF00');
    await later();
    expect(asked, hasLength(1));
    expect(boxThere().rawFills.single['fillColor'], '#00FF00');
    editor
      ..undo()
      ..undo();
    await later();
    expect(boxThere().rawFills.single['fillColor'], '#ABCDEF');
    expect(versions(), hasLength(1));
  });

  test('without consent the library stays as it is', () async {
    final copy = await use();
    agrees = false;
    give(copy, '#ABCDEF');
    await later();
    editor
      ..select([named('Fill').id])
      ..nudgeSelection(const Offset(5, 0));
    await later();
    expect(asked, hasLength(1));
    expect(server.libraryRevn, 0);
    expect(editor.isDirty, isTrue);
    await expectLater(
      remote.save(editor.document!),
      throwsA(isA<RemoteQuestion>()),
    );

    // Without the change to the library it continues.
    editor
      ..undo()
      ..undo();
    await later();
    expect(editor.isDirty, isFalse);
    expect(server.libraryRevn, 0);
    expect(
      server.document.pages.first[boxIn(copy).id]!.rawFills.single['fillColor'],
      '#ABCDEF',
    );
  });

  test('unsaved changes to the library survive updates from there', () async {
    final copy = await use();
    sync.savesItself = false;
    give(copy, '#ABCDEF');
    changeShelf(
      () => shelf
        ..select([box])
        ..updateSelected('Opacity', (s) => s.patched({'opacity': 0.5})),
    );
    await later();
    Shape boxHere() => editor.document!.pages
        .singleWhere((page) => page.fileId == server.libraryId)[box]!;
    expect(boxHere().rawFills.single['fillColor'], '#ABCDEF');
    expect(boxHere().json['opacity'], 0.5);
    expect(remote.librariesIn(editor.document!), {server.libraryId});

    await remote.save(editor.document!, approved: {server.libraryId});
    expect(boxThere().rawFills.single['fillColor'], '#ABCDEF');
    expect(boxThere().json['opacity'], 0.5);
    expect(remote.differs(editor.document!), isFalse);

    // Undo only takes back own changes.
    editor.undo();
    expect(boxHere().rawFills.single['fillColor'], '#112233');
    expect(boxHere().json['opacity'], 0.5);
  });

  test('if someone has just saved there, both are merged', () async {
    final copy = await use();
    server.channels.clear();
    give(copy, '#ABCDEF');
    changeShelf(
      () => shelf
        ..select([box])
        ..updateSelected('Opacity', (s) => s.patched({'opacity': 0.5})),
    );
    // Without a live connection the editor checks before.
    await expectLater(
      remote.save(editor.document!, approved: {server.libraryId}),
      throwsA(isA<RemoteConflict>()),
    );
    expect(boxThere().rawFills.single['fillColor'], '#112233');
    await sync.reload();
    await remote.save(editor.document!, approved: {server.libraryId});
    expect(boxThere().rawFills.single['fillColor'], '#ABCDEF');
    expect(boxThere().json['opacity'], 0.5);
  });

  test('a change to the main component is recorded as such', () {
    final before = shelf.document!;
    shelf
      ..select([box])
      ..nudgeSelection(const Offset(3, 0));
    final changes = FileChanges.between(
      before,
      shelf.document!,
      server.libraryId,
    ).changes;
    final marks = [
      for (final change in changes)
        if (change['type'] == 'mod-component') '${change['name']}',
    ];
    // The server only gives a new time for a new name.
    expect(marks, hasLength(2));
    expect(marks.first, isNot(marks.last));
    expect(marks.last, shelf.library.components.single.name);
    expect(
      FileChanges.between(
        shelf.document!,
        shelf.document!,
        server.libraryId,
      ).isEmpty,
      isTrue,
    );
  });

  test('publish and take back', () async {
    expect(desk.isShared, isFalse);
    await desk.share(isShared: true);
    expect(server.isShared, isTrue);
    expect(desk.isShared, isTrue);
    expect(await desk.users(), ['Home page']);
    await desk.share(isShared: false);
    expect(server.isShared, isFalse);
  });
}
