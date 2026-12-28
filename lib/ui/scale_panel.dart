import 'dart:math' as math;

import 'package:flutter/foundation.dart';
import 'package:flutter/widgets.dart';

import '../editor/editor_controller.dart';
import '../format/json_utils.dart';
import '../l10n/l10n.dart';
import 'controls.dart';
import 'theme.dart';
import 'tooltip.dart';

/// Right sidebar as long as scaling takes the content along (key K). After
/// `sidebar/scale.cljs` in Penpot.
class ScalePanel extends StatefulWidget {
  const ScalePanel({super.key, required this.controller});

  final EditorController controller;

  @override
  State<ScalePanel> createState() => _ScalePanelState();
}

class _ScalePanelState extends State<ScalePanel> {
  static const List<double> _presets = [0.5, 0.75, 1, 1.5, 2, 3, 4];

  static List<(Alignment, String)> get _anchors => [
    (Alignment.topLeft, tr('Top left')),
    (Alignment.topCenter, tr('Top center')),
    (Alignment.topRight, tr('Top right')),
    (Alignment.centerLeft, tr('Center left')),
    (Alignment.center, tr('Center')),
    (Alignment.centerRight, tr('Center right')),
    (Alignment.bottomLeft, tr('Bottom left')),
    (Alignment.bottomCenter, tr('Bottom center')),
    (Alignment.bottomRight, tr('Bottom right')),
  ];

  /// Selection that factor and anchor point apply to, and how large it was at
  /// the beginning.
  Set<String> _selection = const {};
  double? _size;
  Alignment _anchor = Alignment.center;

  @override
  Widget build(BuildContext context) {
    final controller = widget.controller;
    final shapes = controller.scalableShapes;
    final box = shapes.isEmpty
        ? null
        : shapes
              .map((shape) => shape.bounds)
              .reduce((a, b) => a.expandToInclude(b));
    if (!setEquals(_selection, controller.selection)) {
      _selection = {...controller.selection};
      _size = box?.longestSide;
      _anchor = Alignment.center;
    }
    final start = _size;
    final factor = box == null || start == null || start < 0.01
        ? 1.0
        : box.longestSide / start;
    void scaleBy(double by) => controller.scaleSelection(by, _anchor);

    Widget side(String label, String icon, double? length) => PpNumberField(
      label: label,
      icon: icon,
      value: length ?? 0,
      min: 0.01,
      discrete: true,
      enabled: length != null && length > 0.01,
      onChanged: (value, {required continuous}) => scaleBy(value / length!),
    );
    Widget row(Widget a, Widget b) => Row(
      crossAxisAlignment: CrossAxisAlignment.start,
      spacing: Sp.xs,
      children: [
        Expanded(child: a),
        Expanded(child: b),
      ],
    );
    return ListView(
      padding: const EdgeInsets.symmetric(vertical: Sp.s),
      children: [
        PpSection(
          title: tr('Size'),
          collapsible: false,
          children: [
            row(
              side(tr('Width'), 'character-w', box?.width),
              side(tr('Height'), 'character-h', box?.height),
            ),
          ],
        ),
        PpSection(
          title: tr('Scale and anchor point'),
          collapsible: false,
          children: [
            row(
              Row(
                children: [
                  Expanded(
                    child: PpNumberField(
                      label: tr('Scale'),
                      icon: 'scale',
                      value: factor,
                      min: 0.0001,
                      step: 0.1,
                      discrete: true,
                      enabled: box != null,
                      onChanged: (value, {required continuous}) =>
                          scaleBy(value / factor),
                    ),
                  ),
                  SizedBox(
                    width: 36,
                    child: PpSelect(
                      label: tr('Select scale'),
                      value: '',
                      selected: numberText(factor, digits: 2),
                      listWidth: 90,
                      enabled: box != null,
                      options: () => [
                        for (final value in _presets)
                          PpOption(
                            numberText(value, digits: 2),
                            '${numberText(value, digits: 2)}x',
                          ),
                      ],
                      onSelected: (option) =>
                          scaleBy(double.parse(option.id) / factor),
                    ),
                  ),
                ],
              ),
              Align(
                alignment: Alignment.centerLeft,
                child: _AnchorGrid(
                  value: _anchor,
                  onChanged: box == null
                      ? null
                      : (anchor) => setState(() => _anchor = anchor),
                ),
              ),
            ),
          ],
        ),
      ],
    );
  }
}

/// Nine points of a frame. The chosen one stays in place when scaling.
class _AnchorGrid extends StatelessWidget {
  const _AnchorGrid({required this.value, required this.onChanged});

  static const double _side = 24;
  static const double _middle = 60;

  final Alignment value;
  final ValueChanged<Alignment>? onChanged;

  @override
  Widget build(BuildContext context) {
    final colors = PpTheme.of(context).colors;
    double length(double at) => at == 0 ? _middle : _side;
    Widget point(Alignment anchor, String label) {
      final picked = anchor == value;
      return PpTooltip(
        message: tr('Anchor point {0}', [label]),
        child: Semantics(
          container: true,
          button: true,
          enabled: onChanged != null,
          selected: picked,
          label: tr('Anchor point {0}', [label]),
          child: Hover(
            builder: (context, hovered) => GestureDetector(
              behavior: HitTestBehavior.opaque,
              onTap: onChanged == null ? null : () => onChanged!(anchor),
              child: Container(
                width: length(anchor.x),
                height: length(anchor.y),
                alignment: Alignment.center,
                decoration: anchor == Alignment.center
                    ? BoxDecoration(
                        color: colors.backgroundPrimary,
                        borderRadius: BorderRadius.circular(8),
                      )
                    : null,
                child: Container(
                  // The border is on the outside around the point.
                  width: picked ? 14 : 10,
                  height: picked ? 14 : 10,
                  decoration: BoxDecoration(
                    color: onChanged == null
                        ? (picked
                              ? colors.accentPrimaryMuted
                              : colors.foregroundSecondary.withValues(
                                  alpha: 0.4,
                                ))
                        : picked
                        ? colors.accentPrimary
                        : hovered
                        ? colors.foregroundPrimary
                        : colors.foregroundSecondary,
                    borderRadius: BorderRadius.circular(picked ? 8 : 6),
                    border: picked
                        ? Border.all(color: colors.accentPrimaryMuted, width: 2)
                        : null,
                  ),
                ),
              ),
            ),
          ),
        ),
      );
    }

    final anchors = _ScalePanelState._anchors;
    final side = math.sqrt(anchors.length).round();
    return DecoratedBox(
      decoration: BoxDecoration(
        color: colors.backgroundTertiary,
        borderRadius: BorderRadius.circular(8),
      ),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          for (var row = 0; row < side; row++)
            Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                for (final (anchor, label)
                    in anchors.skip(row * side).take(side))
                  point(anchor, label),
              ],
            ),
        ],
      ),
    );
  }
}
