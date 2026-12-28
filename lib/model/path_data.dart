import 'dart:math' as math;
import 'dart:ui';

import '../format/json_utils.dart';

enum SegmentType { move, line, curve, close }

class PathSegment {
  const PathSegment.move(this.x, this.y)
    : type = SegmentType.move,
      c1x = x,
      c1y = y,
      c2x = x,
      c2y = y;

  const PathSegment.line(this.x, this.y)
    : type = SegmentType.line,
      c1x = x,
      c1y = y,
      c2x = x,
      c2y = y;

  const PathSegment.curve(
    this.c1x,
    this.c1y,
    this.c2x,
    this.c2y,
    this.x,
    this.y,
  ) : type = SegmentType.curve;

  const PathSegment.close()
    : type = SegmentType.close,
      x = 0,
      y = 0,
      c1x = 0,
      c1y = 0,
      c2x = 0,
      c2y = 0;

  final SegmentType type;
  final double x, y, c1x, c1y, c2x, c2y;

  PathSegment map(Offset Function(Offset p) f) {
    if (type == SegmentType.close) return this;
    final p = f(Offset(x, y));
    switch (type) {
      case SegmentType.move:
        return PathSegment.move(p.dx, p.dy);
      case SegmentType.line:
        return PathSegment.line(p.dx, p.dy);
      case SegmentType.curve:
        final c1 = f(Offset(c1x, c1y));
        final c2 = f(Offset(c2x, c2y));
        return PathSegment.curve(c1.dx, c1.dy, c2.dx, c2.dy, p.dx, p.dy);
      case SegmentType.close:
        return this;
    }
  }
}

/// Path content of a shape.
///
/// Penpot knows two notations: older files contain a list of segments, newer
/// ones an SVG string (`M…L…C…Z`, only absolute commands). When saving, the
/// notation of the source is kept.
class PathData {
  PathData(this.segments, {this.asString = false});

  factory PathData.parse(Object? source) {
    if (source is String) return PathData(_parseString(source), asString: true);
    return PathData(_parseList(source));
  }

  final List<PathSegment> segments;
  final bool asString;

  bool get isEmpty => segments.isEmpty;

  /// Open as soon as a subpath neither has a `Z` nor ends at its starting
  /// point.
  late final bool isOpen = _computeOpen();

  bool _computeOpen() {
    PathSegment? start;
    PathSegment? last;
    bool open(PathSegment? s, PathSegment? l) =>
        s != null &&
        l != null &&
        !identical(s, l) &&
        ((s.x - l.x).abs() > 0.01 || (s.y - l.y).abs() > 0.01);
    for (final segment in segments) {
      switch (segment.type) {
        case SegmentType.move:
          if (open(start, last)) return true;
          start = segment;
          last = segment;
        case SegmentType.close:
          last = start;
        case SegmentType.line:
        case SegmentType.curve:
          last = segment;
      }
    }
    return open(start, last);
  }

  /// Bounds including the positions where curves reach farthest.
  late final Rect bounds = _computeBounds();

  Rect _computeBounds() {
    var left = double.infinity;
    var top = double.infinity;
    var right = double.negativeInfinity;
    var bottom = double.negativeInfinity;
    void add(double x, double y) {
      left = math.min(left, x);
      top = math.min(top, y);
      right = math.max(right, x);
      bottom = math.max(bottom, y);
    }

    var fromX = 0.0;
    var fromY = 0.0;
    var startX = 0.0;
    var startY = 0.0;
    for (final s in segments) {
      if (s.type == SegmentType.close) {
        fromX = startX;
        fromY = startY;
        continue;
      }
      add(s.x, s.y);
      if (s.type == SegmentType.curve) {
        for (final t in [
          ..._extremes(fromX, s.c1x, s.c2x, s.x),
          ..._extremes(fromY, s.c1y, s.c2y, s.y),
        ]) {
          add(
            _cubic(fromX, s.c1x, s.c2x, s.x, t),
            _cubic(fromY, s.c1y, s.c2y, s.y, t),
          );
        }
      }
      fromX = s.x;
      fromY = s.y;
      if (s.type == SegmentType.move) {
        startX = s.x;
        startY = s.y;
      }
    }
    return left > right ? Rect.zero : Rect.fromLTRB(left, top, right, bottom);
  }

  /// Bounds of the tips that a line forms at the corners. [reach] is how far it
  /// extends beyond the outline.
  Rect cornersReach(double reach) {
    var result = bounds;
    if (reach <= 0) return result;
    void tip(Offset at, Offset into, Offset out) {
      if (into.distance < 1e-6 || out.distance < 1e-6) return;
      final a = into / into.distance;
      final b = out / out.distance;
      final way = a - b;
      // From four times the width of the line on, the corner is cut off.
      final sine = (a + b).distance / 2;
      if (way.distance < 1e-6 || sine < 0.25) return;
      final point = at + way / way.distance * (reach / sine);
      result = result.expandToInclude(Rect.fromPoints(at, point));
    }

    Offset? start;
    Offset? leaving;
    Offset? arriving;
    var last = Offset.zero;
    for (final s in segments) {
      if (s.type == SegmentType.move) {
        start = last = Offset(s.x, s.y);
        leaving = arriving = null;
        continue;
      }
      final end = s.type == SegmentType.close
          ? start ?? last
          : Offset(s.x, s.y);
      final curved = s.type == SegmentType.curve;
      final first = curved && Offset(s.c1x, s.c1y) != last
          ? Offset(s.c1x, s.c1y)
          : curved
          ? Offset(s.c2x, s.c2y)
          : end;
      final before = curved && Offset(s.c2x, s.c2y) != end
          ? Offset(s.c2x, s.c2y)
          : curved
          ? Offset(s.c1x, s.c1y)
          : last;
      if (first != last) {
        if (arriving != null) tip(last, arriving, first - last);
        leaving ??= first - last;
        arriving = end - before;
      }
      last = end;
      // Closed, the corner at the start counts too.
      if (end == start && arriving != null && leaving != null) {
        tip(end, arriving, leaving);
      }
    }
    return result;
  }

  static double _cubic(double a, double b, double c, double d, double t) {
    final u = 1 - t;
    return u * u * u * a +
        3 * u * u * t * b +
        3 * u * t * t * c +
        t * t * t * d;
  }

  /// Positions between 0 and 1 where a curve turns back on an axis.
  static List<double> _extremes(double p0, double p1, double p2, double p3) {
    final a = 3 * (-p0 + 3 * p1 - 3 * p2 + p3);
    final b = 6 * (p0 - 2 * p1 + p2);
    final c = 3 * (p1 - p0);
    final List<double> roots;
    if (a.abs() < 1e-9) {
      roots = b.abs() < 1e-9 ? const [] : [-c / b];
    } else {
      final under = b * b - 4 * a * c;
      if (under < 0) return const [];
      final root = math.sqrt(under);
      roots = [(-b + root) / (2 * a), (-b - root) / (2 * a)];
    }
    return [
      for (final t in roots)
        if (t > 0 && t < 1) t,
    ];
  }

  PathData map(Offset Function(Offset p) f) =>
      PathData([for (final s in segments) s.map(f)], asString: asString);

  Path toPath({bool evenOdd = false}) {
    final path = Path()
      ..fillType = evenOdd ? PathFillType.evenOdd : PathFillType.nonZero;
    for (final s in segments) {
      switch (s.type) {
        case SegmentType.move:
          path.moveTo(s.x, s.y);
        case SegmentType.line:
          path.lineTo(s.x, s.y);
        case SegmentType.curve:
          path.cubicTo(s.c1x, s.c1y, s.c2x, s.c2y, s.x, s.y);
        case SegmentType.close:
          path.close();
      }
    }
    return path;
  }

  Object toJson() {
    if (asString) {
      final out = StringBuffer();
      for (final s in segments) {
        switch (s.type) {
          case SegmentType.move:
            out.write('M${s.x},${s.y}');
          case SegmentType.line:
            out.write('L${s.x},${s.y}');
          case SegmentType.curve:
            out.write('C${s.c1x},${s.c1y},${s.c2x},${s.c2y},${s.x},${s.y}');
          case SegmentType.close:
            out.write('Z');
        }
      }
      return out.toString();
    }
    return [
      for (final s in segments)
        switch (s.type) {
          SegmentType.move => {
            'command': 'move-to',
            'params': {'x': s.x, 'y': s.y},
          },
          SegmentType.line => {
            'command': 'line-to',
            'params': {'x': s.x, 'y': s.y},
          },
          SegmentType.curve => {
            'command': 'curve-to',
            'params': {
              'c1x': s.c1x,
              'c1y': s.c1y,
              'c2x': s.c2x,
              'c2y': s.c2y,
              'x': s.x,
              'y': s.y,
            },
          },
          SegmentType.close => {
            'command': 'close-path',
            'params': <String, dynamic>{},
          },
        },
    ];
  }

  static List<PathSegment> _parseList(Object? source) {
    final result = <PathSegment>[];
    for (final item in asJsonList(source)) {
      final p = asJson(item['params']) ?? const <String, dynamic>{};
      final x = doubleOr(p['x'], 0);
      final y = doubleOr(p['y'], 0);
      switch (item['command']) {
        case 'move-to':
          result.add(PathSegment.move(x, y));
        case 'line-to':
          result.add(PathSegment.line(x, y));
        case 'curve-to':
          result.add(
            PathSegment.curve(
              doubleOr(p['c1x'], x),
              doubleOr(p['c1y'], y),
              doubleOr(p['c2x'], x),
              doubleOr(p['c2y'], y),
              x,
              y,
            ),
          );
        case 'close-path':
          result.add(const PathSegment.close());
      }
    }
    return result;
  }

  /// Java writes very small values as `1.0E-5`. The `E` belongs to the number
  /// then and is consumed by the second alternative.
  static final _token = RegExp(
    r'([a-zA-Z])|(-?(?:\d+\.?\d*|\.\d+)(?:[eE][-+]?\d+)?)',
  );

  static List<PathSegment> _parseString(String source) {
    final result = <PathSegment>[];
    final numbers = <double>[];
    var command = '';

    void flush() {
      switch (command) {
        case 'M':
          for (var i = 0; i + 1 < numbers.length; i += 2) {
            // According to SVG, further pairs after an M are lines.
            result.add(
              i == 0
                  ? PathSegment.move(numbers[i], numbers[i + 1])
                  : PathSegment.line(numbers[i], numbers[i + 1]),
            );
          }
        case 'L':
          for (var i = 0; i + 1 < numbers.length; i += 2) {
            result.add(PathSegment.line(numbers[i], numbers[i + 1]));
          }
        case 'C':
          for (var i = 0; i + 5 < numbers.length; i += 6) {
            result.add(
              PathSegment.curve(
                numbers[i],
                numbers[i + 1],
                numbers[i + 2],
                numbers[i + 3],
                numbers[i + 4],
                numbers[i + 5],
              ),
            );
          }
        case 'Z':
          result.add(const PathSegment.close());
        case '':
          break;
        default:
          // Penpot only writes M, L, C and Z. Anything else would be a silent
          // loss.
          throw FormatException('Unexpected path command "$command"');
      }
      numbers.clear();
    }

    for (final match in _token.allMatches(source)) {
      final letter = match.group(1);
      if (letter != null) {
        flush();
        command = letter.toUpperCase() == 'Z' ? 'Z' : letter;
      } else {
        numbers.add(double.parse(match.group(2)!));
      }
    }
    flush();
    return result;
  }
}
