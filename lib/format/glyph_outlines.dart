import 'dart:math' as math;
import 'dart:typed_data';

import '../model/path_data.dart';
import '../pdf/true_type.dart';

/// Outlines of the characters from a font file, because `dart:ui` does not give
/// them away. Reads both notations: `glyf` (TrueType) and `CFF ` (PostScript).
class GlyphOutlines {
  GlyphOutlines(this.font) : _data = ByteData.sublistView(font.bytes);

  final TrueTypeFont font;
  final ByteData _data;
  final Map<int, List<PathSegment>> _known = {};

  late final _Cff? _cff = switch (font.table('CFF ')) {
    (:final offset, :final length) => _Cff(font.bytes, offset, length),
    null => null,
  };

  /// Whether the file has outlines. Emoji fonts often consist only of images.
  bool get isReadable => font.table('glyf') != null || _cff != null;

  /// Whether a PDF needs [cffWith] instead of `TrueTypeFont.subset`.
  bool get isPostScript => _cff != null;

  /// The table with the PostScript outlines, but only those of [used] are left.
  /// Everything keeps its place, the gaps pack to almost nothing.
  Uint8List cffWith(Iterable<int> used) => _cff!.only({0, ...used});

  /// Number under which a PDF finds a glyph.
  int idOf(int glyph) => _cff?.idOf(glyph) ?? glyph;

  /// In units of the font, y grows upwards. Empty for a space.
  List<PathSegment> operator [](int glyph) =>
      _known[glyph] ??= _cff?.outlineOf(glyph) ?? _trueType(glyph);

  int _u16(int at) => _data.getUint16(at);
  int _i16(int at) => _data.getInt16(at);

  // --- TrueType -------------------------------------------------------------

  late final int _glyf = font.table('glyf')!.offset;
  late final int _loca = font.table('loca')!.offset;
  late final bool _isLong = _i16(font.table('head')!.offset + 50) == 1;

  /// Start of the glyph, `null` if it is empty.
  int? _startOf(int glyph) {
    if (glyph < 0 || glyph >= font.glyphCount) return null;
    int at(int index) => _isLong
        ? _data.getUint32(_loca + index * 4)
        : _u16(_loca + index * 2) * 2;
    final start = at(glyph);
    return at(glyph + 1) > start ? _glyf + start : null;
  }

  List<PathSegment> _trueType(int glyph) {
    final start = _startOf(glyph);
    if (start == null) return const [];
    // The margin of the file counts, not that of the outline. They are usually
    // equal.
    final shift = (font.bearingOf(glyph) - _i16(start + 2)).toDouble();
    return [
      for (final contour in _contoursOf(glyph, 0)) ..._curves(contour, shift),
    ];
  }

  List<List<_Point>> _contoursOf(int glyph, int depth) {
    final start = _startOf(glyph);
    if (start == null || depth > 8) return const [];
    final count = _i16(start);
    return count >= 0
        ? _simple(start + 10, count)
        : _composite(start + 10, depth);
  }

  List<List<_Point>> _simple(int at, int count) {
    if (count == 0) return const [];
    final ends = [for (var i = 0; i < count; i++) _u16(at + i * 2)];
    final total = ends.last + 1;
    var next = at + count * 2;
    next += 2 + _u16(next);
    final flags = <int>[];
    while (flags.length < total) {
      final flag = _data.getUint8(next++);
      flags.add(flag);
      if (flag & 8 != 0) {
        for (var i = _data.getUint8(next++); i > 0; i--) {
          flags.add(flag);
        }
      }
    }
    List<double> axis(int short, int same) {
      var value = 0;
      return [
        for (var i = 0; i < total; i++)
          () {
            final flag = flags[i];
            if (flag & short != 0) {
              final step = _data.getUint8(next++);
              value += flag & same != 0 ? step : -step;
            } else if (flag & same == 0) {
              value += _i16(next);
              next += 2;
            }
            return value.toDouble();
          }(),
      ];
    }

    final x = axis(2, 16);
    final y = axis(4, 32);
    var from = 0;
    return [
      for (final end in ends)
        [
          for (; from <= end; from++)
            _Point(x[from], y[from], flags[from] & 1 == 1),
        ],
    ];
  }

  /// Composed of other glyphs, for example “ä” of two.
  List<List<_Point>> _composite(int at, int depth) {
    final result = <List<_Point>>[];
    while (true) {
      final flags = _u16(at);
      final glyph = _u16(at + 2);
      at += 4;
      final int dx;
      final int dy;
      if (flags & 1 != 0) {
        (dx, dy) = (_i16(at), _i16(at + 2));
        at += 4;
      } else {
        (dx, dy) = (_data.getInt8(at), _data.getInt8(at + 1));
        at += 2;
      }
      double fraction() {
        at += 2;
        return _i16(at - 2) / 0x4000;
      }

      var (a, b, c, d) = (1.0, 0.0, 0.0, 1.0);
      if (flags & 0x08 != 0) {
        a = d = fraction();
      } else if (flags & 0x40 != 0) {
        a = fraction();
        d = fraction();
      } else if (flags & 0x80 != 0) {
        a = fraction();
        b = fraction();
        c = fraction();
        d = fraction();
      }
      // Otherwise they are numbers of points that should coincide. This does
      // not occur in today's fonts.
      final isOffset = flags & 2 != 0;
      final (x, y) = isOffset ? (dx.toDouble(), dy.toDouble()) : (0.0, 0.0);
      for (final contour in _contoursOf(glyph, depth + 1)) {
        result.add([
          for (final p in contour)
            _Point(a * p.x + c * p.y + x, b * p.x + d * p.y + y, p.isOn),
        ]);
      }
      if (flags & 0x20 == 0) return result;
    }
  }

  /// Points on and beside the line become curves. Between two points beside it,
  /// there is silently one on it.
  static Iterable<PathSegment> _curves(
    List<_Point> contour,
    double shift,
  ) sync* {
    if (contour.length < 2) return;
    final points = <_Point>[];
    for (final (i, p) in contour.indexed) {
      final next = contour[(i + 1) % contour.length];
      points.add(p);
      if (!p.isOn && !next.isOn) points.add(_Point.between(p, next));
    }
    final first = points.indexWhere((p) => p.isOn);
    if (first < 0) return;
    final ring = [...points.skip(first), ...points.take(first), points[first]];
    yield PathSegment.move(ring.first.x + shift, ring.first.y);
    for (var i = 1; i < ring.length; i++) {
      final p = ring[i];
      if (p.isOn) {
        yield PathSegment.line(p.x + shift, p.y);
        continue;
      }
      final (from, to) = (ring[i - 1], ring[++i]);
      yield PathSegment.curve(
        (from.x + 2 * p.x) / 3 + shift,
        (from.y + 2 * p.y) / 3,
        (to.x + 2 * p.x) / 3 + shift,
        (to.y + 2 * p.y) / 3,
        to.x + shift,
        to.y,
      );
    }
    yield const PathSegment.close();
  }
}

class _Point {
  const _Point(this.x, this.y, this.isOn);

  _Point.between(_Point a, _Point b)
    : x = (a.x + b.x) / 2,
      y = (a.y + b.y) / 2,
      isOn = true;

  final double x, y;
  final bool isOn;
}

// --- CFF --------------------------------------------------------------------

/// Table `CFF ` with the outlines of PostScript fonts.
class _Cff {
  _Cff(this.bytes, this.start, this.length)
    : _data = ByteData.sublistView(bytes) {
    final names = _Index(this, start + bytes[start + 2]);
    final dicts = _Index(this, names.end);
    final strings = _Index(this, dicts.end);
    _global = _Index(this, strings.end);
    final top = _dictOf(dicts[0]);
    _glyphs = _Index(this, start + top[17]!.first.toInt());
    if (top[_wide + 36] case [final double fonts]) {
      // Large fonts split their characters into several subgroups.
      final groups = _Index(this, start + fonts.toInt());
      _locals = [
        for (var i = 0; i < groups.count; i++) _localsOf(_dictOf(groups[i])),
      ];
      _groupOf = _readGroups(start + top[_wide + 37]!.first.toInt());
      final charset = top[15]?.firstOrNull?.toInt() ?? 0;
      if (charset > 2) _ids = _readIds(start + charset);
    } else {
      _locals = [_localsOf(top)];
      _groupOf = (_) => 0;
    }
  }

  /// Keys of two bytes start with 12.
  static const int _wide = 1000;

  final Uint8List bytes;
  final int start;
  final int length;
  final ByteData _data;
  late final _Index _global;
  late final _Index _glyphs;
  late final List<_Index?> _locals;
  late final int Function(int glyph) _groupOf;

  /// Large fonts number their characters themselves, by the glyph.
  List<int>? _ids;

  int idOf(int glyph) => _ids?.elementAtOrNull(glyph) ?? glyph;

  List<int> _readIds(int at) {
    final ids = [0];
    final format = bytes[at++];
    while (ids.length < _glyphs.count) {
      final first = _u16(at);
      at += 2;
      var more = 0;
      if (format > 0) {
        more = format == 1 ? bytes[at] : _u16(at);
        at += format;
      }
      for (var i = 0; i <= more; i++) {
        ids.add(first + i);
      }
    }
    return ids;
  }

  Uint8List only(Set<int> used) {
    final result = Uint8List.fromList(
      Uint8List.sublistView(bytes, start, start + length),
    );
    for (var glyph = 0; glyph < _glyphs.count; glyph++) {
      final (:from, :to) = _glyphs[glyph];
      if (used.contains(glyph) || to <= from) continue;
      // An outline that ends right away.
      result
        ..fillRange(from - start, to - start, 0)
        ..[from - start] = 14;
    }
    return result;
  }

  int _u16(int at) => _data.getUint16(at);

  _Index? _localsOf(Map<int, List<double>> dict) {
    if (dict[18] case [final double size, final double offset]) {
      final at = start + offset.toInt();
      final private = _dictOf((from: at, to: at + size.toInt()));
      if (private[19] case [final double inner]) {
        return _Index(this, at + inner.toInt());
      }
    }
    return null;
  }

  int Function(int glyph) _readGroups(int at) {
    if (bytes[at] == 0) return (glyph) => bytes[at + 1 + glyph];
    final count = _u16(at + 1);
    return (glyph) {
      for (var i = count - 1; i >= 0; i--) {
        if (_u16(at + 3 + i * 3) <= glyph) return bytes[at + 5 + i * 3];
      }
      return 0;
    };
  }

  Map<int, List<double>> _dictOf(({int from, int to}) range) {
    final result = <int, List<double>>{};
    var values = <double>[];
    var at = range.from;
    while (at < range.to) {
      final b = bytes[at++];
      if (b <= 21) {
        result[b == 12 ? _wide + bytes[at++] : b] = values;
        values = [];
      } else if (b == 28) {
        values.add(_data.getInt16(at).toDouble());
        at += 2;
      } else if (b == 29) {
        values.add(_data.getInt32(at).toDouble());
        at += 4;
      } else if (b == 30) {
        final digits = StringBuffer();
        reading:
        while (true) {
          final pair = bytes[at++];
          for (final nibble in [pair >> 4, pair & 15]) {
            if (nibble == 15) break reading;
            digits.write(
              const [
                '0', '1', '2', '3', '4', '5', '6', '7', '8', '9', //
                '.', 'E', 'E-', '', '-',
              ][nibble],
            );
          }
        }
        values.add(double.tryParse('$digits') ?? 0);
      } else if (b >= 32) {
        final (value, next) = _short(b, at);
        values.add(value);
        at = next;
      }
    }
    return result;
  }

  /// Number whose first byte [b] already tells how long it is.
  (double, int) _short(int b, int at) => switch (b) {
    <= 246 => (b - 139.0, at),
    <= 250 => ((b - 247) * 256.0 + bytes[at] + 108, at + 1),
    _ => (-(b - 251) * 256.0 - bytes[at] - 108, at + 1),
  };

  List<PathSegment> outlineOf(int glyph) {
    if (glyph < 0 || glyph >= _glyphs.count) return const [];
    final group = _groupOf(glyph);
    final pen = _CffPen(this, group < _locals.length ? _locals[group] : null)
      ..run(_glyphs[glyph], 0)
      ..finish();
    return pen.segments;
  }
}

/// List of entries of different length.
class _Index {
  _Index(this._cff, int at)
    : count = _cff._u16(at),
      _size = _cff._u16(at) == 0 ? 0 : _cff.bytes[at + 2],
      _offsets = at + 3;

  final _Cff _cff;
  final int count;
  final int _size;
  final int _offsets;

  int _offset(int index) {
    var value = 0;
    for (var i = 0; i < _size; i++) {
      value = value << 8 | _cff.bytes[_offsets + index * _size + i];
    }
    return value;
  }

  int get _base => _offsets + (count + 1) * _size - 1;

  ({int from, int to}) operator [](int index) =>
      (from: _base + _offset(index), to: _base + _offset(index + 1));

  int get end => count == 0 ? _offsets - 1 : _base + _offset(count);
}

/// Runs the commands of a glyph (Type 2 charstring).
class _CffPen {
  _CffPen(this.cff, this.locals);

  final _Cff cff;
  final _Index? locals;
  final List<PathSegment> segments = [];

  final List<double> _stack = [];
  double _x = 0;
  double _y = 0;
  int _hints = 0;
  bool _isOpen = false;
  bool _isDone = false;

  void finish() {
    if (_isOpen) segments.add(const PathSegment.close());
    _isOpen = false;
  }

  void _move(double dx, double dy) {
    finish();
    _isOpen = true;
    segments.add(PathSegment.move(_x += dx, _y += dy));
  }

  void _line(double dx, double dy) =>
      segments.add(PathSegment.line(_x += dx, _y += dy));

  void _curve(double a, double b, double c, double d, double e, double f) {
    final (c1x, c1y) = (_x + a, _y + b);
    final (c2x, c2y) = (c1x + c, c1y + d);
    segments.add(
      PathSegment.curve(c1x, c1y, c2x, c2y, _x = c2x + e, _y = c2y + f),
    );
  }

  /// Lines alternating between horizontal and vertical.
  void _steps({required bool horizontal}) {
    var isHorizontal = horizontal;
    for (final step in _stack) {
      isHorizontal ? _line(step, 0) : _line(0, step);
      isHorizontal = !isHorizontal;
    }
  }

  /// Curves that alternately start horizontally and vertically and end at a
  /// right angle to it. Only the last one may end at a slant.
  void _turns({required bool horizontal}) {
    var isHorizontal = horizontal;
    final s = _stack;
    for (var i = 0; i + 4 <= s.length; i += 4) {
      final last = s.length - i == 5 ? s[i + 4] : 0.0;
      isHorizontal
          ? _curve(s[i], 0, s[i + 1], s[i + 2], last, s[i + 3])
          : _curve(0, s[i], s[i + 1], s[i + 2], s[i + 3], last);
      isHorizontal = !isHorizontal;
    }
  }

  void _call(_Index? index, int depth) {
    if (index == null || _stack.isEmpty) return;
    final bias = index.count < 1240
        ? 107
        : index.count < 33900
        ? 1131
        : 32768;
    final number = _stack.removeLast().toInt() + bias;
    if (number >= 0 && number < index.count) run(index[number], depth + 1);
  }

  void run(({int from, int to}) code, int depth) {
    if (depth > 10) return;
    final bytes = cff.bytes;
    final s = _stack;
    var at = code.from;
    while (at < code.to && !_isDone) {
      final b = bytes[at++];
      if (b == 28) {
        s.add(cff._data.getInt16(at).toDouble());
        at += 2;
        continue;
      }
      if (b == 255) {
        s.add(cff._data.getInt32(at) / 0x10000);
        at += 4;
        continue;
      }
      if (b >= 32) {
        final (value, next) = cff._short(b, at);
        s.add(value);
        at = next;
        continue;
      }
      switch (b) {
        case 10:
          _call(locals, depth);
          continue;
        case 29:
          _call(cff._global, depth);
          continue;
        case 11:
          return;
        case 1 || 3 || 18 || 23:
          _hints += s.length ~/ 2;
        case 19 || 20:
          _hints += s.length ~/ 2;
          at += (_hints + 7) ~/ 8;
        // The width of the glyph can come before it, so count from the end.
        case 21 when s.length >= 2:
          _move(s[s.length - 2], s.last);
        case 22 when s.isNotEmpty:
          _move(s.last, 0);
        case 4 when s.isNotEmpty:
          _move(0, s.last);
        case 5:
          _lines(0, s.length);
        case 6:
          _steps(horizontal: true);
        case 7:
          _steps(horizontal: false);
        case 8:
          _sixes(0, s.length);
        case 24:
          _sixes(0, s.length - 2);
          _lines(s.length - 2, s.length);
        case 25:
          _lines(0, s.length - 6);
          _sixes(s.length - 6, s.length);
        case 26:
          var i = s.length % 4;
          var first = i == 1 ? s[0] : 0.0;
          for (; i + 4 <= s.length; i += 4) {
            _curve(first, s[i], s[i + 1], s[i + 2], 0, s[i + 3]);
            first = 0;
          }
        case 27:
          var i = s.length % 4;
          var first = i == 1 ? s[0] : 0.0;
          for (; i + 4 <= s.length; i += 4) {
            _curve(s[i], first, s[i + 1], s[i + 2], s[i + 3], 0);
            first = 0;
          }
        case 30:
          _turns(horizontal: false);
        case 31:
          _turns(horizontal: true);
        case 12:
          _flex(bytes[at++]);
        case 14:
          _isDone = true;
      }
      s.clear();
    }
  }

  void _lines(int from, int to) {
    for (var i = math.max(0, from); i + 2 <= to; i += 2) {
      _line(_stack[i], _stack[i + 1]);
    }
  }

  void _sixes(int from, int to) {
    final s = _stack;
    for (var i = math.max(0, from); i + 6 <= to; i += 6) {
      _curve(s[i], s[i + 1], s[i + 2], s[i + 3], s[i + 4], s[i + 5]);
    }
  }

  /// Two flat curves one after the other, in four short forms.
  void _flex(int kind) {
    final s = _stack;
    switch (kind) {
      case 34 when s.length >= 7:
        _curve(s[0], 0, s[1], s[2], s[3], 0);
        _curve(s[4], 0, s[5], -s[2], s[6], 0);
      case 35 when s.length >= 12:
        _sixes(0, 12);
      case 36 when s.length >= 9:
        _curve(s[0], s[1], s[2], s[3], s[4], 0);
        _curve(s[5], 0, s[6], s[7], s[8], -(s[1] + s[3] + s[7]));
      case 37 when s.length >= 11:
        final dx = s[0] + s[2] + s[4] + s[6] + s[8];
        final dy = s[1] + s[3] + s[5] + s[7] + s[9];
        _curve(s[0], s[1], s[2], s[3], s[4], s[5]);
        dx.abs() > dy.abs()
            ? _curve(s[6], s[7], s[8], s[9], s[10], -dy)
            : _curve(s[6], s[7], s[8], s[9], -dx, s[10]);
    }
  }
}
