import 'dart:async';

import 'package:flutter/gestures.dart';
import 'package:flutter/widgets.dart';

import '../editor/editor_controller.dart';
import '../editor/node_path.dart';
import '../editor/path_editor.dart';
import '../editor/shape_factory.dart';
import '../l10n/l10n.dart';
import '../mcp/mcp_server.dart';
import 'canvas_menu.dart';
import 'controls.dart';
import 'plugins.dart';
import 'theme.dart';
import 'tooltip.dart';

/// Floating toolbar at the top of the canvas, after Penpot's
/// `top_toolbar.cljs`. The bar at its bottom collapses it.
///
/// On tablets it includes deleting, because there is no Delete key there. When
/// editing a path, a bar for its points takes its place.
class ToolPalette extends StatefulWidget {
  const ToolPalette({
    super.key,
    required this.controller,
    required this.onImage,
    required this.onNotice,
    this.onPlugins,
    this.mcp,
  });

  final EditorController controller;
  final ValueChanged<String> onNotice;

  /// Opens the plugins manager. `null` where the app cannot run plugins.
  final VoidCallback? onPlugins;

  /// Connection for AI tools. As in Penpot, it only has a button here once
  /// someone uses it.
  final McpServer? mcp;

  /// Chooses images and inserts them.
  final VoidCallback onImage;

  @override
  State<ToolPalette> createState() => _ToolPaletteState();
}

class _ToolPaletteState extends State<ToolPalette> {
  bool _open = true;

  @override
  Widget build(BuildContext context) {
    final colors = PpTheme.of(context).colors;
    final controller = widget.controller;
    final editsPath = controller.paths.isActive;
    final isOpen = _open && !editsPath;
    final side = BorderSide(color: colors.backgroundQuaternary, width: 2);
    return Column(
      mainAxisSize: MainAxisSize.min,
      spacing: Sp.s,
      children: [
        // Between two sidebars in a small window it gets smaller, so that no
        // tool is missing.
        FittedBox(
          fit: BoxFit.scaleDown,
          child: Container(
            // Collapsed, it hangs from the ruler.
            transform: isOpen ? null : Matrix4.translationValues(0, -4, 0),
            height: isOpen ? null : 16,
            padding: isOpen
                ? const EdgeInsets.fromLTRB(Sp.m, Sp.m, Sp.m, 0)
                : const EdgeInsets.symmetric(horizontal: Sp.m),
            decoration: BoxDecoration(
              color: colors.backgroundPrimary,
              borderRadius: isOpen
                  ? BorderRadius.circular(8)
                  : const BorderRadius.vertical(bottom: Radius.circular(8)),
              border: isOpen ? Border.fromBorderSide(side) : null,
            ),
            foregroundDecoration: isOpen ? null : _HangingBorder(side),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              mainAxisAlignment: MainAxisAlignment.end,
              children: [
                if (isOpen)
                  Row(
                    mainAxisSize: MainAxisSize.min,
                    spacing: Sp.xs,
                    children: [
                      _tool(EditorTool.select),
                      _tool(EditorTool.board),
                      ToolGroup(
                        controller: controller,
                        tools: const [
                          EditorTool.rect,
                          EditorTool.ellipse,
                          EditorTool.line,
                          EditorTool.arrow,
                        ],
                      ),
                      _tool(EditorTool.text),
                      PpIconButton(
                        icon: 'img',
                        label: tr('Image ({0})', [
                          MenuEntry.display(MenuEntry.keyMap.shown('⇧K')),
                        ]),
                        onTap: widget.onImage,
                      ),
                      ToolGroup(
                        controller: controller,
                        tools: const [EditorTool.path, EditorTool.curve],
                      ),
                      ..._extras(colors),
                    ],
                  ),
                _handle(colors),
              ],
            ),
          ),
        ),
        if (editsPath)
          Padding(
            padding: const EdgeInsets.only(top: 6),
            child: FittedBox(
              fit: BoxFit.scaleDown,
              child: _nodeBar(colors, controller.paths),
            ),
          ),
        if (controller.grids.board case final board?)
          FittedBox(
            fit: BoxFit.scaleDown,
            child: _gridBar(context, board.name),
          ),
      ],
    );
  }

  Widget _separator(PpColors colors) => Container(
    width: 1,
    height: kControlHeight,
    margin: const EdgeInsets.symmetric(horizontal: Sp.m),
    color: colors.backgroundQuaternary,
  );

  /// Plugins and the connection for AI tools, set apart from the tools.
  List<Widget> _extras(PpColors colors) {
    final ToolPalette(:onPlugins, :mcp) = widget;
    Widget plugins(VoidCallback onTap) => PpIconButton(
      icon: 'puzzle',
      label: tr('Plugins ({0})', [
        MenuEntry.display(MenuEntry.keyMap.shown(pluginKeys)),
      ]),
      onTap: onTap,
    );
    return [
      if (mcp == null) ...[
        if (onPlugins != null) ...[_separator(colors), plugins(onPlugins)],
      ] else
        ListenableBuilder(
          listenable: mcp,
          builder: (context, _) => Row(
            mainAxisSize: MainAxisSize.min,
            spacing: Sp.xs,
            children: [
              if (onPlugins != null || mcp.isInUse) _separator(colors),
              if (onPlugins != null) plugins(onPlugins),
              if (mcp.isInUse) _McpTool(server: mcp, onNotice: widget.onNotice),
            ],
          ),
        ),
    ];
  }

  Widget _handle(PpColors colors) => PpTooltip(
    message: tr('Toggle toolbar'),
    child: Semantics(
      button: true,
      label: tr('Toggle toolbar'),
      child: MouseRegion(
        cursor: SystemMouseCursors.click,
        child: GestureDetector(
          behavior: HitTestBehavior.opaque,
          onTap: () => setState(() => _open = !_open),
          child: SizedBox(
            width: 64,
            height: Sp.m,
            child: Center(
              child: Container(
                width: 64,
                height: 4,
                decoration: BoxDecoration(
                  color: colors.accentDefault,
                  borderRadius: BorderRadius.circular(4),
                ),
              ),
            ),
          ),
        ),
      ),
    ),
  );

  Widget _tool(EditorTool tool) => PpIconButton(
    icon: tool.icon,
    label: _labelOf(tool),
    active: widget.controller.tool == tool,
    onTap: () => widget.controller.tool = tool,
  );

  /// Bar when editing a grid, `grid-edition-actions*` in Penpot.
  Widget _gridBar(BuildContext context, String name) {
    final PpTheme(:colors, :type) = PpTheme.of(context);
    return Container(
      width: 512,
      height: 48,
      margin: const EdgeInsets.symmetric(horizontal: Sp.s),
      padding: const EdgeInsets.all(Sp.s),
      decoration: BoxDecoration(
        color: colors.backgroundPrimary,
        borderRadius: BorderRadius.circular(12),
        boxShadow: const [BoxShadow(color: Color(0x99000000), blurRadius: 12)],
      ),
      child: Row(
        spacing: Sp.s,
        children: [
          Expanded(
            child: Padding(
              padding: const EdgeInsets.only(left: Sp.s),
              child: Text.rich(
                TextSpan(
                  text: tr('Editing grid '),
                  children: [
                    TextSpan(
                      text: name,
                      style: TextStyle(color: colors.foregroundPrimary),
                    ),
                  ],
                ),
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: type.bodySmallMuted,
              ),
            ),
          ),
          PpButton(label: tr('Locate'), onTap: widget.controller.grids.locate),
          PpButton(
            label: tr('Done'),
            primary: true,
            onTap: widget.controller.grids.stop,
          ),
        ],
      ),
    );
  }

  /// Bar when drawing and editing a path, `path-actions*` in Penpot. Only what
  /// can be done with the selection is visible.
  Widget _nodeBar(PpColors colors, PathEditor paths) {
    final controller = widget.controller;
    final draws = controller.tool == EditorTool.path;
    final structure = [
      if (paths.canMerge)
        PpIconButton(
          icon: 'merge-nodes',
          label: tr('Merge nodes ({0})', [MenuEntry.command('J')]),
          onTap: paths.merge,
        ),
      if (paths.canJoin)
        PpIconButton(
          icon: 'join-nodes',
          label: tr('Join nodes (J)'),
          onTap: paths.join,
        ),
      if (paths.canSeparate)
        PpIconButton(
          icon: 'separate-nodes',
          label: tr('Separate nodes (K)'),
          onTap: paths.separate,
        ),
    ];
    final types = paths.handleTypes;
    final shape = [
      if (paths.canSharpen)
        PpIconButton(
          icon: 'to-corner',
          label: tr('To corner (X)'),
          onTap: paths.toCorners,
        ),
      if (paths.canRound)
        PpIconButton(
          icon: 'to-curve',
          label: tr('To curve (C)'),
          onTap: paths.toCurves,
        ),
      if (!draws && types.isNotEmpty)
        PpFlyout(
          trigger: (open) {
            // Different values only get a direction with the choice.
            final only = types.singleOrNull;
            return PpIconButton(
              icon: _iconOf(only ?? HandleType.independent),
              label: tr('Handle behavior'),
              onTap: only == null ? open : () => paths.setHandleType(only),
            );
          },
          options: (close) => [
            for (final type in HandleType.values)
              PpIconButton(
                icon: _iconOf(type),
                label: switch (type) {
                  HandleType.mirror => tr('Mirror'),
                  HandleType.aligned => tr('Aligned'),
                  HandleType.independent => tr('Independent'),
                },
                active: types.singleOrNull == type,
                onTap: () {
                  close();
                  paths.setHandleType(type);
                },
              ),
          ],
        ),
    ];
    final separator = Container(
      width: 1,
      height: 24,
      margin: const EdgeInsets.symmetric(horizontal: Sp.xs),
      color: colors.backgroundQuaternary,
    );
    return Container(
      // Always the same, so that nothing moves away below the pointer. On
      // tablets there are two more buttons.
      width: isTouchDevice ? 504 : 430,
      height: 48,
      padding: const EdgeInsets.symmetric(horizontal: Sp.s),
      decoration: BoxDecoration(
        color: colors.backgroundPrimary,
        borderRadius: BorderRadius.circular(8),
        border: Border.all(color: colors.backgroundQuaternary, width: 2),
      ),
      child: Row(
        spacing: Sp.xs,
        children: [
          PpIconButton(
            icon: 'pentool',
            label: tr('Draw nodes (P)'),
            active: draws,
            onTap: () => controller.tool = EditorTool.path,
          ),
          PpIconButton(
            icon: 'move',
            label: tr('Move nodes (M)'),
            active: !draws,
            onTap: () => controller.tool = EditorTool.select,
          ),
          separator,
          if (structure.isNotEmpty) ...[...structure, separator],
          if (shape.isNotEmpty) ...[...shape, separator],
          const Spacer(),
          PpIconButton(
            icon: 'snap',
            label: tr('Snap nodes ({0})', [MenuEntry.command("'")]),
            active: paths.snaps,
            onTap: paths.toggleSnapping,
          ),
          // With the keyboard, Enter and Escape do this.
          if (isTouchDevice)
            PpButton(
              label: tr('Done'),
              primary: true,
              onTap: () {
                paths.stop();
                controller.tool = EditorTool.select;
              },
            ),
        ],
      ),
    );
  }

  /// Penpot's names of the icons are swapped compared to the labels.
  static String _iconOf(HandleType type) => switch (type) {
    HandleType.mirror => 'handlers-equal',
    HandleType.aligned => 'handlers-mirror',
    HandleType.independent => 'handlers-independent',
  };
}

/// Takes the place of the toolbar while someone inspects the design,
/// `view-only-bar*` in Penpot. Until then nothing changes by hand.
class ViewOnlyBar extends StatelessWidget {
  const ViewOnlyBar({super.key, required this.onDone});

  final VoidCallback onDone;

  @override
  Widget build(BuildContext context) {
    final PpTheme(:colors, :type) = PpTheme.of(context);
    // What is between the asterisks is bold.
    final parts = tr('**Inspecting code** (View Only)').split('**');
    return Container(
      width: 400,
      height: 48,
      padding: const EdgeInsets.all(Sp.s - 2),
      decoration: BoxDecoration(
        color: colors.backgroundPrimary,
        borderRadius: BorderRadius.circular(12),
        border: Border.all(color: colors.backgroundQuaternary, width: 2),
        boxShadow: [BoxShadow(color: colors.shadowDark, blurRadius: 12)],
      ),
      child: Row(
        spacing: Sp.s,
        children: [
          Expanded(
            child: Padding(
              padding: const EdgeInsets.only(left: Sp.s),
              child: Text.rich(
                TextSpan(
                  children: [
                    for (final (index, part) in parts.indexed)
                      TextSpan(
                        text: part,
                        style: index.isOdd
                            ? const TextStyle(fontWeight: FontWeight.w700)
                            : null,
                      ),
                  ],
                ),
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: type.bodySmallMuted,
              ),
            ),
          ),
          PpButton(label: tr('Done'), primary: true, onTap: onDone),
        ],
      ),
    );
  }
}

String _labelOf(EditorTool tool) =>
    '${tool.label} (${MenuEntry.display(MenuEntry.keyMap.shown(tool.key))})';

/// Related tools behind one button, it shows the one used last.
class ToolGroup extends StatefulWidget {
  const ToolGroup({super.key, required this.controller, required this.tools});

  final EditorController controller;
  final List<EditorTool> tools;

  @override
  State<ToolGroup> createState() => _ToolGroupState();
}

class _ToolGroupState extends State<ToolGroup> {
  late EditorTool _shown = widget.tools.first;

  @override
  Widget build(BuildContext context) {
    final controller = widget.controller;
    final active = widget.tools.contains(controller.tool);
    if (active) _shown = controller.tool;
    return PpFlyout(
      trigger: (open) => PpIconButton(
        icon: _shown.icon,
        label: _labelOf(_shown),
        active: active,
        onTap: active ? open : () => controller.tool = _shown,
      ),
      options: (close) => [
        for (final tool in widget.tools)
          PpIconButton(
            icon: tool.icon,
            label: _labelOf(tool),
            active: controller.tool == tool,
            onTap: () {
              close();
              controller.tool = tool;
            },
          ),
      ],
    );
  }
}

/// Edge of the collapsed toolbar, which is open at the top.
class _HangingBorder extends Decoration {
  const _HangingBorder(this.side);

  final BorderSide side;

  @override
  BoxPainter createBoxPainter([VoidCallback? onChanged]) =>
      _HangingBorderPainter(side);
}

class _HangingBorderPainter extends BoxPainter {
  _HangingBorderPainter(this.side);

  final BorderSide side;

  @override
  void paint(Canvas canvas, Offset offset, ImageConfiguration configuration) {
    final half = side.width / 2;
    final box = (offset & configuration.size!).deflate(half);
    const corner = Radius.circular(7);
    canvas.drawPath(
      Path()
        ..moveTo(box.left, offset.dy)
        ..lineTo(box.left, box.bottom - corner.y)
        ..arcToPoint(
          Offset(box.left + corner.x, box.bottom),
          radius: corner,
          clockwise: false,
        )
        ..lineTo(box.right - corner.x, box.bottom)
        ..arcToPoint(
          Offset(box.right, box.bottom - corner.y),
          radius: corner,
          clockwise: false,
        )
        ..lineTo(box.right, offset.dy),
      side.toPaint()..style = PaintingStyle.stroke,
    );
  }
}

/// Shows whether AI tools can get in, and turns that off and on again. After
/// Penpot's `mcp_menu.cljs`.
class _McpTool extends StatelessWidget {
  const _McpTool({required this.server, required this.onNotice});

  final McpServer server;
  final ValueChanged<String> onNotice;

  Future<void> _toggle() async {
    try {
      await (server.isRunning ? server.stop() : server.start());
    } on Object catch (error) {
      onNotice(tr('The server does not start: {0}', [error]));
    }
  }

  @override
  Widget build(BuildContext context) {
    final PpTheme(:colors, :type) = PpTheme.of(context);
    final isOn = server.isRunning;
    return PpFlyout.menu(
      trigger: (open) => Semantics(
        container: true,
        button: true,
        label: 'MCP',
        child: Hover(
          builder: (context, hovered) => GestureDetector(
            onTap: open,
            behavior: HitTestBehavior.opaque,
            child: Container(
              height: kControlHeight,
              padding: const EdgeInsets.symmetric(horizontal: Sp.m),
              decoration: BoxDecoration(
                color: hovered ? colors.backgroundTertiary : null,
                borderRadius: BorderRadius.circular(8),
              ),
              child: Row(
                mainAxisSize: MainAxisSize.min,
                spacing: Sp.xs,
                children: [
                  Container(
                    width: 6,
                    height: 6,
                    decoration: BoxDecoration(
                      shape: BoxShape.circle,
                      color: isOn
                          ? colors.accentPrimary
                          : colors.backgroundDisabled,
                    ),
                  ),
                  PpHeadline(
                    'MCP',
                    color: isOn || hovered ? colors.accentPrimary : null,
                  ),
                ],
              ),
            ),
          ),
        ),
      ),
      options: (close) => [
        if (isOn)
          Container(
            padding: const EdgeInsets.symmetric(
              horizontal: Sp.m,
              vertical: Sp.s,
            ),
            decoration: BoxDecoration(
              color: colors.backgroundPrimary,
              borderRadius: BorderRadius.circular(8),
            ),
            child: Text(
              tr('MCP connected'),
              softWrap: false,
              style: type.bodySmallMuted.copyWith(fontSize: 11),
            ),
          ),
        Hover(
          builder: (context, hovered) => GestureDetector(
            onTap: () {
              close();
              unawaited(_toggle());
            },
            child: Container(
              padding: const EdgeInsets.symmetric(
                horizontal: Sp.m,
                vertical: Sp.s,
              ),
              decoration: BoxDecoration(
                color: hovered ? colors.backgroundQuaternary : null,
                borderRadius: BorderRadius.circular(8),
              ),
              child: Text(
                isOn ? tr('Disconnect') : tr('Connect'),
                softWrap: false,
                style: type.bodySmall.copyWith(
                  color: hovered ? colors.accentPrimary : null,
                ),
              ),
            ),
          ),
        ),
      ],
    );
  }
}

/// Button with more behind it. It opens when the mouse stays on it, on a long
/// press or when [trigger] opens it.
class PpFlyout extends StatefulWidget {
  const PpFlyout({super.key, required this.trigger, required this.options})
    : isMenu = false;

  /// With entries one below the other, flush with the button.
  const PpFlyout.menu({super.key, required this.trigger, required this.options})
    : isMenu = true;

  final Widget Function(VoidCallback open) trigger;
  final List<Widget> Function(VoidCallback close) options;
  final bool isMenu;

  @override
  State<PpFlyout> createState() => _PpFlyoutState();
}

class _PpFlyoutState extends State<PpFlyout> {
  static const Duration _delay = Duration(milliseconds: 350);

  final LayerLink _link = LayerLink();
  final OverlayPortalController _portal = OverlayPortalController();
  Timer? _timer;

  void _set({required bool open, Duration after = Duration.zero}) {
    _timer?.cancel();
    if (after > Duration.zero) {
      _timer = Timer(after, () => _set(open: open));
    } else if (open != _portal.isShowing) {
      _portal.toggle();
    }
  }

  @override
  void dispose() {
    _timer?.cancel();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => CompositedTransformTarget(
    link: _link,
    child: OverlayPortal(
      controller: _portal,
      overlayChildBuilder: _flyout,
      child: _hoverZone(
        TapRegion(
          groupId: this,
          child: GestureDetector(
            onLongPress: () => _set(open: true),
            child: Stack(
              children: [
                widget.trigger(() => _set(open: true)),
                if (!widget.isMenu)
                  Positioned(
                    right: 6,
                    bottom: 6,
                    child: IgnorePointer(
                      child: CustomPaint(
                        size: const Size.square(4),
                        painter: _CornerPainter(
                          PpTheme.of(context).colors.foregroundSecondary,
                        ),
                      ),
                    ),
                  ),
              ],
            ),
          ),
        ),
      ),
    ),
  );

  Widget _hoverZone(Widget child) => MouseRegion(
    onEnter: (_) => _set(open: true, after: _delay),
    onExit: (event) {
      if (event.kind == PointerDeviceKind.mouse) {
        _set(open: false, after: _delay);
      }
    },
    child: child,
  );

  Widget _flyout(BuildContext context) {
    final colors = PpTheme.of(context).colors;
    final options = widget.options(() => _set(open: false));
    final isMenu = widget.isMenu;
    return CompositedTransformFollower(
      link: _link,
      showWhenUnlinked: false,
      targetAnchor: isMenu ? Alignment.bottomLeft : Alignment.bottomCenter,
      followerAnchor: isMenu ? Alignment.topLeft : Alignment.topCenter,
      offset: Offset(0, isMenu ? Sp.xs : Sp.l),
      child: Align(
        alignment: isMenu ? Alignment.topLeft : Alignment.topCenter,
        child: _hoverZone(
          TapRegion(
            groupId: this,
            onTapOutside: (_) => _set(open: false),
            child: Container(
              padding: EdgeInsets.all(isMenu ? Sp.xs : Sp.xxs),
              decoration: BoxDecoration(
                color: isMenu
                    ? colors.backgroundTertiary
                    : colors.backgroundPrimary,
                borderRadius: BorderRadius.circular(8),
                border: Border.all(
                  color: colors.backgroundQuaternary,
                  width: isMenu ? 2 : 1,
                ),
                boxShadow: [
                  if (isMenu)
                    BoxShadow(color: colors.shadowDark, blurRadius: 12),
                ],
              ),
              child: isMenu
                  ? IntrinsicWidth(
                      child: Column(
                        mainAxisSize: MainAxisSize.min,
                        crossAxisAlignment: CrossAxisAlignment.stretch,
                        spacing: Sp.xs,
                        children: options,
                      ),
                    )
                  : Row(mainAxisSize: MainAxisSize.min, children: options),
            ),
          ),
        ),
      ),
    );
  }
}

/// Small corner at the bottom right: there is more behind this.
class _CornerPainter extends CustomPainter {
  const _CornerPainter(this.color);

  final Color color;

  @override
  void paint(Canvas canvas, Size size) => canvas.drawPath(
    Path()
      ..moveTo(size.width - 0.5, 0.5)
      ..quadraticBezierTo(
        size.width - 0.5,
        size.height - 0.5,
        0.5,
        size.height - 0.5,
      ),
    Paint()
      ..style = PaintingStyle.stroke
      ..strokeCap = StrokeCap.round
      ..color = color,
  );

  @override
  bool shouldRepaint(_CornerPainter oldDelegate) => oldDelegate.color != color;
}
