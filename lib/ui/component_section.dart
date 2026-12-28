import 'dart:async';

import 'package:flutter/widgets.dart';

import '../editor/components.dart';
import '../editor/editor_controller.dart';
import '../l10n/l10n.dart';
import 'annotation_box.dart';
import 'canvas_menu.dart';
import 'controls.dart';
import 'dialogs.dart';
import 'theme.dart';
import 'variant_section.dart';
import 'workspace_header.dart';

/// Section of the design tab for selected components and copies.
class ComponentSection extends StatelessWidget {
  const ComponentSection({
    super.key,
    required this.controller,
    required this.onNotice,
    required this.onSwap,
  });

  final EditorController controller;
  final ValueChanged<String> onNotice;

  /// Someone wants to swap the copies for another component.
  final VoidCallback onSwap;

  static bool appliesTo(EditorController controller) =>
      controller.selectedShapes.any(
        (shape) => shape.isComponentRoot || shape.isVariantContainer,
      );

  @override
  Widget build(BuildContext context) {
    final first = controller.selectedShapes.firstWhere(
      (shape) => shape.isComponentRoot || shape.isVariantContainer,
    );
    final variants = controller.variants;
    final set = variants.selectedSet;
    final isMain = first.isMainComponent || first.isVariantContainer;
    return PpSection(
      title: tr('Component'),
      trailing: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Text(
            !isMain
                ? trIn('component', 'Copy')
                : first.json['variantId'] != null
                ? tr('Variant')
                : trIn('component', 'Main'),
            style: PpTheme.of(context).type.bodySmallMuted,
          ),
          if (set != null || variants.selectedCopies != null)
            PpIconButton(
              icon: 'help',
              label: tr('How variants stay connected'),
              onTap: () => unawaited(VariantFields.showHelp(context)),
            ),
          if (isMain)
            PpIconButton(
              icon: 'variant',
              label: tr('Create variant'),
              onTap: set != null && variants.canAdd
                  ? variants.add
                  : variants.canCreate
                  ? variants.create
                  : null,
            ),
        ],
      ),
      children: [
        Row(
          spacing: Sp.xs,
          children: [
            Expanded(
              child: ComponentPill(
                controller: controller,
                onNotice: onNotice,
                onSwap: controller.swaps.canSwap ? onSwap : null,
              ),
            ),
            if (set != null)
              PpIconButton(
                icon: 'add',
                label: tr('Add new property'),
                onTap: set.container.blocked ? null : variants.addProperty,
              ),
          ],
        ),
        VariantFields(controller: controller, onNotice: onNotice),
        if (controller.annotations.target case final shape?
            when AnnotationBox.appliesTo(controller, shape))
          AnnotationBox(
            key: ValueKey(shape.id),
            controller: controller,
            shape: shape,
          ),
      ],
    );
  }
}

/// If the main component is in the library of another file, the editor asks
/// first, like Penpot.
Future<void> _updateMain(
  BuildContext context,
  EditorController controller,
) async {
  final library = controller.libraryOfMain;
  if (library != null) {
    final agreed = await askToAgree(
      context,
      title: tr('Update a component in a shared library'),
      text:
          tr(
            'You are about to update a component in the shared library “{0}”. '
            'This may affect other files that use it.',
            [controller.document!.fileName(library)],
          ),
      label: tr('Update'),
    );
    if (!agreed || controller.libraryOfMain != library) return;
    controller.libraries.approved.add(library);
  }
  controller.updateMainComponent();
}

/// What can be done with selected copies, in the menu on the canvas and in the
/// design tab.
List<MenuEntry> componentEntries(
  BuildContext context,
  EditorController controller, {
  required ValueChanged<String> onNotice,
  required VoidCallback onShowMain,
  required VoidCallback onAnnotate,
}) {
  void run(String? Function() action) {
    final notice = action();
    if (notice != null) onNotice(notice);
  }

  final isBroken = controller.canRestoreMain;
  return [
    if (controller.canShowAsset)
      MenuEntry(tr('Show in assets panel'), controller.showAsset),
    if (controller.annotations.canCreate)
      MenuEntry(tr('Create annotation'), onAnnotate),
    if (controller.canDetach)
      MenuEntry(
        tr('Detach instance'),
        controller.detachSelection,
        keys: MenuEntry.command('⇧K'),
      ),
    if (controller.canResetCopy && !isBroken)
      MenuEntry(
        tr('Reset overrides'),
        () => run(controller.resetSelection),
      ),
    if (isBroken)
      MenuEntry(
        controller.restoresVariants
            ? tr('Restore variant')
            : tr('Restore main component'),
        controller.restoreMainComponents,
      ),
    if (controller.canShowMain)
      MenuEntry(tr('Show main component'), onShowMain),
    if (controller.canUpdateMain)
      MenuEntry(
        tr('Update main component'),
        () => _updateMain(context, controller),
      ),
  ];
}

/// Name of the selected component and, for copies, below it where they come
/// from. Tapping opens swapping, the menu is beside it.
class ComponentPill extends StatelessWidget {
  const ComponentPill({
    super.key,
    required this.controller,
    required this.onNotice,
    this.onSwap,
  });

  final EditorController controller;
  final ValueChanged<String> onNotice;
  final VoidCallback? onSwap;

  @override
  Widget build(BuildContext context) {
    final PpTheme(:colors, :type) = PpTheme.of(context);
    final heads = [
      for (final shape in controller.selectedShapes)
        if (shape.isComponentRoot || shape.isVariantContainer) shape,
    ];
    final first = heads.first;
    final isSet = first.isVariantContainer;
    final isMain = first.isMainComponent || isSet;
    final same = heads.every(
      (s) => s.json['componentId'] == first.json['componentId'],
    );
    final entries = [
      for (final shape in heads)
        libraryComponent(
          controller.document!,
          '${shape.json['componentFile']}',
          '${shape.json['componentId']}',
        ),
    ];
    final isBroken =
        !isMain &&
        entries.every((entry) => entry == null || entry['deleted'] == true);
    final entry = entries.first;
    final origin = isMain || !same
        ? null
        : isBroken || entry == null
        ? tr('Unlinked')
        : [
            for (final part in '${entry['path'] ?? ''}/${entry['name']}'.split(
              '/',
            ))
              if (part.trim().isNotEmpty) part.trim(),
          ].join(' • ');
    final variants = controller.variants;
    List<MenuEntry> menu() => isSet
        ? [
            if (controller.canShowAsset)
              MenuEntry(tr('Show in assets panel'), controller.showAsset),
            if (variants.canAdd) ...[
              MenuEntry(tr('Create variant'), variants.add),
              MenuEntry(tr('Add new property'), variants.addProperty),
            ],
          ]
        : componentEntries(
            context,
            controller,
            onNotice: onNotice,
            onShowMain: controller.showMain,
            onAnnotate: controller.annotations.create,
          );
    final hasMenu = menu().isNotEmpty;
    const corner = Radius.circular(8);

    Widget line(String text, TextStyle style) =>
        Text(text, maxLines: 1, overflow: TextOverflow.ellipsis, style: style);

    return IntrinsicHeight(
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        spacing: 1,
        children: [
          Expanded(
            child: Semantics(
              button: onSwap != null,
              hint: onSwap == null ? null : tr('Swap component'),
              child: Hover(
                cursor: onSwap == null
                    ? SystemMouseCursors.basic
                    : SystemMouseCursors.click,
                builder: (context, hovered) => GestureDetector(
                  behavior: HitTestBehavior.opaque,
                  onTap: onSwap,
                  child: Container(
                    constraints: const BoxConstraints(
                      minHeight: kControlHeight,
                    ),
                    padding: const EdgeInsets.only(left: Sp.s, right: Sp.m),
                    decoration: BoxDecoration(
                      color: hovered && onSwap != null
                          ? colors.backgroundQuaternary
                          : colors.backgroundTertiary,
                      borderRadius: BorderRadius.horizontal(
                        left: corner,
                        right: hasMenu ? Radius.zero : corner,
                      ),
                    ),
                    child: Row(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      spacing: Sp.xs,
                      children: [
                        _icon(
                          !isMain
                              ? 'component-copy'
                              : first.json['variantId'] != null
                              ? 'variant'
                              : 'component',
                        ),
                        Expanded(
                          child: Padding(
                            padding: const EdgeInsets.symmetric(vertical: Sp.s),
                            child: Column(
                              crossAxisAlignment: CrossAxisAlignment.start,
                              children: [
                                line(
                                  heads.length > 1 && !same
                                      ? tr('Mixed')
                                      : first.name.split('/').last.trim(),
                                  type.bodySmall,
                                ),
                                if (origin != null)
                                  line(origin, type.bodySmallMuted),
                              ],
                            ),
                          ),
                        ),
                        if (isBroken)
                          Semantics(
                            label: tr('The main component is missing'),
                            child: _icon('orphan', colors.accentPrimaryMuted),
                          ),
                      ],
                    ),
                  ),
                ),
              ),
            ),
          ),
          if (hasMenu)
            DecoratedBox(
              decoration: BoxDecoration(
                color: colors.backgroundTertiary,
                borderRadius: const BorderRadius.horizontal(right: corner),
              ),
              child: Center(
                child: Builder(
                  builder: (anchor) => PpIconButton(
                    icon: 'menu',
                    label: tr('Component options'),
                    onTap: () => openMenuBelow(anchor, menu()),
                  ),
                ),
              ),
            ),
        ],
      ),
    );
  }

  static Widget _icon(String name, [Color? color]) => SizedBox(
    height: kControlHeight,
    child: Center(child: PpIcon.small(name, color: color)),
  );
}
