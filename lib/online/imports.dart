import 'dart:convert';
import 'dart:typed_data';

import 'package:archive/archive.dart';

import '../format/json_utils.dart';
import '../l10n/l10n.dart';

/// Library that an imported file used on another server. Several in the team
/// have its name, or the account may not change the only one.
class MissingLibrary {
  const MissingLibrary({
    required this.id,
    required this.name,
    required this.candidates,
  });

  factory MissingLibrary.fromJson(Json json) => MissingLibrary(
    id: '${json['id'] ?? ''}',
    name: '${json['name'] ?? ''}',
    candidates: [
      for (final candidate in asJsonList(json['candidates']))
        (
          id: '${candidate['id'] ?? ''}',
          label:
              '${candidate['name'] ?? ''} (${candidate['projectName'] ?? ''})',
        ),
    ],
  );

  final String id;
  final String name;
  final List<({String id, String label})> candidates;
}

/// What became of a file from a package.
class ImportedFile {
  const ImportedFile({
    required this.id,
    required this.name,
    required this.linked,
    required this.missing,
  });

  factory ImportedFile.fromJson(Json json) => ImportedFile(
    id: '${json['id'] ?? ''}',
    name: '${json['name'] ?? ''}',
    linked: [
      for (final library in asJsonList(json['done']))
        '${library['name'] ?? ''}',
    ],
    missing: [
      for (final library in asJsonList(json['pending']))
        MissingLibrary.fromJson(library),
    ],
  );

  final String id;
  final String name;

  /// Libraries that the server has found by their name.
  final List<String> linked;
  final List<MissingLibrary> missing;
}

/// Identifiers handed out by the server, in the order of the files in the
/// package, and those with libraries from outside. Older servers do not always
/// name them.
typedef ImportResult = ({List<String> ids, List<ImportedFile> files});

ImportResult importResultFrom(Object? answer) => (
  ids: asStringList(answer is Map ? answer['fileIds'] : answer),
  files: [
    if (answer is Map)
      if (answer['resolution'] case final Map<Object?, Object?> files)
        for (final file in files.values)
          if (asJson(file) case final file?) ImportedFile.fromJson(file),
  ],
);

/// A package on the way to the server and the files in it.
class ImportPackage {
  ImportPackage(this.name, this.bytes);

  /// Without the extension.
  final String name;
  final Uint8List bytes;

  /// Known after [check].
  List<({String name, bool isShared})> files = const [];

  /// Why it does not work.
  String? problem;

  bool get isFine => problem == null;

  /// Only looks at the list of contents. The server takes more formats than the
  /// editor can open, the old ones for example.
  void check() {
    files = [(name: name, isShared: false)];
    if (_isOld) return;
    try {
      final manifest = ZipDecoder()
          .decodeBytes(bytes)
          .findFile('manifest.json');
      final json = manifest == null
          ? null
          : asJson(jsonDecode(utf8.decode(manifest.content)));
      final listed = asJsonList(json?['files']);
      if (json?['type'] == 'penpot/export-files' && listed.isNotEmpty) {
        files = [
          for (final file in listed)
            (
              name: '${file['name'] ?? name}',
              isShared: file['isShared'] == true,
            ),
        ];
        return;
      }
    } on Object {
      // Neither a ZIP archive nor a list of contents.
    }
    problem = tr('This file appears to be damaged.');
  }

  /// The number that binfile-v1 begins with.
  static const List<int> _oldMark = [
    0x0B, 0x1A, 0x86, 0x50, 0x63, 0xA1, 0x5F, 0xC5, //
  ];

  bool get _isOld {
    if (bytes.length < _oldMark.length) return false;
    for (final (index, byte) in _oldMark.indexed) {
      if (bytes[index] != byte) return false;
    }
    return true;
  }
}
