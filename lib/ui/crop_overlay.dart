import 'package:flutter/foundation.dart';
import 'package:flutter/widgets.dart';

import '../editor/editor_controller.dart';
import '../editor/resize.dart';
import '../model/matrix2d.dart';
import '../model/shape.dart';
import '../render/camera.dart';
import 'overlay_painter.dart';
import 'theme.dart';

/// What the pointer hits when cropping.
sealed class CropHit {
  const CropHit();
}

/// Edge or corner of the crop area.
class CropFrameHit extends CropHit {
  const CropFrameHit(this.handle);

  final ResizeHandle handle;
}

/// Corner of the whole image.
class CropCornerHit extends CropHit {
  const CropCornerHit(this.handle);

  final ResizeHandle handle;
}

/// The image itself, outside the crop area too.
class CropImageHit extends CropHit {
  const CropImageHit();
}

/// When cropping: the whole image, dimmed where it lies outside the crop area,
/// with handles for both.
class CropOverlay extends StatelessWidget {
  const CropOverlay({super.key, required this.controller});

  final EditorController controller;

  static const List<ResizeHandle> _corners = [
    ResizeHandle.topLeft,
    ResizeHandle.topRight,
    ResizeHandle.bottomRight,
    ResizeHandle.bottomLeft,
  ];

  /// Corners of the image with a handle of their own. If the crop area lies on
  /// one, its handle counts.
  static Iterable<(ResizeHandle, Offset)> _imageCorners(
    SelectionFrame image,
    SelectionFrame frame,
    Camera camera,
  ) sync* {
    final own = [for (final p in frame.corners) camera.toScreen(p)];
    for (final (index, point) in image.corners.indexed) {
      final at = camera.toScreen(point);
      if (own.every((corner) => (corner - at).distance > 14)) {
        yield (_corners[index], at);
      }
    }
  }

  static CropHit? hitAt(
    EditorController controller,
    Offset position, {
    required double reach,
  }) {
    final shape = controller.crop.shape;
    final image = controller.crop.image;
    if (shape == null || image == null) return null;
    final camera = controller.camera.value;
    final frame = SelectionFrame(shape.selrect, shape.matrix);
    final whole = SelectionFrame(image.rect, shape.matrix);
    final handle = OverlayPainter.handleAt(frame, camera, position, reach);
    if (handle != null) return CropFrameHit(handle);
    for (final (corner, at) in _imageCorners(whole, frame, camera)) {
      if ((at - position).distance <= reach * 1.3) return CropCornerHit(corner);
    }
    final local = shape.inverseMatrix.apply(camera.toWorld(position));
    return image.rect.contains(local) ? const CropImageHit() : null;
  }

  @override
  Widget build(BuildContext context) {
    final shape = controller.crop.shape;
    final image = controller.crop.image;
    final document = controller.document;
    if (shape == null || image == null || document == null) {
      return const SizedBox.shrink();
    }
    final bytes = document.entries[document.mediaToObject[image.id]];
    return IgnorePointer(
      child: Stack(
        fit: StackFit.expand,
        children: [
          if (bytes != null)
            Positioned(
              left: 0,
              top: 0,
              child: ValueListenableBuilder(
                valueListenable: controller.camera,
                builder: (context, camera, child) => Transform(
                  transform: Matrix4.fromFloat64List(
                    _screen(shape, camera, image.rect.topLeft).toMatrix4(),
                  ),
                  child: child,
                ),
                child: Opacity(
                  opacity: 0.4,
                  child: ClipPath(
                    clipper: _Outside(shape.selrect.shift(-image.rect.topLeft)),
                    child: Image.memory(
                      bytes,
                      width: image.rect.width,
                      height: image.rect.height,
                      fit: BoxFit.fill,
                      gaplessPlayback: true,
                    ),
                  ),
                ),
              ),
            ),
          CustomPaint(
            painter: _CropPainter(
              frame: SelectionFrame(shape.selrect, shape.matrix),
              image: SelectionFrame(image.rect, shape.matrix),
              camera: controller.camera,
              theme: PpTheme.of(context),
            ),
          ),
        ],
      ),
    );
  }

  static Matrix2D _screen(Shape shape, Camera camera, Offset origin) =>
      Matrix2D(camera.zoom, 0, 0, camera.zoom, camera.pan.dx, camera.pan.dy)
          .multiply(shape.matrix)
          .multiply(Matrix2D(1, 0, 0, 1, origin.dx, origin.dy));
}

/// Everything except [hole].
class _Outside extends CustomClipper<Path> {
  const _Outside(this.hole);

  final Rect hole;

  @override
  Path getClip(Size size) => Path()
    ..fillType = PathFillType.evenOdd
    ..addRect(Offset.zero & size)
    ..addRect(hole.intersect(Offset.zero & size));

  @override
  bool shouldReclip(_Outside oldClipper) => oldClipper.hole != hole;
}

class _CropPainter extends CustomPainter {
  _CropPainter({
    required this.frame,
    required this.image,
    required this.camera,
    required this.theme,
  }) : super(repaint: camera);

  final SelectionFrame frame;
  final SelectionFrame image;
  final ValueListenable<Camera> camera;
  final PpTheme theme;

  @override
  void paint(Canvas canvas, Size size) {
    canvas.clipRect(Offset.zero & size);
    final cam = camera.value;
    final colors = theme.colors;
    final accent = colors.accentTertiary;
    Paint line(double width, Color color) => Paint()
      ..style = PaintingStyle.stroke
      ..strokeWidth = width
      ..color = color;

    canvas.drawPath(
      Path()
        ..addPolygon([for (final p in image.corners) cam.toScreen(p)], true),
      line(1, accent.withValues(alpha: 0.6)),
    );
    final corners = [for (final p in frame.corners) cam.toScreen(p)];
    // Thirds help with alignment.
    final [tl, tr, br, bl] = corners;
    for (final t in const [1 / 3, 2 / 3]) {
      canvas
        ..drawLine(
          Offset.lerp(tl, tr, t)!,
          Offset.lerp(bl, br, t)!,
          line(1, colors.staticWhite.withValues(alpha: 0.35)),
        )
        ..drawLine(
          Offset.lerp(tl, bl, t)!,
          Offset.lerp(tr, br, t)!,
          line(1, colors.staticWhite.withValues(alpha: 0.35)),
        );
    }
    canvas.drawPath(Path()..addPolygon(corners, true), line(1, accent));

    for (final (_, at) in CropOverlay._imageCorners(image, frame, cam)) {
      canvas
        ..drawCircle(at, 4, Paint()..color = colors.staticWhite)
        ..drawCircle(at, 4, line(1, accent));
    }
    // Angles at the corners, bars at the edges.
    for (var i = 0; i < 4; i++) {
      final at = corners[i];
      final next = corners[(i + 1) % 4];
      final before = corners[(i + 3) % 4];
      Offset toward(Offset to, double length) {
        final way = to - at;
        return way.distance < 1e-3
            ? at
            : at + way / way.distance * length.clamp(0, way.distance / 3);
      }

      final angle = Path()
        ..moveTo(toward(before, 16).dx, toward(before, 16).dy)
        ..lineTo(at.dx, at.dy)
        ..lineTo(toward(next, 16).dx, toward(next, 16).dy);
      final middle = Offset.lerp(at, next, 0.5)!;
      final way = next - at;
      final bar = Path();
      if (way.distance > 72) {
        final half = way / way.distance * 10;
        bar
          ..moveTo((middle - half).dx, (middle - half).dy)
          ..lineTo((middle + half).dx, (middle + half).dy);
      }
      for (final path in [angle, bar]) {
        canvas
          ..drawPath(path, line(5, accent))
          ..drawPath(path, line(3, colors.staticWhite));
      }
    }
  }

  @override
  bool shouldRepaint(_CropPainter oldDelegate) => true;
}
