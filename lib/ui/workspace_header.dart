import 'dart:async';

import 'package:flutter/widgets.dart';

import '../editor/editor_controller.dart';
import '../l10n/l10n.dart';
import '../platform/held_keys.dart';
import '../render/camera.dart';
import 'canvas_menu.dart';
import 'controls.dart';
import 'dialogs.dart';
import 'theme.dart';
import 'tooltip.dart';

/// Opens [entries] below the button that [anchor] belongs to.
void openMenuBelow(BuildContext anchor, List<MenuEntry> entries) {
  final button = anchor.findRenderObject()! as RenderBox;
  final at = button.localToGlobal(Offset(0, button.size.height + Sp.xs));
  unawaited(showPpMenu(anchor, at, entries));
}

/// Header of the left sidebar: origin and name of the file and the main menu.
class FileHeader extends StatefulWidget {
  const FileHeader({
    super.key,
    required this.controller,
    required this.origin,
    required this.menu,
    required this.onBack,
    required this.onDashboardTab,
    this.onOrigin,
    this.isShared = false,
    this.isOffline = false,
  });

  final EditorController controller;

  /// Back to the dashboard.
  final VoidCallback onBack;

  /// The same in a tab of its own, with Cmd or Ctrl as for every link.
  final VoidCallback onDashboardTab;

  /// Is there where Penpot names the project.
  final String origin;

  /// Shows the files of the project in a tab of its own. Missing on this
  /// device.
  final VoidCallback? onOrigin;

  /// Whether others in the team can use the file as a library.
  final bool isShared;

  /// Whether the server of the file cannot be reached.
  final bool isOffline;
  final List<MenuEntry> Function() menu;

  @override
  State<FileHeader> createState() => _FileHeaderState();
}

class _FileHeaderState extends State<FileHeader> {
  bool _renaming = false;

  @override
  Widget build(BuildContext context) {
    final theme = PpTheme.of(context);
    final colors = theme.colors;
    final name = widget.controller.document?.name ?? '';
    final dirty = widget.controller.isDirty;
    return Container(
      height: kHeaderHeight,
      padding: const EdgeInsets.fromLTRB(Sp.m, Sp.m, Sp.m, Sp.s),
      child: Row(
        children: [
          PpIconButton(
            icon: 'app',
            label: tr('Go to dashboard'),
            color: colors.foregroundPrimary,
            onTap: () => HeldKeys.instance.isCommandPressed
                ? widget.onDashboardTab()
                : widget.onBack(),
          ),
          const SizedBox(width: Sp.xs),
          Expanded(
            child: _renaming
                ? PpTextField(
                    value: name,
                    autofocus: true,
                    style: theme.type.titleSmall,
                    onSubmitted: widget.controller.renameDocument,
                    onDone: () => setState(() => _renaming = false),
                  )
                : Column(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    mainAxisAlignment: MainAxisAlignment.center,
                    children: [
                      switch (widget.onOrigin) {
                        final open? => MouseRegion(
                          cursor: SystemMouseCursors.click,
                          child: GestureDetector(
                            onTap: open,
                            child: PpHeadline(widget.origin),
                          ),
                        ),
                        null => PpHeadline(widget.origin),
                      },
                      GestureDetector(
                        behavior: HitTestBehavior.opaque,
                        onDoubleTap: () => setState(() => _renaming = true),
                        child: Row(
                          children: [
                            Semantics(
                              label: dirty
                                  ? tr('Unsaved changes')
                                  : tr('Saved'),
                              child: Container(
                                width: 6,
                                height: 6,
                                margin: const EdgeInsets.only(right: Sp.xs),
                                decoration: BoxDecoration(
                                  shape: BoxShape.circle,
                                  color: dirty
                                      ? colors.accentWarning
                                      : colors.accentSuccess,
                                ),
                              ),
                            ),
                            Expanded(
                              child: Text(
                                name,
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                                style: theme.type.titleSmall,
                              ),
                            ),
                          ],
                        ),
                      ),
                    ],
                  ),
          ),
          const SizedBox(width: Sp.xs),
          if (widget.isOffline)
            Padding(
              padding: const EdgeInsets.only(right: Sp.xs),
              child: PpTooltip(
                message: tr(
                  'The server cannot be reached. Your changes stay on this '
                  'device until it is back.',
                ),
                child: Container(
                  padding: const EdgeInsets.symmetric(
                    horizontal: Sp.s,
                    vertical: 2,
                  ),
                  decoration: BoxDecoration(
                    borderRadius: BorderRadius.circular(4),
                    border: Border.all(color: colors.accentWarning),
                  ),
                  child: Text(
                    tr('Offline'),
                    style: theme.type.bodySmall.copyWith(
                      color: colors.accentWarning,
                    ),
                  ),
                ),
              ),
            ),
          if (widget.isShared)
            Semantics(
              container: true,
              label: tr('Shared library'),
              child: const Padding(
                padding: EdgeInsets.only(right: Sp.xs),
                child: PpIcon('library'),
              ),
            ),
          Builder(
            builder: (anchor) => PpIconButton(
              icon: 'menu',
              label: tr('Main menu'),
              onTap: () => openMenuBelow(anchor, widget.menu()),
            ),
          ),
        ],
      ),
    );
  }
}

/// Header of the right sidebar: who is there, zoom and what is often needed.
class ActionsHeader extends StatelessWidget {
  const ActionsHeader({
    super.key,
    required this.controller,
    required this.zoomMenu,
    required this.actions,
    this.people,
  });

  final EditorController controller;
  final List<MenuEntry> Function() zoomMenu;
  final List<Widget> actions;

  /// Who else is there, at the very left.
  final Widget? people;

  @override
  Widget build(BuildContext context) {
    final theme = PpTheme.of(context);
    return Container(
      height: kHeaderHeight,
      padding: const EdgeInsets.all(Sp.s),
      child: Row(
        // So that something is left for the people on tablets too.
        spacing: actions.length > 5 ? Sp.xs : Sp.s,
        children: [
          Expanded(
            child: Align(
              alignment: Alignment.centerLeft,
              child: people ?? const SizedBox.shrink(),
            ),
          ),
          Builder(
            builder: (anchor) => PpTooltip(
              message: tr('Zoom'),
              child: Semantics(
                button: true,
                label: tr('Zoom'),
                child: Hover(
                  builder: (context, hovered) => GestureDetector(
                    behavior: HitTestBehavior.opaque,
                    onTap: () => openMenuBelow(anchor, zoomMenu()),
                    child: SizedBox(
                      width: 48,
                      height: 28,
                      child: Center(
                        child: ValueListenableBuilder<Camera>(
                          valueListenable: controller.camera,
                          builder: (context, camera, _) => Text(
                            '${(camera.zoom * 100).round()}%',
                            maxLines: 1,
                            softWrap: false,
                            style: hovered
                                ? theme.type.bodySmall
                                : theme.type.bodySmallMuted,
                          ),
                        ),
                      ),
                    ),
                  ),
                ),
              ),
            ),
          ),
          ...actions,
        ],
      ),
    );
  }
}

/// Button at the edge of the canvas that brings back a hidden sidebar.
class RevealButton extends StatelessWidget {
  const RevealButton({
    super.key,
    required this.icon,
    required this.label,
    required this.onTap,
  });

  final String icon;
  final String label;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final colors = PpTheme.of(context).colors;
    return PpTooltip(
      message: label,
      child: Semantics(
        button: true,
        label: label,
        child: Hover(
          builder: (context, hovered) => GestureDetector(
            behavior: HitTestBehavior.opaque,
            onTap: onTap,
            child: Container(
              padding: const EdgeInsets.all(Sp.xs),
              decoration: BoxDecoration(
                color: colors.backgroundPrimary,
                borderRadius: BorderRadius.circular(8),
              ),
              child: Container(
                width: 24,
                height: 36,
                decoration: BoxDecoration(
                  color: colors.backgroundSecondary,
                  borderRadius: BorderRadius.circular(8),
                ),
                child: Center(
                  child: PpIcon.small(
                    icon,
                    color: hovered ? colors.foregroundPrimary : null,
                  ),
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}

/// Edge of a sidebar at which it can be dragged wider.
class ResizeEdge extends StatelessWidget {
  const ResizeEdge({super.key, required this.onDrag});

  final ValueChanged<double> onDrag;

  @override
  Widget build(BuildContext context) => MouseRegion(
    cursor: SystemMouseCursors.resizeLeftRight,
    child: GestureDetector(
      behavior: HitTestBehavior.translucent,
      onHorizontalDragUpdate: (details) => onDrag(details.delta.dx),
      child: const SizedBox(width: Sp.s, height: double.infinity),
    ),
  );
}
