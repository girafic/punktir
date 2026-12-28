import 'package:flutter/widgets.dart';

import '../editor/paint_edit.dart';
import '../editor/palette.dart';
import '../format/json_utils.dart';
import '../l10n/l10n.dart';
import 'color_picker.dart';
import 'color_tokens.dart';
import 'controls.dart';
import 'gradient_panel.dart';

/// Color picker for everything that can be a color, a gradient or an image.
class PaintPicker extends StatefulWidget {
  const PaintPicker({
    super.key,
    required this.entry,
    required this.prefix,
    required this.palette,
    required this.onChanged,
    this.onLibrary,
    this.onPickImage,
    this.image,
    this.tokens,
    this.byToken = false,
    this.footer,
    this.stop,
    this.onStop,
  });

  /// Fill or stroke, [prefix] is `fill` or `stroke`.
  final Json entry;
  final String prefix;
  final ColorPalette palette;

  /// [part] names the value that is being dragged. It becomes one step.
  final void Function(
    String label,
    Json Function(Json entry) update, {
    String? part,
  })
  onChanged;

  final LibraryPicked? onLibrary;

  /// Lets the user choose an image. Without it there are only colors and
  /// gradients.
  final VoidCallback? onPickImage;

  /// What is visible for an image.
  final Widget? image;
  final ColorTokens? tokens;
  final bool byToken;
  final Widget? footer;

  /// Chosen stop of a gradient, if it also counts elsewhere.
  final int? stop;
  final ValueChanged<int>? onStop;

  @override
  State<PaintPicker> createState() => _PaintPickerState();
}

class _PaintPickerState extends State<PaintPicker> {
  int _stop = 0;

  String get _prefix => widget.prefix;

  void _select(int stop) {
    setState(() => _stop = stop);
    widget.onStop?.call(stop);
  }

  void _patchStop(int index, String label, Json attrs, String? part) =>
      widget.onChanged(
        label,
        (entry) => withGradientStops(
          entry,
          _prefix,
          (stops) => [
            for (final (i, stop) in stops.indexed)
              i == index ? {...stop, ...attrs} : stop,
          ],
        ),
        part: part,
      );

  @override
  Widget build(BuildContext context) {
    final entry = widget.entry;
    final gradient = gradientOf(entry, _prefix);
    final isImage = asJson(entry['${_prefix}Image']) != null;
    final mode = isImage
        ? 'image'
        : gradient != null
        ? 'gradient'
        : 'color';
    final modes = {
      'color': trIn('color', 'Solid'),
      'gradient': tr('Gradient'),
      'image': tr('Image'),
    };
    final header = PpSelect(
      label: tr('Color type'),
      value: modes[mode]!,
      selected: mode,
      options: () => [
        for (final MapEntry(:key, :value) in modes.entries)
          if (key != 'image' || widget.onPickImage != null)
            PpOption(key, value),
      ],
      onSelected: (option) {
        if (option.id == mode && mode != 'image') return;
        if (option.id == 'image') return widget.onPickImage?.call();
        _select(0);
        widget.onChanged(
          tr('Color type'),
          (entry) => withGradientType(
            entry,
            _prefix,
            option.id == 'color' ? null : 'linear',
          ),
        );
      },
    );
    if (gradient == null) {
      return ColorPicker(
        header: header,
        image: isImage ? widget.image ?? const SizedBox.shrink() : null,
        footer: widget.footer,
        tokens: widget.tokens,
        byToken: widget.byToken,
        gradients: true,
        palette: widget.palette,
        color:
            (parseHexColor(entry['${_prefix}Color']) ?? const Color(0xFF000000))
                .withValues(alpha: doubleOr(entry['${_prefix}Opacity'], 1)),
        onColor: (hex, {gesture}) => widget.onChanged(
          tr('Color'),
          (entry) => withColor(entry, _prefix, color: hex),
          part: gesture,
        ),
        onOpacity: (value, {gesture}) => widget.onChanged(
          tr('Opacity'),
          (entry) => withColor(entry, _prefix, opacity: value),
          part: gesture,
        ),
        onLibrary: widget.onLibrary,
      );
    }
    final stops = gradientStops(gradient);
    final index = (widget.stop ?? _stop).clamp(0, stops.length - 1);
    final stop = stops.elementAtOrNull(index) ?? const {};
    return ColorPicker(
      header: header,
      footer: widget.footer,
      tokens: widget.tokens,
      byToken: widget.byToken,
      gradients: true,
      palette: widget.palette,
      onLibrary: widget.onLibrary,
      panel: GradientPanel(
        gradient: gradient,
        selected: index,
        onSelected: _select,
        onType: (type) => widget.onChanged(
          tr('Gradient type'),
          (entry) => withGradientType(entry, _prefix, type),
        ),
        onStops: (label, stops, {required selected, part}) {
          _select(selected);
          widget.onChanged(
            label,
            (entry) => withGradientStops(entry, _prefix, (_) => stops),
            part: part,
          );
        },
        onRotated: () => widget.onChanged(
          tr('Rotate gradient'),
          (entry) => withGradientAttrs(
            entry,
            _prefix,
            rotatedGradient(gradientOf(entry, _prefix) ?? const {}),
          ),
        ),
      ),
      color:
          parseHexColor(stop['color'], doubleOr(stop['opacity'], 1)) ??
          const Color(0xFF000000),
      onColor: (hex, {gesture}) =>
          _patchStop(index, tr('Stop color'), {'color': hex}, gesture),
      onOpacity: (value, {gesture}) =>
          _patchStop(index, tr('Stop opacity'), {'opacity': value}, gesture),
    );
  }
}
