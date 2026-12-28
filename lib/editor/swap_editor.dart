import '../l10n/l10n.dart';
import '../model/document.dart';
import '../model/library.dart';
import '../model/shape.dart';
import 'editor_controller.dart';
import 'swap.dart';

/// Swaps selected copies for copies of other components, even if they are
/// inside a component themselves.
class SwapEditor {
  SwapEditor(this._editor);

  final EditorController _editor;

  /// Copies in the selection.
  List<Shape> get copies => [
    for (final shape in _editor.selectedShapes)
      if (shape.isComponentRoot && !shape.isMainComponent) shape,
  ];

  bool get canSwap => copies.isNotEmpty;

  /// Files the new component can come from. The open one comes first.
  List<({String id, String name})> get libraries {
    final document = _editor.document;
    final open = _editor.page?.fileId;
    if (document == null || open == null) return const [];
    return [
      for (final id in {open, for (final page in document.pages) page.fileId})
        if (id == open || _editor.libraryOf(id).components.isNotEmpty)
          (
            id: id,
            name: '${document.jsonOf('files/$id.json')?['name'] ?? tr('File')}',
          ),
    ];
  }

  /// Library entry that [copy] follows. `null` if it does not exist.
  LibraryItem? componentOf(Shape copy) => _editor
      .libraryOf('${copy.json['componentFile']}')
      .components
      .where((item) => item.id == copy.json['componentId'])
      .firstOrNull;

  /// Whether one of the selected components would contain itself afterwards.
  bool loops(LibraryItem item) {
    final page = _editor.page;
    final main = _editor.mainOf(item);
    return page != null &&
        main != null &&
        copies.any((copy) => swapLoops(page, copy, main.page, main.shape));
  }

  /// Puts copies of [item] in the place of the selected copies. Returns the
  /// reason if something was not possible.
  String? swapTo(LibraryItem item) {
    final ids = [for (final copy in copies) copy.id];
    String? notice;
    _editor.changeDocument(tr('Swap component'), (document, open) {
      var next = document;
      for (final id in ids) {
        final page = next.latest(open);
        final copy = page[id];
        // If it was inside another one, it is gone now.
        if (copy == null) continue;
        if (copy.blocked) {
          notice = tr('“{0}” is locked.', [copy.name]);
          continue;
        }
        final main = _mainIn(next, item);
        if (main == null) {
          notice =
              tr(
                'The main component of “{0}” is missing in this file.',
                [item.name],
              );
          break;
        }
        if (swapLoops(page, copy, main.page, main.shape)) {
          notice =
              tr("Components can't be nested inside themselves.");
          continue;
        }
        next = next.withPage(
          swapCopy(next, page, id, main, keepsChanges: false),
        );
      }
      return next;
    });
    return notice;
  }

  ({PenpotPage page, Shape shape})? _mainIn(
    PenpotDocument document,
    LibraryItem item,
  ) {
    final main = _editor.mainOf(item);
    if (main == null) return null;
    final page = document.latest(main.page);
    final shape = page[main.shape.id];
    return shape == null ? null : (page: page, shape: shape);
  }
}
