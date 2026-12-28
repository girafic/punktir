import 'package:flutter/widgets.dart';

import '../format/json_utils.dart';
import '../l10n/l10n.dart';
import '../platform/key_map.dart';
import 'controls.dart';
import 'theme.dart';

/// Entry in a menu. [keys] is only the display of the shortcut.
class MenuEntry {
  const MenuEntry(
    this.label,
    VoidCallback this.onTap, {
    this.keys = '',
    this.enabled = true,
    this.gap = false,
    this.checked = false,
    this.inDialogs = false,
    this.icon,
  }) : children = const [],
       colors = const {},
       onColor = null,
       onPoint = null,
       isChoice = false,
       hint = '',
       builder = null;

  /// One of several things that can be on. The check mark in front is always
  /// there. [hint] says at the first one what all of them are about.
  const MenuEntry.choice(
    this.label,
    VoidCallback this.onTap, {
    required this.checked,
    this.hint = '',
    this.gap = false,
  }) : children = const [],
       keys = '',
       enabled = true,
       inDialogs = false,
       icon = null,
       onPoint = null,
       isChoice = true,
       colors = const {},
       onColor = null,
       builder = null;

  /// A layer. If it is selected, the check mark is in front of its [icon].
  /// [onPoint] says whether the mouse is on the entry.
  const MenuEntry.layer(
    this.label,
    VoidCallback this.onTap, {
    required String this.icon,
    required ValueChanged<bool> this.onPoint,
    this.checked = false,
  }) : children = const [],
       keys = '',
       enabled = true,
       gap = false,
       inDialogs = false,
       isChoice = false,
       hint = '',
       colors = const {},
       onColor = null,
       builder = null;

  /// Entry that opens another menu beside it.
  const MenuEntry.group(this.label, this.children, {this.gap = false})
    : onTap = null,
      keys = '',
      enabled = true,
      checked = false,
      inDialogs = false,
      icon = null,
      onPoint = null,
      isChoice = false,
      hint = '',
      colors = const {},
      onColor = null,
      builder = null;

  /// Row of colors below the label, [colors] gives the name for every hex
  /// value. [keys] is the chosen one.
  const MenuEntry.colors(
    this.label,
    this.colors, {
    required String selected,
    required ValueChanged<String> this.onColor,
  }) : onTap = null,
       children = const [],
       keys = selected,
       enabled = true,
       gap = false,
       checked = false,
       icon = null,
       onPoint = null,
       isChoice = false,
       hint = '',
       inDialogs = false,
       builder = null;

  /// Something of its own that does not close the menu. [label] is for screen
  /// readers.
  const MenuEntry.bar(this.label, WidgetBuilder this.builder)
    : onTap = null,
      children = const [],
      keys = '',
      enabled = true,
      gap = false,
      checked = false,
      inDialogs = false,
      icon = null,
      onPoint = null,
      isChoice = false,
      hint = '',
      colors = const {},
      onColor = null;

  MenuEntry._from(
    MenuEntry entry, {
    List<MenuEntry>? children,
    bool? enabled,
    bool? gap,
  }) : label = entry.label,
       onTap = entry.onTap,
       children = children ?? entry.children,
       keys = entry.keys,
       enabled = enabled ?? entry.enabled,
       checked = entry.checked,
       inDialogs = entry.inDialogs,
       icon = entry.icon,
       onPoint = entry.onPoint,
       isChoice = entry.isChoice,
       hint = entry.hint,
       colors = entry.colors,
       onColor = entry.onColor,
       builder = entry.builder,
       gap = gap ?? entry.gap;

  /// Entries with a gap before the first one.
  static List<MenuEntry> block(List<MenuEntry> entries) => [
    for (final (index, entry) in entries.indexed)
      index > 0 ? entry : MenuEntry._from(entry, gap: true),
  ];

  /// Only what is possible right now. The first of them needs no gap.
  static List<MenuEntry> usable(List<MenuEntry> entries) => [
    for (final (index, entry) in entries.where((e) => e.enabled).indexed)
      index > 0 ? entry : MenuEntry._from(entry, gap: false),
  ];

  /// The same entry while a dialog is open.
  MenuEntry get underDialog => MenuEntry._from(
    this,
    children: [for (final child in children) child.underDialog],
    enabled: enabled && inDialogs,
  );

  /// Own keyboard shortcuts that menus show instead of the default ones.
  static KeyMap keyMap = const KeyMap();

  final String label;
  final VoidCallback? onTap;
  final List<MenuEntry> children;

  /// Default shortcut, [shownKeys] is the one that applies.
  final String keys;
  String get shownKeys => keyMap.shown(keys);
  final bool enabled;
  final Map<String, String> colors;
  final ValueChanged<String>? onColor;

  /// See [MenuEntry.bar].
  final WidgetBuilder? builder;

  /// Gap before it.
  final bool gap;

  /// The entry currently applies and gets a check mark.
  final bool checked;

  /// See [MenuEntry.choice].
  final bool isChoice;
  final String hint;

  /// Works even while a dialog is open, for example in a text field in it.
  final bool inDialogs;

  /// In front of the label.
  final String? icon;
  final ValueChanged<bool>? onPoint;

  /// Shortcut with Cmd on Apple devices, otherwise with Ctrl.
  static String command(String key, {bool alt = false}) {
    if (usesCmdKey) return alt ? '⌥⌘$key' : '⌘$key';
    return alt ? tr('Ctrl Alt {0}', [key]) : tr('Ctrl {0}', [key]);
  }

  /// Shortcut with the Option key, otherwise with Alt.
  static String option(String key) => usesCmdKey ? '⌥$key' : 'Alt $key';

  /// Shortcut for display. The signs from Apple are only on its keys and are
  /// missing in many fonts.
  static String display(String keys) => usesCmdKey
      ? keys
      : keys
            .replaceAll('⇧', 'Shift ')
            .replaceAll('⌫', tr('Del'))
            .replaceAll('↵', 'Enter');

  static final RegExp _word = RegExp(r'[⌘⌥⇧]|[^⌘⌥⇧ ]+');

  /// The single keys of [keys], each gets a small box in the menu.
  static List<String> caps(String keys) => usesCmdKey
      ? [for (final match in _word.allMatches(keys)) match[0]!]
      : display(keys).split(' ').where((key) => key.isNotEmpty).toList();
}

/// Menu at the position [at], opened by right click or long press.
///
/// On tablets without a keyboard, it is the way to everything that has a
/// shortcut otherwise.
class CanvasMenu extends StatefulWidget {
  const CanvasMenu({
    super.key,
    required this.at,
    required this.entries,
    required this.onClose,
  });

  final Offset at;
  final List<MenuEntry> entries;
  final VoidCallback onClose;

  @override
  State<CanvasMenu> createState() => _CanvasMenuState();
}

class _CanvasMenuState extends State<CanvasMenu> {
  /// A menu only gets wider if an entry would not fit otherwise.
  static const double _width = 264;
  static const double _maxWidth = 340;

  final GlobalKey _area = GlobalKey();

  /// Open submenus with their position, each lies in the previous one.
  List<(MenuEntry, Offset)> _open = const [];

  bool _isOpen(MenuEntry entry, int level) =>
      level < _open.length && _open[level].$1.label == entry.label;

  /// Opens [entry] from the menu on level [level].
  void _openGroup(BuildContext row, MenuEntry entry, int level) {
    if (_isOpen(entry, level)) return _closeFrom(level + 1);
    final box = row.findRenderObject()! as RenderBox;
    final corner = box.localToGlobal(
      // Flush with the entry, the surface has some padding at the top.
      Offset(box.size.width + Sp.s, -Sp.xs - Sp.xxs),
      ancestor: _area.currentContext!.findRenderObject(),
    );
    setState(() => _open = [..._open.take(level), (entry, corner)]);
  }

  /// Only leaves the first [count] submenus open.
  void _closeFrom(int count) {
    if (_open.length <= count) return;
    setState(() => _open = _open.take(count).toList());
  }

  @override
  Widget build(BuildContext context) => Stack(
    key: _area,
    children: [
      // A click beside it only closes the menu and chooses nothing.
      Positioned.fill(
        child: Listener(
          behavior: HitTestBehavior.opaque,
          onPointerDown: (_) => widget.onClose(),
        ),
      ),
      _panel(context, widget.at, widget.entries),
      for (final (index, (group, at)) in _open.indexed)
        _panel(context, at, group.children, level: index + 1),
    ],
  );

  Widget _panel(
    BuildContext context,
    Offset at,
    List<MenuEntry> entries, {
    int level = 0,
  }) {
    final colors = PpTheme.of(context).colors;
    return Positioned.fill(
      child: CustomSingleChildLayout(
        delegate: _MenuPosition(at),
        child: Container(
          constraints: const BoxConstraints(
            minWidth: _width,
            maxWidth: _maxWidth,
          ),
          padding: const EdgeInsets.all(Sp.xs),
          decoration: BoxDecoration(
            color: colors.backgroundTertiary,
            borderRadius: BorderRadius.circular(8),
            border: Border.all(color: colors.backgroundQuaternary, width: 2),
            boxShadow: [BoxShadow(color: colors.shadowDark, blurRadius: 12)],
          ),
          child: IntrinsicWidth(
            child: SingleChildScrollView(
              child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  for (final entry in entries) ...[
                    if (entry.gap) const SizedBox(height: Sp.m),
                    if (entry.builder case final builder?)
                      Builder(builder: builder)
                    else if (entry.colors.isEmpty)
                      _entry(entry, level)
                    else
                      _colors(entry),
                  ],
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }

  Widget _colors(MenuEntry entry) {
    final theme = PpTheme.of(context);
    return Padding(
      padding: const EdgeInsets.fromLTRB(6, 6, 6, Sp.xs),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        spacing: Sp.s,
        children: [
          Text(entry.label, style: theme.type.bodySmall),
          Row(
            mainAxisAlignment: MainAxisAlignment.spaceBetween,
            children: [
              for (final MapEntry(key: hex, value: name)
                  in entry.colors.entries)
                Semantics(
                  button: true,
                  label: name,
                  selected: hex == entry.keys,
                  child: MouseRegion(
                    cursor: SystemMouseCursors.click,
                    child: GestureDetector(
                      behavior: HitTestBehavior.opaque,
                      onTap: () {
                        widget.onClose();
                        entry.onColor!(hex);
                      },
                      child: Container(
                        width: Sp.xxl,
                        height: Sp.xxl,
                        decoration: BoxDecoration(
                          color: parseHexColor(hex),
                          shape: BoxShape.circle,
                          border: Border.all(
                            color: hex == entry.keys
                                ? theme.colors.accentPrimary
                                : theme.colors.backgroundQuaternary,
                            width: 2,
                          ),
                        ),
                      ),
                    ),
                  ),
                ),
            ],
          ),
        ],
      ),
    );
  }

  Widget _entry(MenuEntry entry, int level) {
    final isGroup = entry.children.isNotEmpty;
    return Hover(
      cursor: entry.enabled
          ? SystemMouseCursors.click
          : SystemMouseCursors.basic,
      onHover: (row) {
        isGroup ? _openGroup(row, entry, level) : _closeFrom(level);
        entry.onPoint?.call(true);
      },
      onLeave: () => entry.onPoint?.call(false),
      builder: (context, hovered) {
        final theme = PpTheme.of(context);
        final colors = theme.colors;
        final lit = (hovered && entry.enabled) || _isOpen(entry, level);
        return GestureDetector(
          behavior: HitTestBehavior.opaque,
          onTap: !entry.enabled
              ? null
              : isGroup
              ? () => _openGroup(context, entry, level)
              : () {
                  widget.onClose();
                  entry.onTap!();
                },
          child: Container(
            height: 28,
            padding: const EdgeInsets.symmetric(horizontal: 6),
            decoration: BoxDecoration(
              color: lit ? colors.backgroundQuaternary : null,
              borderRadius: BorderRadius.circular(8),
            ),
            child: Opacity(
              opacity: entry.enabled ? 1 : 0.6,
              child: Row(
                spacing: Sp.xxs,
                children: [
                  if (entry.onPoint != null)
                    SizedBox(
                      width: Sp.l,
                      child: entry.checked ? const PpIcon.small('tick') : null,
                    ),
                  if (entry.isChoice)
                    Padding(
                      padding: const EdgeInsets.only(right: Sp.xs),
                      child: PpIcon.small(
                        'tick',
                        color: entry.checked
                            ? colors.accentPrimary
                            : lit
                            ? colors.foregroundSecondary
                            : colors.backgroundQuaternary,
                      ),
                    ),
                  if (entry.icon case final icon?)
                    Padding(
                      padding: const EdgeInsets.only(right: Sp.xs),
                      child: PpIcon.small(icon),
                    ),
                  Expanded(
                    child: Text(
                      entry.label,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: entry.isChoice && !entry.checked && !lit
                          ? theme.type.bodySmallMuted
                          : theme.type.bodySmall,
                    ),
                  ),
                  if (entry.hint.isNotEmpty) KeyCap(entry.hint),
                  if (entry.checked && !entry.isChoice && entry.onPoint == null)
                    PpIcon.small('tick', color: colors.accentPrimary),
                  for (final key in MenuEntry.caps(entry.shownKeys))
                    KeyCap(key, lit: lit),
                  if (isGroup)
                    PpIcon.small(
                      'arrow-right',
                      color: lit ? colors.foregroundPrimary : null,
                    ),
                ],
              ),
            ),
          ),
        );
      },
    );
  }
}

/// First line of the zoom menus: smaller, larger and back to 100 %. The menu
/// stays open for it.
class ZoomBar extends StatelessWidget {
  const ZoomBar({
    super.key,
    required this.listenable,
    required this.zoom,
    required this.onZoom,
    required this.onReset,
  });

  /// Reports that [zoom] is a different one.
  final Listenable listenable;
  final double Function() zoom;

  /// Gets the factor.
  final ValueChanged<double> onZoom;
  final VoidCallback onReset;

  static const double step = 1.3;

  @override
  Widget build(BuildContext context) => Padding(
    padding: const EdgeInsets.all(6),
    child: Row(
      children: [
        PpIconButton(
          icon: 'remove',
          label: tr('Zoom out'),
          onTap: () => onZoom(1 / step),
        ),
        Container(
          width: 64,
          margin: const EdgeInsets.symmetric(horizontal: Sp.xxs),
          alignment: Alignment.center,
          child: ListenableBuilder(
            listenable: listenable,
            builder: (context, _) => Text(
              '${(zoom() * 100).round()}%',
              maxLines: 1,
              style: PpTheme.of(context).type.bodySmall,
            ),
          ),
        ),
        PpIconButton(
          icon: 'add',
          label: tr('Zoom in'),
          onTap: () => onZoom(step),
        ),
        const Spacer(),
        Hover(
          builder: (context, hovered) {
            final colors = PpTheme.of(context).colors;
            return GestureDetector(
              onTap: onReset,
              child: Container(
                height: kControlHeight,
                alignment: Alignment.center,
                padding: const EdgeInsets.symmetric(horizontal: Sp.m),
                decoration: BoxDecoration(
                  color: hovered ? colors.backgroundQuaternary : null,
                  borderRadius: BorderRadius.circular(8),
                ),
                child: PpHeadline(
                  tr('Reset'),
                  color: hovered ? colors.accentPrimary : null,
                ),
              ),
            );
          },
        ),
      ],
    ),
  );
}

/// A key of a shortcut.
class KeyCap extends StatelessWidget {
  const KeyCap(this.text, {super.key, this.lit = false, this.color});

  final String text;
  final bool lit;
  final Color? color;

  @override
  Widget build(BuildContext context) {
    final theme = PpTheme.of(context);
    return Container(
      height: 20,
      alignment: Alignment.center,
      padding: const EdgeInsets.symmetric(horizontal: 6),
      decoration: BoxDecoration(
        color: color ?? theme.colors.backgroundPrimary,
        borderRadius: BorderRadius.circular(6),
      ),
      child: Text(
        text,
        style: lit ? theme.type.bodySmall : theme.type.bodySmallMuted,
      ),
    );
  }
}

/// Below and to the right of the position, shifted at the edge so that
/// everything is visible.
class _MenuPosition extends SingleChildLayoutDelegate {
  const _MenuPosition(this.at);

  static const double _margin = 8;

  final Offset at;

  @override
  BoxConstraints getConstraintsForChild(BoxConstraints constraints) =>
      constraints.deflate(const EdgeInsets.all(_margin)).loosen();

  @override
  Offset getPositionForChild(Size size, Size childSize) {
    double fit(double wanted, double length, double available) {
      final last = available - length - _margin;
      return wanted > last ? (last < _margin ? _margin : last) : wanted;
    }

    return Offset(
      fit(at.dx, childSize.width, size.width),
      fit(at.dy, childSize.height, size.height),
    );
  }

  @override
  bool shouldRelayout(_MenuPosition oldDelegate) => at != oldDelegate.at;
}
