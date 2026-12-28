import 'dart:math' as math;
import 'dart:ui';

import '../format/json_utils.dart';
import '../format/svg_document.dart';
import '../format/svg_nodes.dart';
import 'css_color.dart';
import 'matrix2d.dart';

/// What is only attached to the shape as an attribute from an SVG, because
/// Penpot's own fills, strokes and masks cannot express it. The shape then has
/// something like `svgAttrs.fill: url(#id)`, and `svgDefs` contains the node
/// for it.
///
/// After `shapes/svg_defs.cljs`: `svgTransform` leads from the coordinates of
/// the nodes to those at the time of the import, `svgViewbox` from there to the
/// current frame.
sealed class SvgPaint {
  const SvgPaint(this.matrix, this.opacity);

  /// Own coordinates → coordinates of the shape without its rotation.
  final Matrix2D matrix;
  final double opacity;

  /// Fill or stroke, [prefix] is `fill` or `stroke`.
  static SvgPaint? of(Json shape, Rect box, String prefix) {
    final defs = SvgDefs.of(shape, box);
    final node = defs?.referenced(prefix);
    if (defs == null || node == null) return null;
    final opacity = (svgLength(defs.attrs['$prefix-opacity'], whole: 1) ?? 1)
        .clamp(0.0, 1.0);
    return switch (node['tag']) {
      'linearGradient' ||
      'radialGradient' => SvgGradient._read(defs, node, opacity),
      'pattern' => SvgPattern._read(defs, node, opacity),
      _ => null,
    };
  }
}

/// Gradient that repeats or whose center is shifted.
class SvgGradient extends SvgPaint {
  const SvgGradient._(
    super.matrix,
    super.opacity, {
    required this.radial,
    required this.from,
    required this.to,
    required this.radius,
    required this.spread,
    required this.colors,
    required this.offsets,
  });

  static SvgGradient? _read(SvgDefs defs, Json node, double opacity) {
    final chain = defs.chainOf(node);
    final stops = _stopsOf(chain, opacity);
    if (stops.isEmpty) return null;
    String? value(String key) => chain.attrs[key];
    final inBox = value('gradientUnits') != 'userSpaceOnUse';
    double at(String key, String fallback) =>
        svgLength(
          value(key) ?? fallback,
          whole: inBox
              ? 1
              : key.contains('y')
              ? defs.box.height
              : defs.box.width,
        ) ??
        0;
    final radial = node['tag'] == 'radialGradient';
    final matrix = (inBox ? defs.unitBox : defs.place).multiply(
      svgTransform(value('gradientTransform')),
    );
    final Offset from;
    var to = Offset(at('x2', '100%'), at('y2', '0%'));
    if (radial) {
      to = Offset(at('cx', '50%'), at('cy', '50%'));
      from = Offset(
        value('fx') == null ? to.dx : at('fx', '50%'),
        value('fy') == null ? to.dy : at('fy', '50%'),
      );
    } else {
      // Impeller distorts linear gradients on rectangles wrongly, so the matrix
      // is already part of the points.
      (from, to) = matrix.gradientLine(
        Offset(at('x1', '0%'), at('y1', '0%')),
        to,
      );
      // Without length, the last color applies everywhere.
      if ((to - from).distance < 1e-6) {
        to = from + const Offset(1, 0);
        stops.replaceRange(0, stops.length, [stops.last, stops.last]);
      }
    }
    return SvgGradient._(
      radial ? matrix : Matrix2D.identity,
      opacity,
      radial: radial,
      from: from,
      to: to,
      radius: math.max(at('r', '50%'), 1e-6),
      spread: switch (value('spreadMethod')) {
        'repeat' => TileMode.repeated,
        'reflect' => TileMode.mirror,
        _ => TileMode.clamp,
      },
      colors: [for (final stop in stops) stop.$1],
      offsets: [for (final stop in stops) stop.$2],
    );
  }

  static List<(Color, double)> _stopsOf(SvgChain chain, double opacity) {
    final result = <(Color, double)>[];
    var last = 0.0;
    for (final stop in chain.content.map(asJson).nonNulls) {
      if (stop['tag'] != 'stop') continue;
      final attrs = svgNodeAttrs(stop);
      final color =
          parseCssColor(attrs['stop-color'] ?? 'black') ??
          (hex: '#000000', opacity: 1.0);
      final own = svgLength(attrs['stop-opacity'], whole: 1) ?? 1;
      last = math.max(
        last,
        (svgLength(attrs['offset'], whole: 1) ?? 0).clamp(0.0, 1.0),
      );
      result.add((
        parseHexColor(
          color.hex,
          (color.opacity * own * opacity).clamp(0.0, 1.0),
        )!,
        last,
      ));
    }
    // dart:ui wants at least two.
    if (result.length == 1) result.add(result.first);
    return result;
  }

  final bool radial;

  /// Start of the straight line, or focal point.
  final Offset from;

  /// End of the straight line, or center of the circle.
  final Offset to;
  final double radius;
  final TileMode spread;

  /// [opacity] is already included.
  final List<Color> colors;
  final List<double> offsets;

  Shader get shader => radial
      ? Gradient.radial(
          to,
          radius,
          colors,
          offsets,
          spread,
          matrix.toMatrix4(),
          _focus,
        )
      : Gradient.linear(from, to, colors, offsets, spread, matrix.toMatrix4());

  /// Outside the circle, the point on its edge counts.
  Offset? get _focus {
    final way = from - to;
    if (way.distance < radius * 1e-3) return null;
    return way.distance < radius * 0.99
        ? from
        : to + way * (radius * 0.99 / way.distance);
  }
}

/// Pattern of a tile that repeats in both directions.
class SvgPattern extends SvgPaint {
  SvgPattern._(super.matrix, super.opacity, this.tile, this.content);

  static SvgPattern? _read(SvgDefs defs, Json node, double opacity) {
    final chain = defs.chainOf(node);
    String? value(String key) => chain.attrs[key];
    final inBox = value('patternUnits') != 'userSpaceOnUse';
    final Rect(:width, height: tall) = defs.box;
    double at(String key, double whole) =>
        (svgLength(value(key), whole: inBox ? 1 : whole) ?? 0) *
        (inBox ? whole : 1);
    final tile = Size(at('width', width), at('height', tall));
    if (tile.width <= 0 || tile.height <= 0 || chain.content.isEmpty) {
      return null;
    }
    final corner = Offset(at('x', width), at('y', tall));
    final view = svgNumbers(value('viewBox') ?? '');
    final inner = view.length == 4 && view[2] > 0 && view[3] > 0
        ? _fitted(Rect.fromLTWH(view[0], view[1], view[2], view[3]), tile)
        : value('patternContentUnits') == 'objectBoundingBox'
        ? Matrix2D(width, 0, 0, tall, 0, 0)
        : Matrix2D.identity;
    final body = StringBuffer();
    writeSvgContent({'content': chain.content}, body);
    return SvgPattern._(
      (inBox
              ? Matrix2D(1, 0, 0, 1, defs.box.left, defs.box.top)
              : defs.place)
          .multiply(svgTransform(value('patternTransform')))
          .multiply(Matrix2D(1, 0, 0, 1, corner.dx, corner.dy)),
      opacity,
      tile,
      '${defs.markupFor(node)}<g transform="${inner.toSvg()}">$body</g>',
    );
  }

  static Matrix2D _fitted(Rect view, Size tile) {
    final scale = math.min(tile.width / view.width, tile.height / view.height);
    return Matrix2D(
      scale,
      0,
      0,
      scale,
      (tile.width - view.width * scale) / 2 - view.left * scale,
      (tile.height - view.height * scale) / 2 - view.top * scale,
    );
  }

  final Size tile;

  /// Content of the tile with everything it refers to.
  final String content;

  late final String xml = _document(tile, content);
}

/// Luminance mask.
class SvgMask {
  SvgMask._(this.matrix, this.area, this.space, this.content);

  static SvgMask? of(Json shape, Rect box) {
    final defs = SvgDefs.of(shape, box);
    final node = defs?.referenced('mask');
    if (defs == null || node == null || node['tag'] != 'mask') return null;
    final attrs = svgNodeAttrs(node);
    final inBox = attrs['maskUnits'] != 'userSpaceOnUse';
    double at(String key, double from, double fallback, double whole) {
      final value = attrs[key];
      final own = svgLength(value, whole: inBox ? 1 : whole);
      return own == null
          ? from + fallback * whole
          : inBox
          ? from + own * whole
          : own;
    }

    var area = Rect.fromLTWH(
      at('x', box.left, -0.1, box.width),
      at('y', box.top, -0.1, box.height),
      at('width', 0, 1.2, box.width),
      at('height', 0, 1.2, box.height),
    );
    if (!inBox) {
      final corners = [
        area.topLeft,
        area.topRight,
        area.bottomRight,
        area.bottomLeft,
      ].map(defs.place.apply);
      area = Rect.fromLTRB(
        corners.map((p) => p.dx).reduce(math.min),
        corners.map((p) => p.dy).reduce(math.min),
        corners.map((p) => p.dx).reduce(math.max),
        corners.map((p) => p.dy).reduce(math.max),
      );
    }
    final body = StringBuffer();
    writeSvgContent(node, body);
    return SvgMask._(
      attrs['maskContentUnits'] == 'objectBoundingBox'
          ? defs.unitBox
          : defs.place,
      area,
      box.size,
      '${defs.markupFor(node)}$body',
    );
  }

  /// Coordinates of the content → coordinates of the shape without its
  /// rotation.
  final Matrix2D matrix;

  /// Nothing is visible outside of it, in the coordinates of the shape.
  final Rect area;

  /// Reference for percentages.
  final Size space;
  final String content;

  late final String xml = _document(space, content);
}

/// SVG of its own in which one unit is one pixel.
String _document(Size size, String content) =>
    '<svg xmlns="http://www.w3.org/2000/svg" '
    'xmlns:xlink="http://www.w3.org/1999/xlink" '
    'width="${size.width}" height="${size.height}" '
    'viewBox="0 0 ${size.width} ${size.height}">$content</svg>';

/// `svgAttrs` and `svgDefs` of a shape.
class SvgDefs {
  SvgDefs._(this.attrs, this._nodes, this.box, this.place);

  static SvgDefs? of(Json shape, Rect box) {
    final nodes = asJson(shape['svgDefs']);
    if (nodes == null || nodes.isEmpty || shape['svgAttrs'] == null) {
      return null;
    }
    final view = asJson(shape['svgViewbox']);
    final width = doubleOr(view?['width'], 0);
    final height = doubleOr(view?['height'], 0);
    final sx = width > 0 ? box.width / width : 1.0;
    final sy = height > 0 ? box.height / height : 1.0;
    final into = view == null
        ? Matrix2D.identity
        : Matrix2D(
            sx,
            0,
            0,
            sy,
            box.left - doubleOr(view['x'], 0) * sx,
            box.top - doubleOr(view['y'], 0) * sy,
          );
    final own = switch (shape['svgTransform']) {
      final String text => svgTransform(text),
      final other => Matrix2D.fromJson(other),
    };
    return SvgDefs._(
      svgNodeAttrs({'attrs': shape['svgAttrs']}),
      {
        for (final MapEntry(:key, :value) in nodes.entries)
          if (asJson(value) case final node?)
            plainSvgName(key): {'id': key, ...node},
      },
      box,
      into.multiply(own),
    );
  }

  final Map<String, String> attrs;
  final Map<String, Json> _nodes;
  final Rect box;
  final Matrix2D place;

  /// From 0 to 1 across the whole frame.
  Matrix2D get unitBox => Matrix2D.unit(box);

  /// Node that the attribute [key] refers to.
  Json? referenced(String key) => switch (attrs[key]) {
    final value? when value.startsWith('url(') => _byId(svgReference(value)),
    _ => null,
  };

  /// Penpot rewrites IDs when saving, then the reference no longer matches to
  /// the letter.
  Json? _byId(String? id) => id == null ? null : _nodes[plainSvgName(id)];

  /// All nodes except [own] that its content can refer to.
  String markupFor(Json own) {
    final out = StringBuffer();
    for (final node in _nodes.values) {
      if (!identical(node, own)) writeSvgNode(node, out);
    }
    return out.isEmpty ? '' : '<defs>$out</defs>';
  }

  /// Attributes and content with what comes from other nodes through `href`.
  SvgChain chainOf(Json node) {
    final attrs = <String, String>{};
    var content = const <Object?>[];
    final seen = <Json>{};
    for (Json? next = node; next != null && seen.add(next);) {
      final own = svgNodeAttrs(next);
      own.forEach((key, value) => attrs.putIfAbsent(key, () => value));
      if (content.isEmpty && next['content'] is List) {
        content = next['content']! as List<Object?>;
      }
      next = _byId(svgReference(own['href'] ?? own['xlink:href']));
    }
    return (attrs: attrs, content: content);
  }
}

typedef SvgChain = ({Map<String, String> attrs, List<Object?> content});
