import 'dart:convert';
import 'dart:math' as math;
import 'dart:ui';

import 'package:flutter/widgets.dart' show StringCharacters;

import '../editor/annotations.dart';
import '../editor/arrange.dart';
import '../editor/duplicate.dart';
import '../editor/editor_controller.dart';
import '../editor/fonts.dart';
import '../editor/grid_cells.dart';
import '../editor/layout_edit.dart';
import '../editor/library_editor.dart';
import '../editor/paint_edit.dart';
import '../editor/palette.dart';
import '../editor/reflow.dart';
import '../editor/shape_factory.dart';
import '../editor/structure.dart';
import '../editor/svg_import.dart';
import '../editor/text_edit.dart';
import '../editor/token_apply.dart';
import '../format/json_utils.dart';
import '../format/penpot_package.dart';
import '../geometry/combine.dart';
import '../l10n/l10n.dart';
import '../model/document.dart';
import '../model/library.dart';
import '../model/paint_source.dart';
import '../model/shape.dart';
import '../model/svg_path.dart';
import '../model/tokens.dart';
import '../platform/linked_images.dart';
import '../render/image_store.dart';
import '../spec/css.dart';
import '../spec/export_files.dart';
import '../spec/html.dart';
import '../spec/media_url.dart';
import '../spec/svg_export.dart';
import 'describe.dart';
import 'protocol.dart';
import 'prototype_json.dart';

/// Draws [area] of a page as PNG, at most [maxSide] pixels wide and high.
/// Without [shapeId] the whole page, otherwise only this shape.
typedef RenderPng =
    Future<List<int>> Function(
      PenpotPage page,
      Rect area, {
      String? shapeId,
      required double scale,
    });

/// Tools with which a model reads and changes the open document.
///
/// They use the same actions as the interface: locks apply, layouts rearrange
/// themselves, and every call is a step that can be undone.
class EditorTools {
  EditorTools(this.controller, {required this.render, this.onChange});

  final EditorController controller;
  final RenderPng render;

  /// Gets a sentence for the user after every change.
  final void Function(String text)? onChange;

  static const String instructions =
      'Edits the .penpot design that is open in a native editor on this computer. '
      'The user watches the canvas while you work and can undo every call.\n'
      'Start with get_document and get_tree, and use render to look at the result of your changes.\n'
      'Coordinates: x grows to the right, y downwards. x and y are relative to the board a shape '
      'lies in, or to the page if it lies in none. Groups have no coordinate system of their own.\n'
      'Prefer boards with a flex or grid layout over absolute positions. In a layout x and y are '
      'computed, children are listed in visual order (first child first).\n'
      'Colors are #rrggbb. Work in batches: create_shapes takes a whole tree and update_shapes a '
      'list. Saving stays with the user.';

  PenpotDocument get _document {
    final document = controller.document;
    if (document == null) {
      throw const ToolError('No document is open. Ask the user to open one.');
    }
    return document;
  }

  PenpotPage get _page {
    _document;
    return controller.page!;
  }

  Shape _shape(Object? id) {
    final shape = _page['$id'];
    if (shape == null || shape.isRoot) {
      throw ToolError(
        'No shape with id $id on the current page. Use get_tree or find_shapes.',
      );
    }
    return shape;
  }

  /// Target to put something into: a board or a group, the page if it is not
  /// given.
  Shape _container(Object? id) {
    if (id == null || id == '' || id == kRootId) return _page.root;
    final shape = _shape(id);
    if (!shape.isContainer) {
      throw ToolError('"${shape.name}" cannot contain other shapes.');
    }
    return shape;
  }

  List<Shape> _shapes(Object? ids) {
    final list = asStringList(ids);
    if (list.isEmpty) throw const ToolError('ids must not be empty.');
    return [for (final id in list) _shape(id)];
  }

  /// Runs a change as one step.
  T _change<T>(String label, T Function() action) {
    _document;
    if (!controller.mayEdit) {
      throw const ToolError(
        'The user may only view this file. An admin of the team has to make '
        'them an editor first.',
      );
    }
    if (controller.isInteracting) {
      throw const ToolError(
        'The user is dragging something right now. Try again in a moment.',
      );
    }
    if (controller.editingTextId != null) {
      throw const ToolError(
        'The user is typing in a text layer right now. Try again later.',
      );
    }
    final result = controller.batch('${tr('AI')}: $label', action);
    onChange?.call('${tr('AI')}: $label');
    return result;
  }

  List<ToolContent> _text(Object value) => [
    textContent(
      value is String
          ? value
          : const JsonEncoder.withIndent(' ').convert(value),
    ),
  ];

  // --- Schemas ------------------------------------------------------------

  static const Json _id = {'type': 'string', 'description': 'Shape id'};
  static const Json _ids = {
    'type': 'array',
    'items': {'type': 'string'},
    'minItems': 1,
    'description': 'Shape ids',
  };
  static const Json _number = {'type': 'number'};
  static const Json _string = {'type': 'string'};
  static const Json _flag = {'type': 'boolean'};

  static const Json _paints = {
    'type': 'array',
    'description':
        'First entry is on top. Each entry is "#rrggbb" or {color, opacity} or {gradient: {type: '
        '"linear"|"radial", angle, stops: [{color, opacity, offset 0..1}]}} or {libraryColor: id} '
        'for a color of the library. [] removes all.',
    'items': {
      'type': ['string', 'object'],
    },
  };

  static Json _oneOf(List<String> values, [String? description]) => {
    'type': 'string',
    'enum': values,
    'description': ?description,
  };

  /// Properties shared by creating and changing.
  static final Json _attributes = {
    'name': _string,
    'x': _number,
    'y': _number,
    'width': _number,
    'height': _number,
    'rotation': {'type': 'number', 'description': 'Degrees, clockwise'},
    'opacity': {'type': 'number', 'minimum': 0, 'maximum': 1},
    'hidden': _flag,
    'locked': _flag,
    'blendMode': _string,
    'fills': _paints,
    'strokes': {
      'type': 'array',
      'description':
          'Like fills, plus width, align (inner, center, outer) and style (solid, dotted, dashed, '
          'mixed), with dash and gap as lengths for dashed. Rectangles and boards also take width '
          'as {top, right, bottom, left}. [] removes all.',
      'items': {'type': 'object'},
    },
    'radius': {
      'type': ['number', 'array'],
      'items': _number,
      'description':
          'One value or [top-left, top-right, bottom-right, bottom-left]',
    },
    'shadows': {
      'type': 'array',
      'description':
          '{x, y, blur, spread, color, opacity, inner}. [] removes all.',
      'items': {'type': 'object'},
    },
    'blur': {'type': 'number', 'description': 'Layer blur, 0 removes it'},
    'backgroundBlur': {
      'type': 'number',
      'description':
          'Blurs what lies behind the shape (frosted glass), use it with a translucent '
          'fill. 0 removes it',
    },
    'd': {
      'type': 'string',
      'description':
          'Paths only: SVG path, its origin is the top left corner of the shape',
    },
    'clip': {
      'type': 'boolean',
      'description': 'Boards only: clip children at the edge',
    },
    'text': {'type': 'string', 'description': 'Text layers only'},
    'fontFamily': {
      'type': 'string',
      'description': 'Google font name or "Source Sans Pro"',
    },
    'typography': {
      'type': 'string',
      'description':
          'Id of a typography of the library. Setting font properties unlinks it.',
    },
    'fontSize': _number,
    'fontWeight': {'type': 'integer', 'description': '100 to 900'},
    'italic': _flag,
    'lineHeight': {'type': 'number', 'description': 'Factor, e.g. 1.4'},
    'letterSpacing': _number,
    'textAlign': _oneOf(const ['left', 'center', 'right', 'justify']),
    'verticalAlign': _oneOf(const ['top', 'center', 'bottom']),
    'textTransform': _oneOf(const [
      'none',
      'uppercase',
      'lowercase',
      'capitalize',
    ]),
    'textDecoration': _oneOf(const ['none', 'underline', 'line-through']),
    'list': _oneOf(const [
      'none',
      'disc',
    ], 'disc puts a bullet in front of every paragraph, outside the text box'),
    'grow': _oneOf(
      const ['width', 'height', 'none'],
      'How a text box follows its text: width (no wrapping), height (wraps at width) or none',
    ),
    'layout': {
      'type': ['object', 'null'],
      'description': 'Boards only. null removes the layout.',
      'properties': {
        'type': _oneOf(const ['flex', 'grid']),
        'direction': _oneOf(const [
          'row',
          'column',
          'row-reverse',
          'column-reverse',
        ]),
        'wrap': _flag,
        'gap': _number,
        'rowGap': _number,
        'columnGap': _number,
        'padding': {
          'type': ['number', 'array'],
          'items': _number,
          'description':
              'One value, [vertical, horizontal] or [top, right, bottom, left]',
        },
        'align': _oneOf(const [
          'start',
          'center',
          'end',
        ], 'Cross axis; in a grid vertical'),
        'justify': _oneOf(const [
          'start',
          'center',
          'end',
          'space-between',
          'space-around',
          'space-evenly',
          'stretch',
        ], 'Main axis; in a grid the columns'),
        'justifyItems': _oneOf(const [
          'start',
          'center',
          'end',
        ], 'Grid only, horizontal'),
        'columns': {
          'type': 'array',
          'items': _string,
          'description': 'Grid only: "1fr", "auto", "120px" or "25%"',
        },
        'rows': {'type': 'array', 'items': _string},
      },
      'additionalProperties': false,
    },
    'sizing': {
      'type': 'object',
      'description':
          'fixed, fill (take the space in the parent layout) or hug (boards with a layout: follow '
          'the content)',
      'properties': {
        'width': _oneOf(const ['fixed', 'fill', 'hug']),
        'height': _oneOf(const ['fixed', 'fill', 'hug']),
      },
      'additionalProperties': false,
    },
    'absolute': {
      'type': 'boolean',
      'description': 'Keep x and y inside a layout parent',
    },
    'margin': {
      'type': ['number', 'array'],
      'items': _number,
    },
    'alignSelf': _oneOf(const ['auto', 'start', 'center', 'end']),
    'minWidth': _number,
    'maxWidth': _number,
    'minHeight': _number,
    'maxHeight': _number,
    'cell': {
      'type': 'object',
      'description': 'Cell in a grid parent, counted from 1',
      'properties': {
        'row': {'type': 'integer', 'minimum': 1},
        'column': {'type': 'integer', 'minimum': 1},
        'rowSpan': {'type': 'integer', 'minimum': 1},
        'columnSpan': {'type': 'integer', 'minimum': 1},
        'area': {
          'type': 'string',
          'description': 'Name of a grid area, "" turns it into a plain cell',
        },
      },
      'additionalProperties': false,
    },
    'interactions': interactionSchema,
    'flow': {
      'type': ['string', 'null'],
      'description':
          'Boards only: name of the prototype flow that starts here, null removes it',
    },
  };

  // --- Tools --------------------------------------------------------------

  late final List<McpTool> tools = [
    McpTool(
      name: 'get_document',
      title: 'Document overview',
      description:
          'Name, pages, current page, selection and size of the library.',
      properties: const {},
      readOnly: true,
      run: (_) async => _text(_overview()),
    ),
    McpTool(
      name: 'get_tree',
      title: 'Layer tree',
      description:
          'Layers of the current page, one line each, topmost first. root limits it to one shape, '
          'depth (default 3) says how many levels below it are listed.',
      properties: const {
        'root': _id,
        'depth': {'type': 'integer', 'minimum': 0},
      },
      readOnly: true,
      run: (args) async => _text(
        describeTree(
          _page,
          args['root'] == null ? _page.root : _shape(args['root']),
          depth: doubleOr(args['depth'], 3).round(),
        ),
      ),
    ),
    McpTool(
      name: 'get_shapes',
      title: 'Shape details',
      description:
          'All properties of the given shapes. Without ids, of the user\'s selection.',
      properties: const {'ids': _ids},
      readOnly: true,
      run: (args) async {
        final shapes = args['ids'] == null
            ? controller.selectedShapes
            : _shapes(args['ids']);
        if (shapes.isEmpty) throw const ToolError('Nothing is selected.');
        return _text([for (final shape in shapes) _describe(shape)]);
      },
    ),
    McpTool(
      name: 'find_shapes',
      title: 'Find shapes',
      description:
          'Searches layer names and texts on the current page, ignoring case.',
      properties: {
        'query': _string,
        'type': _oneOf(const [
          'board',
          'group',
          'rect',
          'ellipse',
          'text',
          'path',
          'boolean',
        ]),
        'limit': const {'type': 'integer', 'minimum': 1},
      },
      readOnly: true,
      run: (args) async => _text(_find(args)),
    ),
    McpTool(
      name: 'get_library',
      title: 'Library',
      description:
          'Colors, text styles, components and design tokens of the file. query filters by name.',
      properties: {
        'kind': _oneOf(const [
          'colors',
          'typographies',
          'components',
          'tokens',
        ]),
        'query': _string,
      },
      required: const ['kind'],
      readOnly: true,
      run: (args) async => _text(_library(args)),
    ),
    McpTool(
      name: 'render',
      title: 'Render to image',
      description:
          'PNG of a shape or, without id, of the whole page. scale defaults to 1, large areas are '
          'scaled down to 1600 pixels.',
      properties: const {
        'id': _id,
        'scale': {'type': 'number', 'minimum': 0.05, 'maximum': 4},
      },
      readOnly: true,
      run: (args) async {
        final page = _page;
        final shape = args['id'] == null ? null : _shape(args['id']);
        final area = shape?.bounds ?? controller.contentBounds;
        if (area.isEmpty) throw const ToolError('There is nothing to render.');
        final longest = math.max(area.width, area.height);
        final scale = math.min(doubleOr(args['scale'], 1), 1600 / longest);
        return [
          imageContent(
            await render(page, area, shapeId: shape?.id, scale: scale),
          ),
        ];
      },
    ),
    McpTool(
      name: 'get_code',
      title: 'Get code',
      description:
          'Shapes as code for implementing the design. css and html belong together: html uses the '
          'classes from css and contains SVG for everything CSS cannot draw. page is one complete '
          'HTML file. Images are placeholders, their real content is not included.',
      properties: {
        'ids': _ids,
        'format': _oneOf(const ['css', 'html', 'svg', 'page']),
      },
      required: const ['ids', 'format'],
      readOnly: true,
      run: (args) async {
        var page = _page;
        final ids = [for (final shape in _shapes(args['ids'])) shape.id];
        for (final id in ids) {
          page = pageForExport(page, page[id]!);
        }
        final shapes = [for (final id in ids) page[id]!];
        String url(String id) => mediaUrl(_document, id, embed: false) ?? '';
        return _text(switch (args['format']) {
          'css' => CssWriter.sheet(page, shapes, imageUrl: url),
          'html' => htmlOf(page, shapes, imageUrl: url),
          'svg' => SvgExport(page, imageUrl: url).write(shapes),
          'page' => htmlPage(page, shapes, imageUrl: url),
          final other => throw ToolError('Unknown format: $other'),
        });
      },
    ),
    McpTool(
      name: 'open_page',
      title: 'Switch page',
      description:
          'Makes another page the current one. All other tools work on it.',
      properties: const {'id': _string},
      required: const ['id'],
      run: (args) async {
        final index = _document.pages.indexWhere((p) => p.id == args['id']);
        if (index < 0) {
          throw ToolError('No page with id ${args['id']}. See get_document.');
        }
        controller.selectPage(index);
        return _text('Now on page "${_page.name}".');
      },
    ),
    McpTool(
      name: 'select',
      title: 'Select shapes',
      description:
          'Selects shapes in the editor so the user can see what you mean.',
      properties: const {'ids': _ids},
      required: const ['ids'],
      run: (args) async {
        controller.select([for (final shape in _shapes(args['ids'])) shape.id]);
        return _text('Selected.');
      },
    ),
    McpTool(
      name: 'create_shapes',
      title: 'Create shapes',
      description:
          'Creates one or more shapes, each with an optional tree of children (boards and groups). '
          'type is board, rect, ellipse, text, path (needs d, an SVG path in local coordinates), '
          'group (only children) or component (needs componentId, creates a linked instance). '
          'Later siblings lie above earlier ones; in a layout they follow each other. Returns ids.',
      properties: {
        'parent': const {
          'type': 'string',
          'description': 'Id of the board or group, the page itself if missing',
        },
        'shapes': {
          'type': 'array',
          'minItems': 1,
          'items': {
            'type': 'object',
            'properties': {
              'type': _oneOf(const [
                'board',
                'rect',
                'ellipse',
                'text',
                'path',
                'group',
                'component',
              ]),
              'componentId': _string,
              ..._attributes,
              'children': const {
                'type': 'array',
                'items': {'type': 'object'},
                'description': 'Same form as shapes',
              },
            },
            'required': const ['type'],
          },
        },
      },
      required: const ['shapes'],
      run: (args) async {
        final specs = asJsonList(args['shapes']);
        if (specs.isEmpty) {
          throw const ToolError('shapes must be a list of objects.');
        }
        final ids = _change(
          specs.length == 1
              ? tr('Create {0}', [specs.single['name'] ?? specs.single['type']])
              : tr('Create'),
          () {
            final parent = _container(args['parent']);
            _checkOpen(parent);
            final created = [
              for (final spec in specs) _create(spec, parent.id),
            ];
            controller.select(created);
            return created;
          },
        );
        return _text(
          [
            for (final id in ids) describeTree(_page, _shape(id), depth: 4),
          ].join('\n'),
        );
      },
    ),
    McpTool(
      name: 'insert_svg',
      title: 'Insert SVG',
      description:
          'Converts SVG markup into a group of editable shapes, for icons, logos and illustrations. '
          'Gradients, clipping, simple masks, shadows, text and images are kept. One unit of '
          'the viewBox becomes one unit on the page. Returns the ids.',
      properties: const {
        'svg': {'type': 'string', 'description': 'The whole <svg> element'},
        'parent': {
          'type': 'string',
          'description': 'Id of the board or group, the page itself if missing',
        },
        'x': _number,
        'y': _number,
        'name': _string,
      },
      required: const ['svg'],
      run: (args) async {
        final SvgFile file;
        try {
          file = await SvgFile.read(
            '${args['svg']}',
            name: '${args['name'] ?? 'SVG'}',
            decode: readImage,
            load: loadLinkedImage,
          );
        } on PenpotFormatException catch (error) {
          throw ToolError(error.message);
        }
        final parent = _container(args['parent']);
        if ([
          parent,
          ..._page.ancestorsOf(parent.id),
        ].any((s) => s.type == ShapeType.boolean)) {
          throw const ToolError('A boolean shape cannot contain groups.');
        }
        final at =
            _originOf(parent) +
            Offset(doubleOr(args['x'], 0), doubleOr(args['y'], 0));
        final notice = _change(tr('Paste SVG'), () {
          try {
            return controller.insertSvg(
              file,
              at + file.size.center(Offset.zero),
              into: parent.id,
            );
          } on PenpotFormatException catch (error) {
            throw ToolError(error.message);
          }
        });
        return _text(
          [
            for (final shape in controller.selectedShapes)
              describeTree(_page, shape, depth: 4),
            ?notice,
          ].join('\n'),
        );
      },
    ),
    McpTool(
      name: 'update_shapes',
      title: 'Update shapes',
      description:
          'Changes properties of existing shapes. Each entry needs an id, everything you leave out '
          'stays as it is. fills, strokes and shadows replace the whole list.',
      properties: {
        'shapes': {
          'type': 'array',
          'minItems': 1,
          'items': {
            'type': 'object',
            'properties': {'id': _id, ..._attributes},
            'required': const ['id'],
          },
        },
      },
      required: const ['shapes'],
      run: (args) async {
        final specs = asJsonList(args['shapes']);
        if (specs.isEmpty) {
          throw const ToolError('shapes must be a list of objects.');
        }
        final ids = {for (final spec in specs) _shape(spec['id']).id};
        _change(
          ids.length == 1
              ? tr('Edit “{0}”', [_shape(ids.single).name])
              : tr('Edit'),
          () {
            for (final spec in specs) {
              _apply('${spec['id']}', {...spec}..remove('id'));
            }
            controller.select(ids);
          },
        );
        return _text([for (final id in ids) _describe(_shape(id))]);
      },
    ),
    McpTool(
      name: 'delete_shapes',
      title: 'Delete shapes',
      description:
          'Deletes shapes with everything in them. The user can undo it.',
      properties: const {'ids': _ids},
      required: const ['ids'],
      destructive: true,
      run: (args) async =>
          _onSelection(tr('Delete'), args, controller.deleteSelection),
    ),
    McpTool(
      name: 'move_shapes',
      title: 'Move into another parent',
      description:
          'Puts shapes into another board or group, or reorders them. index counts from the '
          'bottom of the layer list, or in a layout from its start; without it they go to the top or '
          'the end. They keep their place on the page unless the parent has a layout.',
      properties: const {
        'ids': _ids,
        'parent': _string,
        'index': {'type': 'integer', 'minimum': 0},
      },
      required: const ['ids'],
      run: (args) async {
        final parent = _container(args['parent']);
        final count = parent.children.length;
        // In a layout, the order runs opposite to the layer list.
        final flows = parent.isGrid || (parent.isFlex && flowEnd(parent) == 0);
        final at = doubleOr(
          args['index'],
          count.toDouble(),
        ).round().clamp(0, count);
        return _onSelection(
          tr('Move'),
          args,
          () =>
              controller.relocateSelection(parent.id, flows ? count - at : at),
        );
      },
    ),
    McpTool(
      name: 'duplicate_shapes',
      title: 'Duplicate shapes',
      description:
          'Copies shapes next to the originals. A copy of a main component becomes an instance. '
          'Returns the new ids.',
      properties: const {'ids': _ids},
      required: const ['ids'],
      run: (args) async =>
          _onSelection(tr('Duplicate'), args, controller.duplicateSelection),
    ),
    McpTool(
      name: 'group_shapes',
      title: 'Group shapes',
      description: 'Groups shapes. With mask the bottom one becomes the mask.',
      properties: const {'ids': _ids, 'mask': _flag},
      required: const ['ids'],
      run: (args) async => _onSelection(
        tr('Group'),
        args,
        args['mask'] == true
            ? controller.maskSelection
            : controller.groupSelection,
      ),
    ),
    McpTool(
      name: 'ungroup_shapes',
      title: 'Ungroup shapes',
      description:
          'Dissolves groups or boards, their children move up one level.',
      properties: const {'ids': _ids},
      required: const ['ids'],
      run: (args) async =>
          _onSelection(tr('Ungroup'), args, controller.ungroupSelection),
    ),
    McpTool(
      name: 'combine_shapes',
      title: 'Boolean operation',
      description:
          'Combines shapes into one boolean shape that keeps its parts editable. difference '
          'subtracts everything above from the bottom shape. A single group is converted, a single '
          'boolean shape changes its operation. flatten turns each shape into a plain path instead. '
          'Boards cannot take part, texts only when the file of their font is at hand. '
          'outline_strokes replaces the strokes of each shape with a filled path above it.',
      properties: {
        'ids': _ids,
        'operation': _oneOf(const [
          'union',
          'difference',
          'intersection',
          'exclude',
          'flatten',
          'outline_strokes',
        ]),
      },
      required: const ['ids', 'operation'],
      run: (args) async => _onSelection(tr('Combine'), args, () {
        final operation = '${args['operation']}';
        if (operation == 'flatten') return controller.flattenSelection();
        if (operation == 'outline_strokes') return controller.outlineStrokes();
        final kind = BoolKind.values
            .where((k) => k.name == operation)
            .firstOrNull;
        if (kind == null) throw ToolError('Unknown operation: $operation');
        // The same kind again turns the shape back into a group.
        return controller.selectedBool == kind
            ? null
            : controller.combineSelection(kind);
      }),
    ),
    McpTool(
      name: 'component',
      title: 'Create and unlink components',
      description:
          'create turns the shapes into one main component. A single board becomes the main itself, '
          'anything else is put into a new board first. A name with slashes ("Buttons / Primary") '
          'sorts it into a folder of the library. Every later change to the main reaches its '
          'instances. reset drops the overrides of instances, update_main gives the overrides of '
          'one instance to its main and so to all other instances, restore_main brings back the '
          'deleted main of instances, detach turns instances into plain shapes. To place an instance use create_shapes with type component. create_variants '
          'turns one main into a variant set with a second variant, or combines several mains; '
          'folders in their names become property values. add_variant adds another variant next to '
          'the given one. set_variant takes properties: on a variant it sets its values, on an '
          'instance it switches to the variant that fits best. get_library with kind components '
          'lists the values there are. swap puts instances of another component in place of these '
          'instances, also inside a component; overrides are lost. annotate writes the annotation '
          'of one main component, a short note that all its instances show; an empty text removes it.',
      properties: {
        'ids': _ids,
        'action': _oneOf(const [
          'create',
          'reset',
          'update_main',
          'restore_main',
          'detach',
          'create_variants',
          'add_variant',
          'set_variant',
          'swap',
          'annotate',
        ]),
        'annotation': const {
          'type': 'string',
          'maxLength': AnnotationEditor.maxLength,
          'description': 'What the component is for, only for annotate.',
        },
        'componentId': const {
          'type': 'string',
          'description': 'The component to swap to, see get_library.',
        },
        'name': {
          'type': 'string',
          'description': 'Name of the new component, only for create.',
        },
        'properties': const {
          'type': 'object',
          'additionalProperties': {'type': 'string'},
          'description':
              'Variant properties by name, only for set_variant. New names add a property to '
              'the whole set.',
        },
      },
      required: const ['ids', 'action'],
      run: (args) async => _onSelection(tr('Component'), args, () {
        switch (args['action']) {
          case 'create':
            final notice = controller.createComponentFromSelection();
            final main = controller.selectedShapes.singleOrNull;
            if (notice == null && main != null && args['name'] is String) {
              controller.apply(tr('Rename'), {
                main.id: main.patched({'name': args['name']}),
              });
            }
            return notice;
          case 'reset':
            return controller.canResetCopy
                ? controller.resetSelection()
                : 'Nothing to reset: no overrides on an instance.';
          case 'update_main':
            if (!controller.canUpdateMain) {
              return 'Needs one instance with overrides whose main is known.';
            }
            // If it belongs to a library on the server, the editor asks the
            // user before saving.
            controller.updateMainComponent();
            return null;
          case 'restore_main':
            if (!controller.canRestoreMain) {
              return 'No deleted main component to bring back.';
            }
            controller.restoreMainComponents();
            return null;
          case 'detach':
            if (!controller.canDetach) {
              return 'These are no component instances.';
            }
            controller.detachSelection();
            return null;
          case 'create_variants':
            final variants = controller.variants;
            if (variants.canCreate) {
              variants.create();
            } else if (variants.canCombine) {
              variants.combine();
            } else {
              return 'Needs main components that are no variants yet.';
            }
            return null;
          case 'add_variant':
            if (!controller.variants.canAdd) return 'This is no variant.';
            controller.variants.add();
            return null;
          case 'set_variant':
            return _setVariant(asJson(args['properties']) ?? const {});
          case 'swap':
            if (!controller.swaps.canSwap) {
              return 'These are no component instances.';
            }
            return controller.swaps.swapTo(_componentBy(args['componentId']));
          case 'annotate':
            final main = controller.annotations.target;
            final text = args['annotation'];
            if (main == null || !main.isMainComponent) {
              return 'Needs one main component.';
            }
            if (text is! String) {
              throw const ToolError('annotation is missing.');
            }
            if (text.characters.length > AnnotationEditor.maxLength) {
              throw const ToolError(
                'An annotation has at most ${AnnotationEditor.maxLength} characters.',
              );
            }
            controller.annotations.write(main, text);
            return null;
          default:
            throw ToolError('Unknown action: ${args['action']}');
        }
      }),
    ),
    McpTool(
      name: 'design_token',
      title: 'Design tokens',
      description:
          'Works with the design tokens of the file, get_library with kind tokens lists them. '
          'save creates or changes a token and passes its new value on to every shape it is applied '
          'to, on all pages. A value can refer to other tokens ("{base} * 2"). apply links a token '
          'to shapes and sets its value there, release unlinks it and keeps the value. enable and '
          'disable switch a set, or a theme given as "Group/Name".',
      properties: {
        'action': _oneOf(const [
          'save',
          'delete',
          'apply',
          'release',
          'enable',
          'disable',
        ]),
        'name': {
          'type': 'string',
          'description': 'Token name with dots, like color.button.border.',
        },
        'set': {
          'type': 'string',
          'description':
              'Token set. For save it is created when missing. Default: the last enabled set.',
        },
        'theme': _string,
        'type': _oneOf([for (final type in TokenType.values) type.fileName]),
        'value': const {
          'description':
              'A string for most types: a value, a reference like {space.sm}, a formula like '
              '{space.sm} * 2 or round({space.sm} / 3), or a colour function: '
              'lighten({brand}, 0.2), darken, saturate, desaturate, mix(a, b, 0.5), invert, '
              'rgba({brand}, 0.5). A list of names for fontFamilies, an object with '
              'fontFamilies, fontSizes, fontWeights, lineHeights, letterSpacing, textCase and '
              'textDecoration for typography, a list of {offsetX, offsetY, blur, spread, color, '
              'inset} for shadow.',
        },
        'description': _string,
        'newName': {
          'type': 'string',
          'description': 'Renames the token, references to it follow.',
        },
        'ids': _ids,
        'target': _oneOf([
          for (final target in TokenTarget.values) target.name,
        ]),
      },
      required: const ['action'],
      run: (args) async => switch (args['action']) {
        'save' => _saveToken(args),
        'delete' => _text(
          _change(tr('Delete token'), () {
            final reason = controller.tokens.remove(_token(args));
            if (reason != null) throw ToolError(reason);
            return 'Deleted. Shapes keep their values.';
          }),
        ),
        'apply' => _onSelection(
          tr('Apply token'),
          args,
          () => controller.tokens.apply(_token(args), _target(args)),
        ),
        'release' => _onSelection(tr('Detach token'), args, () {
          controller.tokens.release('${args['name']}', _target(args));
          return null;
        }),
        'enable' => _switchTokens(args, active: true),
        'disable' => _switchTokens(args, active: false),
        _ => throw ToolError('Unknown action: ${args['action']}'),
      },
    ),
    McpTool(
      name: 'library_item',
      title: 'Library colors and typographies',
      description:
          'Creates, changes or deletes a color or typography of the file library, get_library '
          'lists them. Changing one updates every shape that uses it, on all pages. Deleting one '
          'keeps the look of those shapes. A name with slashes ("Brand / Primary") puts it in a '
          'group.',
      properties: {
        'action': _oneOf(const ['create', 'update', 'delete']),
        'kind': _oneOf(const ['color', 'typography']),
        'id': const {
          'type': 'string',
          'description': 'Library id, for update and delete.',
        },
        'name': _string,
        'value': const {
          'description':
              'Color: "#rrggbb", {color, opacity} or {gradient}, like in fills. Typography: an '
              'object with fontFamily, fontSize, fontWeight, fontStyle, lineHeight, letterSpacing '
              'and textTransform.',
        },
      },
      required: const ['action', 'kind'],
      run: (args) async => _text(_editLibrary(args)),
    ),
    McpTool(
      name: 'arrange_shapes',
      title: 'Align and distribute',
      description:
          'Aligns several shapes with each other or a single one in its parent, or evens out the '
          'space between three or more.',
      properties: {
        'ids': _ids,
        'action': _oneOf(const [
          'left',
          'center',
          'right',
          'top',
          'middle',
          'bottom',
          'distribute-horizontal',
          'distribute-vertical',
          'flip-horizontal',
          'flip-vertical',
        ]),
      },
      required: const ['ids', 'action'],
      run: (args) async => _onSelection(tr('Align'), args, () {
        final action = '${args['action']}';
        switch (action) {
          case 'distribute-horizontal' || 'distribute-vertical':
            controller.distributeSelection(
              horizontal: action.endsWith('horizontal'),
            );
          case 'flip-horizontal' || 'flip-vertical':
            controller.flipSelection(horizontal: action.endsWith('horizontal'));
          default:
            final edge = AlignEdge.values
                .where((e) => e.name == action)
                .firstOrNull;
            if (edge == null) throw ToolError('Unknown action: $action');
            controller.alignSelection(edge);
        }
        return null;
      }),
    ),
    McpTool(
      name: 'undo',
      title: 'Undo',
      description:
          'Takes back the last step in the history of the document, also one of the user.',
      properties: const {},
      run: (_) async {
        if (!controller.canUndo) {
          throw const ToolError('There is nothing to undo.');
        }
        controller.undo();
        return _text('Undone.');
      },
    ),
  ];

  // --- Reading ------------------------------------------------------------

  Json _overview() {
    final library = FileLibrary(_document, _page.fileId);
    return {
      'name': _document.name,
      'unsavedChanges': controller.isDirty,
      'currentPage': _page.id,
      'pages': [
        for (final page in _document.pages)
          {
            'id': page.id,
            'name': page.name,
            'shapes': page.objects.length - 1,
            if (page.fileId != _document.mainFileId)
              'library': _document.fileName(page.fileId),
          },
      ],
      'selection': [
        for (final shape in controller.selectedShapes)
          {'id': shape.id, 'name': shape.name, 'type': kindOf(shape)},
      ],
      'library': {
        'colors': library.colors.length,
        'typographies': library.typographies.length,
        'components': library.components.length,
        'tokens': !library.tokens.isEmpty,
      },
    };
  }

  String _find(Json args) {
    final query = '${args['query'] ?? ''}'.toLowerCase();
    final limit = doubleOr(args['limit'], 50).round();
    final page = _page;
    final hits = [
      for (final shape in page.objects.values)
        if (!shape.isRoot &&
            (args['type'] == null || kindOf(shape) == args['type']))
          if (shape.name.toLowerCase().contains(query) ||
              (shape.type == ShapeType.text &&
                  plainText(shape).toLowerCase().contains(query)))
            shape,
    ];
    if (hits.isEmpty) return 'Nothing found.';
    return [
      for (final shape in hits.take(limit)) describeTree(page, shape, depth: 0),
      if (hits.length > limit) '… ${hits.length - limit} more',
    ].join('\n');
  }

  Object _editLibrary(Json args) {
    final kind = switch (args['kind']) {
      'color' => AssetKind.colors,
      'typography' => AssetKind.typographies,
      _ => throw ToolError('Unknown kind: ${args['kind']}'),
    };
    final assets = controller.assets;
    final name = args['name'] as String?;
    Json color(Object value) {
      final fill = _fill(value, const Size.square(100));
      return {
        'color': ?fill['fillColor'],
        'gradient': ?fill['fillColorGradient'],
        'opacity': doubleOr(fill['fillOpacity'], 1),
      };
    }

    Json typography(Object value, [Json now = const {}]) {
      final style = asJson(value);
      if (style == null) throw ToolError('Not a typography: $value');
      return {
        for (final MapEntry(:key, value: raw) in style.entries)
          if (LibraryEditor.typographyKeys.contains(key))
            key: raw is num ? textNumber(raw.toDouble()) : '$raw',
        if (const [
          'fontFamily',
          'fontWeight',
          'fontStyle',
          'italic',
        ].any(style.containsKey))
          ..._font(now, style, switch (style['fontStyle']) {
            null => style['italic'],
            final name => name == 'italic',
          }),
      };
    }

    LibraryItem known() =>
        assets.find(kind, '${args['id']}') ??
        (throw ToolError('No library item with the id ${args['id']}.'));

    final Object? value = args['value'];
    switch (args['action']) {
      case 'create':
        if (value == null) throw const ToolError('value is missing.');
        final item = _change(
          tr('Library'),
          () => kind == AssetKind.colors
              ? assets.addColor(color(value), name: name)
              : assets.addTypography(attrs: typography(value), name: name),
        );
        return {'id': item.id, 'name': item.fullName};
      case 'update':
        final item = known();
        _change(tr('Library'), () {
          if (value != null) {
            kind == AssetKind.colors
                ? assets.updateColor(item, color(value))
                : assets.updateTypography(item, typography(value, item.json));
          }
          if (name != null) assets.rename(kind, known(), name);
        });
        return {'id': item.id, 'name': known().fullName};
      case 'delete':
        final item = known();
        _change(tr('Library'), () => assets.delete(kind, [item]));
        return 'Deleted. Shapes keep their look.';
      default:
        throw ToolError('Unknown action: ${args['action']}');
    }
  }

  /// Annotations are not on the shape but in the library.
  Json _describe(Shape shape) => {
    ...describeShape(_page, shape),
    'annotation': ?controller.annotations.of(shape),
  };

  Object _library(Json args) {
    final library = FileLibrary(_document, _page.fileId);
    final query = '${args['query'] ?? ''}'.toLowerCase();
    List<LibraryItem> matching(List<LibraryItem> items) => [
      for (final item in items)
        if (item.fullName.toLowerCase().contains(query)) item,
    ];
    switch (args['kind']) {
      case 'colors':
        return [
          for (final item in matching(library.colors))
            {
              'id': item.id,
              'name': item.fullName,
              'color': ?item.json['color'],
              'gradient': ?item.json['gradient'],
              if (doubleOr(item.json['opacity'], 1) != 1)
                'opacity': item.json['opacity'],
            },
        ];
      case 'typographies':
        return [
          for (final item in matching(library.typographies))
            {
              'id': item.id,
              'name': item.fullName,
              for (final key in const [
                'fontFamily',
                'fontSize',
                'fontWeight',
                'fontStyle',
                'lineHeight',
                'letterSpacing',
                'textTransform',
              ])
                key: ?item.json[key],
            },
        ];
      case 'components':
        final items = matching(library.components);
        return [
          for (final item in items.take(200))
            {
              'id': item.id,
              'name': item.fullName,
              'mainShape': ?item.json['mainInstanceId'],
              'page': ?item.json['mainInstancePage'],
              'annotation': ?item.json['annotation'],
              if (item.json['variantId'] != null) ...{
                'variantSet': item.json['variantId'],
                'variant': {
                  for (final property in asJsonList(
                    item.json['variantProperties'],
                  ))
                    '${property['name']}': property['value'],
                },
              },
            },
          if (items.length > 200) '… ${items.length - 200} more, use query',
        ];
      case 'tokens':
        return library.tokens.isEmpty
            ? 'The file has no design tokens.'
            : _tokens(query);
      default:
        throw const ToolError(
          'kind must be colors, typographies, components or tokens.',
        );
    }
  }

  /// Tokens as `set/name = value (kind)`, the original tree is too long. The
  /// resolved value is added if they are currently active.
  String _tokens(String query) {
    final library = controller.library.tokens;
    final resolved = controller.tokens.resolved;
    final lines = [
      for (final set in library.sets)
        for (final token in set.tokens.values)
          if ('${set.name}/${token.name} ${token.typeName}'
              .toLowerCase()
              .contains(query))
            [
              '${set.name}/${token.name} = ${jsonEncode(token.value)}',
              ' (${token.typeName})',
              if (resolved[token.name] case final now?
                  when now.token.set == set.name)
                now.error == null ? ' → ${now.label}' : ' → ERROR ${now.error}',
            ].join(),
    ];
    final store = controller.library.tokenStore;
    final head = [
      if (!store.isOwn)
        'These tokens belong to the library "${_document.fileName(store.sourceId)}". '
            'Here they can only be applied and sets and themes switched.',
      for (final set in library.sets)
        '${library.activeSets.contains(set.name) ? '[x]' : '[ ]'} set '
            '"${set.name}" (${set.tokens.length})',
      for (final theme in library.themes)
        '${library.isThemeActive(theme) ? '[x]' : '[ ]'} theme "${theme.path}"',
    ].join('\n');
    if (lines.isEmpty) return '$head\nNo tokens found.';
    if (lines.length <= 400) return '$head\n\n${lines.join('\n')}';
    return '$head\n\n${lines.take(400).join('\n')}'
        '\n… ${lines.length - 400} more, use query';
  }

  /// Sets values on variants or switches copies.
  String? _setVariant(Json properties) {
    if (properties.isEmpty) throw const ToolError('properties is missing.');
    final variants = controller.variants;
    final copies = variants.selectedCopies;
    if (copies != null) {
      String? notice;
      for (final MapEntry(key: name, :value) in properties.entries) {
        final index = copies.set.names.indexOf(name);
        if (index < 0) {
          throw ToolError(
            'No property "$name". There are: ${copies.set.names.join(', ')}',
          );
        }
        if (!copies.set.valuesOf(index).contains('$value')) {
          throw ToolError(
            '"$name" has no value "$value". There are: '
            '${copies.set.valuesOf(index).join(', ')}',
          );
        }
        notice = variants.switchTo(index, '$value') ?? notice;
      }
      return notice;
    }
    for (final MapEntry(key: name, :value) in properties.entries) {
      final set = variants.selectedSet;
      if (set == null || variants.selectedIn(set).isEmpty) {
        throw const ToolError('These are no variants and no instances of one.');
      }
      var index = set.names.indexOf(name);
      if (index < 0) {
        variants.addProperty();
        index = set.names.length;
        variants.renameProperty(index, name);
      }
      variants.setValue(index, '$value');
    }
    return null;
  }

  // --- Design tokens ------------------------------------------------------

  /// Set from the arguments, otherwise the last active one.
  String _tokenSet(Json args) {
    final library = controller.library.tokens;
    if (args['set'] case final String set) return set;
    final name = args['name'];
    return (library.active[name]?.set) ??
        library.sets
            .where((s) => library.activeSets.contains(s.name))
            .lastOrNull
            ?.name ??
        library.sets.firstOrNull?.name ??
        'Global';
  }

  DesignToken _token(Json args) {
    final set = _tokenSet(args);
    return controller.library.tokens[set]?.tokens[args['name']] ??
        (throw ToolError('There is no token "${args['name']}" in "$set".'));
  }

  TokenTarget? _target(Json args) => switch (args['target']) {
    null => null,
    final name =>
      TokenTarget.values.where((t) => t.name == name).firstOrNull ??
          (throw ToolError('Unknown target: $name')),
  };

  List<ToolContent> _saveToken(Json args) {
    _document;
    final library = controller.library.tokens;
    final set = _tokenSet(args);
    final old = library[set]?.tokens['${args['name']}'];
    final type = args['type'] == null ? old?.type : TokenType.of(args['type']);
    final value = args['value'] ?? old?.value;
    if (type == null) throw const ToolError('A new token needs a type.');
    if (value == null) throw const ToolError('A new token needs a value.');
    final name = '${args['newName'] ?? args['name']}';
    final reason = _change(
      old == null ? tr('Create token') : tr('Edit token'),
      () => controller.tokens.save(
        set,
        name: name,
        type: type,
        value: value is num ? '$value' : value as Object,
        description: args['description'] as String? ?? old?.description ?? '',
        old: old,
      ),
    );
    if (reason != null) throw ToolError(reason);
    final now = controller.tokens.resolved[name];
    final used = _document.pages
        .expand((page) => page.objects.values)
        .where((s) => appliedTokens(s).containsValue(name))
        .length;
    return _text(
      [
        'Saved "$name" in "$set".',
        if (now == null || now.token.set != set)
          'It is not in effect: the set is off or a later set overrides it.'
        else
          now.error == null ? 'Value: ${now.label}.' : 'ERROR: ${now.error}',
        'Applied to $used shapes.',
      ].join(' '),
    );
  }

  List<ToolContent> _switchTokens(Json args, {required bool active}) {
    final library = controller.library.tokens;
    final theme = args['theme'];
    final found = library.themes.where((t) => t.path == theme).firstOrNull;
    if (theme != null && found == null) {
      throw ToolError('There is no theme "$theme".');
    }
    if (theme == null && library['${args['set']}'] == null) {
      throw ToolError('There is no set "${args['set']}".');
    }
    final label = theme != null
        ? tr('Switch theme')
        : active
        ? tr('Turn on set')
        : tr('Turn off set');
    return _text(
      _change(label, () {
        controller.tokens.edit(
          label,
          (library) => found != null
              ? library.withThemeActive(found, active: active)
              : library.withSetActive('${args['set']}', active: active),
        );
        final sets = controller.library.tokens.activeSets;
        return 'Enabled sets: ${sets.isEmpty ? 'none' : sets.join(', ')}';
      }),
    );
  }

  // --- Changing -----------------------------------------------------------

  /// Runs an action of the interface on [args] `ids`. What it could not do is
  /// in what it returns.
  List<ToolContent> _onSelection(
    String label,
    Json args,
    String? Function() action,
  ) {
    final shapes = _shapes(args['ids']);
    // The whole document, an annotation for example is not on the page.
    final before = controller.document;
    final notice = _change(label, () {
      controller.select([for (final shape in shapes) shape.id]);
      return action();
    });
    if (identical(before, controller.document)) {
      throw ToolError('Nothing changed. ${notice ?? _reasons(shapes)}'.trim());
    }
    final selected = controller.selectedShapes;
    return _text(
      [
        'Done.${notice == null ? '' : ' $notice'}',
        if (selected.isNotEmpty) 'Now selected:',
        for (final shape in selected) describeTree(_page, shape, depth: 0),
      ].join('\n'),
    );
  }

  String _reasons(List<Shape> shapes) =>
      {for (final shape in shapes) ?controller.moveBlocker(shape)}.join(' ');

  void _checkOpen(Shape parent) {
    for (final shape in [parent, ..._page.ancestorsOf(parent.id)]) {
      if (shape.isRoot) continue;
      if (shape.blocked) throw ToolError('"${shape.name}" is locked.');
      if (shape.isCopy) {
        throw ToolError(
          '"${shape.name}" belongs to a component instance. Change its main component instead.',
        );
      }
      if (shape.isVariantContainer) {
        throw const ToolError(
          'A variant set only holds main components. Use component with add_variant.',
        );
      }
    }
  }

  static const Set<String> _structural = {
    'type',
    'children',
    'd',
    'componentId',
  };

  /// Creates [spec] with its children in [parentId] and returns the ID.
  String _create(Json spec, String parentId) {
    final type = spec['type'];
    final children = asJsonList(spec['children']);
    if ((type == 'board' || type == 'component') &&
        [
          _page[parentId]!,
          ..._page.ancestorsOf(parentId),
        ].any((s) => s.type == ShapeType.boolean)) {
      throw const ToolError(
        'A boolean shape cannot contain boards or components.',
      );
    }
    if (type == 'group') return _createGroup(spec, children, parentId);
    if (type == 'component') return _createInstance(spec, parentId);
    if (children.isNotEmpty && type != 'board') {
      throw ToolError('Only boards and groups can have children, not $type.');
    }
    final parent = _page[parentId]!;
    final origin = _originOf(parent);
    final size = Size(
      math.max(0.01, doubleOr(spec['width'], 100)),
      math.max(0.01, doubleOr(spec['height'], 100)),
    );
    final rect =
        (origin + Offset(doubleOr(spec['x'], 0), doubleOr(spec['y'], 0))) &
        size;
    final id = newId();
    final Shape shape;
    switch (type) {
      case 'board' || 'rect' || 'ellipse':
        final tool = switch (type) {
          'board' => EditorTool.board,
          'rect' => EditorTool.rect,
          _ => EditorTool.ellipse,
        };
        shape = createShape(id: id, tool: tool, rect: rect, parent: parent);
      case 'text':
        shape = createShape(
          id: id,
          tool: EditorTool.text,
          rect: rect,
          parent: parent,
          autoWidth: spec['width'] == null,
        );
      case 'path':
        final d = spec['d'];
        if (d is! String) throw const ToolError('A path needs d, an SVG path.');
        final path = createPath(
          id: id,
          d: d,
          origin: rect.topLeft,
          parent: parent,
        );
        if (path == null) throw ToolError('Not a usable SVG path: $d');
        shape = path;
      default:
        throw ToolError('Unknown type: $type');
    }
    controller.insert(tr('Create'), shape, parentId);
    final attributes = {
      for (final MapEntry(:key, :value) in spec.entries)
        if (!_structural.contains(key)) key: value,
    };
    if (type == 'text') {
      if (attributes['text'] is! String) {
        throw const ToolError('A text needs text.');
      }
      attributes['name'] ??= attributes['text'];
      attributes['grow'] ??= spec['width'] == null
          ? 'width'
          : spec['height'] == null
          ? 'height'
          : 'none';
    }
    // Size and position are set already. For paths, the path itself determines
    // them. Only what lies freely in a layout has slipped into it by now.
    final placed = {
      if (spec['absolute'] != true) ...const {'x', 'y'},
      if (type != 'path') ...const {'width', 'height'},
    };
    // Locks and size by content only once the content is there.
    final later = {
      for (final key in const ['sizing', 'hidden', 'locked'])
        if (attributes[key] != null) key: attributes.remove(key),
    };
    _apply(id, {
      for (final MapEntry(:key, :value) in attributes.entries)
        if (!placed.contains(key) ||
            (type == 'text' && key != 'x' && key != 'y'))
          key: value,
    });
    for (final child in children) {
      _create(child, id);
    }
    if (later.isNotEmpty) _apply(id, later);
    return id;
  }

  /// Origin of the coordinate system in which the children of [parent] lie.
  Offset _originOf(Shape parent) {
    if (parent.isRoot) return Offset.zero;
    final board = parent.type == ShapeType.frame
        ? parent
        : boardAround(_page, parent);
    return board.isRoot ? Offset.zero : board.selrect.topLeft;
  }

  String _createGroup(Json spec, List<Json> children, String parentId) {
    if (children.isEmpty) throw const ToolError('A group needs children.');
    final ids = [for (final child in children) _create(child, parentId)];
    controller.select(ids);
    final notice = controller.groupSelection();
    if (controller.selection.length != 1) {
      throw ToolError(notice ?? 'Grouping failed.');
    }
    final id = controller.selection.single;
    _apply(id, {
      for (final MapEntry(:key, :value) in spec.entries)
        if (!_structural.contains(key)) key: value,
    });
    return id;
  }

  LibraryItem _componentBy(Object? id) =>
      controller.library.components.where((c) => c.id == id).firstOrNull ??
      (throw ToolError('No component with id $id. See get_library.'));

  String _createInstance(Json spec, String parentId) {
    final item = _componentBy(spec['componentId']);
    final source = _document.pages
        .where((p) => p.objects.containsKey(item.json['mainInstanceId']))
        .firstOrNull;
    final main = source?['${item.json['mainInstanceId']}'];
    if (source == null || main == null) {
      throw ToolError(
        'The main component of "${item.name}" is missing in this file.',
      );
    }
    final parent = _page[parentId]!;
    final target =
        _originOf(parent) +
        Offset(doubleOr(spec['x'], 0), doubleOr(spec['y'], 0));
    late String id;
    controller.replacePage(tr('Insert component'), (page) {
      final copy = cloneShapes(
        page,
        source: source,
        originals: [main],
        delta: target - main.bounds.topLeft,
        into: parent,
        index: parent.isFlex ? flowEnd(parent) : null,
      );
      id = copy.ids.single;
      return copy.page;
    });
    _apply(id, {
      for (final MapEntry(:key, :value) in spec.entries)
        if (!_structural.contains(key) && key != 'x' && key != 'y') key: value,
    });
    return id;
  }

  /// Sets [attributes] on a shape. Order: first content and appearance, then
  /// layout, then size and position.
  void _apply(String id, Json attributes) {
    final shape = _shape(id);
    final unknown = attributes.keys.where(
      (key) => !_attributes.containsKey(key),
    );
    if (unknown.isNotEmpty) {
      throw ToolError(
        'Unknown property: ${unknown.join(', ')}. Allowed: ${_attributes.keys.join(', ')}.',
      );
    }
    // Unlocking comes first, locking last.
    if (attributes['locked'] == false) controller.setBlocked(shape, false);
    if (_shape(id).blocked) throw ToolError('"${shape.name}" is locked.');
    controller.select([id]);

    if (attributes['name'] case final name?) controller.rename(shape, '$name');
    _applyText(id, attributes);
    _applyLook(id, attributes);
    if (attributes['d'] case final d?) _applyPath(id, '$d');
    if (attributes.containsKey('layout')) {
      _applyLayout(id, attributes['layout']);
    }
    _applyItem(id, attributes);
    _applyPlace(id, attributes);
    _applyPrototype(id, attributes);
    if (attributes['hidden'] case final bool hidden) {
      controller.setHidden(_shape(id), hidden);
    }
    if (attributes['locked'] == true) controller.setBlocked(_shape(id), true);
  }

  void _applyPrototype(String id, Json attributes) {
    final prototype = controller.prototype;
    if (attributes.containsKey('interactions')) {
      prototype.replace(
        id,
        parseLinks(attributes['interactions'], _shape(id), _page),
      );
    }
    if (!attributes.containsKey('flow')) return;
    final shape = _shape(id);
    if (shape.type != ShapeType.frame) {
      throw ToolError('"${shape.name}" is not a board.');
    }
    final name = attributes['flow'];
    final flow = prototype.flowFrom(id);
    if (name == null) {
      if (flow != null) prototype.removeFlow(flow.id);
    } else if (flow == null) {
      prototype.addFlow(id, name: '$name');
    } else {
      prototype.renameFlow(flow.id, '$name');
    }
  }

  void _applyPath(String id, String d) {
    final shape = _shape(id);
    if (shape.type != ShapeType.path) {
      throw ToolError('"${shape.name}" is not a path.');
    }
    final path = parseSvgPath(d).map((p) => p + shape.bounds.topLeft);
    if (path.segments.length < 2) throw ToolError('Not a usable SVG path: $d');
    final changed = {id: shape.withPath(path, touch: 'geometry-group')};
    refitGroupsFrom(_page, shape.parentId, changed);
    controller.apply(tr('Path'), changed);
  }

  void _applyText(String id, Json attributes) {
    final style = {
      for (final key in textKeys.keys)
        if (attributes[key] != null) key: attributes[key],
    };
    final touches =
        style.isNotEmpty ||
        [
          'text',
          'italic',
          'grow',
          'typography',
        ].any((key) => attributes[key] != null);
    if (!touches) return;
    if (_shape(id).type != ShapeType.text) {
      throw ToolError('"${_shape(id).name}" is not a text layer.');
    }
    if (attributes['text'] case final text?) controller.setText(id, '$text');
    controller.select([id]);
    if (attributes['typography'] case final typography?) {
      final item = controller.assets.find(
        AssetKind.typographies,
        '$typography',
      );
      if (item == null) {
        throw ToolError('No library typography with the id $typography.');
      }
      controller.applyTypography(item);
    }
    if (style.isNotEmpty || attributes['italic'] != null) {
      final font =
          {'fontFamily', 'fontWeight'}.any(style.containsKey) ||
          attributes['italic'] != null;
      controller.formatText(tr('Format text'), {
        for (final MapEntry(:key, :value) in style.entries)
          if (key != 'fontFamily' && key != 'fontWeight')
            textKeys[key]!: value is num ? textNumber(value.toDouble()) : value,
        if (font)
          ..._font(
            commonTextAttrs([?asJson(_shape(id).json['content'])]),
            style,
            attributes['italic'],
          ),
        // A typography determines what differs here.
        if (font || style.keys.any(LibraryEditor.typographyKeys.contains)) ...{
          'typographyRefId': null,
          'typographyRefFile': null,
        },
      });
    }
    if (attributes['grow'] case final grow?) {
      controller.setGrowType(switch (grow) {
        'width' => 'auto-width',
        'height' => 'auto-height',
        _ => 'fixed',
      });
    }
  }

  /// Font and style that comes closest to [style].
  Json _font(Json now, Json style, Object? italic) {
    final font = nearestFont(
      [...controller.fonts.fonts, ...controller.fonts.usedIn(_document)],
      '${style['fontFamily'] ?? now['fontFamily'] ?? sourceSans.family}',
      weight: doubleOr(style['fontWeight'] ?? now['fontWeight'], 400),
      italic: italic is bool ? italic : now['fontStyle'] == 'italic',
    );
    if (font == null) {
      throw ToolError(
        'Unknown font: ${style['fontFamily']}. Use a Google font or Source Sans Pro.',
      );
    }
    return font;
  }

  void _applyLook(String id, Json attributes) {
    final next = <Shape Function(Shape)>[];
    if (attributes['fills'] case final Object fills) {
      next.add(
        (s) =>
            _replace(s, PaintKind.fill, fills, (e) => _fill(e, s.selrect.size)),
      );
    }
    if (attributes['strokes'] case final Object strokes) {
      next.add(
        (s) => _replace(
          s,
          PaintKind.stroke,
          strokes,
          (e) => _stroke(e, s.selrect.size),
        ),
      );
    }
    if (attributes['shadows'] case final Object shadows) {
      next.add((s) => _replace(s, PaintKind.shadow, shadows, _shadow));
    }
    for (final (key, kind) in const [
      ('blur', BlurKind.layer),
      ('backgroundBlur', BlurKind.background),
    ]) {
      if (asDouble(attributes[key]) case final blur?) {
        next.add(
          (s) => withBlur(s, kind: kind, value: blur <= 0 ? null : blur),
        );
      }
    }
    if (asDouble(attributes['opacity']) case final opacity?) {
      next.add(
        (s) => s.patched({
          'opacity': opacity.clamp(0, 1),
        }, touch: 'layer-effects-group'),
      );
    }
    if (attributes['blendMode'] case final mode?) {
      next.add(
        (s) => s.patched({'blendMode': mode}, touch: 'layer-effects-group'),
      );
    }
    if (attributes['radius'] case final Object radius) {
      final corners = _numbers('radius', radius, const [1, 4]);
      next.add(
        (s) => s.patched({
          for (var i = 0; i < 4; i++)
            'r${i + 1}': corners[corners.length == 1 ? 0 : i],
        }, touch: 'radius-group'),
      );
    }
    if (attributes['clip'] case final bool clip) {
      next.add((s) => s.patched({'showContent': !clip}, touch: 'show-content'));
    }
    if (next.isEmpty) return;
    controller.select([id]);
    controller.updateSelected(
      tr('Appearance'),
      (shape) => next.fold(shape, (s, edit) => edit(s)),
    );
  }

  static Shape _replace(
    Shape shape,
    PaintKind kind,
    Object entries,
    Json Function(Object? entry) parse,
  ) {
    if (entries is! List) throw ToolError('${kind.listKey} must be a list.');
    if (!kind.appliesTo(shape)) {
      throw ToolError('A ${kindOf(shape)} has no ${kind.listKey}.');
    }
    var next = clearPaints(shape, kind);
    // The first one is on top and therefore comes last.
    for (final entry in entries.reversed) {
      final json = parse(entry);
      next = patchPaint(addPaint(next, kind), kind, 0, (_) => json);
    }
    return next;
  }

  static String _color(Object? value) {
    if (value is! String || parseHexColor(value) == null) {
      throw ToolError('Not a color: $value. Use #rrggbb.');
    }
    return hexOf(parseHexColor(value)!);
  }

  Json _fill(Object? source, Size size, [String prefix = 'fill']) {
    if (source is String) {
      return {'${prefix}Color': _color(source), '${prefix}Opacity': 1};
    }
    final json = asJson(source);
    if (json == null) throw ToolError('Not a fill: $source');
    if (json['libraryColor'] case final id?) {
      final item = controller.assets.find(AssetKind.colors, '$id');
      if (item == null) throw ToolError('No library color with the id $id.');
      return withLibraryColor(const {}, prefix, item, _page.fileId);
    }
    final opacity = doubleOr(json['opacity'], 1);
    final gradient = asJson(json['gradient']);
    if (gradient == null) {
      return {
        '${prefix}Color': _color(json['color']),
        '${prefix}Opacity': opacity,
      };
    }
    final type = gradient['type'] == 'radial' ? 'radial' : 'linear';
    final stops = asJsonList(gradient['stops']);
    if (stops.length < 2) {
      throw const ToolError('A gradient needs at least two stops.');
    }
    var entry = withGradientType({'${prefix}Opacity': opacity}, prefix, type);
    entry = withGradientStops(
      entry,
      prefix,
      (_) => [
        for (final (i, stop) in stops.indexed)
          {
            'color': _color(stop['color']),
            'opacity': doubleOr(stop['opacity'], 1),
            'offset': doubleOr(stop['offset'], i / (stops.length - 1)),
          },
      ],
    );
    return withGradientAttrs(entry, prefix, {
      if (type == 'linear' && gradient['startX'] == null)
        ...gradientAt(doubleOr(gradient['angle'], 90), size),
      for (final key in const ['startX', 'startY', 'endX', 'endY', 'width'])
        key: ?gradient[key],
    });
  }

  Json _stroke(Object? source, Size size) {
    final json = asJson(source);
    final sides = asJson(json?['width']);
    return {
      ..._fill(source, size, 'stroke'),
      'strokeWidth': sides == null
          ? doubleOr(json?['width'], 1)
          : doubleOr(sides['top'], 0),
      if (sides != null)
        for (final (i, side) in const [
          'top',
          'right',
          'bottom',
          'left',
        ].indexed)
          StrokeSpec.sideKeys[i]: doubleOr(sides[side], 0),
      'strokeDash': ?asDouble(json?['dash']),
      'strokeGap': ?asDouble(json?['gap']),
      'strokeAlignment': json?['align'] ?? 'inner',
      'strokeStyle': json?['style'] ?? 'solid',
    };
  }

  static Json _shadow(Object? source) {
    final json = asJson(source);
    if (json == null) throw ToolError('Not a shadow: $source');
    return {
      'id': newId(),
      'style': json['inner'] == true ? 'inner-shadow' : 'drop-shadow',
      'color': {
        'color': json['color'] == null ? '#000000' : _color(json['color']),
        'opacity': doubleOr(json['opacity'], 0.2),
      },
      'offsetX': doubleOr(json['x'], 0),
      'offsetY': doubleOr(json['y'], 4),
      'blur': doubleOr(json['blur'], 4),
      'spread': doubleOr(json['spread'], 0),
      'hidden': false,
    };
  }

  /// Number or list whose length is in [lengths].
  static List<double> _numbers(String name, Object value, List<int> lengths) {
    final result = value is List
        ? [for (final item in value) ?asDouble(item)]
        : [?asDouble(value)];
    if (!lengths.contains(result.length)) {
      throw ToolError(
        '$name must be a number or a list of ${lengths.skip(1).join(' or ')}.',
      );
    }
    return result;
  }

  /// Top, right, bottom, left from one, two or four values.
  static List<double> _sides(String name, Object value) {
    final v = _numbers(name, value, const [1, 2, 4]);
    return switch (v.length) {
      1 => [v[0], v[0], v[0], v[0]],
      2 => [v[0], v[1], v[0], v[1]],
      _ => v,
    };
  }

  void _applyLayout(String id, Object? value) {
    final board = _shape(id);
    if (board.type != ShapeType.frame) {
      throw const ToolError('Only boards can have a layout.');
    }
    controller.select([id]);
    if (value == null) {
      if (board.hasLayout) controller.toggleLayout();
      return;
    }
    final json = asJson(value);
    if (json == null) {
      throw const ToolError('layout must be an object or null.');
    }
    final allowed = asJson(asJson(_attributes['layout'])!['properties'])!;
    final unknown = json.keys.where((key) => !allowed.containsKey(key));
    if (unknown.isNotEmpty) {
      throw ToolError('Unknown layout property: ${unknown.join(', ')}.');
    }
    final grid = json['type'] == null ? board.isGrid : json['type'] == 'grid';
    if (board.hasLayout && board.isGrid != grid) controller.toggleLayout();
    if (!_shape(id).hasLayout) {
      final notice = controller.toggleLayout(
        grid ? LayoutKind.grid : LayoutKind.flex,
      );
      if (notice != null) throw ToolError(notice);
      // When newly created, the defaults apply, not the distances from before.
      controller.setLayoutAttrs(
        tr('Layout'),
        (_) => {
          if (!grid) 'layoutFlexDir': 'row',
          'layoutGap': {'rowGap': 0, 'columnGap': 0},
          'layoutPadding': {'p1': 0, 'p2': 0, 'p3': 0, 'p4': 0},
        },
      );
    }

    final gap = asDouble(json['gap']);
    final rowGap = asDouble(json['rowGap']) ?? gap;
    final columnGap = asDouble(json['columnGap']) ?? gap;
    final Object? given = json['padding'];
    final padding = given == null ? null : _sides('padding', given);
    controller.setLayoutAttrs(
      tr('Layout'),
      (shape) => {
        if (!grid) 'layoutFlexDir': ?json['direction'],
        if (json['wrap'] case final bool wrap)
          'layoutWrapType': wrap ? 'wrap' : 'nowrap',
        if (rowGap != null || columnGap != null)
          'layoutGap': {
            ...?asJson(shape.json['layoutGap']),
            'rowGap': ?rowGap,
            'columnGap': ?columnGap,
          },
        if (padding != null) ...{
          'layoutPaddingType':
              padding[0] == padding[2] && padding[1] == padding[3]
              ? 'simple'
              : 'multiple',
          'layoutPadding': {
            for (var i = 0; i < 4; i++) 'p${i + 1}': padding[i],
          },
        },
        'layoutAlignItems': ?json['align'],
        'layoutJustifyContent': ?json['justify'],
        if (grid) 'layoutJustifyItems': ?json['justifyItems'],
      },
    );
    if (!grid) return;
    for (final (key, column) in const [('columns', true), ('rows', false)]) {
      final tracks = json[key];
      if (tracks == null) continue;
      if (tracks is! List || tracks.isEmpty) {
        throw ToolError('$key must be a list of sizes.');
      }
      final sizes = [for (final track in tracks) _track('$track')];
      controller.editGridOf(
        _shape(id),
        tr('Layout'),
        (plan) => plan.setTracks(sizes, column: column),
      );
    }
  }

  static Json _track(String text) {
    if (text == 'auto') return const {'type': 'auto', 'value': null};
    final match = RegExp(r'^(\d*\.?\d+)(fr|px|%)?$').firstMatch(text.trim());
    if (match == null) {
      throw ToolError('Not a track size: $text. Use 1fr, auto, 120px or 25%.');
    }
    return {
      'type': switch (match[2]) {
        'fr' => 'flex',
        '%' => 'percent',
        _ => 'fixed',
      },
      'value': double.parse(match[1]!),
    };
  }

  void _applyItem(String id, Json attributes) {
    final sizing = asJson(attributes['sizing']);
    final Object? margin = attributes['margin'];
    final sides = margin == null ? null : _sides('margin', margin);
    String size(Object? value) => switch (value) {
      'fill' => 'fill',
      'hug' => 'auto',
      'fixed' => 'fix',
      _ => throw ToolError('Not a sizing: $value. Use fixed, fill or hug.'),
    };
    final shape = _shape(id);
    final inLayout = _page[shape.parentId]?.hasLayout ?? false;
    for (final value in [sizing?['width'], sizing?['height']]) {
      if (value == 'hug' && !shape.hasLayout) {
        throw ToolError('hug needs a layout on "${shape.name}".');
      }
      if (value == 'fill' && !inLayout) {
        throw ToolError(
          'fill needs a layout on the parent of "${shape.name}".',
        );
      }
    }
    final attrs = <String, dynamic>{
      if (sizing?['width'] case final width?) 'layoutItemHSizing': size(width),
      if (sizing?['height'] case final height?)
        'layoutItemVSizing': size(height),
      if (attributes['absolute'] case final bool absolute)
        'layoutItemAbsolute': absolute,
      if (sides != null) ...{
        'layoutItemMarginType': 'multiple',
        'layoutItemMargin': {for (var i = 0; i < 4; i++) 'm${i + 1}': sides[i]},
      },
      if (attributes['alignSelf'] case final self?)
        'layoutItemAlignSelf': self == 'auto' ? null : self,
      for (final (name, key) in const [
        ('minWidth', 'layoutItemMinW'),
        ('maxWidth', 'layoutItemMaxW'),
        ('minHeight', 'layoutItemMinH'),
        ('maxHeight', 'layoutItemMaxH'),
      ])
        if (attributes.containsKey(name)) key: attributes[name],
    };
    if (attrs.isNotEmpty) {
      controller.select([id]);
      controller.setLayoutAttrs(tr('Size in the layout'), (_) => attrs);
    }
    if (asJson(attributes['cell']) case final cell?) {
      final parent = _page[shape.parentId]!;
      final now = parent.isGrid ? GridPlan(parent).cellOf(id) : null;
      if (now == null) {
        throw ToolError('"${shape.name}" is not in a grid cell.');
      }
      int read(String key, int fallback) =>
          doubleOr(cell[key], fallback.toDouble()).round();
      final notice = controller.editGridOf(parent, tr('Edit cell'), (plan) {
        if (cell.keys.any((key) => key != 'area')) {
          plan.place(
            now.id,
            row: read('row', now.row),
            column: read('column', now.column),
            rowSpan: read('rowSpan', now.rowSpan),
            columnSpan: read('columnSpan', now.columnSpan),
          );
        }
        if (cell['area'] case final String name) {
          name.trim().isEmpty ? plan.pin(now.id) : plan.nameArea(now.id, name);
        }
      });
      if (notice != null) throw ToolError(notice);
    }
  }

  void _applyPlace(String id, Json attributes) {
    final width = asDouble(attributes['width']);
    final height = asDouble(attributes['height']);
    controller.select([id]);
    if (width != null || height != null) {
      final reason = controller.resizeBlocker(_shape(id));
      if (reason != null) {
        throw ToolError('"${_shape(id).name}" cannot be resized: $reason');
      }
      controller.resizeEach(
        tr('Size'),
        (s) => Size(width ?? s.selrect.width, height ?? s.selrect.height),
      );
    }
    if (asDouble(attributes['rotation']) case final degrees?) {
      controller.rotateEach(degrees);
    }
    final x = asDouble(attributes['x']);
    final y = asDouble(attributes['y']);
    if (x == null && y == null) return;
    final shape = _shape(id);
    final reason = controller.positionBlocker(shape);
    if (reason != null) {
      throw ToolError(
        '"${shape.name}" cannot be moved to x, y: $reason. In a layout use move_shapes or '
        'absolute: true.',
      );
    }
    final now = placeOf(_page, shape);
    final board = boardAround(_page, shape);
    final delta = Offset((x ?? now.x) - now.x, (y ?? now.y) - now.y);
    controller.moveSelectionBy(
      board.isRoot ? delta : boardAxes(board).applyLinear(delta),
    );
  }
}
