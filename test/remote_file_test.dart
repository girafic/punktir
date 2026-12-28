import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:punktir/editor/editor_controller.dart';
import 'package:punktir/editor/layout_edit.dart';
import 'package:punktir/editor/library_editor.dart';
import 'package:punktir/editor/shape_factory.dart';
import 'package:punktir/format/document_edit.dart';
import 'package:punktir/format/json_utils.dart';
import 'package:punktir/format/penpot_package.dart';
import 'package:punktir/geometry/combine.dart';
import 'package:punktir/model/document.dart';
import 'package:punktir/model/shape.dart';
import 'package:punktir/online/file_changes.dart';
import 'package:punktir/online/penpot_client.dart';
import 'package:punktir/online/remote_file.dart';

import 'plugin_data.dart';

const _visible = Rect.fromLTWH(-200, 900, 800, 600);

/// A file the way Penpot keeps it. [apply] replays changes like
/// `process-changes` in `common/files/changes.cljc` (2.20.0).
class _ServerFile {
  _ServerFile(PenpotDocument document) {
    if (document.jsonOf('files/${document.mainFileId}/plugin-data.json')
        case final data?) {
      file['pluginData'] = _clean(data);
    }
    for (final page in document.pages) {
      pages.add(page.id);
      metas[page.id] = _clean(page.meta);
      objects[page.id] = {
        for (final shape in page.objects.values) shape.id: _clean(shape.json),
      };
    }
    for (final folder in assets.keys) {
      final prefix = 'files/${document.mainFileId}/$folder/';
      for (final path in document.entries.keys) {
        if (!path.startsWith(prefix)) continue;
        final json = document.jsonOf(path)!;
        // Each side handles for itself what the file keeps about deleted
        // components.
        assets[folder]![path.substring(
          prefix.length,
          path.length - 5,
        )] = _clean(json)
          ..removeWhere((key, _) => key == 'objects' || key == 'modifiedAt');
      }
    }
  }

  final List<String> pages = [];

  /// What plugins have stored with the file itself.
  final Json file = {};
  final Map<String, Json> metas = {};
  final Map<String, Map<String, Json>> objects = {};
  final Map<String, Map<String, Json>> assets = {
    'colors': {},
    'typographies': {},
    'components': {},
  };

  /// Without empty values and without what is only in the export.
  static Json _clean(Json json) => {
    for (final MapEntry(:key, :value) in json.entries)
      if (value != null &&
          !const ['pageId', 'index', 'options'].contains(key) &&
          !(value is Map && value.isEmpty))
        key: key == 'pluginData' ? _clean(asJson(value)!) : value,
  };

  void apply(List<Json> changes) {
    for (final change in changes) {
      final type = change['type'] as String;
      final id = change['id'] as String?;
      final page = change['pageId'] as String?;
      final shapes = objects[page];
      switch (type) {
        case 'add-page':
          pages.add(id!);
          metas[id] = {'id': id, 'name': change['name']};
          objects[id] = {
            kRootId: {
              ..._clean(
                blankPage(fileId: 'f', id: id, name: '', index: 0).root.json,
              ),
              'shapes': <Object?>[],
            },
          };
        case 'mod-page':
          final meta = metas[id]!;
          change.forEach((key, value) {
            if (key == 'type' || key == 'id') return;
            if (value == null) {
              meta.remove(key);
            } else {
              meta[key] = value;
            }
          });
        case 'mov-page':
          // `insert-at-index` counts before taking out.
          final index = change['index'] as int;
          final before = pages.take(index).where((p) => p != id).toList();
          final after = pages.skip(index).where((p) => p != id).toList();
          pages
            ..clear()
            ..addAll([...before, id!, ...after]);
        case 'del-page':
          pages.remove(id);
          metas.remove(id);
          objects.remove(id);
        case 'set-plugin-data':
          final object = change['objectId'] as String?;
          final target = switch (change['objectType']) {
            'shape' => shapes![object]!,
            'page' => metas[object]!,
            'color' => assets['colors']![object]!,
            'typography' => assets['typographies']![object]!,
            'component' => assets['components']![object]!,
            _ => file,
          };
          final all = {...?asJson(target['pluginData'])};
          final own = {...?asJson(all[change['namespace']])};
          if (change['value'] case final value?) {
            own[change['key'] as String] = value;
          } else {
            own.remove(change['key']);
          }
          all[change['namespace'] as String] = own;
          target['pluginData'] = _clean(all);
        case 'set-guide' || 'set-flow' || 'set-default-grid':
          final (key, name) = switch (type) {
            'set-guide' => ('guides', id!),
            'set-flow' => ('flows', id!),
            _ => ('defaultGrids', change['gridType'] as String),
          };
          final entries = {...?asJson(metas[page]![key])};
          entries.remove(name);
          if (change['params'] case final params?) entries[name] = params;
          metas[page]!.remove(key);
          if (entries.isNotEmpty) metas[page]![key] = entries;
        case 'add-obj':
          expect(shapes, contains(change['parentId']), reason: '$change');
          expect(shapes, contains(change['frameId']), reason: '$change');
          shapes![id!] = {
            ..._clean(asJson(change['obj'])!),
            'parentId': change['parentId'],
            'frameId': change['frameId'],
          };
          final parent = shapes[change['parentId']]!;
          final children = asStringList(parent['shapes']);
          if (id != change['parentId'] && !children.contains(id)) {
            parent['shapes'] = [...children, id];
          }
        case 'mod-obj':
          expect(shapes, contains(id));
          for (final operation in asJsonList(change['operations'])) {
            expect(operation['type'], 'assign');
            shapes![id]!.addAll(asJson(operation['value'])!);
          }
        case 'del-obj':
          expect(shapes, contains(id));
          final parent = shapes![shapes[id]!['parentId']];
          void remove(String id) {
            final shape = shapes.remove(id);
            asStringList(shape?['shapes']).forEach(remove);
          }

          remove(id!);
          parent?['shapes'] = [
            for (final child in asStringList(parent['shapes']))
              if (child != id) child,
          ];
        case 'add-color' || 'mod-color':
          final item = asJson(change['color'])!;
          assets['colors']![item['id'] as String] = _clean(item)
            ..remove('modifiedAt');
        case 'del-color':
          assets['colors']!.remove(id);
        case 'add-typography' || 'mod-typography':
          final item = asJson(change['typography'])!;
          assets['typographies']![item['id'] as String] = _clean(item)
            ..remove('modifiedAt');
        case 'del-typography':
          assets['typographies']!.remove(id);
        case 'add-component':
          assets['components']![id!] = _clean({...change}..remove('type'));
        case 'mod-component':
          final item = assets['components']![id]!;
          for (final key in const [
            'annotation',
            'variantId',
            'variantProperties',
          ]) {
            item.remove(key);
            if (change[key] case final value?) item[key] = value;
          }
          item
            ..['name'] = change['name']
            ..['path'] = change['path'];
        case 'del-component':
          final item = assets['components']![id]!;
          // The main component is saved in the process.
          expect(
            objects[item['mainInstancePage']],
            contains(item['mainInstanceId']),
          );
          item['deleted'] = true;
        case 'restore-component':
          final item = assets['components']![id]!;
          expect(objects[page], contains(item['mainInstanceId']));
          item
            ..remove('deleted')
            ..['mainInstancePage'] = page;
        case 'purge-component':
          assets['components']!.remove(id);
        default:
          fail('Unknown change $type');
      }
    }
  }

  void expectSame(_ServerFile other) {
    expect(pages, other.pages);
    expect(metas, other.metas);
    expect(file, other.file);
    for (final page in pages) {
      expect(objects[page]!.keys.toSet(), other.objects[page]!.keys.toSet());
      for (final MapEntry(key: id, value: shape) in objects[page]!.entries) {
        final expected = other.objects[page]![id]!;
        // Of the root, only what lies on the page counts.
        if (id == kRootId) {
          expect(shape['shapes'], expected['shapes'], reason: page);
        } else {
          expect(shape, expected, reason: id);
        }
      }
    }
    expect(assets, other.assets);
  }
}

int _cases = 0;

/// Stores a case as JSON if `SERVER_FAELLE` names a folder. With that,
/// `tool/penpot/check.clj` checks the same changes with Penpot's own code.
void _keep(PenpotDocument before, PenpotDocument after, List<Json> changes) {
  final folder = Platform.environment['SERVER_CASES'];
  if (folder == null) return;
  Json raw(PenpotDocument document) {
    List<Json> entries(String kind) => [
      for (final path in document.entries.keys)
        if (path.startsWith('files/${document.mainFileId}/$kind/'))
          document.jsonOf(path)!,
    ];
    return {
      'pages': [
        for (final page in document.pages)
          {
            'meta': page.meta,
            'shapes': [for (final shape in page.objects.values) shape.json],
          },
      ],
      for (final kind in const ['colors', 'typographies', 'components'])
        kind: entries(kind),
    };
  }

  final types = {for (final change in changes) change['type']}.join(' ');
  final number = '${_cases++}'.padLeft(2, '0');
  File('$folder/$number $types.json')
    ..createSync(recursive: true)
    ..writeAsStringSync(
      jsonEncode({
        'id': before.mainFileId,
        'changes': changes,
        'before': raw(before),
        'after': raw(after),
      }),
    );
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  final bytes = File('assets/demo.penpot').readAsBytesSync();

  late EditorController editor;
  late PenpotDocument start;
  setUp(() {
    start = PenpotPackage.decode(bytes);
    editor = EditorController()..open(start);
  });
  tearDown(() => editor.dispose());

  String idOf(String name) =>
      editor.page!.objects.values.firstWhere((s) => s.name == name).id;

  FileChanges since(PenpotDocument base) =>
      FileChanges.between(base, editor.document!, base.mainFileId);

  /// Saves everything since [base], checks that the same state arrives at the
  /// server, and returns the kinds of the changes.
  List<String> sent(PenpotDocument base) {
    final result = since(base);
    expect(result.blockers, isEmpty);
    // The way it goes over the wire.
    final changes = asJsonList(jsonDecode(jsonEncode(result.changes)));
    _keep(base, editor.document!, changes);
    _ServerFile(base)
      ..apply(changes)
      ..expectSame(_ServerFile(editor.document!));
    return [for (final change in changes) change['type'] as String];
  }

  Shape draw(EditorTool tool, Rect rect) {
    editor
      ..tool = tool
      ..beginDrawing(rect.topLeft)
      ..drawTo(rect.bottomRight)
      ..finishDrawing(dragged: true)
      ..stopTextEditing();
    return editor.selectedShapes.single;
  }

  group('Changes', () {
    test('nothing without a change, otherwise only the changed values', () {
      expect(since(start).changes, isEmpty);
      editor
        ..select([idOf('Star')])
        ..rename(editor.selectedShapes.single, 'Little star');
      expect(since(start).changes, [
        {
          'type': 'mod-obj',
          'id': idOf('Little star'),
          'pageId': editor.page!.id,
          'operations': [
            {
              'type': 'assign',
              'value': {'name': 'Little star'},
              'ignoreTouched': true,
              'ignoreGeometry': true,
            },
          ],
        },
      ]);
      editor.undo();
      expect(since(start).changes, isEmpty);
    });

    test('move, draw, duplicate and delete', () {
      editor
        ..select([idOf('Star')])
        ..moveSelectionBy(const Offset(12, 8));
      final board = draw(
        EditorTool.board,
        const Rect.fromLTWH(3000, 0, 400, 300),
      );
      final rect = draw(
        EditorTool.rect,
        const Rect.fromLTWH(3020, 20, 100, 80),
      );
      expect(rect.parentId, board.id);
      editor
        ..select([idOf('Mask')])
        ..duplicateSelection()
        ..select([idOf('Group 50 %')])
        ..deleteSelection();
      expect(sent(start), containsAll(['add-obj', 'mod-obj', 'del-obj']));
    });

    test('what was pulled out of something deleted stays', () {
      final a = idOf('A');
      editor
        ..select([a])
        ..relocateSelection(idOf('Strokes'), 0)
        ..select([idOf('Group 50 %')])
        ..deleteSelection();
      sent(start);
      expect(editor.page![a]!.parentId, idOf('Strokes'));

      final now = editor.document!;
      editor.select([idOf('Mask')]);
      expect(editor.ungroupSelection(), isNull);
      sent(now);
      editor.select([idOf('Star'), idOf('Corner radii')]);
      expect(editor.groupSelection(), isNull);
      sent(start);
      // And everything back.
      final late = editor.document!;
      while (editor.canUndo) {
        editor.undo();
      }
      sent(late);
    });

    test('dropped values replace the layer as a whole', () {
      editor
        ..select([idOf('Blurred')])
        ..updateSelected(
          'Remove blur',
          (shape) => shape.patched(const {}, remove: const {'blur'}),
        );
      expect(sent(start), ['add-obj']);
    });

    test('pages, guides and flows', () {
      editor
        ..setPageBackground('#112233')
        ..guides.create(const Offset(40, 40), vertical: true)
        ..guides.drop(keep: true)
        ..prototype.addFlow(idOf('Text'))
        ..duplicatePage(0);
      final copy = editor.document!.pages.firstWhere(
        (page) => start.pages.every((p) => p.id != page.id),
      );
      final index = editor.document!.pages.indexOf(copy);
      editor
        ..renamePage(index, 'Second version')
        ..movePage(index, 0);
      expect(
        sent(start),
        containsAll([
          'add-page',
          'mod-page',
          'mov-page',
          'set-guide',
          'set-flow',
        ]),
      );
      final now = editor.document!;
      editor
        ..deletePage(1)
        ..addPage();
      expect(sent(now), containsAll(['del-page', 'add-page']));
      sent(start);
    });

    test('colors, typographies and components', () {
      final assets = editor.assets;
      assets
        ..addColor({'color': '#FF0000', 'opacity': 1}, name: 'Red')
        ..addTypography(name: 'Body text');
      editor.select([idOf('Strokes')]);
      expect(editor.createComponentFromSelection(), isNull);
      final main = editor.selection.single;
      final item = editor.library.components.single;
      expect(editor.insertComponent(item, visible: _visible), isNull);
      expect(
        sent(start),
        containsAll(['add-color', 'add-typography', 'add-component']),
      );

      final now = editor.document!;
      assets.rename(
        AssetKind.colors,
        assets.of(AssetKind.colors).single,
        'Brand / Red',
      );
      editor
        ..renameComponent(editor.library.components.single, 'Cards / Stroke')
        ..annotations.write(editor.page![main]!, 'Only for cards');
      expect(sent(now), containsAll(['mod-color', 'mod-component']));

      final named = editor.document!;
      assets.delete(AssetKind.colors, assets.of(AssetKind.colors));
      editor
        ..select([main])
        ..deleteSelection();
      final types = sent(named);
      expect(types, containsAll(['del-color', 'del-component', 'del-obj']));
      expect(
        types.indexOf('del-component'),
        lessThan(types.indexOf('del-obj')),
      );

      final gone = editor.document!;
      editor.undo();
      expect(sent(gone), contains('restore-component'));
    });

    test('data of plugins', () {
      final board = idOf('Strokes');
      addOneOfEach(editor, board);
      keepPluginData(editor, board, 'one');
      expect(sent(start), contains('set-plugin-data'));

      final now = editor.document!;
      keepPluginData(editor, board, 'two');
      // Two values on file, page, layer and the three entries.
      expect(sent(now), List.filled(12, 'set-plugin-data'));

      final second = editor.document!;
      keepPluginData(editor, board, null);
      editor.assets.rename(
        AssetKind.colors,
        editor.assets.of(AssetKind.colors).single,
        'Brand / Red',
      );
      expect(sent(second), contains('mod-color'));
    });

    test('layouts, shapes, texts and links', () {
      final board = idOf('Strokes');
      editor
        ..select([board])
        ..toggleLayout();
      expect(editor.page![board]!.isFlex, isTrue);
      sent(start);
      final flex = editor.document!;
      editor
        ..toggleLayout()
        ..select([idOf('Text')])
        ..toggleLayout(LayoutKind.grid);
      expect(editor.page![board]!.hasLayout, isFalse);
      sent(flex);

      final laid = editor.document!;
      editor.select([idOf('A'), idOf('B')]);
      expect(editor.combineSelection(BoolKind.union), isNull);
      final joined = editor.selection.single;
      editor
        ..setText(idOf('Title'), 'New Title')
        ..prototype.add(idOf('Star'), destination: board);
      sent(laid);

      final combined = editor.document!;
      editor.select([joined]);
      expect(editor.flattenSelection(), isNull);
      sent(combined);
      sent(start);
    });

    test('copies and variants', () {
      editor.select([idOf('Strokes')]);
      expect(editor.createComponentFromSelection(), isNull);
      final main = editor.selection.single;
      expect(
        editor.insertComponent(
          editor.library.components.single,
          visible: _visible,
        ),
        isNull,
      );
      final copy = editor.selection.single;
      sent(start);

      // A copy that deviates, then the main component changes.
      final placed = editor.document!;
      final part = editor.page![copy]!.children.first;
      editor
        ..select([part])
        ..setAllHidden([editor.page![part]!], true)
        ..select([main])
        ..renameComponent(editor.library.components.single, 'Stroke')
        ..updateSelected('Opacity', (shape) => shape.patched({'opacity': 0.5}));
      sent(placed);

      final plain = editor.document!;
      editor
        ..select([main])
        ..variants.create();
      expect(editor.library.components.length, greaterThan(1));
      sent(plain);

      final varied = editor.document!;
      editor
        ..select([copy])
        ..detachSelection();
      sent(varied);
      sent(start);
    });
  });

  group('Saving', () {
    late List<(String, Object?)> asks;
    late Map<String, HttpAnswer> answers;
    late RemoteDocument remote;

    HttpAnswer json(Object? value, [int status = 200]) =>
        HttpAnswer(status, utf8.encode(jsonEncode(value)));

    void stored({required int revn, int vern = 0}) =>
        answers['get-project-files'] = json([
          {'id': 'other', 'revn': 90, 'vern': 9},
          {'id': start.mainFileId, 'name': 'Demo', 'revn': revn, 'vern': vern},
        ]);

    setUp(() {
      asks = [];
      answers = {
        'create-file-snapshot': json({}),
        'rename-file': json({}),
        'update-file': json({'revn': 1, 'lagged': <Object>[]}),
      };
      stored(revn: 1);
      final client = PenpotClient(
        server: PenpotClient.parseServer('penpot.example'),
        token: 'secret',
        send: (ask) async {
          final command = ask.uri.pathSegments.last;
          final isForm = ask.headers['content-type']!.startsWith('multipart');
          asks.add((
            command,
            isForm
                ? latin1.decode(ask.body!)
                : jsonDecode(utf8.decode(ask.body!)),
          ));
          return answers[command] ?? json({}, 404);
        },
      );
      remote = RemoteDocument(
        client: client,
        file: RemoteFile(
          id: start.mainFileId,
          name: 'Demo',
          projectId: 'p1',
          teamId: 't1',
          modified: null,
          // The list was already outdated when loading, the package counts.
          revision: (revn: 0, vern: 0),
        ),
        document: start,
      );
    });

    List<String> commands() => [for (final (command, _) in asks) command];
    void change(String name) => editor
      ..select([idOf('Star')])
      ..rename(editor.selectedShapes.single, name)
      ..rename(editor.selectedShapes.single, 'Star')
      ..moveSelectionBy(const Offset(5, 0));

    test(
      'creates a version before the first time and keeps counting',
      () async {
        expect(remote.differs(start), isFalse);
        await remote.save(start);
        expect(asks, isEmpty);

        change('a');
        expect(remote.differs(editor.document!), isTrue);
        await remote.save(editor.document!);
        expect(commands(), [
          'get-project-files',
          'create-file-snapshot',
          'update-file',
        ]);
        final body = asJson(asks.last.$2)!;
        expect(body['id'], start.mainFileId);
        expect((body['revn'], body['vern']), (1, 0));
        expect(asJsonList(body['changes']).single['type'], 'mod-obj');
        expect(remote.differs(editor.document!), isFalse);

        asks.clear();
        change('b');
        stored(revn: 2);
        answers['update-file'] = json({
          'revn': 2,
          'lagged': [
            {'sessionId': body['sessionId'], 'revn': 3},
          ],
        });
        await remote.save(editor.document!);
        expect(commands(), ['get-project-files', 'update-file']);
        expect(asJson(asks.last.$2)!['revn'], 2);
        expect(remote.isStale, isFalse);
      },
    );

    test('a different state on the server stays untouched', () async {
      change('a');
      for (final (revn, vern) in [(2, 0), (1, 7)]) {
        stored(revn: revn, vern: vern);
        await expectLater(
          remote.save(editor.document!),
          throwsA(isA<RemoteConflict>()),
        );
      }
      expect(commands(), everyElement('get-project-files'));

      stored(revn: 1);
      answers['update-file'] = json({
        'type': 'validation',
        'code': 'vern-conflict',
        'hint': 'A different version has been restored for the file.',
      }, 400);
      await expectLater(
        remote.save(editor.document!),
        throwsA(isA<RemoteConflict>()),
      );
      answers['update-file'] = json({
        'type': 'validation',
        'code': 'referential-integrity',
      }, 400);
      await expectLater(
        remote.save(editor.document!),
        throwsA(isA<RemoteRejection>()),
      );
      expect(remote.differs(editor.document!), isTrue);
    });

    test('notices when someone else saves at the same moment', () async {
      change('a');
      answers['update-file'] = json({
        'revn': 2,
        'lagged': [
          {'sessionId': 'someone', 'revn': 2},
        ],
      });
      await remote.save(editor.document!);
      expect(remote.isStale, isTrue);
      change('b');
      stored(revn: 3);
      await expectLater(
        remote.save(editor.document!),
        throwsA(isA<RemoteConflict>()),
      );
    });

    test('uploads new images once and takes their identifier', () async {
      const given = 'aaaaaaaa-1111-4222-8333-bbbbbbbbbbbb';
      answers['upload-file-media-object'] = json({'id': given});
      final image = ImageAsset(
        name: 'Photo',
        bytes: Uint8List.fromList([137, 80, 78, 71, 1, 2, 3]),
        mimeType: 'image/png',
        width: 40,
        height: 30,
      );
      editor.insertImages([image], const Offset(4000, 0));
      final local = asJsonList(
        editor.selectedShapes.single.json['fills'],
      ).single;
      await remote.save(editor.document!);
      expect(commands(), [
        'get-project-files',
        'create-file-snapshot',
        'upload-file-media-object',
        'update-file',
      ]);
      final form = '${asks[2].$2}';
      expect(form, contains('name="file-id"\r\n'));
      expect(form, contains(start.mainFileId));
      expect(form, contains('name="content"; filename="image.png"'));
      expect(form, contains('Content-Type: image/png'));
      final localId = asJson(local['fillImage'])!['id'];
      expect(localId, isNot(given));
      expect(jsonEncode(asks.last.$2), contains(given));
      expect(jsonEncode(asks.last.$2), isNot(contains(localId as String)));

      asks.clear();
      stored(revn: 2);
      editor.duplicateSelection();
      await remote.save(editor.document!);
      expect(commands(), ['get-project-files', 'update-file']);
      expect(jsonEncode(asks.last.$2), contains(given));
      expect(jsonEncode(asks.last.$2), isNot(contains(localId)));
    });

    test('a new name uses a command of its own', () async {
      editor.renameDocument('New Name');
      await remote.save(editor.document!);
      expect(commands(), [
        'get-project-files',
        'create-file-snapshot',
        'rename-file',
      ]);
      expect(asJson(asks.last.$2), {
        'id': start.mainFileId,
        'name': 'New Name',
      });
      expect(remote.differs(editor.document!), isFalse);
    });
  });
}
