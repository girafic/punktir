import 'dart:math' as math;
import 'dart:ui';

import '../model/paint_source.dart';
import 'outline.dart';

/// Stroke of a rectangle whose sides have different widths, as an area.
///
/// Follows `per_side_geometry` in Penpot's `render-wasm/src/render/strokes.rs`,
/// which follows the borders of CSS: thin and thick sides merge at the corners,
/// dashes and dots fit completely on every side.
class SideStrokes {
  SideStrokes._(this.band, this._pattern, this._wedges, this._trims);

  /// Sides in the order top, right, bottom, left.
  ///
  /// [radii] count clockwise from the top left corner. [profile] is the
  /// greatest width per side across all strokes of the shape, see [profileOf].
  factory SideStrokes.of(
    Rect rect,
    List<double> radii,
    StrokeSpec stroke, {
    List<double>? profile,
  }) {
    final widths = stroke.sides!;
    // If several strokes share a frame, it determines the radii as a whole,
    // even on the sides that this one does not draw.
    final [top, right, bottom, left] = [
      for (var side = 0; side < 4; side++)
        widths[side] > 0 ? widths[side] : profile?[side] ?? 0.0,
    ];
    final (out, into) = switch (stroke.alignment) {
      StrokeAlignment.inner => (0.0, 1.0),
      StrokeAlignment.center => (0.5, 0.5),
      StrokeAlignment.outer => (1.0, 0.0),
    };
    final outer = Rect.fromLTRB(
      rect.left - left * out,
      rect.top - top * out,
      rect.right + right * out,
      rect.bottom + bottom * out,
    );
    final inner = Rect.fromLTRB(
      rect.left + left * into,
      rect.top + top * into,
      rect.right - right * into,
      rect.bottom - bottom * into,
    );
    // If the sides are wider than the rectangle, everything is filled.
    final hollow = inner.width > 0 && inner.height > 0;

    // At every corner, the two sides that meet there count.
    final corners = [
      (left, top),
      (right, top),
      (right, bottom),
      (left, bottom),
    ];
    double grown(double radius, double by) => radius > 0 ? radius + by : 0;
    double shrunk(double radius, double by) => math.max(0, radius - by);
    final outerRadii = [
      for (final (i, (dx, dy)) in corners.indexed)
        Radius.elliptical(grown(radii[i], dx * out), grown(radii[i], dy * out)),
    ];
    final innerRadii = [
      for (final (i, (dx, dy)) in corners.indexed)
        Radius.elliptical(
          shrunk(radii[i], dx * into),
          shrunk(radii[i], dy * into),
        ),
    ];
    final band = Outline(isEvenOdd: true)
      ..addRRect(_rounded(outer, outerRadii));
    if (hollow) band.addRRect(_rounded(inner, innerRadii));

    final rounded = radii.any((r) => r > 0);
    final pattern = stroke.style == StrokeStyle.solid || !hollow
        ? null
        : _patterns(stroke, rect, outer, inner, rounded ? innerRadii : null);
    return SideStrokes._(
      band,
      pattern,
      profile == null ? null : _wedgesOf(outer, outerRadii, profile, widths),
      // Straight stripes fill the frame exactly, radii and dots stick out of
      // it.
      rounded || stroke.style == StrokeStyle.dotted,
    );
  }

  /// The whole frame without a pattern.
  final Outline band;

  /// Dashes or dots, `null` for a solid stroke.
  final Outline? _pattern;

  /// Share of this stroke in the corners if several share the frame.
  final Outline? _wedges;
  final bool _trims;

  /// Greatest width per side if several strokes have different sides. They meet
  /// at the corners on the diagonal then.
  static List<double>? profileOf(Iterable<StrokeSpec> strokes) {
    final sided = [for (final stroke in strokes) ?stroke.sides];
    if (sided.length < 2) return null;
    return [
      for (var side = 0; side < 4; side++)
        sided.map((widths) => widths[side]).reduce(math.max),
    ];
  }

  /// Area that is colored, and what it is limited to.
  ({Outline shape, List<Outline> clips}) get parts => (
    shape: _pattern ?? band,
    clips: [?_wedges, if (_pattern != null && _trims) band],
  );

  void draw(Canvas canvas, Paint paint) {
    final (:shape, :clips) = parts;
    canvas.save();
    for (final clip in clips) {
      canvas.clipPath(clip.path);
    }
    canvas
      ..drawPath(shape.path, paint)
      ..restore();
  }

  /// What is really colored, for tests.
  Path get outline {
    final (:shape, :clips) = parts;
    return clips.fold(
      shape.path,
      (path, clip) => Path.combine(PathOperation.intersect, path, clip.path),
    );
  }

  static RRect _rounded(Rect rect, List<Radius> radii) =>
      RRect.fromRectAndCorners(
        rect,
        topLeft: radii[0],
        topRight: radii[1],
        bottomRight: radii[2],
        bottomLeft: radii[3],
      );

  // --- Dashes and dots ----------------------------------------------------

  static Outline _patterns(
    StrokeSpec stroke,
    Rect rect,
    Rect outer,
    Rect inner,
    List<Radius>? innerRadii,
  ) {
    final result = Outline();
    final dotted = stroke.style == StrokeStyle.dotted;
    for (var side = 0; side < 4; side++) {
      final width = stroke.sides![side];
      if (width <= 0) continue;
      // Middle of the line across the side. Inside and outside, dots sit on the
      // edge, the frame then cuts them into semicircles.
      final shift = switch (stroke.alignment) {
        StrokeAlignment.inner when !dotted => -width / 2,
        StrokeAlignment.outer when !dotted => width / 2,
        _ => 0.0,
      };
      // Clockwise, the way the corners count.
      final (start, step) = switch (side) {
        0 => (Offset(outer.left, rect.top - shift), const Offset(1, 0)),
        1 => (Offset(rect.right + shift, outer.top), const Offset(0, 1)),
        2 => (Offset(outer.right, rect.bottom + shift), const Offset(-1, 0)),
        _ => (Offset(rect.left - shift, outer.bottom), const Offset(0, -1)),
      };
      final length = side.isEven ? outer.width : outer.height;
      if (dotted) {
        final radius = stroke.alignment == StrokeAlignment.center
            ? width / 2
            : width;
        for (final at in fittedDots(length, width + 5)) {
          result.addCircle(start + step * at, radius);
        }
      } else {
        final across = Offset(step.dy.abs(), step.dx.abs()) * (width / 2);
        for (final (from, to) in fittedDashes(length, stroke.dashes(width))) {
          final a = start + step * from;
          final b = start + step * to;
          result.addRect(Rect.fromPoints(a - across, b + across));
        }
      }
    }
    // The corners of a rounded frame are solid, as in the browser. Dots must
    // not merge into one area.
    if (innerRadii != null && !dotted) {
      for (var side = 0; side < 4; side++) {
        final radius = innerRadii[side];
        if (radius.x <= 0 && radius.y <= 0) continue;
        final onLeft = side == 0 || side == 3;
        final onTop = side < 2;
        final patch = Rect.fromLTRB(
          onLeft ? outer.left : inner.right - radius.x,
          onTop ? outer.top : inner.bottom - radius.y,
          onLeft ? inner.left + radius.x : outer.right,
          onTop ? inner.top + radius.y : outer.bottom,
        );
        if (patch.width > 0 && patch.height > 0) result.addRect(patch);
      }
    }
    return result;
  }

  // --- Corners ------------------------------------------------------------

  /// Wedges of the sides that this stroke draws. `null` if it fills the frame
  /// completely anyway.
  static Outline? _wedgesOf(
    Rect outer,
    List<Radius> radii,
    List<double> profile,
    List<double> widths,
  ) {
    var same = true;
    for (var side = 0; side < 4; side++) {
      if (widths[side] != profile[side]) same = false;
    }
    if (same) return null;
    final result = Outline();
    for (var side = 0; side < 4; side++) {
      if (widths[side] <= 0) continue;
      final next = (side + 1) % 4;
      final own = profile[side];
      final before = profile[(side + 3) % 4];
      final after = profile[next];
      // For the radius, one value counts along the side and the other across
      // it.
      (double, double) corner(Radius r) =>
          side.isEven ? (r.x, r.y) : (r.y, r.x);
      final lead = corner(radii[side]);
      final trail = corner(radii[next]);
      // Radii reach deeper than the side is thick.
      final depth = own + math.max(lead.$2, trail.$2);
      final (aOut, aIn) = _miter(lead, own, before, depth);
      final (bOut, bIn) = _miter(trail, own, after, depth);
      result.addPolygon(switch (side) {
        0 => [
          Offset(outer.left + aOut, outer.top),
          Offset(outer.right - bOut, outer.top),
          Offset(outer.right - bIn, outer.top + depth),
          Offset(outer.left + aIn, outer.top + depth),
        ],
        1 => [
          Offset(outer.right, outer.top + aOut),
          Offset(outer.right, outer.bottom - bOut),
          Offset(outer.right - depth, outer.bottom - bIn),
          Offset(outer.right - depth, outer.top + aIn),
        ],
        2 => [
          Offset(outer.right - aOut, outer.bottom),
          Offset(outer.left + bOut, outer.bottom),
          Offset(outer.left + bIn, outer.bottom - depth),
          Offset(outer.right - aIn, outer.bottom - depth),
        ],
        _ => [
          Offset(outer.left, outer.bottom - aOut),
          Offset(outer.left, outer.top + bOut),
          Offset(outer.left + depth, outer.top + bIn),
          Offset(outer.left + depth, outer.bottom - aIn),
        ],
      });
    }
    return result;
  }

  /// Where the miter lies at the outer edge and at the depth [depth]. It runs
  /// through the center of the radius.
  static (double, double) _miter(
    (double, double) radius,
    double own,
    double adjacent,
    double depth,
  ) {
    if (own <= 0) return (0, adjacent);
    // Without a neighbor, the corner belongs to this side completely.
    final (along, across) = adjacent > 0 ? radius : (0.0, 0.0);
    final slope = adjacent / own;
    return (along - across * slope, along - (across - depth) * slope);
  }
}

/// Dashes after [pattern] on a segment, stretched so that it starts and ends
/// with a dash.
Iterable<(double from, double to)> fittedDashes(
  double length,
  List<double> pattern,
) sync* {
  if (length <= 0) return;
  final period = pattern.fold(0.0, (sum, run) => sum + math.max(0, run));
  final first = pattern.first;
  var scale = 1.0;
  if (period > 0 && first > 0) {
    final repeats = math.max(0, ((length - first) / period).round());
    scale = length / (repeats * period + first);
  }
  // Finer than one can see.
  if (period < 0.05) {
    yield (0, length);
    return;
  }
  var at = 0.0;
  for (var i = 0; at < length - 1e-6; i++) {
    final run = math.max(0.0, pattern[i % pattern.length]) * scale;
    if (i.isEven && run > 0) yield (at, math.min(at + run, length));
    at += run;
  }
}

/// Dots at a distance of about [advance], one at each end.
Iterable<double> fittedDots(double length, double advance) sync* {
  if (length <= 0 || advance <= 0) return;
  final gaps = math.max(1, (length / advance).round());
  for (var i = 0; i <= gaps; i++) {
    yield length * i / gaps;
  }
}
