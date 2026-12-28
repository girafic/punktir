import 'dart:math' as math;
import 'dart:ui';

import '../format/json_utils.dart';
import '../model/document.dart';
import '../model/guide.dart';
import '../model/shape.dart';
import 'editor_controller.dart';
import 'focus_mode.dart';
import 'resize.dart';

/// Distance between two areas that repeats.
typedef SnapGap = ({Rect from, Rect to, bool horizontal});

/// What shows, while dragging, what the selection aligns to.
class SnapMarks {
  const SnapMarks({
    this.lines = const [],
    this.points = const {},
    this.gaps = const [],
  });

  final List<(Offset, Offset)> lines;
  final Set<Offset> points;
  final List<SnapGap> gaps;

  bool get isEmpty => lines.isEmpty && gaps.isEmpty;
}

/// Snapping when moving, resizing and drawing: to other elements, to equal
/// distances and to guides. After Penpot's `snap.cljs`.
class Snapping {
  Snapping(this._editor);

  /// Catch radius in screen pixels, for points and for distances.
  static const double reach = 10;
  static const double gapReach = 20;

  final EditorController _editor;
  _Targets? _targets;

  /// Frame of the selection before dragging.
  Rect _start = Rect.zero;

  /// Visible part in screen pixels. Only what lies in it counts.
  Size viewSize = Size.zero;

  SnapMarks marks = const SnapMarks();

  /// Forgets everything that belongs to the current drag.
  void reset() {
    _targets = null;
    marks = const SnapMarks();
  }

  double get _zoom => _editor.camera.value.zoom;

  /// Whether position and size fall on whole units while dragging.
  bool get onPixels => _editor.shows(ViewFlag.snapToPixels);

  /// Smallest width and height that can be drawn.
  double get leastSize => onPixels ? 1 : 0.01;

  Offset settle(Offset at) =>
      onPixels ? Offset(at.dx.roundToDouble(), at.dy.roundToDouble()) : at;

  /// Position at [to], rotated around [from] to the next angle in steps of 15
  /// degrees.
  static Offset onAngle(Offset from, Offset to) {
    const step = math.pi / 12;
    final d = to - from;
    return from +
        Offset.fromDirection((d.direction / step).round() * step, d.distance);
  }

  /// Offset of an element with the frame [bounds] that is dragged by [delta].
  /// An axis without movement stays as it is.
  Offset wayOf(Rect bounds, Offset delta) {
    final end = settle(bounds.topLeft + delta) - bounds.topLeft;
    return Offset(delta.dx == 0 ? 0 : end.dx, delta.dy == 0 ? 0 : end.dy);
  }

  /// Offset that the selection covers for [raw]: to whole units and to the
  /// position where it snaps. With [straight] only along one axis.
  Offset moveBy(Offset raw, {bool straight = false}) {
    final targets = _targetsFor(_editor.selectedShapes);
    final alongX = !straight || raw.dx.abs() > raw.dy.abs();
    final alongY = !straight || !alongX;
    // If the position comes from a layout, only the pointer counts.
    if (targets == null) {
      final way = settle(raw);
      return Offset(alongX ? way.dx : 0, alongY ? way.dy : 0);
    }
    final wanted = _start.translate(alongX ? raw.dx : 0, alongY ? raw.dy : 0);
    final points = _pointsOf(wanted);
    double? nearest(double? a, double? b) =>
        a == null || (b != null && b.abs() < a.abs()) ? b : a;
    final dx = nearest(
      targets.closest(points, reach / _zoom, vertical: false),
      targets.closestGap(wanted, gapReach / _zoom, horizontal: true),
    );
    final dy = nearest(
      targets.closest(points, reach / _zoom, vertical: true),
      targets.closestGap(wanted, gapReach / _zoom, horizontal: false),
    );
    final way =
        settle(_start.topLeft + raw + Offset(dx ?? 0, dy ?? 0)) -
        _start.topLeft;
    final delta = Offset(alongX ? way.dx : 0, alongY ? way.dy : 0);
    final moved = _start.shift(delta);
    marks = targets.marksFor(moved, 0.5 / _zoom, withGaps: true);
    return delta;
  }

  /// Offset for the handle [handle] of the selection that is dragged by [raw].
  Offset handleBy(ResizeHandle handle, Offset raw) {
    // When rotated, the edges are slanted and nothing snaps there.
    if (_editor.selectionFrame?.matrix.isIdentity != true) return raw;
    final targets = _targetsFor(_editor.selectedShapes);
    if (targets == null) return raw;
    final corner = Offset(
      handle.dx < 0 ? _start.left : _start.right,
      handle.dy < 0 ? _start.top : _start.bottom,
    );
    return raw +
        _pull(targets, corner + raw, x: handle.dx != 0, y: handle.dy != 0);
  }

  /// Position for the corner of something new that is drawn in [parent].
  Offset cornerAt(Offset point, {required String id, required Shape parent}) {
    if (parent.hasLayout) return point;
    final targets = _targets ??= _targetsIn(parent.id, moving: {id});
    return point + _pull(targets, point);
  }

  Offset _pull(_Targets targets, Offset at, {bool x = true, bool y = true}) =>
      Offset(
        x ? targets.closest([at], reach / _zoom, vertical: false) ?? 0 : 0,
        y ? targets.closest([at], reach / _zoom, vertical: true) ?? 0 : 0,
      );

  /// Shows what [rect] is aligned to now.
  void markAround(Rect? rect) => marks = rect == null
      ? const SnapMarks()
      : _targets?.marksFor(rect, 0.5 / _zoom) ?? const SnapMarks();

  /// Targets for [shapes], calculated once per drag. `null` if nothing should
  /// snap or the position comes from a layout.
  _Targets? _targetsFor(List<Shape> selected) {
    if (_targets case final known?) return known;
    final page = _editor.page;
    final shapes = [
      for (final shape in selected)
        if (!shape.blocked) shape,
    ];
    if (page == null || shapes.isEmpty) return null;
    if (shapes.any((s) => s.inFlow && (page[s.parentId]?.hasLayout ?? false))) {
      return null;
    }
    _start = shapes.map((s) => s.bounds).reduce((a, b) => a.expandToInclude(b));
    return _targets = _targetsIn(
      _sharedBoard(shapes),
      moving: {
        for (final shape in shapes)
          for (final inner in page.subtreeOf(shape.id)) inner.id,
      },
    );
  }

  _Targets _targetsIn(String board, {required Set<String> moving}) => _Targets(
    _editor.page!,
    board: board,
    moving: moving,
    view: _editor.view,
    focus: _editor.focus,
    visible: viewSize.isEmpty
        ? null
        : _editor.camera.value.rectToWorld(Offset.zero & viewSize),
  );

  /// Board that holds all of them. If there are several, the first one counts,
  /// and as soon as one lies directly on the canvas, that does.
  static String _sharedBoard(List<Shape> shapes) {
    final boards = {for (final shape in shapes) '${shape.json['frameId']}'};
    return boards.contains(kRootId) ? kRootId : boards.first;
  }

  static List<Offset> _pointsOf(Rect rect) => [
    rect.topLeft,
    rect.topRight,
    rect.bottomRight,
    rect.bottomLeft,
    rect.center,
  ];
}

class _Targets {
  _Targets(
    PenpotPage page, {
    required String board,
    required Set<String> moving,
    required Set<ViewFlag> view,
    required FocusMode focus,
    required Rect? visible,
  }) {
    final home = page[board];
    final onCanvas = board == kRootId;
    bool settled(Shape shape) =>
        !shape.hidden &&
        page.ancestorsOf(shape.id).every((a) => !a.hidden && !a.hasLayout);

    if (view.contains(ViewFlag.alignment)) {
      for (final shape in page.objects.values) {
        if (shape.isRoot ||
            shape.id != board && shape.json['frameId'] != board ||
            shape.blocked ||
            moving.contains(shape.id) ||
            !focus.contains(shape.id) ||
            !settled(shape)) {
          continue;
        }
        final rect = shape.bounds;
        final seen = [
          for (final point
              in shape.type == ShapeType.frame
                  ? [
                      ...Snapping._pointsOf(rect),
                      rect.topCenter,
                      rect.centerRight,
                      rect.bottomCenter,
                      rect.centerLeft,
                    ]
                  : [...shape.points, rect.center])
            if (visible == null || visible.contains(point)) point,
        ];
        _x.addAll(seen);
        _y.addAll(seen);
        if (shape.parentId == board) _areas.add(shape.selrect);
      }
      _bounds = onCanvas
          ? visible
          : visible?.intersect(home?.selrect ?? visible) ?? home?.selrect;
    }

    if (home != null &&
        !onCanvas &&
        home.rotation % 360 == 0 &&
        view.contains(ViewFlag.guides) &&
        view.contains(ViewFlag.snapToGuides) &&
        focus.isPicked(home.id) &&
        settled(home)) {
      for (final grid in BoardGrid.of(home)) {
        if (!grid.isVisible) continue;
        final across = grid.snapPoints(home.selrect, vertical: false);
        final down = grid.snapPoints(home.selrect, vertical: true);
        // Squares snap, but do not show it. There would be too many.
        final quiet = grid.type == BoardGridType.square;
        (quiet ? _quietX : _x).addAll(across);
        (quiet ? _quietY : _y).addAll(down);
      }
    }

    if (view.contains(ViewFlag.rulers) &&
        view.contains(ViewFlag.snapToRulerGuides)) {
      for (final guide in guidesOf(page)) {
        if (!guide.isVisible ||
            moving.contains(guide.board?.id) ||
            guide.board != null && guide.board!.id != board ||
            // In focus mode free lines no longer snap.
            !focus.isPicked(guide.board?.id ?? '')) {
          continue;
        }
        guide.isVertical
            ? _quietX.add(Offset(guide.position, 0))
            : _quietY.add(Offset(0, guide.position));
      }
    }
  }

  /// Points that count for the horizontal and the vertical axis.
  final List<Offset> _x = [];
  final List<Offset> _y = [];

  /// As above, but without a mark of its own: a line is already visible there.
  final List<Offset> _quietX = [];
  final List<Offset> _quietY = [];

  /// Elements between which distances count, and the area for it.
  final List<Rect> _areas = [];
  Rect? _bounds;

  /// Shortest offset from one of the [points] to a target on this axis.
  double? closest(List<Offset> points, double reach, {required bool vertical}) {
    double? best;
    void consider(double from, double to) {
      final way = to - from;
      if (way.abs() <= reach && way.abs() < (best ?? double.infinity).abs()) {
        best = way;
      }
    }

    for (final list in vertical ? [_y, _quietY] : [_x, _quietX]) {
      for (final target in list) {
        for (final point in points) {
          vertical
              ? consider(point.dy, target.dy)
              : consider(point.dx, target.dx);
        }
      }
    }
    return best;
  }

  // --- Distances ------------------------------------------------------------

  /// Elements before and behind [rect] that are met in this direction.
  ({List<_Span> before, List<_Span> after}) _around(
    Rect rect, {
    required bool horizontal,
  }) {
    final own = _Span.of(rect, horizontal: horizontal);
    final bounds = switch (_bounds) {
      null => null,
      final bounds => _Span.of(bounds, horizontal: horizontal),
    };
    final before = <_Span>[];
    final after = <_Span>[];
    for (final area in _areas) {
      final span = _Span.of(area, horizontal: horizontal);
      if (!span.isBeside(own) ||
          bounds != null &&
              (span.end < bounds.start || span.start > bounds.end)) {
        continue;
      }
      if (span.end <= own.start) before.add(span);
      if (span.start >= own.end) after.add(span);
    }
    int order(_Span a, _Span b) => a.start.compareTo(b.start);
    return (before: before..sort(order), after: after..sort(order));
  }

  /// Pairs with nothing overlapping between them, with their distance.
  static Iterable<(double, _Span, _Span)> _pairs(List<_Span> spans) sync* {
    for (var i = 0; i < spans.length; i++) {
      for (var j = i + 1; j < spans.length; j++) {
        final gap = spans[j].start - spans[i].end;
        if (gap > 0 && spans[i].isBeside(spans[j])) {
          yield (gap, spans[i], spans[j]);
        }
      }
    }
  }

  /// Offset after which [rect] is as far away from a neighbor as two others are
  /// from each other, or exactly between them.
  double? closestGap(Rect rect, double reach, {required bool horizontal}) {
    final own = _Span.of(rect, horizontal: horizontal);
    final (:before, :after) = _around(rect, horizontal: horizontal);
    double? best;
    void consider(double way, double reach) {
      if (way.abs() <= reach && way.abs() < (best ?? double.infinity).abs()) {
        best = way;
      }
    }

    for (final (gap, _, _) in _pairs(before)) {
      for (final span in before) {
        consider(gap - (own.start - span.end), reach);
      }
    }
    for (final (gap, _, _) in _pairs(after)) {
      for (final span in after) {
        consider(span.start - own.end - gap, reach);
      }
    }
    for (final left in before) {
      for (final right in after) {
        consider((right.start - own.end - (own.start - left.end)) / 2, reach);
      }
    }
    return best;
  }

  List<SnapGap> _gapsAround(Rect rect, {required bool horizontal}) {
    final own = _Span.of(rect, horizontal: horizontal);
    final (:before, :after) = _around(rect, horizontal: horizontal);
    bool same(double a, double b) => (a - b).abs() <= 1.5;
    final toBefore = [
      for (final span in before)
        if (own.start - span.end case final gap when gap > 0) (gap, span, own),
    ];
    final toAfter = [
      for (final span in after)
        if (span.start - own.end case final gap when gap > 0) (gap, own, span),
    ];
    final others = [
      for (final pair in [..._pairs(before), ..._pairs(after)])
        if ([...toBefore, ...toAfter].any((own) => same(own.$1, pair.$1))) pair,
    ];
    final candidates = [
      for (final pair in others) pair.$1,
      for (final a in toBefore)
        if (toAfter.any((b) => same(a.$1, b.$1))) a.$1,
    ];
    if (candidates.isEmpty) return const [];
    // Several distances at once would not be readable, the smallest one wins.
    final shown = candidates.reduce(math.min);
    return [
      for (final (gap, from, to) in [...others, ...toBefore, ...toAfter])
        if (same(gap, shown))
          (from: from.rect, to: to.rect, horizontal: horizontal),
    ];
  }

  // --- Marks ----------------------------------------------------------------

  SnapMarks marksFor(Rect rect, double tolerance, {bool withGaps = false}) {
    final lines = <(Offset, Offset)>[];
    final marked = <Offset>{};
    void collect(List<Offset> targets, {required bool vertical}) {
      for (final own in {
        for (final point in Snapping._pointsOf(rect))
          vertical ? point.dy : point.dx,
      }) {
        Offset at(double other) =>
            vertical ? Offset(other, own) : Offset(own, other);
        final hits = {
          for (final target in targets)
            if (((vertical ? target.dy : target.dx) - own).abs() <= tolerance)
              vertical ? target.dx : target.dy,
        };
        if (hits.isEmpty) continue;
        final all = {
          ...hits,
          for (final point in Snapping._pointsOf(rect))
            if ((vertical ? point.dy : point.dx) == own)
              vertical ? point.dx : point.dy,
        };
        marked.addAll(all.map(at));
        lines.add((at(all.reduce(math.min)), at(all.reduce(math.max))));
      }
    }

    collect(_x, vertical: false);
    collect(_y, vertical: true);
    return SnapMarks(
      lines: lines,
      points: marked,
      gaps: withGaps
          ? [
              ..._gapsAround(rect, horizontal: true),
              ..._gapsAround(rect, horizontal: false),
            ]
          : const [],
    );
  }
}

/// Extent of an area on the one axis and across it.
class _Span {
  _Span.of(this.rect, {required bool horizontal})
    : start = horizontal ? rect.left : rect.top,
      end = horizontal ? rect.right : rect.bottom,
      low = horizontal ? rect.top : rect.left,
      high = horizontal ? rect.bottom : rect.right;

  final Rect rect;
  final double start;
  final double end;
  final double low;
  final double high;

  bool isBeside(_Span other) => low <= other.high && other.low <= high;
}
