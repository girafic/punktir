import 'dart:async';

import 'package:flutter/widgets.dart';

import '../editor/expression.dart';
import '../editor/paint_edit.dart';
import '../editor/palette.dart';
import '../format/json_utils.dart';
import '../l10n/l10n.dart';
import '../render/paints.dart';
import 'color_picker.dart';
import 'color_sliders.dart';
import 'color_tokens.dart';
import 'controls.dart';
import 'theme.dart';
import 'tooltip.dart';

/// Color of a library that a color comes from.
class LinkedColor {
  const LinkedColor({required this.name, required this.onDetach});

  final String name;

  /// The color stays, the reference goes.
  final VoidCallback onDetach;
}

/// Color field with hex input and optional opacity. A click on the color opens
/// the color picker.
class PpColorRow extends StatelessWidget {
  const PpColorRow({
    super.key,
    required this.color,
    required this.hex,
    required this.opacity,
    required this.onColor,
    this.palette,
    this.onOpacity,
    this.onLibrary,
    this.onOpen,
    this.tokens,
    this.link,
    this.gradient,
    this.placeholder,
  });

  final Color? color;

  /// Missing for gradients and images, [placeholder] is there then.
  final String? hex;
  final double? opacity;
  final String? placeholder;
  final Gradient? gradient;

  /// Only calculated when opening, it goes through the whole page.
  final ColorPalette Function()? palette;
  final ColorChanged onColor;
  final void Function(double value, {required bool continuous})? onOpacity;

  /// Color from the library, with a reference to it.
  final LibraryPicked? onLibrary;

  /// Opens something other than the simple color picker.
  final void Function(BuildContext anchor, {required bool byToken})? onOpen;

  /// Offers design tokens and shows the one attached to the color.
  final ColorTokens? tokens;

  /// Shows the name from the library instead of the value.
  final LinkedColor? link;

  static const Radius _round = Radius.circular(8);

  void _openPicker(BuildContext context, {bool byToken = false}) {
    if (onOpen case final open?) return open(context, byToken: byToken);
    final onOpacity = this.onOpacity;
    unawaited(
      showColorPicker(
        context,
        color: (color ?? parseHexColor(hex) ?? const Color(0xFF000000))
            .withValues(alpha: (opacity ?? 100) / 100),
        palette: palette!(),
        onColor: onColor,
        onOpacity: onOpacity == null
            ? null
            : (value, {gesture}) =>
                  onOpacity(value * 100, continuous: gesture != null),
        onLibrary: onLibrary,
        tokens: tokens,
        byToken: byToken,
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    if (tokens case final tokens?) {
      if (tokens.applied() case final name?) {
        return ColorTokenRow(
          name: name,
          tokens: tokens,
          hex: hex,
          opacity: (opacity ?? 100) / 100,
          onOpen: (context) => _openPicker(context, byToken: true),
        );
      }
    }
    // What a library determines cannot be changed here.
    final onOpacity = link == null ? this.onOpacity : null;
    // Color and opacity are one field with a gap in between.
    final radius = BorderRadius.horizontal(
      left: _round,
      right: onOpacity == null ? _round : Radius.zero,
    );
    return Row(
      spacing: Sp.xxs,
      children: [
        Expanded(child: _colorField(context, radius)),
        if (onOpacity != null)
          SizedBox(
            width: 60,
            child: PpNumberField(
              label: tr('Opacity'),
              text: '%',
              value: opacity,
              min: 0,
              max: 100,
              radius: const BorderRadius.horizontal(right: _round),
              onChanged: onOpacity,
            ),
          ),
      ],
    );
  }

  Widget _colorField(BuildContext context, BorderRadius radius) {
    final theme = PpTheme.of(context);
    final colors = theme.colors;
    final link = this.link;
    final share = opacity == null || opacity == 100
        ? null
        : '${formatNumber(opacity!)}%';
    final value = [
      hex ?? placeholder ?? tr('Gradient'),
      if (share != null && link != null) '- $share' else ?share,
    ].join(' ');
    final swatch = Padding(
      padding: const EdgeInsets.symmetric(horizontal: 6),
      child: PpTooltip(
        message: link == null ? value : '${link.name} ($value)',
        child: Semantics(
          button: true,
          label: tr('Select color'),
          child: GestureDetector(
            behavior: HitTestBehavior.opaque,
            onTap: () => _openPicker(context),
            child: PpSwatch(
              hex: color == null ? null : hex,
              gradient: gradient,
              opacity: (opacity ?? 100) / 100,
              size: 20,
              round: link != null,
            ),
          ),
        ),
      ),
    );
    if (hex == null || link != null) {
      return Hover(
        builder: (context, hovered) => GestureDetector(
          behavior: HitTestBehavior.opaque,
          onTap: () => _openPicker(context),
          child: Container(
            height: kControlHeight,
            decoration: BoxDecoration(
              color: hovered
                  ? colors.backgroundQuaternary
                  : colors.backgroundTertiary,
              borderRadius: radius,
            ),
            child: Row(
              children: [
                swatch,
                Expanded(
                  child: Text(
                    link?.name ?? placeholder ?? tr('Gradient'),
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: theme.type.bodySmall,
                  ),
                ),
                if (link != null && (hovered || isTouchDevice))
                  PpIconButton(
                    icon: 'detach',
                    label: tr('Detach'),
                    onTap: link.onDetach,
                  ),
              ],
            ),
          ),
        ),
      );
    }
    return PpTextField(
      value: hex!.replaceFirst('#', '').toUpperCase(),
      radius: radius,
      leading: swatch,
      onSubmitted: (text) {
        if (parseHexColor(text) == null) return;
        final digits = text.trim().replaceFirst('#', '');
        final full = digits.length == 3
            ? digits.split('').map((c) => '$c$c').join()
            : digits.substring(0, 6);
        onColor('#${full.toLowerCase()}');
      },
    );
  }
}

/// Gradient for a color field, `null` without two stops.
Gradient? gradientSwatch(Json? gradient) {
  if (gradient == null) return null;
  final stops = gradientStops(gradient);
  if (stops.length < 2) return null;
  final colors = [
    for (final stop in stops)
      parseHexColor(stop['color'] as String?, doubleOr(stop['opacity'], 1)) ??
          const Color(0x00000000),
  ];
  final (shown, at) = fineStops(colors, [
    for (final stop in stops) doubleOr(stop['offset'], 0),
  ]);
  return gradient['type'] == 'radial'
      ? RadialGradient(colors: shown, stops: at)
      : LinearGradient(colors: shown, stops: at);
}
