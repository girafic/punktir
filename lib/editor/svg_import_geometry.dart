part of 'svg_import.dart';

/// Measures and outlines.
extension _Geometry on _Builder {
  /// Outline in the coordinates of the element.
  PathData? _outline(SvgElement e) {
    final d = switch (e.tag) {
      'path' => e['d'] ?? '',
      'line' => 'M${_x(e, 'x1')} ${_y(e, 'y1')}L${_x(e, 'x2')} ${_y(e, 'y2')}',
      'polyline' || 'polygon' => _points(e),
      'rect' => _rectPath(e),
      'circle' || 'ellipse' => _ovalPath(e),
      _ => '',
    };
    if (d.isEmpty) return null;
    final path = parseSvgPath(d);
    return path.segments.length < 2 ? null : path;
  }

  double _x(SvgElement e, String key, [double fallback = 0]) =>
      _measure(e[key], _space.width, fallback);
  double _y(SvgElement e, String key, [double fallback = 0]) =>
      _measure(e[key], _space.height, fallback);

  Rect _rectOf(SvgElement e) =>
      Rect.fromLTWH(_x(e, 'x'), _y(e, 'y'), _x(e, 'width'), _y(e, 'height'));

  Rect _ovalOf(SvgElement e) {
    final r = _measure(e['r'], _diagonal);
    var rx = e.tag == 'circle' ? r : _x(e, 'rx', -1);
    var ry = e.tag == 'circle' ? r : _y(e, 'ry', -1);
    // If one is missing, the other one applies.
    if (rx < 0) rx = ry;
    if (ry < 0) ry = rx;
    return Rect.fromCenter(
      center: Offset(_x(e, 'cx'), _y(e, 'cy')),
      width: rx * 2,
      height: ry * 2,
    );
  }

  /// Radii of the corners. If one is missing, the other one applies.
  (double, double) _radiiOf(SvgElement e, Rect rect) {
    final rx = e['rx'] == null ? null : _x(e, 'rx');
    final ry = e['ry'] == null ? null : _y(e, 'ry');
    return (
      math.min(math.max(0, rx ?? ry ?? 0), rect.width / 2),
      math.min(math.max(0, ry ?? rx ?? 0), rect.height / 2),
    );
  }

  String _rectPath(SvgElement e) {
    final r = _rectOf(e);
    if (r.width <= 0 || r.height <= 0) return '';
    final (rx, ry) = _radiiOf(e, r);
    if (rx == 0 || ry == 0) {
      return 'M${r.left} ${r.top}H${r.right}V${r.bottom}H${r.left}Z';
    }
    final arc = 'A$rx $ry 0 0 1';
    return 'M${r.left + rx} ${r.top}H${r.right - rx}'
        '$arc ${r.right} ${r.top + ry}V${r.bottom - ry}'
        '$arc ${r.right - rx} ${r.bottom}H${r.left + rx}'
        '$arc ${r.left} ${r.bottom - ry}V${r.top + ry}'
        '$arc ${r.left + rx} ${r.top}Z';
  }

  String _ovalPath(SvgElement e) {
    final r = _ovalOf(e);
    if (r.width <= 0 || r.height <= 0) return '';
    final arc = 'A${r.width / 2} ${r.height / 2} 0 0 1';
    return 'M${r.right} ${r.center.dy}$arc ${r.left} ${r.center.dy}'
        '$arc ${r.right} ${r.center.dy}Z';
  }

  /// Area of [element] without strokes in the coordinates of [matrix], by
  /// default in its own. `null` for text and empty things.
  Rect? _boxOf(SvgElement element, [Matrix2D matrix = Matrix2D.identity]) {
    Rect? join(Iterable<Rect?> boxes) => boxes.nonNulls.fold(
      null,
      (all, box) => all?.expandToInclude(box) ?? box,
    );
    switch (element.tag) {
      case 'g' || 'a' || 'svg' || 'switch' || 'symbol':
        return join([
          for (final child in element.children)
            _boxOf(child, matrix.multiply(svgTransform(child['transform']))),
        ]);
      case 'use':
        final target = _document.byId[svgReference(element['href'])];
        if (target == null || !_using.add(target)) return null;
        final box = _boxOf(
          target,
          matrix
              .multiply(_shift(_x(element, 'x'), _y(element, 'y')))
              .multiply(svgTransform(target['transform'])),
        );
        _using.remove(target);
        return box;
      case 'image':
        return Shape.boundsOf(Shape.cornersOf(_rectOf(element), matrix));
      default:
        return _outline(element)?.map(matrix.apply).bounds;
    }
  }

  /// Shape without fill and stroke. Rectangles and ellipses stay what they are,
  /// as long as the mapping does not shear them.
  ///
  /// With [asPath] it always becomes a path.
  Shape? _shapeOf(SvgElement e, Matrix2D matrix, {bool asPath = false}) {
    final keeps = !asPath && !_isSkewed(matrix);
    if (e.tag == 'rect' && keeps) {
      final rect = _rectOf(e);
      if (rect.width <= 0 || rect.height <= 0) return null;
      final (rx, ry) = _radiiOf(e, rect);
      final radius = math.min(rx, ry);
      if (radius == 0 || _isEven(matrix)) {
        return _placed(EditorTool.rect, rect, matrix).patched({
          for (final key in const ['r1', 'r2', 'r3', 'r4'])
            key: radius * _scaleOf(matrix),
        });
      }
    }
    if ((e.tag == 'circle' || e.tag == 'ellipse') && keeps) {
      final rect = _ovalOf(e);
      if (rect.width <= 0 || rect.height <= 0) return null;
      return _placed(EditorTool.ellipse, rect, matrix);
    }
    final path = _outline(e);
    return path == null ? null : _pathShape(path.map(matrix.apply));
  }

  Shape? _pathShape(PathData path) => shapeFromPath(
    id: newId(),
    path: path,
    parent: parent,
  )?.patched({'strokes': <Json>[]});

  Shape _placed(EditorTool tool, Rect rect, Matrix2D matrix) {
    var m = matrix;
    // Rectangles and ellipses look the same when flipped.
    if (m.a * m.d - m.b * m.c < 0) {
      m = m.multiply(Matrix2D(-1, 0, 0, 1, rect.center.dx * 2, 0));
    }
    final angle = math.atan2(m.b, m.a) * 180 / math.pi % 360;
    final shape = createShape(
      id: newId(),
      tool: tool,
      rect: rect,
      parent: parent,
    ).mapped(m).patched({'fills': <Json>[]});
    final turned = math.min(angle, 360 - angle) > 1e-6;
    return turned ? shape.patched({'rotation': angle}) : shape;
  }
}

double _scaleOf(Matrix2D m) => math.sqrt((m.a * m.d - m.b * m.c).abs());

bool _isSkewed(Matrix2D m) {
  final x = Offset(m.a, m.b);
  final y = Offset(m.c, m.d);
  final size = x.distance * y.distance;
  return size == 0 || ((x.dx * y.dx + x.dy * y.dy) / size).abs() > 1e-4;
}

bool _isEven(Matrix2D m) {
  final x = Offset(m.a, m.b).distance;
  final y = Offset(m.c, m.d).distance;
  return (x - y).abs() <= 1e-4 * math.max(x, y);
}

String _points(SvgElement e) {
  final numbers = svgNumbers(e['points'] ?? '');
  if (numbers.length < 4) return '';
  final out = StringBuffer('M');
  for (var i = 0; i + 1 < numbers.length; i += 2) {
    out.write('${i == 0 ? '' : 'L'}${numbers[i]} ${numbers[i + 1]}');
  }
  if (e.tag == 'polygon') out.write('Z');
  return '$out';
}
