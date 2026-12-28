import '../l10n/l10n.dart';

part of 'svg_import.dart';

/// Fills, strokes, gradients and images.
extension _Paint on _Builder {
  // --- Color --------------------------------------------------------------

  String? _painted(
    SvgElement element,
    _Values values,
    Matrix2D matrix,
    String parentId,
  ) {
    // Only paths know round caps on dashes.
    final dotted =
        const {'round', 'square'}.contains(values['stroke-linecap']) &&
        (values['stroke-dasharray'] ?? 'none') != 'none';
    final shape = _shapeOf(element, matrix, asPath: dotted);
    if (shape == null) return null;
    if (_clipping) {
      return _add(
        shape.patched({
          'name': _nameOf(element),
          'fills': const [_solid],
          if (shape.isPathLike && values['clip-rule'] == 'evenodd')
            'svgAttrs': const {'fillRule': 'evenodd'},
        }),
        parentId,
      );
    }
    final box = _outline(element)?.bounds ?? Rect.zero;
    final kept = _Kept();
    // A line has no area.
    final fill = element.tag == 'line'
        ? null
        : _paint('fill', values, box, matrix, shape, kept);
    final stroke = _stroke(element, values, box, matrix, shape, kept);
    final join = values['stroke-linejoin'];
    final attrs = {
      if (shape.isPathLike && values['fill-rule'] == 'evenodd')
        'fillRule': 'evenodd',
      if ((stroke != null || kept.attrs['stroke'] != null) &&
          const {'round', 'bevel'}.contains(join))
        'strokeLinejoin': join,
    };
    final id = _add(
      _withKept(
        shape.patched({
          'name': _nameOf(element),
          'fills': [?fill],
          'strokes': [?stroke],
          if (attrs.isNotEmpty) 'svgAttrs': attrs,
        }),
        kept,
      ),
      parentId,
    );
    final markers = _markers(element, values, matrix, parentId);
    return markers.isEmpty
        ? id
        : _group(newId(), _nameOf(element), parentId, [id, ...markers]);
  }

  double _opacity(String? value) =>
      (svgLength(value, whole: 1) ?? 1).clamp(0.0, 1.0);

  /// Fill or color of the stroke, `null` without one. What cannot be expressed
  /// that way is in [kept] afterwards. Text does not know this.
  Json? _paint(
    String prefix,
    _Values values,
    Rect box,
    Matrix2D matrix,
    Shape shape, [
    _Kept? kept,
  ]) {
    final value = _colorOf(values, prefix);
    if (value == 'none') return null;
    final opacity = _opacity(values['$prefix-opacity']);
    var solid = value;
    if (value.startsWith('url(')) {
      final source = _document.byId[svgReference(value)];
      final paint = switch (source?.tag) {
        'linearGradient' || 'radialGradient' => _gradient(
          prefix,
          source!,
          box,
          matrix,
          shape,
          opacity,
          kept,
        ),
        'pattern' => _pattern(
          prefix,
          source!,
          box,
          matrix,
          shape,
          opacity,
          kept,
        ),
        _ => null,
      };
      if (paint != null || kept?.attrs[prefix] != null) return paint;
      // A fallback color can follow the reference.
      solid = value.substring(value.indexOf(')') + 1).trim();
      if (solid.isEmpty || solid == 'none') return null;
      if (solid.toLowerCase() == 'currentcolor') {
        solid = values['color'] ?? 'black';
      }
    }
    final color = parseCssColor(solid) ?? (hex: '#000000', opacity: 1.0);
    return {
      '${prefix}Color': color.hex,
      '${prefix}Opacity': color.opacity * opacity,
    };
  }

  /// Stroke, or `null` without one. [element] is missing for text.
  Json? _stroke(
    SvgElement? element,
    _Values values,
    Rect box,
    Matrix2D matrix,
    Shape shape, [
    _Kept? kept,
  ]) {
    final scale = element?['vector-effect'] == 'non-scaling-stroke'
        ? 1.0
        : _scaleOf(matrix);
    final width = _measure(values['stroke-width'], _diagonal, 1) * scale;
    if (width <= 0) return null;
    final paint = _paint('stroke', values, box, matrix, shape, kept);
    final inSvg = kept?.attrs['stroke'] != null;
    if (paint == null && !inSvg) return null;
    final steps = _dashesOf(values, scale);
    final shift = steps == null
        ? 0.0
        : _measure(values['stroke-dashoffset'], _diagonal) * scale;
    // Custom strokes in Penpot only have one dash and one gap.
    final simple = steps == null || shift == 0 && _isPair(steps);
    if (!simple && kept == null) _skip(tr('dash patterns on text'));
    if (steps != null && kept != null && (inSvg || !simple)) {
      kept.attrs['strokeDasharray'] = steps.map(numberText).join(' ');
      if (shift != 0) kept.attrs['strokeDashoffset'] = numberText(shift);
    }
    final cap = values['stroke-linecap'];
    final caps = shape.isPathLike && (cap == 'round' || cap == 'square');
    if (paint == null) {
      kept!.attrs['strokeWidth'] = numberText(width);
      if (caps) kept.attrs['strokeLinecap'] = cap!;
      return null;
    }
    final dashed = steps != null && (simple || kept == null);
    return {
      ...paint,
      'strokeWidth': width,
      'strokeAlignment': 'center',
      'strokeStyle': dashed ? 'dashed' : 'solid',
      if (dashed) ...{
        // With round caps, dashes without length become dots.
        'strokeDash': math.max(steps.first, 0.01),
        'strokeGap': steps.elementAtOrNull(1) ?? steps.first,
      },
      if (caps) ...{'strokeCapStart': cap, 'strokeCapEnd': cap},
    };
  }

  /// Whether the same dash and the same gap always alternate.
  static bool _isPair(List<double> steps) {
    final gap = steps.elementAtOrNull(1) ?? steps.first;
    if (steps.length > 1 && steps.length.isOdd && steps.first != gap) {
      return false;
    }
    return steps.indexed.every((s) => s.$2 == (s.$1.isEven ? steps.first : gap));
  }

  /// Dashes and gaps in turn, `null` without them.
  List<double>? _dashesOf(_Values values, double scale) {
    final text = values['stroke-dasharray'] ?? 'none';
    if (text == 'none' || text.isEmpty) return null;
    final lengths = <double>[];
    for (final part in text.split(RegExp(r'[\s,]+'))) {
      final length = _measure(part, _diagonal, -1);
      // With an invalid value the whole pattern does not apply.
      if (length < 0) return null;
      lengths.add(length * scale);
    }
    return lengths.every((length) => length == 0) ? null : lengths;
  }

  /// Gradient in the relative coordinates Penpot uses for it.
  Json? _gradient(
    String prefix,
    SvgElement source,
    Rect box,
    Matrix2D matrix,
    Shape shape,
    double opacity,
    _Kept? kept,
  ) {
    // A gradient can take values and stops from others.
    final chain = <SvgElement>[];
    for (
      SvgElement? next = source;
      next != null && _gradientTags.contains(next.tag) && !chain.contains(next);
      next = _document.byId[svgReference(next['href'])]
    ) {
      chain.add(next);
    }
    String? value(String key) => chain.map((e) => e[key]).nonNulls.firstOrNull;
    // It only takes the position from its own kind.
    String? place(String key) => chain
        .where((e) => e.tag == source.tag)
        .map((e) => e[key])
        .nonNulls
        .firstOrNull;
    final stops = _stops(
      [
        for (final element in chain)
          if (element.children.any((c) => c.tag == 'stop')) element,
      ].firstOrNull,
    );
    if (stops.isEmpty) return null;
    Json solid(Json stop) => {
      '${prefix}Color': stop['color'],
      '${prefix}Opacity': doubleOr(stop['opacity'], 1) * opacity,
    };
    if (stops.length == 1) return solid(stops.single);

    final inBox = value('gradientUnits') != 'userSpaceOnUse';
    if (inBox && (box.width <= 0 || box.height <= 0)) return solid(stops.first);
    double at(String key, String fallback, double whole) =>
        _measure(place(key) ?? fallback, inBox ? 1 : whole);
    final local = shape.inverseMatrix
        .multiply(matrix)
        .multiply(
          inBox
              ? Matrix2D(box.width, 0, 0, box.height, box.left, box.top)
              : Matrix2D.identity,
        )
        .multiply(svgTransform(value('gradientTransform')));

    // Penpot's own gradients always end at the edge and have a center.
    final spread = value('spreadMethod');
    final repeats = spread == 'repeat' || spread == 'reflect';
    void keep(Map<String, double> places) {
      kept!.attrs
        ..[prefix] = kept.add(
          svgNode(
            source.tag,
            {
              for (final MapEntry(:key, :value) in places.entries)
                key: numberText(value, digits: 6),
              'gradientUnits': 'userSpaceOnUse',
              'gradientTransform': local.toSvg(),
              if (repeats) 'spreadMethod': spread,
            },
            [
              for (final stop in stops)
                svgNode('stop', {
                  'offset': '${stop['offset']}',
                  'stop-color': '${stop['color']}',
                  'stop-opacity': '${stop['opacity']}',
                }),
            ],
          ),
        )
        ..['${prefix}Opacity'] = numberText(opacity);
    }

    final Offset start;
    final Offset end;
    var width = 1.0;
    // Penpot measures them in fractions of the shape.
    final into = Matrix2D.unit(shape.selrect).inverted().multiply(local);
    if (source.tag == 'linearGradient') {
      final a = Offset(
        at('x1', '0%', _space.width),
        at('y1', '0%', _space.height),
      );
      final b = Offset(
        at('x2', '100%', _space.width),
        at('y2', '0%', _space.height),
      );
      if (repeats && kept != null && a != b) {
        keep({'x1': a.dx, 'y1': a.dy, 'x2': b.dx, 'y2': b.dy});
        return null;
      }
      final along = b - a;
      if (into.applyLinear(Offset(-along.dy, along.dx)).distance < 1e-9) {
        return solid(stops.last);
      }
      (start, end) = into.gradientLine(a, b);
      if ((end - start).distance < 1e-9) return solid(stops.last);
    } else {
      final r = at('r', '50%', _diagonal);
      final center = Offset(
        at('cx', '50%', _space.width),
        at('cy', '50%', _space.height),
      );
      final focus = Offset(
        place('fx') == null ? center.dx : at('fx', '50%', _space.width),
        place('fy') == null ? center.dy : at('fy', '50%', _space.height),
      );
      // The gradient only starts at an inner circle.
      final from = r <= 0
          ? 0.0
          : (at('fr', '0', _diagonal) / r).clamp(0.0, 1.0);
      if (from > 0) {
        for (final stop in stops) {
          stop['offset'] = from + (stop['offset'] as double) * (1 - from);
        }
      }
      final away = (focus - center).distance > r * 0.01;
      if ((away || repeats) && kept != null && r > 0) {
        keep({
          'cx': center.dx,
          'cy': center.dy,
          'r': r,
          'fx': focus.dx,
          'fy': focus.dy,
        });
        return null;
      }
      if (away) _skip(tr('offset gradients on text'));
      final (:axis, width: across) = into
          .multiply(Matrix2D(r, 0, 0, r, 0, 0))
          .ellipse;
      if (axis.distance < 1e-9) return solid(stops.last);
      start = into.apply(center);
      end = start + axis;
      width = across;
    }
    if (repeats) _skip(tr('repeating gradients on text'));
    return {
      '${prefix}ColorGradient': {
        'type': source.tag == 'linearGradient' ? 'linear' : 'radial',
        'startX': start.dx,
        'startY': start.dy,
        'endX': end.dx,
        'endY': end.dy,
        'width': width,
        'stops': stops,
      },
      '${prefix}Opacity': opacity,
    };
  }

  List<Json> _stops(SvgElement? gradient) {
    final result = <Json>[];
    if (gradient == null) return result;
    final values = _inherit(gradient, _contextOf(gradient));
    var last = 0.0;
    for (final stop in gradient.children) {
      if (stop.tag != 'stop') continue;
      var raw = stop['stop-color'] ?? 'black';
      if (raw == 'inherit') raw = gradient['stop-color'] ?? 'black';
      if (raw.toLowerCase() == 'currentcolor') {
        raw = _inherit(stop, values)['color'] ?? 'black';
      }
      final color = parseCssColor(raw) ?? (hex: '#000000', opacity: 1.0);
      // A stop never lies before the previous one.
      last = math.max(last, _opacity(stop['offset'] ?? '0'));
      result.add({
        'color': color.hex,
        'opacity': color.opacity * _opacity(stop['stop-opacity']),
        'offset': last,
      });
    }
    return result;
  }

  /// Figma writes image fills as a pattern that is exactly one image large.
  Json? _pattern(
    String prefix,
    SvgElement pattern,
    Rect box,
    Matrix2D matrix,
    Shape shape,
    double opacity,
    _Kept? kept,
  ) {
    final only = pattern.children.length == 1 ? pattern.children.single : null;
    final image = only?.tag == 'use'
        ? _document.byId[svgReference(only!['href'])]
        : only;
    final reference = image?.tag == 'image' ? _imageOf(image!) : null;
    final fills =
        pattern['patternUnits'] != 'userSpaceOnUse' &&
        _opacity(pattern['width'] ?? '0') > 0.99 &&
        _opacity(pattern['height'] ?? '0') > 0.99;
    if (reference != null && fills) {
      return {
        ...withImagePaint(const {}, prefix, reference),
        '${prefix}Opacity': opacity,
      };
    }
    if (kept == null) return _skip(tr('patterns on text'));
    _tiled(prefix, pattern, box, matrix, shape, opacity, kept);
    return null;
  }

  /// Pattern of tiles. Size and content are in the units of the file
  /// afterwards, the rest is in the matrix.
  void _tiled(
    String prefix,
    SvgElement source,
    Rect box,
    Matrix2D matrix,
    Shape shape,
    double opacity,
    _Kept kept,
  ) {
    final chain = <SvgElement>[];
    for (
      SvgElement? next = source;
      next != null && next.tag == 'pattern' && !chain.contains(next);
      next = _document.byId[svgReference(next['href'])]
    ) {
      chain.add(next);
    }
    String? value(String key) => chain.map((e) => e[key]).nonNulls.firstOrNull;
    final filled = chain.where((e) => e.children.isNotEmpty).firstOrNull;
    final inBox = value('patternUnits') != 'userSpaceOnUse';
    double at(String key, double whole) => inBox
        ? _measure(value(key), 1) * whole
        : _measure(value(key), whole);
    final all = inBox ? box.size : _space;
    final tile = Rect.fromLTWH(
      at('x', all.width),
      at('y', all.height),
      at('width', all.width),
      at('height', all.height),
    );
    // Without a tile nothing is visible.
    kept.attrs[prefix] = 'none';
    if (filled == null || tile.width <= 0 || tile.height <= 0) return;
    final view = svgNumbers(value('viewBox') ?? '');
    final hasView = view.length == 4 && view[2] > 0 && view[3] > 0;
    final byBox =
        !hasView && value('patternContentUnits') == 'objectBoundingBox';
    final inner = hasView
        ? _fitted(
            Rect.fromLTWH(view[0], view[1], view[2], view[3]),
            Offset.zero & tile.size,
            value('preserveAspectRatio'),
          ).matrix
        : byBox
        ? Matrix2D(box.width, 0, 0, box.height, 0, 0)
        : Matrix2D.identity;
    final local = shape.inverseMatrix
        .multiply(matrix)
        .multiply(inBox ? _shift(box.left, box.top) : Matrix2D.identity)
        .multiply(svgTransform(value('patternTransform')));
    kept.attrs
      ..[prefix] = kept.add(
        svgNode(
          'pattern',
          {
            'x': numberText(tile.left, digits: 6),
            'y': numberText(tile.top, digits: 6),
            'width': numberText(tile.width, digits: 6),
            'height': numberText(tile.height, digits: 6),
            'patternUnits': 'userSpaceOnUse',
            'patternTransform': local.toSvg(),
          },
          [
            _content(
              filled,
              inner,
              kept,
              byBox
                  ? const Size(1, 1)
                  : hasView
                  ? Size(view[2], view[3])
                  : _space,
            ),
          ],
        ),
      )
      ..['${prefix}Opacity'] = numberText(opacity);
  }

  // --- Images -------------------------------------------------------------

  Json? _imageOf(SvgElement element) {
    final href = element['href'];
    final image = file.images[href];
    if (href == null || image == null) return null;
    return _references[href] ??= addImage(image);
  }

  String? _image(SvgElement element, Matrix2D matrix, String parentId) {
    final reference = _imageOf(element);
    if (reference == null) {
      return _skip(
        SvgFile.linkOf(element['href'] ?? '') == null
            ? tr('images that are not embedded in the SVG')
            : tr('linked images that cannot be loaded'),
      );
    }
    final own = file.images[element['href']]!;
    final natural = Size(own.width.toDouble(), own.height.toDouble());
    // If one side is missing, it follows from the aspect ratio.
    final width = svgLength(element['width'], whole: _space.width);
    final height = svgLength(element['height'], whole: _space.height);
    var box = Rect.fromLTWH(
      _x(element, 'x'),
      _y(element, 'y'),
      width ??
          (height == null
              ? natural.width
              : height * natural.width / natural.height),
      height ??
          (width == null
              ? natural.height
              : width * natural.height / natural.width),
    );
    if (box.isEmpty) return null;
    final fit = _fitted(
      Offset.zero & natural,
      box,
      element['preserveAspectRatio'],
    );
    // Penpot only crops images centrally, a mask does everything else.
    final centered =
        fit.slice &&
        !(element['preserveAspectRatio'] ?? '').contains(RegExp('Min|Max'));
    final frame = box;
    if (!centered) {
      box = Rect.fromPoints(
        fit.matrix.apply(Offset.zero),
        fit.matrix.apply(natural.bottomRight(Offset.zero)),
      );
    }
    final id = _add(
      _placed(EditorTool.rect, box, matrix).patched({
        'name': _nameOf(element),
        'fills': [
          withImagePaint(const {}, 'fill', {
            ...reference,
            'keepAspectRatio': centered,
          }),
        ],
      }),
      parentId,
    );
    return fit.slice && !centered ? _within(frame, matrix, id, parentId) : id;
  }
}

/// Color or reference, `currentColor` and references to the path resolved.
String _colorOf(_Values values, String key) {
  final value = values[key] ?? (key == 'fill' ? 'black' : 'none');
  return switch (value.toLowerCase()) {
    'currentcolor' => values['color'] ?? 'black',
    'context-fill' => values['context-fill'] ?? 'none',
    'context-stroke' => values['context-stroke'] ?? 'none',
    _ => value,
  };
}

const Set<String> _gradientTags = {'linearGradient', 'radialGradient'};
