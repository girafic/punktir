import 'package:flutter_test/flutter_test.dart';
import 'package:punktir/editor/editor_controller.dart';
import 'package:punktir/editor/sync.dart';
import 'package:punktir/model/shape.dart';

/// What Penpot's `validate.cljc` checks about components and their copies.
void expectValidCopies(EditorController editor) {
  final document = editor.document!;
  for (final page in document.pages) {
    for (final shape in page.objects.values) {
      if (shape.isRoot) continue;
      final parent = page[shape.parentId]!;
      expect(parent.children, contains(shape.id), reason: shape.name);
      expect(
        shape.json['frameId'],
        parent.type == ShapeType.frame ? parent.id : parent.json['frameId'],
        reason: shape.name,
      );
      for (final id in shape.children) {
        expect(page[id]?.parentId, shape.id, reason: shape.name);
      }
      final slots = [for (final id in shape.children) ?swapSlotOf(page[id]!)];
      expect(slots.toSet(), hasLength(slots.length));

      final above = page.ancestorsOf(shape.id).any((s) => s.isComponentRoot);
      if (shape.isComponentRoot) {
        expect(shape.json['componentRoot'] == true, !above, reason: shape.name);
        if (!above) expect(swapSlotOf(shape), isNull);
      }
      if (!shape.isCopy) {
        expect(swapSlotOf(shape), isNull, reason: shape.name);
        continue;
      }
      if (!shape.isComponentRoot) {
        expect(above, isTrue);
        expect(swapSlotOf(shape), isNull);
      }
      final reference = findShape(document, '${shape.json['shapeRef']}');
      if (reference == null) {
        // Only for deleted main components.
        final heads = [shape, ...page.ancestorsOf(shape.id)];
        expect(
          heads.where((s) => s.isComponentRoot).any((head) {
            final file = head.json['componentFile'];
            final id = head.json['componentId'];
            return document.jsonOf(
                  'files/$file/components/$id.json',
                )?['deleted'] ==
                true;
          }),
          isTrue,
          reason: shape.name,
        );
        continue;
      }
      expect(
        reference.shape.json['componentId'],
        shape.json['componentId'],
        reason: shape.name,
      );
    }
  }
}
