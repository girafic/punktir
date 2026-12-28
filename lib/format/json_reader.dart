import 'dart:convert';
import 'dart:typed_data';

import 'json_utils.dart';

/// Reads JSON from UTF-8 like [decodeJson], for the many thousand shapes of a
/// file.
///
/// They repeat the same names and values all the time. A reader keeps each of
/// them only once for everything it reads, which halves the memory.
class JsonReader {
  /// Longer texts are hardly ever repeated.
  static const int _longest = 64;

  /// Most shapes are not rotated.
  static const Json _identity = {
    'a': 1.0,
    'b': 0.0,
    'c': 0.0,
    'd': 1.0,
    'e': 0.0,
    'f': 0.0,
  };

  static final List<double> _powers = [
    for (var i = 0; i <= 22; i++) double.parse('1e$i'),
  ];

  Uint8List _bytes = Uint8List(0);
  int _at = 0;

  /// Known texts, each one at the first free place from its hash on.
  List<String?> _known = List.filled(1 << 12, null);
  Uint32List _hashes = Uint32List(1 << 12);
  int _count = 0;

  Object? read(Uint8List bytes) {
    _bytes = bytes;
    _at = 0;
    final value = _value();
    while (_at < bytes.length) {
      if (!_isSpace(bytes[_at])) _fail();
      _at++;
    }
    return value;
  }

  Never _fail() => throw FormatException('Unexpected character', null, _at);

  static bool _isSpace(int byte) =>
      byte == 0x20 || byte == 0x0A || byte == 0x0D || byte == 0x09;

  /// The next character that is not a space.
  int _next() {
    final bytes = _bytes;
    while (_at < bytes.length) {
      final byte = bytes[_at];
      if (!_isSpace(byte)) return byte;
      _at++;
    }
    _fail();
  }

  Object? _value() {
    switch (_next()) {
      case 0x7B:
        return _map();
      case 0x5B:
        return _list();
      case 0x22:
        return _text();
      case 0x74:
        _word('true');
        return true;
      case 0x66:
        _word('false');
        return false;
      case 0x6E:
        _word('null');
        return null;
      default:
        return _number();
    }
  }

  void _word(String word) {
    if (_at + word.length > _bytes.length) _fail();
    for (var i = 0; i < word.length; i++) {
      if (_bytes[_at + i] != word.codeUnitAt(i)) _fail();
    }
    _at += word.length;
  }

  Json _map() {
    final map = <String, dynamic>{};
    _at++;
    if (_next() == 0x7D) {
      _at++;
      return map;
    }
    while (true) {
      if (_next() != 0x22) _fail();
      final key = _text();
      if (_next() != 0x3A) _fail();
      _at++;
      map[key] = _value();
      final byte = _next();
      if (byte != 0x2C && byte != 0x7D) _fail();
      _at++;
      if (byte == 0x7D) break;
    }
    return map.length == 6 && _isIdentity(map) ? _identity : map;
  }

  static bool _isIdentity(Json map) =>
      identical(map['a'], 1.0) &&
      identical(map['b'], 0.0) &&
      identical(map['c'], 0.0) &&
      identical(map['d'], 1.0) &&
      identical(map['e'], 0.0) &&
      identical(map['f'], 0.0);

  List<dynamic> _list() {
    final list = <dynamic>[];
    _at++;
    if (_next() == 0x5D) {
      _at++;
      return list;
    }
    while (true) {
      list.add(_value());
      final byte = _next();
      if (byte != 0x2C && byte != 0x5D) _fail();
      _at++;
      if (byte == 0x5D) return list;
    }
  }

  // --- Numbers --------------------------------------------------------------

  num _number() {
    final bytes = _bytes;
    final end = bytes.length;
    final start = _at;
    var at = start;
    final isNegative = bytes[at] == 0x2D;
    if (isNegative) at++;

    // Up to 15 digits, a number can be calculated without any loss.
    var digits = 0;
    var isExact = true;
    final whole = at;
    while (at < end && bytes[at] ^ 0x30 < 10) {
      if (digits > 900000000000000) isExact = false;
      if (isExact) digits = digits * 10 + (bytes[at] ^ 0x30);
      at++;
    }
    if (at == whole || at - whole > 1 && bytes[whole] == 0x30) _fail();
    var scale = 0;
    var isWhole = true;
    if (at < end && bytes[at] == 0x2E) {
      isWhole = false;
      final point = at++;
      while (at < end && bytes[at] ^ 0x30 < 10) {
        if (digits > 900000000000000) isExact = false;
        if (isExact) digits = digits * 10 + (bytes[at] ^ 0x30);
        at++;
      }
      scale = at - point - 1;
      if (scale == 0) _fail();
    }
    if (at < end && bytes[at] | 0x20 == 0x65) {
      isWhole = false;
      isExact = false;
      at++;
      if (at < end && (bytes[at] == 0x2B || bytes[at] == 0x2D)) at++;
      final power = at;
      while (at < end && bytes[at] ^ 0x30 < 10) {
        at++;
      }
      if (at == power) _fail();
    }
    _at = at;
    if (!isExact || scale > 22) {
      final text = String.fromCharCodes(bytes, start, at);
      return isWhole ? num.parse(text) : double.parse(text);
    }
    if (isWhole && !(isNegative && digits == 0)) {
      return isNegative ? -digits : digits;
    }
    final value = digits.toDouble() / _powers[scale];
    return isNegative ? -value : value;
  }

  // --- Texts ----------------------------------------------------------------

  String _text() {
    final bytes = _bytes;
    final start = _at + 1;
    var at = start;
    var hash = 0x811C9DC5;
    while (true) {
      if (at >= bytes.length) _fail();
      final byte = bytes[at];
      if (byte == 0x22) break;
      if (byte == 0x5C || byte >= 0x80 || byte < 0x20) return _special();
      hash = ((hash ^ byte) * 0x01000193) & 0xFFFFFFFF;
      at++;
    }
    _at = at + 1;
    return at - start > _longest
        ? String.fromCharCodes(bytes, start, at)
        : _once(start, at, hash);
  }

  String _once(int start, int end, int hash) {
    final length = end - start;
    final mask = _known.length - 1;
    var place = hash & mask;
    while (true) {
      final known = _known[place];
      if (known == null) break;
      if (_hashes[place] == hash && known.length == length) {
        var i = 0;
        while (i < length && known.codeUnitAt(i) == _bytes[start + i]) {
          i++;
        }
        if (i == length) return known;
      }
      place = (place + 1) & mask;
    }
    final text = String.fromCharCodes(_bytes, start, end);
    _known[place] = text;
    _hashes[place] = hash;
    if (++_count * 2 > _known.length) _grow();
    return text;
  }

  void _grow() {
    final (known, hashes) = (_known, _hashes);
    _known = List.filled(known.length * 2, null);
    _hashes = Uint32List(known.length * 2);
    final mask = _known.length - 1;
    for (var i = 0; i < known.length; i++) {
      final text = known[i];
      if (text == null) continue;
      var place = hashes[i] & mask;
      while (_known[place] != null) {
        place = (place + 1) & mask;
      }
      _known[place] = text;
      _hashes[place] = hashes[i];
    }
  }

  /// With characters beyond ASCII or written as `\n`.
  String _special() {
    final bytes = _bytes;
    var from = _at + 1;
    var at = from;
    final parts = StringBuffer();
    var hasHalves = false;
    void add() {
      if (at > from) {
        parts.write(utf8.decode(Uint8List.sublistView(bytes, from, at)));
      }
    }

    while (true) {
      if (at >= bytes.length) _fail();
      final byte = bytes[at];
      if (byte == 0x22) break;
      if (byte < 0x20) _fail();
      if (byte != 0x5C) {
        at++;
        continue;
      }
      add();
      if (at + 1 >= bytes.length) _fail();
      final code = switch (bytes[at + 1]) {
        0x22 => 0x22,
        0x5C => 0x5C,
        0x2F => 0x2F,
        0x62 => 0x08,
        0x66 => 0x0C,
        0x6E => 0x0A,
        0x72 => 0x0D,
        0x74 => 0x09,
        0x75 => _hex(at + 2),
        _ => _fail(),
      };
      if (code & 0xF800 == 0xD800) hasHalves = true;
      parts.writeCharCode(code);
      at += bytes[at + 1] == 0x75 ? 6 : 2;
      from = at;
    }
    add();
    _at = at + 1;
    final text = parts.toString();
    return hasHalves ? wellFormed(text) : text;
  }

  int _hex(int at) {
    if (at + 4 > _bytes.length) _fail();
    var code = 0;
    for (var i = at; i < at + 4; i++) {
      final byte = _bytes[i];
      final digit = byte >= 0x30 && byte <= 0x39
          ? byte - 0x30
          : (byte | 0x20) >= 0x61 && (byte | 0x20) <= 0x66
          ? (byte | 0x20) - 0x57
          : _fail();
      code = code * 16 + digit;
    }
    return code;
  }
}
