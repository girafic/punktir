import 'dart:math' as math;

import 'package:flutter/widgets.dart';

import '../editor/editor_controller.dart';
import '../render/camera.dart';

/// Scrollbars at the edge of the canvas, after Penpot's
/// `viewport/scroll_bars.cljs`. They appear as soon as something lies outside
/// the visible part.
class CanvasScrollbars extends StatelessWidget {
  const CanvasScrollbars({super.key, required this.controller});

  final EditorController controller;

  @override
  Widget build(BuildContext context) => LayoutBuilder(
    builder: (context, constraints) => ValueListenableBuilder<Camera>(
      valueListenable: controller.camera,
      builder: (context, camera, _) {
        final content = controller.contentBounds;
        if (content.isEmpty) return const SizedBox.shrink();
        final view = constraints.biggest;
        final from = camera.toScreen(content.topLeft);
        final to = camera.toScreen(content.bottomRight);
        final x = ScrollThumb.of(from.dx, to.dx, view.width);
        final y = ScrollThumb.of(from.dy, to.dy, view.height);
        return Stack(
          children: [
            if (x != null)
              Positioned(
                left: x.start,
                bottom: 3,
                width: x.length,
                height: _Thumb.thickness,
                child: _Thumb(
                  axis: Axis.horizontal,
                  onDrag: (delta) => controller.camera.value = controller
                      .camera
                      .value
                      .panned(Offset(-delta * x.factor, 0)),
                ),
              ),
            if (y != null)
              Positioned(
                top: y.start,
                right: 3,
                height: y.length,
                width: _Thumb.thickness,
                child: _Thumb(
                  axis: Axis.vertical,
                  onDrag: (delta) => controller.camera.value = controller
                      .camera
                      .value
                      .panned(Offset(0, -delta * y.factor)),
                ),
              ),
          ],
        );
      },
    ),
  );
}

/// Position of a scrollbar in screen points.
@immutable
class ScrollThumb {
  const ScrollThumb(this.start, this.length, this.factor);

  final double start;
  final double length;

  /// The visible part moves by this much per point that the bar is dragged.
  final double factor;

  static const double _end = 14;
  static const double _least = 100;

  /// The ruler lies in front of the bars.
  static const double _lead = 26;

  /// Bar for content from [from] to [to] in a visible part of the length
  /// [view]. `null` if everything can be seen.
  static ScrollThumb? of(double from, double to, double view) {
    final track = view - _end;
    final content = to - from;
    if (track <= _lead + _least || content <= 0) return null;
    final before = math.max(0.0, -from) * track / content;
    final after = math.max(0.0, to - track) * track / content;
    if (before == 0 && after == 0) return null;
    final length = math.max(_least, track - after - before);
    final start = math.min(math.max(before, _lead), track - length);
    final whole = math.max(to, track) - math.min(from, 0);
    return ScrollThumb(start, length, whole / track);
  }
}

class _Thumb extends StatelessWidget {
  const _Thumb({required this.axis, required this.onDrag});

  static const double thickness = 7;

  final Axis axis;
  final ValueChanged<double> onDrag;

  @override
  Widget build(BuildContext context) {
    final horizontal = axis == Axis.horizontal;
    return GestureDetector(
      behavior: HitTestBehavior.opaque,
      onHorizontalDragUpdate: horizontal
          ? (details) => onDrag(details.delta.dx)
          : null,
      onVerticalDragUpdate: horizontal
          ? null
          : (details) => onDrag(details.delta.dy),
      child: DecoratedBox(
        decoration: BoxDecoration(
          color: const Color(0x66000000),
          borderRadius: BorderRadius.circular(3),
          border: Border.all(color: const Color(0x26FFFFFF), width: 0.5),
        ),
      ),
    );
  }
}
