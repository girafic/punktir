import 'dart:ui';

import '../format/json_utils.dart';
import '../model/document.dart';
import '../model/shape.dart';
import 'shape_painter.dart';

/// Picture of something and the images it needs. It has been moved by [shift]
/// since then.
class Piece {
  const Piece(this.picture, this.images, [this.shift = Offset.zero]);

  final Picture picture;
  final Set<String> images;
  final Offset shift;

  Piece moved(Offset way) => Piece(picture, images, shift + way);

  void draw(Canvas canvas) {
    if (shift == Offset.zero) return canvas.drawPicture(picture);
    canvas
      ..save()
      ..translate(shift.dx, shift.dy)
      ..drawPicture(picture)
      ..restore();
  }
}

/// What stays from one state of a page to the next: how far every shape
/// reaches, and pictures of everything that consists of several shapes. When
/// something changes, only what it is in is recorded again, with the pictures
/// of all the rest. What only moves as a whole keeps its picture.
class PieceCache {
  /// Fewer shapes than this are drawn one by one.
  static const int smallest = 8;

  PenpotPage? _page;
  final Map<String, Rect> bounds = {};
  final Map<String, ({int count, bool blursBackdrop})> _weights = {};
  final Map<String, Piece> _pieces = {};

  /// Blurred backgrounds with the area that they show.
  final Map<String, (Rect, Piece)> _backdrops = {};

  /// How far whole subtrees were moved in the last step, with every shape in
  /// them.
  final Map<String, Offset> _moved = {};

  /// The same for a step of which it is known without looking.
  ({PageGlide glide, Offset way})? _glide;

  /// Recordings so far, for tests.
  int recorded = 0;

  bool get hasBackdrops => _backdrops.isNotEmpty;

  /// How far the shape [id] was moved in the last step with everything in it,
  /// `null` if more has changed.
  Offset? wayOf(String id) => switch (_glide) {
    (:final glide, :final way) when glide.ids.contains(id) => way,
    _ => _moved[id],
  };

  /// Continues with [page], a later or earlier state of the same page.
  void follow(PenpotPage page) {
    final before = _page;
    _page = page;
    _moved.clear();
    _glide = null;
    if (before == null || identical(before, page)) return;
    if (page.glideSince(before) case final known?) {
      _glide = known;
      final done = <String>{};
      for (final root in known.glide.roots) {
        if (page[root]?.parentId case final parent?) {
          _forget(parent, page, done);
        }
      }
      for (final id in known.glide.ids) {
        _shift(id, known.way);
      }
      return;
    }
    final changed = page.changedSince(before);
    final (was, now) = (<String>{}, <String>{});
    for (final shape in changed) {
      if (page.movedAlong(shape, before)) continue;
      final old = before[shape.id];
      final way = old == null ? null : shape.movedSince(old);
      if (way == null || !_moves(shape, way, page, before)) continue;
      _forget(old!.parentId, before, was);
      _forget(shape.parentId, page, now);
    }
    for (final shape in changed) {
      if (_moved.containsKey(shape.id)) continue;
      _forget(shape.id, before, was);
      _forget(shape.id, page, now);
    }
    for (final shape in page.goneSince(before)) {
      _forget(shape.id, before, was);
    }
    _moved.forEach(_shift);
  }

  void _shift(String id, Offset way) {
    if (bounds[id] case final known?) bounds[id] = known.shift(way);
    if (_pieces[id] case final known?) _pieces[id] = known.moved(way);
  }

  /// Whether everything in [shape] was moved by [way], then it is remembered.
  bool _moves(Shape shape, Offset way, PenpotPage page, PenpotPage before) {
    final ids = <String>[];
    for (final part in page.subtreeOf(shape.id)) {
      final old = before[part.id];
      final own = old == null ? null : part.movedSince(old);
      if (own == null || (own - way).distanceSquared > 1e-12) return false;
      ids.add(part.id);
    }
    for (final id in ids) {
      _moved[id] = way;
    }
    return true;
  }

  /// [id] and everything it is in.
  void _forget(String id, PenpotPage page, Set<String> done) {
    var current = id;
    while (current != kRootId && done.add(current)) {
      bounds.remove(current);
      _weights.remove(current);
      _pieces.remove(current)?.picture.dispose();
      final parent = page[current]?.parentId;
      if (parent == null) return;
      current = parent;
    }
  }

  /// In [areas], something looks different, so what shows them does too.
  void touch(List<Rect> areas) => _dropBackdrops(
    (backdrop) => areas.any(backdrop.$1.overlaps),
  );

  /// The page has another color.
  void forgetBackdrops() => _dropBackdrops((_) => true);

  void _dropBackdrops(bool Function((Rect, Piece) backdrop) test) =>
      _backdrops.removeWhere((_, backdrop) {
        final affected = test(backdrop);
        if (affected) backdrop.$2.picture.dispose();
        return affected;
      });

  /// Everything with the image [mediaId].
  void forgetImage(String mediaId) {
    _pieces.removeWhere((_, piece) {
      final affected = piece.images.contains(mediaId);
      if (affected) piece.picture.dispose();
      return affected;
    });
    _dropBackdrops((backdrop) => backdrop.$2.images.contains(mediaId));
  }

  void clear() {
    _page = null;
    _glide = null;
    bounds.clear();
    _weights.clear();
    _moved.clear();
    for (final piece in _pieces.values) {
      piece.picture.dispose();
    }
    _pieces.clear();
    forgetBackdrops();
  }

  /// The picture of [shape], new with [record] if there is none yet. `null` if
  /// it is not worth it, or if the shape shows what lies behind it.
  Piece? of(Shape shape, PenpotPage page, Piece Function() record) {
    if (!shape.isContainer) return null;
    if (_pieces[shape.id] case final known?) return known;
    final weight = _weightOf(shape, page);
    if (weight.count < smallest || weight.blursBackdrop) return null;
    recorded++;
    return _pieces[shape.id] = record();
  }

  /// The blurred background of [shape], which shows [area].
  Piece backdropOf(Shape shape, Rect area, Piece Function() record) {
    final (_, piece) = _backdrops[shape.id] ??= (area, record());
    return piece;
  }

  /// Whether a background is blurred in [shape].
  bool blursBackdrop(Shape shape, PenpotPage page) =>
      _weightOf(shape, page).blursBackdrop;

  /// Visible shapes in [shape], itself included.
  int countIn(Shape shape, PenpotPage page) => _weightOf(shape, page).count;

  ({int count, bool blursBackdrop}) _weightOf(Shape shape, PenpotPage page) =>
      _weights[shape.id] ??= _weigh(shape, page);

  ({int count, bool blursBackdrop}) _weigh(Shape shape, PenpotPage page) {
    if (shape.hidden) return (count: 0, blursBackdrop: false);
    var count = 1;
    var blurs = ShapePainter.blursBackdrop(shape);
    if (shape.isContainer) {
      for (final id in shape.children) {
        final child = page[id];
        if (child == null) continue;
        final weight = _weightOf(child, page);
        count += weight.count;
        blurs = blurs || weight.blursBackdrop;
      }
    }
    return (count: count, blursBackdrop: blurs);
  }
}
