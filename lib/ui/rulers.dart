import 'dart:math' as math;

import 'package:flutter/foundation.dart';
import 'package:flutter/gestures.dart';
import 'package:flutter/widgets.dart';

import '../editor/editor_controller.dart';
import '../editor/expression.dart';
import '../format/json_utils.dart';
import '../model/shape.dart';
import '../render/camera.dart';
import 'guide_overlay.dart';
import 'theme.dart';

/// Rulers and the rounded frame around the canvas, after Penpot's
/// `viewport/rulers.cljs`. Without [visible] only the frame remains.
///
/// Dragging from a ruler onto the canvas creates a guide.
class Rulers extends StatelessWidget {
  const Rulers({super.key, required this.controller, required this.visible});

  /// Width of the rulers.
  static const double extent = 22;

  final EditorController controller;
  final bool visible;

  /// The rulers count from the board that the selection is in.
  static Offset originOf(EditorController controller) {
    final page = controller.page;
    final shapes = controller.selectedShapes;
    if (page == null || shapes.isEmpty) return Offset.zero;
    final single = shapes.length == 1 ? shapes.single : null;
    if (single != null &&
        single.type == ShapeType.frame &&
        single.parentId == kRootId) {
      return single.selrect.topLeft;
    }
    final frames = {for (final shape in shapes) shape.form.json['frameId']};
    final frame = frames.length == 1 ? page['${frames.single}'] : null;
    return frame == null || frame.isRoot ? Offset.zero : frame.selrect.topLeft;
  }

  @override
  Widget build(BuildContext context) {
    Rect? selected;
    for (final shape in controller.selectedShapes) {
      selected = selected?.expandToInclude(shape.bounds) ?? shape.bounds;
    }
    return Stack(
      children: [
        Positioned.fill(
          child: IgnorePointer(
            child: CustomPaint(
              painter: _RulerPainter(
                camera: controller.camera,
                theme: PpTheme.of(context),
                origin: originOf(controller),
                selected: selected,
                visible: visible,
              ),
            ),
          ),
        ),
        if (visible) ...[
          Positioned(
            left: 0,
            top: 0,
            right: 0,
            height: extent,
            child: _GuideSource(controller: controller, vertical: false),
          ),
          Positioned(
            left: 0,
            top: extent,
            bottom: 0,
            width: extent,
            child: _GuideSource(
              controller: controller,
              vertical: true,
              origin: const Offset(0, extent),
            ),
          ),
        ],
      ],
    );
  }
}

/// Ruler from which guides can be dragged: horizontal ones from the top one,
/// vertical ones from the left one. Other actions of the canvas do not start
/// here.
class _GuideSource extends StatefulWidget {
  const _GuideSource({
    required this.controller,
    required this.vertical,
    this.origin = Offset.zero,
  });

  final EditorController controller;
  final bool vertical;

  /// Corner of the ruler on the canvas.
  final Offset origin;

  @override
  State<_GuideSource> createState() => _GuideSourceState();
}

class _GuideSourceState extends State<_GuideSource> {
  int? _pointer;
  Offset _down = Offset.zero;
  bool _started = false;

  EditorController get _controller => widget.controller;

  void _onDown(PointerDownEvent event) {
    if (_pointer != null ||
        event.buttons & kPrimaryButton == 0 ||
        !_controller.guides.canEdit) {
      return;
    }
    _pointer = event.pointer;
    _down = event.localPosition;
    _started = false;
  }

  void _onMove(PointerMoveEvent event) {
    if (event.pointer != _pointer) return;
    final guides = _controller.guides;
    final at = _controller.camera.value.toWorld(
      event.localPosition + widget.origin,
    );
    if (_started) {
      // After Escape there is nothing more to drag.
      guides.dragTo(at);
    } else if ((event.localPosition - _down).distance >= 3) {
      _started = true;
      guides.create(at, vertical: widget.vertical);
    }
  }

  void _onUp(PointerEvent event) {
    if (event.pointer != _pointer) return;
    _pointer = null;
    final guides = _controller.guides;
    final draft = guides.draft;
    guides.drop(
      keep:
          draft != null &&
          event is PointerUpEvent &&
          GuideLayer.isInside(
            draft,
            _controller.camera.value,
            _controller.snapping.viewSize,
          ),
    );
  }

  @override
  Widget build(BuildContext context) => MouseRegion(
    cursor: !_controller.guides.canEdit
        ? SystemMouseCursors.basic
        : widget.vertical
        ? SystemMouseCursors.resizeLeftRight
        : SystemMouseCursors.resizeUpDown,
    child: Listener(
      behavior: HitTestBehavior.opaque,
      onPointerDown: _onDown,
      onPointerMove: _onMove,
      onPointerUp: _onUp,
      onPointerCancel: _onUp,
    ),
  );
}

/// Distance of the marks at the zoom level [zoom].
@visibleForTesting
double rulerStep(double zoom) => switch (zoom) {
  < 0.008 => 10000,
  < 0.015 => 5000,
  < 0.04 => 2500,
  < 0.07 => 1000,
  < 0.2 => 500,
  < 0.5 => 250,
  < 1 => 100,
  <= 2 => 50,
  < 4 => 25,
  < 6 => 10,
  < 15 => 5,
  < 25 => 2,
  _ => 1,
};

class _RulerPainter extends CustomPainter {
  _RulerPainter({
    required this.camera,
    required this.theme,
    required this.origin,
    required this.selected,
    required this.visible,
  }) : super(repaint: camera);

  static const double _extent = Rulers.extent;
  static const double _corner = 12;

  /// Baseline of the numbers, the mark starts below it.
  static const double _baseline = 14;
  static const double _fade = 100;

  final ValueListenable<Camera> camera;
  final PpTheme theme;
  final Offset origin;
  final Rect? selected;
  final bool visible;

  @override
  void paint(Canvas canvas, Size size) {
    final colors = theme.colors;
    final area = Offset.zero & size;
    final edge = visible ? _extent : 0.0;
    final inner = RRect.fromRectAndRadius(
      Rect.fromLTRB(edge, edge, size.width, size.height),
      const Radius.circular(_corner),
    );
    canvas
      ..clipRect(area)
      ..drawRRect(
        inner,
        Paint()
          ..style = PaintingStyle.stroke
          ..strokeWidth = 4
          ..color = colors.backgroundQuaternary,
      )
      ..drawPath(
        Path()
          ..fillType = PathFillType.evenOdd
          ..addRect(area)
          ..addRRect(inner),
        Paint()..color = colors.backgroundPrimary,
      );
    if (!visible) return;

    final cam = camera.value;
    // Vertically it is the same, only rotated: the axis runs upwards there.
    _axis(
      canvas,
      length: size.width,
      pan: cam.pan.dx,
      zoom: cam.zoom,
      origin: origin.dx,
      selected: selected == null ? null : (selected!.left, selected!.right),
      flipped: false,
    );
    canvas
      ..save()
      ..rotate(-math.pi / 2);
    _axis(
      canvas,
      length: size.height,
      pan: cam.pan.dy,
      zoom: cam.zoom,
      origin: origin.dy,
      selected: selected == null ? null : (selected!.top, selected!.bottom),
      flipped: true,
    );
    canvas.restore();
  }

  /// Draws a ruler along the x axis. [flipped] reverses it.
  void _axis(
    Canvas canvas, {
    required double length,
    required double pan,
    required double zoom,
    required double origin,
    required (double, double)? selected,
    required bool flipped,
  }) {
    final colors = theme.colors;
    final sign = flipped ? -1.0 : 1.0;
    Rect strip(double from, double to) =>
        Rect.fromPoints(Offset(sign * from, 0), Offset(sign * to, _extent));
    double at(double world) => world * zoom + pan;

    canvas
      ..save()
      // Three pixels of room, so that there are no half numbers in the corner.
      ..clipRect(strip(_extent + 3, length));
    final step = rulerStep(zoom);
    final line = Paint()
      ..color = colors.foregroundSecondary
      ..strokeWidth = 1;
    final first = ((-pan / zoom - origin) / step).floor();
    final last = (((length - pan) / zoom - origin) / step).ceil();
    for (var i = first; i <= last; i++) {
      final x = sign * at(origin + i * step);
      canvas.drawLine(Offset(x, 17), Offset(x, 21), line);
      _number(canvas, i * step, x, colors.foregroundSecondary, 0.5);
    }

    if (selected != null) {
      final from = at(selected.$1);
      final to = at(selected.$2);
      // The other numbers fade out below those of the selection.
      void fade(double start, double end) {
        final rect = strip(start, end);
        final clear = colors.backgroundPrimary.withValues(alpha: 0);
        canvas.drawRect(
          rect,
          Paint()
            ..shader = LinearGradient(
              begin: start < end == !flipped
                  ? Alignment.centerLeft
                  : Alignment.centerRight,
              end: start < end == !flipped
                  ? Alignment.centerRight
                  : Alignment.centerLeft,
              colors: [clear, colors.backgroundPrimary],
              stops: const [0, 0.4],
            ).createShader(rect),
        );
      }

      fade(from - 0.75 * _fade, from + 0.25 * _fade);
      fade(to + 0.75 * _fade, to - 0.25 * _fade);
      canvas.drawRect(
        strip(from, to),
        Paint()..color = colors.accentTertiary.withValues(alpha: 0.3),
      );
      _number(
        canvas,
        selected.$1 - origin,
        sign * (from - Sp.xs),
        colors.accentTertiary,
        flipped ? 0 : 1,
      );
      _number(
        canvas,
        selected.$2 - origin,
        sign * (to + Sp.xs),
        colors.accentTertiary,
        flipped ? 1 : 0,
      );
    }
    canvas.restore();
  }

  /// [anchor] is the part of the width that lies before [x].
  void _number(
    Canvas canvas,
    double value,
    double x,
    Color color,
    double anchor,
  ) {
    final painter = TextPainter(
      text: TextSpan(
        text: formatNumber(value),
        style: theme.type.bodySmall.copyWith(color: color, height: 1),
      ),
      textDirection: TextDirection.ltr,
    )..layout();
    final ascent = painter.computeDistanceToActualBaseline(
      TextBaseline.alphabetic,
    );
    painter
      ..paint(canvas, Offset(x - painter.width * anchor, _baseline - ascent))
      ..dispose();
  }

  @override
  bool shouldRepaint(_RulerPainter oldDelegate) =>
      oldDelegate.camera != camera ||
      oldDelegate.theme.colors != theme.colors ||
      oldDelegate.origin != origin ||
      oldDelegate.selected != selected ||
      oldDelegate.visible != visible;
}
