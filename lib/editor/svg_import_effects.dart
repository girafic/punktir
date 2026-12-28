part of 'svg_import.dart';

/// Opacity, filters, clips and masks.
extension _Effects on _Builder {
  /// Opacity, blend mode, filter, clip and mask of [element] on [id]. Returns
  /// the shape that is in the parent.
  ///
  /// [matrix] includes the `transform` of the element.
  String _withEffects(
    SvgElement element,
    String id,
    String parentId,
    Matrix2D matrix,
  ) {
    var result = id;
    if (!_clipping) {
      if (_document.byId[svgReference(element['filter'])] case final filter?
          when filter.tag == 'filter') {
        result = _filtered(id, parentId, filter, matrix);
      }
      final mode = element['mix-blend-mode'];
      final shape = _shapes[result]!;
      _shapes[result] = shape.patched({
        if (element['opacity'] case final value?)
          'opacity': shape.opacity * _opacity(value),
        if (_blendModes.contains(mode)) 'blendMode': mode,
      });
    }
    final needsBox =
        element['clip-path'] != null || !_clipping && element['mask'] != null;
    if (!needsBox) return result;
    final box =
        _boxOf(element) ??
        Shape.boundsOf(_shapes[id]!.points.map(matrix.inverted().apply));
    return _withMasks(element, result, parentId, matrix, box);
  }

  /// Clip and mask of [element]. [box] is the area of what they show, in the
  /// coordinates of [matrix].
  String _withMasks(
    SvgElement element,
    String id,
    String parentId,
    Matrix2D matrix,
    Rect box,
  ) {
    var result = id;
    for (final (key, tag) in const [
      ('clip-path', 'clipPath'),
      ('mask', 'mask'),
    ]) {
      final source = _document.byId[svgReference(element[key])];
      if (source?.tag != tag ||
          tag == 'mask' && _clipping ||
          !_using.add(source!)) {
        continue;
      }
      final clipping = _clipping;
      _clipping = tag == 'clipPath';
      try {
        final units = source[_clipping ? 'clipPathUnits' : 'maskContentUnits'];
        final space = matrix
            .multiply(_clipping ? _transformOf(source) : Matrix2D.identity)
            .multiply(
              units == 'objectBoundingBox'
                  ? Matrix2D(box.width, 0, 0, box.height, box.left, box.top)
                  : Matrix2D.identity,
            );
        var mask = _clipping
            ? _clip(source, space, parentId)
            : _mask(source, space, parentId);
        if (mask == null) {
          final area = _maskArea(source, box);
          result = _keptMask(
            source,
            space,
            Shape.boundsOf(Shape.cornersOf(area, matrix)),
            result,
            parentId,
          );
          continue;
        }
        if (mask.isEmpty) {
          // Nothing in it means that nothing is visible.
          _shapes[result] = _shapes[result]!.patched({'hidden': true});
          continue;
        }
        if (!_clipping) mask = _region(source, mask, parentId, matrix, box);
        mask = _withMasks(source, mask, parentId, matrix, box);
        _clipping = clipping;
        result = _masked(mask, result, parentId);
      } finally {
        _clipping = clipping;
        _using.remove(source);
      }
    }
    return result;
  }

  void _drop(String id) {
    _shapes.remove(id)?.children.forEach(_drop);
  }

  /// Area that [id] colors, without shadows. [to] converts it into other
  /// coordinates without distorting it.
  Rect _extentOf(String id, [Matrix2D to = Matrix2D.identity]) {
    final shape = _shapes[id]!;
    if (shape.type == ShapeType.group) {
      final ids = shape.isMaskedGroup ? shape.children.take(1) : shape.children;
      return ids
          .map((id) => _extentOf(id, to))
          .reduce((a, b) => a.expandToInclude(b));
    }
    final outset = shape.strokes.fold(0.0, (m, s) => math.max(m, s.outset));
    final box = shape.isPathLike
        ? shape.pathData!.map(to.apply).bounds
        : Shape.boundsOf(shape.points.map(to.apply));
    return box.inflate(outset);
  }

  /// Whether the mask shows everything anyway. Figma clips every board to its
  /// size, even if nothing sticks out.
  bool _covers(String mask, String id) {
    final shape = _shapes[mask]!;
    if (shape.type != ShapeType.rect ||
        shape.hasRadius ||
        shape.hidden ||
        shape.opacity < 1 ||
        shape.fills.isEmpty ||
        shape.fills.first.opacity < 1 ||
        shape.fills.first.color == null) {
      return false;
    }
    final area = shape.selrect.inflate(0.01);
    final box = _extentOf(id, shape.inverseMatrix);
    return area.left <= box.left &&
        area.top <= box.top &&
        area.right >= box.right &&
        area.bottom >= box.bottom;
  }

  /// Outlines of a `clipPath`, empty if nothing in it counts.
  String _clip(SvgElement clip, Matrix2D matrix, String parentId) {
    final values = _inherit(clip, _contextOf(clip));
    final id = newId();
    return _single(id, clip, parentId, [
      for (final child in clip.children)
        if (_isOutline(child)) ?_visit(child, values, matrix, id),
    ]);
  }

  /// Groups and images have no place in a clip.
  bool _isOutline(SvgElement element) {
    const outlines = {
      'rect', 'circle', 'ellipse', 'line', 'polyline', 'polygon', 'path', //
      'text',
    };
    return outlines.contains(element.tag) ||
        element.tag == 'use' &&
            outlines.contains(
              _document.byId[svgReference(element['href'])]?.tag,
            );
  }

  /// A single shape needs no group around it.
  String _single(
    String id,
    SvgElement element,
    String parentId,
    List<String> children,
  ) => switch (children) {
    [] => '',
    [final only] => only,
    _ => _group(id, _nameOf(element), parentId, children),
  };

  /// Content of a `mask`, empty if it shows nothing, and `null` if it does not
  /// work with Penpot's own masks.
  String? _mask(SvgElement mask, Matrix2D matrix, String parentId) {
    final id = newId();
    final whole = _single(
      id,
      mask,
      parentId,
      _childrenOf(mask, _inherit(mask, _contextOf(mask)), matrix, id),
    );
    if (whole.isEmpty || mask['mask-type'] == 'alpha') return whole;
    final converted = _hasKept(whole) ? null : _byLight(whole, parentId);
    if (converted == null) _drop(whole);
    return converted;
  }

  /// Clips a mask to its area.
  String _region(
    SvgElement source,
    String mask,
    String parentId,
    Matrix2D matrix,
    Rect box,
  ) {
    final area = _maskArea(source, box);
    return area.width <= 0 || area.height <= 0
        ? mask
        : _within(area, matrix, mask, parentId);
  }

  /// Area of a mask, by default the shape's area and a tenth around it.
  Rect _maskArea(SvgElement source, Rect box) {
    final inUser = source['maskUnits'] == 'userSpaceOnUse';
    double at(String key, String fallback, double whole) =>
        _measure(source[key] ?? fallback, inUser ? whole : 1);
    final area = Rect.fromLTWH(
      at('x', '-10%', _space.width),
      at('y', '-10%', _space.height),
      at('width', '120%', _space.width),
      at('height', '120%', _space.height),
    );
    return inUser
        ? area
        : Rect.fromLTWH(
            box.left + area.left * box.width,
            box.top + area.top * box.height,
            area.width * box.width,
            area.height * box.height,
          );
  }

  // --- Luminance masks ----------------------------------------------------

  /// Penpot's masks only count the opacity, those in SVG usually the luminance.
  /// Here it is turned into opacity. Something dark that covers something
  /// bright does not work that way, it becomes a hole, provided everything has
  /// a single color.
  String? _byLight(String id, String parentId) {
    final leaves = _leavesOf(id).toList();
    for (final (i, leaf) in leaves.indexed) {
      if (!_isDark(leaf)) continue;
      final box = _extentOf(leaf.id);
      if (leaves.take(i).any((s) => _extentOf(s.id).overlaps(box))) {
        return _cutout(id, leaves, parentId);
      }
    }
    for (final leaf in leaves) {
      final fills = [for (final fill in leaf.rawFills) ?_light(fill, 'fill')];
      final strokes = [
        for (final stroke in leaf.rawStrokes) ?_light(stroke, 'stroke'),
      ];
      if (fills.length != leaf.rawFills.length ||
          strokes.length != leaf.rawStrokes.length) {
        return null;
      }
      final content = asJson(leaf.json['content']);
      _shapes[leaf.id] = leaf.patched({
        'fills': fills,
        'strokes': strokes,
        if (leaf.type == ShapeType.text && content != null)
          'content': mapTextNodes(
            content,
            (node) => withNodeFills(
              node,
              (fills) => [for (final fill in fills) ?_light(fill, 'fill')],
            ),
          ),
      });
    }
    return id;
  }

  Iterable<Shape> _leavesOf(String id) sync* {
    final shape = _shapes[id]!;
    if (shape.hidden) return;
    if (shape.type != ShapeType.group) {
      yield shape;
    } else {
      for (final child in shape.children) {
        yield* _leavesOf(child);
      }
    }
  }

  /// Bright areas united, dark ones cut out of them.
  String? _cutout(String id, List<Shape> leaves, String parentId) {
    var loops = <List<Edge>>[];
    for (final leaf in leaves) {
      final fill = leaf.rawFills.singleOrNull;
      final light = _lightOf(fill?['fillColor']);
      if (fill?['fillColor'] == null ||
          leaf.rawStrokes.isNotEmpty ||
          leaf.type == ShapeType.text ||
          leaf.opacity * doubleOr(fill!['fillOpacity'], 1) < 0.99 ||
          light > 0.01 && light < 0.99) {
        return null;
      }
      loops = combineOutlines([
        Outline(loops),
        Outline(
          loopsOf(outlineOf(leaf, (id) => _shapes[id])),
          evenOdd: leaf.isPathLike && leaf.evenOdd,
        ),
      ], light > 0.5 ? BoolKind.union : BoolKind.difference);
    }
    final shape = _pathShape(pathOfLoops(loops));
    if (shape == null) return '';
    final name = _shapes[id]!.name;
    _drop(id);
    return _add(
      shape.patched({
        'name': name,
        'fills': const [_solid],
      }),
      parentId,
    );
  }

  /// Shadows and blurs the way Figma and others write them. Other filters stay
  /// as they are.
  String _filtered(
    String id,
    String parentId,
    SvgElement filter,
    Matrix2D matrix,
  ) {
    final scale = _scaleOf(matrix);
    final shadows = <Json>[];
    var offset = Offset.zero;
    var sigma = 0.0;
    var spread = 0.0;
    var inner = false;
    var blurs = false;
    void push(String color, double opacity) {
      shadows.add({
        'id': newId(),
        'style': inner ? 'inner-shadow' : 'drop-shadow',
        'color': {'color': color, 'opacity': opacity},
        'offsetX': offset.dx * scale,
        'offsetY': offset.dy * scale,
        // Penpot's value is twice the standard deviation.
        'blur': sigma * 2 * scale,
        'spread': spread * scale,
        'hidden': false,
      });
      offset = Offset.zero;
      sigma = 0;
      spread = 0;
      inner = false;
      blurs = false;
    }

    double number(SvgElement e, String key) =>
        svgNumbers(e[key] ?? '').firstOrNull ?? 0;
    for (final step in filter.children) {
      switch (step.tag) {
        case 'feFlood' || 'feBlend' || 'feMerge':
          break;
        case 'feOffset':
          offset = Offset(number(step, 'dx'), number(step, 'dy'));
        case 'feGaussianBlur':
          sigma = number(step, 'stdDeviation');
          blurs = true;
        case 'feMorphology':
          spread = number(step, 'radius');
        case 'feComposite':
          inner = step['operator'] == 'arithmetic';
        case 'feDropShadow':
          offset = Offset(number(step, 'dx'), number(step, 'dy'));
          sigma = number(step, 'stdDeviation');
          final color =
              parseCssColor(step['flood-color'] ?? 'black') ??
              (hex: '#000000', opacity: 1.0);
          push(color.hex, color.opacity * _opacity(step['flood-opacity']));
        case 'feColorMatrix':
          final values = svgNumbers(step['values'] ?? '');
          // With 127, Figma only sharpens the edges.
          if (values.length != 20 || values[18] > 1) break;
          final color = Color.from(
            alpha: 1,
            red: values[4].clamp(0, 1),
            green: values[9].clamp(0, 1),
            blue: values[14].clamp(0, 1),
          );
          push(hexOf(color), values[18].clamp(0, 1));
        default:
          return _keptFilter(filter, matrix, id, parentId);
      }
    }
    final blur = blurs && offset == Offset.zero;
    if (shadows.isEmpty && !blur) {
      return _keptFilter(filter, matrix, id, parentId);
    }
    _shapes[id] = _shapes[id]!.patched({
      // The last shadow is on top, in Penpot it comes first.
      if (shadows.isNotEmpty) 'shadow': shadows.reversed.toList(),
      if (blur)
        'blur': {
          'id': newId(),
          'type': 'layer-blur',
          'value': sigma * scale,
          'hidden': false,
        },
    });
    return id;
  }
}

const Json _solid = {'fillColor': '#000000', 'fillOpacity': 1};

double _lightOf(Object? hex) {
  final color = parseHexColor(hex as String?) ?? const Color(0xFF000000);
  return 0.2125 * color.r + 0.7154 * color.g + 0.0721 * color.b;
}

Iterable<Json> _paintsOf(Shape shape) => [
  ...shape.type == ShapeType.text
      ? commonTextFills(asJson(shape.json['content'])) ?? const []
      : shape.rawFills,
  ...shape.rawStrokes,
];

bool _isDark(Shape shape) => _paintsOf(shape).any((paint) {
  final gradient =
      asJson(paint['fillColorGradient']) ??
      asJson(paint['strokeColorGradient']);
  return gradient == null
      ? _lightOf(paint['fillColor'] ?? paint['strokeColor']) < 0.99
      : asJsonList(
          gradient['stops'],
        ).any((stop) => _lightOf(stop['color']) < 0.99);
});

/// Luminance of an entry as opacity, `null` for images.
Json? _light(Json paint, String prefix) {
  if (paint['${prefix}Image'] != null) return null;
  const white = '#ffffff';
  final gradient = asJson(paint['${prefix}ColorGradient']);
  if (gradient != null) {
    return {
      ...paint,
      '${prefix}ColorGradient': {
        ...gradient,
        'stops': [
          for (final (offset, opacity) in _lightStops(gradient))
            {'color': white, 'opacity': opacity, 'offset': offset},
        ],
      },
    };
  }
  return {
    ...paint,
    '${prefix}Color': white,
    '${prefix}Opacity':
        doubleOr(paint['${prefix}Opacity'], 1) *
        _lightOf(paint['${prefix}Color']),
  };
}

/// If luminance and opacity change at the same time, their product is not
/// linear. Stops are added in between then.
Iterable<(double, double)> _lightStops(Json gradient) sync* {
  (double, double, double)? last;
  for (final stop in asJsonList(gradient['stops'])) {
    final offset = doubleOr(stop['offset'], 0);
    final light = _lightOf(stop['color']);
    final opacity = doubleOr(stop['opacity'], 1);
    if (last case (
      final a,
      final b,
      final c,
    ) when (b - light).abs() > 0.01 && (c - opacity).abs() > 0.01) {
      for (final t in const [0.25, 0.5, 0.75]) {
        yield (
          a + (offset - a) * t,
          (b + (light - b) * t) * (c + (opacity - c) * t),
        );
      }
    }
    yield (offset, light * opacity);
    last = (offset, light, opacity);
  }
}
