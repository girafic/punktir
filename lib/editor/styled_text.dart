import '../format/json_utils.dart';
import '../format/penpot_clipboard.dart';
import '../model/document.dart';
import '../model/shape.dart';
import 'fonts.dart';
import 'shape_factory.dart';
import 'text_edit.dart';

/// [text] from another place without what [document] cannot reach, after
/// `clean-content` in Penpot: typographies of files that are not linked, images
/// from elsewhere and custom fonts of another team.
Json cleanText(
  PenpotText text, {
  required PenpotDocument document,
  required String fileId,
  required FontCatalog fonts,
}) {
  final (:content, fileId: origin, :teamId) = text;
  final isOurTeam =
      teamId == null || teamId == fonts.teamId || origin == fileId;
  return mapTextNodes(content, (node) {
    var next = node;
    final file = node['typographyRefFile'];
    if (file != null &&
        file != fileId &&
        !document.entries.containsKey('files/$file.json')) {
      next = _withoutTypography(next);
    }
    final font = node['fontId'];
    if (!isOurTeam &&
        font is String &&
        font.startsWith('custom-') &&
        fonts[font] == null) {
      next = {
        ..._withoutTypography(next),
        ...?nearestFont(
          const [sourceSans],
          sourceSans.name,
          weight: doubleOr(node['fontWeight'], 400),
          italic: node['fontStyle'] == 'italic',
        ),
      };
    }
    bool isMissing(Json fill) => switch (asJson(fill['fillImage'])) {
      null => false,
      final image => !document.mediaToObject.containsKey('${image['id']}'),
    };
    final fills = asJsonList(node['fills']);
    if (fills.any(isMissing)) {
      final rest = [
        for (final fill in fills)
          if (!isMissing(fill)) fill,
      ];
      next = {
        ...next,
        'fills': rest.isEmpty ? defaultTextAttrs['fills'] : rest,
      };
    }
    return next;
  });
}

Json _withoutTypography(Json node) => {...node}
  ..remove('typographyRefId')
  ..remove('typographyRefFile');

/// The texts among [ids] on [page] below each other, from top to bottom and from
/// left to right. `null` if there is none.
///
/// Like Penpot, it leaves out what is inside of the other layers.
Json? joinedTexts(PenpotPage page, Set<String> ids) {
  final texts =
      [
        for (final id in ids)
          if (page[id] case final shape? when shape.type == ShapeType.text)
            shape,
      ]..sort((a, b) {
        final (one, other) = (a.selrect, b.selrect);
        final rows = one.top.compareTo(other.top);
        return rows == 0 ? one.left.compareTo(other.left) : rows;
      });
  return texts.isEmpty
      ? null
      : joinContents([
          for (final shape in texts)
            asJson(shape.json['content']) ?? emptyTextContent,
        ]);
}
