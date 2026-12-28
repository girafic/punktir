import 'dart:math' as math;
import 'dart:ui';

/// Visible part of the page: `screen = page · zoom + pan`.
class Camera {
  const Camera({this.pan = Offset.zero, this.zoom = 1});

  /// Limits as in Penpot (`zoom.cljs`).
  static const double minZoom = 0.01;
  static const double maxZoom = 200;

  final Offset pan;
  final double zoom;

  Offset toWorld(Offset screen) => (screen - pan) / zoom;
  Offset toScreen(Offset world) => world * zoom + pan;

  Rect rectToWorld(Rect screen) =>
      Rect.fromPoints(toWorld(screen.topLeft), toWorld(screen.bottomRight));

  Camera panned(Offset delta) => Camera(pan: pan + delta, zoom: zoom);

  /// Zooms so that the point below [focus] stays in place.
  Camera zoomedAt(Offset focus, double factor) {
    final next = (zoom * factor).clamp(minZoom, maxZoom);
    return Camera(pan: focus - toWorld(focus) * next, zoom: next);
  }

  static Camera fit(Rect world, Size viewport, {double padding = 48}) {
    if (world.isEmpty || viewport.isEmpty) return const Camera();
    final zoom = math
        .min(
          (viewport.width - 2 * padding) / world.width,
          (viewport.height - 2 * padding) / world.height,
        )
        .clamp(minZoom, maxZoom);
    return Camera(
      zoom: zoom,
      pan: viewport.center(Offset.zero) - world.center * zoom,
    );
  }
}
