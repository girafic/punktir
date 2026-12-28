import 'dart:async';
import 'dart:ui' as ui;

import 'package:flutter/foundation.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';

import '../l10n/l10n.dart';
import 'theme.dart';

/// The canvas the way it currently looks: only the page, without selection and
/// guides.
class CanvasPixels {
  CanvasPixels(this.image, this._rgba, this.area);

  /// Captures [boundary], [ratio] are the pixels per unit.
  static Future<CanvasPixels?> of(
    RenderRepaintBoundary boundary,
    double ratio,
  ) async {
    var isStale = false;
    assert(() {
      isStale = boundary.debugNeedsPaint;
      return true;
    }());
    if (isStale) await WidgetsBinding.instance.endOfFrame;
    final image = await boundary.toImage(pixelRatio: ratio);
    final data = await image.toByteData();
    if (data == null || !boundary.attached) {
      image.dispose();
      return null;
    }
    return CanvasPixels(
      image,
      data,
      boundary.localToGlobal(Offset.zero) & boundary.size,
    );
  }

  final ui.Image image;
  final ByteData _rgba;

  /// Position in the window.
  final Rect area;

  /// Pixel in the image below the position [at] in the window.
  Offset pixelAt(Offset at) {
    final local = (at - area.topLeft) * (image.width / area.width);
    return Offset(local.dx.floorToDouble(), local.dy.floorToDouble());
  }

  Color? colorAt(Offset at) {
    final Offset(:dx, :dy) = pixelAt(at);
    if (dx < 0 || dy < 0 || dx >= image.width || dy >= image.height) {
      return null;
    }
    final rgba = _rgba.getUint32((dy * image.width + dx).toInt() * 4);
    return Color(rgba >> 8 | 0xFF000000);
  }
}

/// Picks up a color from the canvas as long as a color picker is open.
class Pipette extends ChangeNotifier {
  /// Captures the canvas. It registers it here as long as it exists.
  static Future<CanvasPixels?> Function()? source;

  static Pipette? maybeOf(BuildContext context) =>
      context.dependOnInheritedWidgetOfExactType<_PipetteScope>()?.pipette;

  final ValueNotifier<bool> _active = ValueNotifier(false);

  /// Whether something is currently being picked. Does not notify with every
  /// movement.
  ValueListenable<bool> get active => _active;

  ValueChanged<Color>? _onPick;
  bool _disposed = false;

  CanvasPixels? get pixels => _pixels;
  CanvasPixels? _pixels;

  /// Position in the window that the magnifier is about.
  Offset? get at => _at;
  Offset? _at;

  Future<void> start(ValueChanged<Color> onPick) async {
    stop();
    _onPick = onPick;
    _active.value = true;
    final pixels = await source?.call();
    if (_disposed || !identical(_onPick, onPick)) {
      pixels?.image.dispose();
      return;
    }
    if (pixels == null) return stop();
    _pixels = pixels;
    notifyListeners();
  }

  void moveTo(Offset at) {
    _at = at;
    notifyListeners();
  }

  /// Takes over the color below [at].
  void pickAt(Offset at) {
    final color = _pixels?.colorAt(at);
    final onPick = _onPick;
    stop();
    if (color != null) onPick?.call(color);
  }

  void stop() {
    if (_onPick == null) return;
    _onPick = null;
    _at = null;
    _pixels?.image.dispose();
    _pixels = null;
    _active.value = false;
    notifyListeners();
  }

  @override
  void dispose() {
    _disposed = true;
    _active.dispose();
    _onPick = null;
    _pixels?.image.dispose();
    super.dispose();
  }
}

class _PipetteScope extends InheritedWidget {
  const _PipetteScope({required this.pipette, required super.child});

  final Pipette pipette;

  @override
  bool updateShouldNotify(_PipetteScope old) => pipette != old.pipette;
}

/// Gives everything inside a [Pipette]. The area for picking the color then
/// lies below [child] and above everything else.
class PipetteLayer extends StatefulWidget {
  const PipetteLayer({super.key, required this.child});

  final Widget child;

  @override
  State<PipetteLayer> createState() => _PipetteLayerState();
}

class _PipetteLayerState extends State<PipetteLayer> {
  final Pipette _pipette = Pipette();
  final FocusNode _focus = FocusNode(debugLabel: 'Color picker');

  @override
  void initState() {
    super.initState();
    _pipette.addListener(_takeFocus);
  }

  @override
  void dispose() {
    _pipette.dispose();
    _focus.dispose();
    super.dispose();
  }

  /// Otherwise Esc would close the color picker.
  void _takeFocus() {
    if (_pipette.pixels == null || _focus.hasFocus) return;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted && _pipette.pixels != null) _focus.requestFocus();
    });
  }

  KeyEventResult _onKey(FocusNode node, KeyEvent event) {
    if (event.logicalKey != LogicalKeyboardKey.escape) {
      return KeyEventResult.ignored;
    }
    // Only put away the eyedropper, the color picker stays open.
    if (event is KeyDownEvent) _pipette.stop();
    return KeyEventResult.handled;
  }

  @override
  Widget build(BuildContext context) => _PipetteScope(
    pipette: _pipette,
    child: Stack(
      fit: StackFit.expand,
      children: [
        ListenableBuilder(
          listenable: _pipette,
          builder: (context, _) => switch (_pipette.pixels) {
            null => const SizedBox.shrink(),
            final pixels => Stack(
              children: [
                Positioned.fromRect(
                  rect: pixels.area,
                  child: Focus(
                    focusNode: _focus,
                    onKeyEvent: _onKey,
                    child: MouseRegion(
                      cursor: SystemMouseCursors.precise,
                      onEnter: (event) => _pipette.moveTo(event.position),
                      onHover: (event) => _pipette.moveTo(event.position),
                      child: Listener(
                        behavior: HitTestBehavior.opaque,
                        onPointerDown: (event) =>
                            _pipette.moveTo(event.position),
                        onPointerMove: (event) =>
                            _pipette.moveTo(event.position),
                        onPointerUp: (event) => _pipette.pickAt(event.position),
                      ),
                    ),
                  ),
                ),
              ],
            ),
          },
        ),
        widget.child,
      ],
    ),
  );
}

/// The pixels around the pointer, magnified four times as in Penpot.
class PipetteLoupe extends StatelessWidget {
  const PipetteLoupe({super.key, required this.pipette});

  final Pipette pipette;

  static const Size size = Size(260, 140);

  @override
  Widget build(BuildContext context) => Semantics(
    label: tr('Color picker loupe'),
    child: Center(
      child: CustomPaint(
        size: size,
        painter: _LoupePainter(
          pipette,
          PpTheme.of(context).colors.backgroundQuaternary,
        ),
      ),
    ),
  );
}

class _LoupePainter extends CustomPainter {
  _LoupePainter(this.pipette, this.ring) : super(repaint: pipette);

  final Pipette pipette;
  final Color ring;

  @override
  void paint(Canvas canvas, Size size) {
    final pixels = pipette.pixels;
    final at = pipette.at;
    if (pixels == null || at == null) return;
    // The pixel under the pointer lies exactly in the middle.
    final from = Rect.fromCenter(
      center: pixels.pixelAt(at) + const Offset(0.5, 0.5),
      width: size.width / 4,
      height: size.height / 4,
    );
    canvas
      ..save()
      ..clipRect(Offset.zero & size)
      ..drawImageRect(
        pixels.image,
        from,
        Offset.zero & size,
        Paint()..filterQuality = FilterQuality.none,
      )
      ..restore()
      ..drawCircle(
        size.center(Offset.zero),
        11,
        Paint()
          ..style = PaintingStyle.stroke
          ..strokeWidth = 2
          ..color = ring,
      );
  }

  @override
  bool shouldRepaint(_LoupePainter old) =>
      pipette != old.pipette || ring != old.ring;
}
