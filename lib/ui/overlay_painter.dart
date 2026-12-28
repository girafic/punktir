import 'dart:math' as math;

import 'package:flutter/foundation.dart';
import 'package:flutter/widgets.dart';

import '../editor/expression.dart';
import '../editor/gradient_editor.dart';
import '../editor/grid_layout.dart';
import '../editor/node_path.dart';
import '../editor/node_tools.dart';
import '../editor/path_editor.dart';
import '../editor/reflow.dart';
import '../editor/resize.dart';
import '../geometry/edge.dart';
import '../model/document.dart';
import '../model/matrix2d.dart';
import '../model/path_data.dart';
import '../model/shape.dart';
import '../render/camera.dart';
import 'color_sliders.dart';
import 'theme.dart';

/// What the mouse hits on a path and where a click inserts a point.
typedef PathHover = ({PathHit hit, Offset? insertion});

/// State of the controls on the canvas that does not belong to the document.
class ViewportUiState extends ChangeNotifier {
  String? _hoverId;
  Rect? _marquee;
  int? _rotationCorner;
  ({Offset at, String text})? _badge;
  MouseCursor _cursor = SystemMouseCursors.basic;

  MouseCursor get cursor => _cursor;
  set cursor(MouseCursor value) {
    if (value == _cursor) return;
    _cursor = value;
    notifyListeners();
  }

  String? get hoverId => _hoverId;
  set hoverId(String? value) {
    if (value == _hoverId) return;
    _hoverId = value;
    notifyListeners();
  }

  /// Handle of a gradient under the pointer.
  GradientGrip? get gradientGrip => _gradientGrip;
  GradientGrip? _gradientGrip;
  set gradientGrip(GradientGrip? value) {
    if (value == _gradientGrip) return;
    _gradientGrip = value;
    notifyListeners();
  }

  PathHover? get pathHover => _pathHover;
  PathHover? _pathHover;
  set pathHover(PathHover? value) {
    if (value == null && _pathHover == null) return;
    _pathHover = value;
    notifyListeners();
  }

  /// Shows distances, while holding the Alt key and in the inspect tab.
  bool get measures => _measures;
  bool _measures = false;

  /// Element to measure to, otherwise it is the board of the selection.
  String? get measured => _measured;
  String? _measured;

  /// Where the original of a copy that is being dragged lies.
  Rect? get copiedFrom => _copiedFrom;
  Rect? _copiedFrom;

  void measure({required bool on, String? target, Rect? copiedFrom}) {
    if (on == _measures && target == _measured && copiedFrom == _copiedFrom) {
      return;
    }
    _measures = on;
    _measured = target;
    _copiedFrom = copiedFrom;
    notifyListeners();
  }

  /// Corner at which something is being rotated or can be rotated.
  int? get rotationCorner => _rotationCorner;
  set rotationCorner(int? value) {
    if (value == _rotationCorner) return;
    _rotationCorner = value;
    notifyListeners();
  }

  /// Small tag at the pointer, for example with the angle.
  ({Offset at, String text})? get badge => _badge;
  set badge(({Offset at, String text})? value) {
    if (value == _badge) return;
    _badge = value;
    notifyListeners();
  }

  /// Selection rectangle in screen coordinates.
  Rect? get marquee => _marquee;
  set marquee(Rect? value) {
    if (value == _marquee) return;
    _marquee = value;
    notifyListeners();
  }
}

/// Everything that is visible when drawing and editing a path.
class PathOverlay {
  PathOverlay.of(PathEditor editor)
    : path = editor.path,
      selection = editor.selection,
      picksSegment = editor.isPicked,
      first = editor.first,
      preview = editor.preview,
      movingHandle = editor.movingHandle,
      sketch = editor.sketch,
      tip = editor.tip == null ? null : editor.path[editor.tip!].at,
      tipHandle = editor.tipHandle;

  final NodePath path;
  final PathSelection selection;
  final bool Function(PathHit hit) picksSegment;
  final PathNode? first;
  final Edge? preview;

  /// Handle that is being dragged.
  final HandleRef? movingHandle;
  final List<Offset>? sketch;
  final Offset? tip;
  final Offset? tipHandle;
}

/// Selection, hover, board titles and selection rectangle. Drawn in screen
/// coordinates, so that lines stay equally thin at every zoom level.
class OverlayPainter extends CustomPainter {
  OverlayPainter({
    required this.page,
    required this.selection,
    required this.camera,
    required this.ui,
    required this.theme,
    required this.frame,
    required this.gradient,
    required this.pathOverlay,
    required this.gridId,
    required this.showHandles,
    required this.showSize,
    this.showNames = true,
  }) : super(repaint: Listenable.merge([camera, ui]));

  static const double titleHeight = 20;

  final PenpotPage page;
  final Set<String> selection;
  final ValueListenable<Camera> camera;
  final ViewportUiState ui;
  final PpTheme theme;
  final SelectionFrame? frame;

  /// Gradient whose color picker is open.
  final GradientHandles? gradient;

  /// When drawing and editing a path, otherwise `null`.
  final PathOverlay? pathOverlay;

  /// Board whose grid is being edited. It draws itself.
  final String? gridId;
  final bool showHandles;

  /// Tag with width and height below the selection.
  final bool showSize;

  /// Names above the boards.
  final bool showNames;

  @override
  void paint(Canvas canvas, Size size) {
    final cam = camera.value;
    final colors = theme.colors;
    canvas.clipRect(Offset.zero & size);

    for (final id in showNames ? page.root.children : const <String>[]) {
      final shape = page[id];
      if (shape == null || shape.hidden || shape.type != ShapeType.frame) {
        continue;
      }
      final rect = titleRect(shape, cam, lifted: id == gridId);
      if (rect == null || !rect.overlaps(Offset.zero & size)) continue;
      final painter = TextPainter(
        text: TextSpan(
          text: shape.name,
          style: theme.type.bodySmall.copyWith(
            color: selection.contains(id)
                ? _tint(shape)
                : const Color(0xFF8F9DA3),
          ),
        ),
        textDirection: TextDirection.ltr,
        maxLines: 1,
        ellipsis: '…',
      )..layout(maxWidth: rect.width);
      painter.paint(canvas, rect.topLeft);
      painter.dispose();
    }

    final hovered = ui.hoverId;
    if (hovered != null && !selection.contains(hovered)) {
      _outline(canvas, cam, page[hovered]);
    }
    // The border around a path is in the way when it is about its points.
    if (pathOverlay == null) {
      for (final id in selection) {
        if (id != gridId) _outline(canvas, cam, page[id]);
      }
    }
    _paintPath(canvas, cam);
    _paintGrids(canvas, cam);
    _paintHandles(canvas, cam);
    _paintSize(canvas, cam, size);
    _paintRotationHint(canvas, cam);
    _paintGradient(canvas, cam);

    final marquee = ui.marquee;
    if (marquee != null) {
      canvas.drawRect(marquee, Paint()..color = colors.accentSelect);
      canvas.drawRect(
        marquee,
        Paint()
          ..style = PaintingStyle.stroke
          ..color = colors.accentTertiary,
      );
    }
    _paintBadge(canvas);
  }

  /// Sizes and colors from Penpot's `shapes/path/editor.cljs`.
  static const Color _pathPicked = Color(0xFFF49EF7);
  static const Color _handleLine = Color(0xFF8F9DA3);

  void _paintPath(Canvas canvas, Camera cam) {
    final overlay = pathOverlay;
    if (overlay == null) return;
    final colors = theme.colors;
    final accent = colors.accentTertiary;
    final path = overlay.path;
    Paint line(Color color, [double width = 1]) => Paint()
      ..style = PaintingStyle.stroke
      ..strokeWidth = width
      ..color = color;

    void add(Path to, Edge edge) {
      final e = edge.map(cam.toScreen);
      e.isLine
          ? to.lineTo(e.b.dx, e.b.dy)
          : to.cubicTo(e.c1.dx, e.c1.dy, e.c2.dx, e.c2.dy, e.b.dx, e.b.dy);
    }

    Path drawn(Edge edge) {
      final start = cam.toScreen(edge.a);
      final result = Path()..moveTo(start.dx, start.dy);
      add(result, edge);
      return result;
    }

    final outline = Path();
    for (final part in path.parts) {
      final start = cam.toScreen(part.nodes.first.at);
      outline.moveTo(start.dx, start.dy);
      for (var i = 0; i < part.segmentCount; i++) {
        add(outline, part.segment(i));
      }
    }
    canvas.drawPath(outline, line(accent));

    final hover = ui.pathHover;
    final hovered = hover?.hit;
    for (final from in path.segments) {
      final isPicked = overlay.picksSegment(SegmentHit((from: from, t: 0.5)));
      final isHovered = switch (hovered) {
        SegmentHit(:final ref) => ref.from == from,
        _ => false,
      };
      if (isPicked || isHovered) {
        canvas.drawPath(
          drawn(path.segment(from)),
          line(isPicked ? _pathPicked : accent, 2),
        );
      }
    }

    void node(
      Offset at, {
      Color? edge,
      bool isPicked = false,
      bool isHovered = false,
    }) {
      final center = cam.toScreen(at);
      final isActive = isPicked || isHovered;
      final radius = isActive ? 5.0 : 4.0;
      canvas
        ..drawCircle(
          center,
          radius,
          Paint()..color = isPicked ? _pathPicked : colors.staticWhite,
        )
        ..drawCircle(
          center,
          radius,
          line(isActive ? colors.staticBlack : edge ?? accent),
        );
    }

    void handle(
      Offset node,
      Offset at, {
      Color? link,
      bool isPicked = false,
      bool isHovered = false,
    }) {
      final to = cam.toScreen(at);
      final box = Rect.fromCenter(center: to, width: 6, height: 6);
      canvas
        ..drawLine(
          cam.toScreen(node),
          to,
          line(link ?? (isHovered ? colors.staticBlack : _handleLine)),
        )
        ..drawRect(
          box,
          Paint()..color = isPicked ? accent : colors.staticWhite,
        )
        ..drawRect(
          box,
          line(isPicked || isHovered ? colors.staticBlack : accent),
        );
    }

    if (overlay.preview case final preview?) {
      for (final metric in drawn(preview).computeMetrics()) {
        for (var at = 0.0; at < metric.length; at += 8) {
          canvas.drawPath(
            metric.extractPath(at, at + 4),
            line(colors.staticBlack),
          );
        }
      }
      node(preview.b, edge: colors.accentQuaternary);
    }
    if (overlay.sketch case final sketch? when sketch.length > 1) {
      canvas.drawPath(
        Path()..addPolygon([for (final p in sketch) cam.toScreen(p)], false),
        line(accent, 1.5),
      );
    }

    for (final ref in path.handles) {
      final at = path.handlePoint(ref)!;
      final isMoving = overlay.movingHandle == ref;
      handle(
        path[ref.node].at,
        at,
        // Both handles are in one line again.
        link: isMoving && path[ref.node].isSmooth
            ? colors.accentQuaternary
            : null,
        isPicked: overlay.selection.handles.contains(ref),
        isHovered: switch (hovered) {
          HandleHit(ref: final other) => other == ref,
          _ => false,
        },
      );
    }
    if ((overlay.tip, overlay.tipHandle) case (final tip?, final to?)) {
      handle(tip, to);
    }
    for (final ref in path.refs) {
      node(
        path[ref].at,
        isPicked: overlay.selection.nodes.contains(ref),
        isHovered: switch (hovered) {
          NodeHit(ref: final other) => other == ref,
          _ => false,
        },
      );
    }
    if (hover?.insertion case final at?) node(at);
    if (overlay.first case final first?) {
      if (first.after case final after?) handle(first.at, after);
      node(first.at, isPicked: true);
    }
  }

  static const double _stopSide = 20.5;

  /// Frame of a color stop around the origin, 12 beside the line.
  static const Rect _stopBox = Rect.fromLTWH(
    12 - _stopSide / 2,
    -_stopSide / 2,
    _stopSide,
    _stopSide,
  );

  /// Handles as in `viewport/gradients.cljs` from Penpot: the line, the ends on
  /// it, the colors beside it and, for radial gradients, the width.
  void _paintGradient(Canvas canvas, Camera cam) {
    final gradient = this.gradient;
    if (gradient == null) return;
    final white = theme.colors.staticWhite;
    final accent = theme.colors.accentTertiary;
    final start = cam.toScreen(gradient.start);
    final end = cam.toScreen(gradient.end);
    final side = gradient.width == null ? null : cam.toScreen(gradient.width!);
    final grip = ui.gradientGrip;
    final shade = Paint()
      ..color = const Color(0x26000000)
      ..maskFilter = const MaskFilter.blur(BlurStyle.normal, 1);
    void line(Offset to) {
      const down = Offset(0, 2);
      canvas
        ..drawLine(start + down, to + down, Paint.from(shade)..strokeWidth = 2)
        ..drawLine(
          start,
          to,
          Paint()
            ..color = white
            ..strokeWidth = 2,
        );
    }

    void dot(Offset at, GradientPart part) {
      canvas.drawCircle(at + const Offset(0, 2), 4, shade);
      if (grip?.part == part) {
        canvas.drawCircle(at, 6, Paint()..color = accent);
      }
      canvas.drawCircle(at, 4, Paint()..color = white);
    }

    line(end);
    if (side != null) {
      line(side);
      dot(side, GradientPart.width);
    }
    dot(start, GradientPart.start);
    dot(end, GradientPart.end);

    final angle = (start - end).direction + math.pi / 2;
    final box = RRect.fromRectAndRadius(_stopBox, const Radius.circular(4));
    for (final (i, stop) in gradient.stops.indexed) {
      final at = Offset.lerp(start, end, stop.offset)!;
      canvas
        ..save()
        ..translate(at.dx, at.dy)
        ..rotate(angle)
        ..drawRRect(box.shift(const Offset(0, 2)), shade)
        ..clipRRect(box);
      paintCheckers(canvas, _stopBox);
      canvas
        ..drawRect(_stopBox, Paint()..color = stop.color)
        // Fully opaque on the left, with the opacity of the stop on the right.
        ..drawRect(
          Rect.fromLTWH(
            _stopBox.left,
            _stopBox.top,
            _stopSide / 2,
            _stopSide,
          ),
          Paint()..color = stop.color.withValues(alpha: 1),
        )
        ..restore()
        ..save()
        ..translate(at.dx, at.dy)
        ..rotate(angle)
        ..drawRRect(
          box,
          Paint()
            ..style = PaintingStyle.stroke
            ..strokeWidth = 2
            ..color = white,
        );
      if (i == gradient.selected) {
        canvas.drawRRect(
          box.inflate(2),
          Paint()
            ..style = PaintingStyle.stroke
            ..strokeWidth = 2
            ..color = accent,
        );
      }
      canvas
        ..drawCircle(Offset.zero, 2, Paint()..color = white)
        ..restore();
    }
    // A click creates a new stop here.
    if (grip != null && grip.part == GradientPart.line) {
      final at = Offset.lerp(start, end, grip.offset)!;
      canvas
        ..drawCircle(at + const Offset(0, 2), 4, shade)
        ..drawCircle(at, 4, Paint()..color = white);
    }
  }

  /// Handle at [position] on the screen, the topmost first.
  static GradientGrip? gradientGripAt(
    GradientHandles handles,
    Camera cam,
    Offset position,
  ) {
    final start = cam.toScreen(handles.start);
    final end = cam.toScreen(handles.end);
    final back = Matrix2D.rotation(
      -90 - (start - end).direction * 180 / math.pi,
    );
    final area = _stopBox.inflate(1);
    for (final (i, stop) in handles.stops.indexed.toList().reversed) {
      final way = position - Offset.lerp(start, end, stop.offset)!;
      if (area.contains(back.apply(way))) {
        return (part: GradientPart.stop, index: i, offset: stop.offset);
      }
    }
    GradientGrip of(GradientPart part, [double offset = 0]) =>
        (part: part, index: 0, offset: offset);
    final side = handles.width == null ? null : cam.toScreen(handles.width!);
    for (final (part, at, reach) in [
      (GradientPart.end, end, 20.0),
      (GradientPart.start, start, 20.0),
      if (side != null) (GradientPart.width, side, 15.0),
    ]) {
      if ((at - position).distance <= reach) return of(part);
    }
    final offset = GradientEditor.offsetOn(start, end, position);
    final along = end - start;
    final way = position - start;
    if (along.distance == 0) return null;
    final beside =
        (way.dx * along.dy - way.dy * along.dx).abs() / along.distance;
    final part =
        (way.dx * along.dx + way.dy * along.dy) / along.distanceSquared;
    return beside <= 20 && part >= 0 && part <= 1
        ? of(GradientPart.line, offset)
        : null;
  }

  /// Cells of the grids that it is about: selected ones and those around the
  /// selection.
  void _paintGrids(Canvas canvas, Camera cam) {
    final grids = <String>{
      for (final id in selection)
        if (page[id] case final shape?)
          if (shape.isGrid)
            id
          else if (page[shape.parentId]?.isGrid ?? false)
            shape.parentId,
    };
    final pen = Paint()
      ..style = PaintingStyle.stroke
      ..color = theme.colors.accentTertiary.withValues(alpha: 0.5);
    for (final id in grids) {
      if (id == gridId) continue;
      final board = page[id]!;
      final axes = boardAxes(board);
      final grid = gridOf(page, board);
      for (final cell in GridSpec(board).cells) {
        final rect = grid.rectOf(cell);
        if (rect == null) continue;
        canvas.drawPath(
          Path()..addPolygon([
            for (final corner in [
              rect.topLeft,
              rect.topRight,
              rect.bottomRight,
              rect.bottomLeft,
            ])
              cam.toScreen(axes.apply(corner)),
          ], true),
          pen,
        );
        if (cell.areaName case final name?) {
          _paintAreaName(
            canvas,
            name,
            cam.toScreen(axes.apply(rect.topLeft)),
            (cam.toScreen(axes.apply(rect.topRight)) -
                    cam.toScreen(axes.apply(rect.topLeft)))
                .distance,
          );
        }
      }
    }
  }

  /// Name of an area at the top left in its cell.
  void _paintAreaName(Canvas canvas, String name, Offset at, double width) {
    if (width < 32) return;
    final painter = TextPainter(
      text: TextSpan(
        text: name,
        style: theme.type.bodySmall.copyWith(
          color: theme.colors.accentTertiary,
        ),
      ),
      textDirection: TextDirection.ltr,
      maxLines: 1,
      ellipsis: '…',
    )..layout(maxWidth: width - 12);
    painter
      ..paint(canvas, at + const Offset(6, 4))
      ..dispose();
  }

  /// Arc with two tips outside the corner. No operating system brings a
  /// rotation cursor along.
  void _paintRotationHint(Canvas canvas, Camera cam) {
    final frame = this.frame;
    final index = ui.rotationCorner;
    if (frame == null || index == null) return;
    final corners = [for (final p in frame.corners) cam.toScreen(p)];
    final corner = corners[index];
    final middle = (corner - corners.reduce((a, b) => a + b) / 4).direction;
    const radius = 15.0;
    const half = math.pi / 4;
    final pen = Paint()
      ..style = PaintingStyle.stroke
      ..strokeWidth = 1.5
      ..strokeCap = StrokeCap.round
      ..color = theme.colors.accentTertiary;
    canvas.drawArc(
      Rect.fromCircle(center: corner, radius: radius),
      middle - half,
      half * 2,
      false,
      pen,
    );
    for (final side in const [-1, 1]) {
      final end = middle + half * side;
      final tip = corner + Offset.fromDirection(end, radius);
      // The tip points outwards along the tangent.
      final back = end - math.pi / 2 * side;
      for (final spread in const [-0.6, 0.6]) {
        canvas.drawLine(tip, tip + Offset.fromDirection(back + spread, 5), pen);
      }
    }
  }

  void _paintBadge(Canvas canvas) {
    final badge = ui.badge;
    if (badge == null) return;
    final painter = TextPainter(
      text: TextSpan(
        text: badge.text,
        style: theme.type.bodySmall.copyWith(color: theme.colors.staticBlack),
      ),
      textDirection: TextDirection.ltr,
    )..layout();
    final box =
        (badge.at + const Offset(16, 16)) &
        Size(painter.width + 12, painter.height + 6);
    canvas.drawRRect(
      RRect.fromRectAndRadius(box, const Radius.circular(4)),
      Paint()..color = theme.colors.accentTertiary,
    );
    painter.paint(canvas, box.topLeft + const Offset(6, 3));
    painter.dispose();
  }

  /// The text should never be upside down.
  static double _upright(double angle) => angle > math.pi / 2
      ? angle - math.pi
      : angle <= -math.pi / 2
      ? angle + math.pi
      : angle;

  /// Start and end if [shape] is a single straight line. That has a length and
  /// no width and height.
  static (Offset, Offset)? _straight(Shape shape) {
    if (shape.type != ShapeType.path) return null;
    return switch (shape.pathData?.segments) {
      [
        PathSegment(type: SegmentType.move, x: final x1, y: final y1),
        PathSegment(type: SegmentType.line, x: final x2, y: final y2),
      ] =>
        (Offset(x1, y1), Offset(x2, y2)),
      _ => null,
    };
  }

  /// Everything that belongs to a component has a purple border.
  Color _tint(Shape? shape) {
    final belongs =
        shape != null &&
        (shape.isVariantContainer ||
            shape.isComponentRoot ||
            shape.isCopy ||
            page.ancestorsOf(shape.id).any((a) => a.isComponentRoot));
    return belongs ? theme.colors.accentSecondary : theme.colors.accentTertiary;
  }

  /// Color for border, handles and tag of the whole selection.
  Color get _selectionTint => selection.length == 1
      ? _tint(page[selection.single])
      : theme.colors.accentTertiary;

  void _outline(Canvas canvas, Camera cam, Shape? shape) {
    if (shape == null) return;
    canvas.drawPath(
      Path()..addPolygon([for (final p in shape.points) cam.toScreen(p)], true),
      Paint()
        ..style = PaintingStyle.stroke
        ..color = _tint(shape),
    );
  }

  /// The tag with the size, after `selection-size-badge` in Penpot's
  /// `measurements.cljs`. For rotated shapes it is at the edge that is furthest
  /// down, and rotates along.
  void _paintSize(Canvas canvas, Camera cam, Size view) {
    if (!showSize || selection.isEmpty) return;
    final shapes = [for (final id in selection) ?page[id]];
    if (shapes.isEmpty) return;
    final single = shapes.length == 1 ? shapes.single : null;
    var bounds = shapes.first.bounds;
    for (final shape in shapes) {
      bounds = bounds.expandToInclude(shape.bounds);
    }
    final extent = single?.selrect.size ?? bounds.size;
    final line = single == null ? null : _straight(single);
    const height = 16.0;
    const gap = 8 + height / 2;
    final painter = TextPainter(
      text: TextSpan(
        text: line == null
            ? '${formatNumber(extent.width)} x ${formatNumber(extent.height)}'
            : formatNumber((line.$2 - line.$1).distance),
        style: theme.type.bodySmall.copyWith(
          color: theme.colors.staticWhite,
          height: 1,
        ),
      ),
      textDirection: TextDirection.ltr,
    )..layout();
    final width = painter.width + 12;
    final cramped = line == null
        ? extent.width * cam.zoom < width || extent.height * cam.zoom < height
        : (line.$2 - line.$1).distance * cam.zoom < width;
    if (cramped) {
      painter.dispose();
      return;
    }

    bool fits(Offset center) => center.dy + height / 2 < view.height;
    Offset center;
    var angle = 0.0;
    if (line != null) {
      final along = cam.toScreen(line.$2) - cam.toScreen(line.$1);
      angle = _upright(along.direction);
      final below = Offset.fromDirection(angle + math.pi / 2, gap);
      final middle = cam.toScreen((line.$1 + line.$2) / 2);
      center = middle + below;
      if (!fits(center)) center = middle - below;
    } else if (single != null && single.rotation % 360 != 0) {
      final corners = [for (final p in single.points) cam.toScreen(p)];
      final middle = (corners[0] + corners[2]) / 2;
      Offset beside(int edge) {
        final at = (corners[edge] + corners[(edge + 1) % 4]) / 2;
        final out = at - middle;
        return at + out / out.distance * gap;
      }

      var lowest = 0;
      for (var edge = 1; edge < 4; edge++) {
        if (beside(edge).dy > beside(lowest).dy) lowest = edge;
      }
      final along = corners[(lowest + 1) % 4] - corners[lowest];
      angle = _upright(along.direction);
      center = beside(lowest);
      if (!fits(center)) center = beside((lowest + 2) % 4);
    } else {
      final box = Rect.fromPoints(
        cam.toScreen(bounds.topLeft),
        cam.toScreen(bounds.bottomRight),
      );
      center = box.bottomCenter + const Offset(0, gap);
      if (!fits(center)) center = box.topCenter - const Offset(0, gap);
    }
    final box = Rect.fromCenter(
      center: Offset.zero,
      width: width,
      height: height,
    );
    canvas
      ..save()
      ..translate(center.dx, center.dy)
      ..rotate(angle)
      ..drawRRect(
        RRect.fromRectAndRadius(box, const Radius.circular(2)),
        Paint()..color = _selectionTint,
      );
    painter.paint(canvas, Offset(-painter.width / 2, -painter.height / 2));
    painter.dispose();
    canvas.restore();
  }

  void _paintHandles(Canvas canvas, Camera cam) {
    final frame = this.frame;
    if (frame == null) return;
    final color = _selectionTint;
    final corners = [for (final p in frame.corners) cam.toScreen(p)];
    if (selection.length > 1) {
      canvas.drawPath(
        Path()..addPolygon(corners, true),
        Paint()
          ..style = PaintingStyle.stroke
          ..color = color,
      );
    }
    if (!showHandles) return;
    for (final corner in corners) {
      canvas
        ..drawCircle(corner, 4, Paint()..color = theme.colors.staticWhite)
        ..drawCircle(
          corner,
          4,
          Paint()
            ..style = PaintingStyle.stroke
            ..color = color,
        );
    }
  }

  /// Handle under the pointer. The edges can be grabbed along their whole
  /// length.
  ///
  /// [reach] is larger for fingers than for the mouse. For small shapes the
  /// area shrinks, otherwise they could no longer be moved.
  static ResizeHandle? handleAt(
    SelectionFrame frame,
    Camera cam,
    Offset position,
    double reach,
  ) {
    final [tl, tr, br, bl] = [for (final p in frame.corners) cam.toScreen(p)];
    final shortest = [
      (tr - tl).distance,
      (bl - tl).distance,
    ].reduce((a, b) => a < b ? a : b);
    final inside = (shortest / 4).clamp(2.0, reach);
    final contains = (Path()..addPolygon([tl, tr, br, bl], true)).contains(
      position,
    );
    final limit = contains ? inside : reach;

    for (final (handle, corner) in [
      (ResizeHandle.bottomRight, br),
      (ResizeHandle.topLeft, tl),
      (ResizeHandle.topRight, tr),
      (ResizeHandle.bottomLeft, bl),
    ]) {
      if ((position - corner).distance <= limit * 1.3) return handle;
    }
    for (final (handle, a, b) in [
      (ResizeHandle.right, tr, br),
      (ResizeHandle.bottom, bl, br),
      (ResizeHandle.left, tl, bl),
      (ResizeHandle.top, tl, tr),
    ]) {
      if (_segmentDistance(position, a, b) <= limit * 0.7) return handle;
    }
    return null;
  }

  /// Corner at which the selection is rotated: an area diagonally outside, as
  /// in Penpot. Closer to it [handleAt] applies, so that one has to be asked
  /// first.
  static int? rotationCornerAt(
    SelectionFrame frame,
    Camera cam,
    Offset position,
    double reach,
  ) {
    final corners = [for (final p in frame.corners) cam.toScreen(p)];
    if ((Path()..addPolygon(corners, true)).contains(position)) return null;
    for (var i = 0; i < 4; i++) {
      final corner = corners[i];
      bool outside(Offset neighbour) {
        final edge = corner - neighbour;
        if (edge.distance == 0) return true;
        final along = position - corner;
        final distance =
            (along.dx * edge.dx + along.dy * edge.dy) / edge.distance;
        return distance > -4 && distance <= reach;
      }

      if (outside(corners[(i + 1) % 4]) && outside(corners[(i + 3) % 4])) {
        return i;
      }
    }
    return null;
  }

  static double _segmentDistance(Offset p, Offset a, Offset b) {
    final ab = b - a;
    final squared = ab.distanceSquared;
    if (squared == 0) return (p - a).distance;
    final t = (((p.dx - a.dx) * ab.dx + (p.dy - a.dy) * ab.dy) / squared).clamp(
      0.0,
      1.0,
    );
    return (p - a - ab * t).distance;
  }

  /// Cursor that matches the direction in which the handle points on the
  /// screen.
  static MouseCursor cursorFor(ResizeHandle handle, SelectionFrame frame) {
    final direction = frame.matrix.applyLinear(
      Offset(handle.dx.toDouble(), handle.dy.toDouble()),
    );
    // Four cursors cover eight directions, in steps of 45 degrees.
    final step = (direction.direction / (math.pi / 4)).round() % 4;
    return switch (step) {
      0 => SystemMouseCursors.resizeLeftRight,
      1 => SystemMouseCursors.resizeUpLeftDownRight,
      2 => SystemMouseCursors.resizeUpDown,
      _ => SystemMouseCursors.resizeUpRightDownLeft,
    };
  }

  /// Clickable area of the board title, `null` for boards that are too small.
  /// With [lifted] it makes room for the labels of the grid.
  static Rect? titleRect(Shape board, Camera cam, {bool lifted = false}) {
    final origin = cam.toScreen(board.bounds.topLeft);
    final width = board.bounds.width * cam.zoom;
    if (width < 24) return null;
    return Rect.fromLTWH(
      origin.dx - (lifted ? 40 : 0),
      origin.dy - titleHeight - (lifted ? 40 : 0),
      width,
      titleHeight - 2,
    );
  }

  @override
  bool shouldRepaint(OverlayPainter oldDelegate) =>
      !identical(page, oldDelegate.page) ||
      showHandles != oldDelegate.showHandles ||
      showSize != oldDelegate.showSize ||
      gridId != oldDelegate.gridId ||
      showNames != oldDelegate.showNames ||
      // Created anew with every build, and something changes all the time while
      // drawing.
      !identical(pathOverlay, oldDelegate.pathOverlay) ||
      gradient != oldDelegate.gradient ||
      !setEquals(selection, oldDelegate.selection) ||
      !identical(theme.colors, oldDelegate.theme.colors);
}
