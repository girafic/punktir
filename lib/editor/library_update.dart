import '../format/json_utils.dart';
import '../model/document.dart';
import '../model/library.dart';
import '../model/shape.dart';
import 'fonts.dart';
import 'library_sync.dart';
import 'shape_colors.dart';
import 'sync.dart';
import 'text_edit.dart';
import 'token_apply.dart';
import 'token_values.dart';

/// “Update” for the library of another file, like `sync-file` in Penpot.
///
/// On the server, the package always holds the current state of a library. What
/// the file uses of it only catches up when someone wants it to.

/// What is new from a library and occurs in the file.
class LibraryUpdate {
  const LibraryUpdate({
    required this.id,
    required this.name,
    required this.components,
    required this.colors,
    required this.typographies,
  });

  final String id;
  final String name;
  final List<LibraryItem> components;
  final List<LibraryItem> colors;
  final List<LibraryItem> typographies;
}

/// What the file [fileId] uses from the library [source] and someone changed
/// after [since]. `null` if updating would do nothing.
LibraryUpdate? libraryUpdate(
  PenpotDocument document,
  String fileId,
  String source,
  DateTime since, {
  List<FontFamily> fonts = const [],
}) {
  final used = usedFrom(document, fileId, source);
  if (used.isEmpty) return null;
  final shelf = FileLibrary(document, source);
  List<LibraryItem> fresh(List<LibraryItem> items) => [
    for (final item in items)
      if (used.contains(item.id) && (item.modified?.isAfter(since) ?? false))
        item,
  ];
  final update = LibraryUpdate(
    id: source,
    name: document.fileName(source),
    components: fresh(shelf.components),
    colors: fresh(shelf.colors),
    typographies: fresh(shelf.typographies),
  );
  if (update.components.isEmpty &&
      update.colors.isEmpty &&
      update.typographies.isEmpty) {
    return null;
  }
  final next = updatedFrom(document, fileId, source, fonts: fonts);
  return looksDifferent(document, next, fileId) ? update : null;
}

/// Brings the file [fileId] to the state of the library [source]. It keeps what
/// it determines itself.
PenpotDocument updatedFrom(
  PenpotDocument document,
  String fileId,
  String source, {
  List<FontFamily> fonts = const [],
}) {
  final shelf = FileLibrary(document, source);
  final next = syncAssetsFrom(
    syncFrom(document, fileId, source),
    fileId,
    source,
    colors: shelf.colors,
    typographies: shelf.typographies,
  );
  if (identical(next, document)) return document;
  // Copies bring the values of the tokens that are active in the library.
  // Others can be active here.
  final old = {for (final page in document.pages) page.id: page};
  return propagateTokens(
    next,
    fileId,
    const {},
    resolveTokens(FileLibrary(next, fileId).tokens.active),
    fonts: fonts,
    only: {
      for (final page in next.pages)
        if (page.fileId == fileId)
          if (old[page.id] case final before? when !identical(before, page))
            for (final shape in page.changedSince(before)) shape.id,
    },
  );
}

/// Detaches everything from the library [source] that can be detached. Copies
/// of its components stay copies, as in Penpot.
PenpotDocument detachedFrom(
  PenpotDocument document,
  String fileId,
  String source,
) => syncAssetsFrom(document, fileId, source);

/// Entries of the library [source] that occur in the file [fileId].
Set<String> usedFrom(PenpotDocument document, String fileId, String source) {
  final used = <String>{};
  for (final page in document.pages) {
    if (page.fileId != fileId) continue;
    for (final shape in page.objects.values) {
      if (shape.json['componentFile'] == source) {
        used.add('${shape.json['componentId']}');
      }
      mapColors(shape, (paint) {
        if (paint['fillColorRefFile'] == source) {
          used.add('${paint['fillColorRefId']}');
        }
        return paint;
      });
      final content = asJson(shape.json['content']);
      if (shape.type != ShapeType.text || content == null) continue;
      mapTextNodes(content, (node) {
        if (node['typographyRefFile'] == source) {
          used.add('${node['typographyRefId']}');
        }
        return node;
      });
    }
  }
  return used;
}

/// Whether anything really differs on the pages of the file [fileId].
bool looksDifferent(
  PenpotDocument before,
  PenpotDocument after,
  String fileId,
) {
  final old = {for (final page in before.pages) page.id: page};
  for (final page in after.pages) {
    if (page.fileId != fileId || identical(old[page.id], page)) continue;
    final was = old[page.id];
    if (was == null ||
        was.goneSince(page).isNotEmpty ||
        page.goneSince(was).isNotEmpty ||
        !sameJson(was.meta, page.meta) ||
        page
            .changedSince(was)
            .any((shape) => !sameJson(was[shape.id]?.json, shape.json))) {
      return true;
    }
  }
  return false;
}
