import 'dart:convert';
import 'dart:io';
import 'dart:ui';

import 'package:flutter_test/flutter_test.dart';
import 'package:punktir/editor/editor_controller.dart';
import 'package:punktir/editor/text_edit.dart';
import 'package:punktir/format/json_utils.dart';
import 'package:punktir/format/penpot_package.dart';
import 'package:punktir/mcp/editor_tools.dart';
import 'package:punktir/mcp/gate.dart';
import 'package:punktir/mcp/protocol.dart';
import 'package:punktir/model/shape.dart';
import 'package:punktir/model/svg_path.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  group('Access', () {
    const gate = McpGate(token: 'secret');
    const good = {
      'host': '127.0.0.1:41414',
      'authorization': 'Bearer secret',
      'content-type': 'application/json',
    };

    int? status(
      Map<String, String> headers, {
      String method = 'POST',
      String path = '/mcp',
    }) => gate
        .check(method: method, path: path, port: 41414, headers: headers)
        ?.status;

    test('only lets requests with a key through', () {
      expect(status(good), isNull);
      expect(status({...good}..remove('authorization')), 401);
      expect(status({...good, 'authorization': 'Bearer geheiM'}), 401);
      expect(status({...good, 'authorization': 'Bearer secret2'}), 401);
    });

    test('turns away foreign web pages', () {
      expect(status({...good, 'origin': 'https://example.com'}), 403);
      expect(status({...good, 'origin': 'null'}), 403);
      expect(status({...good, 'origin': 'http://localhost:3000'}), isNull);
      // A foreign name that points to 127.0.0.1.
      expect(status({...good, 'host': 'example.com:41414'}), 403);
      expect(status({...good}..remove('host')), 403);
    });

    test('only accepts JSON by POST', () {
      expect(status(good, method: 'GET'), 405);
      expect(status(good, path: '/'), 404);
      expect(status({...good, 'content-type': 'text/plain'}), 415);
    });
  });

  group('Protocol', () {
    late McpProtocol protocol;

    setUp(() {
      protocol = McpProtocol(
        serverName: 'Test',
        serverVersion: '1',
        instructions: 'Hint',
        tools: () => [
          McpTool(
            name: 'echo',
            title: 'Echo',
            description: 'Returns',
            properties: const {
              'text': {'type': 'string'},
            },
            required: const ['text'],
            readOnly: true,
            run: (args) async => [textContent('${args['text']}')],
          ),
          McpTool(
            name: 'fail',
            title: 'Error',
            description: 'Fails',
            properties: const {},
            run: (_) async => throw const ToolError('Not like this.'),
          ),
        ],
      );
    });

    const version = 'io.modelcontextprotocol/protocolVersion';
    const abilities = 'io.modelcontextprotocol/clientCapabilities';

    Future<McpReply> legacy(String method, [Json params = const {}]) =>
        protocol.handle(
          const {},
          jsonEncode({
            'jsonrpc': '2.0',
            'id': 1,
            'method': method,
            'params': params,
          }),
        );

    Future<McpReply> modern(
      String method, {
      Json params = const {},
      Map<String, String> headers = const {},
    }) => protocol.handle(
      {
        'mcp-protocol-version': McpProtocol.modern,
        'mcp-method': method,
        ...headers,
      },
      jsonEncode({
        'jsonrpc': '2.0',
        'id': 'a',
        'method': method,
        'params': {
          ...params,
          '_meta': {
            version: McpProtocol.modern,
            abilities: <String, dynamic>{},
          },
        },
      }),
    );

    Json resultOf(McpReply reply) => asJson(asJson(reply.body)!['result'])!;
    Object? codeOf(McpReply reply) =>
        asJson(asJson(reply.body)!['error'])!['code'];

    test('negotiates the version with older clients', () async {
      final known = resultOf(
        await legacy('initialize', {'protocolVersion': '2025-06-18'}),
      );
      expect(known['protocolVersion'], '2025-06-18');
      final unknown = resultOf(
        await legacy('initialize', {'protocolVersion': '1999-01-01'}),
      );
      expect(unknown['protocolVersion'], McpProtocol.legacy.first);
      expect(unknown['instructions'], 'Hint');
    });

    test('answers notifications without content', () async {
      final reply = await protocol.handle(
        const {},
        jsonEncode({'jsonrpc': '2.0', 'method': 'notifications/initialized'}),
      );
      expect(reply.status, 202);
      expect(reply.body, isNull);
    });

    test('calls tools, old and new way', () async {
      const call = {
        'name': 'echo',
        'arguments': {'text': 'Hello'},
      };
      for (final reply in [
        await legacy('tools/call', call),
        await modern('tools/call', params: call, headers: {'mcp-name': 'echo'}),
      ]) {
        expect(reply.status, 200);
        expect(asJsonList(resultOf(reply)['content']).single['text'], 'Hello');
      }
    });

    test('reports errors to the model instead of the protocol', () async {
      final failed = resultOf(await legacy('tools/call', {'name': 'fail'}));
      expect(failed['isError'], isTrue);
      expect(asJsonList(failed['content']).single['text'], 'Not like this.');
      final missing = resultOf(
        await legacy('tools/call', {
          'name': 'echo',
          'arguments': <String, dynamic>{},
        }),
      );
      expect(missing['isError'], isTrue);
      final unknown = resultOf(
        await legacy('tools/call', {
          'name': 'echo',
          'arguments': {'text': 'a', 'txt': 'b'},
        }),
      );
      expect(unknown['isError'], isTrue);
    });

    test('demands matching headers', () async {
      final reply = await modern(
        'tools/call',
        params: {
          'name': 'echo',
          'arguments': {'text': 'a'},
        },
        headers: {'mcp-name': 'fail'},
      );
      expect(reply.status, 400);
      expect(codeOf(reply), -32020);
      expect(
        codeOf(await modern('tools/list', headers: {'mcp-method': 'ping'})),
        -32020,
      );
      expect(
        codeOf(
          await modern(
            'tools/list',
            headers: {'mcp-protocol-version': '2027-01-01'},
          ),
        ),
        -32020,
      );
    });

    test('rejects what cannot be read', () async {
      expect(codeOf(await protocol.handle(const {}, '{')), -32700);
      expect(codeOf(await protocol.handle(const {}, '[]')), -32600);
      expect(codeOf(await legacy('does/not/exist')), -32601);
    });
  });

  group('Tools', () {
    late EditorController editor;
    late EditorTools tools;
    late List<String> notices;

    setUp(() {
      editor = EditorController()
        ..open(
          PenpotPackage.decode(File('assets/demo.penpot').readAsBytesSync()),
        );
      notices = [];
      tools = EditorTools(
        editor,
        render: (page, area, {shapeId, required scale}) async => [
          area.width.round() & 0xFF,
          (scale * 100).round(),
        ],
        onChange: notices.add,
      );
    });

    Future<String> call(String name, Json args) async {
      final content = await tools.tools
          .firstWhere((t) => t.name == name)
          .run(args);
      return content.map((c) => '${c['text'] ?? c['data']}').join('\n');
    }

    Shape selected() => editor.selectedShapes.single;

    Future<Shape> create(Json spec, {String? parent}) async {
      await call('create_shapes', {
        'parent': ?parent,
        'shapes': [spec],
      });
      return selected();
    }

    test('create a tree with a layout in one step', () async {
      final before = editor.page;
      final card = await create({
        'type': 'board',
        'name': 'Card',
        'x': 2000,
        'y': 0,
        'width': 300,
        'layout': {
          'type': 'flex',
          'direction': 'column',
          'gap': 10,
          'padding': 20,
        },
        'sizing': {'height': 'hug'},
        'children': [
          {
            'type': 'rect',
            'name': 'upper',
            'height': 40,
            'sizing': {'width': 'fill'},
          },
          {'type': 'ellipse', 'name': 'lower', 'width': 30, 'height': 30},
        ],
      });
      final page = editor.page!;
      expect(card.bounds, const Rect.fromLTWH(2000, 0, 300, 120));
      final byName = {
        for (final id in card.children) page[id]!.name: page[id]!.bounds,
      };
      expect(byName['upper'], const Rect.fromLTWH(2020, 20, 260, 40));
      expect(byName['lower'], const Rect.fromLTWH(2020, 70, 30, 30));
      expect(notices, ['AI: Create Card']);

      await call('undo', const {});
      expect(editor.page!.objects.length, before!.objects.length);
      expect(editor.canUndo, isFalse);
    });

    test('leave nothing half done after an error', () async {
      final before = editor.page!;
      await expectLater(
        call('create_shapes', {
          'shapes': [
            {'type': 'rect', 'name': 'good'},
            {
              'type': 'rect',
              'fills': ['red'],
            },
          ],
        }),
        throwsA(isA<ToolError>()),
      );
      expect(editor.page!.objects.length, before.objects.length);
      expect(editor.canUndo, isFalse);
      expect(notices, isEmpty);
    });

    test('only change what is named', () async {
      final box = await create({
        'type': 'rect',
        'name': 'Box',
        'x': 2000,
        'width': 50,
        'height': 60,
        'fills': ['#ff0000'],
      });
      await call('update_shapes', {
        'shapes': [
          {'id': box.id, 'width': 80, 'opacity': 0.5},
        ],
      });
      final after = editor.page![box.id]!;
      expect(after.bounds.size, const Size(80, 60));
      expect(after.opacity, 0.5);
      expect(after.name, 'Box');
      expect(asJsonList(after.json['fills']).single['fillColor'], '#ff0000');
    });

    test('respect locked layers', () async {
      final board = await create({
        'type': 'board',
        'name': 'close',
        'x': 2000,
        'locked': true,
      });
      await expectLater(
        create({'type': 'rect'}, parent: board.id),
        throwsA(
          isA<ToolError>().having(
            (e) => e.message,
            'message',
            contains('locked'),
          ),
        ),
      );
    });

    test('draw the requested area and limit the size', () async {
      final wide = await create({
        'type': 'rect',
        'x': 2000,
        'width': 3200,
        'height': 100,
      });
      final data = base64Decode(await call('render', {'id': wide.id}));
      // Width and scale, 3200 only fits half into 1600.
      expect(data, [3200 & 0xFF, 50]);
    });

    test(
      'combine shapes and recalculate when a part changes',
      () async {
        final base = await create({
          'type': 'rect',
          'x': 2000,
          'width': 100,
          'height': 100,
        });
        final hole = await create({
          'type': 'ellipse',
          'x': 2050,
          'width': 100,
          'height': 100,
        });
        await call('combine_shapes', {
          'ids': [base.id, hole.id],
          'operation': 'difference',
        });
        final combined = selected();
        expect(combined.type, ShapeType.boolean);
        expect(combined.children, [base.id, hole.id]);
        expect(
          combined.pathData!.toPath().contains(const Offset(2090, 50)),
          isFalse,
        );
        await call('update_shapes', {
          'shapes': [
            {'id': hole.id, 'x': 2080},
          ],
        });
        final path = editor.page![combined.id]!.pathData!.toPath();
        expect(path.contains(const Offset(2075, 50)), isTrue);
        expect(path.contains(const Offset(2090, 50)), isFalse);
        await call('update_shapes', {
          'shapes': [
            {
              'id': combined.id,
              'strokes': [
                {'color': '#ff0000', 'width': 4, 'alignment': 'outer'},
              ],
            },
          ],
        });
        await call('combine_shapes', {
          'ids': [combined.id],
          'operation': 'outline_strokes',
        });
        expect(selected().type, ShapeType.path);
        expect(selected().rawFills.single['fillColor'], '#ff0000');
        expect(editor.page![combined.id]!.strokes, isEmpty);
        await expectLater(
          create({'type': 'board', 'name': 'no'}, parent: combined.id),
          throwsA(isA<ToolError>()),
        );
      },
    );

    test('create components, insert copies and detach them', () async {
      final board = await create({
        'type': 'board',
        'x': 2000,
        'width': 100,
        'height': 50,
      });
      await call('component', {
        'ids': [board.id],
        'action': 'create',
        'name': 'Button / Small',
      });
      final main = editor.page![board.id]!;
      expect(main.isMainComponent, isTrue);
      expect(
        await call('get_library', {'kind': 'components'}),
        contains('Small'),
      );
      final copy = await create({
        'type': 'component',
        'componentId': main.json['componentId'],
        'x': 2200,
      });
      expect(copy.json['shapeRef'], main.id);
      await call('update_shapes', {
        'shapes': [
          {'id': main.id, 'width': 140},
        ],
      });
      expect(editor.page![copy.id]!.selrect.width, 140);
      await call('component', {
        'ids': [copy.id],
        'action': 'detach',
      });
      expect(editor.page![copy.id]!.isCopy, isFalse);
    });

    test(
      'changes go to the main component, and it comes back',
      () async {
        final board = await create({
          'type': 'board',
          'name': 'Button',
          'x': 0,
          'y': 0,
          'width': 100,
          'height': 40,
        });
        await call('component', {
          'ids': [board.id],
          'action': 'create',
        });
        final copy = await create({
          'type': 'component',
          'componentId': '${editor.page![board.id]!.json['componentId']}',
          'x': 0,
          'y': 300,
        });
        await call('update_shapes', {
          'shapes': [
            {'id': copy.id, 'opacity': 0.5},
          ],
        });
        await call('component', {
          'ids': [copy.id],
          'action': 'update_main',
        });
        expect(editor.page![board.id]!.opacity, 0.5);
        await call('delete_shapes', {
          'ids': [board.id],
        });
        expect(editor.page![board.id], isNull);
        await call('component', {
          'ids': [copy.id],
          'action': 'restore_main',
        });
        expect(editor.page![board.id]!.isMainComponent, isTrue);
      },
    );

    test('copies can be swapped', () async {
      final ids = <String>[];
      for (final name in ['A', 'B']) {
        final board = await create({
          'type': 'board',
          'name': name,
          'x': ids.length * 200,
          'y': 0,
          'width': 100,
          'height': 100,
        });
        await call('component', {
          'ids': [board.id],
          'action': 'create',
        });
        ids.add('${editor.page![board.id]!.json['componentId']}');
      }
      final copy = await create({
        'type': 'component',
        'componentId': ids.first,
        'x': 0,
        'y': 300,
      });
      await call('component', {
        'ids': [copy.id],
        'action': 'swap',
        'componentId': ids.last,
      });
      expect(editor.page![copy.id]!.json['componentId'], ids.last);
      await expectLater(
        call('component', {
          'ids': [copy.id],
          'action': 'swap',
          'componentId': 'does not exist',
        }),
        throwsA(isA<ToolError>()),
      );
    });

    test('write annotations on components', () async {
      final board = await create({
        'type': 'board',
        'x': 2600,
        'width': 100,
        'height': 50,
      });
      Future<Object?> annotate(Object? text) => call('component', {
        'ids': [board.id],
        'action': 'annotate',
        'annotation': ?text,
      });
      await expectLater(annotate('too early'), throwsA(isA<ToolError>()));
      await call('component', {
        'ids': [board.id],
        'action': 'create',
      });
      await annotate('For short hints');
      final shapes = await call('get_shapes', {
        'ids': [board.id],
      });
      expect(shapes, contains('For short hints'));
      await expectLater(annotate(null), throwsA(isA<ToolError>()));
      await expectLater(annotate('x' * 301), throwsA(isA<ToolError>()));
      await annotate('');
      expect(editor.annotations.of(editor.page![board.id]!), isNull);
    });

    test('create variants, name them and switch copies', () async {
      final board = await create({
        'type': 'board',
        'x': 2000,
        'width': 100,
        'height': 50,
      });
      Future<Object?> component(Json args) => call('component', args);
      await component({
        'ids': [board.id],
        'action': 'create',
        'name': 'Button',
      });
      await component({
        'ids': [board.id],
        'action': 'create_variants',
      });
      final second = editor.selection.single;
      for (final (id, size) in [(board.id, 'small'), (second, 'large')]) {
        await component({
          'ids': [id],
          'action': 'set_variant',
          'properties': {'Property 1': size, 'Active': 'no'},
        });
      }
      await call('update_shapes', {
        'shapes': [
          {'id': second, 'width': 200},
        ],
      });
      expect(
        await call('get_library', {'kind': 'components'}),
        allOf(contains('large'), contains('Active')),
      );
      final copy = await create({
        'type': 'component',
        'componentId': editor.page![board.id]!.json['componentId'],
        'x': 3000,
      });
      await component({
        'ids': [copy.id],
        'action': 'set_variant',
        'properties': {'Property 1': 'large'},
      });
      expect(editor.page![copy.id]!.json['shapeRef'], second);
      expect(editor.page![copy.id]!.selrect.width, 200);
      await expectLater(
        component({
          'ids': [copy.id],
          'action': 'set_variant',
          'properties': {'Property 1': 'huge'},
        }),
        throwsA(isA<ToolError>()),
      );
    });

    test('create colors and typographies and use them', () async {
      Future<Json> library(Json args) async =>
          asJson(jsonDecode(await call('library_item', args)))!;
      final color = await library({
        'action': 'create',
        'kind': 'color',
        'name': 'Brand / Blue',
        'value': '#112233',
      });
      expect(color['name'], 'Brand / Blue');
      final style = await library({
        'action': 'create',
        'kind': 'typography',
        'name': 'Head',
        'value': {'fontFamily': 'Work Sans', 'fontSize': 32, 'fontWeight': 700},
      });
      final title = await create({
        'type': 'text',
        'x': 2000,
        'text': 'Title',
        'typography': style['id'],
        'fills': [
          {'libraryColor': color['id']},
        ],
      });
      Json attrs() =>
          commonTextAttrs([asJson(editor.page![title.id]!.json['content'])!]);
      expect(attrs()['fontSize'], 32);
      expect(attrs()['fontWeight'], '700');
      expect(attrs()['typographyRefId'], style['id']);
      await library({
        'action': 'update',
        'kind': 'typography',
        'id': style['id'],
        'value': {'fontSize': 40},
      });
      expect(attrs()['fontSize'], 40);
      expect(attrs()['fontWeight'], '700');
      await library({
        'action': 'update',
        'kind': 'color',
        'id': color['id'],
        'value': '#445566',
      });
      expect(
        jsonEncode(editor.page![title.id]!.json['content']),
        contains('#445566'),
      );
      // A size of its own detaches the text from the typography.
      await call('update_shapes', {
        'shapes': [
          {'id': title.id, 'fontSize': 12},
        ],
      });
      expect(attrs()['typographyRefId'], isNull);
      await call('library_item', {
        'action': 'delete',
        'kind': 'color',
        'id': color['id'],
      });
      expect(editor.library.colors, isEmpty);
    });

    test('create tokens, attach them and change them', () async {
      final box = await create({'type': 'rect', 'x': 2000, 'width': 40});
      Future<Object?> token(Json args) => call('design_token', args);
      await token({
        'action': 'save',
        'set': 'Brand',
        'name': 'brand',
        'type': 'color',
        'value': '#112233',
      });
      await token({
        'action': 'save',
        'name': 'space',
        'type': 'dimension',
        'value': 12,
      });
      await token({
        'action': 'apply',
        'name': 'brand',
        'ids': [box.id],
      });
      await token({
        'action': 'apply',
        'name': 'space',
        'target': 'width',
        'ids': [box.id],
      });
      Shape now() => editor.page![box.id]!;
      expect(now().rawFills.first['fillColor'], '#112233');
      expect(now().selrect.width, 12);
      expect(
        await token({'action': 'save', 'name': 'space', 'value': '{brand}'}),
        contains('ERROR'),
      );
      expect(now().selrect.width, 12);
      expect(
        await token({
          'action': 'save',
          'name': 'space',
          'newName': 'gap',
          'value': '4 * 5',
        }),
        contains('Applied to 1 shapes'),
      );
      expect(now().selrect.width, 20);
      expect(
        await call('get_library', {'kind': 'tokens'}),
        contains('Brand/gap = "4 * 5" (dimension) → 20'),
      );
      await token({
        'action': 'release',
        'name': 'gap',
        'ids': [box.id],
      });
      expect(now().json['appliedTokens'], {'fill': 'brand'});
      expect(
        await token({'action': 'disable', 'set': 'Brand'}),
        contains('none'),
      );
      await expectLater(
        token({
          'action': 'apply',
          'name': 'brand',
          'ids': [box.id],
        }),
        throwsA(isA<ToolError>()),
      );
    });

    test('read and set paths from their top left corner', () async {
      final path = await create({
        'type': 'path',
        'x': 2000,
        'y': 10,
        'd': 'M0 0L40 0L40 30Z',
      });
      final read = asJsonList(
        jsonDecode(
          await call('get_shapes', {
            'ids': [path.id],
          }),
        ),
      );
      expect(
        parseSvgPath('${read.single['d']}').bounds,
        const Rect.fromLTWH(0, 0, 40, 30),
      );
      await call('update_shapes', {
        'shapes': [
          {'id': path.id, 'd': 'M0 0H80V30Z'},
        ],
      });
      expect(
        editor.page![path.id]!.bounds,
        const Rect.fromLTWH(2000, 10, 80, 30),
      );
    });

    test('know strokes per side and lists', () async {
      Future<Json> read(Shape shape) async => asJsonList(
        jsonDecode(
          await call('get_shapes', {
            'ids': [shape.id],
          }),
        ),
      ).single;
      final box = await create({
        'type': 'rect',
        'x': 2000,
        'strokes': [
          {
            'color': '#112233',
            'width': {'bottom': 4},
            'style': 'dashed',
            'dash': 6,
          },
        ],
      });
      expect(box.strokes.single.sides, [0, 0, 4, 0]);
      final stroke = asJsonList((await read(box))['strokes']).single;
      expect(stroke['width'], {'top': 0, 'right': 0, 'bottom': 4, 'left': 0});
      expect(stroke['dash'], 6);
      expect(stroke.containsKey('gap'), isFalse);

      final list = await create({
        'type': 'text',
        'text': 'one\ntwo',
        'list': 'disc',
        'x': 2200,
      });
      expect(list.text.paragraphs.map((p) => p.isListItem), [true, true]);
      expect((await read(list))['list'], 'disc');
    });

    test('link boards to a prototype', () async {
      Future<Json> read(Shape shape) async => asJsonList(
        jsonDecode(
          await call('get_shapes', {
            'ids': [shape.id],
          }),
        ),
      ).single;
      Future<Shape> board(String name, double x) => create({
        'type': 'board',
        'name': name,
        'x': x,
        'children': [
          {'type': 'rect', 'name': 'Button in $name', 'width': 20, 'height': 20},
        ],
      });
      final from = await board('Start', 2000);
      final to = await board('Destination', 2200);
      final button = editor.page![from.children.single]!;
      final interactions = [
        {
          'on': 'click',
          'action': 'navigate',
          'to': to.id,
          'animation': {
            'type': 'slide',
            'duration': 200,
            'easing': 'ease-out',
            'direction': 'left',
          },
        },
        {
          'on': 'mouse-enter',
          'action': 'open-overlay',
          'to': to.id,
          'position': {'x': 5, 'y': 6},
          'relativeTo': button.id,
          'closeOnClickOutside': true,
        },
        {'on': 'click', 'action': 'open-url', 'url': 'https://penpot.app'},
      ];
      await call('update_shapes', {
        'shapes': [
          {'id': button.id, 'interactions': interactions},
          {'id': from.id, 'flow': 'Login'},
        ],
      });
      expect((await read(button))['interactions'], interactions);
      expect((await read(from))['flow'], 'Login');

      for (final bad in [
        {'action': 'navigate'},
        {'to': button.id},
        {'on': 'after-delay', 'to': to.id},
        {'url': 'javascript:alert(1)'},
      ]) {
        final before = editor.page;
        await expectLater(
          call('update_shapes', {
            'shapes': [
              {
                'id': button.id,
                'interactions': [bad],
              },
            ],
          }),
          throwsA(isA<ToolError>()),
          reason: '$bad',
        );
        expect(identical(editor.page, before), isTrue);
      }
    });

    test('output code for rebuilding', () async {
      final board = await create({
        'type': 'board',
        'name': 'Card',
        'x': 2000,
        'width': 200,
        'height': 100,
        'fills': ['#abcdef'],
      });
      Future<String> code(String format) => call('get_code', {
        'ids': [board.id],
        'format': format,
      });
      expect(await code('css'), contains('background: #abcdef;'));
      expect(await code('html'), contains('<div class="card-'));
      expect(await code('svg'), startsWith('<svg '));
      expect(await code('page'), startsWith('<!DOCTYPE html>'));
      await expectLater(code('pdf'), throwsA(isA<ToolError>()));
    });

    test('insert SVG as shapes into a board', () async {
      final board = await create({
        'type': 'board',
        'x': 2000,
        'y': 100,
        'width': 200,
        'height': 200,
      });
      final before = editor.page;
      final answer = await call('insert_svg', {
        'svg':
            '<svg viewBox="0 0 24 24"><path id="leaf" d="M4 4H20V20Z" '
            'fill="#ff0000"/><text x="2" y="16" font-family="Does not exist" '
            'font-size="8">A</text></svg>',
        'parent': board.id,
        'x': 10,
        'y': 20,
        'name': 'Icon',
      });
      expect(answer, contains('leaf'));
      expect(answer, contains('Not imported: font “Does not exist”'));
      final icon = selected();
      expect(icon.name, 'Icon');
      expect(icon.parentId, board.id);
      expect(icon.selrect, const Rect.fromLTWH(2010, 120, 24, 24));
      editor.undo();
      expect(identical(editor.page, before), isTrue);
      await expectLater(
        call('insert_svg', {'svg': 'no svg'}),
        throwsA(isA<ToolError>()),
      );
    });

    test('find layers by name and text', () async {
      await create({
        'type': 'text',
        'name': 'Title',
        'text': 'Handicraft',
        'x': 2000,
      });
      expect(await call('find_shapes', {'query': 'handi'}), contains('Title'));
      expect(
        await call('find_shapes', {'query': 'does not exist'}),
        'Nothing found.',
      );
    });
  });
}
