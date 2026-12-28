import 'dart:math' as math;
import 'dart:ui';

import '../model/document.dart';
import '../model/matrix2d.dart';
import '../model/paint_source.dart';
import '../model/shape.dart';
import '../model/svg_paint.dart';
import 'glyph_layout.dart';
import 'image_store.dart';
import 'paints.dart';
import 'piece_cache.dart';
import 'shape_geometry.dart';
import 'side_strokes.dart';
import 'svg_markup.dart';
import 'text_layout.dart';

/// Part of a shape that can be drawn on its own.
enum ShapePart {
  all,

  /// Without opacity and blend mode.
  content,
  dropShadows,
  innerShadows,

  /// The characters of a text without a font file, emoji for example.
  textGaps,

  /// The blurred background, see [ShapePainter.paintBackdropOf].
  backdrop,
}

/// Layer that is being drawn into: everything the background blur sees.
/// [replay] draws it once more from the beginning.
typedef _Layer = ({
  void Function(ShapePainter painter, Canvas canvas) replay,
  bool isGround,
});

/// Draws a subtree in page coordinates.
///
/// Order and semantics follow Penpot's SVG renderer (`app.main.ui.shapes.*`),
/// gradients follow `render-wasm`.
class ShapePainter {
  ShapePainter(
    this.page,
    this.images, {
    this.skipId,
    this.below = const [],
    this.ground,
    this.cache,
  }) : usedImages = {},
       _bounds = cache?.bounds ?? {},
       _skipped = {
         if (skipId != null) ...{
           skipId,
           for (final ancestor in page.ancestorsOf(skipId)) ancestor.id,
         },
       },
       _stopAt = null,
       _within = null,
       _level = 0;

  /// Draws for [front] what lies behind [_stopAt], as far as it touches
  /// [_within].
  ShapePainter._behind(ShapePainter front, this._stopAt, this._within)
    : page = front.page,
      images = front.images,
      skipId = front.skipId,
      usedImages = front.usedImages,
      cache = front.cache,
      _bounds = front._bounds,
      _skipped = front._skipped,
      below = const [],
      ground = front.ground,
      _level = front._level + 1;

  /// For the picture of a part, see [PieceCache].
  ShapePainter._piece(ShapePainter whole)
    : page = whole.page,
      images = whole.images,
      skipId = null,
      usedImages = {},
      cache = whole.cache,
      _bounds = whole._bounds,
      _skipped = const {},
      below = const [],
      ground = whole.ground,
      _stopAt = null,
      _within = null,
      _level = 0;

  final PenpotPage page;
  final ImageStore images;

  /// This shape is left out.
  final String? skipId;

  /// Shapes already drawn that lie below the next one, from back to front. Only
  /// the background blur needs them.
  final List<Shape> below;

  /// Color with which the drawing surface is filled.
  final Color? ground;

  /// What was drawn before and has not changed.
  final PieceCache? cache;

  /// Media IDs that were requested while drawing.
  final Set<String> usedImages;

  final Map<String, Rect> _bounds;

  /// [skipId] and everything it is in.
  final Set<String> _skipped;

  // --- Visible extent ----------------------------------------------------

  /// Everything the shape can color: stroke, shadows, blur and children.
  Rect visualBounds(Shape shape) => _bounds[shape.id] ??= _computeBounds(shape);

  Rect _computeBounds(Shape shape) {
    var rect = shape.bounds;
    if (shape.type == ShapeType.text) {
      rect = rect.inflate(shape.text.maxFontSize);
    }
    final paintsChildren =
        shape.type == ShapeType.group ||
        (shape.type == ShapeType.frame && !shape.clipsContent);
    if (paintsChildren) {
      for (final id in shape.children) {
        final child = page[id];
        if (child != null && !child.hidden) {
          rect = rect.expandToInclude(visualBounds(child));
        }
      }
    }
    var grow = 0.0;
    for (final stroke in shape.strokes) {
      // Sharp corners stick out up to the miter limit (4). Arrowheads are up to
      // 8.5 times as wide as the line.
      final reach = shape.isPathLike
          ? stroke.width * (stroke.hasMarkers ? 4.5 : 2)
          : stroke.outset * (shape.type == ShapeType.text ? 4 : 1.5);
      if (reach > grow) grow = reach;
    }
    var shadow = 0.0;
    for (final s in shape.shadows) {
      if (!s.inner && s.reach > shadow) shadow = s.reach;
    }
    return rect.inflate(grow + shadow + shape.layerBlur * 3 + 1);
  }

  /// Area for the export: what is really colored, without a reserve. As in
  /// Penpot, text that sticks out of its box only counts with [overflow].
  static Rect boundsForExport(
    PenpotPage page,
    Shape shape, {
    bool overflow = false,
  }) {
    var rect = shape.bounds;
    if (shape.type == ShapeType.group ||
        (shape.type == ShapeType.frame && !shape.clipsContent)) {
      for (final id in shape.children) {
        final child = page[id];
        if (child != null && !child.hidden) {
          rect = rect.expandToInclude(
            boundsForExport(page, child, overflow: overflow),
          );
        }
      }
    }
    var outset = 0.0;
    final path = shape.pathData;
    var tips = rect;
    for (final stroke in shape.strokes) {
      // On open paths the stroke is always centered.
      final reach = path != null && path.isOpen
          ? stroke.width / 2
          : stroke.outset;
      if (reach > outset) outset = reach;
      if (stroke.hasMarkers) outset = math.max(outset, stroke.width * 4.5);
      if (path != null) tips = tips.expandToInclude(path.cornersReach(reach));
    }
    rect = rect.inflate(outset).expandToInclude(tips);
    if (shape.type == ShapeType.text) {
      void include(Rect box) => rect = rect.expandToInclude(
        Shape.boundsOf(
          Shape.cornersOf(box.shift(shape.selrect.topLeft), shape.matrix),
        ),
      );
      // The bullets of a list are in front of the text box.
      for (final marker in TextLayout.markersOf(shape)) {
        include(marker.rect);
      }
      if (overflow) {
        // Slanted and decorated characters stick out of their line.
        include(
          TextLayout.build(
            shape,
          ).extent.inflate(shape.text.maxFontSize / 4 + outset),
        );
      }
    }
    var all = rect;
    for (final shadow in shape.shadows) {
      if (shadow.inner) continue;
      all = all.expandToInclude(
        rect.shift(shadow.offset).inflate(shadow.blur * 1.5 + shadow.spread),
      );
    }
    return all.inflate(shape.layerBlur * 2);
  }

  // --- Drawing ------------------------------------------------------------

  void paint(Canvas canvas, Shape shape) => _paintRoot(canvas, below, shape);

  void _paintRoot(Canvas canvas, Iterable<Shape> below, Shape shape) {
    final roots = [...below, shape];
    _inLayer(
      (painter, canvas) {
        for (final (i, root) in roots.indexed) {
          painter._paintRoot(canvas, roots.take(i), root);
        }
      },
      () => _paint(canvas, shape),
      isGround: true,
    );
  }

  void _paint(Canvas canvas, Shape shape) {
    if (!_isFlat) {
      if (shape.id == _stopAt) _stopped = true;
      if (_stopped) return;
    }
    if (shape.hidden || shape.id == skipId) return;
    if (_within case final area? when !visualBounds(shape).overlaps(area)) {
      return;
    }
    if (_pieceOf(shape) case final piece?) {
      usedImages.addAll(piece.images);
      piece.draw(canvas);
      return;
    }
    _paintAnew(canvas, shape);
  }

  Piece? _pieceOf(Shape shape) =>
      _isFlat || _wanted != null || _skipped.contains(shape.id)
      ? null
      : cache?.of(shape, page, () {
          final recorder = PictureRecorder();
          final painter = ShapePainter._piece(this)
            .._paintAnew(Canvas(recorder), shape);
          return Piece(recorder.endRecording(), painter.usedImages);
        });

  void _paintAnew(Canvas canvas, Shape shape) {
    // Before the own layer: opacity and blend mode do not apply to it.
    _paintBackdrop(canvas, shape);
    final blur = shape.layerBlur;
    final plain = shape.blendMode == BlendMode.srcOver && blur == 0;
    final folded = plain && _canFoldOpacity(shape);
    final layer = !folded && (!plain || shape.opacity < 1);
    if (shape.opacity == 0) return;

    if (layer) {
      final paint = Paint()
        ..color = Color.fromRGBO(0, 0, 0, shape.opacity)
        ..blendMode = shape.blendMode;
      if (blur > 0) {
        paint.imageFilter = ImageFilter.blur(
          sigmaX: blur,
          sigmaY: blur,
          tileMode: TileMode.decal,
        );
      }
      canvas.saveLayer(visualBounds(shape), paint);
      // Blurred things reach farther than the content suggests.
      final within = _within;
      if (blur > 0) _within = null;
      _inLayer(
        (painter, canvas) => painter._paintContent(canvas, shape, 1),
        () => _paintContent(canvas, shape, 1),
      );
      _within = within;
      canvas.restore();
      return;
    }
    _paintContent(canvas, shape, folded ? shape.opacity : 1);
  }

  void paintPart(Canvas canvas, Shape shape, ShapePart part) {
    final geometry = shape.type == ShapeType.group
        ? null
        : ShapeGeometry.of(shape);
    switch (part) {
      case ShapePart.all:
        paint(canvas, shape);
      case ShapePart.content:
        paint(
          canvas,
          shape.patched(const {'opacity': 1, 'blendMode': 'normal'}),
        );
      case ShapePart.dropShadows:
        _paintDropShadows(canvas, shape, geometry);
      case ShapePart.innerShadows:
        _paintInnerShadows(canvas, shape, geometry);
      case ShapePart.textGaps:
        _paintTextGaps(canvas, shape, geometry!);
      case ShapePart.backdrop:
        // On its own, there is nothing behind it.
        break;
    }
  }

  /// With exactly one fill or stroke, nothing overlaps. Then the opacity can go
  /// directly into the color, and the expensive `saveLayer` is not needed.
  bool _canFoldOpacity(Shape shape) =>
      !shape.isContainer &&
      shape.type != ShapeType.text &&
      shape.shadows.isEmpty &&
      shape.fills.length + shape.strokes.length <= 1;

  void _paintContent(Canvas canvas, Shape shape, double alpha) {
    final mask = shape.svgMask;
    final picture = mask == null ? null : _svg(mask.xml);
    if (mask == null || picture == null) {
      return _paintUnmasked(canvas, shape, alpha);
    }
    final bounds = visualBounds(shape);
    canvas.saveLayer(bounds, Paint());
    _inLayer(
      (painter, canvas) => painter._paintUnmasked(canvas, shape, alpha),
      () => _paintUnmasked(canvas, shape, alpha),
    );
    canvas
      ..saveLayer(
        bounds,
        Paint()
          ..blendMode = BlendMode.dstIn
          ..colorFilter = _brightness,
      )
      // On black, how opaque the mask is counts too.
      ..drawRect(bounds, Paint()..color = const Color(0xFF000000));
    _withTransform(canvas, shape, () {
      canvas
        ..save()
        ..clipRect(mask.area)
        ..transform(mask.matrix.toMatrix4())
        ..drawPicture(picture)
        ..restore();
    });
    canvas
      ..restore()
      ..restore();
  }

  /// Luminance as opacity.
  static const _brightness = ColorFilter.matrix([
    0, 0, 0, 0, 0, //
    0, 0, 0, 0, 0, //
    0, 0, 0, 0, 0, //
    0.2125, 0.7154, 0.0721, 0, 0,
  ]);

  void _paintUnmasked(Canvas canvas, Shape shape, double alpha) {
    final geometry = shape.type == ShapeType.group
        ? null
        : ShapeGeometry.of(shape);

    _paintDropShadows(canvas, shape, geometry);
    _paintBody(canvas, shape, geometry, alpha);
    if (_stopped) return;
    if (geometry == null) return _paintInnerShadows(canvas, shape, null);
    // For text, the stroke belongs to the outline, the shadow lies on both.
    final onStrokes = shape.type == ShapeType.text;
    if (!onStrokes) _paintInnerShadows(canvas, shape, geometry);
    // The strokes of embedded SVG are already in its text.
    if (shape.type != ShapeType.svgRaw) {
      _paintStrokes(canvas, shape, geometry, alpha);
    }
    if (onStrokes) _paintInnerShadows(canvas, shape, geometry);
  }

  /// Fills and children, without shadows and strokes.
  void _paintBody(
    Canvas canvas,
    Shape shape,
    ShapeGeometry? geometry,
    double alpha,
  ) {
    switch (shape.type) {
      case ShapeType.group:
        if (shape.isMaskedGroup) {
          _paintMasked(canvas, shape);
        } else {
          _paintChildren(canvas, shape.children);
        }
      case ShapeType.frame:
        if (shape.clipsContent) {
          canvas.save();
          // The clip applies in the local system of the board, but the children
          // are in page coordinates. So convert back afterwards.
          if (!shape.matrix.isIdentity) {
            canvas.transform(shape.matrix.toMatrix4());
          }
          geometry!.clip(canvas);
          if (!shape.matrix.isIdentity) {
            canvas.transform(shape.inverseMatrix.toMatrix4());
          }
        }
        _paintFills(canvas, shape, geometry!, alpha);
        _paintChildren(canvas, page.paintOrderOf(shape));
        if (shape.clipsContent) canvas.restore();
      case ShapeType.text:
        _paintText(canvas, shape);
      case ShapeType.svgRaw:
        _paintSvg(canvas, shape);
      case ShapeType.boolean:
      case ShapeType.rect:
      case ShapeType.path:
      case ShapeType.circle:
      case ShapeType.image:
        _paintFills(canvas, shape, geometry!, alpha);
    }
  }

  void _paintChildren(Canvas canvas, Iterable<String> ids) {
    for (final id in ids) {
      final child = page[id];
      if (child != null) _paint(canvas, child);
    }
  }

  /// The bottom child is the mask, only its opacity counts.
  void _paintMasked(Canvas canvas, Shape group) {
    final mask = group.children.isEmpty ? null : page[group.children.first];
    if (mask == null) return;
    final bounds = visualBounds(mask);
    canvas.save();
    // The bounds of `saveLayer` are only a hint. Without a hard clip, content
    // would remain outside the mask.
    canvas.clipRect(bounds);
    canvas.saveLayer(bounds, Paint());
    final masked = group.children.skip(1);
    _inLayer(
      (painter, canvas) => painter._paintChildren(canvas, masked),
      () => _paintChildren(canvas, masked),
    );
    canvas.saveLayer(bounds, Paint()..blendMode = BlendMode.dstIn);
    if (!mask.hidden) {
      final geometry = mask.type == ShapeType.group
          ? null
          : ShapeGeometry.of(mask);
      _flat(() {
        _paintBody(canvas, mask, geometry, mask.opacity);
        if (geometry != null) {
          _paintStrokes(canvas, mask, geometry, mask.opacity);
        }
      });
    }
    canvas.restore();
    canvas.restore();
    canvas.restore();
  }

  // --- Background blur -------------------------------------------------------
  //
  // `dart:ui` cannot read what has already been drawn. So everything that lies
  // below the shape in the same layer is drawn once more, then blurred, and
  // replaces the sharp version within the outline of the shape.

  /// This many blurred areas on top of each other are calculated exactly. Below
  /// that it stays sharp, otherwise every further one would double the effort.
  static const int _maxLevel = 2;

  final String? _stopAt;

  /// `null` draws everything.
  Rect? _within;
  final int _level;

  /// [_stopAt] is reached, the rest lies in front of it.
  bool _stopped = false;

  /// Only the form counts, for shadows and masks for example.
  bool _isFlat = false;

  _Layer? _layer;

  /// Only the background of this shape is wanted, for this target.
  (String id, Canvas target)? _wanted;

  void _inLayer(
    void Function(ShapePainter painter, Canvas canvas) replay,
    void Function() draw, {
    bool isGround = false,
  }) {
    final before = _layer;
    _layer = (replay: replay, isGround: isGround);
    draw();
    _layer = before;
  }

  void _flat(void Function() draw) {
    final (wasFlat, within) = (_isFlat, _within);
    _isFlat = true;
    _within = null;
    draw();
    _isFlat = wasFlat;
    _within = within;
  }

  /// Only the blurred background of [shape], the way it results when [root] is
  /// drawn.
  void paintBackdropOf(Canvas canvas, Shape shape, {required Shape root}) {
    final recorder = PictureRecorder();
    _wanted = (shape.id, canvas);
    paint(Canvas(recorder), root);
    _wanted = null;
    recorder.endRecording().dispose();
  }

  /// Area whose background influences the picture of [root]. `null` if it does
  /// not need one.
  Rect? backdropArea(Shape root) {
    Rect? all;
    void visit(Shape shape) {
      if (shape.hidden) return;
      if (cache?.blursBackdrop(shape, page) == false) return;
      if (blursBackdrop(shape)) {
        final area = blurredArea(shape);
        all = all?.expandToInclude(area) ?? area;
      }
      if (!shape.isContainer) return;
      shape.children.map((id) => page[id]).nonNulls.forEach(visit);
    }

    visit(root);
    return all;
  }

  /// What the blurred background of [shape] can show.
  Rect blurredArea(Shape shape) =>
      _outlineBounds(shape).inflate(shape.backgroundSigma * 3);

  /// Penpot leaves out embedded SVG.
  static bool blursBackdrop(Shape shape) =>
      shape.type != ShapeType.svgRaw && shape.backgroundBlur > 0;

  /// How far the strokes stick out of the outline.
  static double strokeReach(Shape shape) {
    final isOpen = shape.pathData?.isOpen ?? false;
    var reach = 0.0;
    for (final stroke in shape.strokes) {
      reach = math.max(reach, isOpen ? stroke.width / 2 : stroke.outset);
    }
    return reach;
  }

  Rect _outlineBounds(Shape shape) => shape.bounds.inflate(
    strokeReach(shape) *
            (shape.isPathLike || shape.type == ShapeType.text ? 4 : 1) +
        (shape.type == ShapeType.text ? shape.text.maxFontSize : 0) +
        1,
  );

  void _paintBackdrop(Canvas canvas, Shape shape) {
    final layer = _layer;
    if (layer == null ||
        _isFlat ||
        _level == _maxLevel ||
        !blursBackdrop(shape)) {
      return;
    }
    if (_wanted case (final id, final wanted)?) {
      if (id == shape.id) _paintBlurred(wanted, shape, layer);
      return;
    }
    final cache = this.cache;
    if (cache == null || _level > 0 || _skipped.isNotEmpty) {
      return _paintBlurred(canvas, shape, layer);
    }
    final backdrop = cache.backdropOf(shape, blurredArea(shape), () {
      final recorder = PictureRecorder();
      final painter = ShapePainter._piece(this)
        .._paintBlurred(Canvas(recorder), shape, layer);
      return Piece(recorder.endRecording(), painter.usedImages);
    });
    usedImages.addAll(backdrop.images);
    backdrop.draw(canvas);
  }

  /// What lies behind [shape] in [layer], blurred and in its outline.
  void _paintBlurred(Canvas target, Shape shape, _Layer layer) {
    final sigma = shape.backgroundSigma;
    final bounds = _outlineBounds(shape);
    final area = bounds.inflate(sigma * 3);
    final behind = ShapePainter._behind(this, shape.id, area).._layer = layer;

    // First take away the sharp version, then add the blurred one. This way
    // transparent places and the edges are right too.
    target.saveLayer(bounds, Paint()..blendMode = BlendMode.dstOut);
    _paintBackdropMask(target, shape);
    target
      ..restore()
      ..saveLayer(bounds, Paint()..blendMode = BlendMode.plus);
    if (ground case final color? when layer.isGround) {
      target.drawRect(bounds, Paint()..color = color);
    }
    target
      ..saveLayer(
        area,
        Paint()
          ..imageFilter = ImageFilter.blur(
            sigmaX: sigma,
            sigmaY: sigma,
            tileMode: TileMode.decal,
          ),
      )
      ..clipRect(area);
    layer.replay(behind, target);
    target
      ..restore()
      ..saveLayer(bounds, Paint()..blendMode = BlendMode.dstIn);
    _paintBackdropMask(target, shape);
    target
      ..restore()
      ..restore();
  }

  /// Fill with stroke, even if both are transparent. For text only the
  /// characters count, for groups their rectangle.
  void _paintBackdropMask(Canvas canvas, Shape shape) {
    if (shape.type == ShapeType.text) return _paintOutline(canvas, shape);
    final geometry = ShapeGeometry.of(shape);
    final reach = strokeReach(shape);
    final paint = Paint()..color = const Color(0xFF000000);
    _withTransform(canvas, shape, () {
      geometry.inflated(reach).draw(canvas, paint);
      if (reach > 0 && !geometry.canInflate) {
        geometry.draw(
          canvas,
          paint
            ..style = PaintingStyle.stroke
            ..strokeWidth = reach * 2,
        );
      }
    });
  }

  void _withTransform(Canvas canvas, Shape shape, void Function() draw) {
    if (shape.matrix.isIdentity) return draw();
    canvas.save();
    canvas.transform(shape.matrix.toMatrix4());
    draw();
    canvas.restore();
  }

  // --- Fills --------------------------------------------------------------

  void _paintFills(
    Canvas canvas,
    Shape shape,
    ShapeGeometry geometry,
    double alpha,
  ) {
    if (shape.fills.isEmpty) return;
    _withTransform(canvas, shape, () {
      for (final fill in shape.fills.reversed) {
        if (!fill.isVisible) continue;
        if (fill.isTexture) {
          canvas.save();
          geometry.clip(canvas);
          _paintTexture(canvas, fill, shape.selrect, alpha);
          canvas.restore();
        } else {
          geometry.draw(canvas, fillPaint(fill, shape.selrect, alpha: alpha));
        }
      }
    });
  }

  /// Image or pattern across the whole area [box].
  void _paintTexture(
    Canvas canvas,
    PaintSource source,
    Rect box,
    double alpha,
  ) {
    final opacity = source.opacity * alpha;
    if (source.image case final image?) {
      _paintImage(canvas, image, box, opacity);
    } else if (source.svg case final SvgPattern pattern) {
      if (opacity >= 1) return _paintTiles(canvas, pattern, box);
      canvas.saveLayer(box, Paint()..color = Color.fromRGBO(0, 0, 0, opacity));
      _paintTiles(canvas, pattern, box);
      canvas.restore();
    }
  }

  /// From this many tiles on, the pattern becomes an image that repeats.
  static const int _mostTiles = 1500;

  void _paintTiles(Canvas canvas, SvgPattern pattern, Rect box) {
    final picture = _svg(pattern.xml);
    if (picture == null || pattern.matrix.determinant == 0) return;
    final SvgPattern(:matrix, :tile) = pattern;
    final back = matrix.inverted();
    final area = Shape.boundsOf(
      [
        box.topLeft,
        box.topRight,
        box.bottomLeft,
        box.bottomRight,
      ].map(back.apply),
    );
    final left = (area.left / tile.width).floor();
    final right = (area.right / tile.width).ceil();
    final top = (area.top / tile.height).floor();
    final bottom = (area.bottom / tile.height).ceil();
    canvas
      ..save()
      ..clipRect(box)
      ..transform(matrix.toMatrix4());
    if ((right - left) * (bottom - top) > _mostTiles) {
      _paintTileShader(canvas, picture, tile, area);
    } else {
      for (var y = top; y < bottom; y++) {
        for (var x = left; x < right; x++) {
          canvas
            ..save()
            ..translate(x * tile.width, y * tile.height)
            // With soft edges, seams would remain between the tiles.
            ..clipRect(Offset.zero & tile, doAntiAlias: false)
            ..drawPicture(picture)
            ..restore();
        }
      }
    }
    canvas.restore();
  }

  void _paintTileShader(Canvas canvas, Picture picture, Size tile, Rect area) {
    final width = (tile.width * 2).ceil().clamp(1, 1024);
    final height = (tile.height * 2).ceil().clamp(1, 1024);
    final recorder = PictureRecorder();
    Canvas(recorder)
      ..scale(width / tile.width, height / tile.height)
      ..drawPicture(picture);
    final drawn = recorder.endRecording();
    final image = drawn.toImageSync(width, height);
    drawn.dispose();
    final scale = Matrix2D(
      tile.width / width,
      0,
      0,
      tile.height / height,
      0,
      0,
    );
    canvas.drawRect(
      area,
      Paint()
        ..shader = ImageShader(
          image,
          TileMode.repeated,
          TileMode.repeated,
          scale.toMatrix4(),
          filterQuality: FilterQuality.medium,
        ),
    );
    image.dispose();
  }

  /// Embedded SVG. The first time it is only requested, like images.
  Picture? _svg(String xml) {
    usedImages.add(ImageStore.svgKey(xml));
    return images.svg(xml);
  }

  void _paintImage(Canvas canvas, ImageRef ref, Rect box, double opacity) {
    usedImages.add(ref.id);
    final image = images[ref.id];
    if (image == null) {
      canvas.drawRect(
        box,
        Paint()..color = Color.fromRGBO(143, 157, 163, 0.25 * opacity),
      );
      return;
    }
    final target = ref.targetIn(box);
    var source = Rect.fromLTWH(
      0,
      0,
      image.width.toDouble(),
      image.height.toDouble(),
    );
    if (ref.keepAspectRatio && !target.isEmpty) {
      // `xMidYMid slice`: cut out the center until the aspect ratio fits.
      final ratio = target.width / target.height;
      source = source.width / source.height > ratio
          ? Rect.fromCenter(
              center: source.center,
              width: source.height * ratio,
              height: source.height,
            )
          : Rect.fromCenter(
              center: source.center,
              width: source.width,
              height: source.width / ratio,
            );
    }
    canvas.drawImageRect(
      image,
      source,
      target,
      Paint()
        ..color = Color.fromRGBO(0, 0, 0, opacity)
        ..filterQuality = FilterQuality.medium,
    );
  }

  void _paintText(Canvas canvas, Shape shape) {
    var layers = 0;
    for (final p in shape.text.paragraphs) {
      for (final s in p.spans) {
        if (s.fills.length > layers) layers = s.fills.length;
      }
    }
    _withTransform(canvas, shape, () {
      for (var i = layers - 1; i >= 0; i--) {
        TextLayout.build(
          shape,
          fillIndex: i,
        ).draw(canvas, shape.selrect.topLeft);
      }
    });
  }

  void _paintTextGaps(Canvas canvas, Shape shape, ShapeGeometry geometry) {
    final areas = Path();
    final layout = GlyphLayout.of(TextLayout.build(shape), embedded: true);
    for (final gap in layout.gaps) {
      areas.addRect(gap.area.shift(shape.selrect.topLeft));
    }
    canvas
      ..save()
      ..clipPath(areas.transform(shape.matrix.toMatrix4()));
    _paintText(canvas, shape);
    _paintStrokes(canvas, shape, geometry, 1);
    canvas.restore();
  }

  void _paintSvg(Canvas canvas, Shape shape) {
    final svg = svgMarkup(page, shape);
    final picture = svg == null ? null : _svg(svg.xml);
    if (svg == null || picture == null) return;
    final box = shape.selrect;
    _withTransform(canvas, shape, () {
      canvas.save();
      // An `svg` cuts off at the edge, single elements stick out of it with
      // their stroke.
      if (svg.clips) canvas.clipRect(box);
      canvas
        ..translate(box.left, box.top)
        ..scale(box.width / svg.box.width, box.height / svg.box.height)
        ..drawPicture(picture)
        ..restore();
    });
  }

  // --- Strokes ------------------------------------------------------------

  void _paintStrokes(
    Canvas canvas,
    Shape shape,
    ShapeGeometry geometry,
    double alpha,
  ) {
    if (shape.strokes.isEmpty) return;
    _withTransform(canvas, shape, () {
      for (final stroke in shape.strokes.reversed) {
        if (shape.type == ShapeType.text) {
          _paintTextStroke(canvas, shape, stroke);
        } else {
          _paintStroke(canvas, shape, geometry, stroke, alpha);
        }
      }
    });
  }

  void _paintStroke(
    Canvas canvas,
    Shape shape,
    ShapeGeometry geometry,
    StrokeSpec stroke,
    double alpha,
  ) {
    if (!stroke.source.isTexture) {
      final paint = fillPaint(stroke.source, shape.selrect, alpha: alpha);
      return _drawStroke(canvas, shape, geometry, stroke, paint);
    }
    // First the stroke, then the image or pattern only where it is.
    final box = shape.selrect.inflate(stroke.outset);
    final area = shape.selrect.inflate(strokeReach(shape) * 4 + 1);
    canvas.saveLayer(area, Paint());
    _drawStroke(canvas, shape, geometry, stroke, Paint());
    canvas.saveLayer(area, Paint()..blendMode = BlendMode.srcIn);
    _paintTexture(
      canvas,
      stroke.source,
      stroke.source.image == null ? area : box,
      alpha,
    );
    canvas
      ..restore()
      ..restore();
  }

  void _drawStroke(
    Canvas canvas,
    Shape shape,
    ShapeGeometry geometry,
    StrokeSpec stroke,
    Paint paint,
  ) {
    if (stroke.sides != null) {
      SideStrokes.of(
        shape.selrect,
        shape.radii,
        stroke,
        profile: SideStrokes.profileOf(shape.strokes),
      ).draw(canvas, paint);
      return;
    }
    final alignment = geometry.isOpen
        ? StrokeAlignment.center
        : stroke.alignment;
    // Inside and outside: draw with double width and clip away the wrong half.
    final width = alignment == StrokeAlignment.center
        ? stroke.width
        : stroke.width * 2;
    canvas.save();
    switch (alignment) {
      case StrokeAlignment.center:
        break;
      case StrokeAlignment.inner:
        geometry.clip(canvas);
      case StrokeAlignment.outer:
        final area = Path()..addRect(shape.selrect.inflate(width * 4 + 1));
        canvas.clipPath(
          Path.combine(PathOperation.difference, area, geometry.path),
        );
    }

    _asStroke(paint, shape, stroke, width);
    if (stroke.style == StrokeStyle.dotted) {
      paint.style = PaintingStyle.fill;
      canvas.drawPath(
        dotPath(geometry.path, width / 2, stroke.width + 5),
        paint,
      );
    } else if (stroke.style == StrokeStyle.solid) {
      geometry.draw(canvas, paint);
    } else {
      canvas.drawPath(
        dashPath(geometry.path, stroke.dashes(stroke.width)),
        paint,
      );
    }
    if (geometry.isOpen) {
      final ends = linePathEnds(geometry.path, stroke);
      if (ends != null) {
        canvas.drawPath(ends.path, paint..style = PaintingStyle.fill);
      }
    }
    canvas.restore();
  }

  static Paint _asStroke(
    Paint paint,
    Shape shape,
    StrokeSpec stroke,
    double width,
  ) => paint
    ..style = PaintingStyle.stroke
    ..strokeWidth = width
    ..strokeCap = strokeCapOf(shape, stroke)
    ..strokeJoin = strokeJoinOf(shape);

  /// As in Penpot, text always has a solid stroke. Inside and outside it has
  /// double width, and the characters cut away the wrong half. [solid] only
  /// shows their area, in opaque black.
  void _paintTextStroke(
    Canvas canvas,
    Shape shape,
    StrokeSpec stroke, {
    bool solid = false,
  }) {
    final origin = shape.selrect.topLeft;
    final source = stroke.source;
    final isCentered = stroke.alignment == StrokeAlignment.center;
    final hasTexture = source.isTexture && !solid;
    final line = _asStroke(
      solid || hasTexture ? Paint() : fillPaint(source, shape.selrect),
      shape,
      stroke,
      stroke.width * (isCentered ? 1 : 2),
    );
    // Every character is drawn on its own. Where two overlap, a translucent
    // color would be there twice, so the opacity applies to everything.
    final layer = Paint();
    if (!solid && !hasTexture && line.shader == null && line.color.a < 1) {
      layer.color = layer.color.withValues(alpha: line.color.a);
      line.color = line.color.withValues(alpha: 1);
    }
    final layout = TextLayout.build(shape, stroke: line);
    if (isCentered && !hasTexture && layer.color.a == 1) {
      return layout.draw(canvas, origin);
    }
    final area = layout.extent
        .shift(origin)
        .inflate(shape.text.maxFontSize + stroke.outset * 4 + 1);
    canvas.saveLayer(area, layer);
    layout.draw(canvas, origin);
    if (!isCentered) {
      canvas.saveLayer(
        area,
        Paint()
          ..blendMode = stroke.alignment == StrokeAlignment.inner
              ? BlendMode.dstIn
              : BlendMode.dstOut,
      );
      TextLayout.build(shape, stroke: Paint()).draw(canvas, origin);
      canvas.restore();
    }
    if (hasTexture) {
      canvas.saveLayer(area, Paint()..blendMode = BlendMode.srcIn);
      _paintTexture(
        canvas,
        source,
        source.image == null ? area : shape.selrect.inflate(stroke.outset),
        1,
      );
      canvas.restore();
    }
    canvas.restore();
  }

  // --- Shadows ------------------------------------------------------------

  void _paintDropShadows(Canvas canvas, Shape shape, ShapeGeometry? geometry) {
    // Index 0 is on top, so draw from back to front.
    for (final shadow in shape.shadows.reversed) {
      if (!shadow.inner) _paintDropShadow(canvas, shape, geometry, shadow);
    }
  }

  void _paintInnerShadows(Canvas canvas, Shape shape, ShapeGeometry? geometry) {
    for (final shadow in shape.shadows.reversed) {
      if (shadow.inner) _paintInnerShadow(canvas, shape, geometry, shadow);
    }
  }

  void _paintDropShadow(
    Canvas canvas,
    Shape shape,
    ShapeGeometry? geometry,
    ShadowSpec shadow,
  ) {
    if (geometry != null && _hasSolidSilhouette(shape, geometry, shadow)) {
      final paint = Paint()..color = shadow.color;
      if (shadow.sigma > 0) {
        paint.maskFilter = MaskFilter.blur(BlurStyle.normal, shadow.sigma);
      }
      canvas.save();
      // The offset applies on the page, even if the shape is rotated.
      canvas.translate(shadow.offset.dx, shadow.offset.dy);
      _withTransform(
        canvas,
        shape,
        () => geometry.inflated(shadow.spread).draw(canvas, paint),
      );
      canvas.restore();
      return;
    }

    // General case: draw the content into a layer and color it as a silhouette.
    canvas.saveLayer(
      visualBounds(shape).inflate(shadow.reach),
      Paint()
        ..imageFilter = _shadowFilter(shadow.spread, shadow.sigma, _solid)
        ..colorFilter = ColorFilter.mode(shadow.color, BlendMode.srcIn),
    );
    canvas.translate(shadow.offset.dx, shadow.offset.dy);
    _flat(() {
      _paintBody(canvas, shape, geometry, 1);
      // In Penpot, the stroke of boards is outside the shadow filter.
      if (geometry != null && shape.type != ShapeType.frame) {
        _paintStrokes(canvas, shape, geometry, 1);
      }
    });
    canvas.restore();
  }

  /// Full opacity wherever there is something: translucent areas cast a full
  /// shadow too.
  static const _solid = ColorFilter.matrix([
    0, 0, 0, 0, 0, //
    0, 0, 0, 0, 0, //
    0, 0, 0, 0, 0, //
    0, 0, 0, 127, 0,
  ]);

  /// Outline after [first], widened or shrunk by [spread] and then blurred.
  static ImageFilter? _shadowFilter(
    double spread,
    double sigma, [
    ImageFilter? first,
  ]) {
    var filter = first;
    void then(ImageFilter next) => filter = switch (filter) {
      final inner? => ImageFilter.compose(outer: next, inner: inner),
      null => next,
    };
    final r = spread.abs();
    if (spread > 0) then(ImageFilter.dilate(radiusX: r, radiusY: r));
    if (spread < 0) then(ImageFilter.erode(radiusX: r, radiusY: r));
    if (sigma > 0) {
      then(
        ImageFilter.blur(
          sigmaX: sigma,
          sigmaY: sigma,
          tileMode: TileMode.decal,
        ),
      );
    }
    return filter;
  }

  /// Fast way through `MaskFilter`: only if the outline matches the silhouette
  /// exactly.
  bool _hasSolidSilhouette(
    Shape shape,
    ShapeGeometry geometry,
    ShadowSpec shadow,
  ) {
    if (shape.type == ShapeType.text || shape.type == ShapeType.svgRaw) {
      return false;
    }
    if (shape.type == ShapeType.frame && !shape.clipsContent) return false;
    if (shadow.spread != 0 && !geometry.canInflate) return false;
    if (shape.type != ShapeType.frame &&
        shape.strokes.any((s) => s.outset > 0)) {
      return false;
    }
    return shape.fills.any((f) => !f.isTexture && f.opacity > 0.01);
  }

  void _paintInnerShadow(
    Canvas canvas,
    Shape shape,
    ShapeGeometry? geometry,
    ShadowSpec shadow,
  ) {
    if (geometry == null ||
        shape.type == ShapeType.text ||
        shape.type == ShapeType.svgRaw) {
      return _paintInnerShadowOnContent(canvas, shape, shadow);
    }
    final offset = shape.inverseMatrix.applyLinear(shadow.offset);
    final hole = geometry.inflated(-shadow.spread).path.shift(offset);
    final area = Path()
      ..addRect(shape.selrect.inflate(shadow.reach + shadow.sigma * 3 + 10));
    final paint = Paint()..color = shadow.color;
    if (shadow.sigma > 0) {
      paint.maskFilter = MaskFilter.blur(BlurStyle.normal, shadow.sigma);
    }
    _withTransform(canvas, shape, () {
      canvas.save();
      geometry.clip(canvas);
      canvas.drawPath(
        Path.combine(PathOperation.difference, area, hole),
        paint,
      );
      canvas.restore();
    });
  }

  /// Without an outline that can be calculated: the color wherever the shifted
  /// content is missing, and of that only what lies on the content.
  void _paintInnerShadowOnContent(
    Canvas canvas,
    Shape shape,
    ShadowSpec shadow,
  ) {
    final area = visualBounds(shape).inflate(shadow.reach);
    final isText = shape.type == ShapeType.text;
    canvas
      ..saveLayer(area, Paint())
      ..drawRect(area, Paint()..color = shadow.color)
      ..saveLayer(
        area,
        Paint()
          ..blendMode = BlendMode.dstOut
          ..imageFilter = _shadowFilter(
            -shadow.spread,
            shadow.sigma,
            // The outline of text is already opaque and keeps soft edges.
            isText ? null : _solid,
          ),
      )
      ..translate(shadow.offset.dx, shadow.offset.dy);
    _paintOutline(canvas, shape);
    canvas
      ..restore()
      ..saveLayer(
        area,
        Paint()
          ..blendMode = BlendMode.dstIn
          // Translucent content carries the full shadow too.
          ..colorFilter = shape.type == ShapeType.group ? _solid : null,
      );
    _paintOutline(canvas, shape);
    canvas
      ..restore()
      ..restore();
  }

  /// Text with its stroke in opaque black, embedded SVG and groups as they are.
  void _paintOutline(Canvas canvas, Shape shape) {
    if (shape.type == ShapeType.svgRaw) return _paintSvg(canvas, shape);
    if (shape.type == ShapeType.group) {
      return _flat(() => _paintBody(canvas, shape, null, 1));
    }
    _withTransform(canvas, shape, () {
      final origin = shape.selrect.topLeft;
      TextLayout.build(shape, solid: true).draw(canvas, origin);
      for (final stroke in shape.strokes) {
        _paintTextStroke(canvas, shape, stroke, solid: true);
      }
    });
  }
}
