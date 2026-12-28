import 'dart:convert';
import 'dart:typed_data';

import '../model/path_data.dart';
import 'json_utils.dart';

/// Keyword from Clojure, for example `:fill-color`.
class TransitKeyword {
  const TransitKeyword(this.name);

  final String name;

  /// This is how Penpot writes keys in the file format: `fillColor`.
  /// Identifiers stay as they are.
  String get camel => _uuid.hasMatch(name)
      ? name
      : name.replaceAllMapped(
          RegExp('-+(.)'),
          (match) => match[1]!.toUpperCase(),
        );

  static final RegExp _uuid = RegExp(r'^[0-9a-f]{8}(?:-[0-9a-f]{4}){3}-');

  @override
  String toString() => name;
}

/// Reads Transit in the notation `json-verbose`, which Penpot uses to put
/// copied shapes on the clipboard, and turns it into ordinary JSON:
///
/// Keywords become text, in camel case if they are keys. IDs, sets and records
/// such as `~#point` lose their tag, empty things are dropped. [onTagged]
/// decides about the other tags.
Object? readTransit(
  String text, {
  Object? Function(String tag, Object? value)? onTagged,
}) => transitValue(jsonDecode(text), onTagged: onTagged);

/// Like [readTransit], for a part of an answer that was read already.
Object? transitValue(
  Object? json, {
  Object? Function(String tag, Object? value)? onTagged,
}) {
  Object? scalar(String text) {
    if (text.length < 2 || text[0] != '~') return text;
    final rest = text.substring(2);
    return switch (text[1]) {
      ':' || r'$' => TransitKeyword(rest),
      '~' || '^' || '`' => text.substring(1),
      'i' || 'n' => int.tryParse(rest) ?? rest,
      'd' || 'f' => double.tryParse(rest) ?? rest,
      '?' => rest == 't',
      '_' => null,
      'b' => base64.decode(rest),
      'z' => null,
      // IDs, times and addresses are text in the file format too.
      _ => rest,
    };
  }

  Object? plain(Object? value) => value is TransitKeyword ? value.name : value;

  Object? visit(Object? node) {
    if (node is String) return scalar(node);
    if (node is List) return [for (final item in node) plain(visit(item))];
    final map = asJson(node);
    if (map == null) return node;
    if (map.length == 1 && map.keys.single.startsWith('~#')) {
      final tag = map.keys.single.substring(2);
      final value = visit(map.values.single);
      return onTagged == null ? value : onTagged(tag, value);
    }
    final result = <String, dynamic>{};
    for (final MapEntry(:key, :value) in map.entries) {
      final read = plain(visit(value));
      if (read == null) continue;
      final name = scalar(key);
      result[name is TransitKeyword ? name.camel : '$name'] = read;
    }
    return result;
  }

  return plain(visit(json));
}

/// Turns the short notation `json` of Transit into the verbose one that
/// [transitValue] reads. Every shape of a page that the server hands out is
/// written in it.
///
/// Maps are lists starting with `^ ` in it, and what repeats is only there the
/// first time, afterwards as a short form such as `^4`.
Object? expandTransit(String text) => _TransitCache().expand(jsonDecode(text));

class _TransitCache {
  static const int _digits = 44;
  static const int _firstDigit = 48;

  final List<String> _known = [];

  String _text(String text, {required bool isKey}) {
    if (text.startsWith('^')) {
      return _known[text.codeUnits
          .skip(1)
          .fold(0, (index, unit) => index * _digits + unit - _firstDigit)];
    }
    if (text.length > 3 && (isKey || _tagged.hasMatch(text))) {
      if (_known.length == _digits * _digits) _known.clear();
      _known.add(text);
    }
    return text;
  }

  static final RegExp _tagged = RegExp(r'^~[:$#]');

  Object? expand(Object? node) {
    if (node is String) return _text(node, isKey: false);
    if (node is! List || node.isEmpty) return node;
    if (node.first == '^ ') {
      return <String, dynamic>{
        for (var i = 1; i + 1 < node.length; i += 2)
          _text('${node[i]}', isKey: true): expand(node[i + 1]),
      };
    }
    final items = [for (final item in node) expand(item)];
    return switch (items) {
      [final String tag, final value] when tag.startsWith('~#') => {tag: value},
      _ => items,
    };
  }
}

/// Outline from Penpot's binary form: 28 bytes per segment, as a path in SVG
/// notation.
String pathFromBytes(Uint8List bytes) {
  final data = ByteData.sublistView(bytes);
  final out = StringBuffer();
  for (var at = 0; at + 28 <= bytes.length; at += 28) {
    String numbers(List<int> places) => [
      for (final place in places)
        numberText(data.getFloat32(at + place, Endian.little), digits: 4),
    ].join(',');
    out.write(switch (data.getInt16(at, Endian.little)) {
      1 => 'M${numbers(const [20, 24])}',
      2 => 'L${numbers(const [20, 24])}',
      3 => 'C${numbers(const [4, 8, 12, 16, 20, 24])}',
      4 => 'Z',
      _ => '',
    });
  }
  return '$out';
}

// --- Writing ----------------------------------------------------------------

/// Text as it appears in Transit. If it starts with one of the characters that
/// mean something there, a tilde goes in front of it.
String transitText(String text) => text.startsWith(_reserved) ? '~$text' : text;

final RegExp _reserved = RegExp('[~^`]');

/// Key from the file format as a keyword: `~:fill-color`.
String transitKey(String camel) => _keys[camel] ??=
    '~:${camel.replaceAllMapped(RegExp('[A-Z]'), (match) => '-${match[0]!.toLowerCase()}')}';

final Map<String, String> _keys = {};

String transitBytes(Uint8List bytes) => '~b${base64.encode(bytes)}';

/// Counterpart of [pathFromBytes].
Uint8List pathToBytes(PathData path) {
  final data = ByteData(path.segments.length * 28);
  for (final (i, segment) in path.segments.indexed) {
    final at = i * 28;
    void write(int place, List<double> numbers) {
      for (final (j, number) in numbers.indexed) {
        data.setFloat32(at + place + j * 4, number, Endian.little);
      }
    }

    data.setInt16(at, switch (segment.type) {
      SegmentType.move => 1,
      SegmentType.line => 2,
      SegmentType.curve => 3,
      SegmentType.close => 4,
    }, Endian.little);
    if (segment.type == SegmentType.curve) {
      write(4, [segment.c1x, segment.c1y, segment.c2x, segment.c2y]);
    }
    if (segment.type != SegmentType.close) write(20, [segment.x, segment.y]);
  }
  return data.buffer.asUint8List();
}
