import 'dart:convert';
import 'dart:io';
import 'dart:ui';

import 'package:flutter_test/flutter_test.dart';
import 'package:punktir/editor/editor_controller.dart';
import 'package:punktir/format/json_utils.dart';
import 'package:punktir/format/penpot_package.dart';
import 'package:punktir/format/transit.dart';
import 'package:punktir/model/shape.dart';
import 'package:punktir/online/live_sync.dart';
import 'package:punktir/online/penpot_client.dart';
import 'package:punktir/online/remote_file.dart';
import 'package:punktir/online/version_desk.dart';
import 'package:punktir/online/versions.dart';

import 'live_server.dart';

/// A window with the file from the server.
class _Window {
  _Window(this.editor, this.remote) {
    sync = LiveSync(
      editor,
      onNotice: notices.add,
      onSaved: (_, _) {},
      onLoaded: () => loads++,
      onLibrary: () {},
      onQuestion: (_) async => true,
      isBusy: () => false,
    )..attach(remote);
    desk = VersionDesk(
      sync,
      onNotice: notices.add,
      onSave: () async {
        if (!saves) return false;
        await remote.save(editor.document!);
        editor.markSaved();
        sync.saved();
        return true;
      },
    )..attach(remote);
  }

  static Future<_Window> open(LiveServer server) async {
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
    final window = _Window(
      EditorController()..open(document),
      RemoteDocument(client: client, file: file, document: document),
    );
    addTearDown(() {
      window.desk.dispose();
      window.sync.dispose();
      window.editor.dispose();
    });
    await _settle();
    return window;
  }

  final EditorController editor;
  final RemoteDocument remote;
  late final LiveSync sync;
  late final VersionDesk desk;
  final List<String> notices = [];
  int loads = 0;

  /// Whether the user confirms saving.
  bool saves = true;

  Shape named(String name) =>
      editor.page!.objects.values.firstWhere((shape) => shape.name == name);

  void move(String name, Offset by) => editor
    ..select([named(name).id])
    ..nudgeSelection(by);
}

Future<void> _settle([int milliseconds = 60]) =>
    Future<void>.delayed(Duration(milliseconds: milliseconds));

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  final bytes = File('assets/demo.penpot').readAsBytesSync();

  group('Transit', () {
    test('short notation', () {
      expect(
        expandTransit(
          '["^ ","~:name","x","~:tags",["~#set",["~:red","^3"]],"inner",["^ '
          '","^0","~~y","~uabc","^2"]]',
        ),
        {
          '~:name': 'x',
          '~:tags': {
            '~#set': ['~:red', '~:red'],
          },
          'inner': {'~:name': '~~y', '~uabc': '~#set'},
        },
      );
      expect(expandTransit('[1,null,true,[]]'), [1, null, true, <Object>[]]);
    });

    test('with more short forms than there are too', () {
      final value = {
        '~:list': [
          for (var i = 0; i < 5000; i++) {'~:key-${i % 2100}': '~:w$i'},
        ],
        '~:end': '~:key-7',
      };
      expect(expandTransit(compactTransit(value)), value);
    });
  });

  test('an old state looks like the file back then', () {
    final document = PenpotPackage.decode(bytes);
    final content = readVersion(
      jsonEncode(inTransit(document)),
      document.mainFileId,
    );
    expect(
      [for (final page in content.pages) page.id],
      [for (final page in document.pages) page.id],
    );
    for (final (index, page) in document.pages.indexed) {
      final read = content.pages[index];
      expect(read.name, page.name);
      expect(read.objects.keys.toSet(), page.objects.keys.toSet());
      for (final shape in page.objects.values) {
        final other = read[shape.id]!;
        for (final key in shape.json.keys) {
          // Penpot does not write this in camel case there.
          if (key == 'svgAttrs') continue;
          expect(
            sameJson(other.json[key], shape.json[key]),
            isTrue,
            reason: '${shape.name}: $key',
          );
        }
      }
    }
    expect(content.images, isNotEmpty);
    expect(
      content.images.difference({...document.mediaToObject.keys}),
      isEmpty,
    );
  });

  test('the list combines what the server saves by itself', () {
    FileVersion version(
      String id,
      DateTime created, {
      bool isPinned = false,
      String label = 'internal/snapshot/3',
    }) =>
        FileVersion(id: id, label: label, created: created, isPinned: isPinned);
    final entries = VersionEntry.of([
      version('a', DateTime(2026, 12, 24, 9)),
      version('b', DateTime(2026, 12, 24, 18)),
      version('c', DateTime(2026, 12, 24, 12), isPinned: true, label: 'Done'),
      version('d', DateTime(2026, 12, 25, 8)),
      version('e', DateTime(2026, 12, 24, 10), label: 'internal/repair/3'),
    ]);
    expect(
      [
        for (final entry in entries)
          [for (final version in entry.versions) version.id].join(),
      ],
      ['d', 'c', 'e', 'ba'],
    );
    expect(
      [for (final entry in entries) entry.versions.first.title],
      [
        'Autosaved December 25, 2026',
        'Done',
        'Before automatic repair, December 24, 2026',
        'Autosaved December 24, 2026',
      ],
    );
    expect(
      FileVersion.timeOf(DateTime(2026, 3, 7, 8, 5)),
      'March 7, 2026, 08:05',
    );
  });

  group('On the server', () {
    late LiveServer server;
    late _Window window;

    setUp(() async {
      server = LiveServer(PenpotPackage.decode(bytes));
      window = await _Window.open(server);
    });

    test('create, name, lock, delete', () async {
      final desk = window.desk;
      server.keep();
      await desk.refresh();
      expect(desk.entries.single.isGroup, isTrue);

      // Before that, everything gets to the server.
      window.move('Star', const Offset(30, 0));
      final x = window.named('Star').selrect.left;
      await desk.create();
      expect(window.editor.isDirty, isFalse);
      expect(
        server.document.pages.first[window.named('Star').id]!.selrect.left,
        x,
      );
      FileVersion pinned() =>
          desk.versions!.firstWhere((version) => version.isPinned);
      expect(desk.editing, pinned().id);
      expect(pinned().title, FileVersion.dayOf(DateTime.now()));

      await desk.rename(pinned(), 'Done');
      expect(pinned().title, 'Done');
      await desk.lock(pinned(), isLocked: true);
      expect(pinned().lockedBy, LiveServer.profile);
      await desk.lock(pinned(), isLocked: false);
      expect(pinned().isLocked, isFalse);
      expect(desk.authors, {LiveServer.profile});
      desk.author = LiveServer.profile;
      // Plus the one that was created before the first save.
      expect(
        [for (final entry in desk.entries) entry.versions.single.label],
        ['Done', RemoteDocument.versionLabel],
      );
      desk.author = null;
      expect(desk.entries, hasLength(greaterThan(1)));

      // An automatic version stays if it is pinned.
      final kept = desk.versions!.lastWhere((version) => !version.isPinned);
      await desk.pin(kept);
      expect(desk.editing, kept.id);
      expect(
        desk.versions!.firstWhere((version) => version.id == kept.id).isPinned,
        isTrue,
      );
      await desk.delete(kept);
      expect(desk.versions!.any((version) => version.id == kept.id), isFalse);
    });

    test('without saving there is no version', () async {
      window
        ..saves = false
        ..move('Star', const Offset(30, 0));
      await window.desk.create();
      expect(server.versions, isEmpty);
      expect(window.notices.single, contains('saved'));
    });

    test('viewing changes nothing', () async {
      server.keep();
      window.move('Star', const Offset(30, 0));
      await window.remote.save(window.editor.document!);
      window.editor.markSaved();
      await window.desk.refresh();
      final before = window.editor.document;
      final old = await window.desk.open(window.desk.versions!.last);
      final star = window.named('Star');
      expect(old.pages.first[star.id]!.selrect.left, star.selrect.left - 30);
      expect(identical(window.editor.document, before), isTrue);
      expect(old.name, before!.name);
      expect(old.mediaToObject, before.mediaToObject);

      // For viewing there is an editor that changes nothing.
      final viewer = EditorController(isReadOnly: true)..open(old);
      addTearDown(viewer.dispose);
      viewer
        ..select([star.id])
        ..nudgeSelection(const Offset(5, 0));
      expect(viewer.selection, {star.id});
      expect(viewer.canResizeSelection, isFalse);
      expect(viewer.canUndo, isFalse);
      expect(viewer.page![star.id]!.selrect, old.pages.first[star.id]!.selrect);
    });

    test('restoring applies to everyone', () async {
      final other = await _Window.open(server);
      final start = window.named('Star').selrect.left;
      server.keep();
      window.move('Star', const Offset(30, 0));
      await window.remote.save(window.editor.document!);
      window.editor.markSaved();
      await _settle();
      expect(other.named('Star').selrect.left, start + 30);

      // Unsaved changes are in a version afterwards too.
      window.move('Title', const Offset(0, 50));
      final title = window.named('Title').selrect.top;
      await window.desk.refresh();
      window.loads = other.loads = 0;
      expect(await window.desk.restore(window.desk.versions!.last), isTrue);
      expect(window.named('Star').selrect.left, start);
      expect(window.named('Title').selrect.top, title - 50);
      expect(window.editor.isDirty, isFalse);
      expect(window.editor.canUndo, isFalse);
      await _settle(300);
      expect(window.loads, 1);
      expect(other.loads, 1);
      expect(other.named('Star').selrect.left, start);

      final backup = await window.desk.open(window.desk.versions!.first);
      expect(backup.pages.first[window.named('Title').id]!.selrect.top, title);
      // Afterwards it continues as usual.
      window.move('Star', const Offset(7, 0));
      await window.remote.save(window.editor.document!);
      await _settle();
      expect(other.named('Star').selrect.left, start + 7);
    });
  });
}
