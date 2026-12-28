import 'dart:convert';
import 'dart:math' as math;
import 'dart:typed_data';

import 'brotli.dart';

/// Turns a WOFF2 file back into the TrueType or OpenType font inside it.
///
/// Everything is packed in one go with Brotli. Before that, the outlines and
/// widths were put into a form that packs better, see
/// https://www.w3.org/TR/WOFF2/. Throws a [FormatException] or an [Error] if
/// the file is damaged.
Uint8List unpackWoff2(Uint8List bytes) {
  final input = _Input(bytes)..at = 4;
  final flavor = input.u32();
  // A collection has several fonts in one file.
  if (flavor == 0x74746366) throw const FormatException('Font collection');
  input.at = 12;
  final count = input.u16();
  input.at = 20;
  final packedLength = input.u32();
  input.at = 48;
  final entries = [for (var i = 0; i < count; i++) _Entry.read(input)];
  final total = entries.fold(0, (sum, entry) => sum + entry.length);
  if (total > _mostBytes) throw const FormatException('Font too large');
  final start = input.at;
  final plain = unpackBrotli(
    Uint8List.sublistView(bytes, start, start + packedLength),
    total,
  );

  final tables = <String, Uint8List>{};
  final changed = <String>{};
  var at = 0;
  for (final entry in entries) {
    tables[entry.tag] = Uint8List.sublistView(plain, at, at + entry.length);
    if (entry.isChanged) changed.add(entry.tag);
    at += entry.length;
  }
  List<int>? lefts;
  if (changed.remove('glyf')) {
    final outlines = _Outlines(tables['glyf']!)..read();
    tables['glyf'] = outlines.glyf;
    tables['loca'] = outlines.loca;
    tables['head'] = Uint8List.fromList(tables['head']!);
    ByteData.sublistView(
      tables['head']!,
    ).setUint16(50, outlines.isLong ? 1 : 0);
    lefts = outlines.lefts;
  }
  changed.remove('loca');
  if (changed.remove('hmtx')) {
    tables['hmtx'] = _widths(
      tables['hmtx']!,
      ByteData.sublistView(tables['hhea']!).getUint16(34),
      lefts!,
    );
  }
  if (changed.isNotEmpty) throw FormatException('Unknown form of $changed');
  // The signature no longer fits.
  tables.remove('DSIG');
  return assembleFont(flavor, tables);
}

/// No font needs more than this.
const int _mostBytes = 256 << 20;

/// Puts [tables] together to a font file.
Uint8List assembleFont(int flavor, Map<String, Uint8List> tables) {
  final tags = tables.keys.toList()..sort();
  final count = tags.length;
  int padded(int length) => (length + 3) & ~3;
  var end = 12 + count * 16;
  final size = tags.fold(end, (sum, tag) => sum + padded(tables[tag]!.length));
  final result = Uint8List(size);
  var power = 1;
  while (power * 2 <= count) {
    power *= 2;
  }
  final data = ByteData.sublistView(result)
    ..setUint32(0, flavor)
    ..setUint16(4, count)
    ..setUint16(6, power * 16)
    ..setUint16(8, power.bitLength - 1)
    ..setUint16(10, (count - power) * 16);
  int sumOf(int from, int to) {
    var sum = 0;
    for (var at = from; at < to; at += 4) {
      sum = (sum + data.getUint32(at)) & 0xFFFFFFFF;
    }
    return sum;
  }

  for (var i = 0; i < count; i++) {
    final content = tables[tags[i]]!;
    final entry = 12 + i * 16;
    result
      ..setAll(entry, latin1.encode(tags[i]))
      ..setAll(end, content);
    // The checksum of the whole file does not count itself.
    if (tags[i] == 'head') data.setUint32(end + 8, 0);
    data
      ..setUint32(entry + 4, sumOf(end, end + padded(content.length)))
      ..setUint32(entry + 8, end)
      ..setUint32(entry + 12, content.length);
    end += padded(content.length);
  }
  final head = tags.indexOf('head');
  if (head >= 0) {
    data.setUint32(
      data.getUint32(12 + head * 16 + 8) + 8,
      (0xB1B0AFBA - sumOf(0, size)) & 0xFFFFFFFF,
    );
  }
  return result;
}

/// Reads numbers one after the other.
class _Input {
  _Input(this.bytes) : _data = ByteData.sublistView(bytes);

  final Uint8List bytes;
  final ByteData _data;
  int at = 0;

  int u8() => bytes[at++];

  int u16() {
    at += 2;
    return _data.getUint16(at - 2);
  }

  int s16() {
    at += 2;
    return _data.getInt16(at - 2);
  }

  int u32() {
    at += 4;
    return _data.getUint32(at - 4);
  }

  /// The next [length] bytes.
  Uint8List take(int length) {
    at += length;
    return Uint8List.sublistView(bytes, at - length, at);
  }

  /// `UIntBase128`: seven bits per byte, the highest one says that there are
  /// more.
  int base128() {
    var value = 0;
    for (var i = 0; i < 5; i++) {
      final byte = u8();
      if (i == 0 && byte == 0x80) break;
      value = value * 128 + (byte & 0x7F);
      if (byte < 0x80) {
        if (value > 0xFFFFFFFF) break;
        return value;
      }
    }
    throw const FormatException('Damaged number');
  }

  /// `255UInt16`: small numbers in one byte.
  int short() {
    final code = u8();
    return switch (code) {
      253 => u16(),
      254 => u8() + 506,
      255 => u8() + 253,
      _ => code,
    };
  }
}

/// A table in the directory of the file.
class _Entry {
  const _Entry(this.tag, this.length, {required this.isChanged});

  factory _Entry.read(_Input input) {
    final flags = input.u8();
    final known = flags & 63;
    final tag = known == 63 ? latin1.decode(input.take(4)) : _tags[known];
    final form = flags >> 6;
    final original = input.base128();
    // For outlines, 0 is the changed form, for everything else the usual one.
    final isOutline = tag == 'glyf' || tag == 'loca';
    final isChanged = isOutline ? form == 0 : form != 0;
    if (form > 0 && (isOutline ? form < 3 : tag != 'hmtx' || form > 1)) {
      throw FormatException('Unknown form of $tag');
    }
    return _Entry(
      tag,
      isChanged ? input.base128() : original,
      isChanged: isChanged,
    );
  }

  final String tag;

  /// Size after unpacking.
  final int length;
  final bool isChanged;

  static const List<String> _tags = [
    'cmap', 'head', 'hhea', 'hmtx', 'maxp', 'name', 'OS/2', 'post', 'cvt ', //
    'fpgm', 'glyf', 'loca', 'prep', 'CFF ', 'VORG', 'EBDT', 'EBLC', 'gasp',
    'hdmx', 'kern', 'LTSH', 'PCLT', 'VDMX', 'vhea', 'vmtx', 'BASE', 'GDEF',
    'GPOS', 'GSUB', 'EBSC', 'JSTF', 'MATH', 'CBDT', 'CBLC', 'COLR', 'CPAL',
    'SVG ', 'sbix', 'acnt', 'avar', 'bdat', 'bloc', 'bsln', 'cvar', 'fdsc',
    'feat', 'fmtx', 'fvar', 'gvar', 'hsty', 'just', 'lcar', 'mort', 'morx',
    'opbd', 'prop', 'trak', 'Zapf', 'Silf', 'Glat', 'Gloc', 'Feat', 'Sill',
  ];
}

/// Outlines of TrueType, taken apart by kind of number.
class _Outlines {
  _Outlines(Uint8List table) : _table = _Input(table);

  final _Input _table;
  final BytesBuilder _glyf = BytesBuilder();
  final List<int> _starts = [0];

  /// Left edge of every glyph.
  final List<int> lefts = [];
  bool isLong = false;

  late final Uint8List glyf = _glyf.toBytes();

  late final Uint8List loca = () {
    final data = ByteData(_starts.length * (isLong ? 4 : 2));
    for (var i = 0; i < _starts.length; i++) {
      isLong
          ? data.setUint32(i * 4, _starts[i])
          : data.setUint16(i * 2, _starts[i] >> 1);
    }
    return Uint8List.sublistView(data);
  }();

  void read() {
    _table.at = 2;
    final hasOverlaps = _table.u16() & 1 == 1;
    final count = _table.u16();
    isLong = _table.u16() != 0;
    final sizes = [for (var i = 0; i < 7; i++) _table.u32()];
    final streams = [for (final size in sizes) _Input(_table.take(size))];
    final [contours, points, flags, glyphs, parts, boxes, programs] = streams;
    final hasBox = boxes.take((count + 31) >> 5 << 2);
    final overlaps = hasOverlaps ? _table.take((count + 7) >> 3) : null;
    bool bit(Uint8List map, int index) =>
        map[index >> 3] & (0x80 >> (index & 7)) != 0;

    for (var i = 0; i < count; i++) {
      final number = contours.s16();
      final box = bit(hasBox, i)
          ? [for (var j = 0; j < 4; j++) boxes.s16()]
          : null;
      if (number == 0) {
        // Nothing to see, a space for example.
        if (box != null) throw const FormatException('Damaged outlines');
        lefts.add(0);
      } else if (number < 0) {
        if (box == null) throw const FormatException('Damaged outlines');
        _writeParts(box, parts, glyphs, programs);
        lefts.add(box[0]);
      } else {
        lefts.add(
          _writeOutline(
            number,
            box,
            points,
            flags,
            glyphs,
            programs,
            overlaps: overlaps != null && bit(overlaps, i),
          ),
        );
      }
      while (_glyf.length % 4 != 0) {
        _glyf.addByte(0);
      }
      _starts.add(_glyf.length);
    }
    // Written a little differently, the outlines can need more space.
    if (_glyf.length > 0x1FFFE) isLong = true;
  }

  void _write16(int value) => _glyf
    ..addByte(value >> 8 & 0xFF)
    ..addByte(value & 0xFF);

  /// A glyph made of others.
  void _writeParts(
    List<int> box,
    _Input parts,
    _Input glyphs,
    _Input programs,
  ) {
    _write16(-1);
    box.forEach(_write16);
    var hasProgram = false;
    var more = true;
    while (more) {
      final flags = parts.u16();
      var length = 2 + (flags & 1 != 0 ? 4 : 2);
      if (flags & 0x08 != 0) length += 2;
      if (flags & 0x40 != 0) length += 4;
      if (flags & 0x80 != 0) length += 8;
      if (flags & 0x100 != 0) hasProgram = true;
      _write16(flags);
      _glyf.add(parts.take(length));
      more = flags & 0x20 != 0;
    }
    if (hasProgram) {
      final length = glyphs.short();
      _write16(length);
      _glyf.add(programs.take(length));
    }
  }

  /// Returns the left edge.
  int _writeOutline(
    int contours,
    List<int>? box,
    _Input points,
    _Input flags,
    _Input glyphs,
    _Input programs, {
    required bool overlaps,
  }) {
    var count = 0;
    final ends = [
      for (var i = 0; i < contours; i++) (count += points.short()) - 1,
    ];
    final on = List.filled(count, false);
    final xs = List.filled(count, 0);
    final ys = List.filled(count, 0);
    for (var i = 0; i < count; i++) {
      final flag = flags.u8();
      on[i] = flag < 0x80;
      final (x, y) = _step(flag & 0x7F, glyphs);
      xs[i] = x;
      ys[i] = y;
    }

    // Everything counts from the previous point, the box from the origin.
    var (x, y) = (0, 0);
    var (left, top, right, bottom) = (0, 0, 0, 0);
    for (var i = 0; i < count; i++) {
      x += xs[i];
      y += ys[i];
      left = i == 0 ? x : math.min(left, x);
      top = i == 0 ? y : math.min(top, y);
      right = i == 0 ? x : math.max(right, x);
      bottom = i == 0 ? y : math.max(bottom, y);
    }
    _write16(contours);
    (box ?? [left, top, right, bottom]).forEach(_write16);
    ends.forEach(_write16);
    final length = glyphs.short();
    _write16(length);
    _glyf.add(programs.take(length));

    int flagOf(int i) =>
        (on[i] ? 1 : 0) |
        _form(xs[i], short: 0x02, same: 0x10) |
        _form(ys[i], short: 0x04, same: 0x20) |
        (overlaps && i == 0 ? 0x40 : 0);
    var i = 0;
    while (i < count) {
      final flag = flagOf(i);
      var again = 0;
      while (again < 255 && i + again + 1 < count) {
        if (flagOf(i + again + 1) != flag) break;
        again++;
      }
      _glyf.addByte(again > 0 ? flag | 0x08 : flag);
      if (again > 0) _glyf.addByte(again);
      i += again + 1;
    }
    xs.forEach(_writeStep);
    ys.forEach(_writeStep);
    return box == null ? left : box[0];
  }

  /// One byte with the sign in the flag, nothing at all, or two bytes.
  static int _form(int step, {required int short, required int same}) =>
      step == 0
      ? same
      : step.abs() > 255
      ? 0
      : step > 0
      ? short | same
      : short;

  void _writeStep(int step) {
    if (step == 0) return;
    step.abs() > 255 ? _write16(step) : _glyf.addByte(step.abs());
  }

  /// Way to the next point: 128 forms with one to four bytes.
  static (int, int) _step(int form, _Input input) {
    int signed(int value, int bit) => form & bit != 0 ? value : -value;
    if (form < 10) {
      return (0, signed(((form & 14) << 7) + input.u8(), 1));
    }
    if (form < 20) {
      return (signed((((form - 10) & 14) << 7) + input.u8(), 1), 0);
    }
    if (form < 84) {
      final high = form - 20;
      final low = input.u8();
      return (
        signed(1 + (high & 0x30) + (low >> 4), 1),
        signed(1 + ((high & 0x0C) << 2) + (low & 0x0F), 2),
      );
    }
    if (form < 120) {
      final high = form - 84;
      return (
        signed(1 + (high ~/ 12 << 8) + input.u8(), 1),
        signed(1 + ((high % 12) >> 2 << 8) + input.u8(), 2),
      );
    }
    if (form < 124) {
      final first = input.u8();
      final second = input.u8();
      final third = input.u8();
      return (
        signed((first << 4) + (second >> 4), 1),
        signed(((second & 0x0F) << 8) + third, 2),
      );
    }
    return (signed(input.u16(), 1), signed(input.u16(), 2));
  }
}

/// Table `hmtx`: of the space on the left, only what the outlines do not say
/// already is in the file.
Uint8List _widths(Uint8List table, int wide, List<int> lefts) {
  final input = _Input(table);
  final flags = input.u8();
  final result = ByteData(wide * 4 + (lefts.length - wide) * 2);
  for (var i = 0; i < wide; i++) {
    result.setUint16(i * 4, input.u16());
  }
  for (var i = 0; i < lefts.length; i++) {
    final isWide = i < wide;
    final left = flags & (isWide ? 1 : 2) != 0 ? lefts[i] : input.s16();
    result.setInt16(isWide ? i * 4 + 2 : wide * 2 + i * 2, left);
  }
  return Uint8List.sublistView(result);
}
