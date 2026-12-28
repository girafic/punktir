import 'dart:math' as math;
import 'dart:ui';

import '../format/json_utils.dart';
import '../l10n/l10n.dart';
import '../model/document.dart';
import '../model/paint_source.dart';
import '../model/shape.dart';
import 'editor_controller.dart';
import 'layout_edit.dart';
import 'paint_edit.dart';
import 'resize.dart';

/// Crop the image of a fill. The image itself stays whole: the file only says
/// where it lies in relation to the shape (`transform` in `fillImage`).
///
/// Calculations use the system of the shape before its rotation.
class ImageCropper {
  ImageCropper(this._editor);

  final EditorController _editor;

  String? _shapeId;
  int _index = 0;

  /// Frame and image at the start of dragging.
  (Rect frame, Rect image)? _start;

  /// Position of the topmost image fill, `null` without one.
  static int? indexIn(Shape shape) {
    if (shape.type == ShapeType.text) return null;
    final index = shape.rawFills.indexWhere(
      (fill) => PaintSource.parse(fill, 'fill')?.image?.size?.isEmpty == false,
    );
    return index < 0 ? null : index;
  }

  static bool canCrop(Shape shape) => !shape.blocked && indexIn(shape) != null;

  /// Shape whose image is being cropped.
  Shape? get shape {
    final shape = _shapeId == null ? null : _editor.page?[_shapeId!];
    return shape == null || _imageOf(shape) == null ? null : shape;
  }

  bool get isActive => shape != null;

  ImageRef? _imageOf(Shape shape) {
    final fill = shape.rawFills.elementAtOrNull(_index);
    return fill == null ? null : PaintSource.parse(fill, 'fill')?.image;
  }

  /// The whole image, including what lies outside the shape.
  ({String id, Rect rect})? get image {
    final shape = this.shape;
    final image = shape == null ? null : _imageOf(shape);
    return image == null
        ? null
        : (id: image.id, rect: _placed(image, shape!.selrect));
  }

  /// When cropping, an image always keeps its aspect ratio. Penpot's new
  /// renderer does not distort any image any more anyway.
  static Rect _placed(ImageRef image, Rect box) =>
      ImageRef.cover(image.targetIn(box), image.size!);

  void start(String id) {
    final shape = _editor.page?[id];
    final index = shape == null ? null : indexIn(shape);
    if (index == null || shape!.blocked) return;
    _editor
      ..stopTextEditing()
      ..paths.stop();
    _shapeId = id;
    _index = index;
    _editor
      ..select([id])
      ..refresh();
  }

  void stop() {
    if (_shapeId == null) return;
    _shapeId = null;
    _start = null;
    _editor.refresh();
  }

  /// Whether part of the image is currently missing or shifted.
  static bool isCropped(Shape shape) {
    final index = indexIn(shape);
    return index != null &&
        PaintSource.parse(shape.rawFills[index], 'fill')!.image!.crop != null;
  }

  /// The image fills [shape] from its center again.
  void reset(Shape shape) {
    final index = indexIn(shape);
    if (index == null) return;
    _editor.apply(tr('Reset crop'), {
      shape.id: patchPaint(shape, PaintKind.fill, index, (fill) {
        final image = {...asJson(fill['fillImage'])!}..remove('transform');
        return {...fill, 'fillImage': image};
      }),
    });
  }

  // --- Dragging -------------------------------------------------------------

  void begin() {
    final shape = this.shape;
    final image = this.image;
    if (shape == null || image == null) return;
    _start = (shape.selrect, image.rect);
    _editor.beginInteraction();
  }

  void commit() {
    _start = null;
    _editor.commitInteraction(tr('Crop image'));
  }

  /// Offset on the page, converted into the system of the shape.
  Offset _local(Offset delta) => shape!.inverseMatrix.applyLinear(delta);

  /// Moves the image underneath the frame. This does not create gaps.
  void pan(Offset delta) {
    if (_start == null || shape == null) return;
    final (frame, image) = _start!;
    _show(frame, _panned(frame, image, _local(delta)));
  }

  static Rect _panned(Rect frame, Rect image, Offset by) {
    double held(double wanted, double low, double high) =>
        math.max(low, math.min(high, wanted));
    return image.translate(
      held(by.dx, frame.right - image.right, frame.left - image.left),
      held(by.dy, frame.bottom - image.bottom, frame.top - image.top),
    );
  }

  /// Drags the frame. The image stays in place, and the frame does not get
  /// larger than the image.
  void dragFrame(ResizeHandle handle, Offset delta, {bool keepRatio = false}) {
    final start = _start;
    final shape = this.shape;
    if (start == null || shape == null) return;
    final (frame, image) = start;
    final wanted = SelectionFrame(frame, shape.matrix).dragged(
      handle,
      delta,
      keepRatio: keepRatio,
      onPixels: _editor.snapping.onPixels,
    );
    if (keepRatio) {
      if (image.inflate(0.5).expandToInclude(wanted) == image.inflate(0.5)) {
        _show(wanted, image);
      }
      return;
    }
    _show(
      Rect.fromLTRB(
        handle.dx < 0 ? math.max(wanted.left, image.left) : wanted.left,
        handle.dy < 0 ? math.max(wanted.top, image.top) : wanted.top,
        handle.dx > 0 ? math.min(wanted.right, image.right) : wanted.right,
        handle.dy > 0 ? math.min(wanted.bottom, image.bottom) : wanted.bottom,
      ),
      image,
    );
  }

  /// Drags a corner of the image, the opposite corner stays in place. It does
  /// not get smaller than the frame.
  void scale(ResizeHandle corner, Offset delta) {
    final start = _start;
    if (start == null || shape == null || !corner.isCorner) return;
    final (frame, image) = start;
    final by = _local(delta);
    // Along the diagonal, where the corner follows the pointer best.
    final diagonal = Offset(image.width * corner.dx, image.height * corner.dy);
    final along =
        (by.dx * diagonal.dx + by.dy * diagonal.dy) / diagonal.distanceSquared;
    final anchorX = corner.dx > 0 ? image.left : image.right;
    final anchorY = corner.dy > 0 ? image.top : image.bottom;
    final needed = math.max(
      (corner.dx > 0 ? frame.right - anchorX : anchorX - frame.left) /
          image.width,
      (corner.dy > 0 ? frame.bottom - anchorY : anchorY - frame.top) /
          image.height,
    );
    final factor = math.max(1 + along, needed);
    final width = image.width * factor;
    final height = image.height * factor;
    _show(
      frame,
      Rect.fromLTWH(
        corner.dx > 0 ? anchorX : anchorX - width,
        corner.dy > 0 ? anchorY : anchorY - height,
        width,
        height,
      ),
    );
  }

  /// Arrow keys move the image.
  void nudge(Offset delta) {
    final frame = shape?.selrect;
    final image = this.image?.rect;
    if (frame == null || image == null) return;
    final next = _panned(frame, image, _local(delta));
    if (next == image) return;
    _editor.replacePage(
      tr('Crop image'),
      (page) => _on(page, frame, next),
      mergeKey: 'crop/$_shapeId',
    );
  }

  void _show(Rect frame, Rect image) =>
      _editor.preview((base) => _on(base, frame, image));

  /// Page with the shape in [frame] and the image in [image].
  PenpotPage _on(PenpotPage base, Rect frame, Rect image) {
    final id = _shapeId!;
    final shape = base[id]!;
    final before = SelectionFrame(shape.selrect, shape.matrix);
    final changed = frame == shape.selrect
        ? {id: shape}
        : finishResize(
            base,
            resizeShapes(
              base,
              [shape],
              before: before.corners,
              after: before.cornersFor(frame),
            ),
            [shape],
          );
    return base.withShapes({
      ...changed,
      id: patchPaint(
        changed[id]!,
        PaintKind.fill,
        _index,
        (fill) => _placedFill(fill, frame, image),
      ),
    });
  }

  static Json _placedFill(Json fill, Rect frame, Rect image) {
    final reference = {...asJson(fill['fillImage'])!, 'keepAspectRatio': true}
      ..remove('transform');
    // If it lies like that anyway, no value is needed.
    final plain = ImageRef.cover(frame, ImageRef.parse(reference)!.size!);
    final same = [
      plain.left - image.left,
      plain.top - image.top,
      plain.width - image.width,
      plain.height - image.height,
    ].every((difference) => difference.abs() < 0.01);
    return {
      ...fill,
      'fillImage': {
        ...reference,
        if (!same)
          'transform': {
            'x': (image.left - frame.left) / frame.width,
            'y': (image.top - frame.top) / frame.height,
            'width': image.width / frame.width,
            'height': image.height / frame.height,
          },
      },
    };
  }
}
