import 'dart:math' as math;

import 'package:flutter/widgets.dart';

import 'theme.dart';

/// Field with a list that opens below it, or above it if there is more room.
/// It lies above everything else.
class PpDrop extends StatefulWidget {
  const PpDrop({
    super.key,
    required this.field,
    required this.list,
    this.width = 0,
    this.enabled = true,
    this.onClosed,
  });

  final Widget Function(BuildContext context, PpDropState drop) field;

  /// May be [PpDropState.height] high.
  final Widget Function(BuildContext context, PpDropState drop) list;

  /// The list is at least this wide, otherwise like the field.
  final double width;

  /// Without this, an open list closes.
  final bool enabled;
  final VoidCallback? onClosed;

  @override
  State<PpDrop> createState() => PpDropState();
}

class PpDropState extends State<PpDrop> {
  static const double _maxHeight = 400;

  final LayerLink _link = LayerLink();
  final OverlayPortalController _portal = OverlayPortalController();

  bool _isOpen = false;

  /// Position of the list relative to the field.
  bool _above = false;
  double _width = 0;
  double _shift = 0;
  double _height = _maxHeight;

  bool get isOpen => _isOpen;

  /// Room for the list.
  double get height => _height;

  void toggle() => _isOpen ? close() : open();

  void open() {
    if (_isOpen || !widget.enabled) return;
    final field = context.findRenderObject()! as RenderBox;
    final overlay =
        Overlay.of(context).context.findRenderObject()! as RenderBox;
    final at = field.localToGlobal(Offset.zero, ancestor: overlay);
    final below = overlay.size.height - at.dy - field.size.height - Sp.l;
    final above = at.dy - Sp.l;
    _above = below < 200 && above > below;
    _height = (_above ? above : below).clamp(80, _maxHeight);
    _width = math.max(widget.width, field.size.width);
    // Without enough room to the right, both end at the same place.
    final sticksOut = at.dx + _width + Sp.s > overlay.size.width;
    _shift = sticksOut ? math.max(field.size.width - _width, -at.dx) : 0;
    setState(() => _isOpen = true);
    _portal.show();
  }

  void close() {
    if (!_isOpen) return;
    setState(() => _isOpen = false);
    _portal.hide();
    widget.onClosed?.call();
  }

  @override
  void didUpdateWidget(PpDrop oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.enabled || !_isOpen) return;
    _isOpen = false;
    // The overlay may not change while building.
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted || _isOpen) return;
      if (_portal.isShowing) _portal.hide();
      widget.onClosed?.call();
    });
  }

  @override
  Widget build(BuildContext context) => TapRegion(
    groupId: this,
    child: OverlayPortal(
      controller: _portal,
      overlayChildBuilder: (context) {
        if (!_isOpen) return const SizedBox.shrink();
        final corner = _above ? Alignment.bottomLeft : Alignment.topLeft;
        return CompositedTransformFollower(
          link: _link,
          showWhenUnlinked: false,
          targetAnchor: _above ? Alignment.topLeft : Alignment.bottomLeft,
          followerAnchor: corner,
          offset: Offset(_shift, _above ? -Sp.xs : Sp.xs),
          child: Align(
            alignment: corner,
            child: TapRegion(
              groupId: this,
              onTapOutside: (_) => close(),
              child: SizedBox(width: _width, child: widget.list(context, this)),
            ),
          ),
        );
      },
      child: CompositedTransformTarget(
        link: _link,
        child: widget.field(context, this),
      ),
    ),
  );
}

/// Box around the entries of an open list.
class PpDropBox extends StatelessWidget {
  const PpDropBox({super.key, required this.height, required this.child});

  /// At most this high.
  final double height;
  final Widget child;

  @override
  Widget build(BuildContext context) {
    final colors = PpTheme.of(context).colors;
    return Container(
      constraints: BoxConstraints(maxHeight: height),
      padding: const EdgeInsets.symmetric(vertical: Sp.xs),
      decoration: BoxDecoration(
        color: colors.backgroundTertiary,
        borderRadius: BorderRadius.circular(8),
        border: Border.all(color: colors.backgroundQuaternary),
        boxShadow: [BoxShadow(color: colors.shadowDark, blurRadius: 12)],
      ),
      child: child,
    );
  }
}
