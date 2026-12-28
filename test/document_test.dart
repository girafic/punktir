import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';
import 'dart:ui';

import 'package:flutter_test/flutter_test.dart';
import 'package:punktir/editor/editor_controller.dart';
import 'package:punktir/editor/paint_edit.dart';
import 'package:punktir/editor/palette.dart';
import 'package:punktir/editor/shape_factory.dart';
import 'package:punktir/format/document_edit.dart';
import 'package:punktir/format/json_utils.dart';
import 'package:punktir/format/penpot_package.dart';
import 'package:punktir/model/document.dart';
import 'package:punktir/model/library.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late EditorController editor;

  List<String> names() => [
    for (final page in editor.document!.pages) page.name,
  ];

  Json entry(String path) => asJson(
    jsonDecode(
      utf8.decode(PenpotPackage.collectEntries(editor.document!)[path]!),
    ),
  )!;

  group('New file', () {
    test('has what the import in Penpot expects', () {
      editor = EditorController()..open(blankDocument('Test', newId));
      final page = editor.page!;
      final files = asJsonList(entry('manifest.json')['files']);
      expect(files.single['name'], 'Test');
      expect(entry('files/${page.fileId}.json')['id'], page.fileId);
      final meta = entry('files/${page.fileId}/pages/${page.id}.json');
      expect(meta['name'], 'Page 1');
      expect(meta['index'], 0);
      final root = entry('files/${page.fileId}/pages/${page.id}/$kRootId.json');
      expect(root['type'], 'frame');
      expect(root['pageId'], page.id);
      expect(editor.isDirty, isFalse);
    });

    test('changing the name reaches the manifest', () {
      editor = EditorController()
        ..open(blankDocument('Alt', newId))
        ..renameDocument('New');
      expect(editor.document!.name, 'New');
      expect(editor.isDirty, isTrue);
      expect(asJsonList(entry('manifest.json')['files']).single['name'], 'New');
      expect(entry('files/${editor.page!.fileId}.json')['name'], 'New');
    });
  });

  group('Pages', () {
    setUp(() {
      editor = EditorController()
        ..open(
          PenpotPackage.decode(File('assets/demo.penpot').readAsBytesSync()),
        );
    });

    test('create, rename, move and undo', () {
      final before = names();
      editor.addPage();
      expect(names(), [...before, 'Page ${before.length + 1}']);
      expect(editor.pageIndex, before.length);
      editor
        ..renamePage(editor.pageIndex, 'Drafts')
        ..movePage(editor.pageIndex, 0);
      expect(names().first, 'Drafts');
      expect(editor.pageIndex, 0);
      expect(
        [for (final page in editor.document!.pages) page.meta['index']],
        [for (var i = 0; i <= before.length; i++) i],
      );
      editor
        ..undo()
        ..undo()
        ..undo();
      expect(names(), before);
      expect(editor.isDirty, isFalse);
      editor
        ..redo()
        ..redo()
        ..redo();
      expect(names().first, 'Drafts');
    });

    test('changes on other pages survive the undo', () {
      editor.addPage();
      final added = editor.pageIndex;
      final root = editor.page!.root;
      editor.insert(
        'Box',
        createShape(
          id: 'box',
          tool: EditorTool.rect,
          rect: const Rect.fromLTWH(0, 0, 10, 10),
          parent: root,
        ),
        root.id,
      );
      editor
        ..selectPage(0)
        ..undo();
      // Undo jumps to the page that changes.
      expect(editor.pageIndex, added);
      expect(editor.page!['box'], isNull);
      editor.undo();
      expect(editor.document!.pages, hasLength(added));
    });

    test('deleting removes all entries of the page', () {
      final gone = editor.document!.pages.last;
      final prefix = 'files/${gone.fileId}/pages/${gone.id}';
      expect(editor.deletePage(editor.document!.pages.length - 1), isNull);
      final paths = PenpotPackage.collectEntries(editor.document!).keys;
      expect(paths.where((path) => path.startsWith(prefix)), isEmpty);
      while (editor.document!.pages.length > 1) {
        editor.deletePage(0);
      }
      expect(editor.deletePage(0), isNotNull);
    });

    test('delete several at once, one always remains', () {
      final first = editor.document!.pages.first;
      editor
        ..addPage()
        ..addPage();
      final added = editor.document!.pages.where((p) => p.name != first.name);
      final count = editor.document!.pages.length;
      final last = editor.document!.pages.last;
      editor.deletePages({...added.skip(1)});
      expect(editor.document!.pages, isNot(contains(last)));
      expect(editor.document!.pages.length, lessThan(count));
      // One step, and afterwards everything is back.
      editor.undo();
      expect(editor.document!.pages, hasLength(count));
      // If all are included, the first one of every file stays.
      editor.deletePages({...editor.document!.pages});
      final files = {for (final p in editor.document!.pages) p.fileId};
      expect(editor.document!.pages, hasLength(files.length));
      expect(editor.document!.pages.first.id, first.id);
      expect(editor.page!.id, first.id);
      // What is open stays open if it is not included.
      editor
        ..undo()
        ..selectPage(0)
        ..deletePages({editor.document!.pages.last});
      expect(editor.page!.id, first.id);
    });

    test('duplicating gives everything new IDs', () {
      final source = editor.page!;
      editor.duplicatePage(0);
      final copy = editor.page!;
      expect(copy.id, isNot(source.id));
      expect(copy.objects, hasLength(source.objects.length));
      expect(
        copy.objects.keys.toSet().intersection(source.objects.keys.toSet()),
        {kRootId},
      );
      expect(copy.root.children, hasLength(source.root.children.length));
      expect(editor.pageIndex, 1);
    });
  });

  group('Package with a library', () {
    // Two files, the library comes first in the manifest.
    late String libraryId;
    late String mainId;

    setUp(() async {
      final library = blankDocument(
        'Library',
        () => 'a${newId().substring(1)}',
      );
      final main = blankDocument('App', () => 'b${newId().substring(1)}');
      libraryId = library.mainFileId;
      mainId = main.mainFileId;
      Json manifest(Map<String, Uint8List> entries) =>
          asJson(jsonDecode(utf8.decode(entries['manifest.json']!)))!;
      final first = PenpotPackage.collectEntries(library);
      final second = PenpotPackage.collectEntries(main);
      final package = PenpotDocument(
        name: '',
        pages: [...library.pages, ...main.pages],
        mediaToObject: const {},
        entries: {
          ...first,
          ...second,
          'manifest.json': utf8.encode(
            jsonEncode({
              ...manifest(first),
              'files': [
                ...asJsonList(manifest(first)['files']),
                ...asJsonList(manifest(second)['files']),
              ],
              'relations': [
                [mainId, libraryId],
              ],
            }),
          ),
        },
      );
      final bytes = await PenpotPackage.write(package);
      editor = EditorController()..open(PenpotPackage.decode(bytes));
    });

    test('the document comes before its libraries', () {
      final document = editor.document!;
      expect(document.name, 'App');
      expect(document.mainFileId, mainId);
      expect(
        [for (final page in document.pages) page.fileId],
        [mainId, libraryId],
      );
      expect(document.fileName(libraryId), 'Library');
      editor.renameDocument('New');
      expect(
        [
          for (final file in asJsonList(entry('manifest.json')['files']))
            file['name'],
        ],
        ['Library', 'New'],
      );
    });

    test('pages stay in their file', () {
      editor.addPage();
      expect(
        [for (final page in editor.document!.pages) page.fileId],
        [mainId, mainId, libraryId],
      );
      expect(
        [for (final page in editor.document!.pages) page.meta['index']],
        [0, 1, 0],
      );
      expect(editor.canMovePage(1, 0), isTrue);
      expect(editor.canMovePage(1, 2), isFalse);
      editor.movePage(1, 2);
      expect(editor.pageIndex, 1);
      expect(editor.pageBlocker(1), isNull);
      expect(editor.pageBlocker(2), isNotNull);
    });
  });

  group('Images and colors', () {
    final png = Uint8List.fromList([0x89, 0x50, 0x4E, 0x47, 13, 10, 26, 10]);

    ImageAsset image(String name) => ImageAsset(
      name: name,
      bytes: png,
      mimeType: 'image/png',
      width: 40,
      height: 20,
    );

    setUp(() {
      editor = EditorController()..open(blankDocument('Test', newId));
    });

    test('recognizes formats by their first bytes', () {
      expect(ImageAsset.formatOf(png), ('image/png', 'png'));
      expect(
        ImageAsset.formatOf(Uint8List.fromList([0xFF, 0xD8, 0xFF, 0xE0])),
        ('image/jpeg', 'jpg'),
      );
      expect(ImageAsset.formatOf(utf8.encode('<svg/>')), isNull);
    });

    test('several images lie next to each other, one step in the history', () {
      editor.insertImages([image('a'), image('b')], const Offset(100, 100));
      final [a, b] = editor.selectedShapes;
      expect(a.bounds, const Rect.fromLTWH(50, 90, 40, 20));
      expect(b.bounds, const Rect.fromLTWH(110, 90, 40, 20));
      expect(a.name, 'a');

      final reference = asJson(
        asJsonList(a.json['fills']).single['fillImage'],
      )!;
      final media = entry(
        'files/${editor.page!.fileId}/media/${reference['id']}.json',
      );
      final object = editor.document!.mediaToObject[reference['id']]!;
      expect(object, 'objects/${media['mediaId']}.png');
      expect(editor.document!.entries[object], png);
      expect(entry('objects/${media['mediaId']}.json')['size'], png.length);

      editor.undo();
      expect(editor.page!.root.children, isEmpty);
      expect(editor.canUndo, isFalse);
    });

    test(
      'an image replaces color and gradient, a color replaces the image again',
      () {
        final filled = withImagePaint(
          const {'fillColor': '#ff0000', 'fillOpacity': 0.5},
          'fill',
          {'id': 'x'},
        );
        expect(filled.containsKey('fillColor'), isFalse);
        expect(filled['fillOpacity'], 0.5);
        expect(
          withColor(filled, 'fill', color: '#00ff00').containsKey('fillImage'),
          isFalse,
        );
      },
    );

    test('colors of the page by frequency, library with a reference', () {
      for (final (id, color) in [
        ('a', '#111111'),
        ('b', '#222222'),
        ('c', '#222222'),
      ]) {
        final root = editor.page!.root;
        editor.insert(
          id,
          createShape(
            id: id,
            tool: EditorTool.rect,
            rect: const Rect.fromLTWH(0, 0, 10, 10),
            parent: root,
          ).patched({
            'fills': [
              {'fillColor': color, 'fillOpacity': 1},
            ],
          }),
          root.id,
        );
      }
      expect(editor.palette.used, ['#222222', '#111111']);
      const item = LibraryItem({
        'id': 'tint',
        'name': 'Red',
        'color': '#ff0000',
        'opacity': 0.8,
      });
      final fill = withLibraryColor(
        const {'fillColorGradient': <String, dynamic>{}},
        'fill',
        item,
        'file',
      );
      expect(fill, {
        'fillColor': '#ff0000',
        'fillOpacity': 0.8,
        'fillColorRefId': 'tint',
        'fillColorRefFile': 'file',
      });
    });
  });
}
