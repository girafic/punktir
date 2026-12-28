import 'dart:math' as math;

/// Decides from how long the screen takes whether a page is drawn directly or
/// from tiles, see `TileCache`.
///
/// Drawing directly is always sharp, so that is how every page starts. Only one
/// that is too slow gets tiles. Seen up close, there is less to draw, so there
/// it is tried directly again.
class TilePolicy {
  /// Milliseconds for one frame that are too many if it stays like that.
  static const double _slow = 14;

  /// This is too much even once.
  static const double _verySlow = 50;

  /// A first frame also loads fonts and images.
  static const double _first = 250;

  /// Drawing directly is all right again from here on.
  static const double _fast = 10;

  /// From this zoom on, the page is drawn directly.
  double _directFrom = 0;

  /// From here on it can be tried.
  double _tryFrom = 0;
  bool _isTrial = false;
  bool _isFirst = true;
  int _slowOnes = 0;

  /// Zoom of the frames drawn directly that have not been measured yet.
  final Map<int, double> _open = {};

  bool usesTiles(double zoom) => zoom < _directFrom;

  /// Whether the page has ever needed tiles.
  bool get isHeavy => _directFrom > 0;

  void reset() {
    _directFrom = 0;
    _tryFrom = 0;
    _isTrial = false;
    _isFirst = true;
    _slowOnes = 0;
    _open.clear();
  }

  /// There is so much on the page that nobody has to try first.
  void expectSlow() => _directFrom = double.infinity;

  /// The page was drawn directly in the frame number [frame].
  void drew(int frame, double zoom) {
    if (_open.length > 600) _open.clear();
    _open[frame] = zoom;
  }

  /// The screen needed [time] milliseconds for it. `true` if tiles are used
  /// from now on.
  bool measured(int frame, double time) {
    final zoom = _open.remove(frame);
    if (zoom == null) return false;
    final (isFirst, isTrial) = (_isFirst, _isTrial);
    _isFirst = false;
    _isTrial = false;
    _slowOnes = time > _slow ? _slowOnes + 1 : 0;
    final isTooSlow =
        _slowOnes > 2 ||
        time > (isFirst ? _first : _verySlow) ||
        isTrial && time > _fast;
    if (!isTooSlow || usesTiles(zoom)) return false;
    _directFrom = double.infinity;
    _tryFrom = math.max(_tryFrom, zoom * 1.5);
    _slowOnes = 0;
    _open.clear();
    return true;
  }

  /// Everything is done at [zoom], and a tile took [cost] milliseconds there.
  /// `true` if the page is drawn directly from now on.
  bool settled(double zoom, double cost) {
    if (!usesTiles(zoom) || zoom < _tryFrom || cost > 4) return false;
    _directFrom = zoom;
    _isTrial = true;
    return true;
  }
}
