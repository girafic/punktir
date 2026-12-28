import 'dart:io';
import 'dart:typed_data';
import 'dart:ui';

import 'package:punktir/editor/editor_controller.dart';
import 'package:punktir/editor/shape_factory.dart';
import 'package:punktir/editor/svg_import.dart';
import 'package:punktir/format/document_edit.dart';
import 'package:punktir/format/json_utils.dart';
import 'package:punktir/format/penpot_package.dart';
import 'package:punktir/model/document.dart';
import 'package:punktir/model/svg_path.dart';
import 'package:punktir/render/image_store.dart';
import 'package:punktir/render/png_export.dart';
import 'package:punktir/render/shape_painter.dart';

/// Pictures that together use everything the renderer can draw.
///
/// The same cases run under `flutter test` and on real computers
/// (`integration_test/`). Impeller or another graphics backend draws there, and
/// a comparison shows what it does differently. [project] is the folder of the
/// project.
Future<Map<String, Uint8List>> renderCases(String project) async {
  final result = <String, Uint8List>{};
  Future<void> add(
    String name,
    PenpotDocument document,
    PenpotPage page,
  ) async {
    final images = ImageStore(onLoaded: (_) {})
      ..attach(document.entries, document.mediaToObject);
    final area = [
      for (final id in page.root.children)
        ShapePainter.boundsForExport(page, page[id]!),
    ].reduce((a, b) => a.expandToInclude(b)).inflate(10);
    result[name] = await renderPng(
      page,
      area,
      images,
      background: const Color(0xFFFFFFFF),
    );
  }

  final demo = PenpotPackage.decode(
    File('$project/assets/demo.penpot').readAsBytesSync(),
  );
  for (final (index, page) in demo.pages.indexed) {
    await add('demo-${index + 1}', demo, page);
  }

  final effects = EditorController()..open(blankDocument('Effects', newId));
  _addEffects(effects);
  await add('effects', effects.document!, effects.page!);

  final files = [
    for (final file in Directory('$project/test/svg').listSync())
      if (file.path.endsWith('.svg')) file.path.replaceAll(r'\', '/'),
  ]..sort();
  for (final path in files) {
    final name = path.split('/').last.replaceAll('.svg', '');
    final editor = EditorController()..open(blankDocument(name, newId));
    editor.insertSvg(
      await SvgFile.read(
        File(path).readAsStringSync(),
        name: name,
        decode: readImage,
      ),
      Offset.zero,
    );
    await add('svg-$name', editor.document!, editor.page!);
  }
  return result;
}

/// What is missing in the demo file: frosted glass, strokes per side, dashes
/// and caps.
void _addEffects(EditorController editor) {
  var left = 0.0;
  var top = 0.0;
  void add(Json patch, {String? path, bool step = true}) {
    final root = editor.page!.root;
    final shape = path == null
        ? createShape(
            id: newId(),
            tool: EditorTool.rect,
            rect: Rect.fromLTWH(left, top, 100, 70),
            parent: root,
          )
        : shapeFromPath(
            id: newId(),
            path: parseSvgPath(path).map((p) => p.translate(left, top)),
            parent: root,
          )!;
    editor.insert('Case', shape.patched(patch), root.id);
    if (!step) return;
    left += 140;
    if (left > 600) {
      left = 0;
      top += 120;
    }
  }

  Json stroke(Json more) => {
    'strokeColor': '#6911D4',
    'strokeOpacity': 1,
    'strokeStyle': 'solid',
    'strokeAlignment': 'center',
    'strokeWidth': 8,
    ...more,
  };
  Json gradient(String type) => {
    'type': type,
    'startX': 0.1,
    'startY': 0.2,
    'endX': 0.9,
    'endY': 0.8,
    'width': 0.6,
    'stops': [
      {'color': '#FF0000', 'opacity': 1, 'offset': 0},
      {'color': '#0080FF', 'opacity': 0.4, 'offset': 1},
    ],
  };
  const wave = 'M0 40C20 -20 40 -20 55 25S90 80 100 10';

  // Frosted glass above stripes.
  for (var i = 0; i < 5; i++) {
    left += i == 0 ? 0 : 20;
    add({
      'fills': [
        {'fillColor': i.isEven ? '#D1007A' : '#FFCC00', 'fillOpacity': 1},
      ],
    }, step: false);
  }
  left = 20;
  add({
    'fills': [
      {'fillColor': '#FFFFFF', 'fillOpacity': 0.2},
    ],
    'r1': 20,
    'r2': 20,
    'r3': 20,
    'r4': 20,
    'backgroundBlur': {
      'id': newId(),
      'type': 'background-blur',
      'value': 12,
      'hidden': false,
    },
  });
  left = 280;
  for (final style in const ['solid', 'dashed', 'dotted']) {
    add({
      'r1': 16,
      'r3': 30,
      'strokes': [
        stroke({
          'strokeStyle': style,
          'strokeWidthTop': 4,
          'strokeWidthRight': 12,
          'strokeWidthBottom': 0,
          'strokeWidthLeft': 8,
        }),
      ],
    });
  }
  for (final cap in const [
    'round',
    'square',
    'line-arrow',
    'triangle-arrow',
    'circle-marker',
    'diamond-marker',
  ]) {
    add({
      'strokes': [
        stroke({'strokeCapStart': cap, 'strokeCapEnd': cap}),
      ],
    }, path: wave);
  }
  for (final style in const ['dashed', 'dotted', 'mixed']) {
    for (final align in const ['inner', 'outer']) {
      add({
        'r1': 30,
        'strokes': [
          stroke({'strokeStyle': style, 'strokeAlignment': align}),
        ],
      });
    }
  }
  for (final type in const ['linear', 'radial']) {
    add({
      'fills': [
        {'fillColorGradient': gradient(type), 'fillOpacity': 1},
      ],
      'strokes': [
        stroke({
          'strokeColor': null,
          'strokeColorGradient': gradient(
            type == 'linear' ? 'radial' : 'linear',
          ),
        }),
      ],
      'opacity': 0.7,
    });
  }
  for (final style in const ['drop-shadow', 'inner-shadow']) {
    for (final spread in const [0, 6]) {
      add({
        'r2': 24,
        'shadow': [
          {
            'id': newId(),
            'style': style,
            'offsetX': 6,
            'offsetY': 8,
            'blur': 10,
            'spread': spread,
            'hidden': false,
            'color': {'color': '#1B0B5E', 'opacity': 0.8},
          },
        ],
      });
      add({
        'fills': [
          {'fillColor': '#00A3A3', 'fillOpacity': 1},
        ],
        'strokes': <Json>[],
        'shadow': [
          {
            'id': newId(),
            'style': style,
            'offsetX': 6,
            'offsetY': 8,
            'blur': 10,
            'spread': spread,
            'hidden': false,
            'color': {'color': '#1B0B5E', 'opacity': 0.8},
          },
        ],
      }, path: 'M50 0L65 28H100L72 45L82 75L50 56L18 75L28 45L0 28H35Z');
    }
  }
  for (final mode in const ['multiply', 'screen', 'difference', 'luminosity']) {
    add({
      'fills': [
        {'fillColor': '#D1007A', 'fillOpacity': 1},
      ],
    }, step: false);
    left += 30;
    top += 20;
    add({
      'fills': [
        {'fillColor': '#33AA66', 'fillOpacity': 1},
      ],
      'blendMode': mode,
      'blur': {
        'id': newId(),
        'type': 'layer-blur',
        'value': mode == 'screen' ? 6 : 0,
        'hidden': false,
      },
    }, step: false);
    left += 110;
    top -= 20;
    if (left > 600) {
      left = 0;
      top += 120;
    }
  }
  // Shadows in a group of two overlapping parts.
  final parts = <String>[];
  for (final color in const ['#00A3A3', '#FFCC00']) {
    add({
      'fills': [
        {'fillColor': color, 'fillOpacity': 0.9},
      ],
      'r1': 30,
    }, step: false);
    parts.add(editor.page!.root.children.last);
    left += 60;
    top += 20;
  }
  editor
    ..select(parts)
    ..groupSelection()
    ..updateSelected(
      'Shadow',
      (s) => s.patched({
        'shadow': [
          {
            'id': newId(),
            'style': 'inner-shadow',
            'offsetX': 8,
            'offsetY': 8,
            'blur': 12,
            'spread': 0,
            'hidden': false,
            'color': {'color': '#1B0B5E', 'opacity': 0.9},
          },
        ],
      }),
    );
}
