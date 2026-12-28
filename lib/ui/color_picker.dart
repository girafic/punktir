import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/widgets.dart';

import '../editor/palette.dart';
import '../format/json_utils.dart';
import '../l10n/l10n.dart';
import 'color_inputs.dart';
import 'color_sliders.dart';
import 'color_swatches.dart';
import 'color_tokens.dart';
import 'controls.dart';
import 'dialogs.dart';
import 'pipette.dart';
import 'recent_colors.dart';
import 'theme.dart';

/// New color as `#rrggbb`. While dragging, all values have the same [gesture]
/// and become one step in the history.
typedef ColorChanged = void Function(String hex, {String? gesture});

/// Opens the color picker next to [anchor].
Future<void> showColorPicker(
  BuildContext anchor, {
  required Color color,
  required ColorPalette palette,
  required ColorChanged onColor,
  void Function(double opacity, {String? gesture})? onOpacity,
  LibraryPicked? onLibrary,
  ColorTokens? tokens,
  bool byToken = false,
}) => showBeside(
  anchor,
  (context) => ColorPicker(
    color: color,
    palette: palette,
    onColor: onColor,
    onOpacity: onOpacity,
    onLibrary: onLibrary,
    tokens: tokens,
    byToken: byToken,
  ),
);

/// Shows [builder] to the left of [anchor] or of the position [at] in the
/// window, a click beside it closes it, unless [passes] lets it through to what
/// is below.
Future<void> showBeside(
  BuildContext anchor,
  WidgetBuilder builder, {
  Offset? at,
  bool Function(Offset global)? passes,
}) {
  final Rect area;
  if (at != null) {
    area = at & Size.zero;
  } else {
    final box = anchor.findRenderObject()! as RenderBox;
    area = box.localToGlobal(Offset.zero) & box.size;
  }
  return showPpPopover<void>(
    anchor,
    passes: passes,
    builder: (context) => PipetteLayer(
      child: CustomSingleChildLayout(
        delegate: _Beside(area),
        child: Builder(builder: builder),
      ),
    ),
  );
}

/// Frame of the color picker.
class PickerFrame extends StatelessWidget {
  const PickerFrame({super.key, required this.children, this.scrolls = false});

  final List<Widget> children;

  /// Scrolls as a whole if there is not enough room for everything.
  final bool scrolls;

  @override
  Widget build(BuildContext context) {
    final colors = PpTheme.of(context).colors;
    final content = Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: children,
    );
    return Container(
      width: 284,
      padding: const EdgeInsets.all(Sp.m),
      decoration: BoxDecoration(
        color: colors.backgroundPrimary,
        borderRadius: BorderRadius.circular(8),
        border: Border.all(color: colors.backgroundQuaternary, width: 2),
        boxShadow: [BoxShadow(color: colors.shadowDark, blurRadius: 12)],
      ),
      child: scrolls ? SingleChildScrollView(child: content) : content,
    );
  }
}

/// To the left of the field, without room there to the right of it. With little
/// room shifted as far as necessary.
class _Beside extends SingleChildLayoutDelegate {
  const _Beside(this.anchor);

  final Rect anchor;

  @override
  BoxConstraints getConstraintsForChild(BoxConstraints constraints) =>
      constraints.loosen().deflate(const EdgeInsets.all(Sp.s));

  @override
  Offset getPositionForChild(Size size, Size childSize) {
    double fit(double wanted, double length, double available) =>
        math.max(Sp.s, math.min(wanted, available - length - Sp.s));
    final left = anchor.left - childSize.width - Sp.l;
    return Offset(
      fit(
        left < Sp.s && anchor.right + childSize.width + Sp.l < size.width
            ? anchor.right + Sp.l
            : left,
        childSize.width,
        size.width,
      ),
      fit(anchor.top - 60, childSize.height, size.height),
    );
  }

  @override
  bool shouldRelayout(_Beside oldDelegate) => anchor != oldDelegate.anchor;
}

/// Color picker, `colorpicker.cljs` in Penpot.
class ColorPicker extends StatefulWidget {
  const ColorPicker({
    super.key,
    required this.color,
    required this.palette,
    required this.onColor,
    this.onOpacity,
    this.onLibrary,
    this.gradients = false,
    this.header,
    this.panel,
    this.image,
    this.footer,
    this.tokens,
    this.byToken = false,
    this.picking = false,
  });

  /// Starts with the eyedropper right away.
  final bool picking;

  /// Choice between color, gradient and image, at the top right.
  final Widget? header;

  /// Is above the color field, for a gradient these are its stops.
  final Widget? panel;

  /// Is there instead of the color field if it is about an image.
  final Widget? image;

  /// Is at the very bottom.
  final Widget? footer;

  /// Shows the design tokens next to the colors too.
  final ColorTokens? tokens;

  /// Starts with the tokens.
  final bool byToken;

  final Color color;
  final ColorPalette palette;
  final ColorChanged onColor;
  final void Function(double opacity, {String? gesture})? onOpacity;

  /// Applies a color with its reference. Without one, only its value counts.
  final LibraryPicked? onLibrary;

  /// Offer gradients from the library too.
  final bool gradients;

  @override
  State<ColorPicker> createState() => _ColorPickerState();
}

class _ColorPickerState extends State<ColorPicker> {
  static int _gestures = 0;

  /// The chosen tab stays until the app closes.
  static ColorModel _model = ColorModel.ramp;
  static bool _asHsl = false;

  late PickedColor _value = PickedColor.of(widget.color);

  /// Whether someone has chosen a color here. The app remembers that one.
  bool _touched = false;
  late bool _byToken =
      widget.byToken && widget.tokens != null && !widget.tokens!.onlyFirst;
  Pipette? _pipette;

  @override
  void initState() {
    super.initState();
    if (widget.picking) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) unawaited(_pipette?.start(_take));
      });
    }
  }

  @override
  void didUpdateWidget(ColorPicker oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.color == oldWidget.color) return;
    // While dragging, the own color comes back rounded, that one does not
    // count.
    if (hexOf(widget.color) == hexOf(_value.solid) &&
        (widget.color.a - _value.alpha).abs() < 0.006) {
      return;
    }
    _remember();
    _value = PickedColor.of(widget.color);
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _pipette?.active.removeListener(_onPipette);
    _pipette = Pipette.maybeOf(context)?..active.addListener(_onPipette);
  }

  void _onPipette() => setState(() {});

  @override
  void dispose() {
    _pipette?.active.removeListener(_onPipette);
    _remember();
    super.dispose();
  }

  void _remember() {
    if (!_touched) return;
    _touched = false;
    final hex = hexOf(_value.solid);
    // Only afterwards, otherwise listeners would rebuild in the middle of
    // building.
    scheduleMicrotask(() => RecentColors.instance.add(hex));
  }

  void _set(PickedColor next, String? gesture) {
    final before = _value;
    _touched = true;
    setState(() => _value = next);
    if (next.hsv.withAlpha(1) != before.hsv.withAlpha(1)) {
      widget.onColor(hexOf(next.solid), gesture: gesture);
    }
    if (next.alpha != before.alpha) {
      widget.onOpacity?.call(next.alpha, gesture: gesture);
    }
  }

  /// Color from the canvas. It is always opaque, even if the old one was
  /// transparent.
  void _take(Color color) => _set(
    PickedColor.of(
      color,
    ).withAlpha(widget.onOpacity == null ? _value.alpha : 1),
    'pipette-${_gestures++}',
  );

  void _onShelf(ShelvedColor picked) {
    final color = parseHexColor(picked.hex, picked.opacity);
    // For a gradient, a color goes to the chosen stop.
    if (widget.onLibrary case final onLibrary?
        when picked.item != null &&
            (widget.panel == null || picked.gradient != null)) {
      if (color != null) setState(() => _value = PickedColor.of(color));
      return onLibrary(picked.item!, picked.fileId!);
    }
    if (color == null) return;
    _set(
      PickedColor.of(
        color,
      ).withAlpha(widget.onOpacity == null ? _value.alpha : color.a),
      'picker-${_gestures++}',
    );
  }

  /// There has to be this much height for only the colors at the bottom to
  /// scroll.
  double get _room =>
      520 +
      (widget.panel == null ? 0 : 255) +
      (widget.footer == null ? 0 : kControlHeight + Sp.m);

  @override
  Widget build(BuildContext context) => LayoutBuilder(
    builder: (context, constraints) =>
        _frame(context, scrolls: constraints.maxHeight < _room),
  );

  Widget _frame(BuildContext context, {required bool scrolls}) {
    final tokens = widget.tokens;
    final pipette = _pipette;
    final picking = pipette != null && pipette.active.value;
    final byToken = _byToken && tokens != null;
    final hasTop = pipette != null || widget.header != null || tokens != null;
    return PickerFrame(
      scrolls: scrolls,
      children: [
        if (hasTop) ...[
          Row(
            spacing: Sp.s,
            children: [
              if (byToken)
                Expanded(
                  child: PpHeadline(
                    tr('Color tokens'),
                    color: PpTheme.of(context).colors.foregroundSecondary,
                  ),
                )
              else ...[
                if (pipette != null && widget.image == null)
                  PpIconButton(
                    icon: 'picker',
                    label: tr('Pick a color from the canvas'),
                    active: picking,
                    onTap: () => picking
                        ? pipette.stop()
                        : unawaited(pipette.start(_take)),
                  ),
                const Spacer(),
                if (widget.header case final header?)
                  SizedBox(width: 116, child: header),
              ],
              if (tokens != null) _switch(tokens, byToken: byToken),
            ],
          ),
          const SizedBox(height: Sp.xs),
        ],
        if (byToken)
          Flexible(child: ColorTokenList(tokens: tokens))
        else if (widget.image case final image?)
          image
        else ...[
          ?widget.panel,
          _tabs(),
          if (picking)
            Padding(
              padding: const EdgeInsets.only(top: Sp.m, bottom: Sp.s),
              child: PipetteLoupe(pipette: pipette),
            )
          else
            _body(),
          const SizedBox(height: Sp.s),
          ColorInputs(
            color: _value,
            onChanged: _set,
            fades: widget.onOpacity != null,
            byHue: _model == ColorModel.bars,
            asHsl: _asHsl,
            onModel: ({required asHsl}) => setState(() => _asHsl = asHsl),
          ),
          Flexible(
            child: ColorSwatches(
              palette: widget.palette,
              gradients: widget.gradients && widget.onLibrary != null,
              onPicked: _onShelf,
              onAdd: switch (widget.palette.onAdd) {
                null => null,
                final add => () {
                  final item = add(hexOf(_value.solid), _value.alpha);
                  if (widget.panel == null) {
                    widget.onLibrary?.call(item, widget.palette.fileId);
                  }
                  return item;
                },
              },
            ),
          ),
        ],
        if (widget.footer case final footer?) ...[
          const SizedBox(height: Sp.m),
          footer,
        ],
      ],
    );
  }

  Widget _switch(ColorTokens tokens, {required bool byToken}) => PpIconChoice(
    options: [
      ('color', 'swatches', tr('Color')),
      (
        'token',
        'tokens',
        tokens.onlyFirst
            ? tr('Tokens only work for the first fill and the first stroke')
            : tr('Color tokens'),
      ),
    ],
    value: byToken ? 'token' : 'color',
    onChanged: tokens.onlyFirst
        ? null
        : (value) => setState(() => _byToken = value == 'token'),
  );

  Widget _tabs() {
    final colors = PpTheme.of(context).colors;
    return Container(
      padding: const EdgeInsets.all(Sp.xxs),
      decoration: BoxDecoration(
        color: colors.backgroundSecondary,
        borderRadius: BorderRadius.circular(8),
      ),
      child: Row(
        spacing: Sp.xxs,
        children: [
          for (final model in ColorModel.values)
            Expanded(
              child: LayoutBuilder(
                builder: (context, constraints) => PpIconButton(
                  icon: model.icon,
                  label: model.label,
                  width: constraints.maxWidth,
                  active: model == _model,
                  onTap: () => setState(() => _model = model),
                ),
              ),
            ),
        ],
      ),
    );
  }

  Widget _body() {
    final fades = widget.onOpacity != null;
    return switch (_model) {
      ColorModel.ramp => ColorRamp(
        color: _value,
        onChanged: _set,
        fades: fades,
      ),
      ColorModel.wheel => ColorWheel(
        color: _value,
        onChanged: _set,
        fades: fades,
      ),
      ColorModel.bars => ColorBars(
        color: _value,
        onChanged: _set,
        fades: fades,
        asHsl: _asHsl,
      ),
    };
  }
}
