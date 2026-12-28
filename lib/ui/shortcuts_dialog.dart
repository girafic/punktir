import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';

import '../editor/arrange.dart';
import '../editor/shape_factory.dart';
import '../geometry/combine.dart';
import '../l10n/l10n.dart';
import '../platform/desktop_window.dart';
import '../platform/file_gateway.dart';
import '../platform/key_map.dart';
import '../platform/settings.dart';
import '../plugins/plugin_desk.dart';
import 'arrange_bar.dart';
import 'canvas_menu.dart';
import 'controls.dart';
import 'dialogs.dart';
import 'history_panel.dart';
import 'theme.dart';

/// Overview of all keyboard shortcuts, on the same key in Penpot. A click on
/// one changes it.
Future<void> showShortcuts(BuildContext context, AppSettings settings) =>
    showPpPopover<void>(
      context,
      barrier: const Color(0x99000000),
      builder: (context) => ListenableBuilder(
        listenable: settings,
        builder: (context, _) => PpDialog(
          title: tr('Keyboard shortcuts'),
          text: tr('Click a row to change its shortcut.'),
          width: 720,
          actions: [
            if (settings.keys.changed.isNotEmpty)
              PpButton(
                label: tr('Restore all'),
                onTap: () => settings.keys = const KeyMap(),
              ),
            PpButton(
              label: tr('Done'),
              primary: true,
              onTap: () => Navigator.of(context).pop(),
            ),
          ],
          child: _ShortcutList(settings: settings),
        ),
      ),
    );

/// The same in the left sidebar of an open file, `shortcuts-container*` in
/// Penpot.
class ShortcutPanel extends StatelessWidget {
  const ShortcutPanel({
    super.key,
    required this.settings,
    required this.onClose,
  });

  final AppSettings settings;
  final VoidCallback onClose;

  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: settings,
    builder: (context, _) => Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        PpTabs<bool>(
          tabs: [(true, tr('Keyboard shortcuts'))],
          value: true,
          onChanged: (_) {},
          trailing: PpIconButton(
            icon: 'close',
            label: tr('Close'),
            onTap: onClose,
          ),
        ),
        Expanded(
          child: Padding(
            padding: const EdgeInsets.all(Sp.m),
            child: _ShortcutList(settings: settings, onClose: onClose),
          ),
        ),
        if (settings.keys.changed.isNotEmpty)
          Padding(
            padding: const EdgeInsets.fromLTRB(Sp.m, 0, Sp.m, Sp.m),
            child: PpButton(
              label: tr('Restore all'),
              onTap: () => settings.keys = const KeyMap(),
            ),
          ),
      ],
    ),
  );
}

/// Penpot takes Ctrl H. But Cmd+H hides every program on the Mac.
String get replaceKeys => defaultTargetPlatform == TargetPlatform.macOS
    ? MenuEntry.command('F', alt: true)
    : MenuEntry.command('H');

/// These only apply while working on a path, and are fixed.
const String _pathGroup = 'Edit paths';

/// The same goes for the keys of the window, they are as in browsers.
const String _tabGroup = 'Tabs';
const Set<String> _fixedGroups = {_pathGroup, _tabGroup};

/// All shortcuts by area, each with label and keys.
Map<String, List<(String, String)>> shortcutGroups() {
  const command = MenuEntry.command;
  return {
    'File': [
      (tr('New File'), command('N')),
      (tr('Open file'), command('O')),
      (tr('Save'), command('S')),
      if (FileGateway.keepsPlaces) (tr('Save as'), command('⇧S')),
      (tr('Insert image'), '⇧K'),
      (tr('Export'), command('⇧E')),
      (tr('Copy link'), MenuEntry.option('⇧C')),
    ],
    'Edit': [
      (tr('Undo'), command('Z')),
      (tr('Redo'), command('⇧Z')),
      (tr('Copy'), command('C')),
      (tr('Cut'), command('X')),
      (tr('Paste'), command('V')),
      (tr('Paste without formatting'), command('⇧V')),
      (tr('Duplicate'), command('D')),
      (tr('Delete'), '⌫'),
      (tr('Select all'), command('A')),
      (tr('Clear selection'), tr('Esc')),
      (tr('Select next layer'), tr('Tab')),
      (tr('Select previous layer'), '⇧Tab'),
      (trIn('menu', 'Find'), command('F')),
      (tr('Find and Replace'), replaceKeys),
      (tr('Copy properties'), command('C', alt: true)),
      (tr('Paste properties'), command('V', alt: true)),
      (tr('Rename'), MenuEntry.option('N')),
      (tr('Clear history'), MenuEntry.option('Q')),
    ],
    'Tools': [
      for (final tool in EditorTool.values) (tool.label, tool.key),
      (tr('Color picker'), 'I'),
      (tr('Scale proportionally'), 'K'),
      (tr('Measure distances'), MenuEntry.option('')),
    ],
    'Object': [
      (tr('Group'), command('G')),
      (tr('Ungroup'), '⇧G'),
      (tr('Mask'), command('M')),
      (tr('Unmask'), command('⇧M')),
      (tr('Selection to board'), command('G', alt: true)),
      (tr('Create component'), command('K')),
      (tr('Detach component'), command('⇧K')),
      (tr('Add / remove flex layout'), '⇧A'),
      (tr('Add / remove grid layout'), command('⇧A')),
      (tr('Flip horizontal'), '⇧H'),
      (tr('Flip vertical'), '⇧V'),
      (tr('Opacity, 0 for 100%'), '0–9'),
      (tr('Move'), tr('Arrows')),
      (tr('Move by 10'), tr('⇧ Arrows')),
      (tr('Show and hide'), command('⇧H')),
      (tr('Lock and unlock'), command('⇧L')),
      (tr('Set as thumbnail'), '⇧T'),
      (tr('Enter'), '↵'),
      (tr('Leave'), '⇧↵'),
    ],
    'Arrange and align': [
      (tr('Bring forward'), command('↑')),
      (tr('Bring to front'), command('⇧↑')),
      (tr('Send backward'), command('↓')),
      (tr('Send to back'), command('⇧↓')),
      for (final (index, edge) in AlignEdge.values.indexed)
        (edge.label, MenuEntry.option('AHDWVS'[index])),
      (tr('Distribute horizontally'), command('⇧H', alt: true)),
      (tr('Distribute vertically'), command('⇧V', alt: true)),
    ],
    'Text': [
      (tr('Bold'), command('B')),
      (tr('Italic'), command('I')),
      (tr('Underline'), command('U')),
      (tr('Strikethrough'), MenuEntry.option('⇧5')),
      (tr('Increase font size'), command('⇧.')),
      (tr('Decrease font size'), command('⇧,')),
    ],
    'Combine shapes': [
      for (final (index, kind) in BoolKind.values.indexed)
        (CombineBar.labelOf(kind), command('UDIE'[index], alt: true)),
    ],
    _tabGroup: [
      if (DesktopWindow.hasMany) (tr('New window'), command('⇧N')),
      (tr('New tab'), command('T')),
      (tr('Close tab'), command('W')),
      (tr('Show next tab'), 'Ctrl+Tab'),
      (tr('Show previous tab'), 'Ctrl+⇧Tab'),
    ],
    _pathGroup: [
      (tr('Draw path'), 'P'),
      (tr('Move nodes'), 'M'),
      (tr('Make corner'), 'X'),
      (tr('Make curve'), 'C'),
      (tr('Join nodes'), 'J'),
      (tr('Separate nodes'), 'K'),
      (tr('Merge nodes'), command('J')),
      (tr('Snap to nodes'), command("'")),
      (tr('Delete node and its lines'), '⇧⌫'),
      (tr('Flip horizontal'), '⇧H'),
      (tr('Flip vertical'), '⇧V'),
      (tr('Deselect nodes'), command('⇧A')),
    ],
    'View': [
      (tr('Zoom in'), '+'),
      (tr('Zoom out'), '-'),
      (tr('Zoom to 100%'), '⇧0'),
      (tr('Zoom to fit all'), '⇧1'),
      (tr('Zoom to selected'), '⇧2'),
      (tr('Zoom in at a point'), tr('Z click')),
      (tr('Focus mode'), 'F'),
      (tr('Move view'), tr('Space')),
      (tr('Show or hide interface'), r'\'),
      (tr('Rulers'), command('⇧R')),
      (tr('Guides'), command("'")),
      (tr('Snap to ruler guides'), command('⇧G')),
      (tr('Snap to board guides'), command("⇧'")),
      (tr('Dynamic alignment'), command(r'\')),
      (tr('Snap to pixel grid'), ','),
      (tr('Pixel grid'), '⇧,'),
      (tr('History'), historyKeys),
      (tr('Show or hide comments'), command('⇧C')),
      (tr('Layers'), MenuEntry.option('L')),
      (tr('Assets'), MenuEntry.option('I')),
      (tr('Color palette'), MenuEntry.option('P')),
      (tr('Typographies'), MenuEntry.option('T')),
      (tr('Go to viewer interactions section'), 'G V'),
      (tr('Go to viewer comment section'), 'G C'),
      (tr('Go to viewer inspect section'), 'G I'),
      (tr('Go to dashboard'), 'G D'),
      (tr('Switch theme'), MenuEntry.option('M')),
      if (PluginDesk.isSupported)
        (tr('Plugins manager'), command('P', alt: true)),
      (tr('This overview'), '?'),
    ],
  };
}

/// Actions that can get a shortcut of their own.
Map<KeyCombo, String> _customizable() => {
  for (final MapEntry(key: title, value: entries) in shortcutGroups().entries)
    if (!_fixedGroups.contains(title))
      for (final (label, keys) in entries) ?KeyCombo.parse(keys): label,
};

class _ShortcutList extends StatefulWidget {
  const _ShortcutList({required this.settings, this.onClose});

  final AppSettings settings;

  /// For the sidebar. The groups are collapsed there, a search opens them.
  final VoidCallback? onClose;

  @override
  State<_ShortcutList> createState() => _ShortcutListState();
}

class _ShortcutListState extends State<_ShortcutList> {
  String _query = '';
  final Set<String> _open = {};

  AppSettings get settings => widget.settings;

  /// A hit in the name of a group shows all of it.
  Map<String, List<(String, String)>> get _hits {
    final query = _query.trim().toLowerCase();
    return {
      for (final MapEntry(key: title, value: entries)
          in shortcutGroups().entries)
        if ([
              for (final entry in entries)
                if (tr(title).toLowerCase().contains(query) ||
                    entry.$1.toLowerCase().contains(query))
                  entry,
            ]
            case final found when found.isNotEmpty)
          title: found,
    };
  }

  @override
  Widget build(BuildContext context) {
    final groups = _hits;
    return Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      spacing: Sp.l,
      children: [
        PpTextField(
          value: _query,
          hint: tr('Search shortcuts'),
          autofocus: true,
          leading: const Padding(
            padding: EdgeInsets.symmetric(horizontal: Sp.s),
            child: PpIcon('search'),
          ),
          onChanged: (text) => setState(() => _query = text),
          onSubmitted: (text) => setState(() => _query = text),
          onEscape: widget.onClose,
        ),
        Flexible(
          child: groups.isEmpty
              ? PanelHint(
                  icon: 'search',
                  text: tr('No shortcuts match your search.'),
                )
              : _list(groups.entries.toList()),
        ),
      ],
    );
  }

  Widget _list(List<MapEntry<String, List<(String, String)>>> groups) =>
      LayoutBuilder(
        builder: (context, constraints) {
          final columns = constraints.maxWidth < 520 ? 1 : 2;
          // In order into the column that has the most room left.
          final lists = List.generate(columns, (_) => <Widget>[]);
          final heights = List.filled(columns, 0);
          for (final MapEntry(key: title, value: entries) in groups) {
            var at = 0;
            for (var i = 1; i < columns; i++) {
              if (heights[i] < heights[at]) at = i;
            }
            heights[at] += entries.length + 2;
            lists[at].add(_group(context, title, entries));
          }
          return SingleChildScrollView(
            child: Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              spacing: Sp.xxl,
              children: [
                for (final list in lists)
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.stretch,
                      spacing: widget.onClose == null ? Sp.xl : Sp.xs,
                      children: list,
                    ),
                  ),
              ],
            ),
          );
        },
      );

  Widget _group(
    BuildContext context,
    String title,
    List<(String, String)> entries,
  ) {
    final collapses = widget.onClose != null;
    final isOpen =
        !collapses || _query.trim().isNotEmpty || _open.contains(title);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        if (collapses)
          PpSectionTitle(
            title: tr(title),
            open: isOpen,
            onToggle: () => setState(() {
              if (!_open.remove(title)) _open.add(title);
            }),
          )
        else
          Padding(
            padding: const EdgeInsets.only(bottom: Sp.xs),
            child: Text(
              tr(title),
              style: PpTheme.of(context).type.bodySmallMuted,
            ),
          ),
        if (isOpen)
          for (final (label, keys) in entries)
            _row(
              context,
              label,
              keys,
              _fixedGroups.contains(title) ? null : KeyCombo.parse(keys),
            ),
      ],
    );
  }

  Widget _row(
    BuildContext context,
    String label,
    String keys,
    KeyCombo? action,
  ) {
    final PpTheme(:type, :colors) = PpTheme.of(context);
    final own = action != null && settings.keys.changed.containsKey(action);
    final shown = own ? settings.keys.shown(keys) : keys;
    Widget content({required bool hovered}) => Container(
      height: 24,
      padding: const EdgeInsets.symmetric(horizontal: Sp.xs),
      decoration: BoxDecoration(
        color: hovered ? colors.backgroundTertiary : null,
        borderRadius: BorderRadius.circular(4),
      ),
      child: Row(
        spacing: Sp.xxs,
        children: [
          Expanded(
            child: Text(
              label,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: type.bodySmall,
            ),
          ),
          if (shown.isEmpty)
            Text(tr('off'), style: type.bodySmallMuted)
          else
            for (final key in MenuEntry.caps(shown))
              KeyCap(
                key,
                color: own
                    ? colors.accentPrimaryMuted
                    : colors.backgroundTertiary,
              ),
        ],
      ),
    );
    if (action == null) return content(hovered: false);
    return Semantics(
      button: true,
      child: Hover(
        builder: (context, hovered) => GestureDetector(
          behavior: HitTestBehavior.opaque,
          onTap: () => unawaited(
            showPpPopover<void>(
              context,
              barrier: const Color(0x99000000),
              builder: (_) =>
                  _Recorder(settings: settings, action: action, label: label),
            ),
          ),
          child: content(hovered: hovered),
        ),
      ),
    );
  }
}

/// Records a new shortcut for [action], `edit-modal` in Penpot.
class _Recorder extends StatefulWidget {
  const _Recorder({
    required this.settings,
    required this.action,
    required this.label,
  });

  final AppSettings settings;
  final KeyCombo action;
  final String label;

  @override
  State<_Recorder> createState() => _RecorderState();
}

class _RecorderState extends State<_Recorder> {
  late final Map<KeyCombo, String> _actions = _customizable();
  late KeyCombo? _keys = _map.keysOf(widget.action);
  final FocusNode _focus = FocusNode();

  KeyMap get _map => widget.settings.keys;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) _focus.requestFocus();
    });
  }

  @override
  void dispose() {
    _focus.dispose();
    super.dispose();
  }

  void _save(KeyCombo? keys) {
    widget.settings.keys = _map.bind(widget.action, keys, _actions.keys);
    Navigator.of(context).pop();
  }

  KeyEventResult _onKey(FocusNode node, KeyEvent event) {
    if (event is! KeyDownEvent) return KeyEventResult.ignored;
    if (event.logicalKey == LogicalKeyboardKey.escape) {
      Navigator.of(context).pop();
    } else if (event.logicalKey == LogicalKeyboardKey.enter) {
      if (_keys != null && _keys!.blocker == null) _save(_keys);
    } else if (KeyCombo.of(event, pressedModifiers) case final keys?) {
      setState(() => _keys = keys);
    }
    // Otherwise the shortcut would already trigger something here.
    return KeyEventResult.handled;
  }

  /// Action that has [_keys] so far.
  String? get _holder {
    final keys = _keys;
    if (keys == null) return null;
    final action = _map.actionOf(keys);
    return action == null || action == widget.action ? null : _actions[action];
  }

  @override
  Widget build(BuildContext context) {
    final PpTheme(:type, :colors) = PpTheme.of(context);
    final keys = _keys;
    final blocker = keys?.blocker;
    final holder = _holder;
    return Focus(
      focusNode: _focus,
      onKeyEvent: _onKey,
      child: PpDialog(
        title: widget.label,
        text: tr('Press the new key combination.'),
        actions: [
          if (_map.changed.containsKey(widget.action))
            PpButton(label: tr('Reset'), onTap: () => _save(widget.action))
          else
            PpButton(label: tr('Turn off'), onTap: () => _save(null)),
          PpButton(
            label: tr('Cancel'),
            onTap: () => Navigator.of(context).pop(),
          ),
          PpButton(
            label: tr('Save'),
            primary: true,
            onTap: keys == null || blocker != null ? null : () => _save(keys),
          ),
        ],
        child: Column(
          mainAxisSize: MainAxisSize.min,
          spacing: Sp.m,
          children: [
            Container(
              height: 56,
              alignment: Alignment.center,
              decoration: BoxDecoration(
                color: colors.backgroundTertiary,
                borderRadius: BorderRadius.circular(8),
              ),
              child: keys == null
                  ? Text(tr('off'), style: type.bodySmallMuted)
                  : Row(
                      mainAxisSize: MainAxisSize.min,
                      spacing: Sp.xs,
                      children: [
                        for (final key in MenuEntry.caps('$keys'))
                          KeyCap(key, color: colors.backgroundQuaternary),
                      ],
                    ),
            ),
            Text(
              blocker ??
                  (holder != null
                      ? tr(
                          'So far it triggers “{0}”. Saving removes it there.',
                          [holder],
                        )
                      : ''),
              textAlign: TextAlign.center,
              style: type.bodySmallMuted.copyWith(
                color: blocker == null ? null : colors.foregroundError,
              ),
            ),
          ],
        ),
      ),
    );
  }
}
