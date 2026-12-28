import 'package:flutter/widgets.dart';

import '../editor/editor_controller.dart';
import '../editor/variants.dart';
import '../l10n/l10n.dart';
import 'controls.dart';
import 'dialogs.dart';
import 'drop.dart';
import 'theme.dart';
import 'tooltip.dart';

/// Part of the component section for variants: on the set the names of the
/// properties, on a variant their values, on a copy the choice between them.
class VariantFields extends StatelessWidget {
  const VariantFields({
    super.key,
    required this.controller,
    required this.onNotice,
  });

  final EditorController controller;
  final ValueChanged<String> onNotice;

  @override
  Widget build(BuildContext context) {
    final variants = controller.variants;
    final rows = switch ((variants.selectedSet, variants.selectedCopies)) {
      (final set?, _) => _ofSet(context, set),
      (null, (:final set, copies: _)) => _ofCopies(context, set),
      _ => [
        if (variants.canCombine)
          PpButton(label: tr('Combine as variants'), onTap: variants.combine),
      ],
    };
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      spacing: Sp.xs,
      children: rows,
    );
  }

  List<Widget> _ofSet(BuildContext context, VariantSet set) {
    final variants = controller.variants;
    final chosen = variants.selectedIn(set);
    final editable = !set.container.blocked;
    return [
      ReorderableList(
        shrinkWrap: true,
        physics: const NeverScrollableScrollPhysics(),
        itemCount: set.names.length,
        onReorderItem: variants.moveProperty,
        itemBuilder: (context, index) => Padding(
          key: ValueKey(set.names[index]),
          padding: const EdgeInsets.only(bottom: Sp.xs),
          child: _grip(
            index,
            shown: editable && set.names.length > 1,
            child: chosen.isEmpty
                ? _property(context, set, index, editable: editable)
                : _value(context, set, chosen, index, editable: editable),
          ),
        ),
      ),
      ?_warning(context, set, chosen),
    ];
  }

  /// Handle for reordering in the margin on the left.
  static Widget _grip(int index, {required bool shown, required Widget child}) {
    if (!shown) return child;
    return Hover(
      cursor: MouseCursor.defer,
      builder: (context, hovered) => Stack(
        clipBehavior: Clip.none,
        children: [
          child,
          if (hovered || isTouchDevice)
            Positioned(
              left: -Sp.m,
              top: 0,
              child: ReorderableDragStartListener(
                index: index,
                child: const MouseRegion(
                  cursor: SystemMouseCursors.grab,
                  child: SizedBox(
                    width: Sp.m,
                    height: kControlHeight,
                    child: Center(child: PpIcon.small('reorder')),
                  ),
                ),
              ),
            ),
        ],
      ),
    );
  }

  Widget _nameField(VariantSet set, int index, {required bool editable}) =>
      PpTextField(
        value: set.names[index],
        enabled: editable,
        onSubmitted: (name) => controller.variants.renameProperty(index, name),
      );

  /// Name and all values of a property.
  Widget _property(
    BuildContext context,
    VariantSet set,
    int index, {
    required bool editable,
  }) => Column(
    crossAxisAlignment: CrossAxisAlignment.stretch,
    children: [
      Row(
        spacing: Sp.xs,
        children: [
          Expanded(child: _nameField(set, index, editable: editable)),
          PpIconButton(
            icon: 'remove',
            label: set.names.length > 1
                ? tr('Remove property')
                : tr('Variant should have at least one property'),
            onTap: editable && set.names.length > 1
                ? () => controller.variants.removeProperty(index)
                : null,
          ),
        ],
      ),
      Padding(
        padding: const EdgeInsets.fromLTRB(Sp.s, Sp.xs, Sp.s, Sp.xs),
        child: Text(
          [
            // Empty ones come last.
            for (final value in set.valuesOf(index))
              if (value.isNotEmpty) value,
            if (set.valuesOf(index).contains('')) '--',
          ].join(', '),
          maxLines: 2,
          overflow: TextOverflow.ellipsis,
          style: PpTheme.of(context).type.bodySmallMuted,
        ),
      ),
    ],
  );

  /// Name of a property and its value on the variants [chosen]. The list has
  /// the values of the others.
  Widget _value(
    BuildContext context,
    VariantSet set,
    List<Variant> chosen,
    int index, {
    required bool editable,
  }) {
    final values = {for (final v in chosen) v.properties[index].value};
    final value = values.length == 1 ? values.single : null;
    return Row(
      spacing: Sp.xs,
      children: [
        Expanded(flex: 3, child: _nameField(set, index, editable: editable)),
        Expanded(
          flex: 5,
          child: PpDrop(
            enabled: editable,
            field: (context, drop) => PpTextField(
              value: value ?? tr('Mixed'),
              hint: '--',
              enabled: editable,
              onSubmitted: (value) => controller.variants.setValue(index, value),
              suffix: Hover(
                builder: (context, hovered) => GestureDetector(
                  behavior: HitTestBehavior.opaque,
                  onTap: editable ? drop.toggle : null,
                  child: SizedBox(
                    width: Sp.xxl,
                    height: kControlHeight,
                    child: Center(
                      child: PpIcon.small(
                        'arrow-down',
                        color: hovered
                            ? PpTheme.of(context).colors.foregroundPrimary
                            : null,
                      ),
                    ),
                  ),
                ),
              ),
            ),
            list: (context, drop) => PpDropBox(
              height: drop.height,
              child: ListView(
                shrinkWrap: true,
                padding: EdgeInsets.zero,
                children: [
                  for (final option in set.valuesOf(index))
                    _option(context, option, isActive: option == value, () {
                      drop.close();
                      PpTextField.commitActive();
                      controller.variants.setValue(index, option);
                    }),
                ],
              ),
            ),
          ),
        ),
      ],
    );
  }

  static Widget _option(
    BuildContext context,
    String value,
    VoidCallback onTap, {
    required bool isActive,
  }) {
    final PpTheme(:colors, :type) = PpTheme.of(context);
    return Hover(
      builder: (context, hovered) => GestureDetector(
        behavior: HitTestBehavior.opaque,
        onTap: onTap,
        child: Container(
          height: kControlHeight,
          padding: const EdgeInsets.symmetric(horizontal: Sp.s),
          decoration: BoxDecoration(
            color: hovered || isActive ? colors.backgroundQuaternary : null,
            borderRadius: BorderRadius.circular(8),
          ),
          child: Row(
            children: [
              Expanded(
                child: Text(
                  value.isEmpty ? _empty : value,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: type.bodySmall.copyWith(
                    color: isActive ? colors.accentPrimary : null,
                  ),
                ),
              ),
              if (isActive) PpIcon.small('tick', color: colors.accentPrimary),
            ],
          ),
        ),
      ),
    );
  }

  static String get _empty => '(${tr('Empty')})';

  List<Widget> _ofCopies(BuildContext context, VariantSet set) {
    final variants = controller.variants;
    final current = [
      for (final shape in controller.selectedShapes)
        ?set.ofComponent(shape.json['componentId']),
    ];
    void choose(int index, String value) {
      final notice = variants.switchTo(index, value);
      if (notice != null) onNotice(notice);
    }

    String? valueOf(int index) {
      final values = {for (final v in current) v.properties[index].value};
      return values.length == 1 ? values.single : null;
    }

    return [
      for (final (i, name) in set.names.indexed)
        _labelled(
          context,
          name,
          switch (_onOff(set.valuesOf(i))) {
            (:final on, :final off) => Padding(
              padding: const EdgeInsets.only(left: Sp.s),
              child: Align(
                alignment: Alignment.centerLeft,
                child: PpSwitch(
                  label: name,
                  value: valueOf(i) == null ? null : valueOf(i) == on,
                  onChanged: (value) => choose(i, value ? on : off),
                ),
              ),
            ),
            null => PpSelect(
              label: name,
              value: switch (valueOf(i)) {
                null => tr('Mixed'),
                '' => _empty,
                final value => value,
              },
              options: () => [
                for (final value in set.valuesOf(i))
                  PpOption(value, value.isEmpty ? _empty : value),
              ],
              onSelected: (option) => choose(i, option.id),
            ),
          },
        ),
      ?_copyWarning(context, set),
    ];
  }

  // --- Notices ---------------------------------------------------------------

  /// What is wrong with the names and values of the set or of the variants
  /// [chosen]. Invalid names come first.
  Widget? _warning(BuildContext context, VariantSet set, List<Variant> chosen) {
    final wrong = set.malformed;
    final same = set.duplicates;
    if (chosen.isEmpty) {
      return wrong.isNotEmpty
          ? _hint(
              context,
              tr('Some variants have invalid names'),
              action: tr('Locate invalid variants'),
              onTap: () => _select(wrong),
            )
          : same.isNotEmpty
          ? _hint(
              context,
              tr('Some variants have identical properties and values'),
              action: tr('Locate duplicated variants'),
              onTap: () => _select(same),
            )
          : null;
    }
    int among(List<Variant> found) => chosen
        .where((v) => found.any((other) => other.main.id == v.main.id))
        .length;
    if (among(wrong) case final count when count > 0) {
      final text = chosen.length == 1
          ? tr('This variant has an invalid name.')
          : count == chosen.length
          ? tr('These variants have invalid names.')
          : tr('Some of these variants have invalid names.');
      return _hint(
        context,
        tr('{0} Try to follow this structure:', [text]),
        example: tr('[property]=[value], [property]=[value]'),
      );
    }
    if (among(same) case final count when count > 0) {
      final text = chosen.length == 1
          ? tr(
              'This variant has the same properties and values as another '
              'variant.',
            )
          : count == chosen.length
          ? tr('These variants have identical properties and values.')
          : tr('Some of these variants have identical properties and values.');
      return _hint(
        context,
        tr('{0} Adjust the values so they can be retrieved.', [text]),
      );
    }
    return null;
  }

  Widget? _copyWarning(BuildContext context, VariantSet set) =>
      set.malformed.isNotEmpty
      ? _hint(
          context,
          tr(
            'This component has variants with invalid names. Ensure each '
            'variant follows the correct structure.',
          ),
          action: tr('Locate invalid variants'),
          onTap: () => _select(set.malformed, on: set),
        )
      : set.duplicates.isNotEmpty
      ? _hint(
          context,
          tr(
            'This component has conflicting variants. Make sure each '
            'variation has a unique set of property values.',
          ),
          action: tr('Locate conflicting variants'),
          onTap: () => _select(set.duplicates, on: set),
        )
      : null;

  /// Selects the main components, with [on] on another page too.
  void _select(List<Variant> variants, {VariantSet? on}) {
    final pages = controller.document?.pages ?? const [];
    final index = on == null
        ? -1
        : pages.indexWhere((page) => page.id == on.page.id);
    if (index >= 0) controller.selectPage(index);
    controller.select([for (final variant in variants) variant.main.id]);
  }

  Widget _hint(
    BuildContext context,
    String text, {
    String? example,
    String? action,
    VoidCallback? onTap,
  }) {
    final PpTheme(:colors, :type) = PpTheme.of(context);
    return Container(
      padding: const EdgeInsets.all(Sp.m),
      decoration: BoxDecoration(
        borderRadius: BorderRadius.circular(8),
        border: Border.all(color: colors.backgroundQuaternary),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        spacing: Sp.xs,
        children: [
          PpIcon('msg-neutral', color: colors.foregroundSecondary),
          Text(text, style: type.bodySmall),
          if (example != null) Text(example, style: type.bodySmallMuted),
          if (action != null)
            Semantics(
              button: true,
              child: Hover(
                builder: (context, _) => GestureDetector(
                  behavior: HitTestBehavior.opaque,
                  onTap: onTap,
                  child: Text(
                    action,
                    style: type.bodySmall.copyWith(color: colors.accentPrimary),
                  ),
                ),
              ),
            ),
        ],
      ),
    );
  }

  /// Why own changes sometimes stay when switching the variant.
  static Future<void> showHelp(BuildContext context) {
    final type = PpTheme.of(context).type;
    Widget rule(String text, [String? detail]) => Padding(
      padding: const EdgeInsets.only(left: Sp.m),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text('•  $text', style: type.bodySmall),
          if (detail != null) Text(detail, style: type.bodySmallMuted),
        ],
      ),
    );
    return showPpPopover<void>(
      context,
      barrier: const Color(0x99000000),
      builder: (context) => PpDialog(
        title: tr('How variants stay connected'),
        actions: [
          PpButton(
            label: tr('Close'),
            onTap: () => Navigator.of(context).pop(),
          ),
        ],
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          spacing: Sp.s,
          children: [
            Text(
              tr(
                'To maintain changes when you switch variants, Penpot '
                'connects layers that:',
              ),
              style: type.bodySmall,
            ),
            rule(tr('Share the same name.')),
            rule(
              tr('Are the same type.'),
              tr(
                'Rectangle, ellipse, paths and boolean operations count as '
                'the same type.',
              ),
            ),
            rule(
              tr('Are at the same hierarchy level.'),
              tr('Groups, boards and layouts are considered equivalent.'),
            ),
            Text(
              tr(
                'Any changes (like renaming or grouping) will break the '
                'connection, but you can undo to restore it.',
              ),
              style: type.bodySmall,
            ),
          ],
        ),
      ),
    );
  }

  /// Pairs such as “on” and “off” are a switch, as in Penpot.
  static ({String on, String off})? _onOff(List<String> values) {
    if (values.length != 2) return null;
    for (final (on, off) in const [
      ('on', 'off'),
      ('yes', 'no'),
      ('true', 'false'),
      ('ja', 'nein'),
      ('an', 'aus'),
    ]) {
      for (final (a, b) in [(values[0], values[1]), (values[1], values[0])]) {
        if (a.trim().toLowerCase() == on && b.trim().toLowerCase() == off) {
          return (on: a, off: b);
        }
      }
    }
    return null;
  }

  static Widget _labelled(BuildContext context, String label, Widget child) =>
      SizedBox(
        height: kControlHeight,
        child: Row(
          spacing: Sp.xs,
          children: [
            Expanded(
              flex: 3,
              child: Padding(
                padding: const EdgeInsets.only(left: Sp.s),
                child: PpTooltip(
                  message: label,
                  child: Text(
                    label,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: PpTheme.of(context).type.bodySmallMuted,
                  ),
                ),
              ),
            ),
            Expanded(flex: 5, child: child),
          ],
        ),
      );
}
