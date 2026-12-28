import 'package:flutter/widgets.dart';

import '../model/css_color.dart';
import '../format/json_utils.dart';
import '../l10n/l10n.dart';
import 'color_sliders.dart';
import 'controls.dart';
import 'theme.dart';

/// Number fields below the color field, `color_inputs.cljs` in Penpot.
class ColorInputs extends StatelessWidget {
  const ColorInputs({
    super.key,
    required this.color,
    required this.onChanged,
    required this.fades,
    required this.byHue,
    required this.asHsl,
    required this.onModel,
  });

  final PickedColor color;

  /// With an identifier as long as someone is dragging on a field.
  final void Function(PickedColor color, String? gesture) onChanged;

  /// With a field for the opacity.
  final bool fades;

  /// Hue, saturation and brightness instead of red, green and blue.
  final bool byHue;
  final bool asHsl;
  final void Function({required bool asHsl}) onModel;

  Widget _field(
    String label,
    double value,
    double max,
    PickedColor Function(double value) next, {
    String? icon,
    String? text,
  }) => PpNumberField(
    label: label,
    icon: icon,
    text: text,
    value: (value * 100).roundToDouble() / 100,
    min: 0,
    max: max,
    onChanged: (value, {required continuous}) =>
        onChanged(next(value), continuous ? 'channel-$label' : null),
  );

  List<Widget> _rgb() {
    final solid = color.solid;
    PickedColor mixed({double? r, double? g, double? b}) => PickedColor.of(
      Color.from(
        alpha: color.alpha,
        red: r ?? solid.r,
        green: g ?? solid.g,
        blue: b ?? solid.b,
      ),
    );
    double whole(double part) => (part * 255).roundToDouble();
    return [
      _field(
        tr('Red'),
        whole(solid.r),
        255,
        (value) => mixed(r: value / 255),
        icon: 'character-r',
      ),
      _field(
        tr('Green'),
        whole(solid.g),
        255,
        (value) => mixed(g: value / 255),
        icon: 'character-g',
      ),
      _field(
        tr('Blue'),
        whole(solid.b),
        255,
        (value) => mixed(b: value / 255),
        icon: 'character-b',
      ),
    ];
  }

  List<Widget> _hsb() {
    final hsv = color.hsv;
    return [
      _field(
        tr('Hue'),
        hsv.hue,
        360,
        (value) => PickedColor(hsv.withHue(value)),
        icon: 'character-h',
      ),
      _field(
        tr('Saturation'),
        hsv.saturation * 100,
        100,
        (value) => PickedColor(hsv.withSaturation(value / 100)),
        icon: 'character-s',
      ),
      _field(
        tr('Brightness'),
        hsv.value * 100,
        100,
        (value) => PickedColor(hsv.withValue(value / 100)),
        text: 'B(V)',
      ),
    ];
  }

  List<Widget> _hsl() {
    final hsl = color.hsl;
    return [
      _field(
        tr('Hue'),
        hsl.hue,
        360,
        (value) => PickedColor.ofHsl(hsl.withHue(value)),
        icon: 'character-h',
      ),
      _field(
        tr('Saturation'),
        hsl.saturation * 100,
        100,
        (value) => PickedColor.ofHsl(hsl.withSaturation(value / 100)),
        icon: 'character-s',
      ),
      _field(
        tr('Brightness'),
        hsl.lightness * 100,
        100,
        (value) => PickedColor.ofHsl(hsl.withLightness(value / 100)),
        icon: 'character-l',
      ),
    ];
  }

  void _onText(String text) {
    // Besides hex, everything works that CSS knows as a color.
    final typed =
        parseHexColor(text) ??
        switch (parseCssColor(text)) {
          final css? => parseHexColor(css.hex, css.opacity),
          null => null,
        };
    if (typed != null) {
      onChanged(PickedColor.of(typed).withAlpha(color.alpha), null);
    }
  }

  @override
  Widget build(BuildContext context) {
    final theme = PpTheme.of(context);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      spacing: Sp.xs,
      children: [
        if (byHue) _models(theme),
        Row(
          spacing: Sp.xs,
          children: [
            for (final field
                in !byHue
                    ? _rgb()
                    : asHsl
                    ? _hsl()
                    : _hsb())
              Expanded(child: field),
          ],
        ),
        Row(
          spacing: Sp.xs,
          children: [
            Expanded(
              flex: 2,
              child: PpTextField(
                value: hexOf(color.solid).substring(1).toUpperCase(),
                onSubmitted: _onText,
                leading: Padding(
                  padding: const EdgeInsets.symmetric(horizontal: Sp.s),
                  child: Text('HEX', style: theme.type.bodySmallMuted),
                ),
              ),
            ),
            if (fades)
              Expanded(
                child: _field(
                  tr('Opacity'),
                  color.alpha * 100,
                  100,
                  (value) => color.withAlpha(value / 100),
                  icon: 'character-a',
                ),
              ),
          ],
        ),
      ],
    );
  }

  /// HSB is known from other programs, HSL from CSS.
  Widget _models(PpTheme theme) => Align(
    alignment: Alignment.centerLeft,
    child: Container(
      padding: const EdgeInsets.all(Sp.xxs),
      margin: const EdgeInsets.only(bottom: Sp.xs),
      decoration: BoxDecoration(
        color: theme.colors.backgroundTertiary,
        borderRadius: BorderRadius.circular(6),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        spacing: Sp.xs,
        children: [
          for (final (label, hsl) in const [('HSB', false), ('HSL', true)])
            Semantics(
              button: true,
              selected: hsl == asHsl,
              child: Hover(
                builder: (context, hovered) => GestureDetector(
                  behavior: HitTestBehavior.opaque,
                  onTap: () => onModel(asHsl: hsl),
                  child: Container(
                    padding: const EdgeInsets.symmetric(
                      horizontal: Sp.s,
                      vertical: Sp.xxs,
                    ),
                    decoration: BoxDecoration(
                      color: hsl == asHsl
                          ? theme.colors.backgroundPrimary
                          : null,
                      borderRadius: BorderRadius.circular(4),
                    ),
                    child: Text(
                      label,
                      style: theme.type.bodySmall.copyWith(
                        color: hsl == asHsl
                            ? theme.colors.accentPrimary
                            : hovered
                            ? theme.colors.foregroundPrimary
                            : theme.colors.foregroundSecondary,
                      ),
                    ),
                  ),
                ),
              ),
            ),
        ],
      ),
    ),
  );
}
