import 'dart:math' as math;
import 'dart:ui';

import '../format/json_utils.dart';
import '../l10n/l10n.dart';
import '../model/matrix2d.dart';
import '../model/shape.dart';
import 'editor_controller.dart';
import 'paint_edit.dart';

/// What can be grabbed on a gradient on the canvas.
enum GradientPart { start, end, width, stop, line }

/// Handle, and for [GradientPart.stop] which stop it is. On the line, [offset]
/// names the position where a click creates a new one.
typedef GradientGrip = ({GradientPart part, int index, double offset});

/// Position of the gradient on the page.
class GradientHandles {
  const GradientHandles({
    required this.start,
    required this.end,
    required this.width,
    required this.stops,
    required this.selected,
  });

  final Offset start;
  final Offset end;

  /// Handle for the width, only for radial ones.
  final Offset? width;
  final List<({double offset, Color color})> stops;
  final int selected;
}

/// Gradient whose color picker is open, `viewport/gradients.cljs` in Penpot.
class GradientEditor {
  GradientEditor(this._editor);

  final EditorController _editor;

  ({String shapeId, PaintKind kind, int index})? _target;
  int _stop = 0;

  /// Whether a point of the window lies above a handle. Set by the canvas so
  /// that the open color picker lets clicks on it through.
  bool Function(Offset global)? isOver;

  /// The selected stop, counted from the start.
  int get stop => _stop;
  set stop(int value) {
    if (value == _stop) return;
    _stop = value;
    _editor.refresh();
  }

  /// Shows the handles as soon as color [index] of the selection is a gradient.
  void open(PaintKind kind, int index) {
    final id = _editor.selection.singleOrNull;
    _target = id == null ? null : (shapeId: id, kind: kind, index: index);
    _stop = 0;
    _editor.refresh();
  }

  void close() {
    if (_target == null) return;
    _target = null;
    _editor.refresh();
  }

  ({Shape shape, Json gradient})? get _entry {
    final target = _target;
    if (target == null || _editor.selection.singleOrNull != target.shapeId) {
      return null;
    }
    final shape = _editor.page?[target.shapeId];
    final entries = shape == null ? const <Json>[] : target.kind.of(shape);
    if (shape == null || target.index >= entries.length) return null;
    final gradient = gradientOf(entries[target.index], target.kind.prefix);
    return gradient == null ? null : (shape: shape, gradient: gradient);
  }

  static ({Offset start, Offset end, double width}) _placeOf(Json gradient) => (
    start: Offset(
      doubleOr(gradient['startX'], 0.5),
      doubleOr(gradient['startY'], 0),
    ),
    end: Offset(
      doubleOr(gradient['endX'], 0.5),
      doubleOr(gradient['endY'], 1),
    ),
    width: doubleOr(gradient['width'], 1),
  );

  /// `null` as long as no gradient is open.
  GradientHandles? get handles {
    final entry = _entry;
    if (entry == null) return null;
    final (:shape, :gradient) = entry;
    final place = shape.matrix.multiply(Matrix2D.unit(shape.selrect));
    final (:start, :end, :width) = _placeOf(gradient);
    final along = end - start;
    final stops = gradientStops(gradient);
    return GradientHandles(
      start: place.apply(start),
      end: place.apply(end),
      // Like `radial-width-point` in Penpot.
      width: gradient['type'] == 'radial'
          ? place.apply(start + Offset(along.dy, -along.dx) * width)
          : null,
      stops: [
        for (final stop in stops)
          (
            offset: doubleOr(stop['offset'], 0),
            color:
                parseHexColor(stop['color'], doubleOr(stop['opacity'], 1)) ??
                const Color(0xFF000000),
          ),
      ],
      selected: math.min(_stop, stops.length - 1),
    );
  }

  /// Fraction on the line from [start] to [end] that is closest to [point].
  static double offsetOn(Offset start, Offset end, Offset point) {
    final along = end - start;
    if (along.distanceSquared == 0) return 0;
    final way = point - start;
    final part =
        (way.dx * along.dx + way.dy * along.dy) / along.distanceSquared;
    return (part.clamp(0.0, 1.0) * 100).roundToDouble() / 100;
  }

  /// Selects the stop at [grip] or creates one on the line.
  void press(GradientGrip grip) {
    final entry = _entry;
    if (entry == null) return;
    _editor.beginInteraction();
    switch (grip.part) {
      case GradientPart.start:
        _stop = 0;
      case GradientPart.end:
        _stop = gradientStops(entry.gradient).length - 1;
      case GradientPart.stop:
        _stop = grip.index;
      case GradientPart.width:
        break;
      case GradientPart.line:
        _edit((gradient, _) => _withStopAt(gradient, grip, grip.offset));
    }
    _editor.refresh();
  }

  /// Drags [grip] to the position [point] on the page.
  void dragTo(GradientGrip grip, Offset point) => _edit((gradient, place) {
    switch (grip.part) {
      case GradientPart.start:
        final at = place.inverted().apply(point);
        return {'startX': _round(at.dx), 'startY': _round(at.dy)};
      case GradientPart.end:
        final at = place.inverted().apply(point);
        return {'endX': _round(at.dx), 'endY': _round(at.dy)};
      case GradientPart.width:
        return {'width': ?_widthAt(gradient, place, point)};
      case GradientPart.stop || GradientPart.line:
        final (:start, :end, width: _) = _placeOf(gradient);
        return _withStopAt(
          gradient,
          grip,
          offsetOn(place.apply(start), place.apply(end), point),
        );
    }
  });

  void release(GradientGrip grip) => _editor.commitInteraction(
    grip.part == GradientPart.line ? tr('Add color stop') : tr('Gradient'),
  );

  /// Moves the stop at [grip] to [offset], on the line a new one.
  Json _withStopAt(Json gradient, GradientGrip grip, double offset) {
    var stops = gradientStops(gradient);
    var from = grip.index;
    if (grip.part == GradientPart.line) {
      stops = withStopAt(stops, grip.offset);
      from = stops.lastIndexWhere(
        (stop) => doubleOr(stop['offset'], 0) == grip.offset,
      );
    }
    final (next, to) = withMovedStop(stops, from, offset);
    _stop = to;
    return {'stops': next};
  }

  /// Preview based on the state before dragging. [change] gets the gradient and
  /// the mapping of its fractions to the page.
  void _edit(Json Function(Json gradient, Matrix2D place) change) {
    final target = _target;
    if (target == null) return;
    final (:shapeId, :kind, :index) = target;
    _editor.preview((base) {
      final shape = base[shapeId];
      if (shape == null) return base;
      final place = shape.matrix.multiply(Matrix2D.unit(shape.selrect));
      return base.withShapes({
        shapeId: patchPaint(shape, kind, index, (entry) {
          final gradient = gradientOf(entry, kind.prefix);
          return gradient == null
              ? entry
              : withGradientAttrs(entry, kind.prefix, change(gradient, place));
        }),
      });
    });
  }

  /// How far [point] lies beside the line, in relation to its length. The
  /// handle stays on its straight line.
  static double? _widthAt(Json gradient, Matrix2D place, Offset point) {
    final (:start, :end, width: _) = _placeOf(gradient);
    final along = end - start;
    final from = place.apply(start);
    final line = place.apply(end) - from;
    final side = place.applyLinear(Offset(along.dy, -along.dx));
    if (line.distance == 0 || side.distance == 0) return null;
    final way = point - from;
    final distance =
        (way.dx * line.dy - way.dy * line.dx).abs() / line.distance;
    return _round(distance / side.distance);
  }

  static double _round(double value) => (value * 10000).roundToDouble() / 10000;
}
