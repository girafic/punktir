import 'dart:math' as math;

import 'package:flutter/gestures.dart';
import 'package:flutter/widgets.dart';

import '../format/json_utils.dart';
import '../l10n/l10n.dart';
import 'theme.dart';

/// Color in the color picker. Hue and saturation stay even for black, white and
/// gray, so the rounded color from the document never counts.
@immutable
class PickedColor {
  const PickedColor(this.hsv, [this._hsl]);

  /// [HSVColor.fromColor] rounds the opacity, 50 % would become 50.2.
  PickedColor.of(Color color)
    : this(HSVColor.fromColor(color).withAlpha(color.a));

  /// Calculated from HSL, which stays exactly as it is.
  PickedColor.ofHsl(HSLColor hsl)
    : this(HSVColor.fromColor(hsl.toColor()).withAlpha(hsl.alpha), hsl);

  final HSVColor hsv;
  final HSLColor? _hsl;

  HSLColor get hsl => _hsl ?? HSLColor.fromColor(hsv.toColor());
  double get alpha => hsv.alpha;

  /// Without opacity.
  Color get solid => hsv.withAlpha(1).toColor();

  PickedColor withAlpha(double alpha) =>
      PickedColor(hsv.withAlpha(alpha), _hsl?.withAlpha(alpha));
}

/// Reports the whole new value while dragging. Everything from one drag has the
/// same [gesture] and becomes one step in the history.
typedef ColorDragged = void Function(PickedColor color, String gesture);

/// The three ways to drag a color, in the order of the tabs.
enum ColorModel {
  ramp('RGBA', 'rgba'),
  wheel('Color wheel', 'rgba-complementary'),
  bars('HSBA', 'hsva');

  const ColorModel(this._label, this.icon);

  final String _label;
  String get label => tr(_label);
  final String icon;
}

/// Field for saturation and brightness, hue and opacity below it, `ramp.cljs`
/// in Penpot.
class ColorRamp extends StatelessWidget {
  const ColorRamp({
    super.key,
    required this.color,
    required this.onChanged,
    required this.fades,
  });

  final PickedColor color;
  final ColorDragged onChanged;

  /// With a slider for the opacity.
  final bool fades;

  @override
  Widget build(BuildContext context) {
    final colors = PpTheme.of(context).colors;
    final hsv = color.hsv;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        const SizedBox(height: Sp.m),
        _DragArea(
          label: tr('Saturation and brightness'),
          height: 140,
          painter: _FieldPainter(hsv, colors),
          onMoved: (at, gesture) => onChanged(
            PickedColor(hsv.withSaturation(at.dx).withValue(1 - at.dy)),
            gesture,
          ),
        ),
        const SizedBox(height: Sp.m),
        SizedBox(
          height: 52,
          child: Row(
            spacing: Sp.xs,
            children: [
              CustomPaint(
                size: const Size.square(52),
                painter: _BulletPainter(hsv, colors),
              ),
              Expanded(
                child: Column(
                  mainAxisAlignment: MainAxisAlignment.spaceBetween,
                  children: [
                    _bar(_Part.hue, color, onChanged),
                    if (fades) _bar(_Part.alpha, color, onChanged),
                  ],
                ),
              ),
            ],
          ),
        ),
      ],
    );
  }
}

/// Color wheel with the complementary color, brightness and opacity beside it,
/// `harmony.cljs` in Penpot.
class ColorWheel extends StatelessWidget {
  const ColorWheel({
    super.key,
    required this.color,
    required this.onChanged,
    required this.fades,
  });

  static const double _side = 196;

  /// This close to the complementary color, it counts as a click on it.
  static const double _reach = 10;

  final PickedColor color;
  final ColorDragged onChanged;
  final bool fades;

  /// Position on the wheel, the center is zero and the edge is one.
  static Offset placeOf(double hue, double saturation) =>
      Offset.fromDirection(-hue * math.pi / 180, saturation);

  static double _opposite(double hue) => (hue + 180) % 360;

  @override
  Widget build(BuildContext context) {
    final colors = PpTheme.of(context).colors;
    final hsv = color.hsv;
    return Padding(
      padding: const EdgeInsets.only(top: Sp.m, bottom: Sp.s),
      child: Row(
        children: [
          SizedBox(
            width: 52,
            height: 200,
            child: Row(
              spacing: Sp.xs,
              mainAxisAlignment: MainAxisAlignment.center,
              children: [
                _bar(_Part.wheelValue, color, onChanged, vertical: true),
                if (fades) _bar(_Part.alpha, color, onChanged, vertical: true),
              ],
            ),
          ),
          const SizedBox(width: Sp.s),
          SizedBox(
            width: _side,
            child: _DragArea(
              label: tr('Harmony'),
              height: _side,
              painter: _WheelPainter(hsv, colors),
              onPressed: (at, gesture) {
                final other = placeOf(_opposite(hsv.hue), hsv.saturation);
                final on = (Offset(at.dx, at.dy) * 2) - const Offset(1, 1);
                if ((on - other).distance * _side / 2 > _reach) return false;
                onChanged(
                  PickedColor(hsv.withHue(_opposite(hsv.hue))),
                  gesture,
                );
                return true;
              },
              onMoved: (at, gesture) {
                final on = (Offset(at.dx, at.dy) * 2) - const Offset(1, 1);
                onChanged(
                  PickedColor(
                    hsv
                        .withHue(-on.direction * 180 / math.pi % 360)
                        .withSaturation(math.min(on.distance, 1)),
                  ),
                  gesture,
                );
              },
            ),
          ),
        ],
      ),
    );
  }
}

/// One slider per value, HSB or HSL, `hsva.cljs` in Penpot.
class ColorBars extends StatelessWidget {
  const ColorBars({
    super.key,
    required this.color,
    required this.onChanged,
    required this.fades,
    required this.asHsl,
  });

  final PickedColor color;
  final ColorDragged onChanged;
  final bool fades;
  final bool asHsl;

  @override
  Widget build(BuildContext context) {
    final parts = [
      if (asHsl) ...[
        ('H', _Part.hslHue),
        ('S', _Part.hslSaturation),
        ('L', _Part.lightness),
      ] else ...[
        ('H', _Part.hue),
        ('S', _Part.saturation),
        ('B(V)', _Part.value),
      ],
      if (fades) ('A', _Part.alpha),
    ];
    return Padding(
      padding: const EdgeInsets.only(top: Sp.m, bottom: Sp.s),
      child: Column(
        spacing: Sp.s,
        children: [
          for (final (text, part) in parts)
            Row(
              children: [
                SizedBox(width: 32, child: PpHeadline(text)),
                Expanded(child: _bar(part, color, onChanged)),
              ],
            ),
        ],
      ),
    );
  }
}

/// What a slider changes.
enum _Part {
  hue('Hue'),
  saturation('Saturation'),
  value('Brightness'),
  wheelValue('Brightness'),
  hslHue('Hue'),
  hslSaturation('Saturation'),
  lightness('Brightness'),
  alpha('Opacity');

  const _Part(this._label);

  final String _label;
  String get label => tr(_label);

  static final List<Color> _rainbow = [
    for (var i = 0; i <= 6; i++)
      HSVColor.fromAHSV(1, i * 60.0 % 360, 1, 1).toColor(),
  ];

  List<Color> colorsOf(PickedColor color) {
    final hsv = color.hsv.withAlpha(1);
    final hsl = color.hsl.withAlpha(1);
    const black = Color(0xFF000000);
    const white = Color(0xFFFFFFFF);
    return switch (this) {
      hue || hslHue => _rainbow,
      saturation => [
        hsv.withSaturation(0).toColor(),
        hsv.withSaturation(1).toColor(),
      ],
      value => const [black, white],
      wheelValue => [black, hsv.withValue(1).toColor()],
      hslSaturation => [
        hsl.withSaturation(0).toColor(),
        hsl.withSaturation(1).toColor(),
      ],
      lightness => [black, hsl.withLightness(0.5).toColor(), white],
      alpha => [color.solid.withValues(alpha: 0), color.solid],
    };
  }

  double of(PickedColor color) => switch (this) {
    hue => color.hsv.hue / 360,
    saturation => color.hsv.saturation,
    value || wheelValue => color.hsv.value,
    hslHue => color.hsl.hue / 360,
    hslSaturation => color.hsl.saturation,
    lightness => color.hsl.lightness,
    alpha => color.alpha,
  };

  PickedColor set(PickedColor color, double to) => switch (this) {
    // 360 degrees would be the start again, the handle would jump back.
    hue => PickedColor(color.hsv.withHue(math.min(to * 360, 359.9))),
    saturation => PickedColor(color.hsv.withSaturation(to)),
    value || wheelValue => PickedColor(color.hsv.withValue(to)),
    hslHue => PickedColor.ofHsl(color.hsl.withHue(math.min(to * 360, 359.9))),
    hslSaturation => PickedColor.ofHsl(color.hsl.withSaturation(to)),
    lightness => PickedColor.ofHsl(color.hsl.withLightness(to)),
    alpha => color.withAlpha((to * 100).roundToDouble() / 100),
  };
}

Widget _bar(
  _Part part,
  PickedColor color,
  ColorDragged onChanged, {
  bool vertical = false,
}) => Builder(
  builder: (context) => SizedBox(
    width: vertical ? _BarPainter.thickness : null,
    child: _DragArea(
      label: part.label,
      height: vertical ? 200 : _BarPainter.thickness,
      painter: _BarPainter(
        colors: part.colorsOf(color),
        at: part.of(color),
        theme: PpTheme.of(context).colors,
        vertical: vertical,
        checkered: part == _Part.alpha,
      ),
      onMoved: (at, gesture) =>
          onChanged(part.set(color, vertical ? 1 - at.dy : at.dx), gesture),
    ),
  ),
);

/// Area for clicking and dragging. Positions are between zero and one.
class _DragArea extends StatefulWidget {
  const _DragArea({
    required this.label,
    required this.height,
    required this.painter,
    required this.onMoved,
    this.onPressed,
  });

  final String label;
  final double height;
  final CustomPainter painter;
  final void Function(Offset at, String gesture) onMoved;

  /// Whoever uses the press itself returns `true`. Then that is all.
  final bool Function(Offset at, String gesture)? onPressed;

  @override
  State<_DragArea> createState() => _DragAreaState();
}

class _DragAreaState extends State<_DragArea> {
  static int _gestures = 0;

  String _gesture = '';
  bool _taken = false;

  Offset _unit(Offset at) {
    final size = context.size!;
    return Offset(
      (at.dx / size.width).clamp(0.0, 1.0),
      (at.dy / size.height).clamp(0.0, 1.0),
    );
  }

  @override
  Widget build(BuildContext context) => Semantics(
    label: widget.label,
    child: MouseRegion(
      cursor: SystemMouseCursors.click,
      child: RawGestureDetector(
        behavior: HitTestBehavior.opaque,
        gestures: {
          _EagerPan: GestureRecognizerFactoryWithHandlers<_EagerPan>(
            _EagerPan.new,
            (pan) => pan
              ..onDown = (details) {
                _gesture = 'color-${_gestures++}';
                final at = _unit(details.localPosition);
                _taken = widget.onPressed?.call(at, _gesture) ?? false;
                if (!_taken) widget.onMoved(at, _gesture);
              }
              ..onUpdate = (details) {
                if (_taken) return;
                widget.onMoved(_unit(details.localPosition), _gesture);
              },
          ),
        },
        child: SizedBox(
          width: double.infinity,
          height: widget.height,
          child: CustomPaint(painter: widget.painter),
        ),
      ),
    ),
  );
}

/// Drags at once. Otherwise the color picker would scroll along on tablets.
class _EagerPan extends PanGestureRecognizer {
  @override
  void addAllowedPointer(PointerDownEvent event) {
    super.addAllowedPointer(event);
    resolve(GestureDisposition.accepted);
  }
}

/// Saturation to the right, brightness upwards.
class _FieldPainter extends CustomPainter {
  const _FieldPainter(this.color, this.theme);

  final HSVColor color;
  final PpColors theme;

  @override
  void paint(Canvas canvas, Size size) {
    final area = Offset.zero & size;
    canvas
      ..drawRect(
        area,
        Paint()
          ..shader = LinearGradient(
            colors: [
              const Color(0xFFFFFFFF),
              HSVColor.fromAHSV(1, color.hue, 1, 1).toColor(),
            ],
          ).createShader(area),
      )
      ..drawRect(
        area,
        Paint()
          ..shader = const LinearGradient(
            begin: Alignment.topCenter,
            end: Alignment.bottomCenter,
            colors: [Color(0x00000000), Color(0xFF000000)],
          ).createShader(area),
      );
    _knob(
      canvas,
      Offset(color.saturation * size.width, (1 - color.value) * size.height),
      theme.foregroundPrimary,
    );
  }

  @override
  bool shouldRepaint(_FieldPainter old) =>
      color != old.color || !identical(theme, old.theme);
}

class _WheelPainter extends CustomPainter {
  const _WheelPainter(this.color, this.theme);

  final HSVColor color;
  final PpColors theme;

  @override
  void paint(Canvas canvas, Size size) {
    final area = Offset.zero & size;
    final center = area.center;
    final radius = size.width / 2;
    canvas
      ..drawCircle(
        center,
        radius,
        Paint()
          ..shader = SweepGradient(
            // The hue runs counterclockwise.
            colors: _Part._rainbow.reversed.toList(),
          ).createShader(area),
      )
      ..drawCircle(
        center,
        radius,
        Paint()
          ..shader = const RadialGradient(
            colors: [Color(0xFFFFFFFF), Color(0x00FFFFFF)],
          ).createShader(area),
      );
    final ring = theme.foregroundPrimary;
    final hue = color.hue;
    _knob(
      canvas,
      center + ColorWheel.placeOf(hue, color.saturation) * radius,
      ring,
    );
    canvas.drawCircle(
      center +
          ColorWheel.placeOf(ColorWheel._opposite(hue), color.saturation) *
              radius,
      8,
      Paint()..color = ring,
    );
  }

  @override
  bool shouldRepaint(_WheelPainter old) =>
      color != old.color || !identical(theme, old.theme);
}

class _BarPainter extends CustomPainter {
  const _BarPainter({
    required this.colors,
    required this.at,
    required this.theme,
    required this.vertical,
    required this.checkered,
  });

  static const double thickness = 24;

  final List<Color> colors;
  final double at;
  final PpColors theme;
  final bool vertical;
  final bool checkered;

  @override
  void paint(Canvas canvas, Size size) {
    final frame = RRect.fromRectAndRadius(
      Offset.zero & size,
      const Radius.circular(6),
    );
    final inner = frame.deflate(1);
    canvas
      ..save()
      ..clipRRect(inner);
    if (checkered) paintCheckers(canvas, inner.outerRect);
    canvas
      ..drawRect(
        inner.outerRect,
        Paint()
          ..shader = LinearGradient(
            begin: vertical ? Alignment.bottomCenter : Alignment.centerLeft,
            end: vertical ? Alignment.topCenter : Alignment.centerRight,
            colors: colors,
          ).createShader(inner.outerRect),
      )
      ..restore()
      ..drawRRect(
        inner,
        Paint()
          ..style = PaintingStyle.stroke
          ..strokeWidth = 2
          ..color = theme.backgroundQuaternary,
      );
    final length = vertical ? size.height : size.width;
    // The handle stays completely on the bar.
    final along = (at * length).clamp(5.0, length - 5);
    final handle = RRect.fromRectAndRadius(
      Rect.fromCenter(
        center: vertical
            ? Offset(size.width / 2, size.height - along)
            : Offset(along, size.height / 2),
        width: vertical ? 25 : 10,
        height: vertical ? 10 : 25,
      ),
      const Radius.circular(4),
    );
    canvas
      ..drawRRect(handle, Paint()..color = theme.foregroundPrimary)
      // Otherwise it would disappear on an area of its own color.
      ..drawRRect(
        handle.deflate(0.5),
        Paint()
          ..style = PaintingStyle.stroke
          ..color = theme.backgroundQuaternary,
      );
  }

  @override
  bool shouldRepaint(_BarPainter old) =>
      at != old.at ||
      !identical(theme, old.theme) ||
      colors.first != old.colors.first ||
      colors.last != old.colors.last ||
      colors[colors.length ~/ 2] != old.colors[colors.length ~/ 2];
}

/// The color on the left, with its opacity on the right.
class _BulletPainter extends CustomPainter {
  const _BulletPainter(this.color, this.theme);

  final HSVColor color;
  final PpColors theme;

  @override
  void paint(Canvas canvas, Size size) {
    final frame = RRect.fromRectAndRadius(
      Offset.zero & size,
      const Radius.circular(8),
    );
    final half = Rect.fromLTWH(0, 0, size.width / 2, size.height);
    canvas
      ..save()
      ..clipRRect(frame);
    paintCheckers(canvas, frame.outerRect);
    canvas
      ..drawRect(half, Paint()..color = color.withAlpha(1).toColor())
      ..drawRect(
        half.shift(Offset(half.width, 0)),
        Paint()..color = color.toColor(),
      )
      ..restore()
      ..drawRRect(
        frame.deflate(1),
        Paint()
          ..style = PaintingStyle.stroke
          ..strokeWidth = 2
          ..color = theme.backgroundQuaternary,
      );
  }

  @override
  bool shouldRepaint(_BulletPainter old) =>
      color != old.color || !identical(theme, old.theme);
}

/// Checkerboard behind everything that can be transparent.
void paintCheckers(Canvas canvas, Rect area, {double cell = 6}) {
  canvas.drawRect(area, Paint()..color = const Color(0xFFFFFFFF));
  final grey = Paint()..color = const Color(0xFFC4C4C4);
  for (var row = 0; row * cell < area.height; row++) {
    for (var column = row % 2; column * cell < area.width; column += 2) {
      canvas.drawRect(
        Rect.fromLTWH(
          area.left + column * cell,
          area.top + row * cell,
          cell,
          cell,
        ).intersect(area),
        grey,
      );
    }
  }
}

void _knob(Canvas canvas, Offset center, Color ring) {
  final pen = Paint()..style = PaintingStyle.stroke;
  canvas
    ..drawCircle(
      center,
      7,
      pen
        ..strokeWidth = 4
        ..color = const Color(0x66000000),
    )
    ..drawCircle(
      center,
      7,
      pen
        ..strokeWidth = 2
        ..color = ring,
    );
}

/// Color field with rounded corners, like `swatch*` in Penpot.
class PpSwatch extends StatelessWidget {
  const PpSwatch({
    super.key,
    this.hex,
    this.opacity = 1,
    this.gradient,
    this.size = 24,
    this.round = false,
  });

  final String? hex;
  final double opacity;
  final Gradient? gradient;
  final double size;

  /// Colors from a library are round.
  final bool round;

  @override
  Widget build(BuildContext context) {
    final colors = PpTheme.of(context).colors;
    return Container(
      width: size,
      height: size,
      decoration: BoxDecoration(
        color: gradient == null
            ? parseHexColor(hex, opacity) ?? colors.backgroundQuaternary
            : null,
        gradient: gradient,
        borderRadius: BorderRadius.circular(round ? size / 2 : 4),
        border: Border.all(color: colors.accentDefault),
      ),
    );
  }
}
