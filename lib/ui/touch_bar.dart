import 'dart:math' as math;

import 'package:flutter/foundation.dart';
import 'package:flutter/gestures.dart';
import 'package:flutter/widgets.dart';

import '../editor/editor_controller.dart';
import '../l10n/l10n.dart';
import '../platform/held_keys.dart';
import '../platform/settings.dart';
import 'above_keyboard.dart';
import 'controls.dart';
import 'theme.dart';

/// What a keyboard is missing for on a tablet, above the canvas, as in Penpot
/// Motion: Shift, Alt and Cmd that stay held until the next tap, undo and redo,
/// deleting, hiding the interface, and whether only the pen draws.
///
/// A finger drags it anywhere, and it can stand upright. Both stay that way on
/// this device.
class TouchBar extends StatefulWidget {
  const TouchBar({
    super.key,
    required this.controller,
    required this.settings,
    required this.canvas,
    required this.onUndo,
    required this.onRedo,
    required this.onDelete,
    required this.onInterface,
    this.panels,
    this.onPanel,
    this.palette = 0,
    this.corner = Size.zero,
  });

  final EditorController controller;
  final AppSettings settings;

  /// Where the canvas is between the sidebars. The bar is in the middle of its
  /// lower edge until someone moves it.
  final Rect canvas;
  final VoidCallback onUndo;
  final VoidCallback onRedo;
  final VoidCallback onDelete;

  /// Shows or hides the sidebars.
  final VoidCallback onInterface;

  /// Which sidebars are open in a narrow window, there they have buttons here.
  final ({bool left, bool right})? panels;
  final void Function({required bool left})? onPanel;

  /// Height of the palette at the lower edge, if it is open.
  final double palette;

  /// What is in the lower left corner of the canvas otherwise.
  final Size corner;

  /// As long as it lies on its side.
  static const double height = kControlHeight + 2 * Sp.m + 4;

  @override
  State<TouchBar> createState() => _TouchBarState();
}

class _TouchBarState extends State<TouchBar> {
  final GlobalKey _bar = GlobalKey();

  /// Middle of the bar while a finger drags it.
  Offset? _drag;

  static bool get _isApple => switch (defaultTargetPlatform) {
    TargetPlatform.iOS || TargetPlatform.macOS => true,
    _ => false,
  };

  @override
  void dispose() {
    // Nothing stays held without a button to let it go.
    WidgetsBinding.instance.addPostFrameCallback(
      (_) => HeldKeys.instance.release(),
    );
    super.dispose();
  }

  Size get _room => (context.findRenderObject()! as RenderBox).size;

  void _onDragStart(DragStartDetails _) {
    final bar = _bar.currentContext!.findRenderObject()! as RenderBox;
    final middle = bar.localToGlobal(
      bar.size.center(Offset.zero),
      ancestor: context.findRenderObject(),
    );
    setState(() => _drag = middle);
  }

  void _onDragUpdate(DragUpdateDetails details) {
    if (_drag case final drag?) setState(() => _drag = drag + details.delta);
  }

  void _onDragEnd(DragEndDetails _) {
    final room = _room;
    final drag = _drag;
    if (drag == null || room.isEmpty) return;
    // Someone may have dragged it beyond the edge.
    final kept = BarPlace.keep(
      drag,
      _bar.currentContext!.size!,
      room,
      covered: AboveKeyboard.coveredOf(context),
    );
    widget.settings.touchBarPlace = Offset(
      kept.dx / room.width,
      kept.dy / room.height,
    );
    setState(() => _drag = null);
  }

  void _delete() {
    // The guide that was tapped comes first, as with the Delete key.
    final guides = widget.controller.guides;
    if (guides.hovered.value case final guide?) {
      guides.hovered.value = null;
      return guides.remove(guide);
    }
    widget.onDelete();
  }

  bool get _canDelete {
    final controller = widget.controller;
    if (controller.isReadOnly || controller.editingTextId != null) return false;
    return controller.guides.hovered.value != null ||
        (controller.paths.isActive
            ? controller.paths.canEditNodes
            : controller.selection.isNotEmpty);
  }

  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: Listenable.merge([
      widget.controller,
      widget.controller.guides.hovered,
      widget.settings,
      HeldKeys.instance,
    ]),
    builder: (context, _) {
      final settings = widget.settings;
      final upright = settings.touchBarUpright;
      return CustomSingleChildLayout(
        delegate: BarPlace(
          canvas: widget.canvas,
          drag: _drag,
          place: settings.touchBarPlace,
          upright: upright,
          palette: widget.palette,
          corner: widget.corner,
          covered: AboveKeyboard.coveredOf(context),
        ),
        child: FittedBox(
          fit: BoxFit.scaleDown,
          // A finger that only trembles still taps the button below it.
          child: MediaQuery(
            data: MediaQuery.of(context).copyWith(
              gestureSettings: const DeviceGestureSettings(touchSlop: 4),
            ),
            child: Builder(
              builder: (context) => GestureDetector(
                key: _bar,
                behavior: HitTestBehavior.opaque,
                onPanStart: _onDragStart,
                onPanUpdate: _onDragUpdate,
                onPanEnd: _onDragEnd,
                onPanCancel: () => setState(() => _drag = null),
                child: _content(context, upright: upright),
              ),
            ),
          ),
        ),
      );
    },
  );

  Widget _content(BuildContext context, {required bool upright}) {
    final colors = PpTheme.of(context).colors;
    final controller = widget.controller;
    final settings = widget.settings;
    final separator = Container(
      width: upright ? kControlHeight : 1,
      height: upright ? 1 : kControlHeight,
      margin: upright
          ? const EdgeInsets.symmetric(vertical: Sp.m)
          : const EdgeInsets.symmetric(horizontal: Sp.m),
      color: colors.backgroundQuaternary,
    );
    return Semantics(
      container: true,
      explicitChildNodes: true,
      label: tr('Keys for touch'),
      child: Container(
        padding: const EdgeInsets.all(Sp.m),
        decoration: BoxDecoration(
          color: colors.backgroundPrimary,
          borderRadius: BorderRadius.circular(8),
          border: Border.all(color: colors.backgroundQuaternary, width: 2),
        ),
        child: Flex(
          direction: upright ? Axis.vertical : Axis.horizontal,
          mainAxisSize: MainAxisSize.min,
          spacing: Sp.xs,
          children: [
            for (final key in HeldKey.values) _HoldButton(key, isApple: _isApple),
            separator,
            PpIconButton(
              icon: 'undo',
              label: tr('Undo'),
              onTap: controller.canUndo ? widget.onUndo : null,
            ),
            PpIconButton(
              icon: 'redo',
              label: tr('Redo'),
              onTap: controller.canRedo ? widget.onRedo : null,
            ),
            if (_canDelete)
              PpIconButton(
                icon: 'delete',
                label: tr('Delete'),
                onTap: _delete,
              ),
            separator,
            if (widget.panels case final panels?) ...[
              PpIconButton(
                icon: 'layers',
                label: tr('Layers'),
                active: panels.left,
                onTap: () => widget.onPanel?.call(left: true),
              ),
              PpIconButton(
                icon: 'settings',
                label: tr('Design'),
                active: panels.right,
                onTap: () => widget.onPanel?.call(left: false),
              ),
            ],
            PpIconButton(
              icon: 'eye-off',
              label: tr('Show or hide the panels'),
              onTap: widget.onInterface,
            ),
            if (settings.penSeen)
              PpIconButton(
                icon: 'pentool',
                label: tr('Only the pen draws, a finger moves the canvas'),
                active: settings.fingersPan,
                onTap: () => settings.fingersPan = !settings.fingersPan,
              ),
            PpIconButton(
              icon: 'turn-bar',
              label: tr('Turn the bar'),
              active: upright,
              onTap: () => settings.touchBarUpright = !upright,
            ),
          ],
        ),
      ),
    );
  }
}

/// A key that stays held. On Apple devices with its sign, elsewhere with its
/// name.
class _HoldButton extends StatelessWidget {
  const _HoldButton(this.held, {required this.isApple});

  final HeldKey held;
  final bool isApple;

  @override
  Widget build(BuildContext context) {
    final keys = HeldKeys.instance;
    final name = switch (held) {
      HeldKey.shift => 'Shift',
      HeldKey.alt => isApple ? 'Option' : 'Alt',
      HeldKey.command => isApple ? 'Command' : 'Ctrl',
    };
    final label = tr('{0}: held until tapped again', [name]);
    void toggle() => keys.toggle(held);
    final icon = switch (held) {
      HeldKey.shift => 'shift',
      HeldKey.alt when isApple => 'option',
      HeldKey.command when isApple => 'command',
      _ => null,
    };
    if (icon != null) {
      return PpIconButton(
        icon: icon,
        label: label,
        active: keys.isHeld(held),
        onTap: toggle,
      );
    }
    final PpTheme(:colors, :type) = PpTheme.of(context);
    return Semantics(
      container: true,
      button: true,
      toggled: keys.isHeld(held),
      label: label,
      child: GestureDetector(
        behavior: HitTestBehavior.opaque,
        onTap: toggle,
        child: Container(
          width: kControlHeight,
          height: kControlHeight,
          alignment: Alignment.center,
          decoration: BoxDecoration(
            color: keys.isHeld(held) ? colors.backgroundQuaternary : null,
            borderRadius: BorderRadius.circular(8),
          ),
          child: ExcludeSemantics(
            child: Text(
              name,
              style: type.bodySmall.copyWith(
                color: keys.isHeld(held)
                    ? colors.accentPrimary
                    : colors.foregroundSecondary,
              ),
            ),
          ),
        ),
      ),
    );
  }
}

/// Where the [TouchBar] is.
class BarPlace extends SingleChildLayoutDelegate {
  const BarPlace({
    required this.canvas,
    this.drag,
    this.place,
    this.upright = false,
    this.palette = 0,
    this.corner = Size.zero,
    this.covered = 0,
  });

  final Rect canvas;

  /// Its middle right now, and where it was dropped as a part of the window.
  /// Without both, it belongs to the canvas.
  final Offset? drag;
  final Offset? place;
  final bool upright;
  final double palette;
  final Size corner;

  /// Height of the on-screen keyboard above the lower edge.
  final double covered;

  static const double _gap = Sp.s;

  /// Moves the middle of a bar of this [size] so that all of it stays visible.
  static Offset keep(
    Offset middle,
    Size size,
    Size room, {
    double covered = 0,
  }) {
    double within(double at, double length, double from, double to) {
      final first = from + length / 2 + _gap;
      return at.clamp(first, math.max(first, to - length / 2 - _gap));
    }

    return Offset(
      within(middle.dx, size.width, 0, room.width),
      within(middle.dy, size.height, 0, room.height - covered),
    );
  }

  @override
  BoxConstraints getConstraintsForChild(BoxConstraints constraints) =>
      constraints.loosen().deflate(const EdgeInsets.all(_gap));

  @override
  Offset getPositionForChild(Size size, Size childSize) {
    final middle =
        drag ??
        switch (place) {
          final place? => Offset(
            place.dx * size.width,
            place.dy * size.height,
          ),
          null => null,
        };
    final chosen = middle ?? _atCanvas(childSize);
    return keep(chosen, childSize, size, covered: covered) -
        childSize.center(Offset.zero);
  }

  Offset _atCanvas(Size size) {
    final below = math.max(covered, palette);
    if (upright) {
      return Offset(
        canvas.left + Sp.m + size.width / 2,
        (canvas.top + canvas.bottom - below) / 2,
      );
    }
    var x = canvas.center.dx;
    var y = canvas.bottom - below - Sp.m - size.height / 2;
    // Beside what is in the corner, or above it if there is no room.
    final from = canvas.left + corner.width + _gap + size.width / 2;
    if (!corner.isEmpty && covered == 0 && x < from) {
      if (from + size.width / 2 + _gap <= canvas.right) {
        x = from;
      } else {
        y -= corner.height;
      }
    }
    return Offset(x, y);
  }

  @override
  bool shouldRelayout(BarPlace old) =>
      canvas != old.canvas ||
      drag != old.drag ||
      place != old.place ||
      upright != old.upright ||
      palette != old.palette ||
      corner != old.corner ||
      covered != old.covered;
}
