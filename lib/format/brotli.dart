import 'dart:convert';
import 'dart:typed_data';

import 'package:archive/archive.dart' show ZLibDecoder;

import 'brotli_data.g.dart';

/// Unpacks [packed] with Brotli (RFC 7932). WOFF2 fonts are packed that way.
///
/// [length] is the size afterwards, it is known beforehand. Throws a
/// [FormatException] if the data are damaged or have another size.
Uint8List unpackBrotli(Uint8List packed, int length) =>
    _Decoder(packed, length).run();

/// What every decoder brings along, unpacked when first needed.
class _Shared {
  _Shared._(this._all);

  static final _Shared data = _Shared._(
    Uint8List.fromList(
      const ZLibDecoder().decodeBytes(base64.decode(brotliData)),
    ),
  );

  static const int _contexts = 122784;
  static const int _transforms = _contexts + 2048;
  static const int _affixes = _transforms + 363;
  static const int _starts = _affixes + 217;

  /// How many bits count the words of each length, from 0 to 24 letters.
  static const List<int> wordBits = [
    0, 0, 0, 0, 10, 10, 11, 11, 10, 10, 10, 10, 10, //
    9, 9, 8, 7, 7, 8, 7, 7, 6, 6, 5, 5,
  ];

  static const int transformCount = 121;

  /// Dictionary, contexts, transforms, affixes and where each affix starts.
  final Uint8List _all;

  /// Context of a literal in the mode [mode] by the last two bytes.
  int contextOf(int mode, int last, int beforeLast) =>
      _all[_contexts + mode * 512 + last] |
      _all[_contexts + mode * 512 + 256 + beforeLast];

  /// Writes the word [index] with [length] letters to [out], changed by the
  /// transform [transform]. Returns the position after it.
  int writeWord(Uint8List out, int at, int length, int index, int transform) {
    var word = index * length;
    // Shorter words come first, there are none with less than four letters.
    for (var i = 4; i < length; i++) {
      word += i << wordBits[i];
    }
    final rule = _transforms + transform * 3;
    final kind = _all[rule + 1];
    var from = 0;
    var to = length;
    // 1 to 9 leave out letters at the end, 12 to 20 at the start.
    if (kind < 10) {
      to = length - kind;
    } else if (kind > 11) {
      from = kind - 11;
    }
    at = _writeAffix(out, at, _all[rule]);
    final start = at;
    for (var i = from; i < to; i++) {
      out[at++] = _all[word + i];
    }
    if (kind == 10) _raise(out, start, at);
    if (kind == 11) {
      var next = start;
      while (next < at) {
        next = _raise(out, next, at);
      }
    }
    return _writeAffix(out, at, _all[rule + 2]);
  }

  int _writeAffix(Uint8List out, int at, int index) {
    final start = _affixes + _all[_starts + index];
    final length = _all[start];
    for (var i = 1; i <= length; i++) {
      out[at++] = _all[start + i];
    }
    return at;
  }

  /// Makes the letter at [at] a capital one, roughly, as the format wants it.
  static int _raise(Uint8List out, int at, int end) {
    final first = out[at];
    if (first < 0xC0) {
      if (first >= 0x61 && first <= 0x7A) out[at] = first ^ 32;
      return at + 1;
    }
    if (first < 0xE0) {
      if (at + 1 < end) out[at + 1] = out[at + 1] ^ 32;
      return at + 2;
    }
    if (at + 2 < end) out[at + 2] = out[at + 2] ^ 5;
    return at + 3;
  }
}

Never _damaged() => throw const FormatException('Damaged Brotli data');

/// Reads bits, the lowest one of each byte first.
class _Bits {
  _Bits(this.bytes);

  final Uint8List bytes;
  int _at = 0;
  int _hold = 0;
  int _count = 0;

  void _fill(int count) {
    while (_count < count) {
      // A code at the very end can look a little further than there is data.
      if (_at > bytes.length + 4) _damaged();
      _hold |= (_at < bytes.length ? bytes[_at] : 0) << _count;
      _at++;
      _count += 8;
    }
  }

  /// At most 24 bits at once.
  int read(int count) {
    _fill(count);
    final value = _hold & ((1 << count) - 1);
    drop(count);
    return value;
  }

  int peek(int count) {
    _fill(count);
    return _hold & ((1 << count) - 1);
  }

  void drop(int count) {
    _hold >>= count;
    _count -= count;
  }

  /// Copies [length] whole bytes, the rest of the current one is skipped.
  void copy(Uint8List out, int at, int length) {
    drop(_count & 7);
    _at -= _count >> 3;
    _hold = 0;
    _count = 0;
    if (_at + length > bytes.length) _damaged();
    out.setRange(at, at + length, bytes, _at);
    _at += length;
  }

  void skip(int length) => copy(Uint8List(length), 0, length);
}

/// Prefix code: short ones for frequent symbols.
class _Code {
  /// [lengths] is the number of bits per symbol, 0 for those that are missing.
  _Code(Uint8List lengths) {
    var used = 0;
    for (var symbol = 0; symbol < lengths.length; symbol++) {
      if (lengths[symbol] == 0) continue;
      _counts[lengths[symbol]]++;
      _only = symbol;
      used++;
    }
    // A single symbol needs no bits at all.
    if (used == 1) return;
    _only = -1;
    final next = Uint16List(17);
    for (var length = 1; length < 16; length++) {
      next[length + 1] = next[length] + _counts[length];
    }
    _sorted = Uint16List(used);
    for (var symbol = 0; symbol < lengths.length; symbol++) {
      final length = lengths[symbol];
      if (length > 0) _sorted[next[length]++] = symbol;
    }
    var code = 0;
    var index = 0;
    for (var length = 1; length <= _direct; length++) {
      for (var i = 0; i < _counts[length]; i++) {
        final entry = _sorted[index++] << 4 | length;
        // The bits arrive in reverse order.
        var turned = 0;
        for (var bit = 0; bit < length; bit++) {
          turned |= (code >> bit & 1) << (length - 1 - bit);
        }
        for (var at = turned; at < 1 << _direct; at += 1 << length) {
          _table[at] = entry;
        }
        code++;
      }
      code <<= 1;
    }
  }

  /// Codes up to this length are looked up directly.
  static const int _direct = 9;

  final Uint16List _counts = Uint16List(16);
  final Uint32List _table = Uint32List(1 << _direct);
  Uint16List _sorted = Uint16List(0);
  int _only = -1;

  int read(_Bits bits) {
    if (_only >= 0) return _only;
    final ahead = bits.peek(15);
    final entry = _table[ahead & ((1 << _direct) - 1)];
    if (entry != 0) {
      bits.drop(entry & 15);
      return entry >> 4;
    }
    var code = 0;
    var first = 0;
    var index = 0;
    for (var length = 1; length < 16; length++) {
      code |= ahead >> (length - 1) & 1;
      final count = _counts[length];
      if (code - first < count) {
        bits.drop(length);
        return _sorted[index + code - first];
      }
      index += count;
      first = (first + count) << 1;
      code <<= 1;
    }
    return _damaged();
  }
}

/// Literals, commands or distances: they come in blocks of several types that
/// take turns.
class _Blocks {
  int types = 1;

  /// How many symbols the current block still has.
  int left = 1 << 28;
  int type = 0;
  int _before = 1;
  _Code? _typeCode;
  _Code? _lengthCode;
}

class _Decoder {
  _Decoder(Uint8List packed, int length)
    : _bits = _Bits(packed),
      _out = Uint8List(length + _spare),
      _length = length;

  /// A word from the dictionary with its affixes can go beyond the end before
  /// that is noticed.
  static const int _spare = 64;

  static const List<int> _insertBase = [
    0, 1, 2, 3, 4, 5, 6, 8, 10, 14, 18, 26, 34, 50, 66, 98, //
    130, 194, 322, 578, 1090, 2114, 6210, 22594,
  ];
  static const List<int> _insertBits = [
    0, 0, 0, 0, 0, 0, 1, 1, 2, 2, 3, 3, 4, 4, 5, 5, //
    6, 7, 8, 9, 10, 12, 14, 24,
  ];
  static const List<int> _copyBase = [
    2, 3, 4, 5, 6, 7, 8, 9, 10, 12, 14, 18, 22, 30, 38, 54, //
    70, 102, 134, 198, 326, 582, 1094, 2118,
  ];
  static const List<int> _copyBits = [
    0, 0, 0, 0, 0, 0, 0, 0, 1, 1, 2, 2, 3, 3, 4, 4, //
    5, 5, 6, 7, 8, 9, 10, 24,
  ];
  static const List<int> _blockBase = [
    1, 5, 9, 13, 17, 25, 33, 41, 49, 65, 81, 97, 113, 145, //
    177, 209, 241, 305, 369, 497, 753, 1265, 2289, 4337, 8433, 16625,
  ];
  static const List<int> _blockBits = [
    2, 2, 2, 2, 3, 3, 3, 3, 4, 4, 4, 4, 5, 5, 5, 5, //
    6, 6, 7, 8, 9, 10, 11, 12, 13, 24,
  ];

  /// Where the codes for inserting and copying start, by the upper bits of a
  /// command.
  static const List<int> _insertFrom = [0, 0, 0, 0, 8, 8, 0, 16, 8, 16, 16];
  static const List<int> _copyFrom = [0, 8, 0, 8, 0, 8, 16, 0, 16, 8, 16];

  /// Order in which the lengths of the length codes come.
  static const List<int> _lengthOrder = [
    1, 2, 3, 4, 0, 5, 17, 6, 16, 7, 8, 9, 10, 11, 12, 13, 14, 15, //
  ];

  /// Which of the last four distances a short code means, and what is added.
  static const List<int> _recent = [
    3, 2, 1, 0, 3, 3, 3, 3, 3, 3, 2, 2, 2, 2, 2, 2, //
  ];
  static const List<int> _shift = [
    0, 0, 0, 0, -1, 1, -2, 2, -3, 3, -1, 1, -2, 2, -3, 3, //
  ];

  final _Bits _bits;
  final Uint8List _out;
  final int _length;
  int _at = 0;

  /// The last four distances, the latest one is at [_latest] - 1.
  final List<int> _distances = [16, 15, 11, 4];
  int _latest = 0;

  Uint8List run() {
    final window = (1 << _windowBits()) - 16;
    var isLast = false;
    while (!isLast) {
      isLast = _bits.read(1) == 1;
      if (isLast && _bits.read(1) == 1) break;
      final nibbles = _bits.read(2) + 4;
      if (nibbles == 7) {
        // Only a remark for programs.
        if (_bits.read(1) != 0) _damaged();
        final size = _bits.read(2);
        var length = 0;
        for (var i = 0; i < size; i++) {
          length |= _bits.read(8) << 8 * i;
        }
        _bits.skip(size == 0 ? 0 : length + 1);
        continue;
      }
      var length = 0;
      for (var i = 0; i < nibbles; i++) {
        length |= _bits.read(4) << 4 * i;
      }
      length++;
      if (_at + length > _length) _damaged();
      if (!isLast && _bits.read(1) == 1) {
        _bits.copy(_out, _at, length);
        _at += length;
        continue;
      }
      _block(_at + length, window);
    }
    if (_at != _length) _damaged();
    return Uint8List.sublistView(_out, 0, _length);
  }

  int _windowBits() {
    if (_bits.read(1) == 0) return 16;
    final large = _bits.read(3);
    if (large != 0) return 17 + large;
    final small = _bits.read(3);
    if (small == 1) _damaged();
    return small == 0 ? 17 : 8 + small;
  }

  /// A number from 0 to 255 that needs few bits if it is small.
  int _small() {
    if (_bits.read(1) == 0) return 0;
    final count = _bits.read(3);
    return (1 << count) + _bits.read(count);
  }

  /// Unpacks up to the position [end].
  void _block(int end, int window) {
    final literals = _blocks();
    final commands = _blocks();
    final jumps = _blocks();
    final postfix = _bits.read(2);
    final direct = _bits.read(4) << postfix;
    final modes = [for (var i = 0; i < literals.types; i++) _bits.read(2)];
    final literalTrees = _small() + 1;
    final literalMap = _map(literals.types * 64, literalTrees);
    final jumpTrees = _small() + 1;
    final jumpMap = _map(jumps.types * 4, jumpTrees);
    final literalCodes = [for (var i = 0; i < literalTrees; i++) _code(256)];
    final commandCodes = [for (var i = 0; i < commands.types; i++) _code(704)];
    final jumpCodes = [
      for (var i = 0; i < jumpTrees; i++) _code(16 + direct + (48 << postfix)),
    ];
    final shared = _Shared.data;

    while (_at < end) {
      _next(commands);
      final command = commandCodes[commands.type].read(_bits);
      final range = command >> 6;
      final insert = _insertFrom[range] + (command >> 3 & 7);
      final copy = _copyFrom[range] + (command & 7);
      final literalCount =
          _insertBase[insert] + _bits.read(_insertBits[insert]);
      final copyCount = _copyBase[copy] + _bits.read(_copyBits[copy]);

      if (_at + literalCount > end) _damaged();
      for (var i = 0; i < literalCount; i++) {
        _next(literals);
        final context = shared.contextOf(
          modes[literals.type],
          _at > 0 ? _out[_at - 1] : 0,
          _at > 1 ? _out[_at - 2] : 0,
        );
        final tree = literalMap[literals.type * 64 + context];
        _out[_at++] = literalCodes[tree].read(_bits);
      }
      if (_at >= end) return;

      // The first commands repeat the last distance.
      var code = 0;
      if (range > 1) {
        _next(jumps);
        final context = copyCount > 4 ? 3 : copyCount - 2;
        code = jumpCodes[jumpMap[jumps.type * 4 + context]].read(_bits);
      }
      final distance = _distance(code, postfix, direct);
      if (distance <= 0) _damaged();
      final reach = _at < window ? _at : window;
      if (distance > reach) {
        _at = _word(shared, copyCount, distance - reach - 1);
        if (_at > end) _damaged();
        continue;
      }
      if (code > 0) _distances[_latest++ & 3] = distance;
      if (_at + copyCount > end) _damaged();
      for (var i = 0; i < copyCount; i++) {
        _out[_at] = _out[_at - distance];
        _at++;
      }
    }
  }

  int _distance(int code, int postfix, int direct) {
    if (code < 16) {
      return _distances[_latest + _recent[code] & 3] + _shift[code];
    }
    if (code < 16 + direct) return code - 15;
    final rest = code - 16 - direct;
    final low = rest & ((1 << postfix) - 1);
    final high = rest >> postfix;
    final count = (high >> 1) + 1;
    final offset = ((2 + (high & 1)) << count) - 4;
    return ((offset + _bits.read(count)) << postfix) + low + direct + 1;
  }

  /// A word from the dictionary, returns the position after it.
  int _word(_Shared shared, int length, int id) {
    if (length < 4 || length > 24) _damaged();
    final bits = _Shared.wordBits[length];
    final transform = id >> bits;
    if (transform >= _Shared.transformCount) _damaged();
    return shared.writeWord(
      _out,
      _at,
      length,
      id & ((1 << bits) - 1),
      transform,
    );
  }

  // --- Blocks ---------------------------------------------------------------

  _Blocks _blocks() {
    final blocks = _Blocks()..types = _small() + 1;
    if (blocks.types > 1) {
      blocks
        .._typeCode = _code(blocks.types + 2)
        .._lengthCode = _code(26);
      blocks.left = _blockLength(blocks);
    }
    return blocks;
  }

  int _blockLength(_Blocks blocks) {
    final code = blocks._lengthCode!.read(_bits);
    return _blockBase[code] + _bits.read(_blockBits[code]);
  }

  /// Counts a symbol and switches to the next block if the current one is over.
  void _next(_Blocks blocks) {
    if (blocks.left == 0) {
      if (blocks.types == 1) _damaged();
      final code = blocks._typeCode!.read(_bits);
      final type = code == 0
          ? blocks._before
          : code == 1
          ? blocks.type + 1
          : code - 2;
      blocks
        .._before = blocks.type
        ..type = type >= blocks.types ? type - blocks.types : type;
      blocks.left = _blockLength(blocks);
    }
    blocks.left--;
  }

  // --- Codes ----------------------------------------------------------------

  /// Which code applies in which context.
  Uint8List _map(int size, int trees) {
    final map = Uint8List(size);
    if (trees < 2) return map;
    final most = _bits.read(1) == 0 ? 0 : _bits.read(4) + 1;
    final code = _code(trees + most);
    var at = 0;
    while (at < size) {
      final value = code.read(_bits);
      if (value > most) {
        map[at++] = value - most;
      } else if (value == 0) {
        at++;
      } else {
        // A run of zeros.
        at += (1 << value) + _bits.read(value);
        if (at > size) _damaged();
      }
    }
    if (_bits.read(1) == 1) {
      final order = Uint8List(256);
      for (var i = 0; i < 256; i++) {
        order[i] = i;
      }
      for (var i = 0; i < size; i++) {
        final index = map[i];
        final value = order[index];
        map[i] = value;
        for (var j = index; j > 0; j--) {
          order[j] = order[j - 1];
        }
        order[0] = value;
      }
    }
    return map;
  }

  /// Reads the prefix code for [size] symbols.
  _Code _code(int size) {
    final lengths = Uint8List(size);
    final skip = _bits.read(2);
    if (skip == 1) {
      final count = _bits.read(2) + 1;
      final width = (size - 1).bitLength;
      final symbols = [for (var i = 0; i < count; i++) _bits.read(width)];
      final deep = count == 4 && _bits.read(1) == 1;
      final depths = switch (count) {
        1 => const [1],
        2 => const [1, 1],
        3 => const [1, 2, 2],
        _ => deep ? const [1, 2, 3, 3] : const [2, 2, 2, 2],
      };
      for (var i = 0; i < count; i++) {
        if (symbols[i] >= size || lengths[symbols[i]] != 0) _damaged();
        lengths[symbols[i]] = depths[i];
      }
      return _Code(lengths);
    }

    final lengthCodes = Uint8List(18);
    var space = 32;
    var used = 0;
    for (var i = skip; i < 18 && space > 0; i++) {
      final length = _codeLength();
      lengthCodes[_lengthOrder[i]] = length;
      if (length != 0) {
        space -= 32 >> length;
        used++;
      }
    }
    if (space != 0 && used != 1) _damaged();
    final code = _Code(lengthCodes);

    var symbol = 0;
    var last = 8;
    var repeated = 0;
    var count = 0;
    space = 32768;
    while (symbol < size && space > 0) {
      final length = code.read(_bits);
      if (length < 16) {
        count = 0;
        lengths[symbol++] = length;
        if (length != 0) {
          last = length;
          space -= 32768 >> length;
        }
        continue;
      }
      // 16 repeats the last length, 17 stands for symbols that are missing.
      final extra = length - 14;
      final value = length == 16 ? last : 0;
      if (repeated != value) count = 0;
      repeated = value;
      final before = count;
      if (count > 0) count = (count - 2) << extra;
      count += _bits.read(extra) + 3;
      final more = count - before;
      if (symbol + more > size) _damaged();
      if (value != 0) {
        lengths.fillRange(symbol, symbol + more, value);
        space -= more << (15 - value);
      }
      symbol += more;
    }
    if (space != 0) _damaged();
    return _Code(lengths);
  }

  /// Length of a length code: 0 to 5, itself in a fixed code.
  int _codeLength() {
    final bits = _bits.peek(4);
    final (length, width) = switch (bits & 3) {
      0 => (0, 2),
      1 => (4, 2),
      2 => (3, 2),
      _ =>
        (bits & 4) == 0
            ? (2, 3)
            : (bits & 8) == 0
            ? (1, 4)
            : (5, 4),
    };
    _bits.drop(width);
    return length;
  }
}
