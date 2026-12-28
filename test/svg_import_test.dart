import 'dart:convert';
import 'dart:io';
import 'dart:math' as math;
import 'dart:typed_data';
import 'dart:ui' as ui;
import 'dart:ui' show Offset, Rect, Size;

import 'package:flutter_svg/flutter_svg.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:punktir/editor/editor_controller.dart';
import 'package:punktir/editor/shape_factory.dart';
import 'package:punktir/editor/svg_import.dart';
import 'package:punktir/format/document_edit.dart';
import 'package:punktir/format/json_utils.dart';
import 'package:punktir/format/penpot_package.dart';
import 'package:punktir/format/svg_document.dart';
import 'package:punktir/model/shape.dart';
import 'package:punktir/model/svg_paint.dart';
import 'package:punktir/platform/linked_images.dart';
import 'package:punktir/render/image_store.dart';
import 'package:punktir/render/shape_painter.dart';
import 'package:punktir/spec/css.dart';
import 'package:punktir/spec/svg_export.dart';

/// A small image, twice as wide as high.
Future<Uint8List> _picture() async {
  final recorder = ui.PictureRecorder();
  ui.Canvas(recorder).drawRect(
    const Rect.fromLTWH(0, 0, 4, 2),
    ui.Paint()..color = const ui.Color(0xFF00FF00),
  );
  final image = await recorder.endRecording().toImage(4, 2);
  final data = (await image.toByteData(format: ui.ImageByteFormat.png))!;
  image.dispose();
  return Uint8List.sublistView(data);
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late EditorController editor;

  setUp(() => editor = EditorController()..open(blankDocument('Empty', newId)));

  Future<SvgFile> read(
    String body, {
    String box = '0 0 100 100',
  }) => SvgFile.read(
    body.trimLeft().startsWith('<svg')
        ? body
        : '<svg xmlns="http://www.w3.org/2000/svg" viewBox="$box">$body</svg>',
    name: 'Test',
    decode: readImage,
  );

  /// Inserts an SVG so that its corner is at (0, 0).
  Future<({Shape root, String? notice})> insert(
    String body, {
    String box = '0 0 100 100',
  }) async {
    final file = await read(body, box: box);
    final notice = editor.insertSvg(file, file.size.center(Offset.zero));
    return (root: editor.selectedShapes.single, notice: notice);
  }

  /// Children without the rectangle that keeps the size.
  List<Shape> childrenOf(Shape shape) => [
    for (final id in shape.children)
      if (editor.page![id]!.name != 'base-background') editor.page![id]!,
  ];

  Future<Shape> only(String body) async =>
      childrenOf((await insert(body)).root).single;

  group('Structure', () {
    test('a group the size of the viewport, one step in the history', () async {
      final (:root, :notice) = await insert(
        '<g inkscape:label="Parts"><rect id="a" x="10" y="20" width="30" '
        'height="40" rx="4"/><circle cx="60" cy="50" r="10"/></g>',
        box: '10 10 200 100',
      );
      expect(notice, isNull);
      expect(root.name, 'Test');
      expect(root.type, ShapeType.group);
      expect(root.selrect, const Rect.fromLTWH(0, 0, 200, 100));
      final group = childrenOf(root).single;
      expect(group.name, 'Parts');
      expect(group.parentId, root.id);
      final [rect, circle] = childrenOf(group);
      expect(rect.name, 'a');
      expect(rect.type, ShapeType.rect);
      expect(rect.selrect, const Rect.fromLTWH(0, 10, 30, 40));
      expect(rect.radii, [4, 4, 4, 4]);
      expect(rect.rawFills.single, {'fillColor': '#000000', 'fillOpacity': 1});
      expect(circle.type, ShapeType.circle);
      expect(circle.selrect.center, const Offset(50, 40));
      expect(circle.name, 'svg-circle');
      editor.undo();
      expect(editor.canUndo, isFalse);
      expect(editor.page!.root.children, isEmpty);
    });

    test(
      'rotated rectangles stay rectangles, sheared ones become paths',
      () async {
        final turned = await only(
          '<rect x="10" y="10" width="20" height="10" transform="rotate(30 20 15)"/>',
        );
        expect(turned.type, ShapeType.rect);
        expect(turned.rotation, closeTo(30, 1e-6));
        expect(turned.selrect.center.dx, closeTo(20, 1e-6));
        expect(turned.selrect.width, closeTo(20, 1e-6));
        final mirrored = await only(
          '<rect x="10" y="10" width="20" height="10" transform="scale(-1 1) translate(-50 0)"/>',
        );
        expect(mirrored.selrect, const Rect.fromLTWH(20, 10, 20, 10));
        expect(mirrored.json['flipX'], isNull);
        expect(mirrored.matrix.isIdentity, isTrue);
        final skewed = await only(
          '<rect x="10" y="10" width="20" height="10" transform="skewX(20)"/>',
        );
        expect(skewed.type, ShapeType.path);
      },
    );

    test('empty and unreadable files name the reason', () async {
      await expectLater(
        read('<svg><rect'),
        throwsA(isA<PenpotFormatException>()),
      );
      await expectLater(
        SvgFile.read('<html/>', name: 'x', decode: readImage),
        throwsA(isA<PenpotFormatException>()),
      );
      final before = editor.page;
      await expectLater(insert('<g/>'), throwsA(isA<PenpotFormatException>()));
      expect(identical(editor.page, before), isTrue);
    });

    test('recognizes SVG on the clipboard', () {
      expect(SvgDocument.looksLike('<svg width="1">'), isTrue);
      expect(
        SvgDocument.looksLike(
          '<?xml version="1.0"?>\n<!-- Generator -->\n<!DOCTYPE svg PUBLIC "a" "b" [\n'
          '<!ENTITY x "y">\n]>\n<svg>',
        ),
        isTrue,
      );
      expect(SvgDocument.looksLike('An <svg> in the text'), isFalse);
      expect(SvgDocument.looksLike('<html><svg></html>'), isFalse);
    });
  });

  group('Styles', () {
    test('attributes, rules and style, the stronger one wins', () async {
      final (:root, :notice) = await insert('''
        <style>
          /* Illustrator */
          @media print { .b { fill: #000 } }
          .a, .b { fill: #ff0000; stroke: rgb(0, 0, 255) }
          #c { fill: lime !important; }
          rect.a { stroke-width: 3px }
          g > path[d^=M0] { opacity: .5 }
          .x rect { fill: red }
        </style>
        <g fill="yellow" stroke-linejoin="round" color="#123456">
          <rect class="a" fill="black" width="10" height="10"/>
          <rect class="b" id="c" width="10" height="10"/>
          <path class="b" style="fill:none;stroke:currentColor" d="M0 0L10 10"/>
          <rect width="10" height="10" fill-opacity="50%"/>
          <g fill="currentColor"><rect width="9" height="9" color="#abcdef"/></g>
        </g>''');
      expect(notice, isNull);
      final [a, c, line, plain, late] = childrenOf(childrenOf(root).single);
      expect(a.rawFills.single['fillColor'], '#ff0000');
      expect(a.rawStrokes.single['strokeColor'], '#0000ff');
      expect(a.rawStrokes.single['strokeWidth'], 3);
      expect(c.rawFills.single['fillColor'], '#00ff00');
      expect(line.rawFills, isEmpty);
      expect(line.opacity, 0.5);
      expect(line.rawStrokes.single['strokeColor'], '#123456');
      expect(asJson(line.json['svgAttrs']), {'strokeLinejoin': 'round'});
      expect(plain.rawFills.single, {
        'fillColor': '#ffff00',
        'fillOpacity': 0.5,
      });
      expect(plain.rawStrokes, isEmpty);
      // `currentColor` is inherited as a word, not as a color.
      expect(childrenOf(late).single.rawFills.single['fillColor'], '#abcdef');
    });

    test('strokes grow along, dashes and caps stay', () async {
      final line = await only(
        '<g transform="scale(2)"><line x2="10" y2="0" stroke="red" stroke-width="1.5" '
        'stroke-dasharray="4 2" stroke-linecap="round"/></g>',
      );
      expect(childrenOf(line).single.rawStrokes.single, {
        'strokeColor': '#ff0000',
        'strokeOpacity': 1,
        'strokeWidth': 3,
        'strokeAlignment': 'center',
        'strokeStyle': 'dashed',
        'strokeDash': 8,
        'strokeGap': 4,
        'strokeCapStart': 'round',
        'strokeCapEnd': 'round',
      });
    });

    test('opacity, blend mode and hidden things', () async {
      final shape = await only(
        '<rect width="9" height="9" opacity=".5" style="mix-blend-mode:multiply" '
        'visibility="hidden"/>',
      );
      expect(shape.opacity, 0.5);
      expect(shape.json['blendMode'], 'multiply');
      expect(shape.hidden, isTrue);
    });
  });

  group('References', () {
    test('use and symbol, in a circle too', () async {
      final (:root, notice: _) = await insert('''
        <defs>
          <rect id="r" width="10" height="10"/>
          <symbol id="s" viewBox="0 0 10 10"><use href="#r"/></symbol>
          <g id="loop"><use href="#loop"/><circle r="5"/></g>
        </defs>
        <use xlink:href="#r" x="5" y="6" fill="red"/>
        <use href="#s" x="20" width="40" height="20"/>
        <use href="#loop" x="50" y="50"/>''');
      final [plain, symbol, loop] = childrenOf(root);
      expect(plain.selrect, const Rect.fromLTWH(5, 6, 10, 10));
      expect(plain.rawFills.single['fillColor'], '#ff0000');
      // 10 × 10 fits centered into 40 × 20.
      expect(symbol.selrect, const Rect.fromLTWH(30, 0, 20, 20));
      expect(childrenOf(loop).single.selrect.center, const Offset(50, 50));
    });

    test('clipping becomes a mask, unless it cuts off nothing', () async {
      const clips =
          '<clipPath id="all"><rect width="100" height="100" fill="white"/></clipPath>'
          '<clipPath id="dot"><circle cx="20" cy="20" r="10"/></clipPath>';
      final (:root, :notice) = await insert(
        '<defs>$clips</defs>'
        '<g clip-path="url(#all)"><rect width="50" height="50"/></g>'
        '<rect id="cut" width="50" height="50" fill="red" clip-path="url(#dot)"/>',
      );
      expect(notice, isNull);
      final [free, cut] = childrenOf(root);
      expect(free.isMaskedGroup, isFalse);
      expect(cut.isMaskedGroup, isTrue);
      expect(cut.selrect, const Rect.fromLTWH(10, 10, 20, 20));
      final [mask, content] = childrenOf(cut);
      expect(mask.type, ShapeType.circle);
      expect(content.name, 'cut');
      expect(content.parentId, cut.id);
    });

    test('luminance masks become opacity or a hole', () async {
      final (:root, :notice) = await insert(
        '<mask id="w"><circle cx="20" cy="20" r="10" fill="gray"/></mask>'
        '<mask id="hole"><rect width="50" height="50" fill="white"/>'
        '<rect x="10" y="10" width="10" height="10"/></mask>'
        '<mask id="b"><rect width="50" height="50" fill="white"/>'
        '<rect width="9" height="9" fill="gray"/></mask>'
        '<rect width="50" height="50" mask="url(#w)"/>'
        '<rect width="50" height="50" mask="url(#hole)"/>'
        '<rect width="50" height="50" mask="url(#b)"/>',
      );
      final [half, hole, kept] = childrenOf(root);
      expect(half.isMaskedGroup, isTrue);
      final light = childrenOf(half).first.rawFills.single;
      expect(light['fillColor'], '#ffffff');
      expect(light['fillOpacity'], closeTo(0.5, 0.01));
      expect(hole.isMaskedGroup, isTrue);
      final cut = childrenOf(hole).first;
      expect(cut.type, ShapeType.path);
      expect(cut.pathData!.toPath().contains(const Offset(15, 15)), isFalse);
      expect(cut.pathData!.toPath().contains(const Offset(25, 15)), isTrue);
      // Both at once only works the way it is in the file.
      expect(kept.type, ShapeType.group);
      expect(kept.isMaskedGroup, isFalse);
      expect(kept.svgMask!.area, const Rect.fromLTWH(-5, -5, 60, 60));
      expect(childrenOf(kept).single.selrect.size, const Size(50, 50));
      expect(notice, isNull);
      // Nothing remains of the discarded mask either.
      expect(
        editor.page!.objects.values.where(
          (s) => !s.isRoot && editor.page![s.parentId] == null,
        ),
        isEmpty,
      );
    });

    test('nested viewports cut off what sticks out', () async {
      final (:root, :notice) = await insert(
        '<desc/><svg x="10" y="10" width="20" height="20"><rect width="50%" height="1em"/></svg>'
        '<svg x="50" width="20" height="20" font-size="10"><circle cx="2em" r="5"/></svg>',
      );
      expect(notice, isNull);
      final [plain, cut] = childrenOf(root);
      expect(plain.isMaskedGroup, isFalse);
      expect(plain.selrect, const Rect.fromLTWH(10, 10, 10, 16));
      expect(cut.isMaskedGroup, isTrue);
      expect(cut.selrect, const Rect.fromLTWH(50, 0, 20, 20));
    });

    test('shadows and blurs from Figma', () async {
      final (:root, :notice) = await insert('''
        <filter id="shadow" filterUnits="userSpaceOnUse">
          <feFlood flood-opacity="0" result="BackgroundImageFix"/>
          <feColorMatrix in="SourceAlpha" type="matrix"
            values="0 0 0 0 0 0 0 0 0 0 0 0 0 0 0 0 0 0 127 0" result="hardAlpha"/>
          <feOffset dy="4"/><feGaussianBlur stdDeviation="2"/>
          <feComposite in2="hardAlpha" operator="out"/>
          <feColorMatrix type="matrix"
            values="0 0 0 0 1 0 0 0 0 0 0 0 0 0 0 0 0 0 0.25 0"/>
          <feBlend mode="normal" in2="BackgroundImageFix" result="effect1"/>
          <feBlend mode="normal" in="SourceGraphic" in2="effect1" result="shape"/>
        </filter>
        <filter id="blur"><feFlood/><feBlend/><feGaussianBlur stdDeviation="3"/></filter>
        <filter id="noise" filterUnits="userSpaceOnUse" x="1" y="2" width="3" height="4">
          <feTurbulence baseFrequency="0.4 0.2" result="n"/>
          <feDisplacementMap in="SourceGraphic" in2="n" scale="3" data-x="y"/>
          <feGaussianBlur stdDeviation="1 2"/></filter>
        <rect width="10" height="10" filter="url(#shadow)"/>
        <rect width="10" height="10" filter="url(#blur)"/>
        <rect width="10" height="10" filter="url(#noise)" opacity="0.5"
          transform="translate(10 0) scale(2)"/>''');
      final [shadow, blur, noise] = childrenOf(root);
      expect(shadow.rawShadows.single, {
        'id': anything,
        'style': 'drop-shadow',
        'color': {'color': '#ff0000', 'opacity': 0.25},
        'offsetX': 0,
        'offsetY': 4,
        'blur': 4,
        'spread': 0,
        'hidden': false,
      });
      expect(blur.layerBlur, 3);
      // Penpot draws every filter, so it stays as it is.
      expect(noise.type, ShapeType.group);
      expect(noise.opacity, 0.5);
      final reference = asJson(noise.json['svgAttrs'])!['filter'] as String;
      final MapEntry(:key, :value) = asJson(noise.json['svgDefs'])!
          .entries
          .single;
      expect(reference, 'url(#$key)');
      expect(key, matches(RegExp(r'^[a-p]+$')));
      final node = asJson(value)!;
      expect(node['tag'], 'filter');
      expect(node['attrs'], {
        'id': key,
        'filterUnits': 'userSpaceOnUse',
        'x': '12',
        'y': '4',
        'width': '6',
        'height': '8',
      });
      final [turbulence, displace, soft] = asJsonList(node['content']);
      expect(turbulence['attrs'], {'baseFrequency': '0.2 0.1', 'result': 'n'});
      expect(displace['attrs'], {
        'in': 'SourceGraphic',
        'in2': 'n',
        'scale': '6',
      });
      expect(asJson(soft['attrs'])!['stdDeviation'], '2 4');
      expect(notice, 'Only visible in Penpot: filters');
    });

    test('images, as a pattern from Figma too', () async {
      final recorder = ui.PictureRecorder();
      ui.Canvas(
        recorder,
      ).drawColor(const ui.Color(0xFF00FF00), ui.BlendMode.src);
      final image = await recorder.endRecording().toImage(20, 10);
      final data = (await image.toByteData(format: ui.ImageByteFormat.png))!;
      final href =
          'data:image/png;base64,${base64Encode(Uint8List.sublistView(data))}';
      final (:root, :notice) = await insert(
        '''
        <pattern id="p" patternContentUnits="objectBoundingBox" width="1" height="1">
          <use xlink:href="#i" transform="scale(0.05)"/></pattern>
        <image width="40" height="40" href="$href"/>
        <rect width="30" height="30" fill="url(#p)"/>
        <image width="5" height="5" href="https://example.com/a.png"/>
        <defs><image id="i" width="20" height="10" xlink:href="$href"/></defs>''',
      );
      final [picture, filled] = childrenOf(root);
      // Fitted like `xMidYMid meet`.
      expect(picture.selrect, const Rect.fromLTWH(0, 10, 40, 20));
      expect(picture.fills.single.image, isNotNull);
      expect(filled.fills.single.image!.keepAspectRatio, isTrue);
      expect(filled.fills.single.image!.id, picture.fills.single.image!.id);
      expect(notice, 'Not imported: linked images that cannot be loaded');
    });

    test('linked images are loaded once per address', () async {
      final png = await _picture();
      final asked = <String>[];
      final file = await SvgFile.read(
        '<svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 100 100">'
        '<image width="10" height="10" href="https://example.com/a/cat.v2.png?x=1"/>'
        '<image width="20" height="10" href="https://example.com/a/cat.v2.png?x=1"/>'
        '<image width="10" height="10" href="http://example.com/gone.png"/>'
        '<image width="10" height="10" href="next-to-it.png"/></svg>',
        name: 'Test',
        decode: readImage,
        load: (address) async {
          asked.add('$address');
          return address.path.contains('cat') ? png : null;
        },
      );
      expect(asked, [
        'https://example.com/a/cat.v2.png?x=1',
        'http://example.com/gone.png',
      ]);
      expect(file.images.values.single.name, 'cat.v2');
      final notice = editor.insertSvg(file, file.size.center(Offset.zero));
      final [wide, square] = childrenOf(editor.selectedShapes.single);
      expect(wide.fills.single.image!.id, square.fills.single.image!.id);
      expect(
        notice,
        'Not imported: linked images that cannot be loaded, images that are '
        'not embedded in the SVG',
      );
    });

    test('nothing in the local network is asked', () {
      for (final (address, isPublic) in [
        ('93.184.216.34', true),
        ('172.32.0.1', true),
        ('2606:2800:220:1::1', true),
        ('64:ff9b::5db8:d822', true),
        ('0.0.0.0', false),
        ('10.1.2.3', false),
        ('100.100.1.1', false),
        ('127.0.0.1', false),
        ('169.254.169.254', false),
        ('172.16.0.1', false),
        ('192.168.1.1', false),
        ('239.1.1.1', false),
        ('::1', false),
        ('::ffff:192.168.1.1', false),
        ('64:ff9b::7f00:1', false),
        ('2002:c0a8:101::1', false),
        ('fe80::1', false),
        ('fd00::1', false),
      ]) {
        expect(
          isPublicAddress(InternetAddress(address)),
          isPublic,
          reason: address,
        );
      }
    });
  });

  test('arrowheads turn with the path', () async {
    final (:root, :notice) = await insert('''
      <marker id="m" viewBox="0 0 10 10" refX="10" refY="5" orient="auto-start-reverse"
        markerWidth="4" markerHeight="4"><path d="M0 0L10 5L0 10z" fill="context-stroke"/>
      </marker>
      <path id="p" d="M20 20H60V70" fill="none" stroke="#ff0000" stroke-width="2"
        marker-start="url(#m)" marker-end="url(#m)"/>''');
    expect(notice, isNull);
    final line = childrenOf(root).single;
    expect(line.name, 'p');
    final [path, first, last] = childrenOf(line);
    expect(path.rawStrokes, hasLength(1));
    // At the start the tip points to the left out of the path, at the end
    // downwards.
    Matcher box(Rect wanted) => isA<Shape>().having(
      (s) =>
          (s.bounds.topLeft - wanted.topLeft).distance +
          (s.bounds.bottomRight - wanted.bottomRight).distance,
      'Distance to $wanted',
      lessThan(1e-6),
    );
    expect(first, box(const Rect.fromLTRB(20, 16, 28, 24)));
    expect(last, box(const Rect.fromLTRB(56, 62, 64, 70)));
    expect(first.rawFills.single['fillColor'], '#ff0000');
  });

  test(
    'text stands on its baseline and follows the anchor',
    () async {
      final (:root, :notice) = await insert('''
      <text id="t" x="50" y="40" font-size="20" font-weight="bold" text-anchor="middle"
        fill="#ff0000">
        Hello  <tspan fill="blue">Team</tspan>
        <tspan x="10" y="80" font-family="Does not exist, serif">second</tspan>
      </text>''');
      final text = childrenOf(root).single;
      expect(text.name, 't');
      final [first, second] = childrenOf(text);
      expect(first.text.paragraphs.single.spans.map((s) => s.text), [
        'Hello ',
        'Team',
      ]);
      expect(first.text.paragraphs.single.spans.last.fontWeight, 700);
      expect(first.selrect.center.dx, closeTo(50, 0.01));
      expect(first.selrect.top, lessThan(40));
      expect(first.selrect.bottom, greaterThan(40));
      expect(
        second.selrect.right,
        closeTo(10 + second.selrect.width / 2, 0.01),
      );
      expect(notice, 'Not imported: font “Does not exist”');
    },
  );

  test('what Penpot only knows as an SVG attribute is kept', () async {
    final (:root, :notice) = await insert('''
      <linearGradient id="g" x2="0.2" spreadMethod="repeat"><stop stop-color="red"/>
        <stop offset="1" stop-color="blue" stop-opacity="0.5"/></linearGradient>
      <pattern id="p" width="0.5" height="0.5"><circle r="2" class="c"/></pattern>
      <rect x="10" width="50" height="20" fill="url(#g)" fill-opacity="0.8"
        stroke="green" stroke-dasharray="4 1 2 1" stroke-dashoffset="5"/>
      <path d="M0 50H40V90Z" fill="none" stroke="url(#p)" stroke-width="4"
        stroke-linejoin="round"/>''');
    expect(notice, isNull);
    final [rect, path] = childrenOf(root);

    expect(rect.rawFills, isEmpty);
    final attrs = asJson(rect.json['svgAttrs'])!;
    final id = (asJson(rect.json['svgDefs'])!).keys.single;
    expect(attrs, {
      'fill': 'url(#$id)',
      'fillOpacity': '0.8',
      'strokeDasharray': '4 1 2 1',
      'strokeDashoffset': '5',
    });
    final node = asJson(asJson(rect.json['svgDefs'])![id])!;
    expect(node['tag'], 'linearGradient');
    expect(asJson(node['attrs'])!.keys, containsAll(['id', 'spreadMethod']));
    expect(asJson(asJsonList(node['content']).last['attrs']), {
      'offset': '1.0',
      'stopColor': '#0000ff',
      'stopOpacity': '0.5',
    });
    expect(asJson(rect.json['svgViewbox'])!['width'], 50);
    final gradient = rect.fills.single.svg! as SvgGradient;
    expect(gradient.spread, ui.TileMode.repeated);
    expect(gradient.colors.last.a, closeTo(0.4, 0.01));
    expect(gradient.matrix.apply(gradient.to), const Offset(20, 0));
    // The offset skips the first dash and its gap.
    expect(rect.strokes.single.dashes(1), [2, 1, 4, 1, 0, 0]);
    expect(rect.rawStrokes.single['strokeStyle'], 'solid');

    // When enlarged, the gradient grows along, as in Penpot.
    final wide =
        rect.withLocalRect(const Rect.fromLTWH(10, 0, 100, 20)).fills.single.svg!
            as SvgGradient;
    expect(wide.matrix.apply(wide.to), const Offset(30, 0));

    expect(path.rawStrokes, isEmpty);
    final stroke = path.strokes.single;
    expect(stroke.width, 4);
    expect((stroke.source.svg! as SvgPattern).tile, const Size(20, 20));
    expect(asJson(path.json['svgAttrs'])!['strokeLinejoin'], 'round');

    // A fill of its own comes first.
    final filled = rect.patched({
      'fills': [
        {'fillColor': '#00ff00', 'fillOpacity': 1},
      ],
    });
    expect(filled.fills.single.svg, isNull);

    final code = SvgExport(
      editor.page!,
      imageUrl: (_) => null,
    ).write([root]);
    expect(code, contains('spreadMethod="repeat"'));
    expect(code, contains('patternTransform="matrix('));
    expect(code, contains('stroke-dasharray="4 1 2 1"'));
    expect(code, contains('stroke-dashoffset="5"'));
    expect(CssWriter.needsSvg(rect), isTrue);
  });

  test('text on a path becomes single rotated characters', () async {
    final (:root, :notice) = await insert('''
      <path id="way" d="M10 20H60V90" fill="none"/>
      <text font-size="10" fill="red"><textPath href="#way" startOffset="50">ab c</textPath></text>
      <text font-size="10" text-anchor="end"><textPath href="#way" startOffset="0">x</textPath></text>''');
    expect(notice, isNull);
    final group = childrenOf(root).last;
    expect(group.name, 'ab c');
    final letters = childrenOf(group);
    expect(letters.map((s) => s.name), ['a', 'b', 'c']);
    for (final letter in letters) {
      expect(letter.type, ShapeType.text);
      expect(letter.text.paragraphs.single.spans.single.text, letter.name);
      // After the corner it goes down.
      expect(letter.json['rotation'], closeTo(90, 0.01));
      // The baseline lies on the path, up points to the right.
      final top = letter.matrix.applyLinear(const Offset(0, -1));
      expect(top.dx, closeTo(1, 0.01));
      expect(letter.points.map((p) => p.dx).reduce(math.max), greaterThan(65));
    }
    final places = [for (final s in letters) s.selrect.center.dy];
    expect(places[0], lessThan(places[1]));
    // The distance between the words stays.
    expect(places[2] - places[1], greaterThan(places[1] - places[0]));
  });

  group('looks like the SVG', () {
    /// Draws [paint] at the scale [scale] on white.
    Future<ui.Image> draw(
      Size size,
      double scale,
      void Function(ui.Canvas canvas) paint,
    ) {
      final recorder = ui.PictureRecorder();
      final target = size * scale;
      final canvas = ui.Canvas(recorder)
        ..drawColor(const ui.Color(0xFFFFFFFF), ui.BlendMode.src)
        ..clipRect(Offset.zero & target)
        ..scale(scale);
      paint(canvas);
      return recorder.endRecording().toImage(
        target.width.ceil(),
        target.height.ceil(),
      );
    }

    /// Inserts [file] and draws it with our renderer.
    Future<ui.Image> ours(SvgFile file, double scale) async {
      editor.insertSvg(file, file.size.center(Offset.zero));
      final shape = editor.selectedShapes.single;
      final painter = ShapePainter(editor.page!, ImageStore(onLoaded: (_) {}));
      // Patterns and masks are images of their own that first have to be
      // created.
      painter.paint(ui.Canvas(ui.PictureRecorder()), shape);
      await painter.images.load(painter.usedImages);
      return draw(file.size, scale, (canvas) => painter.paint(canvas, shape));
    }

    /// Mean difference per channel (0…255) and share of the pixels that differ
    /// clearly.
    Future<(double, double)> difference(ui.Image a, ui.Image b) async {
      final left = (await a.toByteData())!;
      final right = (await b.toByteData())!;
      final width = math.min(a.width, b.width);
      final height = math.min(a.height, b.height);
      var sum = 0;
      var off = 0;
      for (var y = 0; y < height; y++) {
        for (var x = 0; x < width; x++) {
          var worst = 0;
          for (var c = 0; c < 3; c++) {
            final d =
                (left.getUint8((y * a.width + x) * 4 + c) -
                        right.getUint8((y * b.width + x) * 4 + c))
                    .abs();
            sum += d;
            worst = math.max(worst, d);
          }
          if (worst > 64) off++;
        }
      }
      return (sum / (width * height * 3), off / (width * height));
    }

    test('all icons of the app', () async {
      final files = [
        for (final file in Directory('assets/icons').listSync())
          if (file is File && file.path.endsWith('.svg')) file,
      ];
      expect(files.length, greaterThan(100));
      for (final file in files) {
        final source = file.readAsStringSync();
        final svg = await read(source);
        final scale = 160 / svg.size.longestSide;
        final picture = await vg.loadPicture(SvgStringLoader(source), null);
        final wanted = await draw(
          svg.size,
          scale,
          (canvas) => canvas
            ..scale(svg.size.width / picture.size.width)
            ..drawPicture(picture.picture),
        );
        final (mean, off) = await difference(wanted, await ours(svg, scale));
        expect(mean, lessThan(2), reason: file.path);
        expect(off, lessThan(0.01), reason: file.path);
      }
    });

    // The references beside it come from resvg, which follows SVG exactly.
    for (final file in Directory('test/svg').listSync()) {
      if (file is! File || !file.path.endsWith('.svg')) continue;
      final name = file.uri.pathSegments.last.replaceFirst('.svg', '');
      test(name, () async {
        final svg = await read(file.readAsStringSync());
        final codec = await ui.instantiateImageCodec(
          File('test/svg/$name.png').readAsBytesSync(),
        );
        final wanted = (await codec.getNextFrame()).image;
        final actual = await ours(svg, wanted.width / svg.size.width);
        final (mean, off) = await difference(wanted, actual);
        if (mean > 2 || off > 0.01) {
          final png = await actual.toByteData(format: ui.ImageByteFormat.png);
          File('build/shots/svg-$name.png')
            ..createSync(recursive: true)
            ..writeAsBytesSync(png!.buffer.asUint8List());
          fail('Mean $mean, share $off');
        }
      });
    }
  });
}
