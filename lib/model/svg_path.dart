import 'dart:math' as math;

import 'path_data.dart';

/// Reads the `d` attribute of an SVG path. Penpot only knows absolute points,
/// lines and cubic curves, everything else is converted.
///
/// If there is an error in the text, everything up to there applies, as in SVG.
PathData parseSvgPath(String source) =>
    PathData(_SvgPathReader(source).read(), asString: true);

class _SvgPathReader {
  _SvgPathReader(this.source);

  static const Map<String, int> _arguments = {
    'm': 2,
    'l': 2,
    'h': 1,
    'v': 1,
    'c': 6,
    's': 4,
    'q': 4,
    't': 2,
    'a': 7,
    'z': 0,
  };

  final String source;
  final List<PathSegment> _out = [];
  int _at = 0;

  double _x = 0;
  double _y = 0;
  double _startX = 0;
  double _startY = 0;

  /// Last control point, which `S` and `T` mirror.
  double _controlX = 0;
  double _controlY = 0;
  String _previous = '';

  List<PathSegment> read() {
    var command = '';
    while (true) {
      _skip();
      if (_at >= source.length) break;
      final letter = source[_at];
      if (_arguments.containsKey(letter.toLowerCase())) {
        command = letter;
        _at++;
      } else if (command.isEmpty || command.toLowerCase() == 'z') {
        break;
      }
      final kind = command.toLowerCase();
      // A path always starts with a point.
      if (_out.isEmpty && kind != 'm') break;
      final values = _numbers(_arguments[kind]!, arc: kind == 'a');
      if (values == null) break;
      _apply(kind, values, relative: command == kind);
      _previous = kind;
      // Further numbers after an `M` are lines.
      if (command == 'm') command = 'l';
      if (command == 'M') command = 'L';
    }
    return _out;
  }

  void _skip() {
    while (_at < source.length && ' ,\t\r\n'.contains(source[_at])) {
      _at++;
    }
  }

  static final RegExp _number = RegExp(
    r'[-+]?(?:\d+\.?\d*|\.\d+)(?:[eE][-+]?\d+)?',
  );

  List<double>? _numbers(int count, {required bool arc}) {
    final result = <double>[];
    for (var i = 0; i < count; i++) {
      _skip();
      // The two flags of an arc may come without a separator: `a1 1 0 01…`.
      if (arc && (i == 3 || i == 4)) {
        if (_at >= source.length ||
            (source[_at] != '0' && source[_at] != '1')) {
          return null;
        }
        result.add(source[_at] == '1' ? 1 : 0);
        _at++;
        continue;
      }
      final match = _number.matchAsPrefix(source, _at);
      if (match == null) return null;
      result.add(double.parse(match[0]!));
      _at = match.end;
    }
    return result;
  }

  void _apply(String kind, List<double> v, {required bool relative}) {
    final dx = relative ? _x : 0.0;
    final dy = relative ? _y : 0.0;
    switch (kind) {
      case 'm':
        _x = v[0] + dx;
        _y = v[1] + dy;
        _startX = _x;
        _startY = _y;
        _out.add(PathSegment.move(_x, _y));
      case 'l':
        _line(v[0] + dx, v[1] + dy);
      case 'h':
        _line(v[0] + dx, _y);
      case 'v':
        _line(_x, v[0] + dy);
      case 'c':
        _curve(
          v[0] + dx,
          v[1] + dy,
          v[2] + dx,
          v[3] + dy,
          v[4] + dx,
          v[5] + dy,
        );
      case 's':
        final smooth = _previous == 'c' || _previous == 's';
        _curve(
          smooth ? 2 * _x - _controlX : _x,
          smooth ? 2 * _y - _controlY : _y,
          v[0] + dx,
          v[1] + dy,
          v[2] + dx,
          v[3] + dy,
        );
      case 'q':
        _quadratic(v[0] + dx, v[1] + dy, v[2] + dx, v[3] + dy);
      case 't':
        final smooth = _previous == 'q' || _previous == 't';
        _quadratic(
          smooth ? 2 * _x - _controlX : _x,
          smooth ? 2 * _y - _controlY : _y,
          v[0] + dx,
          v[1] + dy,
        );
      case 'a':
        _arc(
          v[0].abs(),
          v[1].abs(),
          v[2],
          v[3] == 1,
          v[4] == 1,
          v[5] + dx,
          v[6] + dy,
        );
      case 'z':
        _out.add(const PathSegment.close());
        _x = _startX;
        _y = _startY;
    }
  }

  void _line(double x, double y) {
    _out.add(PathSegment.line(x, y));
    _x = x;
    _y = y;
  }

  void _curve(
    double c1x,
    double c1y,
    double c2x,
    double c2y,
    double x,
    double y,
  ) {
    _out.add(PathSegment.curve(c1x, c1y, c2x, c2y, x, y));
    _controlX = c2x;
    _controlY = c2y;
    _x = x;
    _y = y;
  }

  void _quadratic(double cx, double cy, double x, double y) {
    _curve(
      _x + (cx - _x) * 2 / 3,
      _y + (cy - _y) * 2 / 3,
      x + (cx - x) * 2 / 3,
      y + (cy - y) * 2 / 3,
      x,
      y,
    );
    _controlX = cx;
    _controlY = cy;
  }

  /// Arc as curves of at most 90 degrees each, after the appendix of the SVG
  /// specification (B.2.4).
  void _arc(
    double rx,
    double ry,
    double rotation,
    bool large,
    bool sweep,
    double x,
    double y,
  ) {
    if (rx == 0 || ry == 0) {
      _line(x, y);
      return;
    }
    if (x == _x && y == _y) return;
    final phi = rotation * math.pi / 180;
    final cos = math.cos(phi);
    final sin = math.sin(phi);
    final mx = (_x - x) / 2;
    final my = (_y - y) / 2;
    final px = cos * mx + sin * my;
    final py = cos * my - sin * mx;
    // Radii that are too small grow until the arc reaches both points.
    final stretch = px * px / (rx * rx) + py * py / (ry * ry);
    final a = stretch > 1 ? rx * math.sqrt(stretch) : rx;
    final b = stretch > 1 ? ry * math.sqrt(stretch) : ry;
    final denominator = a * a * py * py + b * b * px * px;
    final factor =
        math.sqrt(math.max(0, a * a * b * b / denominator - 1)) *
        (large == sweep ? -1 : 1);
    final cx = factor * a * py / b;
    final cy = -factor * b * px / a;
    final centerX = cos * cx - sin * cy + (_x + x) / 2;
    final centerY = sin * cx + cos * cy + (_y + y) / 2;
    final from = math.atan2((py - cy) / b, (px - cx) / a);
    var turn = math.atan2((-py - cy) / b, (-px - cx) / a) - from;
    if (sweep && turn < 0) turn += 2 * math.pi;
    if (!sweep && turn > 0) turn -= 2 * math.pi;

    final steps = math.max(1, (turn.abs() / (math.pi / 2) - 1e-9).ceil());
    final step = turn / steps;
    final reach = 4 / 3 * math.tan(step / 4);
    (double, double) at(double u, double v) => (
      centerX + a * u * cos - b * v * sin,
      centerY + a * u * sin + b * v * cos,
    );
    for (var i = 0; i < steps; i++) {
      final t0 = from + step * i;
      final t1 = t0 + step;
      final (c1x, c1y) = at(
        math.cos(t0) - reach * math.sin(t0),
        math.sin(t0) + reach * math.cos(t0),
      );
      final (c2x, c2y) = at(
        math.cos(t1) + reach * math.sin(t1),
        math.sin(t1) - reach * math.cos(t1),
      );
      final (ex, ey) = at(math.cos(t1), math.sin(t1));
      final last = i == steps - 1;
      _curve(c1x, c1y, c2x, c2y, last ? x : ex, last ? y : ey);
    }
  }
}
