part of 'svg_import.dart';

/// Arrow heads.
extension _Markers on _Builder {
  /// Arrow heads and other marks on the points of a path.
  List<String> _markers(
    SvgElement element,
    _Values values,
    Matrix2D matrix,
    String parentId,
  ) {
    SvgElement? marker(String key) {
      final target = _document.byId[svgReference(values[key])];
      return target?.tag == 'marker' ? target : null;
    }

    final first = marker('marker-start');
    final middle = marker('marker-mid');
    final last = marker('marker-end');
    if (first == null && middle == null && last == null ||
        !const {'path', 'line', 'polyline', 'polygon'}.contains(element.tag)) {
      return const [];
    }
    final corners = _cornersOf(_outline(element)!);
    final width = _measure(values['stroke-width'], _diagonal, 1);
    return [
      for (final (i, corner) in corners.indexed)
        if ((i == 0
                ? first
                : i == corners.length - 1
                ? last
                : middle)
            case final marker?)
          ?_marker(
            marker,
            values,
            matrix,
            parentId,
            at: corner.at,
            angle: corner.angle,
            isFirst: i == 0,
            width: width,
          ),
    ];
  }

  String? _marker(
    SvgElement marker,
    _Values path,
    Matrix2D matrix,
    String parentId, {
    required Offset at,
    required double angle,
    required bool isFirst,
    required double width,
  }) {
    if (!_using.add(marker)) return null;
    final size = Size(
      _measure(marker['markerWidth'], _space.width, 3),
      _measure(marker['markerHeight'], _space.height, 3),
    );
    final em = _em;
    final space = _space;
    try {
      if (size.isEmpty) return null;
      final box = SvgDocument.viewBoxOf(marker);
      final orient = marker['orient'] ?? '0';
      final turn = switch (orient) {
        'auto' => angle * 180 / math.pi,
        'auto-start-reverse' => angle * 180 / math.pi + (isFirst ? 180 : 0),
        _ => svgNumbers(orient).firstOrNull ?? 0,
      };
      final scale =
          (marker['markerUnits'] == 'userSpaceOnUse' ? 1.0 : width) *
          (box == null
              ? 1
              : math.min(size.width / box.width, size.height / box.height));
      if (scale <= 0) return null;
      _space = (box ?? Offset.zero & size).size;
      final own = _inherit(marker, _contextOf(marker));
      _em = _fontSize(own);
      final inner = matrix
          .multiply(_shift(at.dx, at.dy))
          .multiply(Matrix2D.rotation(turn))
          .multiply(Matrix2D(scale, 0, 0, scale, 0, 0))
          .multiply(
            _shift(
              -_measure(marker['refX'], _space.width),
              -_measure(marker['refY'], _space.height),
            ),
          );
      final id = newId();
      final result = _single(
        id,
        marker,
        parentId,
        _childrenOf(
          marker,
          {
            ...own,
            // Arrow heads can refer to this.
            'context-fill': path['fill'] ?? 'black',
            'context-stroke': path['stroke'] ?? 'none',
          },
          inner,
          id,
        ),
      );
      if (result.isEmpty) return null;
      if (const {'visible', 'auto'}.contains(marker['overflow'])) return result;
      final shown = box == null
          ? Offset.zero & size
          : Rect.fromCenter(
              center: box.center,
              width: size.width * width / scale,
              height: size.height * width / scale,
            );
      return _within(
        marker['markerUnits'] == 'userSpaceOnUse' && box != null
            ? Rect.fromCenter(
                center: box.center,
                width: size.width / scale,
                height: size.height / scale,
              )
            : shown,
        inner,
        result,
        parentId,
      );
    } finally {
      _em = em;
      _space = space;
      _using.remove(marker);
    }
  }
}

/// Points of [path] with the direction in which it runs there, in degrees. In a
/// corner that is the middle of both sides.
List<({Offset at, double angle})> _cornersOf(PathData path) {
  final points = <({Offset at, Offset? into, Offset? out})>[];
  Offset? heading(Iterable<Offset> steps) =>
      steps.where((step) => step.distance > 1e-9).firstOrNull;
  var start = 0;
  var from = Offset.zero;
  void add(Offset to, Offset? out, Offset? into) {
    if (points.isNotEmpty) {
      final last = points.removeLast();
      points.add((at: last.at, into: last.into, out: out));
    }
    points.add((at: to, into: into, out: null));
    from = to;
  }

  for (final s in path.segments) {
    final to = Offset(s.x, s.y);
    switch (s.type) {
      case SegmentType.move:
        start = points.length;
        points.add((at: to, into: null, out: null));
        from = to;
      case SegmentType.line:
        add(to, heading([to - from]), heading([to - from]));
      case SegmentType.curve:
        final a = Offset(s.c1x, s.c1y);
        final b = Offset(s.c2x, s.c2y);
        add(
          to,
          heading([a - from, b - from, to - from]),
          heading([to - b, to - a, to - from]),
        );
      case SegmentType.close:
        final first = points[start];
        final way = heading([first.at - from]) ?? points.last.into;
        if ((first.at - from).distance > 1e-9) add(first.at, way, way);
        // At the end it continues in the direction in which it started.
        final last = points.removeLast();
        points
          ..add((at: last.at, into: last.into, out: first.out))
          ..[start] = (at: first.at, into: way, out: first.out);
    }
  }
  return [
    for (final (:at, :into, :out) in points)
      (
        at: at,
        angle: switch ((into, out)) {
          (final a?, final b?) => _between(a.direction, b.direction),
          (final a?, null) => a.direction,
          (null, final b?) => b.direction,
          _ => 0.0,
        },
      ),
  ];
}

double _between(double a, double b) {
  var turn = (b - a) % (2 * math.pi);
  if (turn > math.pi) turn -= 2 * math.pi;
  return a + turn / 2;
}
