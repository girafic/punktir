import 'dart:math' as math;
import 'dart:typed_data';
import 'dart:ui';

import 'package:xml/xml.dart';

import '../format/glyph_outlines.dart';
import '../format/json_utils.dart';
import '../model/matrix2d.dart';
import '../model/path_data.dart';
import '../model/svg_path.dart';
import 'pdf_file.dart';
import 'pdf_image.dart';
import 'true_type.dart';

/// Everything a PDF is made of. Can be sent to another isolate.
class PdfSource {
  const PdfSource({
    required this.title,
    required this.created,
    required this.pages,
    required this.images,
    required this.fonts,
  });

  final String title;
  final DateTime created;

  /// Every page as SVG, written by `SvgExport` for a PDF.
  final List<String> pages;

  /// Images by their address in the SVG.
  final Map<String, PdfImage> images;

  /// Font files by the name the SVG uses for them.
  final Map<String, Uint8List> fonts;
}

/// Points per unit: 96 units are one inch, as in the browser.
const double _points = 0.75;

/// Without `UserUnit`, a page may not be larger.
const double _maxPagePoints = 14400;

/// Writes a PDF with real areas, lines and fonts from SVG.
///
/// It only understands what `SvgExport` writes. Filters are not part of it,
/// they are already there as an image.
Uint8List writePdf(PdfSource source) => _PdfWriter(source).write();

typedef _Attrs = Map<String, String>;

/// A content stream: a page or a group.
class _Content {
  _Content(this.view);

  final StringBuffer out = StringBuffer();

  /// From the current system to that of the stream. Gradients count from there.
  Matrix2D matrix = Matrix2D.identity;

  /// What is visible at most in the current system.
  Rect view;
}

/// Characters with the glyphs that show them, in page coordinates.
typedef _Cluster = ({
  String text,
  List<({int glyph, double x, double y})> glyphs,
});

class _Font {
  _Font(Uint8List bytes, this.name, this.id) : font = TrueTypeFont(bytes);

  final TrueTypeFont font;
  final String name;
  final int id;

  late final GlyphOutlines outlines = GlyphOutlines(font);
  final Set<int> used = {};

  /// Used glyph → the text behind it.
  final Map<int, String> texts = {};

  /// Assigns text to the glyphs of [cluster]. `false` if someone who copies
  /// would get something else.
  bool explain(_Cluster cluster) {
    final (:text, :glyphs) = cluster;
    for (final (i, (:glyph, x: _, y: _)) in glyphs.indexed) {
      used.add(glyph);
      if (texts.containsKey(glyph)) continue;
      final own = font.runeOf(glyph);
      if (glyphs.length == 1 &&
          text.runes.length == 1 &&
          font.glyphOf(text.runes.first) == glyph) {
        texts[glyph] = text;
      } else if (own != null) {
        texts[glyph] = String.fromCharCode(own);
      } else if (i == 0) {
        texts[glyph] = text;
      }
    }
    return glyphs.length == 1 && texts[glyphs.first.glyph] == text;
  }
}

class _PdfWriter {
  _PdfWriter(this.source);

  final PdfSource source;
  final PdfFile _file = PdfFile();

  late final int _resources = _file.reserve();
  late final int _tree = _file.reserve();

  /// Content → name under which it is in the shared resources.
  final Map<String, String> _states = {};
  final Map<String, (String name, int id)> _patterns = {};
  final Map<String, (String name, int id)> _objects = {};
  final Map<String, _Font> _fonts = {};
  int _forms = 0;

  _Content _content = _Content(Rect.zero);
  Map<String, XmlElement> _definitions = const {};

  void _line(String text) => _content.out.writeln(text);

  Uint8List write() {
    final pages = [for (final svg in source.pages) _page(svg)];
    _fonts.values.forEach(_writeFont);
    String names(Iterable<(String, int)> entries) =>
        [for (final (name, id) in entries) '/$name $id 0 R'].join(' ');
    _file
      ..set(
        _resources,
        '<< /ProcSet [/PDF /Text /ImageB /ImageC] '
        '/ExtGState << ${[for (final MapEntry(:key, :value) in _states.entries) '/$value << $key >>'].join(' ')} >> '
        '/Pattern << ${names(_patterns.values)} >> '
        '/XObject << ${names(_objects.values)} >> '
        '/Font << ${names(_fonts.values.map((f) => (f.name, f.id)))} >> >>',
      )
      ..set(
        _tree,
        '<< /Type /Pages /Count ${pages.length} '
        '/Kids [${pages.map((id) => '$id 0 R').join(' ')}] >>',
      );
    final title = PdfFile.text(source.title);
    return _file.finish(
      catalog: _file.add(
        '<< /Type /Catalog /Pages $_tree 0 R '
        '/ViewerPreferences << /DisplayDocTitle true >> >>',
      ),
      info: _file.add(
        '<< /Title $title /Producer ${PdfFile.text('Punktir')} '
        '/CreationDate (${_date(source.created)}) >>',
      ),
    );
  }

  static String _date(DateTime time) {
    String two(int value) => '$value'.padLeft(2, '0');
    final t = time.toUtc();
    return 'D:${t.year}${two(t.month)}${two(t.day)}'
        '${two(t.hour)}${two(t.minute)}${two(t.second)}Z';
  }

  // --- Pages and groups -----------------------------------------------------

  int _page(String svg) {
    final root = XmlDocument.parse(svg).rootElement;
    final [left, top, width, height] = _numbers(root.getAttribute('viewBox')!);
    _definitions = {
      for (final defs in root.childElements)
        if (defs.name.local == 'defs')
          for (final definition in defs.childElements)
            definition.getAttribute('id')!: definition,
    };
    final longest = math.max(width, height) * _points;
    final unit = math.max(1, (longest / _maxPagePoints).ceil());
    final scale = _points / unit;
    final page = Matrix2D(
      scale,
      0,
      0,
      -scale,
      -left * scale,
      (top + height) * scale,
    );
    _content = _Content(Rect.fromLTWH(left, top, width, height))..matrix = page;
    _line('${_matrix(page)} cm');
    root.childElements.where((e) => e.name.local != 'defs').forEach(_node);
    final body = _file.addStream('', '${_content.out}'.codeUnits);
    return _file.add(
      '<< /Type /Page /Parent $_tree 0 R '
      '/MediaBox [0 0 ${_n(width * scale)} ${_n(height * scale)}] '
      '${unit > 1 ? '/UserUnit $unit ' : ''}'
      '/Resources $_resources 0 R /Contents $body 0 R '
      '/Group << /S /Transparency /CS /DeviceRGB /I true >> >>',
    );
  }

  /// Draws [draw] into a group that appears as a whole.
  int _form(void Function() draw, {Rect? box, String space = 'DeviceRGB'}) {
    final before = _content;
    final view = box ?? before.view;
    _content = _Content(view);
    draw();
    final body = '${_content.out}'.codeUnits;
    _content = before;
    return _file.addStream(
      '/Type /XObject /Subtype /Form /FormType 1 '
      '/BBox [${_n(view.left)} ${_n(view.top)} ${_n(view.right)} ${_n(view.bottom)}] '
      '/Resources $_resources 0 R '
      '/Group << /S /Transparency /CS /$space /I true >>',
      body,
    );
  }

  String _nameOf(int form) {
    final name = 'X${++_forms}';
    _objects['form $form'] = (name, form);
    return name;
  }

  /// State with [entries], for example an opacity.
  void _state(String entries) =>
      _line('/${_states[entries] ??= 'G${_states.length + 1}'} gs');

  void _opacity(double value) {
    if (value < 0.9995) _state('/ca ${_n(value)} /CA ${_n(value)}');
  }

  /// [draw] with the state before and after it.
  void _saved(void Function() draw) {
    final (matrix, view) = (_content.matrix, _content.view);
    _line('q');
    draw();
    _line('Q');
    _content
      ..matrix = matrix
      ..view = view;
  }

  void _transform(Matrix2D m) {
    if (m.isIdentity) return;
    _line('${_matrix(m)} cm');
    final back = m.inverted();
    final view = _content.view;
    final corners = [
      for (final corner in [
        view.topLeft,
        view.topRight,
        view.bottomRight,
        view.bottomLeft,
      ])
        back.apply(corner),
    ];
    _content
      ..matrix = _content.matrix.multiply(m)
      ..view = Rect.fromLTRB(
        corners.map((p) => p.dx).reduce(math.min),
        corners.map((p) => p.dy).reduce(math.min),
        corners.map((p) => p.dx).reduce(math.max),
        corners.map((p) => p.dy).reduce(math.max),
      );
  }

  // --- Elements -------------------------------------------------------------

  static _Attrs _attrsOf(XmlElement element) => {
    for (final attribute in element.attributes)
      attribute.name.qualified: attribute.value,
  };

  void _node(XmlElement element) {
    final attrs = _attrsOf(element);
    final tag = element.name.local;
    void draw() {
      switch (tag) {
        case 'g':
          element.childElements.forEach(_node);
        case 'image':
          _image(attrs);
        case 'text':
          _text(element, attrs);
        default:
          _shape(tag, attrs);
      }
    }

    final transform = _matrixOf(attrs['transform']);
    final clip = _definition(attrs['clip-path']);
    final mask = _definition(attrs['mask']);
    final blend = attrs['style']?.split(':').last.trim();
    // For an image, the opacity takes effect directly.
    final opacity = tag == 'image' ? 1.0 : _number(attrs['opacity'], 1);
    if (transform.isIdentity &&
        clip == null &&
        mask == null &&
        blend == null &&
        opacity == 1) {
      return draw();
    }
    _saved(() {
      _transform(transform);
      if (clip != null) _clip(clip);
      if (mask == null && blend == null && opacity == 1) return draw();
      final group = _nameOf(_form(draw));
      if (mask != null) _mask(mask);
      if (blend != null) _state('/BM /${_blendName(blend)}');
      _opacity(opacity);
      _line('/$group Do');
    });
  }

  /// `color-dodge` is called `ColorDodge` here.
  static String _blendName(String css) => [
    for (final word in css.split('-'))
      '${word[0].toUpperCase()}${word.substring(1)}',
  ].join();

  XmlElement? _definition(String? reference) => reference == null
      ? null
      : _definitions[RegExp(r'url\(#(.+)\)').firstMatch(reference)?[1]];

  void _clip(XmlElement clip) {
    final paths = [
      for (final child in clip.childElements)
        _pathOf(
          child.name.local,
          _attrsOf(child),
        ).map(_matrixOf(child.getAttribute('transform')).apply),
    ];
    final evenOdd = clip.childElements.any(
      (child) => child.getAttribute('clip-rule') == 'evenodd',
    );
    // An empty outline leaves nothing.
    if (paths.every((path) => path.isEmpty)) _line('0 0 0 0 re');
    paths.forEach(_outline);
    _line(evenOdd ? 'W* n' : 'W n');
  }

  void _mask(XmlElement mask) {
    final attrs = _attrsOf(mask);
    final isAlpha = attrs['style']?.contains('alpha') ?? false;
    final form = _form(
      () => mask.childElements.forEach(_node),
      box: _rectOf(attrs),
    );
    _softMask(form, isAlpha: isAlpha);
  }

  void _softMask(int form, {required bool isAlpha}) => _state(
    '/SMask << /Type /Mask /S /${isAlpha ? 'Alpha' : 'Luminosity'} '
    '/G $form 0 R >>',
  );

  void _shape(String tag, _Attrs attrs) {
    final path = _pathOf(tag, attrs);
    if (path.isEmpty) return;
    _painted(attrs['fill'] ?? '#000000', _number(attrs['fill-opacity'], 1), () {
      _outline(path);
      _line(attrs['fill-rule'] == 'evenodd' ? 'f*' : 'f');
    });
    _painted(attrs['stroke'], _number(attrs['stroke-opacity'], 1), () {
      _strokeStyle(attrs);
      _outline(path);
      _line('S');
    }, stroke: true);
  }

  void _strokeStyle(_Attrs attrs) {
    final cap = switch (attrs['stroke-linecap']) {
      'round' => 1,
      'square' => 2,
      _ => 0,
    };
    final join = switch (attrs['stroke-linejoin']) {
      'round' => 1,
      'bevel' => 2,
      _ => 0,
    };
    final dashes = attrs['stroke-dasharray'];
    _line(
      '${_n(_number(attrs['stroke-width'], 1))} w $cap J $join j 4 M'
      '${dashes == null ? '' : ' [${_numbers(dashes).map(_n).join(' ')}] ${_n(_number(attrs['stroke-dashoffset'], 0))} d'}',
    );
  }

  // --- Outlines -------------------------------------------------------------

  /// Outline of an element, without its `transform`.
  static PathData _pathOf(String tag, _Attrs attrs) {
    switch (tag) {
      case 'path':
        return parseSvgPath(attrs['d'] ?? '');
      case 'rect':
        final rect = _rectOf(attrs);
        final radius = math.min(_number(attrs['rx'], 0), rect.shortestSide / 2);
        return rect.isEmpty
            ? PathData(const [])
            : _roundedRect(rect, radius, radius);
      case 'circle' || 'ellipse':
        final r = _number(attrs['r'], 0);
        final rect = Rect.fromCenter(
          center: Offset(_number(attrs['cx'], 0), _number(attrs['cy'], 0)),
          width: 2 * _number(attrs['rx'], r),
          height: 2 * _number(attrs['ry'], r),
        );
        return rect.isEmpty
            ? PathData(const [])
            : _roundedRect(rect, rect.width / 2, rect.height / 2);
    }
    return PathData(const []);
  }

  /// From radii of half the sides on, it is an ellipse. It starts where SVG
  /// starts too, how dashes fall on it depends on this.
  static PathData _roundedRect(Rect r, double rx, double ry) {
    if (rx <= 0 || ry <= 0) {
      return PathData([
        PathSegment.move(r.left, r.top),
        PathSegment.line(r.right, r.top),
        PathSegment.line(r.right, r.bottom),
        PathSegment.line(r.left, r.bottom),
        const PathSegment.close(),
      ]);
    }
    // The handles of a curve that matches a quarter circle are this far away.
    const k = 0.5522847498;
    final (kx, ky) = (rx * (1 - k), ry * (1 - k));
    final isEllipse = rx * 2 >= r.width && ry * 2 >= r.height;
    final right = [
      PathSegment.curve(
        r.right - kx,
        r.top,
        r.right,
        r.top + ky,
        r.right,
        r.top + ry, //
      ),
      PathSegment.line(r.right, r.bottom - ry),
      PathSegment.curve(
        r.right,
        r.bottom - ky,
        r.right - kx,
        r.bottom, //
        r.right - rx,
        r.bottom,
      ),
      PathSegment.line(r.left + rx, r.bottom),
      PathSegment.curve(
        r.left + kx,
        r.bottom,
        r.left,
        r.bottom - ky, //
        r.left,
        r.bottom - ry,
      ),
      PathSegment.line(r.left, r.top + ry),
      PathSegment.curve(
        r.left,
        r.top + ky,
        r.left + kx,
        r.top,
        r.left + rx,
        r.top, //
      ),
    ];
    if (!isEllipse) {
      return PathData([
        PathSegment.move(r.left + rx, r.top),
        PathSegment.line(r.right - rx, r.top),
        ...right,
        const PathSegment.close(),
      ]);
    }
    // Ellipses start at the middle on the right.
    final curves = [
      for (final segment in right)
        if (segment.type == SegmentType.curve) segment,
    ];
    return PathData([
      PathSegment.move(r.right, r.center.dy),
      ...curves.skip(1),
      curves.first,
      const PathSegment.close(),
    ]);
  }

  void _outline(PathData path) {
    for (final s in path.segments) {
      _line(switch (s.type) {
        SegmentType.move => '${_n(s.x)} ${_n(s.y)} m',
        SegmentType.line => '${_n(s.x)} ${_n(s.y)} l',
        SegmentType.curve =>
          '${_n(s.c1x)} ${_n(s.c1y)} ${_n(s.c2x)} ${_n(s.c2y)} '
              '${_n(s.x)} ${_n(s.y)} c',
        SegmentType.close => 'h',
      });
    }
  }

  // --- Colors ---------------------------------------------------------------

  /// [draw] with the color or gradient [paint], for areas, for lines with
  /// [stroke] and for [both]. Without one it is left out.
  void _painted(
    String? paint,
    double opacity,
    void Function() draw, {
    bool stroke = false,
    bool both = false,
  }) {
    if (paint == null || paint == 'none') return;
    final gradient = _definition(paint);
    _saved(() {
      if (gradient == null) {
        _opacity(opacity);
        if (stroke || both) _line('${_color(paint)} RG');
        if (!stroke) _line('${_color(paint)} rg');
        return draw();
      }
      final stops = _stopsOf(gradient);
      void fill() {
        final name = _pattern(gradient, stops);
        if (stroke || both) _line('/Pattern CS /$name SCN');
        if (!stroke) _line('/Pattern cs /$name scn');
        draw();
      }

      final alphas = {for (final stop in stops) stop.alpha};
      if (alphas.length == 1) {
        _opacity(alphas.single);
        return fill();
      }
      // A gradient of the opacity only exists as a mask. It lies over a group:
      // Chrome applies it twice directly on text.
      final group = _nameOf(_form(fill));
      _softMask(
        _form(() {
          final view = _content.view;
          _line(
            '/Pattern cs /${_pattern(gradient, stops, isAlpha: true)} scn\n'
            '${_n(view.left)} ${_n(view.top)} '
            '${_n(view.width)} ${_n(view.height)} re f',
          );
        }, space: 'DeviceGray'),
        isAlpha: false,
      );
      _line('/$group Do');
    });
  }

  static List<double> _channels(String hex) {
    final value = parseHexColor(hex) ?? const Color(0xFF000000);
    return [value.r, value.g, value.b];
  }

  static String _color(String hex) => _channels(hex).map(_n).join(' ');

  static List<({double at, List<double> color, double alpha})> _stopsOf(
    XmlElement gradient,
  ) => [
    for (final stop in gradient.childElements)
      (
        at: _number(stop.getAttribute('offset'), 0),
        color: _channels(stop.getAttribute('stop-color')!),
        alpha: _number(stop.getAttribute('stop-opacity'), 1),
      ),
  ];

  String _pattern(
    XmlElement gradient,
    List<({double at, List<double> color, double alpha})> stops, {
    bool isAlpha = false,
  }) {
    final attrs = _attrsOf(gradient);
    double number(String key) => _number(attrs[key], 0);
    final isRadial = gradient.name.local == 'radialGradient';
    final coords = isRadial
        ? [
            number('cx'), number('cy'), 0.0, //
            number('cx'), number('cy'), number('r'),
          ]
        : [number('x1'), number('y1'), number('x2'), number('y2')];
    var values = [
      for (final stop in stops)
        (at: stop.at, value: isAlpha ? [stop.alpha] : stop.color),
    ];
    // Without a distance, the last color applies everywhere.
    if (!isRadial && coords[0] == coords[2] && coords[1] == coords[3]) {
      coords[2] += 1;
      values = [values.last];
    }
    final matrix = _content.matrix.multiply(
      _matrixOf(attrs['gradientTransform']),
    );
    final key =
        '/PatternType 2 /Matrix [${_matrix(matrix)}] '
        '/Shading << /ShadingType ${isRadial ? 3 : 2} '
        '/ColorSpace /Device${isAlpha ? 'Gray' : 'RGB'} '
        '/Coords [${coords.map(_n).join(' ')}] '
        '/Function ${_function(values)} /Extend [true true] >>';
    return (_patterns[key] ??= (
      'P${_patterns.length + 1}',
      _file.add('<< /Type /Pattern $key >>'),
    )).$1;
  }

  /// Color per position between 0 and 1, evenly in between.
  static String _function(List<({double at, List<double> value})> stops) {
    String part(List<double> from, List<double> to) =>
        '<< /FunctionType 2 /Domain [0 1] /N 1 '
        '/C0 [${from.map(_n).join(' ')}] /C1 [${to.map(_n).join(' ')}] >>';
    final all = [
      (at: 0.0, value: stops.first.value),
      ...stops,
      (at: 1.0, value: stops.last.value),
    ];
    final parts = <String>[];
    final ends = <double>[];
    for (var i = 1; i < all.length; i++) {
      final (from, to) = (all[i - 1], all[i]);
      // Two colors at one position are a hard edge, not a piece.
      if (to.at - from.at < 1e-5) continue;
      parts.add(part(from.value, to.value));
      ends.add(to.at);
    }
    if (parts.length == 1) return parts.single;
    return '<< /FunctionType 3 /Domain [0 1] /Functions [${parts.join(' ')}] '
        '/Bounds [${ends.take(ends.length - 1).map(_n).join(' ')}] '
        '/Encode [${[for (final _ in parts) '0 1'].join(' ')}] >>';
  }

  // --- Images ---------------------------------------------------------------

  void _image(_Attrs attrs) {
    final box = _rectOf(attrs);
    final href = attrs['href']!;
    final image = source.images[href];
    if (box.isEmpty || image?.width == 0) return;
    final opacity = _number(attrs['opacity'], 1);
    if (image == null) {
      // The same placeholder as on the canvas.
      return _painted('#8f9da3', 0.25 * opacity, () {
        _outline(_roundedRect(box, 0, 0));
        _line('f');
      });
    }
    _saved(() {
      _opacity(opacity);
      var rect = box;
      if (attrs['preserveAspectRatio'] != 'none') {
        final scale = math.max(
          box.width / image.width,
          box.height / image.height,
        );
        rect = Rect.fromCenter(
          center: box.center,
          width: image.width * scale,
          height: image.height * scale,
        );
        _outline(_roundedRect(box, 0, 0));
        _line('W n');
      } else if (image case PdfPixels(:final window)) {
        rect = Rect.fromLTWH(
          box.left + window.left * box.width,
          box.top + window.top * box.height,
          window.width * box.width,
          window.height * box.height,
        );
      }
      // An image fills the square from 0 to 1, its top edge is at 1.
      _line(
        '${_n(rect.width)} 0 0 ${_n(-rect.height)} '
        '${_n(rect.left)} ${_n(rect.bottom)} cm /${_imageName(href, image)} Do',
      );
    });
  }

  String _imageName(String href, PdfImage image) =>
      (_objects[href] ??= ('I${_objects.length + 1}', _writeImage(image))).$1;

  int _writeImage(PdfImage image) {
    String entries(String space) =>
        '/Type /XObject /Subtype /Image /Width ${image.width} '
        '/Height ${image.height} /ColorSpace /$space /BitsPerComponent 8 '
        '/Interpolate true';
    switch (image) {
      case PdfJpeg():
        return _file.addStream(
          entries(image.isGray ? 'DeviceGray' : 'DeviceRGB'),
          image.bytes,
          filter: 'DCTDecode',
        );
      case PdfPixels(:final rgba):
        final count = image.width * image.height;
        final rgb = Uint8List(count * 3);
        final alpha = Uint8List(count);
        var isOpaque = true;
        for (var i = 0; i < count; i++) {
          final a = rgba[i * 4 + 3];
          alpha[i] = a;
          if (a != 255) isOpaque = false;
          // Leave invisible parts black, that packs better.
          if (a == 0) continue;
          rgb[i * 3] = rgba[i * 4];
          rgb[i * 3 + 1] = rgba[i * 4 + 1];
          rgb[i * 3 + 2] = rgba[i * 4 + 2];
        }
        final mask = isOpaque
            ? null
            : _file.addStream(entries('DeviceGray'), alpha);
        return _file.addStream(
          '${entries('DeviceRGB')}${mask == null ? '' : ' /SMask $mask 0 R'}',
          rgb,
        );
    }
  }

  // --- Text -----------------------------------------------------------------

  /// Glyphs with their places, see `SvgExport._glyphRun`.
  void _text(XmlElement element, _Attrs attrs) {
    final clusters = _clustersOf(attrs, element.innerText);
    if (clusters.isEmpty) return;
    final font = _fontOf(attrs['font']!);
    final size = _number(attrs['font-size'], 16);
    final growth = _number(attrs['growth'], 0);
    final lines = _shown(
      font,
      size,
      clusters,
      baseline: _number(attrs['y'], 0),
      lean: _number(attrs['lean'], 0),
      rtl: attrs['direction'] == 'rtl',
    );
    void draw(int mode) =>
        _line('BT /${font.name} ${_n(size)} Tf $mode Tr\n$lines ET');
    final (fill, stroke) = (attrs['fill'], attrs['stroke']);
    if (fill == 'none' && stroke == null) {
      // Invisible above an image: this way it can still be selected.
      _saved(() => draw(3));
      return;
    }
    _painted(fill, _number(attrs['fill-opacity'], 1), () {
      // Synthetic bold has a line of the same color around it.
      if (growth > 0) _line('${_n(growth)} w 4 M');
      draw(growth > 0 ? 2 : 0);
    }, both: growth > 0);
    _painted(stroke, _number(attrs['stroke-opacity'], 1), () {
      _strokeStyle({
        ...attrs,
        'stroke-width': '${_number(attrs['stroke-width'], 1) + growth}',
      });
      draw(1);
    }, stroke: true);
  }

  static List<_Cluster> _clustersOf(_Attrs attrs, String text) {
    final lengths = _numbers(attrs['lengths'] ?? '');
    final groups = (attrs['glyphs'] ?? '').split(';');
    final clusters = <_Cluster>[];
    var at = 0;
    for (final (i, length) in lengths.indexed) {
      final end = at + length.toInt();
      clusters.add((
        text: text.substring(at, end),
        glyphs: [
          for (final glyph in groups[i].split(','))
            if (_numbers(glyph) case [final id, final x, final y])
              (glyph: id.toInt(), x: x, y: y),
        ],
      ));
      at = end;
    }
    return clusters;
  }

  /// Commands that show [clusters]. The page counts downwards, the font
  /// upwards.
  String _shown(
    _Font font,
    double size,
    List<_Cluster> clusters, {
    required double baseline,
    required double lean,
    required bool rtl,
  }) {
    final out = StringBuffer(
      '1 0 ${_n(lean)} -1 ${_n(clusters.first.glyphs.first.x)} ${_n(baseline)} Tm\n',
    );
    var pen = clusters.first.glyphs.first.x;
    var rise = 0.0;
    var line = StringBuffer();
    var isOpen = false;
    void finish() {
      if (isOpen) line.write('>');
      isOpen = false;
      if (line.isNotEmpty) out.writeln('[$line] TJ');
      line = StringBuffer();
    }

    // The glyphs are in the order in which they are seen.
    if (rtl) out.writeln('/ReversedChars BMC');
    for (final cluster in clusters) {
      final isClear = font.explain(cluster);
      if (!isClear) {
        finish();
        out.writeln(
          '/Span << /ActualText ${PdfFile.text(cluster.text)} >> BDC',
        );
      }
      for (final (:glyph, :x, :y) in cluster.glyphs) {
        final height = baseline - y;
        if ((height - rise).abs() > 1e-3) {
          finish();
          out.writeln('${_n(rise = height)} Ts');
        }
        // Only the glyph leans, not its distance from the line.
        final gap = ((pen - x + lean * rise) / size * 1000).round();
        if (gap != 0) {
          if (isOpen) line.write('>');
          isOpen = false;
          line.write(gap);
          pen -= gap * size / 1000;
        }
        if (!isOpen) line.write('<');
        isOpen = true;
        line.write(_hex(font.outlines.idOf(glyph)));
        pen += font.font.advanceOf(glyph) * size / 1000;
      }
      if (!isClear) {
        finish();
        out.writeln('EMC');
      }
    }
    finish();
    if (rise != 0) out.writeln('0 Ts');
    if (rtl) out.writeln('EMC');
    return '$out';
  }

  static String _hex(int value) =>
      value.toRadixString(16).padLeft(4, '0').toUpperCase();

  _Font _fontOf(String name) => _fonts[name] ??= _Font(
    source.fonts[name]!,
    'F${_fonts.length + 1}',
    _file.reserve(),
  );

  void _writeFont(_Font used) {
    final font = used.font;
    final key = _fonts.keys.firstWhere((name) => _fonts[name] == used);
    // Six letters in front mark an incomplete font.
    final sum = used.used.fold(7, (n, glyph) => (n * 31 + glyph) % 0xFFFFFF);
    final tag = String.fromCharCodes([
      for (var i = 0; i < 6; i++) 65 + (sum >> (i * 4)) % 16,
    ]);
    final name = '$tag+$key';
    final isPostScript = used.outlines.isPostScript;
    final int program;
    if (isPostScript) {
      program = _file.addStream(
        '/Subtype /CIDFontType0C',
        used.outlines.cffWith(used.used),
      );
    } else {
      final data = font.subset(used.used);
      program = _file.addStream('/Length1 ${data.length}', data);
    }
    final descriptor = _file.add(
      '<< /Type /FontDescriptor /FontName /$name /Flags 4 '
      '/FontBBox [${font.box.map(_n).join(' ')}] /ItalicAngle 0 '
      '/Ascent ${_n(font.ascent)} /Descent ${_n(font.descent)} '
      '/CapHeight ${_n(font.ascent)} /StemV 80 '
      '/FontFile${isPostScript ? 3 : 2} $program 0 R >>',
    );
    final widths = {
      for (final glyph in used.used.toList()..sort())
        used.outlines.idOf(glyph): font.advanceOf(glyph),
    };
    final descendant = _file.add(
      '<< /Type /Font /Subtype /CIDFontType${isPostScript ? 0 : 2} '
      '/BaseFont /$name '
      '/CIDSystemInfo << /Registry (Adobe) /Ordering (Identity) /Supplement 0 >> '
      '/FontDescriptor $descriptor 0 R '
      '${isPostScript ? '' : '/CIDToGIDMap /Identity '}/DW 0 '
      '/W [${[for (final MapEntry(:key, :value) in widths.entries) '$key [${_n(value)}]'].join(' ')}] >>',
    );
    final unicode = _file.addStream('', _characterMap(used).codeUnits);
    _file.set(
      used.id,
      '<< /Type /Font /Subtype /Type0 /BaseFont /$name /Encoding /Identity-H '
      '/DescendantFonts [$descendant 0 R] /ToUnicode $unicode 0 R >>',
    );
  }

  /// Back from the glyphs to the characters, for copying and searching.
  static String _characterMap(_Font used) {
    final out = StringBuffer(
      '/CIDInit /ProcSet findresource begin\n12 dict begin\nbegincmap\n'
      '/CMapName /Adobe-Identity-UCS def\n/CMapType 2 def\n'
      '1 begincodespacerange\n<0000> <FFFF>\nendcodespacerange\n',
    );
    final entries = [
      for (final MapEntry(key: glyph, value: text) in used.texts.entries)
        '<${_hex(used.outlines.idOf(glyph))}> '
            '<${text.codeUnits.map(_hex).join()}>',
    ];
    // The format does not allow more than a hundred at a time.
    for (var i = 0; i < entries.length; i += 100) {
      final block = entries.skip(i).take(100).toList();
      out.write(
        '${block.length} beginbfchar\n${block.join('\n')}\nendbfchar\n',
      );
    }
    out.write(
      'endcmap\nCMapName currentdict /CMap defineresource pop\nend\nend\n',
    );
    return '$out';
  }

  // --- Numbers --------------------------------------------------------------

  static String _n(double value) => numberText(value, digits: 4);

  static String _matrix(Matrix2D m) => [
    for (final value in [m.a, m.b, m.c, m.d]) numberText(value, digits: 7),
    for (final value in [m.e, m.f]) _n(value),
  ].join(' ');

  static double _number(String? text, double fallback) =>
      text == null ? fallback : double.parse(text);

  static List<double> _numbers(String text) => [
    for (final part in text.trim().split(RegExp(r'[\s,]+')))
      if (part.isNotEmpty) double.parse(part),
  ];

  static Rect _rectOf(_Attrs attrs) => Rect.fromLTWH(
    _number(attrs['x'], 0),
    _number(attrs['y'], 0),
    _number(attrs['width'], 0),
    _number(attrs['height'], 0),
  );

  /// `SvgExport` only writes transforms as `matrix(…)`.
  static Matrix2D _matrixOf(String? text) {
    if (text == null) return Matrix2D.identity;
    final [a, b, c, d, e, f] = _numbers(
      text.substring(text.indexOf('(') + 1, text.indexOf(')')),
    );
    return Matrix2D(a, b, c, d, e, f);
  }
}
