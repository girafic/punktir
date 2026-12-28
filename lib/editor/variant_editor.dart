import '../l10n/l10n.dart';
import '../model/document.dart';
import '../model/library.dart';
import '../model/shape.dart';
import 'editor_controller.dart';
import 'swap.dart';
import 'sync.dart';
import 'variants.dart';

/// Variants of the selection: create, name and switch them on copies.
class VariantEditor {
  VariantEditor(this._editor);

  final EditorController _editor;

  /// Set that the selection is about: the board itself or that of the selected
  /// variant.
  VariantSet? get selectedSet {
    final document = _editor.document;
    final page = _editor.page;
    final shapes = _editor.selectedShapes;
    if (document == null || page == null || shapes.isEmpty) return null;
    final sets = {
      for (final shape in shapes)
        shape.isVariantContainer ? shape.id : shape.json['variantId'],
    };
    if (sets.length != 1 || sets.single == null) return null;
    return VariantSet.around(document, page, shapes.first);
  }

  /// Selected variants of [set]. Empty if it is about the whole set.
  List<Variant> selectedIn(VariantSet set) => [
    for (final shape in _editor.selectedShapes) ?set[shape.id],
  ];

  /// Components for the library. A set only counts once, with its first variant
  /// and the number of them.
  List<({LibraryItem item, int variants})> get components =>
      componentsIn(_editor.page?.fileId);

  /// The same for the file [fileId], for example a library that came along.
  List<({LibraryItem item, int variants})> componentsIn(String? fileId) {
    final document = _editor.document;
    if (document == null || fileId == null) return const [];
    final all = _editor.libraryOf(fileId).components;
    final result = <({LibraryItem item, int variants})>[];
    final seen = <Object>{};
    for (final item in all) {
      final setId = item.json['variantId'];
      if (setId is! String) {
        result.add((item: item, variants: 0));
        continue;
      }
      if (!seen.add(setId)) continue;
      final siblings = [
        for (final other in all)
          if (other.json['variantId'] == setId) other,
      ];
      final container = document.pages
          .where((p) => p.id == item.json['mainInstancePage'])
          .map((p) => p[setId])
          .nonNulls
          .firstOrNull;
      result.add((
        item:
            siblings
                .where(
                  (s) =>
                      s.json['mainInstanceId'] ==
                      container?.children.lastOrNull,
                )
                .firstOrNull ??
            item,
        variants: siblings.length,
      ));
    }
    return result;
  }

  // --- Creating -------------------------------------------------------------

  List<Shape> get _plainMains => [
    for (final shape in _editor.selectedShapes)
      if (shape.isMainComponent && shape.json['variantId'] == null) shape,
  ];

  bool _allFree(List<Shape> shapes) =>
      shapes.length == _editor.selectedShapes.length &&
      shapes.every(
        (s) =>
            !s.blocked &&
            !_editor.page!.ancestorsOf(s.id).any((a) => a.blocked) &&
            componentEntry(_editor.document!, _editor.page!.fileId, s) != null,
      );

  /// A single main component can be extended into a set.
  bool get canCreate => _plainMains.length == 1 && _allFree(_plainMains);

  /// Several can be combined into one.
  bool get canCombine => _plainMains.length > 1 && _allFree(_plainMains);

  bool get canAdd {
    final set = selectedSet;
    return set != null && set.variants.isNotEmpty && !set.container.blocked;
  }

  void create() {
    if (!canCreate) return;
    final id = _plainMains.single.id;
    late String added;
    _editor.changeDocument(tr('Create variants'), (document, page) {
      final result = createVariants(document, page, id);
      added = result.added;
      return result.document;
    });
    _editor.select([added]);
  }

  void combine() {
    if (!canCombine) return;
    final ids = {for (final shape in _plainMains) shape.id};
    late String set;
    _editor.changeDocument(tr('Combine as variants'), (document, page) {
      final result = combineAsVariants(document, page, ids);
      set = result.setId;
      return result.document;
    });
    _editor.select([set]);
  }

  /// Creates another variant for every selected one, for the whole set one
  /// based on its first.
  void add() {
    final set = selectedSet;
    if (set == null || !canAdd) return;
    final chosen = selectedIn(set);
    final sources = [
      for (final variant in chosen.isEmpty ? [set.variants.first] : chosen)
        variant.main.id,
    ];
    final added = <String>[];
    _editor.changeDocument(tr('Create variant'), (document, page) {
      var next = document;
      for (final id in sources) {
        final result = addVariant(next, next.latest(page), id);
        next = result.document;
        added.add(result.added);
      }
      return next;
    });
    _editor.select(added);
  }

  // --- Properties -----------------------------------------------------------

  void addProperty() => _onSet(
    tr('Add new property'),
    (document, set) => addVariantProperty(document, set, fill: true),
  );

  void renameProperty(int index, String name) => _onSet(
    tr('Rename property'),
    (document, set) => renameVariantProperty(document, set, index, name),
  );

  void removeProperty(int index) => _onSet(
    tr('Remove property'),
    (document, set) => removeVariantProperty(document, set, index),
  );

  void moveProperty(int from, int to) => _onSet(
    tr('Sort properties'),
    (document, set) => moveVariantProperty(document, set, from, to),
  );

  /// Sets the value on all selected variants.
  void setValue(int index, String value) => _onSet(tr('Change value'), (
    document,
    set,
  ) {
    var next = document;
    for (final variant in selectedIn(set)) {
      final now = VariantSet.of(next, next.latest(set.page), set.container.id)!;
      next = setVariantValue(next, now, variant.main.id, index, value);
    }
    return next;
  });

  /// Sets all properties of the variant [main] from a text, see
  /// [setVariantFormula].
  void setFormula(Shape main, String text) =>
      _editor.changeDocument(tr('Change properties'), (document, page) {
        final set = VariantSet.around(document, page, main);
        return set == null || set[main.id] == null
            ? document
            : setVariantFormula(document, set, main.id, text);
      });

  /// Text under which the variant [main] can be renamed.
  String formulaOf(Shape main) {
    if (main.json['variantError'] case final String error) return error;
    final document = _editor.document;
    final page = _editor.page;
    final set = document == null || page == null
        ? null
        : VariantSet.around(document, page, main);
    return variantFormula(set?[main.id]?.properties ?? const []);
  }

  // --- Copies ---------------------------------------------------------------

  /// Set of the main component that [copy] follows.
  VariantSet? setOf(Shape copy) {
    final document = _editor.document;
    if (document == null || !copy.isComponentRoot || copy.isMainComponent) {
      return null;
    }
    final main = findMain(document, '${copy.json['componentId']}');
    return main == null
        ? null
        : VariantSet.around(document, main.page, main.shape);
  }

  /// Selected copies of variants, all from the same set.
  ({VariantSet set, List<Shape> copies})? get selectedCopies {
    final shapes = _editor.selectedShapes;
    if (shapes.isEmpty) return null;
    VariantSet? set;
    for (final shape in shapes) {
      final own = setOf(shape);
      if (own == null ||
          (set != null && set.container.id != own.container.id)) {
        return null;
      }
      set = own;
    }
    return (set: set!, copies: shapes);
  }

  /// Sets the property [index] to [value] on the selected copies. If the
  /// combination does not exist, the most similar variant wins. Returns the
  /// reason if something was not possible.
  String? switchTo(int index, String value) {
    final selected = selectedCopies;
    if (selected == null) return null;
    String? notice;
    _editor.changeDocument(tr('Switch variant'), (document, page) {
      var next = document;
      for (final copy in selected.copies) {
        if (copy.blocked) {
          notice = tr('“{0}” is locked.', [copy.name]);
          continue;
        }
        final target = selected.set.nearest(
          copy.json['componentId'],
          index,
          value,
        );
        if (target == null) continue;
        final now = next.latest(page);
        if (swapLoops(now, copy, selected.set.page, target.main)) {
          notice = tr(
            'This variant already contains “{0}” itself.',
            [copy.name],
          );
          continue;
        }
        final main = findMain(next, '${target.main.json['componentId']}')!;
        next = next.withPage(swapCopy(next, now, copy.id, main));
      }
      return next;
    });
    return notice;
  }

  // --------------------------------------------------------------------------

  void _onSet(
    String label,
    PenpotDocument Function(PenpotDocument document, VariantSet set) edit,
  ) => _editor.changeDocument(label, (document, _) {
    final set = selectedSet;
    return set == null ? document : edit(document, set);
  });
}
