import 'dart:async';
import 'dart:math' as math;
import 'dart:ui' as ui;

import 'package:flutter/foundation.dart';
import 'package:flutter/painting.dart';

import 'camera.dart';

/// Column and row of a tile, counted from the origin of the page.
typedef TilePlace = (int, int);

/// The page as finished images, for pages that take too long to be drawn for
/// every frame. As in Penpot's own renderer, they are tiles of 512 pixels.
///
/// Every zoom level has its own tiles. While zooming, the ones there are get
/// scaled, the sharp ones follow once the view stands still. A small overview
/// of the whole page is always there, so nothing is ever empty.
///
/// What has changed since a tile was made is drawn directly on top until a new
/// one is ready.
class TileCache {
  TileCache({
    required this.draw,
    required this.onReady,
    this.onSettled,
    this.budget = 256 * 1024 * 1024,
  });

  /// In pixels of the screen.
  static const int side = 512;

  /// Longest side of the overview in pixels.
  static const double _overviewSide = 2048;

  /// The view stands still when nothing has moved for this long.
  static const int _still = 140;

  /// This long after the last change, new tiles are made.
  static const int _calm = 250;

  /// This long after it, the overview is brought up to date as well. It takes
  /// too long to do that after every step of an edit up close.
  static const int _idle = 1000;

  /// Tiles that take longer than this wait until the view stands still.
  static const double _costly = 6;

  /// Draws the shapes that touch the area, in units of the page. Only for a
  /// tile it has to be exact.
  final void Function(Canvas canvas, Rect area, {required bool isExact}) draw;

  /// Something is there that should be seen.
  final VoidCallback onReady;

  /// Nothing more is left to do for the current view.
  final VoidCallback? onSettled;

  /// Bytes for all tiles together.
  final int budget;

  final Map<double, Map<TilePlace, _Tile>> _levels = {};
  final Stopwatch _clock = Stopwatch()..start();

  Color _ground = const Color(0xFFFFFFFF);

  /// Outside of it, the page is empty.
  Rect _content = Rect.zero;

  double _scale = 0;

  /// Visible part in pixels, seen from the origin of the page.
  Rect _view = Rect.zero;

  int _paints = 0;
  int _movedAt = -_still;
  int _zoomedAt = -_still;
  int _touchedAt = -_calm;
  int _resumesAt = 0;

  /// Whether the tiles are what is seen at the moment.
  bool _isOn = false;

  /// Whether nobody wants to see any.
  bool _isResting = false;

  double _overviewScale = 0;
  Rect _overviewArea = Rect.zero;

  _Tile? _rendering;
  Rect? _staleMeanwhile;
  bool _oldMeanwhile = false;
  bool _isBusy = false;
  bool _isDisposed = false;
  int _generation = 0;
  Timer? _timer;
  double _cost = 0;

  bool get isEmpty => _levels.isEmpty;

  /// Whether the overview shows the page as it is now.
  bool get isUpToDate =>
      _levels[_overviewScale]?.values.every((tile) => !tile.isOutdated) ?? true;

  /// Tiles made so far, for tests and measurements.
  int made = 0;

  int get bytes => _tiles.where((tile) => tile.image != null).length * _bytes;
  static const int _bytes = side * side * 4;

  Iterable<_Tile> get _tiles => _levels.values.expand((level) => level.values);

  /// Average time that a tile of the visible part took, in milliseconds.
  double get cost {
    final level = _levels[_scale];
    final costs = [
      for (final place in _places(_view, _scale)) ?level?[place]?.cost,
    ];
    return costs.isEmpty ? 0 : costs.reduce((a, b) => a + b) / costs.length;
  }

  /// The tiles lie on whole pixels, so everything beside them has to as well.
  static Offset snapped(Offset pan, double ratio) =>
      _inPixels(pan, ratio) / ratio;

  static Offset _inPixels(Offset pan, double ratio) => Offset(
    (pan.dx * ratio).roundToDouble(),
    (pan.dy * ratio).roundToDouble(),
  );

  // --- Changes -------------------------------------------------------------

  /// In [areas] of the page, something looks different now.
  void touch(Iterable<Rect> areas) {
    if (isEmpty || areas.isEmpty) return;
    _touchedAt = _now;
    for (final MapEntry(key: scale, value: level) in _levels.entries) {
      final isKept = scale == _scale || scale == _overviewScale;
      final gone = <TilePlace>[];
      for (final MapEntry(key: place, value: tile) in level.entries) {
        final own = _areaOf(place, scale);
        Rect? stale;
        for (final area in areas) {
          if (!area.overlaps(own)) continue;
          final part = area.intersect(own);
          stale = stale?.expandToInclude(part) ?? part;
        }
        if (stale == null) continue;
        if (!isKept) {
          gone.add(place);
          continue;
        }
        tile.stale = tile.stale?.expandToInclude(stale) ?? stale;
        if (identical(tile, _rendering)) {
          _staleMeanwhile = _staleMeanwhile?.expandToInclude(stale) ?? stale;
        }
      }
      for (final place in gone) {
        level.remove(place)?.dispose();
      }
    }
    _wake();
  }

  /// Everything can look a bit different, because an image has arrived for
  /// example. The tiles stay until there are new ones.
  void refresh() {
    if (isEmpty) return;
    _touchedAt = _now;
    _levels.removeWhere((scale, level) {
      if (scale == _scale || scale == _overviewScale) return false;
      for (final tile in level.values) {
        tile.dispose();
      }
      return true;
    });
    for (final tile in _tiles) {
      tile.isOld = true;
    }
    if (_rendering != null) _oldMeanwhile = true;
    _wake();
  }

  void clear() {
    _generation++;
    _timer?.cancel();
    _timer = null;
    for (final tile in _tiles) {
      tile.dispose();
    }
    _levels.clear();
    _isOn = false;
    _scale = 0;
    _overviewScale = 0;
    _cost = 0;
  }

  /// The page is being drawn directly.
  void rest() {
    _isOn = false;
    _isResting = true;
    _timer?.cancel();
    _timer = null;
  }

  void dispose() {
    _isDisposed = true;
    clear();
  }

  // --- Drawing --------------------------------------------------------------

  /// Draws the visible part, [ratio] are the pixels per logical one. `false` as
  /// long as there is not enough for that, then the page has to be drawn
  /// directly.
  bool paint(
    Canvas canvas,
    Size size,
    Camera camera, {
    required double ratio,
    required Color ground,
    required Rect content,
  }) {
    _isResting = false;
    if (ground != _ground) {
      _ground = ground;
      refresh();
    }
    _content = content;
    final scale = camera.zoom * ratio;
    final origin = _inPixels(camera.pan, ratio);
    final view = -origin & size * ratio;
    final isFirst = _scale == 0;
    final moves = !isFirst && (view != _view || scale != _scale);
    if (moves) _movedAt = _now;
    if (moves && scale != _scale) _zoomedAt = _now;
    _scale = scale;
    _view = view;
    _paints++;
    _planOverview(ratio);
    _wake();

    final level = _levels[scale] ?? const {};
    final places = _places(view, scale);
    final holes = [
      for (final place in places)
        if (level[place]?.image == null) _pixelsOf(place),
    ];
    if (!_isOn) {
      final isWhole =
          holes.isEmpty && !places.any((place) => level[place]!.stale != null);
      if (!isWhole && !(moves && _hasOverview)) return false;
      _isOn = true;
    }

    // From here on in pixels, seen from the corner of the canvas.
    final direct = <Rect>[];
    canvas
      ..save()
      ..scale(1 / ratio);
    if (holes.isNotEmpty) {
      for (final other in _others(scale)) {
        _paintScaled(canvas, other, origin, holes, direct);
      }
      // What was moved out of the overview is in none of them.
      final factor = _overviewScale / scale;
      final overview = _levels[_overviewScale];
      for (final hole in holes) {
        final isKnown = _places(
          _scaled(hole, factor),
          _overviewScale,
        ).every((place) => overview?[place]?.image != null);
        if (!isKnown) direct.add(hole.intersect(view));
      }
    }
    final plain = Paint()..isAntiAlias = false;
    for (final place in places) {
      final tile = level[place];
      final image = tile?.image;
      if (tile == null || image == null) continue;
      tile.usedAt = _paints;
      canvas.drawImage(image, _pixelsOf(place).topLeft + origin, plain);
      if (tile.stale case final stale?) {
        final part = _scaled(stale, scale).intersect(view);
        if (!part.isEmpty) direct.add(part);
      }
    }
    for (final area in _joined(direct)) {
      // Smooth edges reach into the next pixel.
      final pixels = Rect.fromLTRB(
        area.left.floorToDouble() - 1,
        area.top.floorToDouble() - 1,
        area.right.ceilToDouble() + 1,
        area.bottom.ceilToDouble() + 1,
      );
      canvas
        ..save()
        ..clipRect(pixels.shift(origin), doAntiAlias: false)
        ..drawColor(ground, BlendMode.src)
        ..translate(origin.dx, origin.dy)
        ..scale(scale);
      draw(canvas, _scaled(pixels, 1 / scale), isExact: false);
      canvas.restore();
    }
    canvas.restore();
    return true;
  }

  /// Other zoom levels, the most similar one last.
  List<double> _others(double scale) {
    double distance(double other) => (math.log(other / scale)).abs();
    final near = [
      for (final other in _levels.keys)
        if (other != scale &&
            other != _overviewScale &&
            other > scale / 16 &&
            other < scale * 8)
          other,
    ]..sort((a, b) => distance(b).compareTo(distance(a)));
    return [
      if (_overviewScale != scale && _overviewScale > 0) _overviewScale,
      ...near,
    ];
  }

  void _paintScaled(
    Canvas canvas,
    double from,
    Offset origin,
    List<Rect> holes,
    List<Rect> direct,
  ) {
    final factor = _scale / from;
    final paint = Paint()
      ..isAntiAlias = false
      ..filterQuality = FilterQuality.low;
    const whole = Rect.fromLTWH(0, 0, side + 0.0, side + 0.0);
    for (final MapEntry(key: place, value: tile) in _levels[from]!.entries) {
      final image = tile.image;
      if (image == null) continue;
      final pixels = _pixelsOf(place);
      // Neighbors share their rounded edge, so there is no gap between them.
      final target = Rect.fromLTRB(
        (pixels.left * factor).roundToDouble(),
        (pixels.top * factor).roundToDouble(),
        (pixels.right * factor).roundToDouble(),
        (pixels.bottom * factor).roundToDouble(),
      );
      if (!target.overlaps(_view) || !holes.any(target.overlaps)) continue;
      tile.usedAt = _paints;
      canvas.drawImageRect(image, whole, target.shift(origin), paint);
      if (tile.stale case final stale?) {
        // Its own pixels are larger, the old state is in those around it too.
        final part = _scaled(stale.inflate(2 / from), _scale).intersect(_view);
        if (!part.isEmpty && holes.any(part.overlaps)) direct.add(part);
      }
    }
  }

  /// Fewer areas where that hardly costs more to draw.
  static List<Rect> _joined(List<Rect> areas) {
    double sizeOf(Rect area) => area.width * area.height;
    final joined = <Rect>[];
    for (var area in areas) {
      for (var i = 0; i < joined.length; i++) {
        final both = joined[i].expandToInclude(area);
        if (sizeOf(both) > 1.3 * (sizeOf(joined[i]) + sizeOf(area))) continue;
        area = both;
        joined.removeAt(i);
        i = -1;
      }
      joined.add(area);
    }
    return joined;
  }

  static bool _contains(Rect outer, Rect inner) =>
      inner.left >= outer.left - 1 &&
      inner.top >= outer.top - 1 &&
      inner.right <= outer.right + 1 &&
      inner.bottom <= outer.bottom + 1;

  // --- Places ---------------------------------------------------------------

  static Rect _scaled(Rect area, double by) => Rect.fromLTRB(
    area.left * by,
    area.top * by,
    area.right * by,
    area.bottom * by,
  );

  static Rect _pixelsOf(TilePlace place) => Rect.fromLTWH(
    place.$1 * side + 0.0,
    place.$2 * side + 0.0,
    side + 0.0,
    side + 0.0,
  );

  static Rect _areaOf(TilePlace place, double scale) =>
      _scaled(_pixelsOf(place), 1 / scale);

  /// Tiles that [view] needs and that are not empty, from the middle outwards.
  List<TilePlace> _places(Rect view, double scale) {
    final area = view.intersect(_scaled(_content, scale));
    if (area.isEmpty) return const [];
    final middle = view.center / (side + 0.0) - const Offset(0.5, 0.5);
    double distance(TilePlace place) =>
        (Offset(place.$1 + 0.0, place.$2 + 0.0) - middle).distanceSquared;
    return [
      for (var y = (area.top / side).floor(); y * side < area.bottom; y++)
        for (var x = (area.left / side).floor(); x * side < area.right; x++)
          (x, y),
    ]..sort((a, b) => distance(a).compareTo(distance(b)));
  }

  void _planOverview(double ratio) {
    if (_content.isEmpty) return;
    final longest = math.max(_content.width, _content.height);
    final scale = math.min(ratio, _overviewSide / longest);
    if (_overviewScale > 0 &&
        _contains(_overviewArea, _content) &&
        scale < _overviewScale * 2) {
      return;
    }
    // A page that has grown a little keeps the scale.
    if (_overviewScale == 0 ||
        scale < _overviewScale / 1.5 ||
        scale >= _overviewScale * 2) {
      _overviewScale = scale;
    }
    _overviewArea = _content;
  }

  Iterable<TilePlace> get _overviewPlaces => _overviewScale == 0
      ? const []
      : _places(_scaled(_overviewArea, _overviewScale), _overviewScale);

  bool get _hasOverview => _overviewPlaces.every(
    (place) => _levels[_overviewScale]?[place]?.image != null,
  );

  // --- Making tiles ---------------------------------------------------------

  int get _now => _clock.elapsedMilliseconds;

  void _wake([int delay = 0]) {
    if (_isBusy || _isDisposed || _isResting || _paints == 0) return;
    _timer?.cancel();
    _timer = Timer(Duration(milliseconds: delay), _next);
  }

  void _next() {
    _timer = null;
    if (_isBusy || _isDisposed || _isResting || _paints == 0) return;
    final (job, wait) = _choose(_now);
    if (job case (final scale, final place)?) {
      unawaited(_make(scale, place));
    } else if (wait > 0) {
      _wake(wait);
    } else {
      if (!isUpToDate) _wake(math.max(1, _idle - _now + _touchedAt));
      if (_isOn) onSettled?.call();
    }
  }

  /// The most important tile that is missing, or how long to wait for one.
  ((double, TilePlace)?, int) _choose(int now) {
    if (now < _resumesAt) return (null, _resumesAt - now);
    final overview = _levels[_overviewScale];
    final missingOverview = _overviewPlaces
        .where((place) => overview?[place]?.image == null)
        .firstOrNull;
    if (!_isOn && missingOverview != null) {
      return ((_overviewScale, missingOverview), 0);
    }

    final still = now - _movedAt - _still;
    final calm = now - _touchedAt - _calm;
    if (now - _zoomedAt < _still) return (null, _still - now + _zoomedAt);
    if (still < 0 && _cost > _costly) return (null, -still);
    final level = _levels[_scale];
    final visible = _places(_view, _scale);
    for (final place in visible) {
      if (level?[place]?.image == null) return ((_scale, place), 0);
    }
    var wait = 0;
    for (final place in visible) {
      if (!level![place]!.isOutdated) continue;
      if (calm >= 0) return ((_scale, place), 0);
      wait = -calm;
      break;
    }

    // The rest is only for what comes next.
    if (still < 0) return (null, math.max(-still, wait));
    if (missingOverview != null) return ((_overviewScale, missingOverview), 0);
    if (wait > 0) return (null, wait);
    final around = _places(_view.inflate(side + 0.0), _scale);
    if ((around.length + (overview?.length ?? 0)) * _bytes < budget) {
      for (final place in around) {
        if (level?[place]?.image == null) return ((_scale, place), 0);
      }
    }
    if (overview == null) return (null, 0);
    for (final MapEntry(key: place, value: tile) in overview.entries) {
      if (tile.isOld ||
          tile.stale != null &&
              (tile.usedAt == _paints || now - _touchedAt >= _idle)) {
        return ((_overviewScale, place), 0);
      }
    }
    return (null, 0);
  }

  Future<void> _make(double scale, TilePlace place) async {
    final tile = (_levels[scale] ??= {})[place] ??= _Tile();
    final generation = _generation;
    _isBusy = true;
    _rendering = tile;
    _staleMeanwhile = null;
    _oldMeanwhile = false;
    final watch = Stopwatch()..start();
    ui.Image? image;
    try {
      final recorder = ui.PictureRecorder();
      final pixels = _pixelsOf(place);
      final canvas = Canvas(recorder)
        ..clipRect(Offset.zero & pixels.size)
        ..drawColor(_ground, BlendMode.src)
        ..translate(-pixels.left, -pixels.top)
        ..scale(scale);
      draw(canvas, _areaOf(place, scale), isExact: true);
      final picture = recorder.endRecording();
      image = await picture.toImage(side, side);
      picture.dispose();
    } on Object catch (error) {
      // Without a screen, in the background on tablets for example.
      debugPrint('Tile cannot be drawn: $error');
      _resumesAt = _now + 1000;
    }
    _isBusy = false;
    _rendering = null;
    if (_isDisposed ||
        generation != _generation ||
        !identical(_levels[scale]?[place], tile)) {
      image?.dispose();
    } else if (image != null) {
      made++;
      final took = watch.elapsedMicroseconds / 1000;
      _cost = _cost == 0 ? took : _cost * 0.7 + took * 0.3;
      tile
        ..image?.dispose()
        ..image = image
        ..cost = took
        ..stale = _staleMeanwhile
        ..isOld = _oldMeanwhile
        ..usedAt = _paints;
      _trim();
      if (scale == _scale && _pixelsOf(place).overlaps(_view)) _report();
    }
    _wake();
  }

  /// While the page is still drawn directly, only the finished view counts.
  void _report() {
    if (_isResting) return;
    if (!_isOn) {
      final level = _levels[_scale];
      final isWhole = _places(_view, _scale).every(
        (place) => switch (level?[place]) {
          final tile? => tile.image != null && tile.stale == null,
          null => false,
        },
      );
      if (!isWhole) return;
    }
    onReady();
  }

  /// Memory runs out, only the tiles of the last frame stay.
  void trim() => _trim(0);

  void _trim([int? most]) {
    var left = bytes - (most ?? budget);
    if (left > 0) {
      final spare = [
        for (final MapEntry(key: scale, value: level) in _levels.entries)
          if (scale != _overviewScale)
            for (final MapEntry(key: place, value: tile) in level.entries)
              if (tile.image != null && tile.usedAt < _paints)
                (scale, place, tile),
      ]..sort((a, b) => a.$3.usedAt.compareTo(b.$3.usedAt));
      for (final (scale, place, tile) in spare) {
        if (left <= 0) break;
        tile.dispose();
        _levels[scale]!.remove(place);
        left -= _bytes;
      }
    }
    _levels.removeWhere(
      (scale, level) =>
          level.isEmpty && scale != _scale && scale != _overviewScale,
    );
  }
}

class _Tile {
  ui.Image? image;

  /// What looks different by now, in units of the page.
  Rect? stale;

  /// Everything can look a bit different.
  bool isOld = false;

  double? cost;

  /// The last frame it was in.
  int usedAt = 0;

  bool get isOutdated => stale != null || isOld;

  void dispose() {
    image?.dispose();
    image = null;
  }
}
