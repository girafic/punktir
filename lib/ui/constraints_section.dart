import 'package:flutter/widgets.dart';

import '../editor/editor_controller.dart';
import '../format/json_utils.dart';
import '../l10n/l10n.dart';
import '../model/shape.dart';
import 'controls.dart';
import 'theme.dart';
import 'tooltip.dart';

/// What an element holds on to when its board changes its size.
class ConstraintsSection extends StatelessWidget {
  const ConstraintsSection({
    super.key,
    required this.controller,
    required this.shapes,
  });

  final EditorController controller;
  final List<Shape> shapes;

  static const String _h = 'constraintsH';
  static const String _v = 'constraintsV';

  static List<PpOption> get _horizontal => [
    PpOption('left', tr('Left')),
    PpOption('right', tr('Right')),
    PpOption('leftright', tr('Left & Right')),
    PpOption('center', tr('Center')),
    PpOption('scale', tr('Scale')),
  ];

  static List<PpOption> get _vertical => [
    PpOption('top', tr('Top')),
    PpOption('bottom', tr('Bottom')),
    PpOption('topbottom', tr('Top & Bottom')),
    PpOption('center', tr('Center')),
    PpOption('scale', tr('Scale')),
  ];

  /// Common value of the selection, `null` for different ones.
  String? _value(String key) {
    final values = {
      for (final shape in shapes)
        shape.json[key] as String? ?? (key == _h ? 'left' : 'top'),
    };
    return values.length == 1 ? values.single : null;
  }

  void _set(Json attrs) => controller.updateSelected(
    tr('Constraints'),
    (s) => s.patched(attrs, touch: 'constraints-group'),
  );

  /// A click on a side turns it on or off. Without a side, the element grows
  /// along.
  void _toggle(String key, String side, String opposite, String both) {
    final value = _value(key);
    _set({
      key: value == side
          ? 'scale'
          : value == both
          ? opposite
          : value == opposite
          ? both
          : side,
    });
  }

  @override
  Widget build(BuildContext context) {
    // Only on the top level of a board something scrolls along.
    final fixable = shapes.every((s) => s.json['frameId'] == s.parentId);
    final fixed = shapes.every((s) => s.json['fixedScroll'] == true);
    return PpSection(
      title: tr('Constraints'),
      children: [
        Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          spacing: Sp.xs,
          children: [
            _widget(context),
            Expanded(
              child: Column(
                spacing: Sp.xs,
                children: [
                  _select(tr('Horizontal constraint'), _h, _horizontal),
                  _select(tr('Vertical constraint'), _v, _vertical),
                  if (fixable)
                    Padding(
                      padding: const EdgeInsets.symmetric(vertical: Sp.s),
                      child: PpCheck(
                        label: tr('Fix when scrolling'),
                        value: fixed,
                        onChanged: (value) => _set({'fixedScroll': value}),
                      ),
                    ),
                ],
              ),
            ),
          ],
        ),
      ],
    );
  }

  Widget _select(String label, String key, List<PpOption> options) {
    final value = _value(key);
    return PpSelect(
      label: label,
      value:
          options.where((o) => o.id == value).firstOrNull?.label ?? tr('Mixed'),
      options: () => options,
      onSelected: (option) => _set({key: option.id}),
    );
  }

  /// The small box with the four sides and the two axes in the middle.
  Widget _widget(BuildContext context) {
    final colors = PpTheme.of(context).colors;
    final h = _value(_h);
    final v = _value(_v);
    Widget bar(
      String label, {
      required Rect area,
      required bool upright,
      required bool active,
      required VoidCallback onTap,
    }) => Positioned.fromRect(
      rect: area,
      child: PpTooltip(
        message: label,
        child: Semantics(
          button: true,
          selected: active,
          label: label,
          child: Hover(
            builder: (context, hovered) {
              final lit = active || hovered;
              return GestureDetector(
                behavior: HitTestBehavior.opaque,
                onTap: onTap,
                child: Center(
                  child: Container(
                    width: upright ? 11 : 40,
                    height: upright ? 40 : 11,
                    padding: const EdgeInsets.all(Sp.xs),
                    decoration: BoxDecoration(
                      color: lit ? colors.accentPrimaryMuted : null,
                      borderRadius: BorderRadius.circular(8),
                    ),
                    child: DecoratedBox(
                      decoration: BoxDecoration(
                        color: lit
                            ? colors.accentPrimary
                            : colors.foregroundSecondary,
                        borderRadius: BorderRadius.circular(8),
                      ),
                    ),
                  ),
                ),
              );
            },
          ),
        ),
      ),
    );

    void center(String key) =>
        _set({key: _value(key) == 'center' ? 'scale' : 'center'});
    return Container(
      width: 108,
      height: 108,
      decoration: BoxDecoration(
        color: colors.backgroundTertiary,
        borderRadius: BorderRadius.circular(8),
      ),
      child: Stack(
        children: [
          Positioned.fromRect(
            rect: const Rect.fromLTWH(24, 24, 60, 60),
            child: DecoratedBox(
              decoration: BoxDecoration(
                color: colors.backgroundPrimary,
                borderRadius: BorderRadius.circular(8),
              ),
            ),
          ),
          bar(
            tr('Pin top'),
            area: const Rect.fromLTWH(24, 0, 60, 24),
            upright: false,
            active: v == 'top' || v == 'topbottom',
            onTap: () => _toggle(_v, 'top', 'bottom', 'topbottom'),
          ),
          bar(
            tr('Pin bottom'),
            area: const Rect.fromLTWH(24, 84, 60, 24),
            upright: false,
            active: v == 'bottom' || v == 'topbottom',
            onTap: () => _toggle(_v, 'bottom', 'top', 'topbottom'),
          ),
          bar(
            tr('Pin left'),
            area: const Rect.fromLTWH(0, 24, 24, 60),
            upright: true,
            active: h == 'left' || h == 'leftright',
            onTap: () => _toggle(_h, 'left', 'right', 'leftright'),
          ),
          bar(
            tr('Pin right'),
            area: const Rect.fromLTWH(84, 24, 24, 60),
            upright: true,
            active: h == 'right' || h == 'leftright',
            onTap: () => _toggle(_h, 'right', 'left', 'leftright'),
          ),
          bar(
            tr('Pin vertical center'),
            area: const Rect.fromLTWH(24, 42, 60, 24),
            upright: false,
            active: v == 'center',
            onTap: () => center(_v),
          ),
          bar(
            tr('Pin horizontal center'),
            area: const Rect.fromLTWH(42, 24, 24, 60),
            upright: true,
            active: h == 'center',
            onTap: () => center(_h),
          ),
        ],
      ),
    );
  }
}
