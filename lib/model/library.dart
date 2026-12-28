import '../format/json_utils.dart';
import '../format/token_store.dart';
import 'document.dart';
import 'tokens.dart';

/// Entry in the library of a file: color, typography or component.
class LibraryItem {
  const LibraryItem(this.json);

  final Json json;

  String get id => '${json['id']}';
  String get name => json['name'] as String? ?? '';

  /// Folders, separated by `/`.
  String get path => json['path'] as String? ?? '';
  String get fullName => path.isEmpty ? name : '$path / $name';

  /// When it last changed. Old entries do not know.
  DateTime? get modified => DateTime.tryParse('${json['modifiedAt']}');
}

/// Library of a file as it is in the ZIP. Deleted ones are missing.
class FileLibrary {
  FileLibrary(PenpotDocument document, String fileId)
    : colors = _read(document, fileId, 'colors'),
      typographies = _read(document, fileId, 'typographies'),
      components = _read(document, fileId, 'components'),
      tokenStore = TokenStore(document, fileId);

  final List<LibraryItem> colors;
  final List<LibraryItem> typographies;
  final List<LibraryItem> components;

  final TokenStore tokenStore;

  TokenLibrary get tokens => tokenStore.library;

  static List<LibraryItem> _read(
    PenpotDocument document,
    String fileId,
    String kind,
  ) {
    final prefix = 'files/$fileId/$kind/';
    final items = [
      for (final path in document.entries.keys)
        if (path.startsWith(prefix) &&
            path.endsWith('.json') &&
            !path.contains('/', prefix.length))
          if (document.jsonOf(path) case final json?
              when json['deleted'] != true)
            LibraryItem(json),
    ];
    return items..sort(
      (a, b) => a.fullName.toLowerCase().compareTo(b.fullName.toLowerCase()),
    );
  }
}
