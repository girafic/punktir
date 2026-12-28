import 'dart:math' as math;

import 'package:flutter/gestures.dart';
import 'package:flutter/widgets.dart';

import '../l10n/l10n.dart';
import '../model/document.dart';
import '../model/shape.dart';
import '../render/canvas_renderer.dart';
import 'controls.dart';
import 'theme.dart';

/// Boards of the page as small pictures, below the header of the prototype
/// viewer. After `viewer/thumbnails.cljs` in Penpot.
class ViewerBoards extends StatefulWidget {
  const ViewerBoards({
    super.key,
    required this.renderer,
    required this.page,
    required this.boards,
    required this.current,
    required this.isExpanded,
    required this.onExpand,
    required this.onOpen,
    required this.onClose,
  });

  final CanvasRenderer renderer;
  final PenpotPage page;
  final List<Shape> boards;
  final int current;

  /// Shows all boards below each other instead of one row.
  final bool isExpanded;
  final ValueChanged<bool> onExpand;
  final ValueChanged<Shape> onOpen;
  final VoidCallback onClose;

  @override
  State<ViewerBoards> createState() => _ViewerBoardsState();
}

class _ViewerBoardsState extends State<ViewerBoards> {
  static const double _picture = 132;
  static const double _width = _picture + 2 * Sp.l;
  static const double _height = _picture + 2 * Sp.l + kControlHeight;

  late final ScrollController _scroll = ScrollController(
    initialScrollOffset: math.max(0, widget.current - 1) * _width,
  );

  @override
  void dispose() {
    _scroll.dispose();
    super.dispose();
  }

  void _onSignal(PointerSignalEvent event) {
    if (event is! PointerScrollEvent || !_scroll.hasClients) return;
    // A wheel only turns vertically, the row is horizontal.
    if (event.scrollDelta.dx != 0) return;
    GestureBinding.instance.pointerSignalResolver.register(
      event,
      (_) => _jump(event.scrollDelta.dy),
    );
  }

  void _jump(double by) => _scroll.jumpTo(
    (_scroll.offset + by).clamp(0, _scroll.position.maxScrollExtent),
  );

  @override
  Widget build(BuildContext context) {
    final PpTheme(:colors, :type) = PpTheme.of(context);
    final count = widget.boards.length;
    final isExpanded = widget.isExpanded;
    return ColoredBox(
      color: colors.backgroundSecondary,
      child: Column(
        mainAxisSize: isExpanded ? MainAxisSize.max : MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Padding(
            padding: const EdgeInsets.fromLTRB(Sp.xxl, Sp.xxl, Sp.xxl, 0),
            child: Row(
              spacing: Sp.xs,
              children: [
                Expanded(
                  child: Text(
                    count == 1 ? tr('1 board') : tr('{0} boards', [count]),
                    style: type.bodySmallMuted,
                  ),
                ),
                PpIconButton(
                  icon: 'arrow-down',
                  quarterTurns: isExpanded ? 2 : 0,
                  label: isExpanded ? tr('Collapse') : tr('Expand'),
                  onTap: () => widget.onExpand(!isExpanded),
                ),
                PpIconButton(
                  icon: 'close',
                  label: tr('Close'),
                  onTap: widget.onClose,
                ),
              ],
            ),
          ),
          if (isExpanded)
            Expanded(
              child: GridView.builder(
                gridDelegate: const SliverGridDelegateWithMaxCrossAxisExtent(
                  maxCrossAxisExtent: _width,
                  mainAxisExtent: _height,
                ),
                itemCount: count,
                itemBuilder: _item,
              ),
            )
          else
            SizedBox(
              height: _height,
              child: Stack(
                fit: StackFit.expand,
                children: [
                  Listener(
                    onPointerSignal: _onSignal,
                    child: ListView.builder(
                      controller: _scroll,
                      scrollDirection: Axis.horizontal,
                      itemExtent: _width,
                      itemCount: count,
                      itemBuilder: _item,
                    ),
                  ),
                  _arrow('arrow-left', tr('Scroll left'), -1),
                  _arrow('arrow-right', tr('Scroll right'), 1),
                ],
              ),
            ),
        ],
      ),
    );
  }

  /// Moves the row by one picture. Only there under the mouse.
  Widget _arrow(String icon, String label, int by) => Positioned(
    left: by < 0 ? 0 : null,
    right: by > 0 ? 0 : null,
    top: 0,
    bottom: 0,
    child: Center(
      child: Hover(
        builder: (context, hovered) => Opacity(
          opacity: hovered ? 1 : 0,
          child: DecoratedBox(
            decoration: BoxDecoration(
              color: PpTheme.of(context).colors.backgroundTertiary,
              borderRadius: BorderRadius.circular(8),
            ),
            child: SizedBox(
              height: 60,
              child: PpIconButton(
                icon: icon,
                label: label,
                width: 40,
                onTap: () => _jump(by * _width),
              ),
            ),
          ),
        ),
      ),
    ),
  );

  Widget _item(BuildContext context, int index) {
    final PpTheme(:colors, :type) = PpTheme.of(context);
    final board = widget.boards[index];
    final size = board.selrect.size;
    const room = _picture - 2 * Sp.xs;
    final zoom = size.isEmpty
        ? 0.0
        : math.min(room / size.width, room / size.height);
    return Semantics(
      button: true,
      label: tr('Board “{0}”', [board.name]),
      excludeSemantics: true,
      onTap: () => widget.onOpen(board),
      child: Hover(
        builder: (context, hovered) => GestureDetector(
          behavior: HitTestBehavior.opaque,
          onTap: () => widget.onOpen(board),
          child: Padding(
            padding: const EdgeInsets.all(Sp.l),
            child: Column(
              children: [
                Container(
                  width: _picture,
                  height: _picture,
                  alignment: Alignment.center,
                  decoration: BoxDecoration(
                    color: index == widget.current
                        ? colors.accentPrimaryMuted
                        : null,
                    border: hovered
                        ? Border.all(color: colors.accentPrimary)
                        : null,
                    borderRadius: BorderRadius.circular(8),
                  ),
                  child: zoom == 0
                      ? null
                      : ClipRect(
                          child: SizedBox.fromSize(
                            size: size * zoom,
                            child: widget.renderer.buildBoard(
                              page: widget.page,
                              boardId: board.id,
                              zoom: zoom,
                            ),
                          ),
                        ),
                ),
                Expanded(
                  child: Center(
                    child: Text(
                      board.name,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: type.bodySmallMuted,
                    ),
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}
