import 'dart:convert';
import 'dart:typed_data';

import 'package:archive/archive.dart';

/// Objects of a PDF file with their directory.
class PdfFile {
  final List<Uint8List?> _objects = [];

  /// Number for an object whose content is only known later.
  int reserve() {
    _objects.add(null);
    return _objects.length;
  }

  void set(int id, String content) => _objects[id - 1] = latin1.encode(content);

  int add(String content) {
    final id = reserve();
    set(id, content);
    return id;
  }

  /// [entries] are the entries besides length and filter. With [filter],
  /// [bytes] are packed already.
  int addStream(String entries, List<int> bytes, {String? filter}) {
    final packed = filter == null
        ? const ZLibEncoder().encodeBytes(bytes)
        : bytes;
    final out = BytesBuilder()
      ..add(
        latin1.encode(
          '<< $entries /Filter /${filter ?? 'FlateDecode'} '
          '/Length ${packed.length} >>\nstream\n',
        ),
      )
      ..add(packed)
      ..add(latin1.encode('\nendstream'));
    _objects.add(out.takeBytes());
    return _objects.length;
  }

  /// Text as it appears in the information about the file.
  static String text(String value) {
    final hex = [
      for (final unit in value.codeUnits)
        unit.toRadixString(16).padLeft(4, '0').toUpperCase(),
    ].join();
    return '<FEFF$hex>';
  }

  Uint8List finish({required int catalog, required int info}) {
    final out = BytesBuilder();
    void write(String text) => out.add(latin1.encode(text));
    // The second line tells programs that the file does not only contain text.
    write('%PDF-1.7\n%\u00E2\u00E3\u00CF\u00D3\n');
    final offsets = <int>[];
    for (final (index, object) in _objects.indexed) {
      offsets.add(out.length);
      write('${index + 1} 0 obj\n');
      out.add(object!);
      write('\nendobj\n');
    }
    final start = out.length;
    write('xref\n0 ${offsets.length + 1}\n0000000000 65535 f \n');
    for (final offset in offsets) {
      write('${'$offset'.padLeft(10, '0')} 00000 n \n');
    }
    write(
      'trailer\n<< /Size ${offsets.length + 1} /Root $catalog 0 R '
      '/Info $info 0 R >>\nstartxref\n$start\n%%EOF\n',
    );
    return out.takeBytes();
  }
}
