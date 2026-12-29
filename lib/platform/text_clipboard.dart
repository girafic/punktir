import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';

import 'image_clipboard.dart';

/// Text on the clipboard of the system, with its HTML beside it. Flutter only
/// knows the plain one. Uses the same channel as [ImageClipboard].
abstract final class TextClipboard {
  /// Puts [text] there, and [html] for programs that prefer it.
  static Future<void> write(String text, {required String html}) async {
    final isThere = await ImageClipboard.invoke<bool>('writeText', {
      'text': text,
      'html': html,
      // The format of Windows counts bytes.
      if (defaultTargetPlatform == TargetPlatform.windows)
        'format': clipboardFormatOf(html),
    });
    if (isThere != true) await Clipboard.setData(ClipboardData(text: text));
  }

  /// Both at once, because tablets may ask the person every time. What is not
  /// there is empty.
  static Future<({String text, String html})> read() async {
    final found = await ImageClipboard.invoke<Map<Object?, Object?>>(
      'readText',
    );
    if (found == null) {
      final data = await Clipboard.getData(Clipboard.kTextPlain);
      return (text: data?.text ?? '', html: '');
    }
    return (text: found['text'] as String? ?? '', html: htmlOf(found['html']));
  }
}

/// HTML the way the system has handed it out. Windows puts a header in front,
/// and some programs on Linux use UTF-16.
@visibleForTesting
String htmlOf(Object? value) {
  if (value is String) return value;
  if (value is! Uint8List || value.length < 2) return '';
  final hasMark = value[0] == 0xFF && value[1] == 0xFE;
  if (hasMark || value[0] != 0 && value[1] == 0) {
    return String.fromCharCodes([
      for (var i = hasMark ? 2 : 0; i + 1 < value.length; i += 2)
        if (value[i] | value[i + 1] << 8 case final unit when unit != 0) unit,
    ]);
  }
  final header = latin1.decode(value.sublist(0, value.length.clamp(0, 400)));
  int placeOf(String name) =>
      int.tryParse(
        RegExp('$name:(-?[0-9]+)').firstMatch(header)?[1] ?? '',
      )?.clamp(-1, value.length) ??
      -1;
  var (start, end) = (0, value.length);
  if (header.startsWith('Version:')) {
    // Without the context around it, the first two are -1.
    for (final part in const ['HTML', 'Fragment']) {
      final from = placeOf('Start$part');
      final to = placeOf('End$part');
      if (from <= 0 || to <= from) continue;
      (start, end) = (from, to);
      break;
    }
  }
  final zero = value.indexOf(0, start);
  return utf8.decode(
    Uint8List.sublistView(value, start, zero < 0 || zero > end ? end : zero),
    allowMalformed: true,
  );
}

/// [html] as `HTML Format`, the name for it on the clipboard of Windows.
@visibleForTesting
Uint8List clipboardFormatOf(String html) {
  const before = '<html><body>\r\n<!--StartFragment-->';
  const after = '<!--EndFragment-->\r\n</body></html>';
  String header(int start, int end, int fragment, int fragmentEnd) {
    String line(String name, int place) =>
        '$name:${'$place'.padLeft(10, '0')}\r\n';
    return 'Version:0.9\r\n'
        '${line('StartHTML', start)}${line('EndHTML', end)}'
        '${line('StartFragment', fragment)}${line('EndFragment', fragmentEnd)}';
  }

  final content = utf8.encode(html);
  final start = header(0, 0, 0, 0).length;
  final fragment = start + before.length;
  final fragmentEnd = fragment + content.length;
  final end = fragmentEnd + after.length;
  return Uint8List.fromList([
    ...latin1.encode('${header(start, end, fragment, fragmentEnd)}$before'),
    ...content,
    ...latin1.encode(after),
    0,
  ]);
}
