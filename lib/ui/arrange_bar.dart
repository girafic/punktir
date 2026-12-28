import 'package:flutter/widgets.dart';

import '../editor/arrange.dart';
import '../editor/editor_controller.dart';
import '../geometry/combine.dart';
import '../l10n/l10n.dart';
import 'canvas_menu.dart';
import 'controls.dart';
import 'theme.dart';

/// Bar at the very top of the design tab: align and distribute.
class ArrangeBar extends StatelessWidget {
  const ArrangeBar({super.key, required this.controller});

  final EditorController controller;

  /// The horizontal direction on the left, the vertical one on the right, as in
  /// Penpot.
  static const List<(List<AlignEdge>, bool)> _groups = [
    ([AlignEdge.left, AlignEdge.center, AlignEdge.right], true),
    ([AlignEdge.top, AlignEdge.middle, AlignEdge.bottom], false),
  ];

  static String _withKeys(String label, String keys) =>
      '$label (${MenuEntry.display(MenuEntry.keyMap.shown(keys))})';

  @override
  Widget build(BuildContext context) {
    // When editing a path, this is about its points.
    final paths = controller.paths.shape == null ? null : controller.paths;
    final aligns = paths?.canAlign ?? controller.canAlign;
    final distributes = paths?.canDistribute ?? controller.canDistribute;
    return Padding(
      padding: PpSection.padding,
      child: Row(
        mainAxisAlignment: MainAxisAlignment.spaceBetween,
        children: [
          for (final (edges, horizontal) in _groups)
            Row(
              spacing: Sp.xs,
              children: [
                for (final edge in edges)
                  PpIconButton(
                    icon: edge.icon,
                    label: _withKeys(
                      edge.label,
                      MenuEntry.option('AHDWVS'[edge.index]),
                    ),
                    onTap: aligns
                        ? () => paths == null
                              ? controller.alignSelection(edge)
                              : paths.align(edge)
                        : null,
                  ),
                PpIconButton(
                  icon: horizontal
                      ? 'distribute-horizontally'
                      : 'distribute-vertical-spacing',
                  label: horizontal
                      ? _withKeys(
                          tr('Distribute horizontally'),
                          MenuEntry.command('⇧H', alt: true),
                        )
                      : _withKeys(
                          tr('Distribute vertically'),
                          MenuEntry.command('⇧V', alt: true),
                        ),
                  onTap: distributes
                      ? () => paths == null
                            ? controller.distributeSelection(
                                horizontal: horizontal,
                              )
                            : paths.distribute(horizontal: horizontal)
                      : null,
                ),
              ],
            ),
        ],
      ),
    );
  }
}

/// Boolean operations and converting to a path.
class CombineBar extends StatelessWidget {
  const CombineBar({
    super.key,
    required this.controller,
    required this.onNotice,
  });

  final EditorController controller;

  /// Gets the reason if something was not possible.
  final ValueChanged<String> onNotice;

  static String labelOf(BoolKind kind) => switch (kind) {
    BoolKind.union => tr('Union'),
    BoolKind.difference => trIn('boolean', 'Difference'),
    BoolKind.intersection => tr('Intersection'),
    BoolKind.exclude => tr('Exclude'),
  };

  @override
  Widget build(BuildContext context) {
    final combines = controller.canCombine;
    final flattens = controller.canFlatten;
    if (!combines && !flattens) return const SizedBox.shrink();
    void run(String? Function() action) {
      final notice = action();
      if (notice != null) onNotice(notice);
    }

    return Padding(
      padding: PpSection.padding.copyWith(top: Sp.s),
      child: Row(
        spacing: Sp.xs,
        children: [
          for (final kind in BoolKind.values)
            PpIconButton(
              icon: 'boolean-${kind.name}',
              label: ArrangeBar._withKeys(
                labelOf(kind),
                MenuEntry.command('UDIE'[kind.index], alt: true),
              ),
              active: controller.selectedBool == kind,
              onTap: combines
                  ? () => run(() => controller.combineSelection(kind))
                  : null,
            ),
          PpIconButton(
            icon: 'boolean-flatten',
            label: tr('Flatten'),
            onTap: flattens ? () => run(controller.flattenSelection) : null,
          ),
        ],
      ),
    );
  }
}
