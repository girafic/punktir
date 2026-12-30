import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';

import '../editor/fonts.dart' show CutStyle;
import '../format/font_file.dart';
import '../format/penpot_package.dart' show PenpotFormatException;

/// A family with the styles that are installed.
typedef InstalledFont = ({String family, Set<CutStyle> cuts});

/// Files of the fonts that are installed on this device. The canvas draws with
/// them, but does not say where they are.
///
/// The iPad does not tell where they are either, but hands out what is in them.
/// So does the Mac for those that other programs provide from somewhere else.
/// Their counterpart is in `ios/Runner/InstalledFonts.swift`.
abstract final class SystemFonts {
  static const MethodChannel channel = MethodChannel('punktir/fonts');

  static Future<Map<String, List<String>>>? _index;

  /// All styles of [family]. Empty if nothing was found or the font is a
  /// variable one, those only have the outlines of their default state.
  static Future<List<FontFile>> of(String family) async {
    if (!mustAsk) {
      final index = await (_index ??= compute(_search, _folders));
      if (index[family.toLowerCase()] case final paths?) {
        return compute(_read, (family, paths));
      }
      if (!_isMac) return const [];
    }
    final fonts = await _invoke<List<Object?>>('tables', family);
    return fonts == null ? const [] : compute(_assembled, fonts);
  }

  static bool get _isMac =>
      !kIsWeb && defaultTargetPlatform == TargetPlatform.macOS;

  /// Everything that is installed. On the iPad, fonts from other apps are
  /// missing, see [ask].
  static Future<List<InstalledFont>> all() async {
    if (!mustAsk && !_isMac) return compute(_list, _folders);
    final found = await _invoke<Map<Object?, Object?>>('families');
    return [
      if (found != null)
        for (final MapEntry(:key, :value) in found.entries)
          (
            family: '$key',
            cuts: {
              for (final [weight, italic]
                  in (value! as List<Object?>).cast<List<Object?>>())
                (weight: weight! as int, italic: italic == 1),
            },
          ),
    ];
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

  static Future<T?> _invoke<T>(String method, [Object? arguments]) async {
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
      return ['/System/Library/Fonts', '/Library/Fonts', '$home/Library/Fonts'];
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
    for (final file in _filesIn(folders)) {
      for (final font in {
        for (final (:family, cuts: _) in fontsIn(file)) family,
      }) {
        (found[font.toLowerCase()] ??= []).add(file.path);
      }
    }
    return found;
  }

  static List<InstalledFont> _list(List<String> folders) {
    final found = <String, Set<CutStyle>>{};
    for (final file in _filesIn(folders)) {
      for (final (:family, :cuts) in fontsIn(file)) {
        (found[family] ??= {}).addAll(cuts);
      }
    }
    return [
      for (final MapEntry(:key, :value) in found.entries)
        (family: key, cuts: value),
    ];
  }

  static Iterable<File> _filesIn(List<String> folders) sync* {
    for (final folder in folders) {
      final List<FileSystemEntity> entries;
      try {
        entries = Directory(folder).listSync(recursive: true);
      } on FileSystemException {
        // Does not exist here, or the system does not allow it.
        continue;
      }
      for (final entry in entries) {
        if (entry is File && _ending.hasMatch(entry.path)) yield entry;
      }
    }
  }

  static final RegExp _ending = RegExp(
    r'\.(ttf|otf|ttc|otc)$',
    caseSensitive: false,
  );

  /// The fonts in [file]. Only reads what is needed for that, some of the files
  /// are very large.
  @visibleForTesting
  static List<InstalledFont> fontsIn(File file) {
    final RandomAccessFile reader;
    try {
      reader = file.openSync();
    } on FileSystemException {
      return const [];
    }
    ByteData read(int from, int length) {
      reader.setPositionSync(from);
      return ByteData.sublistView(reader.readSync(length));
    }

    InstalledFont? fontAt(int start) {
      final count = read(start + 4, 2).getUint16(0);
      final directory = read(start + 12, count * 16);
      final tables = {
        for (var at = 0; at < count * 16; at += 16)
          directory.getUint32(at): (
            start: directory.getUint32(at + 8),
            length: directory.getUint32(at + 12),
          ),
      };
      final names = tables[_nameTable];
      if (names == null) return null;
      final found = FontFile.namesIn(
        Uint8List.sublistView(read(names.start, names.length)),
        0,
      );
      final family = (found[16] ?? found[1])?.trim() ?? '';
      if (family.isEmpty) return null;
      final style = tables[_styleTable];
      final about = style == null ? null : read(style.start, 64);
      final head = tables[_headTable];
      // Like in [FontFile.parse].
      final italic =
          about != null && about.getUint16(62) & 1 == 1 ||
          head != null && read(head.start + 44, 2).getUint16(0) & 2 == 2;
      final weights = switch (tables[_axisTable]) {
        final axes? => _weightsIn(read(axes.start, axes.length)),
        null => const <int>[],
      };
      return (
        family: family,
        cuts: {
          if (weights.isEmpty)
            // Some fonts count from 1 to 9.
            switch (about?.getUint16(4) ?? 400) {
              final weight when weight < 10 => (
                weight: weight.clamp(1, 9) * 100,
                italic: italic,
              ),
              final weight => (
                weight: ((weight / 100).round() * 100).clamp(100, 900),
                italic: italic,
              ),
            },
          for (final weight in weights) (weight: weight, italic: italic),
        },
      );
    }

    try {
      final head = read(0, 12);
      if (head.getUint32(0) != _collection) return [?fontAt(0)];
      final starts = read(12, head.getUint32(8) * 4);
      return [
        for (var at = 0; at < starts.lengthInBytes; at += 4)
          ?fontAt(starts.getUint32(at)),
      ];
    } on Object {
      // Damaged or not a font.
      return const [];
    } finally {
      reader.closeSync();
    }
  }

  /// The weights that a variable font can have.
  static List<int> _weightsIn(ByteData axes) {
    final start = axes.getUint16(4);
    final size = axes.getUint16(10);
    for (var i = 0; i < axes.getUint16(8); i++) {
      final at = start + i * size;
      if (axes.getUint32(at) != _weightAxis) continue;
      final lightest = axes.getInt32(at + 4) / 65536;
      final boldest = axes.getInt32(at + 12) / 65536;
      return [
        for (var weight = 100; weight <= 900; weight += 100)
          if (weight >= lightest && weight <= boldest) weight,
      ];
    }
    return const [];
  }

  /// What is at the start of a file with several fonts, `ttcf`.
  static const int _collection = 0x74746366;
  static const int _nameTable = 0x6E616D65;
  static const int _styleTable = 0x4F532F32;
  static const int _headTable = 0x68656164;
  static const int _axisTable = 0x66766172;
  static const int _weightAxis = 0x77676874;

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
