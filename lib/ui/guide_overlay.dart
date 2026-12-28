import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';

import '../editor/editor_controller.dart';
import '../editor/expression.dart';
import '../editor/snapping.dart';
import '../format/json_utils.dart';
import '../model/document.dart';
import '../model/guide.dart';
import '../model/shape.dart';
import '../model/shape_map.dart';
import '../render/camera.dart';
import 'rulers.dart';
import 'theme.dart';

/// Guides above canvas and rulers, after Penpot's `viewport/guides.cljs`.
class GuideLayer extends StatelessWidget {
  const GuideLayer({super.key, required this.controller});

  final EditorController controller;

  static const double _pillWidth = 34;
  static const double _pillHeight = 20;

  /// Tag with the position, it lies on the ruler.
  static Rect pillOf(Guide guide, Camera camera) {
    final at = lineOf(guide, camera);
    return guide.isVertical
        ? Rect.fromLTWH(at - _pillWidth / 2, 1, _pillWidth, _pillHeight)
        : Rect.fromLTWH(1, at - _pillWidth / 2, _pillHeight, _pillWidth);
  }

  /// Position of the line on the screen.
  static double lineOf(Guide guide, Camera camera) => guide.isVertical
      ? guide.position * camera.zoom + camera.pan.dx
      : guide.position * camera.zoom + camera.pan.dy;

  /// Whether the line lies in [size] beside the rulers. Otherwise it is removed
  /// when released.
  static bool isInside(Guide guide, Camera camera, Size size) {
    final at = lineOf(guide, camera);
    return at >= Rulers.extent &&
        at <= (guide.isVertical ? size.width : size.height);
  }

  /// Line within the distance [reach] of [at]. Lines on a board can only be
  /// grabbed inside it.
  static Guide? hitAt(
    Iterable<Guide> guides,
    Camera camera,
    Offset at, {
    required double reach,
  }) {
    if (at.dx < Rulers.extent || at.dy < Rulers.extent) return null;
    Guide? best;
    var distance = reach;
    for (final guide in guides) {
      final away = ((guide.isVertical ? at.dx : at.dy) - lineOf(guide, camera))
          .abs();
      if (away > distance) continue;
      if (guide.board case final board?) {
        final rect = board.selrect;
        final from = camera.toScreen(rect.topLeft);
        final to = camera.toScreen(rect.bottomRight);
        final inside = guide.isVertical
            ? at.dy >= from.dy && at.dy <= to.dy
            : at.dx >= from.dx && at.dx <= to.dx;
        if (!inside) continue;
      }
      distance = away;
      best = guide;
    }
    return best;
  }

  @override
  Widget build(BuildContext context) {
    final guides = controller.guides;
    final visible = guides.visible;
    if (visible.isEmpty) return const SizedBox.shrink();
    final edited = visible.where((g) => g.id == guides.editing).firstOrNull;
    return Stack(
      fit: StackFit.expand,
      children: [
        IgnorePointer(
          child: CustomPaint(
            painter: _GuidePainter(
              guides: visible,
              active: guides.draft?.id ?? edited?.id,
              hovered: guides.hovered,
              camera: controller.camera,
              theme: PpTheme.of(context),
              // The number is in the input field then.
              hidesText: edited != null,
            ),
          ),
        ),
        if (edited != null)
          ValueListenableBuilder(
            valueListenable: controller.camera,
            builder: (context, camera, child) => Stack(
              children: [
                Positioned.fromRect(
                  rect: pillOf(edited, camera),
                  child: child!,
                ),
              ],
            ),
            child: RotatedBox(
              quarterTurns: edited.isVertical ? 0 : 3,
              child: _PositionField(
                key: ValueKey(edited.id),
                value: edited.offset,
                onDone: (value) {
                  guides.editing = null;
                  if (value != null) {
                    guides.move(
                      edited.movedTo(
                        edited.position - edited.offset + value,
                        board: edited.board,
                      ),
                    );
                  }
                },
              ),
            ),
          ),
      ],
    );
  }
}

/// Number on the tag. Enter and a click beside it apply it, Escape does not.
class _PositionField extends StatefulWidget {
  const _PositionField({super.key, required this.value, required this.onDone});

  final double value;
  final ValueChanged<double?> onDone;

  @override
  State<_PositionField> createState() => _PositionFieldState();
}

class _PositionFieldState extends State<_PositionField> {
  late final TextEditingController _text = TextEditingController(
    text: formatNumber(widget.value),
  );
  final FocusNode _focus = FocusNode();
  bool _done = false;

  @override
  void initState() {
    super.initState();
    _text.selection = TextSelection(
      baseOffset: 0,
      extentOffset: _text.text.length,
    );
    _focus.addListener(() {
      if (!_focus.hasFocus) _finish(keep: true);
    });
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) _focus.requestFocus();
    });
  }

  void _finish({required bool keep}) {
    if (_done) return;
    _done = true;
    _focus.unfocus(disposition: UnfocusDisposition.previouslyFocusedChild);
    widget.onDone(keep ? evaluateExpression(_text.text) : null);
  }

  @override
  void dispose() {
    _done = true;
    _text.dispose();
    _focus.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final colors = PpTheme.of(context).colors;
    return CallbackShortcuts(
      bindings: {
        const SingleActivator(LogicalKeyboardKey.escape): () =>
            _finish(keep: false),
      },
      child: Center(
        child: EditableText(
          controller: _text,
          focusNode: _focus,
          style: _pillStyle(context),
          textAlign: TextAlign.center,
          cursorColor: colors.staticWhite,
          backgroundCursorColor: colors.staticWhite,
          selectionColor: const Color(0x66000000),
          keyboardType: const TextInputType.numberWithOptions(
            decimal: true,
            signed: true,
          ),
          keyboardAppearance: colors.brightness,
          // [_finish] gives back the focus, not EditableText.
          onEditingComplete: () {},
          onSubmitted: (_) => _finish(keep: true),
        ),
      ),
    );
  }
}

TextStyle _pillStyle(BuildContext context) => _styleOf(PpTheme.of(context));

TextStyle _styleOf(PpTheme theme) =>
    theme.type.bodySmall.copyWith(color: theme.colors.staticWhite, height: 1);

class _GuidePainter extends CustomPainter {
  _GuidePainter({
    required this.guides,
    required this.active,
    required this.hovered,
    required this.camera,
    required this.theme,
    required this.hidesText,
  }) : super(repaint: Listenable.merge([camera, hovered]));

  final List<Guide> guides;

  /// Line that is being dragged or whose number is being changed.
  final String? active;
  final ValueListenable<String?> hovered;
  final ValueListenable<Camera> camera;
  final PpTheme theme;
  final bool hidesText;

  @override
  void paint(Canvas canvas, Size size) {
    canvas.clipRect(Offset.zero & size);
    final cam = camera.value;
    for (final guide in guides) {
      final lit = guide.id == active || guide.id == hovered.value;
      if (!lit) _line(canvas, size, cam, guide, lit: false);
    }
    // The one at the pointer lies above the others.
    for (final guide in guides) {
      if (guide.id != active && guide.id != hovered.value) continue;
      _line(canvas, size, cam, guide, lit: true);
      _pill(canvas, cam, guide, empty: hidesText && guide.id == active);
    }
  }

  void _line(
    Canvas canvas,
    Size size,
    Camera cam,
    Guide guide, {
    required bool lit,
  }) {
    final at = GuideLayer.lineOf(guide, cam);
    final length = guide.isVertical ? size.height : size.width;
    if (at < 0 || at > (guide.isVertical ? size.width : size.height)) return;
    Offset point(double along) =>
        guide.isVertical ? Offset(at, along) : Offset(along, at);
    final color = _colorOf(guide);
    final pen = Paint()
      ..strokeWidth = 1
      ..color = color.withValues(alpha: lit ? 1 : 0.7);
    var from = 0.0;
    var to = length;
    if (guide.board case final board?) {
      final start = cam.toScreen(board.selrect.topLeft);
      final end = cam.toScreen(board.selrect.bottomRight);
      from = (guide.isVertical ? start.dy : start.dx).clamp(0, length);
      to = (guide.isVertical ? end.dy : end.dx).clamp(0, length);
      if (lit) {
        // Continues dotted outside the board.
        final dot = Paint()..color = color;
        for (var i = 0.0; i < length; i += 6) {
          if (i < from || i > to) canvas.drawCircle(point(i), 0.5, dot);
        }
      }
    }
    if (to > from) canvas.drawLine(point(from), point(to), pen);
  }

  void _pill(Canvas canvas, Camera cam, Guide guide, {required bool empty}) {
    final rect = GuideLayer.pillOf(guide, cam);
    canvas.drawRRect(
      RRect.fromRectAndRadius(rect, const Radius.circular(4)),
      Paint()..color = _colorOf(guide),
    );
    if (empty) return;
    // White text would be unreadable on light lines.
    final dark = _colorOf(guide).computeLuminance() > 0.7;
    final text = TextPainter(
      text: TextSpan(
        text: formatNumber(guide.offset),
        style: _styleOf(
          theme,
        ).copyWith(color: dark ? const Color(0xFF18181A) : null),
      ),
      textDirection: TextDirection.ltr,
    )..layout();
    canvas
      ..save()
      ..translate(rect.center.dx, rect.center.dy);
    if (!guide.isVertical) canvas.rotate(-1.5707963267948966);
    text
      ..paint(canvas, Offset(-text.width / 2, -text.height / 2))
      ..dispose();
    canvas.restore();
  }

  static Color _colorOf(Guide guide) =>
      parseHexColor(guide.color) ?? parseHexColor(Guide.colorHex)!;

  @override
  bool shouldRepaint(_GuidePainter oldDelegate) => true;
}

/// Guides of the boards: squares, columns and rows, after Penpot's
/// `viewport/frame_grid.cljs`.
class BoardGridPainter extends CustomPainter {
  BoardGridPainter({required this.page, required this.camera})
    : super(repaint: camera);

  final PenpotPage page;
  final ValueListenable<Camera> camera;

  @override
  void paint(Canvas canvas, Size size) {
    final cam = camera.value;
    final view = cam.rectToWorld(Offset.zero & size);
    for (final board in page.objects.having(ShapeTrait.boardGrids)) {
      if (board.rotation % 360 != 0) continue;
      final grids = BoardGrid.of(board).where((grid) => grid.isVisible);
      if (grids.isEmpty || !_isShown(board)) continue;
      var area = board.selrect;
      for (final parent in page.ancestorsOf(board.id)) {
        if (parent.type == ShapeType.frame &&
            !parent.isRoot &&
            parent.clipsContent) {
          area = area.intersect(parent.selrect);
        }
      }
      if (area.width <= 0 || area.height <= 0 || !area.overlaps(view)) continue;
      canvas
        ..save()
        ..clipRect(
          Rect.fromPoints(
            cam.toScreen(area.topLeft),
            cam.toScreen(area.bottomRight),
          ),
        );
      for (final grid in grids) {
        _paint(canvas, cam, grid, board.selrect, area.intersect(view));
      }
      canvas.restore();
    }
  }

  bool _isShown(Shape board) =>
      !board.hidden && page.ancestorsOf(board.id).every((a) => !a.hidden);

  void _paint(
    Canvas canvas,
    Camera cam,
    BoardGrid grid,
    Rect board,
    Rect visible,
  ) {
    final color = parseHexColor(
      grid.hex,
    )?.withValues(alpha: grid.opacity.clamp(0, 1));
    if (color == null) return;
    final pen = Paint()
      ..strokeWidth = 1
      ..color = color;
    void line(double at, {required bool vertical}) => vertical
        ? canvas.drawLine(
            cam.toScreen(Offset(at, visible.top)),
            cam.toScreen(Offset(at, visible.bottom)),
            pen,
          )
        : canvas.drawLine(
            cam.toScreen(Offset(visible.left, at)),
            cam.toScreen(Offset(visible.right, at)),
            pen,
          );

    if (grid.type == BoardGridType.square) {
      final step = grid.size ?? 0;
      // Zoomed out this far, only a gray area would remain.
      if (step * cam.zoom < 2) return;
      Iterable<double> stops(double origin, double from, double to) sync* {
        for (
          var i = ((from - origin) / step).floor();
          origin + i * step <= to;
          i++
        ) {
          yield origin + i * step;
        }
      }

      for (final x in stops(board.left, visible.left, visible.right)) {
        line(x, vertical: true);
      }
      for (final y in stops(board.top, visible.top, visible.bottom)) {
        line(y, vertical: false);
      }
      return;
    }

    final areas = grid.areasIn(board);
    if (grid.gutterIn(board).abs() > 1e-6) {
      final fill = Paint()..color = color;
      for (final area in areas) {
        canvas.drawRect(
          Rect.fromPoints(
            cam.toScreen(area.topLeft),
            cam.toScreen(area.bottomRight),
          ),
          fill,
        );
      }
      return;
    }
    // Without gaps it would just be one area, so lines here.
    final vertical = grid.type == BoardGridType.column;
    for (final (index, area) in areas.indexed) {
      if (index == 0) line(vertical ? area.left : area.top, vertical: vertical);
      line(vertical ? area.right : area.bottom, vertical: vertical);
    }
  }

  @override
  bool shouldRepaint(BoardGridPainter oldDelegate) =>
      !identical(oldDelegate.page, page) || oldDelegate.camera != camera;
}

/// What the selection currently aligns to while dragging, after Penpot's
/// `viewport/snap_points.cljs` and `snap_distances.cljs`.
class SnapPainter extends CustomPainter {
  SnapPainter({required this.marks, required this.camera, required this.theme})
    : super(repaint: camera);

  final SnapMarks marks;
  final ValueListenable<Camera> camera;
  final PpTheme theme;

  @override
  void paint(Canvas canvas, Size size) {
    canvas.clipRect(Offset.zero & size);
    final cam = camera.value;
    final color = theme.colors.accentQuaternary;
    final pen = Paint()
      ..strokeWidth = 1
      ..color = color;
    final soft = Paint()
      ..strokeWidth = 1
      ..color = color.withValues(alpha: 0.6);
    for (final (from, to) in marks.lines) {
      canvas.drawLine(cam.toScreen(from), cam.toScreen(to), soft);
    }
    for (final point in marks.points) {
      final at = cam.toScreen(point);
      canvas
        ..drawLine(at.translate(-3, -3), at.translate(3, 3), pen)
        ..drawLine(at.translate(-3, 3), at.translate(3, -3), pen);
    }
    for (final gap in marks.gaps) {
      _gap(canvas, cam, gap, pen);
    }
  }

  void _gap(Canvas canvas, Camera cam, SnapGap gap, Paint pen) {
    final (:from, :to, :horizontal) = gap;
    // Middle of the stripe in which both face each other.
    final middle = horizontal
        ? (_max(from.top, to.top) + _min(from.bottom, to.bottom)) / 2
        : (_max(from.left, to.left) + _min(from.right, to.right)) / 2;
    Offset at(double along) => cam.toScreen(
      horizontal ? Offset(along, middle) : Offset(middle, along),
    );
    final start = horizontal ? from.right : from.bottom;
    final end = horizontal ? to.left : to.top;
    final inset = horizontal ? const Offset(2, 0) : const Offset(0, 2);
    final side = horizontal ? const Offset(0, 5) : const Offset(5, 0);
    final a = at(start) + inset;
    final b = at(end) - inset;
    canvas
      ..drawLine(a, b, pen)
      ..drawLine(a - side, a + side, pen)
      ..drawLine(b - side, b + side, pen);

    final text = TextPainter(
      text: TextSpan(text: formatNumber(end - start), style: _styleOf(theme)),
      textDirection: TextDirection.ltr,
    )..layout();
    final center = (a + b) / 2;
    final width = text.width + 12;
    final pill = horizontal
        ? Rect.fromLTWH(center.dx - width / 2, center.dy - 22, width, 20)
        : Rect.fromLTWH(center.dx + 5, center.dy - 10, width, 20);
    canvas.drawRRect(
      RRect.fromRectAndRadius(pill, const Radius.circular(4)),
      pen,
    );
    text
      ..paint(canvas, pill.center - Offset(text.width / 2, text.height / 2))
      ..dispose();
  }

  static double _max(double a, double b) => a > b ? a : b;
  static double _min(double a, double b) => a < b ? a : b;

  @override
  bool shouldRepaint(SnapPainter oldDelegate) =>
      !identical(oldDelegate.marks, marks) || oldDelegate.camera != camera;
}
