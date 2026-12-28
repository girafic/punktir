import '../l10n/l10n.dart';

part of 'svg_import.dart';

/// What Penpot does not know as a property of its own, but only as an SVG
/// attribute with the nodes for it.
class _Kept {
  final Map<String, String> attrs = {};
  final Json defs = {};

  /// New IDs of elements from the file.
  final Map<String, String> names = {};

  /// Remembers [node] and returns the reference to it.
  String add(Json node) {
    final id = _letters();
    defs[id] = _withId(node, id);
    return 'url(#$id)';
  }

  static Json _withId(Json node, String id) => {
    ...node,
    'attrs': {...?asJson(node['attrs']), 'id': id},
  };

  /// Penpot rewrites keys when reading, for example with digits and capital
  /// letters. Plain lower case letters do not turn into anything else.
  static String _letters() => String.fromCharCodes([
    for (final unit in newId().replaceAll('-', '').codeUnits)
      97 + int.parse(String.fromCharCode(unit), radix: 16),
  ]);
}

extension _Keep on _Builder {
  /// Coordinates of the nodes are those of the shape the way it currently lies.
  Shape _withKept(Shape shape, _Kept kept) => kept.attrs.isEmpty
      ? shape
      : shape.patched({
          'svgAttrs': {...?asJson(shape.json['svgAttrs']), ...kept.attrs},
          if (kept.defs.isNotEmpty) ...{
            'svgDefs': kept.defs,
            'svgViewbox': Shape.rectToJson(shape.selrect),
          },
        });

  /// A group around [id] that carries [kept]. On single shapes, mask and filter
  /// would apply separately to fill and stroke in Penpot.
  String _keptAround(String id, String parentId, _Kept Function(Shape) keep) {
    final group = _group(newId(), _shapes[id]!.name, parentId, [id]);
    _shapes[group] = _withKept(_shapes[group]!, keep(_shapes[group]!));
    // Below a group with SVG attributes, Penpot paints black what has no fill.
    for (final shape in _leavesOf(id).toList()) {
      final attrs = asJson(shape.json['svgAttrs']);
      if (shape.rawFills.isEmpty && attrs?['fill'] == null) {
        _shapes[shape.id] = shape.patched({
          'svgAttrs': {...?attrs, 'fill': 'none'},
        });
      }
    }
    return group;
  }

  /// Whether something in [id] is only there as an SVG attribute.
  bool _hasKept(String id) {
    final shape = _shapes[id]!;
    return shape.json['svgDefs'] != null || shape.children.any(_hasKept);
  }

  // --- Nodes --------------------------------------------------------------

  /// [element] as a node. What it refers to goes into [kept]. Percentages refer
  /// to [space], because the viewport is a different one in Penpot.
  Json _nodeOf(
    SvgElement element,
    _Kept kept, [
    Size space = const Size(1, 1),
  ]) => svgNode(
    element.tag,
    {
      for (final MapEntry(:key, :value) in element.values.entries)
        if (key != 'id' && key != 'style')
          key: _linked(key, _absolute(element.tag, key, value, space), kept),
    },
    _nodesIn(element, kept, space),
  );

  List<Object> _nodesIn(SvgElement element, _Kept kept, Size space) => [
    for (final part in element.content)
      if (part is SvgElement)
        _nodeOf(part, kept, space)
      else if (part is String && part.trim().isNotEmpty)
        part,
  ];

  /// Content of [element] as a single node in the coordinates of [matrix], with
  /// what it inherits.
  Json _content(SvgElement element, Matrix2D matrix, _Kept kept, Size space) =>
      svgNode('g', {
        for (final MapEntry(:key, :value) in _inherit(
          element,
          _contextOf(element),
        ).entries)
          key: _linked(key, value, kept),
        'transform': matrix.toSvg(),
      }, _nodesIn(element, kept, space));

  String _absolute(String tag, String key, String value, Size space) {
    if (!value.endsWith('%') || !_drawn.contains(tag)) return value;
    final whole = switch (key) {
      'x' || 'x1' || 'x2' || 'cx' || 'rx' || 'width' => space.width,
      'y' || 'y1' || 'y2' || 'cy' || 'ry' || 'height' => space.height,
      'r' || 'stroke-width' => math.sqrt(
        (space.width * space.width + space.height * space.height) / 2,
      ),
      _ => null,
    };
    return whole == null
        ? value
        : numberText(svgLength(value, whole: whole) ?? 0, digits: 6);
  }

  String? _linked(String key, String value, _Kept kept) {
    if (key == 'href') {
      // What is not in the file is left out.
      return value.startsWith('#')
          ? '#${_named(value.substring(1), kept)}'
          : value.startsWith('data:')
          ? value
          : null;
    }
    return value.replaceAllMapped(
      RegExp(r'''url\(\s*["']?\s*#([^"')]+)["']?\s*\)'''),
      (match) => 'url(#${_named(match[1]!.trim(), kept)})',
    );
  }

  String _named(String id, _Kept kept) {
    final known = kept.names[id];
    if (known != null) return known;
    final name = kept.names[id] = _Kept._letters();
    if (_document.byId[id] case final target?) {
      kept.defs[name] = _Kept._withId(_nodeOf(target, kept, _space), name);
    }
    return name;
  }

  // --- Masks and filters --------------------------------------------------

  /// Luminance mask, just as it is. [space] leads from its content to the page,
  /// [area] is its area there.
  String _keptMask(
    SvgElement mask,
    Matrix2D space,
    Rect area,
    String id,
    String parentId,
  ) => _keptAround(id, parentId, (group) {
    final kept = _Kept();
    final inBox = mask['maskContentUnits'] == 'objectBoundingBox';
    kept.attrs['mask'] = kept.add(
      svgNode(
        'mask',
        {
          ..._rectAttrs(area),
          'maskUnits': 'userSpaceOnUse',
          'maskContentUnits': 'userSpaceOnUse',
        },
        [_content(mask, space, kept, inBox ? const Size(1, 1) : _space)],
      ),
    );
    return kept;
  });

  static Map<String, String> _rectAttrs(Rect rect) => {
    'x': numberText(rect.left),
    'y': numberText(rect.top),
    'width': numberText(rect.width),
    'height': numberText(rect.height),
  };

  /// Filter that Penpot cannot rebuild, but can draw. Its measures are in the
  /// units of the file and grow with [matrix].
  String _keptFilter(
    SvgElement filter,
    Matrix2D matrix,
    String id,
    String parentId,
  ) {
    _onlyInPenpot.add(tr('filters'));
    final scale = _scaleOf(matrix);
    final inUser = filter['filterUnits'] == 'userSpaceOnUse';
    final scales = filter['primitiveUnits'] != 'objectBoundingBox';
    Json step(SvgElement element, _Kept kept) {
      double number(String key) => _measure(element[key], 1);
      final node = _nodeOf(element, kept);
      final attrs = asJson(node['attrs'])!;
      String all(String key, double by) => svgNumbers(
        element[key]!,
      ).map((value) => numberText(value * by, digits: 6)).join(' ');
      for (final key in element.values.keys) {
        if (_filterLengths.contains(key)) attrs[svgAttrKey(key)] = all(key, scale);
        if (key == 'baseFrequency') attrs[key] = all(key, 1 / scale);
      }
      for (final (x, y) in const [('x', 'y'), ('pointsAtX', 'pointsAtY')]) {
        if (element[x] == null && element[y] == null) continue;
        final at = matrix.apply(Offset(number(x), number(y)));
        attrs[x] = numberText(at.dx);
        attrs[y] = numberText(at.dy);
      }
      return {
        ...node,
        if (element.children.isNotEmpty)
          'content': [for (final child in element.children) step(child, kept)],
      };
    }

    return _keptAround(id, parentId, (group) {
      final kept = _Kept();
      final region = Rect.fromLTWH(
        _x(filter, 'x'),
        _y(filter, 'y'),
        _x(filter, 'width'),
        _y(filter, 'height'),
      );
      kept.attrs['filter'] = kept.add(
        svgNode(
          'filter',
          {
            for (final key in const [
              'x', 'y', 'width', 'height', 'filterUnits', 'primitiveUnits', //
              'color-interpolation-filters',
            ])
              key: filter[key],
            if (inUser)
              ..._rectAttrs(Shape.boundsOf(Shape.cornersOf(region, matrix))),
          },
          [
            for (final child in filter.children)
              if (scales) step(child, kept) else _nodeOf(child, kept),
          ],
        ),
      );
      return kept;
    });
  }
}

const Set<String> _drawn = {
  'rect', 'circle', 'ellipse', 'line', 'image', 'use', 'svg', 'text', //
  'tspan',
};

/// Measures in the steps of a filter.
const Set<String> _filterLengths = {
  'stdDeviation', 'dx', 'dy', 'radius', 'scale', 'surfaceScale', 'z', //
  'pointsAtZ', 'kernelUnitLength', 'width', 'height',
};
