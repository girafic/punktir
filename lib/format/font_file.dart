import 'dart:convert';
import 'dart:typed_data';

import 'package:archive/archive.dart' show ZLibDecoder;

import '../l10n/l10n.dart';
import 'penpot_package.dart' show PenpotFormatException;
import 'woff2.dart';

/// What a TrueType or OpenType file says about the font.
class FontFile {
  const FontFile._(
    this.bytes, {
    required this.family,
    required this.style,
    required this.weight,
    required this.italic,
  });

  /// Throws a [PenpotFormatException] if Flutter cannot read the file. It
  /// unpacks WOFF and WOFF2.
  factory FontFile.parse(Uint8List bytes) {
    final broken = PenpotFormatException(tr('The font file is damaged.'));
    if (bytes.length < 12) throw broken;
    final data = ByteData.sublistView(bytes);
    switch (latin1.decode(Uint8List.sublistView(bytes, 0, 4))) {
      case '\x00\x01\x00\x00' || 'true' || 'OTTO':
        break;
      case 'wOFF' || 'wOF2':
        final Uint8List plain;
        try {
          plain = bytes[3] == 0x32 ? unpackWoff2(bytes) : _unpack(bytes, data);
        } on Object {
          throw broken;
        }
        return FontFile.parse(plain);
      case 'ttcf':
        throw PenpotFormatException(
          tr(
            'Font collections (TTC) do not work. Use single TTF or OTF files.',
          ),
        );
      default:
        throw PenpotFormatException(
          tr('This is not a TTF, OTF or WOFF file.'),
        );
    }
    try {
      final tables = _tablesOf(bytes, data);
      final style = tables['OS/2'];
      final head = tables['head'];
      final names = namesIn(bytes, tables['name']!);
      return FontFile._(
        bytes,
        family: (names[16] ?? names[1] ?? unnamed).trim(),
        style: (names[17] ?? names[2] ?? '').trim(),
        weight: style == null ? 400 : data.getUint16(style + 4),
        // Some fonts of Apple only say it in one of the two places.
        italic:
            style != null && data.getUint16(style + 62) & 1 == 1 ||
            head != null && data.getUint16(head + 44) & 2 == 2,
      );
    } on Error {
      // Too short or without the necessary tables.
      throw broken;
    }
  }

  /// Stands for a family whose name is missing.
  static String get unnamed => tr('Unnamed');

  final Uint8List bytes;
  final String family;

  /// Name of the style, for example “Bold Italic”.
  final String style;

  /// 100 to 900. The engine picks the style by this as well.
  final int weight;
  final bool italic;

  /// Whether it contains several styles in one, between which it can move.
  bool get isVariable =>
      _tablesOf(bytes, ByteData.sublistView(bytes)).containsKey('fvar');

  /// The same font, but as a style with [weight] and [italic]. The engine
  /// believes the file, Penpot what was given when uploading.
  FontFile asCut(int weight, {required bool italic}) {
    if (weight == this.weight && italic == this.italic) return this;
    final changed = Uint8List.fromList(bytes);
    final data = ByteData.sublistView(changed);
    final tables = _tablesOf(changed, data);
    int flag(int bits, int mask, {required bool isSet}) =>
        isSet ? bits | mask : bits & ~mask;
    if (tables['OS/2'] case final table?) {
      data
        ..setUint16(table + 4, weight)
        ..setUint16(
          table + 62,
          flag(data.getUint16(table + 62), 1, isSet: italic),
        );
    }
    if (tables['head'] case final table?) {
      data.setUint16(
        table + 44,
        flag(
          flag(data.getUint16(table + 44), 1, isSet: weight >= 600),
          2,
          isSet: italic,
        ),
      );
    }
    return FontFile._(
      changed,
      family: family,
      style: style,
      weight: weight,
      italic: italic,
    );
  }

  /// Where every table starts.
  static Map<String, int> _tablesOf(Uint8List bytes, ByteData data) => {
    for (var i = 0; i < data.getUint16(4); i++)
      latin1.decode(Uint8List.sublistView(bytes, 12 + i * 16, 16 + i * 16)):
          data.getUint32(20 + i * 16),
  };

  /// Turns a WOFF file back into the font inside it. Every table is packed
  /// separately.
  static Uint8List _unpack(Uint8List bytes, ByteData data) {
    final tables = <String, Uint8List>{};
    for (var i = 0; i < data.getUint16(12); i++) {
      final at = 44 + i * 20;
      final start = data.getUint32(at + 4);
      final packed = data.getUint32(at + 8);
      final length = data.getUint32(at + 12);
      final raw = Uint8List.sublistView(bytes, start, start + packed);
      tables[latin1.decode(Uint8List.sublistView(bytes, at, at + 4))] =
          packed < length
          ? Uint8List.fromList(const ZLibDecoder().decodeBytes(raw))
          : raw;
    }
    return assembleFont(data.getUint32(4), tables);
  }

  /// The single fonts of a collection (TTC), otherwise the file itself.
  static List<Uint8List> split(Uint8List bytes) {
    final data = ByteData.sublistView(bytes);
    if (latin1.decode(Uint8List.sublistView(bytes, 0, 4)) != 'ttcf') {
      return [bytes];
    }
    return [
      for (var i = 0; i < data.getUint32(8); i++)
        _extract(bytes, data, data.getUint32(12 + i * 4)),
    ];
  }

  /// A file with these [tables]. The iPad hands out fonts only like this.
  static Uint8List assemble(Map<String, Uint8List> tables) {
    int padded(int length) => (length + 3) & ~3;
    final tags = tables.keys.toList()..sort();
    final count = tags.length;
    var end = 12 + count * 16;
    final bytes = Uint8List(
      tables.values.fold(end, (sum, table) => sum + padded(table.length)),
    );
    final data = ByteData.sublistView(bytes);
    var power = 0;
    while (2 << power <= count) {
      power++;
    }
    final hasCurves = tables.keys.any((tag) => tag.startsWith('CFF'));
    data
      ..setUint32(0, hasCurves ? 0x4F54544F : 0x00010000)
      ..setUint16(4, count)
      ..setUint16(6, 16 << power)
      ..setUint16(8, power)
      ..setUint16(10, (count - (1 << power)) * 16);
    for (final (index, tag) in tags.indexed) {
      final table = tables[tag]!;
      bytes
        ..setAll(12 + index * 16, latin1.encode(tag.padRight(4)))
        ..setAll(end, table);
      var sum = 0;
      for (var at = end; at < end + table.length; at += 4) {
        sum = (sum + data.getUint32(at)) & 0xFFFFFFFF;
      }
      data
        ..setUint32(16 + index * 16, sum)
        ..setUint32(20 + index * 16, end)
        ..setUint32(24 + index * 16, table.length);
      end += padded(table.length);
    }
    return bytes;
  }

  /// The font whose directory starts at [from], with only its own tables.
  static Uint8List _extract(Uint8List bytes, ByteData data, int from) {
    final count = data.getUint16(from + 4);
    final directory = 12 + count * 16;
    int padded(int length) => (length + 3) & ~3;
    final entries = [
      for (var at = from + 12; at < from + directory; at += 16)
        (offset: data.getUint32(at + 8), length: data.getUint32(at + 12)),
    ];
    var end = directory;
    final result = Uint8List(
      entries.fold(end, (sum, entry) => sum + padded(entry.length)),
    )..setRange(0, directory, bytes, from);
    final head = ByteData.sublistView(result);
    for (final (i, (:offset, :length)) in entries.indexed) {
      head.setUint32(12 + i * 16 + 8, end);
      result.setRange(end, end + length, bytes, offset);
      end += padded(length);
    }
    return result;
  }

  /// Names in the file: 1 and 2 give family and style. “Inter SemiBold” is a
  /// family of its own there, 16 and 17 separate this properly.
  static Map<int, String> namesIn(Uint8List bytes, int table) {
    final data = ByteData.sublistView(bytes);
    final texts = table + data.getUint16(table + 4);
    final found = <int, String>{};
    final ranks = <int, int>{};
    for (var i = 0; i < data.getUint16(table + 2); i++) {
      final record = table + 6 + i * 12;
      final platform = data.getUint16(record);
      final id = data.getUint16(record + 6);
      if (!const {1, 2, 16, 17}.contains(id)) continue;
      final start = texts + data.getUint16(record + 10);
      final raw = Uint8List.sublistView(
        bytes,
        start,
        start + data.getUint16(record + 8),
      );
      // Fonts of the system have their names in many languages. The English one
      // counts, Penpot also reads weight and slant from it.
      final language = data.getUint16(record + 4);
      final rank = switch (platform) {
        3 when language == 0x409 => 4,
        3 when language & 0x3FF == 9 => 3,
        0 => 2,
        1 when language == 0 => 1,
        _ => 0,
      };
      if (rank <= (ranks[id] ?? -1)) continue;
      ranks[id] = rank;
      // Windows and Unicode write UTF-16, the old Mac one byte per character.
      if (platform == 1) {
        found[id] = latin1.decode(raw);
      } else {
        final units = ByteData.sublistView(raw);
        found[id] = String.fromCharCodes([
          for (var at = 0; at + 1 < raw.length; at += 2) units.getUint16(at),
        ]);
      }
    }
    return found;
  }
}
