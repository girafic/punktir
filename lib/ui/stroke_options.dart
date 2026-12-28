import 'package:flutter/widgets.dart';

import '../editor/paint_edit.dart';
import '../format/json_utils.dart';
import '../l10n/l10n.dart';
import '../model/paint_source.dart';
import '../model/shape.dart';
import 'controls.dart';
import 'theme.dart';

/// Choice from [options] that shows `null` as mixed.
Widget strokeSelect({
  required String label,
  required String value,
  required List<PpOption> options,
  required ValueChanged<String> onSelected,
  bool onlyIcon = false,
  bool enabled = true,
}) {
  final shown = options.where((o) => o.id == value).firstOrNull;
  return PpSelect(
    label: label,
    value: shown?.label ?? tr('Mixed'),
    icon: onlyIcon ? shown?.icon : null,
    enabled: enabled,
    listWidth: onlyIcon ? 140 : 0,
    options: () => options,
    onSelected: (option) => onSelected(option.id),
  );
}

/// Width, position and style of a stroke below its color.
class StrokeOptions extends StatefulWidget {
  const StrokeOptions({
    super.key,
    required this.stroke,
    required this.shapes,
    required this.onChanged,
    this.tokens,
  });

  final Json stroke;
  final List<Shape> shapes;

  /// Tokens for the field that sets the attributes it gets.
  final NumberTokens Function(Set<String> attrs)? tokens;

  /// With [mergeKey], several changes become one step in the history.
  final void Function(
    String label,
    Json Function(Json stroke) update, {
    String? mergeKey,
  })
  onChanged;

  @override
  State<StrokeOptions> createState() => _StrokeOptionsState();
}

class _StrokeOptionsState extends State<StrokeOptions> {
  static List<PpOption> get _alignments => [
    PpOption('center', tr('Center'), icon: 'stroke-center'),
    PpOption('inner', tr('Inside'), icon: 'stroke-inside'),
    PpOption('outer', tr('Outside'), icon: 'stroke-outside'),
  ];

  static List<PpOption> get _styles => [
    PpOption('solid', tr('Solid'), icon: 'stroke-solid'),
    PpOption('dotted', tr('Dotted'), icon: 'stroke-dotted'),
    PpOption('dashed', tr('Dashed'), icon: 'stroke-dashed'),
    PpOption('mixed', trIn('stroke', 'Mixed'), icon: 'stroke-mixed'),
  ];

  static List<PpOption> get _caps => [
    PpOption('none', trIn('cap', 'None')),
    PpOption('line-arrow', tr('Arrow'), icon: 'stroke-arrow', gap: true),
    PpOption('triangle-arrow', tr('Triangle'), icon: 'stroke-triangle'),
    PpOption('square-marker', tr('Rectangle'), icon: 'stroke-rectangle'),
    PpOption('circle-marker', tr('Circle'), icon: 'stroke-circle'),
    PpOption('diamond-marker', tr('Diamond marker'), icon: 'stroke-diamond'),
    PpOption('round', tr('Round'), icon: 'stroke-rounded', gap: true),
    PpOption('square', trIn('cap', 'Square'), icon: 'stroke-squared'),
  ];

  static List<(String, String)> get _sides => [
    (tr('Top (block start)'), 'stroke-top'),
    (tr('Right (inline end)'), 'stroke-right'),
    (tr('Bottom (block end)'), 'stroke-bottom'),
    (tr('Left (inline start)'), 'stroke-left'),
  ];

  bool _showsSides = false;

  void _set(String label, Json attrs) =>
      widget.onChanged(label, (e) => withPaintAttrs(e, attrs));

  @override
  Widget build(BuildContext context) {
    final stroke = widget.stroke;
    final shapes = widget.shapes;
    final onText = shapes.any((s) => s.type == ShapeType.text);
    final open = shapes.every(
      (s) => s.type == ShapeType.path && (s.pathData?.isOpen ?? false),
    );
    final hasSides = shapes.every((s) => s.hasStrokeSides);
    final width = doubleOr(stroke['strokeWidth'], 1);
    final style = stroke['strokeStyle'] as String? ?? 'solid';
    final enabled = stroke['hidden'] != true;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      spacing: Sp.xs,
      children: [
        Row(
          spacing: Sp.xs,
          children: [
            Expanded(
              flex: 3,
              child: PpNumberField(
                label: tr('Stroke width'),
                icon: 'stroke-size',
                value: hasSides && StrokeSpec.sidesOf(stroke) != null
                    ? null
                    : width,
                min: 0,
                tokens: widget.tokens?.call(const {'strokeWidth'}),
                onChanged: (value, {required continuous}) => widget.onChanged(
                  tr('Stroke width'),
                  (e) => withStrokeWidth(e, value),
                  mergeKey: continuous ? 'stroke-width' : null,
                ),
              ),
            ),
            // Open paths have no inside and outside.
            if (!open)
              Expanded(
                flex: 2,
                child: strokeSelect(
                  label: tr('Stroke position'),
                  value: stroke['strokeAlignment'] as String? ?? 'center',
                  options: _alignments,
                  onlyIcon: true,
                  enabled: enabled,
                  onSelected: (value) =>
                      _set(tr('Stroke position'), {'strokeAlignment': value}),
                ),
              ),
            if (!onText)
              Expanded(
                flex: 2,
                child: strokeSelect(
                  label: tr('Stroke style'),
                  value: style,
                  options: _styles,
                  onlyIcon: true,
                  enabled: enabled,
                  onSelected: (value) =>
                      _set(tr('Stroke style'), {'strokeStyle': value}),
                ),
              ),
            if (hasSides)
              PpIconButton(
                icon: 'stroke-extended',
                label: tr('Stroke per side'),
                active: _showsSides,
                onTap: () => setState(() => _showsSides = !_showsSides),
              ),
          ],
        ),
        if (hasSides && _showsSides)
          for (final row in const [
            [0, 1],
            [2, 3],
          ])
            Row(
              spacing: Sp.xs,
              children: [for (final side in row) Expanded(child: _side(side))],
            ),
        if (style == 'dashed' && !onText)
          Row(
            spacing: Sp.xs,
            children: [
              Expanded(
                child: _length(tr('Dash'), 'DASH', 'strokeDash', width),
              ),
              Expanded(
                child: _length(
                  trIn('stroke', 'Gap'),
                  'GAP',
                  'strokeGap',
                  width,
                ),
              ),
            ],
          ),
        if (open) _ends(enabled: enabled),
      ],
    );
  }

  Widget _side(int side) {
    final (name, icon) = _sides[side];
    final key = StrokeSpec.sideKeys[side];
    return PpNumberField(
      label: name,
      icon: icon,
      tokens: widget.tokens?.call({key}),
      value: doubleOr(
        widget.stroke[key],
        doubleOr(widget.stroke['strokeWidth'], 1),
      ),
      min: 0,
      onChanged: (value, {required continuous}) => widget.onChanged(
        tr('Stroke width'),
        (e) => withStrokeSide(e, key, value),
        mergeKey: continuous ? key : null,
      ),
    );
  }

  Widget _length(String label, String text, String key, double width) =>
      PpNumberField(
        label: label,
        text: text,
        value: doubleOr(widget.stroke[key], width + 10),
        min: 0,
        onChanged: (value, {required continuous}) => widget.onChanged(
          label,
          (e) => {...e, key: value},
          mergeKey: continuous ? key : null,
        ),
      );

  Widget _ends({required bool enabled}) {
    final start = widget.stroke['strokeCapStart'] as String?;
    final end = widget.stroke['strokeCapEnd'] as String?;
    Widget cap(String label, String key, String? value) => Expanded(
      child: strokeSelect(
        label: label,
        value: value ?? 'none',
        options: _caps,
        enabled: enabled,
        onSelected: (next) => _set(label, {key: next == 'none' ? null : next}),
      ),
    );
    return Row(
      spacing: Sp.xs,
      children: [
        cap(tr('Line start'), 'strokeCapStart', start),
        PpIconButton(
          icon: 'switch',
          label: tr('Switch'),
          onTap: start == end || !enabled
              ? null
              : () => _set(tr('Swap ends'), {
                  'strokeCapStart': end,
                  'strokeCapEnd': start,
                }),
        ),
        cap(tr('Line end'), 'strokeCapEnd', end),
      ],
    );
  }
}
