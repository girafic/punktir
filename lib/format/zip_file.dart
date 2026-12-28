import 'dart:io' show ZLibDecoder, ZLibEncoder;
import 'dart:typed_data';

/// One entry of a ZIP file, still the way it is stored there.
class ZipItem {
  const ZipItem(
    this.file,
    this.start,
    this.length, {
    required this.method,
    required this.size,
    required this.crc,
  });

  /// Stores [content], smaller if [compress] is set.
  factory ZipItem.of(Uint8List content, {bool compress = true}) {
    var stored = content;
    if (compress) {
      final packed = ZLibEncoder(raw: true).convert(content);
      stored = packed is Uint8List ? packed : Uint8List.fromList(packed);
    }
    return ZipItem(
      stored,
      0,
      stored.length,
      method: compress ? _deflated : _asItIs,
      size: content.length,
      crc: _crcOf(content),
    );
  }

  static const int _asItIs = 0;
  static const int _deflated = 8;

  /// Where the stored bytes are, they begin at [start] and there are [length].
  final Uint8List file;
  final int start;
  final int length;
  final int method;

  /// Bytes of the content.
  final int size;
  final int crc;

  Uint8List get stored => Uint8List.sublistView(file, start, start + length);

  /// The content.
  Uint8List read() {
    if (method == _asItIs) return Uint8List.fromList(stored);
    if (method != _deflated) {
      throw FormatException('ZIP method $method is unknown');
    }
    final content = ZLibDecoder(raw: true).convert(stored);
    return content is Uint8List ? content : Uint8List.fromList(content);
  }

  static final Uint32List _crcTable = _makeCrcTable();

  static Uint32List _makeCrcTable() {
    final table = Uint32List(256);
    for (var i = 0; i < 256; i++) {
      var value = i;
      for (var bit = 0; bit < 8; bit++) {
        value = value.isOdd ? 0xEDB88320 ^ (value >> 1) : value >> 1;
      }
      table[i] = value;
    }
    return table;
  }

  static int _crcOf(Uint8List bytes) {
    final table = _crcTable;
    var crc = 0xFFFFFFFF;
    for (var i = 0; i < bytes.length; i++) {
      crc = table[(crc ^ bytes[i]) & 0xFF] ^ (crc >> 8);
    }
    return crc ^ 0xFFFFFFFF;
  }
}

/// Reads and writes ZIP files with any number of entries. What has not changed
/// is copied without unpacking it.
abstract final class Zip {
  static const int _entry = 0x04034B50;
  static const int _listed = 0x02014B50;
  static const int _end = 0x06054B50;
  static const int _bigEnd = 0x06064B50;
  static const int _bigEndLocator = 0x07064B50;

  /// From here on, a number needs the larger fields.
  static const int _max16 = 0xFFFF;
  static const int _max32 = 0xFFFFFFFF;

  /// The entries by name, folders left out. They all refer to [file].
  static Map<String, ZipItem> read(Uint8List file) {
    final data = ByteData.sublistView(file);
    int u16(int at) => data.getUint16(at, Endian.little);
    int u32(int at) => data.getUint32(at, Endian.little);
    int u64(int at) => data.getUint64(at, Endian.little);

    var end = file.length - 22;
    while (end >= 0 && u32(end) != _end) {
      end--;
    }
    if (end < 0) throw const FormatException('The ZIP file is not complete');
    var at = u32(end + 16);
    var stop = at + u32(end + 12);
    if (end >= 20 && u32(end - 20) == _bigEndLocator) {
      final big = u64(end - 12);
      if (u32(big) == _bigEnd) {
        at = u64(big + 48);
        stop = at + u64(big + 40);
      }
    }

    final items = <String, ZipItem>{};
    // The number of entries is not asked: some programs write it too small.
    while (at + 46 <= stop && u32(at) == _listed) {
      final flags = u16(at + 8);
      final nameLength = u16(at + 28);
      final extraLength = u16(at + 30);
      var length = u32(at + 20);
      var size = u32(at + 24);
      var offset = u32(at + 42);
      final name = _decoded(file, at + 46, nameLength);
      if (size == _max32 || length == _max32 || offset == _max32) {
        var extra = at + 46 + nameLength;
        final extraEnd = extra + extraLength;
        while (extra + 4 <= extraEnd) {
          final next = extra + 4 + u16(extra + 2);
          if (u16(extra) == 1) {
            var field = extra + 4;
            int big(int small) {
              if (small != _max32) return small;
              field += 8;
              return u64(field - 8);
            }

            size = big(size);
            length = big(length);
            offset = big(offset);
          }
          extra = next;
        }
      }
      if (flags.isOdd) throw const FormatException('The ZIP file is encrypted');
      if (!name.endsWith('/')) {
        items[name] = ZipItem(
          file,
          offset + 30 + u16(offset + 26) + u16(offset + 28),
          length,
          method: u16(at + 10),
          size: size,
          crc: u32(at + 16),
        );
      }
      at += 46 + nameLength + extraLength + u16(at + 32);
    }
    return items;
  }

  static String _decoded(Uint8List file, int start, int length) {
    final name = Uint8List.sublistView(file, start, start + length);
    return String.fromCharCodes(name);
  }

  /// For names of ASCII characters.
  static Uint8List write(Map<String, ZipItem> items) {
    final now = DateTime.now();
    final time = now.hour << 11 | now.minute << 5 | now.second ~/ 2;
    final date = (now.year - 1980) << 9 | now.month << 5 | now.day;
    var total = 22 + 56 + 20;
    for (final MapEntry(key: name, value: item) in items.entries) {
      total += 30 + 46 + 2 * name.length + item.length;
    }
    if (total > _max32) {
      throw const FormatException('More than 4 GB do not fit in');
    }
    final file = Uint8List(total);
    final data = ByteData.sublistView(file);
    var at = 0;
    void u16(int value) {
      data.setUint16(at, value, Endian.little);
      at += 2;
    }

    void u32(int value) {
      data.setUint32(at, value, Endian.little);
      at += 4;
    }

    void u64(int value) {
      data.setUint64(at, value, Endian.little);
      at += 8;
    }

    void text(String name) {
      for (var i = 0; i < name.length; i++) {
        file[at++] = name.codeUnitAt(i);
      }
    }

    void common(String name, ZipItem item) {
      u16(20);
      u16(0);
      u16(item.method);
      u16(time);
      u16(date);
      u32(item.crc);
      u32(item.length);
      u32(item.size);
      u16(name.length);
      u16(0);
    }

    final offsets = Uint32List(items.length);
    var index = 0;
    for (final MapEntry(key: name, value: item) in items.entries) {
      offsets[index++] = at;
      u32(_entry);
      common(name, item);
      text(name);
      file.setRange(at, at + item.length, item.file, item.start);
      at += item.length;
    }
    final list = at;
    index = 0;
    for (final MapEntry(key: name, value: item) in items.entries) {
      u32(_listed);
      u16(20);
      common(name, item);
      u16(0);
      u16(0);
      u16(0);
      u32(0);
      u32(offsets[index++]);
      text(name);
    }
    final length = at - list;
    if (items.length >= _max16) {
      final big = at;
      u32(_bigEnd);
      u64(44);
      u16(45);
      u16(45);
      u32(0);
      u32(0);
      u64(items.length);
      u64(items.length);
      u64(length);
      u64(list);
      u32(_bigEndLocator);
      u32(0);
      u64(big);
      u32(1);
    }
    final count = items.length < _max16 ? items.length : _max16;
    u32(_end);
    u16(0);
    u16(0);
    u16(count);
    u16(count);
    u32(length);
    u32(list);
    u16(0);
    return Uint8List.sublistView(file, 0, at);
  }
}
