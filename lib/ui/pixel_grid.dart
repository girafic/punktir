import 'package:flutter/foundation.dart';
import 'package:flutter/widgets.dart';

import '../format/json_utils.dart';
import '../model/document.dart';
import '../render/camera.dart';
import 'theme.dart';

/// Grid of whole units above the canvas, like `pixel-grid*` in Penpot.
class PixelGridPainter extends CustomPainter {
  PixelGridPainter({required this.camera, required this.color})
    : super(repaint: camera);

  /// Below that, the lines would be too close together.
  static const double minZoom = 8;

  /// Color and opacity are in the page if someone has changed them.
  static double opacityOf(PenpotPage page) =>
      doubleOr(page.meta['pixelGridOpacity'], 0.2);

  static String hexOf(PenpotPage page) =>
      page.meta['pixelGridColor'] as String? ?? '#0E9BE9';

  static Color colorOf(PenpotPage page, PpColors colors) =>
      (parseHexColor(hexOf(page)) ?? colors.accentInfo).withValues(
        alpha: opacityOf(page),
      );

  /// Penpot tiles a pattern that cuts off half of every line. What remains is
  /// half a point to the right of and below the edge.
  static const double _width = 0.5;

  final ValueListenable<Camera> camera;
  final Color color;

  @override
  void paint(Canvas canvas, Size size) {
    final camera = this.camera.value;
    if (camera.zoom < minZoom) return;
    final world = camera.rectToWorld(Offset.zero & size);
    // One path for everything, so that crossings do not get darker.
    final path = Path();
    for (var x = world.left.ceilToDouble(); x <= world.right; x++) {
      final at = camera.toScreen(Offset(x, 0)).dx + _width / 2;
      path
        ..moveTo(at, 0)
        ..lineTo(at, size.height);
    }
    for (var y = world.top.ceilToDouble(); y <= world.bottom; y++) {
      final at = camera.toScreen(Offset(0, y)).dy + _width / 2;
      path
        ..moveTo(0, at)
        ..lineTo(size.width, at);
    }
    canvas.drawPath(
      path,
      Paint()
        ..style = PaintingStyle.stroke
        ..strokeWidth = _width
        ..color = color,
    );
  }

  @override
  bool shouldRepaint(PixelGridPainter old) =>
      old.color != color || old.camera != camera;
}
