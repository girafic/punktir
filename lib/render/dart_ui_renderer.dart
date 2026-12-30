import 'dart:ui' as ui;

import 'package:flutter/foundation.dart';
import 'package:flutter/scheduler.dart';
import 'package:flutter/widgets.dart';

import '../format/json_utils.dart';
import '../model/document.dart';
import '../model/shape.dart';
import '../model/shape_map.dart';
import 'camera.dart';
import 'canvas_renderer.dart';
import 'image_store.dart';
import 'piece_cache.dart';
import 'png_export.dart' as png;
import 'shape_painter.dart';
import 'tile_cache.dart';
import 'tile_policy.dart';

/// Color of the canvas, Penpot's default if not given.
Color pageColor(PenpotPage page) =>
    parseHexColor(page.background) ?? const Color(0xFFE8E9EA);

/// Draws with `dart:ui` (Impeller or Skia).
///
/// Every child of the page root is recorded once as a [ui.Picture] and only
/// played back afterwards. So panning and zooming rebuild nothing, and a change
/// only affects its own board. Pictures stay vectors, therefore every zoom
/// level is sharp.
///
/// Pages that take too long this way are drawn from a [TileCache].
class DartUiRenderer implements CanvasRenderer {
  /// With [measures], the renderer watches how long the screen takes and uses
  /// tiles where that is too long. [alwaysTiles] is for tests.
  DartUiRenderer({this.measures = false, this.alwaysTiles = false}) {
    _images = ImageStore(onLoaded: _onImageLoaded);
    // Fonts loaded later change the wrapping.
    PaintingBinding.instance.systemFonts.addListener(_invalidateAll);
    if (measures) {
      SchedulerBinding.instance.addTimingsCallback(_onTimings);
    }
  }

  final bool measures;
  final bool alwaysTiles;

  late final ImageStore _images;
  final _Repaint _repaint = _Repaint();
  final Map<String, _Recording> _recordings = {};
  final PieceCache _pieces = PieceCache();

  @visibleForTesting
  int get recordedPieces => _pieces.recorded;

  final TilePolicy _policy = TilePolicy();
  late final TileCache tiles = TileCache(
    draw: _drawTile,
    onReady: _repaint.ping,
    onSettled: _onSettled,
  );
  String? _pageKey;

  /// How far the page has moved as a whole since the tiles were begun. They do
  /// not know about it: for them, everything is still where it was, and only the
  /// view is somewhere else.
  Offset _drift = Offset.zero;

  /// State of the last frame.
  PenpotPage? _page;
  String? _skipId;
  double _zoom = 1;
  double _ratio = 1;

  /// Recordings of [_page] from back to front, `null` if they have to be looked
  /// up again.
  List<_Recording>? _roots;

  @override
  void attach(PenpotDocument document) {
    // The same file in a newer state has the same IDs. Old recordings must not
    // turn up again then.
    if (_images.attach(document.entries, document.mediaToObject)) {
      _forgetPage();
    }
  }

  @override
  Widget buildView({
    required PenpotPage page,
    required ValueListenable<Camera> camera,
    String? skipId,
  }) => RepaintBoundary(
    child: Builder(
      builder: (context) => CustomPaint(
        painter: _PagePainter(
          this,
          page,
          camera,
          skipId,
          MediaQuery.maybeDevicePixelRatioOf(context) ??
              View.of(context).devicePixelRatio,
        ),
        isComplex: true,
        size: Size.infinite,
      ),
    ),
  );

  @override
  Widget buildBoard({
    required PenpotPage page,
    required String boardId,
    required double zoom,
  }) => RepaintBoundary(
    child: CustomPaint(
      painter: _BoardPainter(_images, page, boardId, zoom, _repaint),
      isComplex: true,
      size: Size.infinite,
    ),
  );

  @override
  Future<Uint8List> renderPng(
    PenpotPage page,
    Rect area, {
    String? shapeId,
    required double scale,
  }) => png.renderPng(
    page,
    area,
    _images,
    shapeId: shapeId,
    scale: scale,
    background: shapeId == null ? pageColor(page) : null,
  );

  @override
  Future<png.Pixels> renderPixels(
    PenpotPage page,
    Rect area, {
    required String shapeId,
    required double scale,
    Color? background,
    ShapePart part = ShapePart.all,
    String? rootId,
  }) => png.renderPixels(
    page,
    area,
    _images,
    shapeId: shapeId,
    scale: scale,
    background: background,
    part: part,
    rootId: rootId,
  );

  void _onImageLoaded(String mediaId) {
    _pieces.forgetImage(mediaId);
    _evictWhere((r) => r.images.contains(mediaId));
    tiles.refresh();
    _repaint.ping();
  }

  void _invalidateAll() {
    _pieces.clear();
    _evictWhere((_) => true);
    tiles.refresh();
    _repaint.ping();
  }

  /// Another page or another file.
  void _forgetPage() {
    _pieces.clear();
    _evictWhere((_) => true);
    tiles.clear();
    _drift = Offset.zero;
    _policy.reset();
    _page = null;
    _skipId = null;
  }

  void _evictWhere(bool Function(_Recording r) test) {
    _roots = null;
    _recordings.removeWhere((_, recording) {
      final evict = test(recording);
      if (evict) recording.dispose();
      return evict;
    });
  }

  void _onTimings(List<ui.FrameTiming> timings) {
    var changes = false;
    for (final timing in timings) {
      final time = timing.rasterDuration.inMicroseconds / 1000;
      if (_policy.measured(timing.frameNumber, time)) changes = true;
    }
    if (changes) _repaint.ping();
  }

  void _onSettled() {
    for (final recording in _recordings.values) {
      recording.forgetImage();
    }
    if (!alwaysTiles && _policy.settled(_zoom, tiles.cost)) _repaint.ping();
  }

  /// Each of them draws everything behind it once more.
  static const int _manyBlurs = 30;

  /// With so many, a page is slow when all of it is in view. How long a frame
  /// has taken is only known up to a second later, and until then everything
  /// would stutter.
  static const int _manyShapes = 20000;

  /// Whether [page] gets tiles right away, without trying first.
  @visibleForTesting
  static bool isHeavy(PenpotPage page) =>
      page.objects.length >= _manyShapes ||
      page.objects.having(ShapeTrait.blursBackdrop).length >= _manyBlurs;

  /// Draws what is visible of [page], [ratio] are the pixels per logical one.
  @visibleForTesting
  void paint(
    Canvas canvas,
    Size size,
    PenpotPage page,
    Camera camera, {
    String? skipId,
    double ratio = 1,
  }) {
    final key = '${page.fileId}/${page.id}';
    if (key != _pageKey) {
      _forgetPage();
      _pageKey = key;
      if (measures && isHeavy(page)) _policy.expectSlow();
    }
    _follow(page, skipId);
    _zoom = camera.zoom;
    _ratio = ratio;

    final ground = pageColor(page);
    canvas.clipRect(Offset.zero & size);
    canvas.drawColor(ground, BlendMode.src);
    if (alwaysTiles || _policy.usesTiles(camera.zoom)) {
      final isDrawn = tiles.paint(
        canvas,
        size,
        camera.panned(_drift * camera.zoom),
        ratio: ratio,
        ground: ground,
        content: _contentBounds.shift(-_drift),
      );
      if (isDrawn) return;
    } else {
      tiles.rest();
    }

    final pan = _policy.isHeavy
        ? TileCache.snapped(camera.pan, ratio)
        : camera.pan;
    canvas.save();
    canvas.translate(pan.dx, pan.dy);
    canvas.scale(camera.zoom);
    _drawRoots(canvas, camera.rectToWorld(Offset.zero & size), isExact: true);
    canvas.restore();
    _policy.drew(
      ui.PlatformDispatcher.instance.frameData.frameNumber,
      camera.zoom,
    );
  }

  /// Takes over what has changed since the last frame.
  void _follow(PenpotPage page, String? skipId) {
    final before = _page;
    if (identical(page, before) && skipId == _skipId) return;
    _roots = null;
    if (before != null && skipId == _skipId && _drifts(page, before)) {
      _page = page;
      return;
    }
    if (before != null && pageColor(before) != pageColor(page)) {
      _pieces.forgetBackdrops();
    }
    if (before == null || tiles.isEmpty && !_pieces.hasBackdrops) {
      _pieces.follow(page);
    } else {
      final old = ShapePainter(before, _images, cache: _pieces);
      final was = _ChangedAreas(before, old)..addChanges(page);
      _pieces.follow(page);
      final painter = ShapePainter(page, _images, cache: _pieces);
      final now = _ChangedAreas(page, painter)
        ..addChanges(before)
        ..areas.addAll(was.areas);
      if (skipId != _skipId) {
        for (final id in [?skipId, ?_skipId]) {
          now.add(id);
        }
      }
      final areas = now.withBlurs();
      _pieces.touch(areas);
      _touch(areas);
    }
    _page = page;
    _skipId = skipId;
  }

  /// If most of the page moves as a whole, the tiles move along, and only what
  /// stays behind counts as changed. Otherwise every step would draw nearly
  /// everything anew.
  bool _drifts(PenpotPage page, PenpotPage before) {
    if (tiles.isEmpty || _pieces.hasBackdrops) return false;
    final known = page.glideSince(before);
    if (known == null) return false;
    final (:glide, :way) = known;
    if (glide.ids.length * 2 < page.objects.length ||
        glide.roots.any((id) => page[id]?.parentId != kRootId)) {
      return false;
    }
    final moving = glide.roots.toSet();
    final resting = [
      for (final id in page.root.children)
        if (!moving.contains(id)) id,
    ];
    void touchResting(PenpotPage page) {
      final areas = _ChangedAreas(
        page,
        ShapePainter(page, _images, cache: _pieces),
      );
      resting.forEach(areas.add);
      _touch(areas.areas);
    }

    touchResting(before);
    _pieces.follow(page);
    _drift += way;
    touchResting(page);
    return true;
  }

  void _touch(List<Rect> areas) =>
      tiles.touch([for (final area in areas) area.shift(-_drift)]);

  void _drawTile(Canvas canvas, Rect area, {required bool isExact}) {
    canvas.translate(-_drift.dx, -_drift.dy);
    _drawRoots(canvas, area.shift(_drift), isExact: isExact);
  }

  /// A board with this many shapes is dragged as an image.
  static const int _heavy = 300;

  /// Draws what touches [area] of the page in the last state.
  void _drawRoots(Canvas canvas, Rect area, {required bool isExact}) {
    for (final recording in _allRoots) {
      if (!recording.bounds.overlaps(area)) continue;
      final isDragged =
          !isExact &&
          recording.steps > 1 &&
          _pieces.countIn(recording.shape, _page!) >= _heavy;
      if (isDragged && recording.drawImage(canvas, _zoom * _ratio)) continue;
      recording.draw(canvas);
    }
  }

  Rect get _contentBounds {
    Rect? all;
    for (final recording in _allRoots) {
      all = all?.expandToInclude(recording.bounds) ?? recording.bounds;
    }
    return all ?? Rect.zero;
  }

  List<_Recording> get _allRoots {
    if (_roots case final known?) return known;
    final page = _page!;
    final skipRoot = _skipId == null
        ? null
        : PenpotPage.rootChildOf(_skipId!, page.objects);
    final below = <_Recording>[];
    for (final id in page.root.children) {
      final recording = _recordingFor(
        page,
        id,
        id == skipRoot ? _skipId : null,
        below,
      );
      if (recording != null) below.add(recording);
    }
    return _roots = below;
  }

  /// [below] are the recordings of the shapes below.
  _Recording? _recordingFor(
    PenpotPage page,
    String id,
    String? skipId,
    List<_Recording> below,
  ) {
    final revision = page.revisionOf(id);
    final cached = _recordings[id];
    if (cached != null &&
        cached.revision == revision &&
        cached.skipId == skipId &&
        cached.isOn(below, pageColor(page))) {
      return cached;
    }
    _recordings.remove(id);
    final way = _pieces.wayOf(id);
    if (cached != null && way != null && skipId == null && cached.canMove) {
      final moved = _Recording.moved(cached, page, revision, way);
      if (moved.isOn(below, pageColor(page))) return _recordings[id] = moved;
      moved.dispose();
    }
    cached?.dispose();
    final shape = page[id];
    if (shape == null || shape.hidden) return null;
    return _recordings[id] = _Recording(
      page,
      id,
      revision,
      _images,
      skipId,
      below,
      pageColor(page),
      _pieces,
    );
  }

  @override
  void release({bool images = false}) {
    _pieces.clear();
    _evictWhere((_) => true);
    tiles.clear();
    _drift = Offset.zero;
    _policy.reset();
    if (images) _images.clear();
  }

  @override
  void trim() => tiles.trim();

  @override
  void dispose() {
    PaintingBinding.instance.systemFonts.removeListener(_invalidateAll);
    if (measures) {
      SchedulerBinding.instance.removeTimingsCallback(_onTimings);
    }
    _pieces.clear();
    _evictWhere((_) => true);
    tiles.dispose();
    _images.dispose();
    _repaint.dispose();
  }
}

class _Recording {
  _Recording(
    PenpotPage page,
    String id,
    this.revision,
    ImageStore images,
    this.skipId,
    List<_Recording> below,
    this._ground,
    PieceCache pieces,
  ) : shape = page[id]!,
      _shift = Offset.zero,
      steps = 0 {
    // The background blur also shows what is below it.
    _backdrop = ShapePainter(page, images, cache: pieces).backdropArea(shape);
    _below = _touched(below);
    _painter = ShapePainter(
      page,
      images,
      skipId: skipId ?? _below.map((r) => r.skipId).nonNulls.firstOrNull,
      below: [for (final recording in _below) recording.shape],
      ground: _ground,
      cache: pieces,
    );
  }

  /// [from], only moved by [way] with everything in it. Takes over its picture.
  _Recording.moved(_Recording from, PenpotPage page, this.revision, Offset way)
    : shape = page[from.shape.id]!,
      skipId = null,
      _ground = from._ground,
      _shift = from._shift + way,
      steps = from.steps + 1 {
    _backdrop = from._backdrop?.shift(way);
    _below = const [];
    _painter = from._painter;
    _bounds = from.bounds.shift(way);
    _picture = from._picture;
    _image = from._image;
    from
      .._picture = null
      .._image = null;
  }

  final int revision;
  final String? skipId;
  final Shape shape;
  final Color _ground;

  /// How far it was moved since it was recorded, and in how many steps.
  final Offset _shift;
  final int steps;
  late final ShapePainter _painter;

  /// See [ShapePainter.backdropArea].
  late final Rect? _backdrop;

  /// What reaches into [_backdrop] from below.
  late final List<_Recording> _below;

  List<_Recording> _touched(List<_Recording> below) => switch (_backdrop) {
    null => const [],
    final area => [
      for (final recording in below)
        if (recording.bounds.overlaps(area)) recording,
    ],
  };

  /// Whether the recording above [below] is still right.
  bool isOn(List<_Recording> below, Color ground) =>
      _backdrop == null ||
      ground == _ground && listEquals(_touched(below), _below);

  /// Whether it looks the same in another place.
  bool get canMove => _picture != null && skipId == null && _below.isEmpty;

  Rect get bounds => _bounds ??= _painter.visualBounds(shape);
  Rect? _bounds;
  ui.Picture? _picture;

  Set<String> get images => _painter.usedImages;

  /// Only record at the first visible frame.
  void draw(Canvas canvas) =>
      Piece(_picture ??= _record(), images, _shift).draw(canvas);

  ui.Picture _record() {
    final recorder = ui.PictureRecorder();
    _painter.paint(Canvas(recorder), shape);
    return recorder.endRecording();
  }

  /// Image of the whole board with the scale that it was made for and its
  /// corner in the picture.
  ({ui.Image image, double scale, Offset corner})? _image;

  static const double _longest = 4096;
  static const double _largest = 12e6;

  /// Draws it as an image, which is much faster but not as sharp. `false` if
  /// that would be too large. [scale] are the pixels per unit of the page.
  bool drawImage(Canvas canvas, double scale) {
    final size = bounds.size * scale;
    if (size.isEmpty ||
        size.longestSide > _longest ||
        size.width * size.height > _largest) {
      return false;
    }
    if (_image?.scale != scale) {
      forgetImage();
      _image = _imageOf(bounds.shift(-_shift), scale);
    }
    final (:image, scale: _, :corner) = _image!;
    final place = (corner + _shift) * scale;
    canvas
      ..save()
      ..scale(1 / scale)
      ..drawImage(
        image,
        Offset(place.dx.roundToDouble(), place.dy.roundToDouble()),
        Paint(),
      )
      ..restore();
    return true;
  }

  ({ui.Image image, double scale, Offset corner}) _imageOf(
    Rect area,
    double scale,
  ) {
    final left = (area.left * scale).floorToDouble();
    final top = (area.top * scale).floorToDouble();
    final recorder = ui.PictureRecorder();
    Canvas(recorder)
      ..translate(-left, -top)
      ..scale(scale)
      ..drawPicture(_picture ??= _record());
    final picture = recorder.endRecording();
    final image = picture.toImageSync(
      (area.right * scale - left).ceil(),
      (area.bottom * scale - top).ceil(),
    );
    picture.dispose();
    return (image: image, scale: scale, corner: Offset(left, top) / scale);
  }

  void forgetImage() {
    _image?.image.dispose();
    _image = null;
  }

  void dispose() {
    _picture?.dispose();
    forgetImage();
  }
}

/// Parts of [page] that look different in another state of it.
class _ChangedAreas {
  _ChangedAreas(this.page, this.painter);

  final PenpotPage page;
  final ShapePainter painter;
  final List<Rect> areas = [];

  /// Every shape that is different in [other] or does not exist there.
  void addChanges(PenpotPage other) {
    if (page.glideSince(other) case (:final glide, way: _)) {
      glide.roots.forEach(add);
      return;
    }
    final changes = page.changedSince(other);
    final whole = <String>{};
    for (final shape in changes) {
      final old = other[shape.id];
      if (old != null && _onlyHasOtherChildren(shape, old)) {
        _addOrder(shape.children, old.children);
      } else {
        whole.add(shape.id);
      }
    }
    for (final shape in changes) {
      if (!whole.contains(shape.id)) continue;
      // With the whole board, its content is there too.
      final isInside =
          whole.contains(shape.parentId) ||
          page.ancestorsOf(shape.id).any((a) => whole.contains(a.id));
      if (!isInside) add(shape.id);
    }
  }

  /// Everything else about the board looks as before. Then only what has come
  /// or gone counts, not the whole board.
  static bool _onlyHasOtherChildren(Shape shape, Shape old) {
    if (shape.isRoot) return true;
    if (shape.movedSince(old) != null ||
        shape.type != ShapeType.frame && shape.type != ShapeType.group ||
        shape.isMaskedGroup) {
      return false;
    }
    final (now, before) = (shape.json, old.json);
    return now.length == before.length &&
        now.entries.every(
          (entry) =>
              entry.key == 'shapes' || sameJson(entry.value, before[entry.key]),
        );
  }

  /// Children that only exist in [mine] or are at another place there.
  void _addOrder(List<String> mine, List<String> others) {
    if (listEquals(mine, others)) return;
    final (here, there) = (mine.toSet(), others.toSet());
    final (stayed, before) = (
      mine.where(there.contains).toList(),
      others.where(here.contains).toList(),
    );
    for (final id in here.difference(there)) {
      add(id);
    }
    for (final (i, id) in stayed.indexed) {
      if (before[i] != id) add(id);
    }
  }

  /// Where the shape [id] can be seen.
  void add(String id) {
    final shape = page[id];
    if (shape == null || shape.hidden) return;
    var area = painter.visualBounds(shape);
    for (final ancestor in page.ancestorsOf(id)) {
      if (ancestor.hidden) return;
      if (ancestor.type == ShapeType.frame && ancestor.clipsContent) {
        area = area.intersect(painter.visualBounds(ancestor));
        if (area.isEmpty) return;
      }
      // Its shadow or its blur changes with it.
      if (ancestor.shadows.isNotEmpty || ancestor.layerBlur > 0) {
        area = area.expandToInclude(painter.visualBounds(ancestor));
      }
    }
    areas.add(area);
  }

  /// With everything that shows one of the areas as its blurred background.
  List<Rect> withBlurs() {
    if (areas.length > 200) {
      final all = areas.reduce((a, b) => a.expandToInclude(b));
      areas
        ..clear()
        ..add(all);
    }
    final open = [
      for (final shape in page.objects.having(ShapeTrait.blursBackdrop))
        (shape.id, painter.blurredArea(shape)),
    ];
    // One can show another one.
    for (var known = -1; known != areas.length && areas.isNotEmpty;) {
      known = areas.length;
      open.removeWhere((blurred) {
        final affected = areas.any(blurred.$2.overlaps);
        if (affected) add(blurred.$1);
        return affected;
      });
    }
    return areas;
  }
}

class _Repaint extends ChangeNotifier {
  void ping() => notifyListeners();
}

class _PagePainter extends CustomPainter {
  _PagePainter(this.renderer, this.page, this.camera, this.skipId, this.ratio)
    : super(repaint: Listenable.merge([camera, renderer._repaint]));

  final DartUiRenderer renderer;
  final PenpotPage page;
  final ValueListenable<Camera> camera;
  final String? skipId;

  /// Pixels per logical one.
  final double ratio;

  @override
  void paint(Canvas canvas, Size size) => renderer.paint(
    canvas,
    size,
    page,
    camera.value,
    skipId: skipId,
    ratio: ratio,
  );

  @override
  bool shouldRepaint(_PagePainter oldDelegate) =>
      !identical(page, oldDelegate.page) ||
      !identical(camera, oldDelegate.camera) ||
      skipId != oldDelegate.skipId ||
      ratio != oldDelegate.ratio;
}

/// A single board in the view mode.
class _BoardPainter extends CustomPainter {
  _BoardPainter(
    this.images,
    this.page,
    this.boardId,
    this.zoom,
    Listenable repaint,
  ) : super(repaint: repaint);

  final ImageStore images;
  final PenpotPage page;
  final String boardId;
  final double zoom;

  @override
  void paint(Canvas canvas, Size size) {
    final board = page[boardId];
    if (board == null) return;
    canvas
      ..scale(zoom)
      ..translate(-board.selrect.left, -board.selrect.top);
    // A hidden board can be opened too.
    final shown = board.hidden
        ? page.withShapes({
            boardId: board.patched(const {'hidden': false}),
          })
        : page;
    ShapePainter(shown, images).paint(canvas, shown[boardId]!);
  }

  @override
  bool shouldRepaint(_BoardPainter oldDelegate) =>
      !identical(page, oldDelegate.page) ||
      boardId != oldDelegate.boardId ||
      zoom != oldDelegate.zoom;
}
