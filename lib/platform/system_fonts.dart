import 'dart:io';
import 'dart:typed_data';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';

import '../format/font_file.dart';
import '../format/penpot_package.dart' show PenpotFormatException;

/// Files of the fonts that are installed on this device. The canvas draws with
/// them, but does not say where they are.
///
/// The iPad does not tell where they are either, but hands out what is in them.
/// Its counterpart is in `ios/Runner/InstalledFonts.swift`.
abstract final class SystemFonts {
  static const MethodChannel channel = MethodChannel('punktir/fonts');

  static Future<Map<String, List<String>>>? _index;

  /// All styles of [family]. Empty if nothing was found or the font is a
  /// variable one, those only have the outlines of their default state.
  static Future<List<FontFile>> of(String family) async {
    if (mustAsk) {
      final fonts = await _invoke<List<Object?>>('tables', family);
      return fonts == null ? const [] : compute(_assembled, fonts);
    }
    final index = await (_index ??= compute(_search, _folders));
    final paths = index[family.toLowerCase()];
    return paths == null ? const [] : compute(_read, (family, paths));
  }

  /// Whether fonts from other apps are only there after [ask]. The ones of the
  /// system always are.
  static bool get mustAsk =>
      !kIsWeb && defaultTargetPlatform == TargetPlatform.iOS;

  /// Makes [families] available if they are installed, and returns those that
  /// are. For the others, iPadOS shows a dialog with their names.
  static Future<Set<String>> ask(Set<String> families) async {
    final missing = await _invoke<List<Object?>>('ask', families.toList());
    if (missing == null) return const {};
    final names = {for (final name in missing) '$name'.toLowerCase()};
    return {
      for (final family in families)
        if (!names.contains(family.toLowerCase())) family,
    };
  }

  static Future<T?> _invoke<T>(String method, Object arguments) async {
    try {
      return await channel.invokeMethod<T>(method, arguments);
    } on MissingPluginException {
      return null;
    }
  }

  /// The styles of a family, each one as its tables.
  static List<FontFile> _assembled(List<Object?> fonts) {
    final files = <FontFile>[];
    for (final tables in fonts) {
      try {
        files.add(
          FontFile.parse(
            FontFile.assemble({
              for (final MapEntry(:key, :value)
                  in (tables! as Map<Object?, Object?>).entries)
                key! as String: value! as Uint8List,
            }),
          ),
        );
      } on PenpotFormatException {
        continue;
      }
    }
    return files;
  }

  static List<String> get _folders {
    final environment = Platform.environment;
    // In the sandbox, macOS points to the folder of the app.
    final home = (environment['HOME'] ?? '')
        .split('/Library/Containers/')
        .first;
    if (Platform.isMacOS) {
      return [
        '/System/Library/Fonts',
        '/Library/Fonts',
        '$home/Library/Fonts',
      ];
    }
    if (Platform.isWindows) {
      return [
        '${environment['SystemRoot']}\\Fonts',
        '${environment['LOCALAPPDATA']}\\Microsoft\\Windows\\Fonts',
      ];
    }
    if (Platform.isLinux) {
      return [
        '/usr/share/fonts',
        '/usr/local/share/fonts',
        '$home/.local/share/fonts',
        '$home/.fonts',
      ];
    }
    return const ['/system/fonts'];
  }

  /// Files by the names of the families in them.
  static Map<String, List<String>> _search(List<String> folders) {
    final found = <String, List<String>>{};
    for (final folder in folders) {
      try {
        for (final entry in Directory(folder).listSync(recursive: true)) {
          if (entry is! File || !_ending.hasMatch(entry.path)) continue;
          for (final family in _familiesIn(entry)) {
            (found[family.toLowerCase()] ??= []).add(entry.path);
          }
        }
      } on FileSystemException {
        // Does not exist here, or the system does not allow it.
      }
    }
    return found;
  }

  static final RegExp _ending = RegExp(
    r'\.(ttf|otf|ttc|otc)$',
    caseSensitive: false,
  );

  /// Only reads the names, some of the files are very large.
  static Set<String> _familiesIn(File file) {
    final RandomAccessFile reader;
    try {
      reader = file.openSync();
    } on FileSystemException {
      return const {};
    }
    Uint8List read(int from, int length) {
      reader.setPositionSync(from);
      return reader.readSync(length);
    }

    String? familyAt(int start) {
      final count = ByteData.sublistView(read(start + 4, 2)).getUint16(0);
      final directory = ByteData.sublistView(read(start + 12, count * 16));
      for (var at = 0; at < count * 16; at += 16) {
        // The table `name`.
        if (directory.getUint32(at) != 0x6E616D65) continue;
        final names = FontFile.namesIn(
          read(directory.getUint32(at + 8), directory.getUint32(at + 12)),
          0,
        );
        return names[16] ?? names[1];
      }
      return null;
    }

    try {
      final head = ByteData.sublistView(read(0, 12));
      // Collections start with `ttcf`.
      if (head.getUint32(0) != 0x74746366) return {?familyAt(0)};
      final starts = ByteData.sublistView(read(12, head.getUint32(8) * 4));
      return {
        for (var at = 0; at < starts.lengthInBytes; at += 4)
          ?familyAt(starts.getUint32(at)),
      };
    } on Object {
      // Damaged or not a font.
      return const {};
    } finally {
      reader.closeSync();
    }
  }

  static List<FontFile> _read((String, List<String>) request) {
    final (family, paths) = request;
    final fonts = <FontFile>[];
    for (final path in paths) {
      try {
        for (final bytes in FontFile.split(File(path).readAsBytesSync())) {
          final font = FontFile.parse(bytes);
          if (font.family.toLowerCase() != family.toLowerCase()) continue;
          if (font.isVariable) return const [];
          fonts.add(font);
        }
      } on FileSystemException {
        continue;
      } on PenpotFormatException {
        continue;
      }
    }
    return fonts;
  }
}
