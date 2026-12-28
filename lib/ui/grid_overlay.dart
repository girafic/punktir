import 'dart:math' as math;

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';

import '../editor/editor_controller.dart';
import '../editor/grid_cells.dart';
import '../editor/grid_editor.dart';
import '../editor/grid_layout.dart';
import '../editor/reflow.dart';
import '../model/document.dart';
import '../model/matrix2d.dart';
import '../model/shape.dart';
import '../render/camera.dart';
import 'theme.dart';

/// What is under the pointer when editing a grid.
sealed class GridHit {
  const GridHit();
}

class CellHit extends GridHit {
  const CellHit(this.cell);

  final GridCell cell;
}

/// Edge of a selected cell.
class CellSideHit extends GridHit {
  const CellSideHit(this.cell, this.side);

  final GridCell cell;
  final CellSide side;
}

/// Boundary before a column or row, at the end the one after it too.
class TrackEdgeHit extends GridHit {
  const TrackEdgeHit(this.track);

  final TrackRef track;
}

/// Label of a column or row.
class TrackHeadHit extends GridHit {
  const TrackHeadHit(this.track, {required this.onMenu});

  final TrackRef track;

  /// On the three dots.
  final bool onMenu;
}

class AddTrackHit extends GridHit {
  const AddTrackHit({required this.column});

  final bool column;
}

/// Stripes around the board, without a purpose of their own.
class GridFrameHit extends GridHit {
  const GridFrameHit();
}

/// Pointer above the grid, independent of the document.
class GridUiState extends ChangeNotifier {
  GridHit? _hover;
  GridHit? get hover => _hover;
  set hover(GridHit? value) {
    if (value == null && _hover == null) return;
    _hover = value;
    notifyListeners();
  }

  /// Gap into which a dragged column or row drops.
  TrackRef? _drop;
  TrackRef? get drop => _drop;
  set drop(TrackRef? value) {
    if (value == _drop) return;
    _drop = value;
    notifyListeners();
  }
}

/// Position of all parts, after `grid_layout_editor.cljs` in Penpot.
///
/// The calculation is done in the board, but in screen pixels: the origin is
/// its top left corner, rotating and moving only happens when drawing.
class GridFrame {
  GridFrame(PenpotPage page, this.board, this.camera)
    : _axes = boardAxes(board),
      _spec = GridSpec(board),
      _result = gridOf(page, board);

  static GridFrame? of(EditorController controller) {
    final board = controller.grids.board;
    final page = controller.page;
    return board == null || page == null || board.hidden
        ? null
        : GridFrame(page, board, controller.camera.value);
  }

  final Shape board;
  final Camera camera;
  final Matrix2D _axes;
  final GridSpec _spec;
  final GridResult _result;

  double get _zoom => camera.zoom;

  /// Stripes at the top and on the left.
  static const double band = 40;
  static const double headHeight = 36;

  /// When narrower than this, there is no size any more, below that the button
  /// for the menu is missing.
  static const double smallest = 60;
  static const double medium = 110;

  List<GridCell> get cells => GridPlan(board).sorted;

  TrackLayout along({required bool column}) =>
      column ? _result.columns : _result.rows;

  double _start(TrackRef track) =>
      along(column: track.column).starts[track.index] * _zoom;

  double lengthOf(TrackRef track) =>
      along(column: track.column).sizes[track.index] * _zoom;

  /// Length of all columns or rows including gaps.
  double _total({required bool column}) {
    final tracks = along(column: column);
    if (tracks.length == 0) return 0;
    return (tracks.starts.last + tracks.sizes.last - tracks.starts.first) *
        _zoom;
  }

  /// Size of the board, or that of the grid if it sticks out of it.
  Size get size => Size(
    math.max(
      board.selrect.width * _zoom,
      _total(column: true) + (_spec.left + _spec.right) * _zoom,
    ),
    math.max(
      board.selrect.height * _zoom,
      _total(column: false) + (_spec.top + _spec.bottom) * _zoom,
    ),
  );

  Float64List get transform {
    final origin = camera.toScreen(_axes.apply(Offset.zero));
    return Float64List.fromList([
      _axes.a, _axes.b, 0, 0, //
      _axes.c, _axes.d, 0, 0,
      0, 0, 1, 0,
      origin.dx, origin.dy, 0, 1,
    ]);
  }

  /// Position in the board, in its own units.
  Offset toBoard(Offset screen) =>
      _axes.inverted().apply(camera.toWorld(screen));

  /// Distance in the board.
  Offset wayInBoard(Offset screen) =>
      _axes.inverted().applyLinear(screen / _zoom);

  /// The same area with swapped axes, because rows are built like columns.
  static Rect _turned(Rect rect, {required bool column}) => column
      ? rect
      : Rect.fromLTWH(rect.top, rect.left, rect.height, rect.width);

  Rect? cellRect(GridCell cell) {
    final rect = _result.rectOf(cell);
    return rect == null
        ? null
        : Rect.fromLTWH(
            rect.left * _zoom,
            rect.top * _zoom,
            rect.width * _zoom,
            rect.height * _zoom,
          );
  }

  Rect headRect(TrackRef track) => _turned(
    Rect.fromLTWH(_start(track), -headHeight, lengthOf(track), headHeight),
    column: track.column,
  );

  double _gap({required bool column}) =>
      (column ? _spec.columnGap : _spec.rowGap) * _zoom;

  /// Middle of the boundary before [track]. At the very outside it is on the
  /// edge.
  double _edge(TrackRef track) {
    final count = along(column: track.column).length;
    if (track.index < count) {
      return _start(track) -
          (track.index == 0 ? 0 : _gap(column: track.column) / 2);
    }
    final last = (index: count - 1, column: track.column);
    return _start(last) + lengthOf(last);
  }

  Offset markerCenter(TrackRef track) => track.column
      ? Offset(_edge(track), -band / 2)
      : Offset(-band / 2, _edge(track));

  Rect edgeRect(TrackRef track, {double least = 8}) {
    final width = math.max(least, _gap(column: track.column) - 10);
    final across = along(column: !track.column);
    return _turned(
      Rect.fromLTWH(
        _edge(track) - width / 2,
        across.length == 0 ? 0 : across.starts.first * _zoom,
        width,
        _total(column: !track.column),
      ),
      column: track.column,
    );
  }

  Rect addRect({required bool column}) => _turned(
    Rect.fromLTWH(
      (column ? size.width : size.height) + 36,
      -band + 6,
      band - 12,
      band - 12,
    ),
    column: column,
  );

  /// Outline of the stripe with room for the buttons.
  Path get strip => Path()
    ..addPolygon([
      Offset.zero,
      Offset(size.width + 70, 0),
      Offset(size.width + 70, -band),
      const Offset(-band, -band),
      Offset(-band, size.height + 70),
      Offset(0, size.height + 70),
    ], true);

  /// Dots to the right of the size.
  Rect? menuRect(TrackRef track) {
    if (lengthOf(track) < medium) return null;
    final head = headRect(track);
    return track.column
        ? Rect.fromLTWH(head.right - 40, head.top + 4, 20, 20)
        : Rect.fromLTWH(head.left + 4, head.top + 20, 20, 20);
  }

  /// All boundaries, including those after the last column and row.
  Iterable<TrackRef> get edges => [
    for (final column in const [true, false])
      if (along(column: column).length > 0)
        for (var i = 0; i <= along(column: column).length; i++)
          (index: i, column: column),
  ];

  Iterable<TrackRef> get tracks => [
    for (final column in const [true, false])
      for (var i = 0; i < along(column: column).length; i++)
        (index: i, column: column),
  ];

  /// Gap into which something drops at the position [screen]: 0 before the
  /// first column.
  int slotAt(Offset screen, {required bool column}) {
    final at = toBoard(screen);
    final tracks = along(column: column);
    final value = column ? at.dx : at.dy;
    var slot = 0;
    for (var i = 0; i < tracks.length; i++) {
      if (value > tracks.starts[i] + tracks.sizes[i] / 2) slot = i + 1;
    }
    return slot;
  }

  /// Topmost thing below [screen]. Fingers hit less exactly, hence [precise].
  GridHit? hitAt(
    Offset screen, {
    required Set<String> selected,
    bool precise = true,
  }) {
    final at = toBoard(screen) * _zoom;
    for (final column in const [true, false]) {
      if (addRect(column: column).inflate(6).contains(at)) {
        return AddTrackHit(column: column);
      }
    }
    final edges = this.edges.toList();
    for (final edge in edges.reversed) {
      final marker = Rect.fromCenter(
        center: markerCenter(edge),
        width: edge.column ? 24 : 30,
        height: edge.column ? 30 : 24,
      );
      if (marker.contains(at) ||
          edgeRect(edge, least: precise ? 8 : 20).contains(at)) {
        return TrackEdgeHit(edge);
      }
    }
    for (final track in tracks) {
      if (lengthOf(track) < smallest || !headRect(track).contains(at)) continue;
      return TrackHeadHit(
        track,
        onMenu: menuRect(track)?.inflate(3).contains(at) ?? false,
      );
    }
    if (strip.contains(at)) return const GridFrameHit();
    final cells = this.cells;
    for (final cell in cells.reversed) {
      if (!selected.contains(cell.id)) continue;
      final rect = cellRect(cell);
      if (rect == null) continue;
      final side = _sideAt(rect, at);
      if (side != null) return CellSideHit(cell, side);
    }
    for (final cell in cells.reversed) {
      if (cellRect(cell)?.contains(at) ?? false) return CellHit(cell);
    }
    return null;
  }

  static CellSide? _sideAt(Rect rect, Offset at) {
    const reach = 10.0;
    if (!rect.inflate(reach).contains(at)) return null;
    // In narrow cells, the middle stays free for clicking.
    final x = math.min(reach, rect.width / 4);
    final y = math.min(reach, rect.height / 4);
    if (at.dx >= rect.left && at.dx <= rect.right) {
      if (at.dy < rect.top + y) return CellSide.top;
      if (at.dy > rect.bottom - y) return CellSide.bottom;
    }
    if (at.dy >= rect.top && at.dy <= rect.bottom) {
      if (at.dx < rect.left + x) return CellSide.left;
      if (at.dx > rect.right - x) return CellSide.right;
    }
    return null;
  }
}

/// Draws the grid and shows the field for the size of a column or row.
class GridOverlay extends StatelessWidget {
  const GridOverlay({
    super.key,
    required this.controller,
    required this.ui,
    required this.onPointer,
  });

  final EditorController controller;
  final GridUiState ui;

  /// Pointer in the input field that the canvas should leave alone.
  final ValueChanged<int> onPointer;

  @override
  Widget build(BuildContext context) {
    final grids = controller.grids;
    final board = grids.board;
    final page = controller.page;
    if (board == null || page == null || board.hidden) {
      return const SizedBox.shrink();
    }
    final editing = grids.editing;
    final sizes = editing == null ? null : grids.tracks(column: editing.column);
    return Stack(
      fit: StackFit.expand,
      children: [
        CustomPaint(
          painter: _GridPainter(
            page: page,
            board: board,
            selected: grids.selection,
            editing: editing,
            camera: controller.camera,
            ui: ui,
            hovered: grids.hovered,
            theme: PpTheme.of(context),
          ),
        ),
        if (editing != null && editing.index < sizes!.length)
          ValueListenableBuilder(
            valueListenable: controller.camera,
            builder: (context, camera, child) {
              final frame = GridFrame(page, board, camera);
              final head = frame.headRect(editing);
              return Stack(
                children: [
                  Positioned(
                    left: 0,
                    top: 0,
                    child: Transform(
                      transform: Matrix4.fromFloat64List(frame.transform)
                        ..multiply(
                          Matrix4.translationValues(head.left, head.top, 0),
                        ),
                      child: SizedBox.fromSize(size: head.size, child: child),
                    ),
                  ),
                ],
              );
            },
            child: Listener(
              onPointerDown: (event) => onPointer(event.pointer),
              child: RotatedBox(
                quarterTurns: editing.column ? 0 : 3,
                child: _SizeField(
                  key: ValueKey(editing),
                  text: GridEditor.sizeText(sizes[editing.index]),
                  onDone: (text) {
                    grids.editing = null;
                    if (text != null) grids.setSize(editing, text);
                  },
                ),
              ),
            ),
          ),
      ],
    );
  }
}

/// Size such as `120PX`, `50%`, `1FR` or `AUTO`. Enter and a click beside it
/// apply it, Escape does not.
class _SizeField extends StatefulWidget {
  const _SizeField({super.key, required this.text, required this.onDone});

  final String text;
  final ValueChanged<String?> onDone;

  @override
  State<_SizeField> createState() => _SizeFieldState();
}

class _SizeFieldState extends State<_SizeField> {
  late final TextEditingController _text = TextEditingController(
    text: widget.text,
  );
  final FocusNode _focus = FocusNode(debugLabel: 'Size in the grid');
  bool _done = false;

  @override
  void initState() {
    super.initState();
    _text.selection = TextSelection(
      baseOffset: 0,
      extentOffset: widget.text.length,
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
    widget.onDone(keep ? _text.text : null);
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
    final theme = PpTheme.of(context);
    final color = theme.colors.accentQuaternary;
    return CallbackShortcuts(
      bindings: {
        const SingleActivator(LogicalKeyboardKey.escape): () =>
            _finish(keep: false),
      },
      child: Padding(
        // The label sits slightly above the middle.
        padding: const EdgeInsets.only(bottom: GridFrame.headHeight / 5),
        child: Center(
          child: EditableText(
            controller: _text,
            focusNode: _focus,
            style: theme.type.bodySmall.copyWith(color: color),
            textAlign: TextAlign.center,
            cursorColor: color,
            backgroundCursorColor: color,
            selectionColor: color.withValues(alpha: 0.3),
            keyboardAppearance: theme.colors.brightness,
            // [_finish] gives back the focus, not EditableText.
            onEditingComplete: () {},
            onSubmitted: (_) => _finish(keep: true),
          ),
        ),
      ),
    );
  }
}

class _GridPainter extends CustomPainter {
  _GridPainter({
    required this.page,
    required this.board,
    required this.selected,
    required this.editing,
    required this.camera,
    required this.ui,
    required this.hovered,
    required this.theme,
  }) : super(repaint: Listenable.merge([camera, ui, hovered]));

  final PenpotPage page;
  final Shape board;
  final Set<String> selected;

  /// This size is currently in the input field.
  final TrackRef? editing;
  final ValueListenable<Camera> camera;
  final GridUiState ui;
  final ValueListenable<TrackRef?> hovered;
  final PpTheme theme;

  Color get _color => theme.colors.accentQuaternary;

  @override
  void paint(Canvas canvas, Size size) {
    final frame = GridFrame(page, board, camera.value);
    canvas
      ..clipRect(Offset.zero & size)
      ..save()
      ..transform(frame.transform);
    final hover = ui.hover;
    final cells = frame.cells;
    bool isLit(GridCell cell) =>
        selected.contains(cell.id) ||
        hover is CellHit && hover.cell.id == cell.id;
    // Strong edges lie above the pale ones of the neighbors.
    for (final lit in const [false, true]) {
      for (final cell in cells) {
        if (isLit(cell) != lit) continue;
        final rect = frame.cellRect(cell);
        if (rect == null) continue;
        canvas.drawRect(
          rect,
          Paint()
            ..style = PaintingStyle.stroke
            ..strokeWidth = lit ? 2 : 1
            ..color = _color.withValues(alpha: lit ? 1 : 0.5),
        );
      }
    }
    for (final cell in cells) {
      if ((cell.areaName, frame.cellRect(cell)) case (
        final name?,
        final rect?,
      )) {
        _areaName(canvas, name, rect);
      }
    }

    canvas.drawPath(
      frame.strip,
      Paint()..color = _color.withValues(alpha: 0.1),
    );
    for (final column in const [true, false]) {
      _addButton(
        canvas,
        frame.addRect(column: column),
        lit: hover is AddTrackHit && hover.column == column,
      );
    }
    if (ui.drop case final drop?) {
      canvas.drawRect(_dropRect(frame, drop), Paint()..color = _color);
    }
    final track = switch (hover) {
      TrackHeadHit(:final track) => track,
      _ => hovered.value,
    };
    for (final ref in frame.tracks) {
      _head(
        canvas,
        frame,
        ref,
        lit: ref == track,
        onCanvas: hover is TrackHeadHit,
      );
    }
    for (final ref in frame.edges) {
      _marker(canvas, frame.markerCenter(ref), ref);
    }
    canvas.restore();
  }

  static Rect _dropRect(GridFrame frame, TrackRef drop) {
    final edge = frame.edgeRect(drop);
    return Rect.fromCenter(
      center: edge.center,
      width: drop.column ? 10 : edge.width,
      height: drop.column ? edge.height : 10,
    );
  }

  TextPainter _label(String text, TextStyle style, {double? maxWidth}) =>
      TextPainter(
        text: TextSpan(text: text, style: style),
        textDirection: TextDirection.ltr,
        maxLines: 1,
        ellipsis: maxWidth == null ? null : '…',
      )..layout(maxWidth: maxWidth ?? double.infinity);

  /// Writes [text] around [center], for rows from bottom to top.
  void _write(
    Canvas canvas,
    TextPainter text,
    Offset center, {
    bool turned = false,
  }) {
    canvas
      ..save()
      ..translate(center.dx, center.dy);
    if (turned) canvas.rotate(-math.pi / 2);
    text.paint(canvas, Offset(-text.width / 2, -text.height / 2));
    canvas.restore();
    text.dispose();
  }

  /// Name of an area, at the top right in its cell.
  void _areaName(Canvas canvas, String name, Rect cell) {
    final text = _label(
      name,
      theme.type.bodySmall.copyWith(
        color: _color,
        fontSize: 14,
        fontWeight: FontWeight.w600,
      ),
      maxWidth: math.max(0, cell.width - 16),
    );
    final box = Rect.fromLTWH(
      cell.right - text.width - 16,
      cell.top,
      text.width + 16,
      25,
    );
    canvas.drawRect(box, Paint()..color = _color.withValues(alpha: 0.3));
    _write(canvas, text, box.center);
  }

  void _addButton(Canvas canvas, Rect rect, {required bool lit}) {
    final alpha = lit ? 1.0 : 0.5;
    canvas.drawRRect(
      RRect.fromRectAndRadius(rect, const Radius.circular(4)),
      Paint()..color = _color.withValues(alpha: alpha),
    );
    final pen = Paint()
      ..strokeWidth = 1.4
      ..strokeCap = StrokeCap.round
      ..color = theme.colors.staticWhite.withValues(alpha: alpha);
    final center = rect.center;
    canvas
      ..drawLine(center.translate(-6.4, 0), center.translate(6.4, 0), pen)
      ..drawLine(center.translate(0, -6.4), center.translate(0, 6.4), pen);
  }

  void _head(
    Canvas canvas,
    GridFrame frame,
    TrackRef track, {
    required bool lit,
    required bool onCanvas,
  }) {
    if (frame.lengthOf(track) < GridFrame.smallest) return;
    final head = frame.headRect(track);
    if (lit) {
      final box = track.column
          ? Rect.fromLTRB(head.left + 18, head.top, head.right - 18, -5)
          : Rect.fromLTRB(head.left, head.top + 18, -5, head.bottom - 18);
      canvas.drawRRect(
        RRect.fromRectAndRadius(box, const Radius.circular(3)),
        Paint()..color = _color.withValues(alpha: 0.2),
      );
    }
    if (track == editing) return;
    final sizes = GridPlan(board);
    final json = (track.column ? sizes.columns : sizes.rows)[track.index];
    const middle = -GridFrame.headHeight * 0.6;
    _write(
      canvas,
      _label(
        GridEditor.sizeText(json),
        theme.type.bodySmall.copyWith(color: _color),
      ),
      track.column
          ? Offset(head.center.dx, middle)
          : Offset(middle, head.center.dy),
      turned: !track.column,
    );
    if (!lit || !onCanvas) return;
    if (frame.menuRect(track)?.center case final center?) {
      for (final step in const [-4.7, 0.0, 4.7]) {
        canvas.drawCircle(
          center + (track.column ? Offset(0, step) : Offset(step, 0)),
          1.2,
          Paint()..color = _color,
        );
      }
    }
  }

  /// Small flag with the number of the boundary, its tip points at it.
  void _marker(Canvas canvas, Offset center, TrackRef track) {
    canvas
      ..save()
      ..translate(center.dx, center.dy);
    if (!track.column) canvas.rotate(-math.pi / 2);
    const radius = 2.0;
    const width = 12.0;
    const shoulder = 5.0;
    const tip = 15.0;
    final path = Path()
      ..moveTo(-width + radius, -tip)
      ..lineTo(width - radius, -tip)
      ..quadraticBezierTo(width, -tip, width, -tip + radius)
      ..lineTo(width, shoulder)
      ..lineTo(0, tip)
      ..lineTo(-width, shoulder)
      ..lineTo(-width, -tip + radius)
      ..quadraticBezierTo(-width, -tip, -width + radius, -tip)
      ..close();
    canvas.drawPath(path, Paint()..color = _color);
    final text = _label(
      '${track.index + 1}',
      theme.type.bodySmall.copyWith(color: theme.colors.staticWhite),
    );
    text
      ..paint(canvas, Offset(-text.width / 2, -2 - text.height / 2))
      ..dispose();
    canvas.restore();
  }

  @override
  bool shouldRepaint(_GridPainter oldDelegate) => true;
}
