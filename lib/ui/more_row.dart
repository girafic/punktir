import 'package:flutter/widgets.dart';

import '../l10n/l10n.dart';
import 'controls.dart';
import 'theme.dart';
import 'tooltip.dart';

/// Kind of a shadow or blur, with a button in front of it that shows its
/// values below.
class MoreRow extends StatelessWidget {
  const MoreRow({
    super.key,
    required this.isOpen,
    required this.onToggle,
    required this.label,
    required this.value,
    required this.options,
    required this.onSelected,
  });

  final bool isOpen;

  /// Missing while the effect is hidden, nothing can be chosen then either.
  final VoidCallback? onToggle;
  final String label;
  final String value;
  final List<PpOption> options;
  final ValueChanged<PpOption> onSelected;

  static const Radius _round = Radius.circular(8);

  @override
  Widget build(BuildContext context) {
    final colors = PpTheme.of(context).colors;
    final enabled = onToggle != null;
    final more = tr('Show/hide more options');
    return Row(
      spacing: 1,
      children: [
        PpTooltip(
          message: more,
          child: Semantics(
            container: true,
            button: true,
            enabled: enabled,
            expanded: isOpen,
            label: more,
            child: Hover(
              cursor: enabled
                  ? SystemMouseCursors.click
                  : SystemMouseCursors.basic,
              builder: (context, hovered) => GestureDetector(
                behavior: HitTestBehavior.opaque,
                onTap: onToggle,
                child: Container(
                  width: kControlHeight,
                  height: kControlHeight,
                  alignment: Alignment.center,
                  decoration: BoxDecoration(
                    color: !enabled
                        ? colors.backgroundPrimary
                        : isOpen || hovered
                        ? colors.backgroundQuaternary
                        : colors.backgroundTertiary,
                    borderRadius: const BorderRadius.horizontal(left: _round),
                    border: enabled
                        ? null
                        : Border.all(color: colors.backgroundQuaternary),
                  ),
                  child: Opacity(
                    opacity: enabled ? 1 : 0.35,
                    child: PpIcon(
                      'menu',
                      color: enabled && (isOpen || hovered)
                          ? colors.accentPrimary
                          : null,
                    ),
                  ),
                ),
              ),
            ),
          ),
        ),
        Expanded(
          child: PpSelect(
            label: label,
            value: value,
            enabled: enabled,
            radius: const BorderRadius.horizontal(right: _round),
            options: () => options,
            onSelected: onSelected,
          ),
        ),
      ],
    );
  }
}

/// Stands for entries that differ within the selection. They can only be
/// removed together.
class MixedRow extends StatelessWidget {
  const MixedRow({
    super.key,
    required this.label,
    required this.onRemove,
    this.text,
    this.icon = 'remove',
  });

  /// What the button does.
  final String label;
  final VoidCallback? onRemove;
  final String? text;
  final String icon;

  @override
  Widget build(BuildContext context) {
    final PpTheme(:colors, :type) = PpTheme.of(context);
    return Row(
      spacing: Sp.xs,
      children: [
        Expanded(
          child: Container(
            height: kControlHeight,
            padding: const EdgeInsets.symmetric(horizontal: Sp.s),
            alignment: Alignment.centerLeft,
            decoration: BoxDecoration(
              color: colors.backgroundTertiary,
              borderRadius: BorderRadius.circular(8),
            ),
            child: Text(
              text ?? tr('Mixed'),
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: type.bodySmall,
            ),
          ),
        ),
        if (onRemove != null)
          PpIconButton(icon: icon, label: label, onTap: onRemove),
      ],
    );
  }
}
