import '../format/json_utils.dart';
import '../model/document.dart';
import '../model/library.dart';
import 'library_files.dart';

/// Colors of a library.
typedef ColorShelf = ({String fileId, String name, List<LibraryItem> colors});

/// Takes over a color from the library [fileId], with a reference to it.
typedef LibraryPicked = void Function(LibraryItem item, String fileId);

/// Colors offered by the color picker.
class ColorPalette {
  const ColorPalette({
    required this.used,
    required this.library,
    required this.fileId,
    this.linked = const [],
    this.onAdd,
  });

  factory ColorPalette.of(
    PenpotDocument document,
    PenpotPage page, {
    LibraryItem Function(String hex, double opacity)? onAdd,
  }) {
    final counts = <String, int>{};
    void count(Object? color) {
      if (color is String && color.length == 7) {
        final hex = color.toLowerCase();
        counts[hex] = (counts[hex] ?? 0) + 1;
      }
    }

    void visit(Object? node) {
      if (node is Map) {
        for (final key in const ['fillColor', 'strokeColor', 'color']) {
          count(node[key]);
        }
        node.values.forEach(visit);
      } else if (node is List) {
        node.forEach(visit);
      }
    }

    for (final shape in page.objects.values) {
      if (shape.isRoot) continue;
      for (final key in const ['fills', 'strokes', 'shadow', 'content']) {
        visit(shape.json[key]);
      }
    }
    final sorted = counts.keys.toList()
      ..sort((a, b) => counts[b]!.compareTo(counts[a]!));
    return ColorPalette(
      used: sorted.take(24).toList(),
      library: FileLibrary(document, page.fileId).colors,
      fileId: page.fileId,
      linked: [
        for (final id in librariesOf(document, page.fileId))
          (
            fileId: id,
            name: document.fileName(id),
            colors: FileLibrary(document, id).colors,
          ),
      ],
      onAdd: onAdd,
    );
  }

  /// Colors of the page, the most frequent first.
  final List<String> used;

  /// Colors and gradients of the file.
  final List<LibraryItem> library;
  final String fileId;

  /// Libraries of other files that this one uses.
  final List<ColorShelf> linked;

  /// Adds a color to the library.
  final LibraryItem Function(String hex, double opacity)? onAdd;
}

/// Sets a color, a gradient or an image from the library. The reference stays,
/// so it changes with the library.
Json withLibraryColor(
  Json entry,
  String prefix,
  LibraryItem item,
  String fileId,
) {
  final next = {...entry}
    ..remove('${prefix}Color')
    ..remove('${prefix}ColorGradient')
    ..remove('${prefix}Image');
  final gradient = asJson(item.json['gradient']);
  final image = asJson(item.json['image']);
  return {
    ...next,
    if (image != null)
      '${prefix}Image': image
    else if (gradient != null)
      '${prefix}ColorGradient': gradient
    else
      '${prefix}Color': item.json['color'],
    '${prefix}Opacity': doubleOr(item.json['opacity'], 1),
    '${prefix}ColorRefId': item.id,
    '${prefix}ColorRefFile': fileId,
  };
}

/// Replaces a color or gradient with an image.
Json withImagePaint(Json entry, String prefix, Json image) {
  final next = {...entry};
  for (final suffix in const [
    'Color',
    'ColorGradient',
    'ColorRefId',
    'ColorRefFile',
  ]) {
    next.remove('$prefix$suffix');
  }
  return {
    ...next,
    '${prefix}Image': image,
    '${prefix}Opacity': next['${prefix}Opacity'] ?? 1,
  };
}

/// Text attributes of a typography with the reference to it.
Json typographyAttrs(LibraryItem item, String fileId) => {
  for (final key in const [
    'fontId',
    'fontFamily',
    'fontVariantId',
    'fontSize',
    'fontWeight',
    'fontStyle',
    'lineHeight',
    'letterSpacing',
    'textTransform',
  ])
    key: ?item.json[key],
  'typographyRefId': item.id,
  'typographyRefFile': fileId,
};
