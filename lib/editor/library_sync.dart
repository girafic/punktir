import '../format/json_utils.dart';
import '../model/document.dart';
import '../model/library.dart';
import '../model/shape.dart';
import 'palette.dart';
import 'reflow.dart';
import 'shape_colors.dart';
import 'structure.dart';
import 'text_edit.dart';

/// Passes changes to colors and typographies on to everything that refers to
/// them, after `sync-file` in Penpot.

/// Sets the color [id] from the library of [fileId] anew wherever it is used:
/// on fills, strokes, shadows, guides and text. Without [item] it no longer
/// exists, then the color value stays and only the reference goes.
///
/// Otherwise this is only about pages of the same file, with [everywhere] about
/// all of them.
PenpotDocument syncColor(
  PenpotDocument document,
  String fileId,
  String id,
  LibraryItem? item, {
  bool everywhere = false,
}) => _eachPage(
  document,
  everywhere ? null : fileId,
  _coloring(fileId, (other) => other == id, (_) => item),
);

/// Brings everything in the file [fileId] that refers to colors and
/// typographies of the library [source] up to its state. What is missing there
/// loses the reference and keeps its appearance.
PenpotDocument syncAssetsFrom(
  PenpotDocument document,
  String fileId,
  String source, {
  List<LibraryItem> colors = const [],
  List<LibraryItem> typographies = const [],
}) {
  final shades = {for (final item in colors) item.id: item};
  final styles = {for (final item in typographies) item.id: item};
  return _eachPage(
    _eachPage(
      document,
      fileId,
      _coloring(source, (_) => true, (id) => shades[id]),
    ),
    fileId,
    _typesetting(source, (_) => true, (id) => styles[id]),
  );
}

/// Sets colors from the library [source] on a shape anew. [find] provides the
/// color, `null` removes the reference.
Shape? Function(Shape shape) _coloring(
  String source,
  bool Function(String id) concerns,
  LibraryItem? Function(String id) find,
) =>
    (shape) => mapColors(shape, (paint) {
      final id = '${paint['fillColorRefId']}';
      if (paint['fillColorRefFile'] != source || !concerns(id)) return paint;
      final item = find(id);
      return item == null
          ? ({...paint}
              ..remove('fillColorRefId')
              ..remove('fillColorRefFile'))
          : _orSame(paint, withLibraryColor(paint, 'fill', item, source));
    });

/// Without a real difference, [before] stays, so that nothing counts as
/// changed.
Json _orSame(Json before, Json after) =>
    sameJson(before, after) ? before : after;

/// The same for the typography [id]. Texts that grow with their content, and
/// the layouts around them, adjust.
PenpotDocument syncTypography(
  PenpotDocument document,
  String fileId,
  String id,
  LibraryItem? item, {
  bool everywhere = false,
}) => _eachPage(
  document,
  everywhere ? null : fileId,
  _typesetting(fileId, (other) => other == id, (_) => item),
);

/// The same as [_coloring] for typographies.
Shape? Function(Shape shape) _typesetting(
  String source,
  bool Function(String id) concerns,
  LibraryItem? Function(String id) find,
) => (shape) {
  final content = asJson(shape.json['content']);
  if (shape.type != ShapeType.text || content == null) return null;
  var changed = false;
  var isStyled = false;
  final next = mapTextNodes(content, (node) {
    final id = '${node['typographyRefId']}';
    if (node['typographyRefFile'] != source || !concerns(id)) return node;
    final item = find(id);
    final edited = item == null
        ? ({...node}
            ..remove('typographyRefId')
            ..remove('typographyRefFile'))
        : _orSame(node, {...node, ...typographyAttrs(item, source)});
    if (!identical(edited, node)) {
      changed = true;
      isStyled = isStyled || item != null;
    }
    return edited;
  });
  if (!changed) return null;
  // What comes from the library on a copy is no deviation from its main
  // component, so there is no mark in `touched`.
  final patch = {'content': next};
  return isStyled
      ? fitText(shape.patched(patch, remove: const ['positionData']))
      : shape.patched(patch);
};

PenpotDocument _eachPage(
  PenpotDocument document,
  String? fileId,
  Shape? Function(Shape shape) edit,
) {
  var next = document;
  for (final page in document.pages) {
    if (fileId != null && page.fileId != fileId) continue;
    final changed = <String, Shape>{};
    final resized = <String, Shape>{};
    for (final shape in page.objects.values) {
      final edited = edit(shape);
      if (edited == null) continue;
      changed[shape.id] = edited;
      if (edited.selrect != shape.selrect) resized[shape.id] = edited;
    }
    if (changed.isEmpty) continue;
    // Only what changed its size is recalculated. Otherwise edges would shift
    // in old files where nobody did anything.
    if (resized.isEmpty) {
      next = next.withPage(page.withShapes(changed));
    } else {
      refitGroupsAround(page, resized);
      next = next.withPage(
        reflow(page, page.withShapes({...changed, ...resized})),
      );
    }
  }
  return next;
}
