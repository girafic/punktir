import 'dart:ui';

import '../editor/node_path.dart';
import '../editor/path_editor.dart';
import '../l10n/l10n.dart';

/// What grabbing the points, lines and handles of a path does: tapping or
/// dragging, plus Shift, Alt and Cmd or Ctrl. After `start-move-path-*` in
/// Penpot's `path/edition.cljs` and `on-draw-*` in `path/drawing.cljs`.
class PathGesture {
  PathGesture(
    this._paths,
    this.hit,
    this._down, {
    required this.zoom,
    this.adds = false,
    this.alt = false,
    this.mod = false,
    this.draws = false,
  });

  /// Whether the pen leaves the hit to the gestures instead of drawing there.
  static bool interruptsPen(PathHit? hit, {required bool modified}) =>
      hit is HandleHit || hit != null && modified;

  final PathEditor _paths;
  final PathHit hit;
  final Offset _down;
  final double zoom;
  final bool adds;
  final bool alt;
  final bool mod;

  /// The pen is active, Alt deletes then instead of duplicating.
  final bool draws;

  /// Radius for snapping.
  double get _reach => 10 / zoom;

  bool _duplicates = false;
  bool _moves = false;

  /// Together with the duplicating before it, the dragging is one step.
  String? get mergeKey =>
      _duplicates ? 'duplicate/${identityHashCode(this)}' : null;

  String get label => switch (hit) {
    HandleHit() => tr('Drag handle'),
    SegmentHit() when mod => tr('Bend line'),
    NodeHit() when mod => tr('Drag handles'),
    _ => tr('Move nodes'),
  };

  /// The dragging begins.
  void start() {
    if (hit is HandleHit) {
      if (!alt && !mod && !_paths.isPicked(hit)) _paths.pick(hit, adds: adds);
      return;
    }
    if (mod || (alt && draws)) return;
    if (!_paths.isPicked(hit)) _paths.pick(hit, adds: adds && !alt);
    _moves = true;
    _duplicates = alt;
    if (alt) _paths.duplicate(Offset.zero, mergeKey: mergeKey);
  }

  void drag(
    Offset to, {
    required bool alt,
    required bool mod,
    bool fixed = false,
  }) {
    if (hit case HandleHit(:final ref)) {
      // What is currently held counts here.
      final type = switch ((mod, alt)) {
        (true, true) => HandleType.aligned,
        (true, false) => HandleType.mirror,
        (false, true) => HandleType.independent,
        _ => null,
      };
      _paths.dragHandle(ref, to, type: type, fixedAngle: fixed, reach: _reach);
    } else if (_moves) {
      _paths.dragNodes(to - _down, reach: _reach, fixedAngle: fixed);
    } else if (this.mod && !this.alt) {
      switch (hit) {
        case SegmentHit(:final ref):
          _paths.bend(ref, to);
        case NodeHit(:final ref):
          _paths.pullHandles(ref, to, fixedAngle: fixed);
        case HandleHit():
      }
    }
  }

  void drop() {
    if (_moves) _paths.dropNodes(_reach);
  }

  /// Released without dragging. Returns a message if something was not
  /// possible.
  String? tap() {
    switch (hit) {
      case HandleHit(:final ref):
        if (mod && alt) return null;
        if (!mod && !alt) return _pick();
        _paths.removeHandle(ref);
      case NodeHit(:final ref):
        if (alt) return _paths.removeNode(ref, tears: mod);
        if (!mod) return _pick();
        _paths.toggleCurve(ref);
      case SegmentHit(:final ref):
        if (alt && (mod || draws)) return _paths.removeSegment(ref.from);
        if (mod) {
          _paths.toggleSegment(ref.from);
          return null;
        }
        final at = alt ? ref : insertion(_paths, ref.from, _down, zoom);
        if (at == null || adds) return _pick();
        _paths.insertAt(at);
    }
    return null;
  }

  String? _pick() {
    _paths.pick(hit, adds: adds);
    return null;
  }

  /// Where a click at [at] puts a point into the line [from]: only close to its
  /// middle, otherwise it selects it.
  static SegmentRef? insertion(
    PathEditor paths,
    NodeRef from,
    Offset at,
    double zoom,
  ) => paths.middleAt(from, at, PathEditor.middleReach / zoom);
}
