import 'dart:ui';

import 'package:flutter/foundation.dart';

import '../format/json_utils.dart';
import '../l10n/l10n.dart';
import '../model/document.dart';
import '../model/guide.dart';
import '../model/shape.dart';
import 'editor_controller.dart';
import 'shape_factory.dart';

/// Guides from the rulers: create, move, color, delete.
class GuideEditor {
  GuideEditor(this._editor);

  final EditorController _editor;

  /// The guide at the pointer. Until it is let go, it only exists here.
  Guide? get draft => _draft;
  Guide? _draft;

  /// Whether [draft] is a new one from the ruler.
  bool _isNew = false;

  /// Distance between the guide and the pointer that grabbed it.
  double _grip = 0;

  /// Guide under the pointer. Separate from the rest so that a mouse movement
  /// does not rebuild any panels.
  final ValueNotifier<String?> hovered = ValueNotifier(null);

  /// Guide whose position is being entered as a number.
  String? get editing => _editing;
  String? _editing;
  set editing(String? value) {
    if (value == _editing) return;
    _editing = value;
    _editor.refresh();
  }

  bool get areShown =>
      _editor.shows(ViewFlag.rulers) && _editor.shows(ViewFlag.guides);

  /// Guides that are currently visible.
  List<Guide> get visible {
    final page = _editor.page;
    if (page == null || !areShown) return const [];
    return [
      for (final guide in guidesOf(page))
        if (guide.id != _draft?.id &&
            guide.isVisible &&
            (guide.board == null || _editor.focus.isPicked(guide.board!.id)))
          guide,
      ?_draft,
    ];
  }

  /// Whether guides can be grabbed and created.
  bool get canEdit =>
      areShown &&
      !_editor.isReadOnly &&
      !_editor.shows(ViewFlag.lockedGuides);

  /// Drags a new guide out of the ruler at position [at].
  void create(Offset at, {required bool vertical}) {
    _isNew = true;
    _grip = 0;
    _draft = Guide(id: newId(), isVertical: vertical, position: 0);
    dragTo(at);
  }

  void grab(Guide guide, Offset at) {
    _isNew = false;
    _grip = guide.position - guide.along(at);
    _show(guide);
  }

  /// The guide follows the pointer and belongs to the board under it.
  void dragTo(Offset at) {
    final draft = _draft;
    if (draft == null) return;
    final position = draft.along(at) + _grip;
    _show(
      draft.movedTo(
        _editor.snapping.onPixels ? position.roundToDouble() : position,
        board: _boardAt(at),
      ),
    );
  }

  Shape? _boardAt(Offset at) {
    final page = _editor.page!;
    for (final id in page.root.children.reversed) {
      final board = page[id];
      if (board != null &&
          board.type == ShapeType.frame &&
          !board.hidden &&
          board.rotation % 360 == 0 &&
          board.selrect.contains(at)) {
        return board;
      }
    }
    return null;
  }

  /// Lets the guide go. Without [keep] it is dropped, this is how you throw it
  /// back onto the ruler.
  void drop({required bool keep}) {
    final draft = _draft;
    if (draft == null) return;
    _draft = null;
    if (keep) {
      _isNew ? _put(tr('Create guide'), draft) : move(draft);
    } else if (!_isNew) {
      remove(draft.id);
    }
    _editor.refresh();
  }

  void cancel() {
    if (_draft != null) _show(null);
  }

  void _show(Guide? guide) {
    _draft = guide;
    _editor.refresh();
  }

  void move(Guide guide) => _put(tr('Move guide'), guide);

  void recolor(String id, String hex) => _edit(
    tr('Guide color'),
    (guides) => {
      ...guides,
      id: {...?asJson(guides[id]), 'color': hex},
    },
  );

  void remove(String id) =>
      _edit(tr('Remove guide'), (guides) => {...guides}..remove(id));

  /// Whether guides belong to the selected boards.
  bool get selectionHasGuides {
    final page = _editor.page;
    return page != null &&
        guidesOf(page).any((g) => _editor.selection.contains(g.board?.id));
  }

  void removeFromSelection() {
    final boards = _editor.selection;
    _edit(
      tr('Remove guides'),
      (guides) => {
        for (final MapEntry(:key, :value) in guides.entries)
          if (!boards.contains(asJson(value)?['frameId'])) key: value,
      },
    );
  }

  /// New guides of this kind on boards of the page will look like this from now
  /// on.
  void setDefault(BoardGrid grid) => _editor.replacePage(
    tr('Default for guides'),
    (page) => page.withChanges(
      meta: {
        ...page.meta,
        'defaultGrids': {
          ...?asJson(page.meta['defaultGrids']),
          grid.type.name: grid.params,
        },
      },
    ),
  );

  void _put(String label, Guide guide) => _edit(label, (guides) {
    final before = asJson(guides[guide.id]);
    if (before != null &&
        before['position'] == guide.position &&
        before['frameId'] == guide.board?.id) {
      return guides;
    }
    return {
      ...guides,
      guide.id: {
        ...{...?before}..remove('frameId'),
        'id': guide.id,
        'axis': guide.isVertical ? 'x' : 'y',
        'position': guide.position,
        'frameId': ?guide.board?.id,
      },
    };
  });

  void _edit(String label, Json Function(Json guides) edit) =>
      _editor.replacePage(label, (page) {
        final guides = asJson(page.meta['guides']) ?? const {};
        final next = edit(guides);
        return identical(next, guides) || next.isEmpty && guides.isEmpty
            ? page
            : page.withChanges(meta: {...page.meta, 'guides': next});
      });

  /// Guides on boards that have moved between [before] and [after] move along.
  static PenpotPage follow(PenpotPage before, PenpotPage after) {
    final guides = asJson(after.meta['guides']);
    if (guides == null || guides.isEmpty) return after;
    final known = asJson(before.meta['guides']) ?? const {};
    Json? next;
    for (final MapEntry(key: id, :value) in guides.entries) {
      // Whoever changed the guide itself means the new position.
      if (!identical(known[id], value)) continue;
      final guide = asJson(value);
      final from = before['${guide?['frameId']}'];
      final to = after['${guide?['frameId']}'];
      if (guide == null || from == null || to == null) continue;
      final moved = to.selrect.topLeft - from.selrect.topLeft;
      final shift = guide['axis'] == 'x' ? moved.dx : moved.dy;
      if (shift.abs() < 1e-6) continue;
      next = {
        ...(next ?? guides),
        id: {...guide, 'position': doubleOr(guide['position'], 0) + shift},
      };
    }
    return next == null
        ? after
        : after.withChanges(meta: {...after.meta, 'guides': next});
  }
}
