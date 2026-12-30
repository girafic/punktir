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
        onlyMoved(before, page)) {
      return value;
    }
    _selection = controller.selection;
    return _value = work();
  }

  /// The last answers. Several sections ask the same, and with thousands of
  /// shapes it takes a while.
  static final List<
    ({
      WeakReference<PenpotPage> before,
      WeakReference<PenpotPage> after,
      bool answer,
    })
  >
  _answers = [];

  /// Whether nothing but the place of shapes is different.
  static bool onlyMoved(PenpotPage before, PenpotPage after) {
    if (after.id != before.id) return false;
    if (after.glideSince(before) != null) return true;
    for (final known in _answers) {
      if (identical(known.before.target, before) &&
          identical(known.after.target, after)) {
        return known.answer;
      }
    }
    final answer =
        after.goneSince(before).isEmpty &&
        after.changedSince(before).every((shape) {
          final old = before[shape.id];
          return old != null && shape.movedSince(old) != null;
        });
    if (_answers.length > 3) _answers.removeAt(0);
    _answers.add((
      before: WeakReference(before),
      after: WeakReference(after),
      answer: answer,
    ));
    return answer;
  }
}
