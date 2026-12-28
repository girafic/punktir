import 'package:flutter/foundation.dart';
import 'package:flutter/widgets.dart';

import '../editor/editor_controller.dart';
import '../editor/hit_test.dart';
import '../l10n/l10n.dart';
import '../model/document.dart';
import '../model/shape.dart';
import '../platform/held_keys.dart';
import '../render/camera.dart';
import 'controls.dart';
import 'layers_panel.dart';
import 'measures.dart';
import 'overlay_painter.dart';
import 'theme.dart';

/// Element of [board] at the position [at] of the page. Groups do not count,
/// but a boolean shape does as a whole, as in `inspect/render.cljs` from
/// Penpot.
Shape inspectedAt(
  PenpotPage page,
  Shape board,
  Offset at, {
  required double zoom,
}) {
  final chain = PageHitTester(
    page,
    tolerance: 2 / zoom,
    ignoresLocks: true,
  ).chainIn(board, at);
  return chain
          .where((shape) => shape.type == ShapeType.boolean)
          .firstOrNull ??
      chain.lastOrNull ??
      board;
}

/// Layers of the board that is shown, only for selecting. After
/// `inspect/left_sidebar.cljs` in Penpot.
class ViewerLayers extends StatefulWidget {
  const ViewerLayers({
    super.key,
    required this.controller,
    required this.page,
    required this.board,
  });

  /// As wide as in Penpot.
  static const double width = 256;

  final EditorController controller;
  final PenpotPage page;
  final Shape board;

  /// The board and everything in it, from top to bottom.
  static List<String> idsIn(PenpotPage page, Shape board) {
    final ids = <String>[];
    void visit(Shape shape) {
      ids.add(shape.id);
      for (final id in shape.children.reversed) {
        if (page[id] case final child?) visit(child);
      }
    }

    visit(board);
    return ids;
  }

  @override
  State<ViewerLayers> createState() => _ViewerLayersState();
}

class _ViewerLayersState extends State<ViewerLayers> {
  /// At first, everything is expanded.
  final Set<String> _collapsed = {};
  final ScrollController _scroll = ScrollController();
  Set<String> _shown = const {};

  @override
  void initState() {
    super.initState();
    widget.controller.addListener(_onSelection);
  }

  @override
  void dispose() {
    widget.controller.removeListener(_onSelection);
    _scroll.dispose();
    super.dispose();
  }

  List<(Shape, int)> _rows() {
    final rows = <(Shape, int)>[];
    void visit(Shape shape, int depth) {
      rows.add((shape, depth));
      if (_collapsed.contains(shape.id)) return;
      for (final id in shape.children.reversed) {
        if (widget.page[id] case final child?) visit(child, depth + 1);
      }
    }

    visit(widget.board, 0);
    return rows;
  }

  /// Brings into view what was clicked on the board.
  void _onSelection() {
    final selection = widget.controller.selection;
    if (setEquals(selection, _shown)) return;
    _shown = selection;
    if (selection.length == 1) {
      final parents = widget.page.ancestorsOf(selection.single);
      _collapsed.removeAll([for (final parent in parents) parent.id]);
      afterFrame(() {
        if (!mounted || !_scroll.hasClients) return;
        final at = _rows().indexWhere((row) => row.$1.id == selection.single);
        if (at < 0) return;
        final position = _scroll.position;
        final top = at * kControlHeight;
        final bottom = top + kControlHeight - position.viewportDimension;
        if (position.pixels > top) {
          position.jumpTo(top);
        } else if (position.pixels < bottom) {
          position.jumpTo(bottom);
        }
      });
    }
    setState(() {});
  }

  void _select(Shape shape) {
    final keyboard = HeldKeys.instance;
    if (keyboard.isShiftPressed) return _selectUpTo(shape);
    widget.controller.select(
      [shape.id],
      toggle: keyboard.isCommandPressed,
    );
  }

  /// Everything from the first to the last selected layer, [shape] included.
  void _selectUpTo(Shape shape) {
    final ids = ViewerLayers.idsIn(widget.page, widget.board);
    final wanted = {...widget.controller.selection, shape.id};
    widget.controller.select(
      ids.sublist(
        ids.indexWhere(wanted.contains),
        ids.lastIndexWhere(wanted.contains) + 1,
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final rows = _rows();
    return ColoredBox(
      color: PpTheme.of(context).colors.backgroundPrimary,
      child: ListView.builder(
        controller: _scroll,
        padding: const EdgeInsets.symmetric(vertical: Sp.s),
        itemExtent: kControlHeight,
        itemCount: rows.length,
        itemBuilder: (context, index) => _row(context, rows[index]),
      ),
    );
  }

  Widget _row(BuildContext context, (Shape, int) row) {
    final (shape, depth) = row;
    final PpTheme(:colors, :type) = PpTheme.of(context);
    final isSelected = widget.controller.selection.contains(shape.id);
    final isOpen = !_collapsed.contains(shape.id);
    return Hover(
      builder: (context, hovered) {
        final color = isSelected || hovered
            ? colors.accentPrimary
            : colors.foregroundSecondary;
        return GestureDetector(
          behavior: HitTestBehavior.opaque,
          onTap: () => _select(shape),
          child: Container(
            color: isSelected
                ? colors.backgroundQuaternary
                : hovered
                ? colors.backgroundSecondary
                : null,
            padding: EdgeInsets.only(left: Sp.xs + depth * Sp.l, right: Sp.s),
            child: Opacity(
              opacity: shape.hidden ? 0.7 : 1,
              child: Row(
                spacing: Sp.xs,
                children: [
                  // The board itself stays open, as in Penpot.
                  if (shape.children.isEmpty || depth == 0)
                    const SizedBox(width: Sp.l)
                  else
                    PpIconButton(
                      icon: 'arrow-right',
                      quarterTurns: isOpen ? 1 : 0,
                      label: isOpen ? tr('Collapse') : tr('Expand'),
                      width: Sp.l,
                      small: true,
                      onTap: () => setState(
                        () => isOpen
                            ? _collapsed.add(shape.id)
                            : _collapsed.remove(shape.id),
                      ),
                    ),
                  PpIcon.small(layerIcon(shape), color: color),
                  Expanded(
                    child: Text(
                      shape.name,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: type.bodySmall.copyWith(color: color),
                    ),
                  ),
                ],
              ),
            ),
          ),
        );
      },
    );
  }
}

/// Border around the selection and its distances to the element under the
/// pointer.
class ViewerMarks extends StatelessWidget {
  const ViewerMarks({
    super.key,
    required this.controller,
    required this.page,
    required this.camera,
    required this.state,
  });

  final EditorController controller;
  final PenpotPage page;
  final ValueListenable<Camera> camera;
  final ViewportUiState state;

  @override
  Widget build(BuildContext context) => IgnorePointer(
    child: ListenableBuilder(
      listenable: controller,
      builder: (context, _) {
        final theme = PpTheme.of(context);
        final selection = controller.selection;
        return CustomPaint(
          painter: MeasurePainter(
            page: page,
            selection: selection,
            camera: camera,
            state: state,
            theme: theme,
          ),
          foregroundPainter: _FramePainter(
            page: page,
            selection: selection,
            camera: camera,
            color: theme.colors.accentTertiary,
          ),
        );
      },
    ),
  );
}

class _FramePainter extends CustomPainter {
  _FramePainter({
    required this.page,
    required this.selection,
    required this.camera,
    required this.color,
  }) : super(repaint: camera);

  final PenpotPage page;
  final Set<String> selection;
  final ValueListenable<Camera> camera;
  final Color color;

  @override
  void paint(Canvas canvas, Size size) {
    final areas = [for (final id in selection) ?page[id]?.bounds];
    if (areas.isEmpty) return;
    final area = areas.reduce((a, b) => a.expandToInclude(b));
    canvas
      ..clipRect(Offset.zero & size)
      ..drawRect(
        Rect.fromPoints(
          camera.value.toScreen(area.topLeft),
          camera.value.toScreen(area.bottomRight),
        ),
        Paint()
          ..style = PaintingStyle.stroke
          ..color = color,
      );
  }

  @override
  bool shouldRepaint(_FramePainter old) =>
      page != old.page ||
      !setEquals(selection, old.selection) ||
      camera != old.camera ||
      color != old.color;
}
