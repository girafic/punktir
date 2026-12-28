import 'dart:math' as math;
import 'dart:ui';

import 'package:flutter/foundation.dart';

import '../geometry/edge.dart';
import '../geometry/fit.dart';
import '../format/penpot_clipboard_writer.dart';
import '../l10n/l10n.dart';
import '../model/document.dart';
import '../model/path_data.dart';
import '../model/shape.dart';
import 'arrange.dart';
import 'editor_controller.dart';
import 'node_path.dart';
import 'node_tools.dart';
import 'shape_factory.dart';
import 'snapping.dart';
import 'structure.dart';

/// What lies under the pointer when editing a path.
sealed class PathHit {
  const PathHit();
}

class NodeHit extends PathHit {
  const NodeHit(this.ref);

  final NodeRef ref;
}

class HandleHit extends PathHit {
  const HandleHit(this.ref);

  final HandleRef ref;
}

class SegmentHit extends PathHit {
  const SegmentHit(this.ref);

  final SegmentRef ref;
}

/// Selected parts of a path. Lines are named after their first point.
typedef PathSelection = ({
  Set<NodeRef> nodes,
  Set<NodeRef> segments,
  Set<HandleRef> handles,
});

/// Draws paths and edits their points.
///
/// Two states: with the tool [EditorTool.path], the pen puts points at the open
/// end [tip]. Otherwise points, handles and lines of the path [shapeId] can be
/// moved. Every change is a step in the history of the [EditorController].
class PathEditor {
  PathEditor(this._controller);

  final EditorController _controller;

  String? _shapeId;
  PathSelection _selection = _none;
  NodeRef? _tip;
  Offset? _tipHandle;
  PathNode? _first;
  Offset? _hover;

  static const PathSelection _none = (nodes: {}, segments: {}, handles: {});

  /// Behavior of the handles that is fixed for a point. It applies as long as
  /// the path is being edited and, as in Penpot, is not in the document.
  Map<NodeRef, HandleType> _types = {};

  /// Handle dragged last. It stays in place when the behavior changes.
  HandleRef? _edited;

  /// Handle that is being dragged.
  HandleRef? get movingHandle => _controller.isInteracting ? _moving : null;
  HandleRef? _moving;

  /// Whether points and handles snap to the other points.
  bool get snaps => _snaps;
  bool _snaps = true;

  void toggleSnapping() {
    _snaps = !_snaps;
    _controller.refresh();
  }

  /// Path that is being edited.
  String? get shapeId => _shapeId;

  bool get isActive => _shapeId != null || _first != null;

  PathSelection get selection => _selection;

  /// Selected points.
  Set<NodeRef> get nodes => _selection.nodes;

  /// Points this is about: selected ones and the ends of selected lines.
  Set<NodeRef> get _targets => {
    ..._selection.nodes,
    ...path.endsOf(_selection.segments),
  };

  /// Open end where the next point continues.
  NodeRef? get tip => _tip;

  /// Handle at the open end in the direction of drawing. It is only in the
  /// document once a line continues there.
  Offset? get tipHandle => _tipHandle;

  /// First point of a new contour. It is not in the document yet, because a
  /// path needs at least two.
  PathNode? get first => _first;

  Shape? get shape => _shapeId == null ? null : _controller.page?[_shapeId!];

  Shape? _parsedFrom;
  NodePath _parsed = const NodePath([]);

  /// The path in its current state.
  NodePath get path {
    final current = shape;
    if (current == null) return const NodePath([]);
    if (!identical(current, _parsedFrom)) {
      final before = _parsed;
      final same = _parsedFrom?.id == current.id;
      _parsedFrom = current;
      _parsed = NodePath.of(current.pathData ?? PathData(const []));
      if (same) _keepTypes(before);
    }
    return _parsed;
  }

  /// If points are added or removed, the others keep their behavior.
  void _keepTypes(NodePath before) {
    if (_types.isEmpty ||
        listEquals(
          [for (final part in before.parts) part.nodes.length],
          [for (final part in _parsed.parts) part.nodes.length],
        )) {
      return;
    }
    _types = {
      for (final ref in _parsed.refs)
        for (final MapEntry(key: old, value: type) in _types.entries)
          if (before.contains(old) &&
              (before[old].at - _parsed[ref].at).distance < 0.01)
            ref: type,
    };
  }

  /// Line from the open end to the pointer, as long as the pen is waiting for
  /// it.
  Edge? get preview {
    final to = _hover;
    final from = _tip == null ? _first : path[_tip!];
    if (to == null || from == null || _drag != null) return null;
    final handle = _tip == null ? from.after : _tipHandle;
    return handle == null
        ? Edge.line(from.at, to)
        : Edge.curve(from.at, handle, to, to);
  }

  // --- Start and end ------------------------------------------------------

  /// Why [shape] cannot be edited, otherwise `null`.
  static String? blocker(Shape shape) {
    if (shape.type != ShapeType.path) return tr('Only paths have nodes.');
    return shape.blocked ? tr('Locked') : null;
  }

  void start(String id) {
    final target = _controller.page?[id];
    if (target == null || blocker(target) != null) return;
    _controller.select([id]);
    _shapeId = id;
    _clear();
    _controller.refresh();
  }

  /// Ends editing.
  void stop() {
    if (!isActive) return;
    _release();
    _shapeId = null;
    _clear();
    _controller.refresh();
  }

  void _clear() {
    _selection = _none;
    _types = {};
    _edited = null;
    _tip = null;
    _tipHandle = null;
    _first = null;
    _hover = null;
  }

  /// New document, forget everything.
  void reset() {
    _shapeId = null;
    _clear();
    _drag = null;
    _sketch = null;
    _placedFreely = null;
  }

  /// Escape and Enter: first let go of the line at the pointer, then stop.
  /// `false` if there was nothing to end.
  bool leave() {
    if (_tip != null || _first != null) {
      finishLine();
      return true;
    }
    if (!isActive) return false;
    stop();
    return true;
  }

  /// The contour is finished, the next point starts a new one.
  void finishLine() {
    _release();
    _tip = null;
    _tipHandle = null;
    _first = null;
    _hover = null;
    _controller.refresh();
  }

  /// After every change from outside, for example by undo: references to points
  /// that no longer exist go.
  void sync() {
    if (_shapeId == null) return;
    if (shape?.type != ShapeType.path) {
      _shapeId = null;
      _tip = null;
      _selection = _none;
    }
    final current = path;
    _selection = _known(_selection);
    final end = _tip;
    if (end == null || (current.contains(end) && current.isEnd(end))) return;
    // After undo and redo it continues at the last point.
    _tipHandle = null;
    final part = end.part < current.parts.length
        ? current.parts[end.part]
        : null;
    _tip = part == null || part.closed
        ? null
        : (part: end.part, node: part.nodes.length - 1);
  }

  /// When drawing into a layout, the path is free, otherwise it would jump
  /// after every point. Afterwards it lines up.
  void _release() {
    final current = shape;
    if (current == null || _placedFreely != current.id) return;
    _placedFreely = null;
    _controller.apply(_drawLabel, {
      current.id: current.patched(
        const {},
        remove: const ['layoutItemAbsolute'],
      ),
    }, mergeKey: 'path/${current.id}');
  }

  static String get _drawLabel => tr('Draw path');
  String? _placedFreely;

  // --- Pen ----------------------------------------------------------------

  /// The pointer moves without drawing.
  void hoverAt(Offset? at, {bool fixedAngle = false}) {
    if (_tip == null && _first == null) return;
    final next = at == null ? null : _aim(at, fixedAngle: fixedAngle);
    if (next == _hover) return;
    _hover = next;
    _controller.refresh();
  }

  /// Next point for the pointer at [at]. With [fixedAngle] in steps of 15
  /// degrees from the last one.
  Offset _aim(Offset at, {required bool fixedAngle}) {
    final from = _tip == null ? _first?.at : path[_tip!].at;
    return fixedAngle && from != null
        ? Snapping.onAngle(from, at)
        : _controller.snapped(at);
  }

  _PenDrag? _drag;

  /// When switching to the pen with a selected point, it continues there.
  void resume() {
    final ref = _selection.nodes.singleOrNull;
    if (ref == null || _tip != null || _first != null) return;
    if (path.isEnd(ref)) {
      _tip = ref;
    } else {
      _first = PathNode(path[ref].at);
    }
  }

  /// Puts the pen down. [reach] is the catch radius in page coordinates.
  void penDown(Offset at, {required double reach, bool fixedAngle = false}) {
    final page = _controller.page;
    if (page == null) return;
    _controller.beginInteraction();
    final end = _tip;
    final handle = _tipHandle;
    // At the end, insert the handle that only the pen knows.
    final current = end == null || handle == null
        ? path
        : path.mapNodes({end}, (_, node) {
            return _isBackwards(path, end)
                ? node.withBefore(handle)
                : node.withAfter(handle);
          });
    _tipHandle = null;
    final hit = current.nodeAt(at, reach);

    if (hit != null && current.isEnd(hit) && hit != end) {
      if (end != null) {
        // Close the contour at its other end or connect it with a part.
        final target = current[hit].at;
        _show((_) => current.joined(end, hit));
        _tip = null;
        _hover = null;
        final joined = path.nodeAt(target, reach);
        _pickNodes({?joined});
        _drag = joined == null ? null : _PenDrag(joined, path, isNew: true);
        return;
      }
      if (_first == null) {
        // Continue drawing at an open end.
        _tip = hit;
        _pickNodes({hit});
        _drag = _PenDrag(hit, current, isNew: false);
        _controller.refresh();
        return;
      }
    }
    if (end == null && _first == null && _shapeId != null) {
      final segment = current.segmentAt(at, reach);
      if (segment != null && hit == null) {
        final (next, ref) = current.withSplit(segment);
        _show((_) => next);
        _pickNodes({ref});
        return;
      }
    }

    final node = PathNode(_aim(at, fixedAngle: fixedAngle));
    _hover = null;
    if (end != null) {
      final (next, ref) = current.extended(end, node);
      _show((_) => next);
      _tip = ref;
    } else if (_first case final first?) {
      if (first.at == node.at) return;
      if (_shapeId == null) {
        _create(
          NodePath([
            SubPath([first, node]),
          ]),
        );
        _tip = (part: 0, node: 1);
      } else {
        final (next, ref) = current.started(first, node);
        _show((_) => next);
        _tip = ref;
      }
      _first = null;
    } else {
      _first = node;
      _selection = _none;
      _drag = null;
      _controller.refresh();
      return;
    }
    _pickNodes({_tip!});
    _drag = _PenDrag(_tip!, path, isNew: true);
    _controller.refresh();
  }

  /// Pulls out the handles of the new point after putting the pen down. With
  /// [alone] only the one in the direction of drawing.
  void penDrag(Offset to, {bool fixedAngle = false, bool alone = false}) {
    if (_first case final first?) {
      _first = first.withAfter(
        fixedAngle ? Snapping.onAngle(first.at, to) : to,
      );
      _controller.refresh();
      return;
    }
    final drag = _drag;
    if (drag == null) return;
    final node = drag.path[drag.ref];
    final target = fixedAngle ? Snapping.onAngle(node.at, to) : to;
    final opposite = node.at * 2 - target;
    final backwards = _isBackwards(drag.path, drag.ref);
    if (drag.ref == _tip) _tipHandle = target;
    final both = drag.isNew && !alone;
    _show(
      (_) => drag.path.mapNodes({drag.ref}, (_, old) {
        return backwards
            ? PathNode(
                old.at,
                before: target,
                after: both ? opposite : old.after,
              )
            : PathNode(
                old.at,
                before: both ? opposite : old.before,
                after: target,
              );
      }),
    );
  }

  /// At the first point of an open contour, the direction of drawing runs
  /// backwards.
  static bool _isBackwards(NodePath path, NodeRef ref) =>
      ref.node == 0 && path.isEnd(ref) && path.parts[ref.part].nodes.length > 1;

  void penUp() {
    _drag = null;
    final id = _shapeId;
    _controller.commitInteraction(
      _drawLabel,
      mergeKey: id == null ? null : 'path/$id',
    );
    _controller.refresh();
  }

  void _create(NodePath path) {
    final page = _controller.page!;
    final parent = drawingParentAt(page, path.parts.first.nodes.first.at);
    final id = newId();
    var created = shapeFromPath(id: id, path: path.toPath(), parent: parent)!;
    if (parent.hasLayout) {
      created = created.patched({'layoutItemAbsolute': true});
      _placedFreely = id;
    }
    _controller.preview(
      (base) => base.withShapes({
        id: created,
        parent.id: base[parent.id]!.patched({
          'shapes': [...parent.children, id],
        }),
      }),
    );
    _controller.select([id]);
    _shapeId = id;
  }

  // --- Moving -------------------------------------------------------------

  // --- Selection ----------------------------------------------------------

  /// Point, handle or line at [at], in this order.
  PathHit? hitAt(Offset at, double reach) {
    final current = path;
    final node = current.nodeAt(at, reach);
    // Of two close positions the closer one counts.
    final within = node == null ? reach : (current[node].at - at).distance;
    if (current.handleAt(at, within) case final handle?) {
      return HandleHit(handle);
    }
    if (node != null) return NodeHit(node);
    if (current.segmentAt(at, reach) case final segment?) {
      return SegmentHit(segment);
    }
    return null;
  }

  PathSelection _known(PathSelection wanted) {
    final current = path;
    final segments = current.segments.toSet();
    return (
      nodes: wanted.nodes.where(current.contains).toSet(),
      segments: wanted.segments.where(segments.contains).toSet(),
      handles: {
        for (final ref in wanted.handles)
          if (current.handlePoint(ref) != null) ref,
      },
    );
  }

  void _pickNodes(Set<NodeRef> nodes) =>
      _selection = (nodes: nodes, segments: const {}, handles: const {});

  void _setSelection(PathSelection wanted) {
    final next = _known(wanted);
    if (setEquals(next.nodes, _selection.nodes) &&
        setEquals(next.segments, _selection.segments) &&
        setEquals(next.handles, _selection.handles)) {
      return;
    }
    _selection = next;
    _controller.refresh();
  }

  void select(Set<NodeRef> nodes) =>
      _setSelection((nodes: nodes, segments: const {}, handles: const {}));

  void selectAll() => select(path.refs.toSet());

  static PathSelection _only(PathHit hit) => (
    nodes: {if (hit case NodeHit(:final ref)) ref},
    segments: {if (hit case SegmentHit(:final ref)) ref.from},
    handles: {if (hit case HandleHit(:final ref)) ref},
  );

  /// If both ends of a line are selected, it is selected too.
  bool isPicked(PathHit hit) => switch (hit) {
    NodeHit(:final ref) => _selection.nodes.contains(ref),
    HandleHit(:final ref) => _selection.handles.contains(ref),
    SegmentHit(ref: (:final from, t: _)) =>
      _selection.segments.contains(from) ||
          _selection.nodes.containsAll(path.endsOf({from})),
  };

  /// Selects what was hit. With [adds] it is added to the selection or dropped
  /// from it again.
  void pick(PathHit hit, {bool adds = false}) {
    final only = _only(hit);
    if (!adds) return _setSelection(only);
    Set<T> toggled<T>(Set<T> now, Set<T> one) =>
        now.containsAll(one) ? now.difference(one) : now.union(one);
    _setSelection((
      nodes: toggled(_selection.nodes, only.nodes),
      segments: toggled(_selection.segments, only.segments),
      handles: toggled(_selection.handles, only.handles),
    ));
  }

  /// Selects points in the frame [area], if there are none then lines, and
  /// otherwise handles. With [base] in addition to it, with [removes] taken out
  /// of it instead.
  void selectWithin(Rect area, {PathSelection? base, bool removes = false}) {
    final current = path;
    final nodes = {
      for (final ref in current.refs)
        if (area.contains(current[ref].at)) ref,
    };
    final segments = {
      if (nodes.isEmpty)
        for (final from in current.segments)
          if (current.segment(from).meets(area)) from,
    };
    final handles = {
      if (nodes.isEmpty && segments.isEmpty)
        for (final ref in current.handles)
          if (area.contains(current.handlePoint(ref)!)) ref,
    };
    Set<T> joined<T>(Set<T>? now, Set<T> found) =>
        removes ? {...?now}.difference(found) : {...?now, ...found};
    _setSelection((
      nodes: joined(base?.nodes, nodes),
      segments: joined(base?.segments, segments),
      handles: joined(base?.handles, handles),
    ));
  }

  // --- Dragging -----------------------------------------------------------

  /// Moves the selected points and lines by [delta], counted from the start of
  /// dragging. Within [reach] they snap to the other points.
  void dragNodes(Offset delta, {double reach = 0, bool fixedAngle = false}) =>
      _show((base) {
        final targets = _targets;
        return base.moved(
          targets,
          fixedAngle
              ? Snapping.onAngle(Offset.zero, delta)
              : _snappedWay(base, targets, delta, reach),
        );
      });

  Offset _snappedWay(
    NodePath base,
    Set<NodeRef> targets,
    Offset delta,
    double reach,
  ) {
    final still = _placesIn(base, without: targets);
    final moving = [for (final ref in targets) base[ref].at];
    // It should fit exactly on another point, they become one there.
    Offset? onto;
    for (final from in moving) {
      for (final to in still) {
        final way = to - from - delta;
        if (way.distance <= (onto?.distance ?? reach)) onto = way;
      }
    }
    final way = onto == null ? _controller.snapped(delta) : delta + onto;
    return way + _pull([for (final p in moving) p + way], still, reach);
  }

  List<Offset> _placesIn(NodePath base, {Set<NodeRef> without = const {}}) => [
    for (final ref in base.refs)
      if (!without.contains(ref)) base[ref].at,
  ];

  /// Offset that brings one of the points [moving] level with one of the points
  /// [still], and shows what it aligns to.
  Offset _pull(List<Offset> moving, List<Offset> still, double reach) {
    if (!_snaps) return Offset.zero;
    double nearest(double Function(Offset p) on) {
      double? best;
      for (final a in moving) {
        for (final b in still) {
          final way = on(b) - on(a);
          if (way.abs() <= (best?.abs() ?? reach)) best = way;
        }
      }
      return best ?? 0;
    }

    final way = Offset(nearest((p) => p.dx), nearest((p) => p.dy));
    bool same(double a, double b) => (a - b).abs() < 1e-6;
    _controller.snapping.marks = SnapMarks(
      lines: [
        for (final a in moving.map((p) => p + way))
          for (final b in still)
            if (same(a.dx, b.dx) || same(a.dy, b.dy)) (a, b),
      ],
    );
    return way;
  }

  /// Ends the moving. If a point lands on another, both become one.
  void dropNodes(double reach) {
    final current = path;
    final targets = _targets;
    final moved = [for (final ref in targets) current[ref].at];
    ({NodeRef a, NodeRef b, double distance})? best;
    for (final a in targets) {
      for (final b in current.refs) {
        if (targets.contains(b)) continue;
        final distance = (current[a].at - current[b].at).distance;
        if (distance <= (best?.distance ?? reach)) {
          best = (a: a, b: b, distance: distance);
        }
      }
    }
    if (best == null) return;
    final (joined, place) = current.merged({best.a, best.b});
    if (joined.isEmpty) return;
    _show((_) => joined.withoutTwins([place, ...moved]));
    _selectAt([place, ...moved]);
  }

  /// Drags the handle [ref] to [to]. Selected handles move along, each by the
  /// behavior of its point. With [type] it is only about this one.
  void dragHandle(
    HandleRef ref,
    Offset to, {
    HandleType? type,
    bool fixedAngle = false,
    double reach = 0,
  }) {
    _edited = ref;
    _show((base) {
      final node = base[ref.node];
      final target = fixedAngle
          ? Snapping.onAngle(node.at, to)
          : _snappedHandle(base, ref, to, reach, type);
      final way = target - base.handlePoint(ref)!;
      final all = type == null && _selection.handles.contains(ref)
          ? _selection.handles
          : {ref};
      var next = base;
      for (final one in all) {
        final alone = all.contains((node: one.node, after: !one.after));
        next = next.withHandle(
          one,
          base.handlePoint(one)! + way,
          alone ? HandleType.independent : type ?? _typeFor(base, one.node),
        );
      }
      return next;
    }, handle: ref);
  }

  /// Fixed behavior. “Equal” only applies as long as both handles still lie in
  /// one line.
  HandleType? _typeFor(NodePath base, NodeRef ref) => switch (_types[ref]) {
    HandleType.mirror when !base[ref].isSmooth => null,
    final type => type,
  };

  Offset _snappedHandle(
    NodePath base,
    HandleRef ref,
    Offset to,
    double reach,
    HandleType? type,
  ) {
    final node = base[ref.node];
    final other = ref.after ? node.before : node.after;
    final way = to - node.at;
    // A loose handle finds its way back into line with the opposite one.
    if (_snaps &&
        other != null &&
        (type == HandleType.independent || !node.isSmooth)) {
      final straight = node.opposite(to, other, HandleType.aligned);
      final turn = (straight - node.at).direction - way.direction;
      if (math.cos(turn) >= math.cos(math.pi / 36)) return straight;
    }
    return to + _pull([to], _placesIn(base), reach);
  }

  /// Bends a line at the position [grip], see [NodeTools.bent].
  void bend(SegmentRef grip, Offset to) =>
      _show((base) => base.bent(grip, _controller.snapped(to)));

  /// Pulls new handles out of a point, see [NodeTools.pulled].
  void pullHandles(NodeRef ref, Offset to, {bool fixedAngle = false}) =>
      _show((base) {
        final target = fixedAngle ? Snapping.onAngle(base[ref].at, to) : to;
        return base.pulled(ref, target);
      });

  void nudge(Offset delta) => _edit(tr('Move nodes'), (path) {
    var next = path.moved(_targets, delta);
    for (final ref in _selection.handles) {
      if (_targets.contains(ref.node)) continue;
      next = next.withHandle(
        ref,
        path.handlePoint(ref)! + delta,
        _typeFor(path, ref.node),
      );
    }
    return next;
  }, mergeKey: 'nodes/$_shapeId');

  // --- Changing points and lines ------------------------------------------

  /// Up to this distance from the middle of a line, a click puts a point there,
  /// in screen pixels.
  static const double middleReach = 12;

  /// Middle of the line if [at] is close enough.
  SegmentRef? middleAt(NodeRef from, Offset at, double reach) {
    final edge = path.segment(from);
    final t = edge.isLine ? 0.5 : edge.halfway;
    return (edge.at(t) - at).distance <= reach ? (from: from, t: t) : null;
  }

  /// Inserts a point on a line and selects it.
  void insertAt(SegmentRef at) {
    // A point does not need a second one on top.
    if (at.t < 1e-3 || at.t > 1 - 1e-3) return;
    final (next, ref) = path.withSplit(at);
    _edit(tr('Insert node'), (_) => next);
    select({ref});
  }

  /// Switches a point between corner and curve.
  void toggleCurve(NodeRef ref) {
    final corner = path[ref].isCorner;
    _edit(
      corner ? tr('To curve') : tr('To corner'),
      (path) => corner ? path.toCurves({ref}) : path.toCorners({ref}),
    );
  }

  void toggleSegment(NodeRef from) => _edit(
    path.segment(from).isLine ? tr('Bend line') : tr('Straighten line'),
    (path) => path.toggledSegment(from),
  );

  /// Removes a point. With [tears] the lines at it go too, otherwise the gap
  /// closes.
  String? removeNode(NodeRef ref, {bool tears = false}) => _replace(
    tr('Delete nodes'),
    tears ? path.torn({ref}) : path.without({ref}),
  );

  String? removeSegment(NodeRef from) =>
      _replace(tr('Delete line'), path.opened({from}));

  void removeHandle(HandleRef ref) => _removeHandles({ref});

  void _removeHandles(Set<HandleRef> refs) {
    _edit(tr('Delete handles'), (path) {
      return refs.fold(path, (path, ref) => path.withoutHandle(ref));
    });
    for (final ref in refs) {
      _types.remove(ref.node);
    }
    _setSelection(_selection);
  }

  void flip({required bool horizontal}) {
    final refs = _targets.isEmpty ? path.refs.toSet() : _targets;
    _place(tr('Flip nodes'), refs, (path) {
      return path.flipped(refs, horizontal: horizontal);
    });
  }

  bool get canAlign => _selection.nodes.length > 1;
  bool get canDistribute => _selection.nodes.length > 2;

  void align(AlignEdge edge) => _place(
    edge.label,
    _selection.nodes,
    (path) => path.aligned(_selection.nodes, edge),
  );

  void distribute({required bool horizontal}) => _place(
    tr('Distribute nodes'),
    _selection.nodes,
    (path) => path.distributed(_selection.nodes, horizontal: horizontal),
  );

  /// Changes the position of the points [refs]. What lies on top of each other
  /// afterwards becomes one.
  void _place(
    String label,
    Set<NodeRef> refs,
    NodePath Function(NodePath path) edit, {
    String? mergeKey,
  }) {
    final next = edit(path);
    final places = [for (final ref in refs) next[ref].at];
    // Nothing should merge when passing another point on the way.
    final result = mergeKey == null ? next.withoutTwins(places) : next;
    final wanted = _selection;
    _edit(label, (_) => result, mergeKey: mergeKey);
    if (identical(result, next)) return _setSelection(wanted);
    _selectAt(places);
  }

  /// Position of the selection on the page: that of the points and handles, for
  /// lines the top left corner. A number is missing if it is not the same
  /// everywhere. `null` without a selection.
  ({double? x, double? y})? get position {
    final (:nodes, :segments, :handles) = _selection;
    if (segments.isNotEmpty) {
      final corner = _frame.topLeft;
      return (x: corner.dx, y: corner.dy);
    }
    final places = [
      for (final ref in nodes) path[ref].at,
      for (final ref in handles) path.handlePoint(ref)!,
    ];
    if (places.isEmpty) return null;
    double? shared(double Function(Offset p) on) =>
        places.every((p) => (on(p) - on(places.first)).abs() < 1e-3)
        ? on(places.first)
        : null;
    return (x: shared((p) => p.dx), y: shared((p) => p.dy));
  }

  /// Frame around selected lines with their points and handles.
  Rect get _frame {
    final current = path;
    final (:nodes, :segments, :handles) = _selection;
    final lines = current.boundsOfSegments(segments);
    return Shape.boundsOf([
      lines.topLeft,
      lines.bottomRight,
      for (final ref in nodes) current[ref].at,
      for (final ref in handles) current.handlePoint(ref)!,
    ]);
  }

  /// Sets [x] or [y] of the selection. Lines move there as a whole.
  void moveTo({double? x, double? y, String? mergeKey}) {
    Offset put(Offset p) => Offset(x ?? p.dx, y ?? p.dy);
    final targets = _targets;
    final Offset? way = _selection.segments.isEmpty
        ? null
        : put(_frame.topLeft) - _frame.topLeft;
    _place(tr('Move nodes'), targets, (path) {
      var next = path.mapNodes(targets, (_, node) {
        return node.moved(way ?? put(node.at) - node.at);
      });
      for (final ref in _selection.handles) {
        if (way != null && targets.contains(ref.node)) continue;
        final from = path.handlePoint(ref)!;
        next = next.withHandle(
          ref,
          way == null ? put(from) : from + way,
          way == null ? _types[ref.node] ?? path[ref.node].handleType : null,
        );
      }
      return next;
    }, mergeKey: mergeKey);
  }

  // --- Behavior of handles --------------------------------------------------

  Set<NodeRef> get _curved => {
    for (final ref in {
      ..._targets,
      for (final handle in _selection.handles) handle.node,
    })
      if (!path[ref].isCorner) ref,
  };

  /// Behavior of the selected points. Empty if none has handles, several if
  /// they differ.
  Set<HandleType> get handleTypes => {
    for (final ref in _curved) _types[ref] ?? path[ref].handleType,
  };

  void setHandleType(HandleType type) {
    final refs = _curved;
    if (refs.isEmpty) return;
    final wanted = _selection;
    _edit(tr('Handle behavior'), (path) {
      var next = path;
      for (final ref in refs) {
        final own = _selection.handles.where((h) => h.node == ref);
        next = next.typed(
          {ref},
          type,
          lead: own.length == 1 ? own.single : _edited,
        );
      }
      return next;
    });
    for (final ref in refs) {
      _types[ref] = type;
    }
    _setSelection(wanted);
    _controller.refresh();
  }

  /// Whether there is something that can be moved or deleted.
  bool get canEditNodes => _targets.isNotEmpty || _selection.handles.isNotEmpty;

  bool get canRound => _targets.any((ref) => path[ref].isCorner);

  bool get canSharpen => _targets.any((ref) => !path[ref].isCorner);

  void toCorners() =>
      _edit(tr('To corner'), (path) => path.toCorners(_targets));

  void toCurves() => _edit(tr('To curve'), (path) => path.toCurves(_targets));

  /// More points at once would make a tangle.
  static const int _mostJoined = 24;

  bool get canJoin =>
      _targets.length > 1 &&
      _targets.length <= _mostJoined &&
      !identical(path.connected(_targets), path);

  void join() {
    if (!canJoin) return;
    final points = _points;
    _edit(tr('Join nodes'), (path) => path.connected(_targets));
    _selectAt(points);
  }

  /// All points put on one, nothing visible would be left of it.
  bool get canMerge => _targets.length > 1 && !path.merged(_targets).$1.isEmpty;

  void merge() {
    if (!canMerge) return;
    final (next, center) = path.merged(_targets);
    _tip = null;
    _edit(tr('Merge nodes'), (_) => next);
    _selectAt([center]);
  }

  bool get canSeparate => _targets.length == 1
      ? !path.isEnd(_targets.single)
      : path.hasSegmentsIn(_targets);

  void separate() {
    if (!canSeparate) return;
    final targets = _targets;
    final next = targets.length == 1
        ? path.separated(targets.single, const Offset(8, 8))
        : path.withoutSegments(targets);
    _replace(tr('Separate nodes'), next);
  }

  List<Offset> get _points => [for (final ref in _targets) path[ref].at];

  void _selectAt(List<Offset> points) => select({
    for (final ref in path.refs)
      if (points.any((p) => (path[ref].at - p).distance < 0.01)) ref,
  });

  // --- Copying ------------------------------------------------------------

  String? _copied;

  /// Points copied last, the way Penpot puts them on the clipboard.
  String? get clipboardText => _copied;

  bool get canCopy => path.hasSegmentsIn(_targets);

  /// Remembers the selected lines, these are the ones between two selected
  /// points.
  void copy() {
    if (canCopy) {
      _copied = writePenpotNodes(path.extracted(_targets).toPath());
    }
  }

  String? cut() {
    if (!canCopy) return null;
    copy();
    return deleteNodes();
  }

  /// Inserts [content] into the path with its center at [at]. Without a
  /// position, or where there are points already, it goes beside it.
  void paste(PathData content, {Offset? at}) {
    var added = NodePath.of(content);
    if (added.isEmpty || shape == null) return;
    if (at != null) added = added.movedBy(at - added.center);
    const step = Offset(10, 10);
    bool collides() => added.refs.any(
      (a) => path.refs.any((b) => (added[a].at - path[b].at).distance < 0.01),
    );
    while (collides()) {
      added = added.movedBy(step);
    }
    final (next, refs) = path.withParts(added);
    _tip = null;
    _edit(tr('Paste nodes'), (_) => next);
    select(refs);
  }

  /// Creates [content] as a path of its own with its center at [at].
  void insertAsShape(PathData content, Offset at) {
    final nodes = NodePath.of(content);
    if (nodes.isEmpty) return;
    final placed = nodes.movedBy(at - nodes.center);
    _controller.insertDrawn(
      tr('Paste'),
      at,
      (id, parent) =>
          shapeFromPath(id: id, path: placed.toPath(), parent: parent),
    );
  }

  /// Duplicates the selected points, shifted by [offset].
  void duplicate(Offset offset, {String? mergeKey}) {
    if (_targets.isEmpty) return;
    final (next, refs) = path.duplicated(_targets, offset);
    _tip = null;
    _edit(tr('Duplicate nodes'), (_) => next, mergeKey: mergeKey);
    select(refs);
  }

  /// Deletes selected points, otherwise lines or handles. With [tears], the
  /// lines at points go too. If no path is left, the shape disappears. Returns
  /// a message if that was not possible.
  String? deleteNodes({bool tears = false}) {
    final (:nodes, :segments, :handles) = _selection;
    if (tears && _targets.isNotEmpty) {
      return _replace(tr('Delete nodes'), path.torn(_targets));
    }
    if (nodes.isNotEmpty) {
      return _replace(tr('Delete nodes'), path.without(nodes));
    }
    if (segments.isNotEmpty) {
      return _replace(tr('Delete lines'), path.opened(segments));
    }
    _removeHandles(handles);
    return null;
  }

  String? _replace(String label, NodePath rest) {
    final id = _shapeId;
    if (id == null) return null;
    _tip = null;
    if (rest.isEmpty) {
      stop();
      _controller.select([id]);
      return _controller.deleteSelection();
    }
    _edit(label, (_) => rest);
    select(const {});
    return null;
  }

  // --- Writing ------------------------------------------------------------

  Map<String, Shape> _changes(PenpotPage page, NodePath next) {
    final old = page[_shapeId!]!;
    final changed = {
      old.id: old.withPath(next.toPath(), touch: 'geometry-group'),
    };
    refitGroupsFrom(page, old.parentId, changed);
    return changed;
  }

  /// Preview while dragging, [edit] gets the path from the start of dragging.
  void _show(NodePath Function(NodePath base) edit, {HandleRef? handle}) {
    _moving = handle;
    _controller.preview((base) {
      final old = base[_shapeId!];
      // A path that was just drawn is not in the old state yet.
      final from = old == null ? path : NodePath.of(old.pathData!);
      final page = old == null ? _controller.page! : base;
      return page.withShapes(_changes(page, edit(from)));
    });
  }

  void _edit(
    String label,
    NodePath Function(NodePath path) edit, {
    String? mergeKey,
  }) {
    final page = _controller.page;
    if (page == null || shape == null) return;
    final next = edit(path);
    if (identical(next, path)) return;
    _controller.apply(label, _changes(page, next), mergeKey: mergeKey);
  }

  // --- Freehand -----------------------------------------------------------

  List<Offset>? _sketch;

  /// Line that is being drawn by hand.
  List<Offset>? get sketch => _sketch;

  void beginSketch(Offset at) => _sketch = [at];

  void sketchTo(Offset at) {
    _sketch?.add(at);
    _controller.refresh();
  }

  /// Turns the freehand line into a smooth path.
  void finishSketch({required double tolerance}) {
    final points = _sketch;
    _sketch = null;
    final drawn = points == null ? null : smooth(points, tolerance: tolerance);
    if (drawn == null) {
      _controller.refresh();
      return;
    }
    _controller.insertDrawn(
      tr('Draw freehand'),
      points!.first,
      (id, parent) => shapeFromPath(id: id, path: drawn, parent: parent),
    );
  }

  void cancelSketch() => _sketch = null;

  /// Path from a freehand line. If both ends are close together, it closes.
  /// `null` if it is too short.
  static PathData? smooth(List<Offset> points, {required double tolerance}) {
    final edges = fitCurves(points, tolerance);
    if (edges.isEmpty) return null;
    final loop =
        edges.length > 1 &&
        (points.first - points.last).distance <= tolerance * 8;
    final nodes = <PathNode>[
      for (var i = 0; i <= edges.length; i++)
        PathNode(
          i == edges.length ? edges.last.b : edges[i].a,
          before: i == 0 ? null : edges[i - 1].c2,
          after: i == edges.length ? null : edges[i].c1,
        ),
    ];
    if (!loop) {
      return NodePath([SubPath(nodes)]).toPath();
    }
    final last = nodes.removeLast();
    nodes[0] = nodes.first.withBefore(
      last.before! + (nodes.first.at - last.at),
    );
    return NodePath([SubPath(nodes, closed: true)]).toPath();
  }
}

/// Point whose handles are being created while drawing.
class _PenDrag {
  const _PenDrag(this.ref, this.path, {required this.isNew});

  final NodeRef ref;
  final NodePath path;

  /// If it is new, it gets handles on both sides.
  final bool isNew;
}
