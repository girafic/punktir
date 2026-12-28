import 'dart:ui';

import '../model/document.dart';
import '../render/camera.dart';
import 'editor_controller.dart';

/// Focus mode: canvas and layer list only show what was selected when turning
/// it on, with its content. Changes still go to the whole page.
///
/// After `toggle-focus-mode` in Penpot's `selection.cljs`: new things belong to
/// it right away, and if nothing is left, the mode ends by itself.
class FocusMode {
  FocusMode(this._editor);

  final EditorController _editor;

  /// Topmost elements in focus. None lies within another.
  Set<String> get ids => _ids;
  Set<String> _ids = const {};

  /// State of the page that [_ids] belongs to.
  PenpotPage? _seen;
  PenpotPage? _page;

  /// View and selection before, they return when leaving.
  ({Camera camera, Set<String> selection})? _before;

  bool get isActive => _ids.isNotEmpty;

  /// The page without everything that does not belong to it.
  PenpotPage get page => _page ??= _seen!.only(_ids);

  bool contains(String id) => !isActive || page.objects.containsKey(id);

  /// Whether [id] itself was selected for it and does not merely lie in
  /// something else. In Penpot, guides and grids of boards depend on this.
  bool isPicked(String id) => !isActive || _ids.contains(id);

  /// Toggles. [zoom] shows the selection large and clears it afterwards.
  void toggle({VoidCallback? zoom}) {
    if (isActive) return _leave();
    final page = _editor.page;
    if (page == null || _editor.selection.isEmpty) return;
    _editor.cancelInteraction();
    _before = (camera: _editor.camera.value, selection: {..._editor.selection});
    zoom?.call();
    _adopt(page, _editor.selection);
    _editor
      ..select(const [])
      ..refresh();
  }

  /// Compares the focus with the open page. Runs before every notification of
  /// the editor.
  void sync() {
    final page = _editor.page;
    final seen = _seen;
    if (!isActive || seen == null || identical(page, seen)) return;
    if (page == null || page.id != seen.id) return reset();
    final next = {
      for (final id in page.objects.keys)
        if (_ids.contains(id) || !seen.objects.containsKey(id)) id,
    };
    next.isEmpty ? _leave() : _adopt(page, next);
  }

  void _adopt(PenpotPage page, Set<String> ids) {
    _ids = {
      for (final id in ids)
        if (!page.ancestorsOf(id).any((above) => ids.contains(above.id))) id,
    };
    _seen = page;
    _page = null;
  }

  /// Forgets the focus, for example on another page.
  void reset() {
    _ids = const {};
    _seen = null;
    _page = null;
    _before = null;
  }

  void _leave() {
    final before = _before;
    reset();
    if (before != null) {
      _editor.camera.value = before.camera;
      _editor.select([
        for (final id in before.selection)
          if (_editor.page?[id] != null) id,
      ]);
    }
    _editor.refresh();
  }
}
