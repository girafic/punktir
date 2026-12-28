import '../format/document_edit.dart';
import '../format/json_utils.dart';
import '../l10n/l10n.dart';
import '../model/document.dart';
import '../model/shape.dart';
import 'components.dart';
import 'shape_colors.dart';
import 'shape_factory.dart';
import 'sync.dart';
import 'text_edit.dart';

/// Shapes from another file, prepared for pasting.
typedef Transfer = ({
  /// The target file with the images it still needed for this.
  PenpotDocument document,

  /// Page the shapes come from, without references to nowhere.
  PenpotPage source,

  /// Components whose main component is included. They are created here anew.
  Set<String> mains,

  /// This many copies are no longer attached to their component.
  int detached,
});

/// Prepares [ids] on [source], a page of [from], for [to].
///
/// Images come along. References to colors, typographies and components only
/// stay if the target has them too, for example from the same library. Penpot
/// leaves copies of foreign components linked, even if they do not exist in the
/// target. Here they are detached, otherwise hardly anything could be changed
/// on them.
Transfer transferShapes({
  required PenpotDocument from,
  required PenpotPage source,
  required Iterable<String> ids,
  required PenpotDocument to,
  required String fileId,
}) {
  var page = source;
  var document = to;
  var detached = 0;
  List<Shape> all() => [for (final id in ids) ...page.subtreeOf(id)];

  String componentOf(Shape shape) => '${shape.json['componentId']}';
  bool isKnown(Shape shape) => to.hasComponent(
    '${shape.json['componentFile'] ?? source.fileId}',
    componentOf(shape),
  );
  final mains = {
    for (final shape in all())
      if (shape.isMainComponent && !isKnown(shape)) componentOf(shape),
  };

  bool isLost(Shape head) =>
      !mains.contains(componentOf(head)) &&
      !(isKnown(head) && findShape(to, '${head.json['shapeRef']}') != null);

  void visit(String id) {
    final shape = page[id];
    if (shape == null) return;
    if (shape.isComponentRoot && shape.isCopy) {
      final inner = [
        for (final s in page.subtreeOf(id))
          if (s.id != id && s.isComponentRoot && isLost(s)) s,
      ];
      final isOurs = mains.contains(componentOf(shape));
      if (isLost(shape) || isOurs && inner.any((s) => swapSlotOf(s) != null)) {
        page = detachCopy(from, page, id);
        detached++;
      } else {
        // In the main component next to it, the same piece is now ordinary, the
        // copy still follows it.
        if (isOurs && inner.isNotEmpty) {
          page = page.withShapes({
            for (final s in inner)
              s.id: s.patched(
                const {},
                remove: const ['componentId', 'componentFile', 'componentRoot'],
              ),
          });
        }
        return;
      }
    }
    page[id]!.children.forEach(visit);
  }

  ids.forEach(visit);

  bool has(Object? file, String folder, Object? id) =>
      to.entries.containsKey('files/$file/$folder/$id.json');

  final media = <String, String>{};
  Json image(Json reference) {
    final id = '${reference['id']}';
    if (to.mediaToObject.containsKey(id)) return reference;
    var next = media[id];
    if (next == null) {
      final bytes = from.entries[from.mediaToObject[id]];
      if (bytes == null) return reference;
      (document, next) = withImage(
        document,
        fileId,
        ImageAsset(
          name: reference['name'] as String? ?? tr('Image'),
          bytes: bytes,
          mimeType: reference['mtype'] as String? ?? 'image/png',
          width: doubleOr(reference['width'], 1).round(),
          height: doubleOr(reference['height'], 1).round(),
        ),
        newId,
      );
      media[id] = next;
    }
    return {...reference, 'id': next};
  }

  Json paint(Json paint) {
    final picture = asJson(paint['fillImage']);
    final moved = picture == null ? null : image(picture);
    final isLinked = paint['fillColorRefId'] != null;
    final keeps =
        !isLinked ||
        has(paint['fillColorRefFile'], 'colors', paint['fillColorRefId']);
    if (keeps && identical(moved, picture)) return paint;
    return {
      ...paint,
      'fillImage': ?moved,
      if (!keeps) ...{'fillColorRefId': null, 'fillColorRefFile': null},
    };
  }

  final changed = <String, Shape>{};
  for (final shape in all()) {
    var next = mapColors(shape, paint) ?? shape;
    // Images used to be a shape type of their own.
    if (asJson(shape.json['metadata']) case final picture?
        when picture['id'] is String) {
      final moved = image(picture);
      if (!identical(moved, picture)) next = next.patched({'metadata': moved});
    }
    if (asJson(next.json['content']) case final content?
        when shape.type == ShapeType.text) {
      var isLost = false;
      final linked = mapTextNodes(content, (node) {
        final id = node['typographyRefId'];
        if (id == null || has(node['typographyRefFile'], 'typographies', id)) {
          return node;
        }
        isLost = true;
        return {...node}
          ..remove('typographyRefId')
          ..remove('typographyRefFile');
      });
      if (isLost) next = next.patched({'content': linked});
    }
    if (!identical(next, shape)) changed[shape.id] = next;
  }
  if (changed.isNotEmpty) page = page.withShapes(changed);

  if (all().any((shape) => shape.isVariantContainer)) {
    document = withFeature(document, fileId, 'variants/v1');
  }
  return (document: document, source: page, mains: mains, detached: detached);
}
