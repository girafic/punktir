import '../l10n/l10n.dart';
import '../model/shape.dart';
import 'components.dart';
import 'editor_controller.dart';

/// Annotations on components. They are stored in the library entry, so every
/// copy shows them. They can only be changed on the main component.
class AnnotationEditor {
  AnnotationEditor(this._editor);

  /// Penpot's text field takes this many characters too.
  static const int maxLength = 300;

  final EditorController _editor;

  /// Whether the text is visible or only the heading. Applies to all.
  bool get isOpen => _open;
  bool _open = false;
  set isOpen(bool value) {
    if (value == _open) return;
    _open = value;
    _editor.refresh();
  }

  /// Main component that is just getting its first annotation.
  String? _creating;

  bool isCreating(Shape shape) => shape.id == _creating;

  /// Component or copy this is about. With several there is none.
  Shape? get target {
    final shape = _editor.selectedShapes.singleOrNull;
    return shape != null && shape.isComponentRoot ? shape : null;
  }

  String? of(Shape shape) {
    final document = _editor.document;
    if (document == null || !shape.isComponentRoot) return null;
    final text = libraryComponent(
      document,
      '${shape.json['componentFile']}',
      '${shape.json['componentId']}',
    )?['annotation'];
    return text is String && text.trim().isNotEmpty ? text : null;
  }

  bool get canCreate => switch (target) {
    final shape? => shape.isMainComponent && of(shape) == null,
    null => false,
  };

  /// Starts with an empty annotation. [write] puts it into the file.
  void create() {
    if (!canCreate) return;
    _creating = target!.id;
    _open = true;
    _editor.refresh();
  }

  void cancel() {
    if (_creating == null) return;
    _creating = null;
    _editor.refresh();
  }

  /// Like [cancel], if a rebuild is under way anyway.
  void forget(Shape shape) {
    if (isCreating(shape)) _creating = null;
  }

  /// Sets the text on the main component [main], `null` removes it.
  void write(Shape main, String? text) {
    _creating = null;
    final next = text == null || text.trim().isEmpty ? null : text;
    if (!main.isMainComponent || next == of(main)) return _editor.refresh();
    final file = '${main.json['componentFile']}';
    final id = '${main.json['componentId']}';
    _editor.replaceDocument(
      next == null ? tr('Delete annotation') : tr('Edit annotation'),
      (document) {
        final entry = libraryComponent(document, file, id);
        if (entry == null) return document;
        // `modifiedAt` stays, the appearance does not change after all.
        final changed = {...entry, 'annotation': ?next};
        if (next == null) changed.remove('annotation');
        return document.copyWith(
          entries: {
            ...document.entries,
            componentPath(file, id): encodeComponent(changed),
          },
        );
      },
    );
  }
}
