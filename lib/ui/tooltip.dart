import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/gestures.dart';
import 'package:flutter/widgets.dart';

import 'theme.dart';

/// Says what is below the mouse when it rests there, `ds/tooltip` in Penpot.
/// Of several inside one another, only the innermost shows up.
class PpTooltip extends StatefulWidget {
  const PpTooltip({super.key, required this.message, required this.child});

  /// Without a text there is none.
  final String message;
  final Widget child;

  /// How long the mouse has to rest.
  static const Duration delay = Duration(milliseconds: 700);

  @override
  State<PpTooltip> createState() => _PpTooltipState();
}

/// Tooltips in here open downwards, as from the toolbar and the headers.
class TipsBelow extends InheritedWidget {
  const TipsBelow({super.key, required super.child});

  static bool _of(BuildContext context) =>
      context.getInheritedWidgetOfExactType<TipsBelow>() != null;

  @override
  bool updateShouldNotify(TipsBelow oldWidget) => false;
}

class _PpTooltipState extends State<PpTooltip> {
  static _PpTooltipState? _current;
  static Timer? _timer;
  static OverlayEntry? _entry;

  static void _clear() {
    _timer?.cancel();
    _entry
      ?..remove()
      ..dispose();
    _timer = null;
    _entry = null;
    _current = null;
  }

  /// The inner ones report last and take over.
  void _enter(PointerEnterEvent event) {
    _clear();
    if (widget.message.isEmpty) return;
    _current = this;
    _timer = Timer(PpTooltip.delay, _show);
  }

  void _leave() {
    if (identical(_current, this)) _clear();
  }

  void _show() {
    _timer = null;
    final trigger = context.findRenderObject();
    final overlay = Overlay.maybeOf(context, rootOverlay: true);
    final theme = context.getInheritedWidgetOfExactType<PpTheme>();
    if (trigger is! RenderBox || overlay == null || theme == null) return;
    final space = overlay.context.findRenderObject()! as RenderBox;
    final tip = PpTip.beside(
      trigger.localToGlobal(Offset.zero, ancestor: space) & trigger.size,
      within: space.size,
      text: widget.message,
      style: theme.type.bodySmallMuted,
      below: TipsBelow._of(context),
      direction: Directionality.of(context),
    );
    _entry = OverlayEntry(
      builder: (_) => Positioned.fromRect(
        rect: tip.box,
        child: IgnorePointer(
          child: CustomPaint(
            painter: _TipPainter(
              tip: tip,
              fill: theme.colors.backgroundPrimary,
              line: theme.colors.accentPrimaryMuted,
            ),
            child: Padding(
              padding: PpTip.padding,
              child: Text(widget.message, style: theme.type.bodySmallMuted),
            ),
          ),
        ),
      ),
    );
    overlay.insert(_entry!);
  }

  @override
  void didUpdateWidget(PpTooltip oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.message != widget.message && _entry != null) _leave();
  }

  @override
  void dispose() {
    _leave();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => MouseRegion(
    opaque: false,
    onEnter: _enter,
    onExit: (_) => _leave(),
    child: Listener(onPointerDown: (_) => _leave(), child: widget.child),
  );
}

/// Which side of the element the tooltip is on.
enum TipSide { above, below, left, right }

/// Place and size of a tooltip.
class PpTip {
  const PpTip({required this.box, required this.side, required this.point});

  /// Chooses the first place that lies [within] the window: in the middle, or
  /// moved to the side near an edge.
  factory PpTip.beside(
    Rect trigger, {
    required Size within,
    required String text,
    required TextStyle style,
    bool below = false,
    TextDirection direction = TextDirection.ltr,
  }) {
    final painter = TextPainter(
      text: TextSpan(text: text, style: style),
      textDirection: direction,
    )..layout(maxWidth: maxWidth - padding.horizontal);
    // Rounded up, otherwise the last word can end up in a new line.
    final size = padding.inflateSize(
      Size(painter.width.ceilToDouble() + 1, painter.height.ceilToDouble()),
    );
    painter.dispose();

    final window = Offset.zero & within;
    final Offset(:dx, :dy) = trigger.center;
    final top = trigger.top - _gap - size.height;
    final bottom = trigger.bottom + _gap;
    // How far it covers the element when it is moved to the side.
    final cover = math.min(trigger.width, 32);
    final toLeft = trigger.left + cover - size.width;
    final toRight = trigger.right - cover;
    final middle = dx - size.width / 2;
    final (above, under) = (
      [
        for (final x in [middle, toLeft, toRight]) (TipSide.above, x, top),
      ],
      [
        for (final x in [middle, toLeft, toRight]) (TipSide.below, x, bottom),
      ],
    );
    final places = [
      if (below) ...[...under, ...above] else ...[...above, ...under],
      (TipSide.left, trigger.left - _gap - size.width, dy - size.height / 2),
      (TipSide.right, trigger.right + _gap, dy - size.height / 2),
    ];
    for (final (side, x, y) in places) {
      final box = Offset(x, y) & size;
      if (window.contains(box.topLeft) && window.contains(box.bottomRight)) {
        return PpTip(
          box: box,
          side: side,
          point: switch (side) {
            TipSide.above ||
            TipSide.below => (dx - x).clamp(_corner, size.width - _corner),
            _ => size.height / 2,
          },
        );
      }
    }
    // Nowhere enough room: into the window, over whatever is there.
    final x = middle.clamp(0, math.max(0, within.width - size.width));
    final y = top.clamp(0, math.max(0, within.height - size.height));
    return PpTip(
      box: Offset(x.toDouble(), y.toDouble()) & size,
      side: TipSide.above,
      point: (dx - x).clamp(_corner, size.width - _corner),
    );
  }

  static const double maxWidth = 352;
  static const EdgeInsets padding = EdgeInsets.symmetric(
    horizontal: Sp.m + 1,
    vertical: Sp.s + 1,
  );

  /// Between the element and the box, the arrow is in there.
  static const double _gap = 14;

  /// The arrow stays away from the rounded corners.
  static const double _corner = 14;

  final Rect box;
  final TipSide side;

  /// Tip of the arrow along that side.
  final double point;
}

class _TipPainter extends CustomPainter {
  const _TipPainter({
    required this.tip,
    required this.fill,
    required this.line,
  });

  final PpTip tip;
  final Color fill;
  final Color line;

  /// Half a square of 12 that stands on its corner.
  static const double _arrow = 8.5;

  @override
  void paint(Canvas canvas, Size size) {
    final box = RRect.fromRectAndRadius(
      (Offset.zero & size).deflate(0.5),
      const Radius.circular(4),
    );
    final area = Paint()..color = fill;
    final edge = Paint()
      ..color = line
      ..style = PaintingStyle.stroke;
    canvas
      ..drawRRect(box, area)
      ..drawRRect(box, edge);

    final (at, out, along) = switch (tip.side) {
      TipSide.above => (
        Offset(tip.point, size.height - 0.5),
        const Offset(0, 1),
        const Offset(1, 0),
      ),
      TipSide.below => (
        Offset(tip.point, 0.5),
        const Offset(0, -1),
        const Offset(1, 0),
      ),
      TipSide.left => (
        Offset(size.width - 0.5, tip.point),
        const Offset(1, 0),
        const Offset(0, 1),
      ),
      TipSide.right => (
        Offset(0.5, tip.point),
        const Offset(-1, 0),
        const Offset(0, 1),
      ),
    };
    final (from, to) = (at - along * _arrow, at + along * _arrow);
    final arrow = Path()
      ..moveTo(from.dx, from.dy)
      ..lineTo((at + out * _arrow).dx, (at + out * _arrow).dy)
      ..lineTo(to.dx, to.dy);
    // A little into the box, so that its edge does not run across the arrow.
    final base = Path.from(arrow)
      ..lineTo((to - out).dx, (to - out).dy)
      ..lineTo((from - out).dx, (from - out).dy)
      ..close();
    canvas
      ..drawPath(base, area)
      ..drawPath(arrow, edge);
  }

  @override
  bool shouldRepaint(_TipPainter oldDelegate) =>
      oldDelegate.tip != tip ||
      oldDelegate.fill != fill ||
      oldDelegate.line != line;
}
