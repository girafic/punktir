import 'dart:math' as math;
import 'dart:ui';

import '../format/json_utils.dart';
import '../model/document.dart';
import '../model/matrix2d.dart';
import '../model/paint_source.dart';
import '../model/path_data.dart';
import '../model/shape.dart';
import '../model/svg_paint.dart';
import '../model/text_content.dart';
import '../render/font_files.dart';
import '../render/glyph_layout.dart';
import '../render/outline.dart';
import '../render/paints.dart';
import '../render/shape_geometry.dart';
import '../render/shape_painter.dart';
import '../render/side_strokes.dart';
import '../render/svg_markup.dart';
import '../render/text_layout.dart';
import 'embedded_fonts.dart';
import 'web_fonts.dart';

typedef _Attrs = Map<String, String?>;

/// Area that has to be drawn as an image for a PDF.
///
/// [rootId] is the shape that is output as a whole.
typedef Raster = ({
  PenpotPage page,
  ShapePart part,
  String shapeId,
  String rootId,
  Rect area,
});

/// Embedded SVG as shapes, from the origin on and in the size [size].
typedef Vectors = ({PenpotPage page, String rootId, Size size, bool clips});

/// Prepares [SvgExport] for a PDF. There are no filters there: shadows and
/// blurred things become images, and text names its font file and the place of
/// every glyph.
class PdfParts {
  PdfParts(this.fonts, {this.vectors = const {}});

  final EmbeddedFonts fonts;

  /// Embedded SVG that could be resolved into shapes completely, by the shape.
  final Map<String, Vectors> vectors;

  /// Address in the SVG → what has to be drawn there.
  final Map<String, Raster> rasters = {};

  String _raster(Raster raster) {
    final name = 'raster:${rasters.length + 1}';
    rasters[name] = raster;
    return name;
  }
}

/// Writes shapes as SVG. Structure and order are those of [ShapePainter], so
/// that the export looks like the canvas. Shadows and blurs become filters, as
/// in Penpot.
class SvgExport {
  SvgExport(
    this.page, {
    required this.imageUrl,
    this.isInline = false,
    this.idPrefix = '',
    this.pdf,
  });

  PenpotPage page;

  /// Address of an image, for example with its content as `data:`. `null` if it
  /// is missing.
  final String? Function(String mediaId) imageUrl;

  /// Is in an HTML page, which loads the fonts.
  final bool isInline;

  /// Writes for a PDF.
  final PdfParts? pdf;

  /// Keeps identifiers apart if several SVGs are in one document.
  final String idPrefix;

  StringBuffer _out = StringBuffer();
  int _depth = 0;

  /// Content of a definition → its identifier. Equal ones are only there once.
  final Map<String, String> _ids = {};
  final StringBuffer _defs = StringBuffer();

  /// [area] is the area in page coordinates, otherwise everything that is
  /// colored.
  String write(List<Shape> shapes, {Rect? area}) {
    final box =
        area ??
        shapes
            .map((shape) => ShapePainter.boundsForExport(page, shape))
            .reduce((a, b) => a.expandToInclude(b));
    final body = _capture(1, () => _roots(shapes));
    final fonts = isInline || pdf != null
        ? null
        : googleFontsUrl(visibleIn(page, shapes));
    final width = numberText(box.width);
    final height = numberText(box.height);
    final view = '${numberText(box.left)} ${numberText(box.top)}';
    return [
      '<svg xmlns="http://www.w3.org/2000/svg"'
          '${'$body$_defs'.contains('xlink:') ? ' xmlns:xlink="http://www.w3.org/1999/xlink"' : ''}'
          ' width="$width" height="$height" viewBox="$view $width $height"'
          // Browsers round the size in the layout. With a thin line, the length
          // would shrink along otherwise.
          '${isInline ? ' preserveAspectRatio="none"' : ''}>',
      if (fonts != null)
        '  <style>@import url("${fonts.replaceAll('&', '&amp;')}");</style>',
      if (_defs.isNotEmpty) '  <defs>\n$_defs  </defs>',
      if (body.isNotEmpty) body.trimRight(),
      '</svg>',
    ].join('\n');
  }

  // --- Writing --------------------------------------------------------------

  String get _indent => '  ' * _depth;

  String _tag(String name, _Attrs attrs) => [
    '<$name',
    for (final MapEntry(:key, :value) in attrs.entries)
      if (value != null) '$key="${_escape(value)}"',
  ].join(' ');

  void _leaf(String name, _Attrs attrs, [String? text]) => _out.writeln(
    '$_indent${_tag(name, attrs)}${text == null ? '/>' : '>$text</$name>'}',
  );

  void _nest(String name, _Attrs attrs, void Function() inner) {
    final body = _capture(_depth + 1, inner);
    if (body.isEmpty) return;
    _out.write('$_indent${_tag(name, attrs)}>\n$body$_indent</$name>\n');
  }

  /// Group, but only if it has an effect.
  void _group(_Attrs attrs, void Function() inner) =>
      attrs.values.every((value) => value == null)
      ? inner()
      : _nest('g', attrs, inner);

  String _capture(int depth, void Function() inner) {
    final (out, before) = (_out, _depth);
    _out = StringBuffer();
    _depth = depth;
    inner();
    final result = '$_out';
    _out = out;
    _depth = before;
    return result;
  }

  /// Reference to a definition.
  String _define(String name, String tag, _Attrs attrs, void Function() inner) {
    final body = _capture(3, inner);
    final key = '${_tag(tag, attrs)}>$body';
    final id = _ids[key] ??= () {
      final id = '$idPrefix$name-${_ids.length + 1}';
      _defs.write(
        '    ${_tag(tag, {'id': id, ...attrs})}>\n$body    </$tag>\n',
      );
      return id;
    }();
    return 'url(#$id)';
  }

  static String _escape(String text) => text
      // XML does not allow control characters.
      .replaceAll(RegExp(r'[\x00-\x08\x0B\x0C\x0E-\x1F]'), ' ')
      .replaceAll('&', '&amp;')
      .replaceAll('<', '&lt;')
      .replaceAll('>', '&gt;')
      .replaceAll('"', '&quot;');

  static String? _matrix(Matrix2D m) => m.isIdentity
      ? null
      : 'matrix(${[
          for (final v in [m.a, m.b, m.c, m.d]) numberText(v, digits: 6),
          for (final v in [m.e, m.f]) numberText(v),
        ].join(' ')})';

  static _Attrs _rect(Rect r) => {
    'x': numberText(r.left),
    'y': numberText(r.top),
    'width': numberText(r.width),
    'height': numberText(r.height),
  };

  // --- Shapes ---------------------------------------------------------------

  void _roots(List<Shape> shapes) {
    for (final (i, shape) in shapes.indexed) {
      _rootId = shape.id;
      _inLayer(() => _roots(shapes.sublist(0, i + 1)), () => _shape(shape));
    }
  }

  void _shape(Shape shape) {
    if (shape.id == _stopAt) _stopped = true;
    if (_stopped || shape.hidden) return;
    if (_within case final area?
        when !ShapePainter.boundsForExport(
          page,
          shape,
          overflow: true,
        ).overlaps(area)) {
      return;
    }
    _backdrop(shape);
    if (shape.opacity == 0) return;
    final blend = shape.json['blendMode'];
    final blur = pdf == null ? shape.layerBlur : 0.0;
    void content() => _content(shape);
    final mask = pdf == null ? shape.svgMask : null;
    final isLayer =
        shape.opacity < 1 ||
        shape.blendMode != BlendMode.srcOver ||
        blur > 0 ||
        mask != null;
    _group({
      'opacity': shape.opacity < 1 ? numberText(shape.opacity) : null,
      'style': shape.blendMode == BlendMode.srcOver
          ? null
          : 'mix-blend-mode: $blend',
      'filter': blur > 0
          ? _filter('blur', shape, () {
              _leaf('feGaussianBlur', {'stdDeviation': numberText(blur)});
            })
          : null,
      'mask': mask == null ? null : _svgMask(shape, mask),
    }, () => isLayer ? _inLayer(content, content) : content());
  }

  void _content(Shape shape) {
    if (pdf != null && (shape.layerBlur > 0 || _needsRaster(shape))) {
      return _rasterized(shape);
    }
    final drops = [...shape.shadows.where((s) => !s.inner)];
    final inner = [...shape.shadows.where((s) => s.inner)];
    final isBoard = shape.type == ShapeType.frame;
    final merged = drops.isEmpty && inner.isEmpty && _merged(shape);
    if (merged) return;
    // For text, the stroke belongs to the outline, the shadow lies on both.
    final onStrokes = shape.type == ShapeType.text;
    if (pdf != null) {
      if (drops.isNotEmpty) _dropShadowParts(shape, drops);
      _body(shape);
      if (_stopped) return;
      if (onStrokes) {
        _strokes(shape);
        _textGaps(shape);
      }
      if (inner.isNotEmpty) _raster(shape, ShapePart.innerShadows);
      if (!onStrokes) _strokes(shape);
      return;
    }
    void body() => _group(
      {
        'filter': inner.isEmpty
            ? null
            : _filter(
                'inner-shadow',
                shape,
                () => _innerShadows(
                  inner,
                  isOpaque: _isOpaque(shape) || _isOpaqueText(shape),
                ),
              ),
      },
      () {
        _body(shape);
        if (onStrokes && !_stopped) _strokes(shape);
      },
    );
    _group(
      {
        'filter': drops.isEmpty
            ? null
            : _filter(
                'shadow',
                shape,
                () => _dropShadows(drops, isOpaque: _isOpaque(shape)),
              ),
      },
      () {
        body();
        // For boards, the stroke is outside the shadow, as in Penpot.
        if (!isBoard && !onStrokes && !_stopped) _strokes(shape);
      },
    );
    if (isBoard && !_stopped) _strokes(shape);
  }

  // --- Background blur ------------------------------------------------------

  static const int _maxLevel = 2;

  /// The shape that is currently being output, without its parents.
  String _rootId = '';

  /// What lies behind this shape is being written once more, as far as it
  /// touches [_within].
  String? _stopAt;
  bool _stopped = false;
  Rect? _within;
  int _level = 0;

  /// Writes the layer that we are currently in once more.
  void Function()? _replay;

  void _inLayer(void Function() replay, void Function() draw) {
    final before = _replay;
    _replay = replay;
    draw();
    _replay = before;
  }

  /// SVG filters only see their own content. So everything that lies below the
  /// shape is there once more, blurred and clipped to its outline. Structure as
  /// in [ShapePainter].
  void _backdrop(Shape shape) {
    final replay = _replay;
    if (replay == null ||
        _level == _maxLevel ||
        shape.type == ShapeType.svgRaw ||
        shape.backgroundBlur <= 0) {
      return;
    }
    if (pdf != null) return _raster(shape, ShapePart.backdrop);
    final sigma = shape.backgroundSigma;
    final area = ShapePainter.boundsForExport(
      page,
      shape,
      overflow: true,
    ).inflate(sigma * 3);

    final (stopAt, stopped, within) = (_stopAt, _stopped, _within);
    final rootId = _rootId;
    _stopAt = shape.id;
    _stopped = false;
    _within = area;
    _level++;
    final behind = _capture(_depth + 2, replay);
    _level--;
    _stopAt = stopAt;
    _stopped = stopped;
    _within = within;
    _rootId = rootId;
    if (behind.isEmpty) return;

    final blur = _define('backdrop', 'filter', {
      'filterUnits': 'userSpaceOnUse',
      ..._rect(area),
      'color-interpolation-filters': 'sRGB',
    }, () => _leaf('feGaussianBlur', {'stdDeviation': numberText(sigma)}));
    _group({
      'mask': _backdropMask(shape),
    }, () => _group({'filter': blur}, () => _out.write(behind)));
  }

  /// Fill with stroke, even if both are transparent.
  String _backdropMask(Shape shape) {
    final isText = shape.type == ShapeType.text;
    final reach = ShapePainter.strokeReach(shape);
    final area = ShapePainter.boundsForExport(page, shape, overflow: true);
    const white = {'fill': '#ffffff'};
    return _define(
      'behind',
      'mask',
      {'maskUnits': 'userSpaceOnUse', ..._rect(area.inflate(1))},
      () {
        final line = {
          'stroke': reach > 0 ? '#ffffff' : null,
          'stroke-width': reach > 0 ? numberText(reach * 2) : null,
        };
        if (isText) return _textLayer(shape, (_) => {...white, ...line}, 0);
        final (tag, attrs) = _geometry(shape);
        _leaf(tag, {
          ...attrs,
          'clip-rule': null,
          ...white,
          ...line,
          'transform': _matrix(shape.matrix),
        });
      },
    );
  }

  // --- Images in the PDF ----------------------------------------------------

  /// Not all embedded SVG can be resolved, and not every font has a file.
  bool _needsRaster(Shape shape) =>
      shape.svgMask != null ||
      shape.fills.any((fill) => fill.svg != null) ||
      shape.strokes.any((stroke) => stroke.source.svg != null) ||
      shape.type == ShapeType.svgRaw && !pdf!.vectors.containsKey(shape.id) ||
      shape.type == ShapeType.text && !pdf!.fonts.canWrite(shape);

  void _raster(Shape shape, ShapePart part) {
    final area = ShapePainter.boundsForExport(
      page,
      shape,
      overflow: true,
    ).inflate(1);
    _leaf('image', {
      'href': pdf!._raster((
        page: page,
        part: part,
        shapeId: shape.id,
        rootId: _rootId,
        area: area,
      )),
      ..._rect(area),
      'preserveAspectRatio': 'none',
    });
  }

  /// The whole shape as an image. Text lies above it invisibly, so that it can
  /// be searched and copied.
  void _rasterized(Shape shape) {
    _raster(shape, ShapePart.content);
    if (shape.type == ShapeType.text) {
      _textLayer(shape, (_) => const {'fill': 'none'}, 0);
      _blanks(shape);
    }
  }

  /// Emoji and the like as an image, the other characters are real text.
  void _textGaps(Shape shape) {
    if (pdf == null || shape.type != ShapeType.text) return;
    if (pdf!.fonts.glyphsOf(shape).gaps.isEmpty) return;
    _raster(shape, ShapePart.textGaps);
    _blanks(shape);
  }

  /// A shadow without a blur is an area too, all others become an image.
  void _dropShadowParts(Shape shape, List<ShadowSpec> drops) {
    final isPlain = switch (shape.type) {
      ShapeType.rect ||
      ShapeType.circle ||
      ShapeType.path ||
      ShapeType.boolean => true,
      ShapeType.text => pdf!.fonts.glyphsOf(shape).gaps.isEmpty,
      _ => false,
    };
    if (!isPlain ||
        drops.any((drop) => drop.sigma > 0 || drop.spread != 0) ||
        [
          ...shape.fills,
          for (final stroke in shape.strokes) stroke.source,
        ].any((source) => source.isTexture)) {
      return _raster(shape, ShapePart.dropShadows);
    }
    for (final drop in drops.reversed) {
      _group(
        {
          'opacity': drop.color.a < 1 ? numberText(drop.color.a) : null,
          'transform': _matrix(
            Matrix2D(1, 0, 0, 1, drop.offset.dx, drop.offset.dy),
          ),
        },
        () {
          _silhouette = hexOf(drop.color);
          _body(shape);
          _strokes(shape);
          _silhouette = null;
        },
      );
    }
  }

  void _children(Iterable<String> ids) =>
      ids.map((id) => page[id]).nonNulls.forEach(_shape);

  /// Fills and children.
  void _body(Shape shape) {
    switch (shape.type) {
      case ShapeType.group when shape.isMaskedGroup:
        _masked(shape);
      case ShapeType.group:
        _children(shape.children);
      case ShapeType.frame:
        _group(
          {'clip-path': shape.clipsContent ? _clip(shape, moved: true) : null},
          () {
            _fills(shape);
            _children(page.paintOrderOf(shape));
          },
        );
      case ShapeType.text:
        _text(shape);
      case ShapeType.svgRaw:
        _raw(shape);
      case ShapeType.boolean ||
          ShapeType.rect ||
          ShapeType.path ||
          ShapeType.circle ||
          ShapeType.image:
        _fills(shape);
    }
  }

  void _masked(Shape group) {
    final mask = page[group.children.firstOrNull ?? ''];
    if (mask == null) return;
    final area = ShapePainter.boundsForExport(page, mask);
    // For the mask, only the form counts.
    final layer = _replay;
    _replay = null;
    final reference = _define(
      'mask',
      'mask',
      {
        'maskUnits': 'userSpaceOnUse',
        ..._rect(area),
        'style': 'mask-type: alpha',
      },
      () {
        if (mask.hidden) return;
        _group(
          {'opacity': mask.opacity < 1 ? numberText(mask.opacity) : null},
          () {
            if (pdf != null && _needsRaster(mask)) return _rasterized(mask);
            _body(mask);
            _strokes(mask);
            _textGaps(mask);
          },
        );
      },
    );
    _replay = layer;
    void masked() => _children(group.children.skip(1));
    _group({'mask': reference}, () => _inLayer(masked, masked));
  }

  /// Luminance mask that is already there as SVG.
  String _svgMask(Shape shape, SvgMask mask) => _define('mask', 'mask', {
    'maskUnits': 'userSpaceOnUse',
    ..._rect(Shape.boundsOf(Shape.cornersOf(mask.area, shape.matrix))),
  }, () => _markup(shape.matrix.multiply(mask.matrix), mask.content));

  void _markup(Matrix2D matrix, String content) => _out.writeln(
    '$_indent<g transform="${matrix.toSvg()}">$content</g>',
  );

  /// Embedded SVG keeps its text.
  void _raw(Shape shape) {
    if (pdf?.vectors[shape.id] case final vectors?) {
      return _vectors(shape, vectors);
    }
    final svg = svgMarkup(page, shape);
    if (svg == null) return;
    final box = svg.box;
    _group({'transform': _matrix(shape.matrix)}, () {
      _leaf('svg', {
        ..._rect(shape.selrect),
        'viewBox':
            '${numberText(box.left)} ${numberText(box.top)} '
            '${numberText(box.width)} ${numberText(box.height)}',
        'preserveAspectRatio': 'none',
        'overflow': svg.clips ? null : 'visible',
      }, svg.inner);
    });
  }

  void _vectors(Shape shape, Vectors vectors) {
    final (:rootId, :size, :clips, page: inner) = vectors;
    final box = shape.selrect;
    final place = Matrix2D(
      box.width / size.width,
      0,
      0,
      box.height / size.height,
      box.left,
      box.top,
    );
    _group(
      {
        'transform': _matrix(shape.matrix.multiply(place)),
        'clip-path': clips
            ? _define('clip', 'clipPath', const {}, () {
                _leaf('rect', _rect(Offset.zero & size));
              })
            : null,
      },
      () {
        // Inside, coordinates of its own apply.
        final (outer, within) = (page, _within);
        page = inner;
        _within = null;
        _shape(inner[rootId]!);
        page = outer;
        _within = within;
      },
    );
  }

  // --- Outline --------------------------------------------------------------

  /// Element for the outline, before the rotation of the shape.
  (String, _Attrs) _geometry(Shape shape) {
    final box = shape.selrect;
    if (shape.type == ShapeType.circle) {
      return (
        'ellipse',
        {
          'cx': numberText(box.center.dx),
          'cy': numberText(box.center.dy),
          'rx': numberText(box.width / 2),
          'ry': numberText(box.height / 2),
        },
      );
    }
    if (shape.isPathLike) {
      return (
        'path',
        {
          'd': _pathData(shape.pathData!.map(shape.inverseMatrix.apply)),
          'fill-rule': shape.evenOdd ? 'evenodd' : null,
          'clip-rule': shape.evenOdd ? 'evenodd' : null,
        },
      );
    }
    final [r1, r2, r3, r4] = shape.radii;
    if (r1 == r2 && r2 == r3 && r3 == r4) {
      final radius = math.min(r1, box.shortestSide / 2);
      return (
        'rect',
        {..._rect(box), 'rx': radius > 0 ? numberText(radius) : null},
      );
    }
    return (
      'path',
      {
        'd': Outline.roundedRect(
          RRect.fromRectAndCorners(
            box,
            topLeft: Radius.circular(r1),
            topRight: Radius.circular(r2),
            bottomRight: Radius.circular(r3),
            bottomLeft: Radius.circular(r4),
          ),
        ),
      },
    );
  }

  static String _pathData(PathData path) {
    final out = StringBuffer();
    String at(double x, double y) => '${numberText(x)} ${numberText(y)}';
    for (final s in path.segments) {
      out.write(switch (s.type) {
        SegmentType.move => 'M${at(s.x, s.y)}',
        SegmentType.line => 'L${at(s.x, s.y)}',
        SegmentType.curve =>
          'C${at(s.c1x, s.c1y)} ${at(s.c2x, s.c2y)} ${at(s.x, s.y)}',
        SegmentType.close => 'Z',
      });
    }
    return '$out';
  }

  /// Clips to the outline. With [moved] including the rotation, otherwise the
  /// element that refers to it is rotated.
  String _clip(Shape shape, {bool moved = false}) =>
      _define('clip', 'clipPath', const {}, () {
        final (tag, attrs) = _geometry(shape);
        _leaf(tag, {
          ...attrs,
          'fill-rule': null,
          if (moved) 'transform': _matrix(shape.matrix),
        });
      });

  // --- Colors ---------------------------------------------------------------

  /// Color or gradient for `fill` or `stroke`.
  /// Color for everything, while a shadow is being written.
  String? _silhouette;

  _Attrs _paint(String key, PaintSource? source, Rect box) {
    if (_silhouette case final color?) {
      // Translucent things cast a full shadow too.
      final isVisible = (source?.color?.a ?? source?.opacity ?? 0) > 0;
      return {key: isVisible ? color : 'none'};
    }
    if (source?.gradient case final gradient?) {
      return {key: _gradient(gradient, box)};
    }
    if (source?.svg case final svg?) {
      return {
        key: _svgPaint(svg),
        '$key-opacity': svg is SvgPattern && svg.opacity < 1
            ? numberText(svg.opacity)
            : null,
      };
    }
    final color = source?.color;
    return {
      key: color == null ? 'none' : hexOf(color),
      '$key-opacity': color != null && color.a < 0.9995
          ? numberText(color.a)
          : null,
    };
  }

  String _svgPaint(SvgPaint paint) => switch (paint) {
    SvgPattern(:final tile, :final content) => _define('pattern', 'pattern', {
      'patternUnits': 'userSpaceOnUse',
      'width': numberText(tile.width, digits: 6),
      'height': numberText(tile.height, digits: 6),
      'patternTransform': paint.matrix.toSvg(),
    }, () => _markup(Matrix2D.identity, content)),
    SvgGradient(:final radial, :final from, :final to) => _define(
      'gradient',
      radial ? 'radialGradient' : 'linearGradient',
      {
        'gradientUnits': 'userSpaceOnUse',
        for (final (key, value) in [
          if (radial) ...[
            ('cx', to.dx),
            ('cy', to.dy),
            ('fx', from.dx),
            ('fy', from.dy),
            ('r', paint.radius),
          ] else ...[
            ('x1', from.dx),
            ('y1', from.dy),
            ('x2', to.dx),
            ('y2', to.dy),
          ],
        ])
          key: numberText(value, digits: 6),
        'spreadMethod': switch (paint.spread) {
          TileMode.repeated => 'repeat',
          TileMode.mirror => 'reflect',
          _ => null,
        },
        'gradientTransform': paint.matrix.toSvg(),
      },
      () => _stops(paint.colors, paint.offsets),
    ),
  };

  void _stops(List<Color> colors, List<double> offsets) {
    for (final (i, color) in colors.indexed) {
      _leaf('stop', {
        'offset': numberText(offsets[i]),
        'stop-color': hexOf(color),
        'stop-opacity': color.a < 0.9995 ? numberText(color.a) : null,
      });
    }
  }

  String _gradient(GradientSpec g, Rect box) {
    final (start, end) = Matrix2D.unit(box).gradientLine(g.start, g.end);
    return _define(
      'gradient',
      g.radial ? 'radialGradient' : 'linearGradient',
      {
        'gradientUnits': 'userSpaceOnUse',
        if (g.radial) ...{
          'cx': '0',
          'cy': '0',
          'r': '1',
          'gradientTransform': _matrix(radialMatrix(g, box)),
        } else ...{
          'x1': numberText(start.dx),
          'y1': numberText(start.dy),
          'x2': numberText(end.dx),
          'y2': numberText(end.dy),
        },
      },
      () => _stops(g.colors, g.offsets),
    );
  }

  void _fills(Shape shape) {
    final (tag, attrs) = _geometry(shape);
    final transform = _matrix(shape.matrix);
    for (final fill in shape.fills.reversed) {
      if (!fill.isVisible) continue;
      if (fill.image case final image?) {
        _group({
          'transform': transform,
          'clip-path': _clip(shape),
        }, () => _image(image, shape.selrect, fill.opacity));
      } else {
        _leaf(tag, {
          ...attrs,
          'clip-rule': null,
          ..._paint('fill', fill, shape.selrect),
          'transform': transform,
        });
      }
    }
  }

  void _image(ImageRef ref, Rect box, double opacity) {
    final target = ref.targetIn(box);
    final url = imageUrl(ref.id);
    if (url == null) {
      _leaf('rect', {
        ..._rect(target),
        'fill': '#8f9da3',
        'fill-opacity': numberText(0.25 * opacity),
      });
      return;
    }
    _leaf('image', {
      'href': url,
      ..._rect(target),
      'preserveAspectRatio': ref.keepAspectRatio ? 'xMidYMid slice' : 'none',
      'opacity': opacity < 1 ? numberText(opacity) : null,
    });
  }

  // --- Strokes --------------------------------------------------------------

  static bool _isOpen(Shape shape) =>
      shape.isPathLike && shape.pathData!.isOpen;

  /// A fill with a centered stroke fits into one element.
  bool _merged(Shape shape) {
    if (shape.isContainer && shape.type != ShapeType.boolean ||
        shape.type == ShapeType.text ||
        shape.type == ShapeType.svgRaw) {
      return false;
    }
    final fill = shape.fills.singleOrNull;
    final stroke = shape.strokes.singleOrNull;
    if (fill == null ||
        fill.image != null ||
        stroke == null ||
        stroke.sides != null ||
        stroke.hasMarkers ||
        stroke.capStart != stroke.capEnd ||
        !_isOpen(shape) && stroke.alignment != StrokeAlignment.center) {
      return false;
    }
    final (tag, attrs) = _geometry(shape);
    _leaf(tag, {
      ...attrs,
      'clip-rule': null,
      ..._paint('fill', fill, shape.selrect),
      ..._strokeAttrs(shape, stroke, stroke.width),
      'transform': _matrix(shape.matrix),
    });
    return true;
  }

  _Attrs _strokeAttrs(Shape shape, StrokeSpec stroke, double width) {
    final svg = asJson(shape.json['svgAttrs']);
    final both = stroke.capStart == stroke.capEnd ? stroke.capStart : null;
    final dotted = stroke.style == StrokeStyle.dotted;
    final cap = dotted || svg?['strokeLinecap'] == 'round' || both == 'round'
        ? 'round'
        : both == 'square'
        ? 'square'
        : null;
    return {
      ..._paint('stroke', stroke.source, shape.selrect),
      'stroke-width': numberText(width),
      'stroke-linecap': cap,
      'stroke-linejoin': switch (svg?['strokeLinejoin']) {
        final String join when join == 'round' || join == 'bevel' => join,
        _ => null,
      },
      'stroke-dasharray': switch (stroke.style) {
        StrokeStyle.solid => null,
        StrokeStyle.dotted => '0 ${numberText(stroke.width + 5)}',
        _ => (stroke.pattern?.steps ?? stroke.dashes(stroke.width))
            .map(numberText)
            .join(' '),
      },
      'stroke-dashoffset': switch (stroke.pattern) {
        (steps: _, :final offset) when offset != 0 => numberText(offset),
        _ => null,
      },
    };
  }

  void _strokes(Shape shape) {
    // The strokes of embedded SVG are already in its text.
    if (shape.type == ShapeType.group || shape.type == ShapeType.svgRaw) return;
    for (final stroke in shape.strokes.reversed) {
      if (shape.type == ShapeType.text) {
        _text(shape, stroke: stroke);
      } else if (stroke.sides != null) {
        _sideStroke(shape, stroke);
      } else {
        _stroke(shape, stroke);
      }
    }
  }

  void _stroke(Shape shape, StrokeSpec stroke) {
    final open = _isOpen(shape);
    final alignment = open ? StrokeAlignment.center : stroke.alignment;
    // Inside and outside: double width, and hide the wrong half.
    final width = alignment == StrokeAlignment.center
        ? stroke.width
        : stroke.width * 2;
    final (tag, attrs) = _geometry(shape);
    final transform = _matrix(shape.matrix);
    void line(String? transform) => _leaf(tag, {
      ...attrs,
      'fill-rule': null,
      'clip-rule': null,
      'fill': 'none',
      ..._strokeAttrs(shape, stroke, width),
      'clip-path': switch (alignment) {
        StrokeAlignment.inner => _clip(shape),
        StrokeAlignment.outer when _canCutOut(shape) => _cutOut(
          shape,
          width * 4 + 1,
        ),
        _ => null,
      },
      'mask': alignment == StrokeAlignment.outer && !_canCutOut(shape)
          ? _outside(shape, width * 4 + 1)
          : null,
      'transform': transform,
    });
    final ends = open
        ? linePathEnds(ShapeGeometry.of(shape).path, stroke)
        : null;
    if (ends == null) return line(transform);
    _group({'transform': transform}, () {
      line(null);
      _leaf('path', {
        'd': ends.data,
        ..._paint('fill', stroke.source, shape.selrect),
      });
    });
  }

  /// With simple outlines, a PDF works without a mask, that prints sharper.
  bool _canCutOut(Shape shape) => pdf != null && !shape.isPathLike;

  /// Clips to everything outside the outline.
  String _cutOut(Shape shape, double reach) =>
      _define('outside', 'clipPath', const {}, () {
        final outline = Outline(isEvenOdd: true)
          ..addRect(shape.selrect.inflate(reach));
        final [r1, r2, r3, r4] = shape.radii;
        final box = shape.selrect;
        outline.addRRect(
          shape.type == ShapeType.circle
              ? RRect.fromRectXY(box, box.width / 2, box.height / 2)
              : RRect.fromRectAndCorners(
                  box,
                  topLeft: Radius.circular(r1),
                  topRight: Radius.circular(r2),
                  bottomRight: Radius.circular(r3),
                  bottomLeft: Radius.circular(r4),
                ),
        );
        _leaf('path', {'d': outline.data, 'clip-rule': 'evenodd'});
      });

  /// Hides everything inside the outline.
  String _outside(Shape shape, double reach) {
    final area = _rect(shape.selrect.inflate(reach));
    return _define(
      'outside',
      'mask',
      {'maskUnits': 'userSpaceOnUse', ...area},
      () {
        _leaf('rect', {...area, 'fill': '#ffffff'});
        final (tag, attrs) = _geometry(shape);
        _leaf(tag, {...attrs, 'clip-rule': null, 'fill': '#000000'});
      },
    );
  }

  void _sideStroke(Shape shape, StrokeSpec stroke) {
    final (shape: outline, :clips) = SideStrokes.of(
      shape.selrect,
      shape.radii,
      stroke,
      profile: SideStrokes.profileOf(shape.strokes),
    ).parts;
    void path(String? transform) => _leaf('path', {
      'd': outline.data,
      'fill-rule': outline.isEvenOdd ? 'evenodd' : null,
      ..._paint('fill', stroke.source, shape.selrect),
      'transform': transform,
    });
    final transform = _matrix(shape.matrix);
    if (clips.isEmpty) return path(transform);
    void clipped(int depth) => depth == clips.length
        ? path(null)
        : _nest('g', {
            'clip-path': _define('clip', 'clipPath', const {}, () {
              _leaf('path', {
                'd': clips[depth].data,
                'clip-rule': clips[depth].isEvenOdd ? 'evenodd' : null,
              });
            }),
            if (depth == 0) 'transform': transform,
          }, () => clipped(depth + 1));
    clipped(0);
  }

  // --- Shadows and blur -----------------------------------------------------

  String _filter(String name, Shape shape, void Function() steps) {
    final area = ShapePainter.boundsForExport(
      page,
      shape,
      overflow: true,
    ).inflate(shape.layerBlur + 2);
    return _define(name, 'filter', {
      'filterUnits': 'userSpaceOnUse',
      ..._rect(area),
      'color-interpolation-filters': 'sRGB',
    }, steps);
  }

  /// Full opacity wherever there is something.
  static const String _solid = '0 0 0 0 0 0 0 0 0 0 0 0 0 0 0 0 0 0 127 0';

  /// With an opaque fill, the silhouette is right already and keeps its soft
  /// edges. Otherwise translucent things cast a full shadow too.
  static bool _isOpaque(Shape shape) =>
      shape.type != ShapeType.group &&
      shape.type != ShapeType.text &&
      shape.fills.any(
        (fill) =>
            fill.color?.a == 1 ||
            (fill.gradient?.colors.every((color) => color.a == 1) ?? false),
      );

  static bool _isOpaqueText(Shape shape) =>
      shape.type == ShapeType.text &&
      shape.text.paragraphs.every(
        (paragraph) => paragraph.spans.every(
          (span) => span.fills.any((fill) => fill.color?.a == 1),
        ),
      );

  static String _tint(Color color) => [
    for (final channel in [color.r, color.g, color.b])
      '0 0 0 0 ${numberText(channel)}',
    '0 0 0 ${numberText(color.a)} 0',
  ].join(' ');

  void _spread(double by, {required bool grows, required String? from}) {
    if (by == 0) return;
    _leaf('feMorphology', {
      'in': from,
      'operator': grows ? 'dilate' : 'erode',
      'radius': numberText(by.abs()),
    });
  }

  void _shift(ShadowSpec shadow, {required String? from}) {
    // An offset of 0 holds the chain together even without a blur.
    if (shadow.offset != Offset.zero || shadow.sigma == 0) {
      _leaf('feOffset', {
        'in': from,
        'dx': numberText(shadow.offset.dx),
        'dy': numberText(shadow.offset.dy),
      });
    }
    if (shadow.sigma > 0) {
      _leaf('feGaussianBlur', {
        'in': shadow.offset == Offset.zero ? from : null,
        'stdDeviation': numberText(shadow.sigma),
      });
    }
  }

  void _dropShadows(List<ShadowSpec> shadows, {required bool isOpaque}) {
    for (final (i, shadow) in shadows.indexed) {
      if (!isOpaque) {
        _leaf('feColorMatrix', {'in': 'SourceAlpha', 'values': _solid});
      }
      final from = isOpaque ? 'SourceAlpha' : null;
      _spread(shadow.spread, grows: shadow.spread > 0, from: from);
      _shift(shadow, from: shadow.spread == 0 ? from : null);
      _leaf('feColorMatrix', {
        'values': _tint(shadow.color),
        'result': 'shadow-$i',
      });
    }
    _nest('feMerge', const {}, () {
      // The first shadow is on top.
      for (var i = shadows.length - 1; i >= 0; i--) {
        _leaf('feMergeNode', {'in': 'shadow-$i'});
      }
      _leaf('feMergeNode', const {'in': 'SourceGraphic'});
    });
  }

  void _innerShadows(List<ShadowSpec> shadows, {required bool isOpaque}) {
    if (!isOpaque) {
      _leaf('feColorMatrix', {
        'in': 'SourceAlpha',
        'values': _solid,
        'result': 'solid',
      });
    }
    final from = isOpaque ? 'SourceAlpha' : 'solid';
    for (final (i, shadow) in shadows.indexed) {
      _spread(shadow.spread, grows: shadow.spread < 0, from: from);
      _shift(shadow, from: shadow.spread == 0 ? from : null);
      // What the shifted outline leaves free lies in the shadow.
      _leaf('feComposite', {
        'in2': from,
        'operator': 'arithmetic',
        'k2': '-1',
        'k3': '1',
      });
      _leaf('feColorMatrix', {
        'values': _tint(shadow.color),
        'result': 'shadow-$i',
      });
    }
    _nest('feMerge', const {}, () {
      _leaf('feMergeNode', const {'in': 'SourceGraphic'});
      for (var i = shadows.length - 1; i >= 0; i--) {
        _leaf('feMergeNode', {'in': 'shadow-$i'});
      }
    });
  }

  // --- Text -----------------------------------------------------------------

  /// Fills from back to front or a stroke.
  void _text(Shape shape, {StrokeSpec? stroke}) {
    if (stroke == null) {
      var layers = 0;
      for (final paragraph in shape.text.paragraphs) {
        for (final span in paragraph.spans) {
          layers = math.max(layers, span.fills.length);
        }
      }
      for (var i = layers - 1; i >= 0; i--) {
        _textLayer(shape, (fill) => _paint('fill', fill, shape.selrect), i);
      }
      return;
    }
    final isCentered = stroke.alignment == StrokeAlignment.center;
    final line = {
      'fill': 'none',
      ..._strokeAttrs(shape, stroke, stroke.width * (isCentered ? 1 : 2)),
      'stroke-dasharray': null,
    };
    void draw() => _textLayer(shape, (_) => line, 0);
    if (isCentered) return draw();
    // Double width, and the characters hide the wrong half.
    _group({'mask': _lettersMask(shape, stroke)}, draw);
  }

  String _lettersMask(Shape shape, StrokeSpec stroke) {
    final isInner = stroke.alignment == StrokeAlignment.inner;
    final text = TextLayout.build(shape).extent.shift(shape.selrect.topLeft);
    final area = _rect(
      Shape.boundsOf(Shape.cornersOf(text, shape.matrix)).inflate(
        shape.text.maxFontSize + stroke.outset * 4 + 1,
      ),
    );
    return _define(
      'letters',
      'mask',
      {'maskUnits': 'userSpaceOnUse', ...area},
      () {
        if (!isInner) _leaf('rect', {...area, 'fill': '#ffffff'});
        final fill = {'fill': isInner ? '#ffffff' : '#000000'};
        _textLayer(shape, (_) => fill, 0);
      },
    );
  }

  void _textLayer(
    Shape shape,
    _Attrs Function(PaintSource? fill) paint,
    int index,
  ) {
    final layout = TextLayout.build(shape, fillIndex: index);
    final transform = _matrix(shape.matrix);
    if (pdf != null) {
      _group({'transform': transform}, () {
        _glyphLayer(shape, layout, paint, index);
        _markers(shape, layout, paint);
      });
      return;
    }
    final origin = shape.selrect.topLeft;
    final pieces = <(TextFragment, _Attrs)>[
      for (final piece in layout.fragments)
        (
          piece,
          {
            'font-family': cssFontFamily(
              piece.span.fontId,
              piece.span.fontFamily,
            ).replaceAll('"', "'"),
            'font-size': numberText(piece.span.fontSize),
            'font-weight': piece.span.fontWeight == 400
                ? null
                : '${piece.span.fontWeight}',
            'font-style': piece.span.italic ? 'italic' : null,
            'letter-spacing': piece.span.letterSpacing == 0
                ? null
                : numberText(piece.span.letterSpacing),
            'text-decoration': piece.span.decoration == 'none'
                ? null
                : piece.span.decoration,
            'direction': piece.rtl ? 'rtl' : null,
            ...paint(piece.span.fills.elementAtOrNull(index)),
          },
        ),
    ];
    if (pieces.isNotEmpty) {
      // What applies to all is only there once.
      final common = {
        for (final MapEntry(:key, :value) in pieces.first.$2.entries)
          if (value != null && pieces.every((piece) => piece.$2[key] == value))
            key: value,
      };
      _Attrs place(TextFragment piece) => {
        'x': numberText(origin.dx + (piece.rtl ? piece.right : piece.left)),
        'y': numberText(origin.dy + piece.baseline),
      };
      final single = pieces.length == 1;
      final text = StringBuffer();
      for (final (piece, attrs) in pieces) {
        final content = _escape(piece.text);
        text.write(
          single
              ? content
              : '${_tag('tspan', {...place(piece), for (final MapEntry(:key, :value) in attrs.entries)
                  if (!common.containsKey(key)) key: value})}>$content</tspan>',
        );
      }
      _leaf('text', {
        if (single) ...place(pieces.first.$1),
        ...common,
        'transform': transform,
        'xml:space': 'preserve',
      }, '$text');
    }
    if (layout.markers.isEmpty) return;
    _group({'transform': transform}, () => _markers(shape, layout, paint));
  }

  void _markers(
    Shape shape,
    TextLayout layout,
    _Attrs Function(PaintSource? fill) paint,
  ) {
    final origin = shape.selrect.topLeft;
    for (final marker in layout.markers) {
      _leaf('circle', {
        'cx': numberText(origin.dx + marker.center.dx),
        'cy': numberText(origin.dy + marker.center.dy),
        'r': numberText(marker.radius),
        ...paint(marker.fill),
      });
    }
  }

  /// A PDF has no text system: here every glyph gets its place.
  void _glyphLayer(
    Shape shape,
    TextLayout layout,
    _Attrs Function(PaintSource? fill) paint,
    int index,
  ) {
    final fonts = pdf!.fonts;
    final origin = shape.selrect.topLeft;
    _Attrs paintOf(TextSpanData span) =>
        paint(span.fills.elementAtOrNull(index));
    for (final run in fonts.glyphsOf(shape).runs) {
      final span = run.piece.span;
      final growth = run.face.growthAt(span.fontSize);
      _glyphRun(run.clusters, origin, {
        'font': fonts.nameOf(run.face.font),
        'font-size': numberText(span.fontSize),
        'growth': growth > 0 ? numberText(growth) : null,
        'lean': run.face.slanted ? numberText(run.face.lean) : null,
        'direction': run.rtl ? 'rtl' : null,
        'y': numberText(origin.dy + run.piece.baseline),
        ...paintOf(span),
      });
    }
    for (final piece in layout.fragments) {
      _decoration(piece, paintOf(piece.span), origin, index);
    }
  }

  /// Invisible characters where an image shows the gaps in the text, so that
  /// they can be copied.
  void _blanks(Shape shape) {
    final gaps = pdf!.fonts.glyphsOf(shape).gaps;
    if (gaps.isEmpty) return;
    final origin = shape.selrect.topLeft;
    final (font, blank) = pdf!.fonts.blank;
    _group({'transform': _matrix(shape.matrix)}, () {
      for (final gap in gaps) {
        _glyphRun(
          [
            GlyphCluster(gap.text, [
              (glyph: blank, at: Offset(gap.area.left, gap.baseline)),
            ]),
          ],
          origin,
          {
            'font': font,
            'font-size': numberText(gap.area.height),
            'y': numberText(origin.dy + gap.baseline),
            'fill': 'none',
          },
        );
      }
    });
  }

  void _glyphRun(List<GlyphCluster> clusters, Offset origin, _Attrs attrs) {
    _leaf(
      'text',
      {
        ...attrs,
        'glyphs': [
          for (final cluster in clusters)
            [
              for (final (:glyph, :at) in cluster.glyphs)
                '$glyph ${numberText(origin.dx + at.dx)} '
                    '${numberText(origin.dy + at.dy)}',
            ].join(','),
        ].join(';'),
        'lengths': clusters.map((cluster) => cluster.text.length).join(' '),
        'xml:space': 'preserve',
      },
      _escape(clusters.map((cluster) => cluster.text).join()),
    );
  }

  /// Underlines and strikethroughs are areas of their own in the PDF. With a
  /// gradient they have its first color, as on the canvas.
  void _decoration(TextFragment piece, _Attrs attrs, Offset origin, int index) {
    final span = piece.span;
    final value = attrs['stroke'] ?? attrs['fill'];
    if (span.decoration == 'none' || value == 'none') return;
    final metrics = FontFiles.facesOf(span)?.first?.font.metrics;
    if (metrics == null) return;
    final line = span.decoration == 'line-through'
        ? metrics.strikeout
        : metrics.underline;
    final middle = piece.lineBaseline + line.middle * span.fontSize;
    final gradient = span.fills.elementAtOrNull(index)?.gradient;
    _leaf('rect', {
      ..._rect(
        Rect.fromLTRB(
          origin.dx + piece.left,
          origin.dy + middle - line.thickness * span.fontSize / 2,
          origin.dx + piece.right,
          origin.dy + middle + line.thickness * span.fontSize / 2,
        ),
      ),
      if (value!.startsWith('#')) ...{
        'fill': value,
        'fill-opacity': attrs['stroke-opacity'] ?? attrs['fill-opacity'],
      } else if (gradient != null)
        'fill': hexOf(gradient.colors.first),
    });
  }
}
