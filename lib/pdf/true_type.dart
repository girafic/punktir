import 'dart:math' as math;
import 'dart:typed_data';

/// A TrueType or OpenType font: which character has which glyph, how wide it
/// is, and, for a PDF, the file reduced to the ones in use. `GlyphOutlines`
/// does the latter for PostScript outlines.
class TrueTypeFont {
  TrueTypeFont(this.bytes) : _data = ByteData.sublistView(bytes) {
    for (var i = 0; i < _data.getUint16(4); i++) {
      final at = 12 + i * 16;
      _tables[String.fromCharCodes(bytes, at, at + 4)] = (
        offset: _data.getUint32(at + 8),
        length: _data.getUint32(at + 12),
      );
    }
    _readCharacters();
  }

  final Uint8List bytes;
  final ByteData _data;
  final Map<String, ({int offset, int length})> _tables = {};
  final Map<int, int> _glyphs = {};

  /// Where a table is, `null` if it does not exist.
  ({int offset, int length})? table(String name) => _tables[name];

  int _at(String table) => _tables[table]!.offset;
  int _u16(int at) => _data.getUint16(at);
  int _i16(int at) => _data.getInt16(at);

  late final int glyphCount = _u16(_at('maxp') + 4);
  late final int unitsPerEm = _u16(_at('head') + 18);
  late final int _metricCount = _u16(_at('hhea') + 34);

  /// Thousandths of the font size, this is how PDF counts.
  double _mille(num units) => units * 1000 / unitsPerEm;

  late final List<double> box = [
    for (var i = 0; i < 4; i++) _mille(_i16(_at('head') + 36 + i * 2)),
  ];
  late final double ascent = _mille(_i16(_at('hhea') + 4));
  late final double descent = _mille(_i16(_at('hhea') + 6));

  /// Middle and thickness, per unit of the font size and positive downwards.
  /// Skia takes the top edge given in the font as the middle.
  late final ({double middle, double thickness}) underline = (
    middle: -_i16(_at('post') + 8) / unitsPerEm,
    thickness: _i16(_at('post') + 10) / unitsPerEm,
  );
  late final ({double middle, double thickness}) strikeout = (
    middle: -_i16(_at('OS/2') + 28) / unitsPerEm,
    thickness: _i16(_at('OS/2') + 26) / unitsPerEm,
  );

  /// Glyph of a character, `null` if the font does not have it.
  int? glyphOf(int rune) => _glyphs[rune];

  /// The character of a glyph, `null` for a ligature for example.
  int? runeOf(int glyph) => _runes[glyph];

  late final Map<int, int> _runes = () {
    final runes = <int, int>{};
    for (final MapEntry(key: rune, value: glyph) in _glyphs.entries) {
      runes.putIfAbsent(glyph, () => rune);
    }
    return runes;
  }();

  /// Whether the license in the file allows a document to contain the font.
  late final bool isEmbeddable =
      _tables['OS/2'] == null || _u16(_at('OS/2') + 8) & 0xF != 2;

  /// Name for programs, without spaces. Empty if the file has none.
  late final String postScriptName = () {
    final table = _tables['name'];
    if (table == null) return '';
    final start = table.offset;
    final texts = start + _u16(start + 4);
    for (var i = 0; i < _u16(start + 2); i++) {
      final record = start + 6 + i * 12;
      if (_u16(record + 6) != 6) continue;
      final at = texts + _u16(record + 10);
      // Two bytes per character or one, all of them are plain letters.
      return String.fromCharCodes(
        bytes.sublist(at, at + _u16(record + 8)),
      ).replaceAll(RegExp('[^A-Za-z0-9_-]'), '');
    }
    return '';
  }();

  double advanceOf(int glyph) =>
      _mille(_u16(_at('hmtx') + 4 * math.min(glyph, _metricCount - 1)));

  /// Distance of the glyph from its origin, in units of the font.
  int bearingOf(int glyph) {
    final at = _at('hmtx');
    return glyph < _metricCount
        ? _i16(at + 4 * glyph + 2)
        : _i16(at + 4 * _metricCount + 2 * (glyph - _metricCount));
  }

  void _readCharacters() {
    final start = _at('cmap');
    for (var i = 0; i < _u16(start + 2); i++) {
      final record = start + 4 + i * 8;
      final platform = _u16(record);
      final encoding = _u16(record + 2);
      final isUnicode =
          platform == 0 || platform == 3 && (encoding == 1 || encoding == 10);
      if (!isUnicode) continue;
      final at = start + _data.getUint32(record + 4);
      switch (_u16(at)) {
        case 4:
          _readSegments(at);
        case 12:
          for (var g = 0; g < _data.getUint32(at + 12); g++) {
            final group = at + 16 + g * 12;
            final first = _data.getUint32(group);
            final last = _data.getUint32(group + 4);
            for (var rune = first; rune <= last; rune++) {
              _glyphs[rune] = _data.getUint32(group + 8) + rune - first;
            }
          }
      }
    }
  }

  void _readSegments(int at) {
    final size = _u16(at + 6);
    final ends = at + 14;
    final starts = ends + size + 2;
    for (var i = 0; i < size; i += 2) {
      final first = _u16(starts + i);
      final last = _u16(ends + i);
      final delta = _u16(starts + size + i);
      final offsetAt = starts + size * 2 + i;
      final offset = _u16(offsetAt);
      for (var rune = first; rune <= last && rune != 0xFFFF; rune++) {
        var glyph = rune;
        if (offset != 0) {
          glyph = _u16(offsetAt + offset + (rune - first) * 2);
          if (glyph == 0) continue;
        }
        glyph = (glyph + delta) & 0xFFFF;
        if (glyph != 0) _glyphs[rune] = glyph;
      }
    }
  }

  ({int start, int end}) _outline(int glyph) {
    final loca = _at('loca');
    final isLong = _i16(_at('head') + 50) == 1;
    int at(int index) =>
        isLong ? _data.getUint32(loca + index * 4) : _u16(loca + index * 2) * 2;
    return (start: at(glyph), end: at(glyph + 1));
  }

  /// Composite glyphs consist of others, “ä” of two for example.
  Iterable<int> _partsOf(int glyph) sync* {
    final (:start, :end) = _outline(glyph);
    if (end <= start) return;
    var at = _at('glyf') + start;
    if (_i16(at) >= 0) return;
    at += 10;
    while (true) {
      final flags = _u16(at);
      yield _u16(at + 2);
      at += 4 + (flags & 1 != 0 ? 4 : 2);
      if (flags & 8 != 0) at += 2;
      if (flags & 0x40 != 0) at += 4;
      if (flags & 0x80 != 0) at += 8;
      if (flags & 0x20 == 0) return;
    }
  }

  /// The same font, but only with the outlines of [used]. The numbers of the
  /// glyphs stay.
  Uint8List subset(Iterable<int> used) {
    final kept = <int>{};
    final open = [0, ...used];
    while (open.isNotEmpty) {
      final glyph = open.removeLast();
      if (glyph < glyphCount && kept.add(glyph)) open.addAll(_partsOf(glyph));
    }
    final outlines = BytesBuilder();
    final loca = ByteData((glyphCount + 1) * 4);
    for (var glyph = 0; glyph < glyphCount; glyph++) {
      loca.setUint32(glyph * 4, outlines.length);
      if (!kept.contains(glyph)) continue;
      final (:start, :end) = _outline(glyph);
      final from = _at('glyf');
      outlines.add(Uint8List.sublistView(bytes, from + start, from + end));
      while (outlines.length % 4 != 0) {
        outlines.addByte(0);
      }
    }
    loca.setUint32(glyphCount * 4, outlines.length);

    Uint8List table(String tag) {
      final (:offset, :length) = _tables[tag]!;
      return Uint8List.fromList(
        Uint8List.sublistView(bytes, offset, offset + length),
      );
    }

    final head = table('head');
    ByteData.sublistView(head)
      ..setUint32(8, 0)
      ..setInt16(50, 1);
    return _pack({
      for (final tag in ['cvt ', 'fpgm'])
        if (_tables.containsKey(tag)) tag: table(tag),
      'glyf': outlines.takeBytes(),
      'head': head,
      for (final tag in ['hhea', 'hmtx']) tag: table(tag),
      'loca': loca.buffer.asUint8List(),
      for (final tag in ['maxp', 'prep'])
        if (_tables.containsKey(tag)) tag: table(tag),
    });
  }

  /// [tables] sorted by name, the format requires that.
  static Uint8List _pack(Map<String, Uint8List> tables) {
    var end = 12 + tables.length * 16;
    final offsets = <String, int>{};
    for (final MapEntry(:key, :value) in tables.entries) {
      offsets[key] = end;
      end += (value.length + 3) & ~3;
    }
    final out = Uint8List(end);
    final data = ByteData.sublistView(out);
    final exponent = tables.length.bitLength - 1;
    final range = 16 << exponent;
    data
      ..setUint32(0, 0x00010000)
      ..setUint16(4, tables.length)
      ..setUint16(6, range)
      ..setUint16(8, exponent)
      ..setUint16(10, tables.length * 16 - range);
    int sum(int from, int to) {
      var total = 0;
      for (var at = from; at < to; at += 4) {
        total = (total + data.getUint32(at)) & 0xFFFFFFFF;
      }
      return total;
    }

    var entry = 12;
    for (final MapEntry(:key, :value) in tables.entries) {
      final offset = offsets[key]!;
      out
        ..setAll(entry, key.codeUnits)
        ..setAll(offset, value);
      data
        ..setUint32(entry + 4, sum(offset, offset + ((value.length + 3) & ~3)))
        ..setUint32(entry + 8, offset)
        ..setUint32(entry + 12, value.length);
      entry += 16;
    }
    data.setUint32(
      offsets['head']! + 8,
      (0xB1B0AFBA - sum(0, end)) & 0xFFFFFFFF,
    );
    return out;
  }
}
