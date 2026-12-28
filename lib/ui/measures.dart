import 'dart:ui' as ui;

import 'package:flutter/foundation.dart';
import 'package:flutter/widgets.dart';

import '../editor/expression.dart';
import '../format/json_utils.dart';
import '../model/document.dart';
import '../render/camera.dart';
import 'overlay_painter.dart';
import 'theme.dart';

/// Distances between the edges of two elements on one axis,
/// `calculate-distance-lines` in Penpot.
List<(double, double)> distanceLines(
  double fromStart,
  double fromEnd,
  double toStart,
  double toEnd,
) {
  final ss = toStart - fromStart;
  final se = toEnd - fromStart;
  final es = toStart - fromEnd;
  final ee = toEnd - fromEnd;
  return [
    if (ss < 0 && se > 0 || ss > 0 && ee < 0 || ss < 0 && ss > se)
      (fromStart, fromStart + ss),
    if (se < 0 && ss <= se) (fromStart, fromStart + se),
    if (es > 0 && es <= ee) (fromEnd, fromEnd + es),
    if (ee > 0 && es < 0 || ee < 0 && ss > 0 || ee > 0 && ee < es)
      (fromEnd, fromEnd + ee),
  ];
}

/// Distances of the selection to the element under the pointer, otherwise to
/// its board. After `measurements.cljs` in Penpot.
class MeasurePainter extends CustomPainter {
  MeasurePainter({
    required this.page,
    required this.selection,
    required this.camera,
    required this.state,
    required this.theme,
  }) : super(repaint: Listenable.merge([camera, state]));

  final PenpotPage page;
  final Set<String> selection;
  final ValueListenable<Camera> camera;
  final ViewportUiState state;
  final PpTheme theme;

  static const Size _pill = Size(50, 16);

  Color get _color => theme.colors.accentQuaternary;

  @override
  void paint(Canvas canvas, Size size) {
    final shapes = [for (final id in selection) ?page[id]];
    if (!state.measures || shapes.isEmpty) return;
    canvas.clipRect(Offset.zero & size);
    final cam = camera.value;
    final own = shapes
        .map((shape) => shape.bounds)
        .reduce((a, b) => a.expandToInclude(b));
    final target = page[state.measured ?? ''];
    final frames = {for (final shape in shapes) shape.json['frameId']};
    final frame = frames.length == 1 && frames.single != kRootId
        ? page['${frames.single}']
        : null;

    _guides(canvas, size, _onScreen(own, cam));
    _size(canvas, own, cam);
    if (target ?? frame case final other?) {
      final bounds = other.bounds;
      canvas.drawRect(
        _onScreen(bounds, cam),
        Paint()
          ..style = PaintingStyle.stroke
          ..color = _color,
      );
      if (target != null) _size(canvas, bounds, cam);
      _distances(canvas, size, cam, from: bounds, to: own);
    }
    // When dragging a copy, the way from the original counts too.
    if (state.copiedFrom case final origin?) {
      _distances(canvas, size, cam, from: origin, to: own);
    }
  }

  static Rect _onScreen(Rect rect, Camera cam) => Rect.fromPoints(
    cam.toScreen(rect.topLeft),
    cam.toScreen(rect.bottomRight),
  );

  /// Dashed lines along the edges, across the whole canvas.
  void _guides(Canvas canvas, Size view, Rect rect) {
    final paint = Paint()..color = theme.colors.accentTertiary;
    void dashed(Offset from, Offset step, double length) {
      final points = <Offset>[
        for (var at = 0.0; at < length; at += 10) ...[
          from + step * at,
          from + step * (at + 5),
        ],
      ];
      canvas.drawPoints(ui.PointMode.lines, points, paint);
    }

    for (final y in [rect.top, rect.bottom]) {
      dashed(Offset(0, y), const Offset(1, 0), view.width);
    }
    for (final x in [rect.left, rect.right]) {
      dashed(Offset(x, 0), const Offset(0, 1), view.height);
    }
  }

  TextPainter _label(String text, Color color) => TextPainter(
    text: TextSpan(
      text: text,
      style: theme.type.bodySmall.copyWith(
        color: color,
        fontSize: 11,
        height: 1,
      ),
    ),
    textDirection: TextDirection.ltr,
  )..layout();

  /// Width and height, at the bottom in the middle of the element.
  void _size(Canvas canvas, Rect rect, Camera cam) {
    final text = '${formatNumber(rect.width)} x ${formatNumber(rect.height)}';
    final at = _onScreen(rect, cam);
    final width = text.length <= 9 ? 50.0 : 75.0;
    final box = Rect.fromLTWH(
      at.center.dx - width / 2,
      at.bottom - 16,
      width,
      16,
    );
    canvas.drawRect(
      box,
      Paint()..color = theme.colors.staticWhite.withValues(alpha: 0.7),
    );
    final label = _label(text, theme.colors.staticBlack);
    label
      ..paint(canvas, box.center - Offset(label.width / 2, label.height / 2))
      ..dispose();
  }

  void _distances(
    Canvas canvas,
    Size view,
    Camera cam, {
    required Rect from,
    required Rect to,
  }) {
    final holds =
        from.left <= to.left &&
        from.top <= to.top &&
        from.right >= to.right &&
        from.bottom >= to.bottom;
    final middle = holds ? to.center : from.center;
    final lines = [
      for (final (start, end) in distanceLines(
        from.top,
        from.bottom,
        to.top,
        to.bottom,
      ))
        (Offset(middle.dx, start), Offset(middle.dx, end)),
      for (final (start, end) in distanceLines(
        from.left,
        from.right,
        to.left,
        to.right,
      ))
        (Offset(start, middle.dy), Offset(end, middle.dy)),
    ];
    for (final (start, end) in lines) {
      final distance = (end - start).distance;
      if (distance < 1e-3) continue;
      final a = cam.toScreen(start);
      final b = cam.toScreen(end);
      canvas.drawLine(a, b, Paint()..color = _color);
      var box = Rect.fromCenter(
        center: (a + b) / 2,
        width: _pill.width,
        height: _pill.height,
      );
      // At the edge, the tag slides back into view.
      box = box.shift(
        Offset(
          _into(box.left, box.right, view.width),
          _into(box.top, box.bottom, view.height),
        ),
      );
      canvas.drawRRect(
        RRect.fromRectAndRadius(box, const Radius.circular(2)),
        Paint()..color = _color,
      );
      final label = _label(
        '${formatNumber(distance)}px',
        theme.colors.staticWhite,
      );
      label
        ..paint(canvas, box.center - Offset(label.width / 2, label.height / 2))
        ..dispose();
    }
  }

  static double _into(double low, double high, double limit) =>
      low < 0 ? -low : (high > limit ? limit - high : 0);

  @override
  bool shouldRepaint(MeasurePainter oldDelegate) =>
      !identical(page, oldDelegate.page) ||
      !setEquals(selection, oldDelegate.selection) ||
      !identical(theme.colors, oldDelegate.theme.colors);
}
