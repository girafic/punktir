import '../editor/editor_controller.dart';
import '../model/document.dart';

/// Keeps what was calculated from the whole selection for as long as the
/// selected things only move. A large group has thousands of them, and dragging
/// it builds the sidebar with every frame.
class SelectionMemo<T extends Object> {
  Set<String>? _selection;
  PenpotPage? _page;
  T? _value;

  /// With [rests], changes do not count until dragging on the canvas ends.
  T of(EditorController controller, T Function() work, {bool rests = false}) {
    final value = _value;
    final (page, before) = (controller.page, _page);
    if (value != null &&
        identical(_selection, controller.selection) &&
        (identical(page, before) || rests && controller.isInteracting)) {
      return value;
    }
    _page = page;
    if (value != null &&
        identical(_selection, controller.selection) &&
        page != null &&
        before != null &&
        _onlyMoved(before, page)) {
      return value;
    }
    _selection = controller.selection;
    return _value = work();
  }

  static bool _onlyMoved(PenpotPage before, PenpotPage after) =>
      after.id == before.id &&
      (after.glideSince(before) != null ||
          after.goneSince(before).isEmpty &&
              after.changedSince(before).every((shape) {
                final old = before[shape.id];
                return old != null && shape.movedSince(old) != null;
              }));
}
