import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter/widgets.dart';

import '../format/json_utils.dart';
import '../model/document.dart';
import '../model/interaction.dart';
import '../model/shape.dart';
import 'hit_test.dart';

/// Open overlay above the board being shown.
class PlayedOverlay {
  PlayedOverlay({
    required this.board,
    required this.at,
    required this.closesOutside,
    required this.dimsBackground,
    required this.animation,
    required this.isFixed,
  });

  final Shape board;

  /// Position relative to the board being shown.
  final Offset at;
  final bool closesOutside;
  final bool dimsBackground;

  /// Movement when opening. After a click beside it, it runs backwards.
  final BoardAnimation? animation;

  /// Attached to something that stays in place when scrolling.
  final bool isFixed;

  /// Movement when closing, as long as it runs.
  BoardAnimation? closing;
}

/// Transition from the board before.
typedef BoardChange = ({Shape from, BoardAnimation animation, int turn});

/// Plays the prototype of a page without caring about drawing. Rules from
/// `viewer/shapes.cljs` and `data/viewer.cljs` of Penpot.
class PrototypePlayer extends ChangeNotifier {
  PrototypePlayer(
    this.page, {
    required String? boardId,
    required this.onUrl,
    this.onScroll,
  }) : boards = boardsOf(page) {
    final start = boards.indexWhere((board) => board.id == boardId);
    // A board that is hidden otherwise can be viewed deliberately too.
    if (start < 0 && page[boardId ?? '']?.type == ShapeType.frame) {
      boards.add(page[boardId!]!);
      _index = boards.length - 1;
    } else {
      _index = start < 0 ? 0 : start;
    }
    if (boards.isNotEmpty) _schedule(board);
  }

  final PenpotPage page;

  /// Boards in the order of paging.
  final List<Shape> boards;
  final ValueChanged<String> onUrl;

  /// After a change: whether the scroll position stays.
  void Function({required bool keep})? onScroll;

  int _index = 0;
  int get index => _index;
  Shape get board => boards[_index];

  final List<int> _history = [];
  final List<PlayedOverlay> _overlays = [];
  List<PlayedOverlay> get overlays => _overlays;

  /// Runs until the view reports [changed].
  BoardChange? change;
  int _turn = 0;

  /// Waiting triggers “After delay”, per board.
  final Map<String, List<Timer>> _timers = {};

  /// Shapes under the pointer, per board.
  final Map<String, Set<String>> _under = {};

  /// Pressed shapes with the trigger “While pressing”.
  final List<(Shape, Offset)> _pressed = [];

  // --- Switching ------------------------------------------------------------

  void goTo(String id, {BoardAnimation? animation, bool keepScroll = false}) {
    final next = boards.indexWhere((board) => board.id == id);
    if (next < 0) return;
    if (next != _index) _history.add(_index);
    _show(next, animation: animation, keepScroll: keepScroll);
  }

  void step(int by) {
    final next = _index + by;
    if (next >= 0 && next < boards.length) goTo(boards[next].id);
  }

  void restart() {
    _history.clear();
    if (boards.isNotEmpty) _show(0);
  }

  void back() {
    if (_history.isNotEmpty) _show(_history.removeLast());
  }

  void _show(int next, {BoardAnimation? animation, bool keepScroll = false}) {
    final from = board;
    _cancelTimers();
    _overlays.clear();
    _under.clear();
    _pressed.clear();
    _index = next;
    change = animation == null || identical(from, board)
        ? null
        : (from: from, animation: animation, turn: ++_turn);
    onScroll?.call(keep: keepScroll);
    _schedule(board);
    notifyListeners();
  }

  /// When paused, the view only shows boards, and nothing triggers anything.
  /// This is how it is while commenting.
  bool get isPaused => _isPaused;
  bool _isPaused = false;
  set isPaused(bool value) {
    if (value == _isPaused) return;
    _isPaused = value;
    if (boards.isNotEmpty) _show(_index, keepScroll: true);
  }

  /// The transition is over.
  void changed() {
    if (change == null) return;
    change = null;
    notifyListeners();
  }

  // --- Overlays -------------------------------------------------------------

  void _open(Interaction link, Shape shape, Offset offset) {
    final id = link.destination;
    final overlay = page[id ?? ''];
    if (overlay == null ||
        overlay.type != ShapeType.frame ||
        _overlays.any((open) => open.board.id == id)) {
      return;
    }
    _overlays.add(
      PlayedOverlay(
        board: overlay,
        at: overlayPlace(
          page,
          link,
          shape,
          base: board,
          offset: offset,
          open: {for (final open in _overlays) open.board.id},
        ),
        closesOutside: link.closesOutside,
        dimsBackground: link.dimsBackground,
        animation: link.animation,
        isFixed: isFixed(
          page,
          link.isManual ? shape.id : link.relativeTo ?? board.id,
        ),
      ),
    );
    _schedule(overlay);
    notifyListeners();
  }

  void close(String id, {BoardAnimation? animation}) {
    final open = _overlays.where((o) => o.board.id == id).firstOrNull;
    if (open == null || open.closing != null) return;
    if (animation == null) {
      closed(open);
    } else {
      open.closing = animation;
      notifyListeners();
    }
  }

  /// The overlay is gone, after the movement or at once.
  void closed(PlayedOverlay overlay) {
    if (!_overlays.remove(overlay)) return;
    _timers.remove(overlay.board.id)?.forEach((timer) => timer.cancel());
    _under.remove(overlay.board.id);
    notifyListeners();
  }

  void clickOutside(PlayedOverlay overlay) {
    if (overlay.closesOutside) {
      close(overlay.board.id, animation: overlay.animation?.reversed);
    }
  }

  // --- Triggers -------------------------------------------------------------

  void _run(Interaction link, Shape shape, Offset offset) {
    switch (link.action) {
      case 'navigate':
        if (link.destination case final id?) {
          goTo(id, animation: link.animation, keepScroll: link.preserveScroll);
        }
      case 'open-overlay':
        _open(link, shape, offset);
      case 'toggle-overlay':
        final id = link.destination;
        _overlays.any((open) => open.board.id == id)
            ? close(id!, animation: link.animation)
            : _open(link, shape, offset);
      case 'close-overlay':
        final isOpen =
            shape.type == ShapeType.frame &&
            _overlays.any((open) => open.board.id == shape.id);
        final id =
            link.destination ?? (isOpen ? shape.id : _overlayAround(shape)?.id);
        if (id != null) close(id, animation: link.animation);
      case 'prev-screen':
        back();
      case 'open-url':
        if (Interaction.normalizeUrl(link.url) case final url?) onUrl(url);
    }
  }

  /// Overlay that contains [shape].
  Shape? _overlayAround(Shape shape) => page
      .ancestorsOf(shape.id)
      .where((above) => _overlays.any((open) => open.board.id == above.id))
      .firstOrNull;

  /// Undoes what happened while hovering or pressing.
  void _undo(Interaction link, Shape shape, Offset offset) {
    switch (link.action) {
      case 'open-overlay':
        if (link.destination case final id?) close(id);
      case 'toggle-overlay':
        _run(link, shape, offset);
      case 'close-overlay':
        _open(link, shape, offset);
    }
  }

  void _fire(Shape shape, Offset offset, Set<String> events) {
    for (final link in Interaction.of(shape)) {
      if (events.contains(link.event)) _run(link, shape, offset);
    }
  }

  static bool _listens(Shape shape, Set<String> events) =>
      Interaction.of(shape).any((link) => events.contains(link.event));

  /// Starts the delays in [root] and everything inside it.
  void _schedule(Shape root) {
    if (_isPaused) return;
    final offset = _offsetOf(root);
    final timers = <Timer>[];
    void visit(Shape shape) {
      if (shape.hidden) return;
      for (final link in Interaction.of(shape)) {
        if (!link.hasDelay || shape.type != ShapeType.frame) continue;
        timers.add(
          Timer(
            Duration(milliseconds: link.delay),
            () => _run(link, shape, offset),
          ),
        );
      }
      for (final id in shape.children) {
        if (page[id] case final child?) visit(child);
      }
    }

    visit(root);
    _timers[root.id] = timers;
  }

  void _cancelTimers() {
    for (final timers in _timers.values) {
      for (final timer in timers) {
        timer.cancel();
      }
    }
    _timers.clear();
  }

  Offset _offsetOf(Shape root) =>
      _overlays.where((o) => o.board.id == root.id).firstOrNull?.at ??
      Offset.zero;

  // --- Pointer --------------------------------------------------------------

  List<Shape> _chainAt(Shape root, Offset point) => PageHitTester(
    page,
    tolerance: 0,
    ignoresLocks: true,
  ).chainIn(root, point);

  static const Set<String> _press = {'click', 'mouse-press'};
  static const Set<String> _enter = {'mouse-enter', 'mouse-over'};

  /// Whether a click at this position of [root] does something.
  bool isActionable(Shape root, Offset point) =>
      _chainAt(root, point).any((shape) => _listens(shape, _press));

  /// Presses at [point] in page coordinates. Reports whether something listens
  /// to it. The innermost shape wins.
  bool press(Shape root, Offset point) {
    final offset = _offsetOf(root);
    for (final shape in _chainAt(root, point).reversed) {
      if (!_listens(shape, _press)) continue;
      if (_listens(shape, const {'mouse-press'})) _pressed.add((shape, offset));
      _fire(shape, offset, _press);
      return true;
    }
    return false;
  }

  void release() {
    final pressed = [..._pressed];
    _pressed.clear();
    for (final (shape, offset) in pressed) {
      for (final link in Interaction.of(shape)) {
        if (link.event == 'mouse-press') _undo(link, shape, offset);
      }
    }
  }

  /// The pointer is above [root] at [point], without it the pointer has left.
  void hover(Shape root, Offset? point) {
    final before = _under[root.id] ?? const <String>{};
    final chain = point == null ? const <Shape>[] : _chainAt(root, point);
    final now = {for (final shape in chain) shape.id};
    if (setEquals(before, now)) return;
    _under[root.id] = now;
    final offset = _offsetOf(root);
    for (final id in before.difference(now)) {
      final shape = page[id];
      if (shape == null) continue;
      _fire(shape, offset, const {'mouse-leave'});
      for (final link in Interaction.of(shape)) {
        if (link.event == 'mouse-over') _undo(link, shape, offset);
      }
    }
    for (final id in now.difference(before)) {
      if (page[id] case final shape?) _fire(shape, offset, _enter);
    }
  }

  /// Areas of [root] that listen to something, as a rectangle with its
  /// rotation.
  List<Shape> hotspotsOf(Shape root) {
    final result = <Shape>[];
    void visit(Shape shape) {
      if (shape.hidden) return;
      if (Interaction.of(shape).any((link) => !link.hasDelay)) {
        result.add(shape);
      }
      for (final id in shape.children) {
        if (page[id] case final child?) visit(child);
      }
    }

    visit(root);
    return result;
  }

  @override
  void dispose() {
    _cancelTimers();
    super.dispose();
  }
}

/// Whether [id] stays in place when scrolling: itself, through its content or
/// through something above it.
bool isFixed(PenpotPage page, String id) {
  final shape = page[id];
  if (shape == null) return false;
  bool inside(Shape s) =>
      s.json['fixedScroll'] == true ||
      s.children.any((id) => page[id] != null && inside(page[id]!));
  return inside(shape) ||
      page
          .ancestorsOf(id)
          .takeWhile((above) => above.parentId != kRootId)
          .any((above) => above.json['fixedScroll'] == true);
}

/// Page in two layers: what scrolls with [board] and what stays in place.
/// Without anything fixed, the second one is `null`.
({PenpotPage scrolling, PenpotPage? fixed}) scrollLayers(
  PenpotPage page,
  Shape board,
) {
  final fixed = <String>{};
  final around = <String>{};
  final all = <String>[];
  bool visit(Shape shape, {required bool inFixed}) {
    all.add(shape.id);
    final isFixed = inFixed || shape.json['fixedScroll'] == true;
    if (isFixed) fixed.add(shape.id);
    var holds = false;
    for (final id in shape.children) {
      final child = page[id];
      if (child != null && visit(child, inFixed: isFixed)) holds = true;
    }
    if (holds && !isFixed) around.add(shape.id);
    return isFixed || holds;
  }

  for (final id in board.children) {
    if (page[id] case final child?) visit(child, inFixed: false);
  }
  if (fixed.isEmpty) return (scrolling: page, fixed: null);
  Shape hidden(String id) => page[id]!.patched(const {'hidden': true});
  // What lies around something fixed shows nothing of its own in that layer.
  Shape bare(Shape shape) => shape.patched(const {
    'fills': <Object>[],
    'strokes': <Object>[],
    'shadow': <Object>[],
  });
  return (
    scrolling: page.withShapes({
      for (final id in all)
        if (fixed.contains(id) && page[id]!.json['fixedScroll'] == true)
          id: hidden(id),
    }),
    fixed: page.withShapes({
      board.id: bare(board),
      for (final id in all)
        if (around.contains(id))
          id: bare(page[id]!)
        else if (!fixed.contains(id))
          id: hidden(id),
    }),
  );
}
