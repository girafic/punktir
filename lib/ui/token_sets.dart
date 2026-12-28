import 'dart:async';

import 'package:flutter/widgets.dart';

import '../editor/token_editor.dart';
import '../l10n/l10n.dart';
import '../model/token_sets.dart';
import '../model/tokens.dart';
import 'canvas_menu.dart';
import 'controls.dart';
import 'dialogs.dart';
import 'theme.dart';

/// Sets of tokens as a tree with a checkbox each, `sets/lists.cljs` in Penpot.
/// With [tokens] they can also be created, renamed and moved.
class SetTree extends StatefulWidget {
  const SetTree({
    super.key,
    required this.sets,
    required this.active,
    required this.onToggle,
    required this.onTap,
    this.shown,
    this.tokens,
    this.onNotice,
    this.onChanged,
  });

  final List<SetNode> sets;
  final Set<String> active;
  final void Function(SetNode node, {required bool active}) onToggle;
  final ValueChanged<String> onTap;

  /// Set that is marked.
  final String? shown;
  final TokenEditor? tokens;
  final ValueChanged<String>? onNotice;

  /// Someone has finished entering a name.
  final VoidCallback? onChanged;

  /// `true` if all sets in [node] are active, `null` if only some are.
  static bool? isActive(SetNode node, Set<String> active) {
    final on = {for (final set in node.sets) active.contains(set)};
    return on.length > 1 ? null : on.single;
  }

  @override
  State<SetTree> createState() => SetTreeState();
}

enum _Side { above, inside, below }

typedef _Row = ({SetNode? node, String group, int depth});

class SetTreeState extends State<SetTree> {
  static const Duration _doubleTap = Duration(milliseconds: 350);

  final Set<String> _folded = {};

  /// Its name is being changed.
  (String, bool)? _renaming;

  /// Group in which a new set gets its name.
  String? _newIn;
  (String, bool)? _lastTap;
  DateTime? _lastTime;
  ({int row, _Side side})? _drop;

  bool get isNaming => _newIn != null;

  /// Puts the cursor into the name of a new set in [group], empty is the top.
  void add([String group = '']) => setState(() {
    _newIn = group;
    _folded.remove(group);
  });

  static (String, bool) _keyOf(SetNode node) => (node.path, node.isGroup);

  List<_Row> _rows(List<SetNode> nodes, [String group = '', int depth = 0]) => [
    for (final node in nodes) ...[
      (node: node, group: group, depth: depth),
      if (node.isGroup && !_folded.contains(node.path))
        ..._rows(node.children, node.path, depth + 1),
    ],
    if (_newIn == group) (node: null, group: group, depth: depth),
  ];

  void _tell(String? notice) {
    if (notice != null) widget.onNotice?.call(notice);
  }

  // --- Names ----------------------------------------------------------------

  void _create(String group, String name) {
    if (name.trim().isEmpty) return;
    final tokens = widget.tokens!;
    final path = '$group/$name';
    if (tokens.library.setNameBlocker(path) case final reason?) {
      return _tell(reason);
    }
    tokens.edit(
      tr('Add set'),
      // It only applies once it is turned on.
      (library) => library.withSet(path, const {}, false),
    );
    widget.onTap(TokenLibrary.normalName(path));
  }

  void _rename(SetNode node, String name) {
    if (name.trim().isEmpty || name == node.name) return;
    _move(tr('Rename set'), node, TokenLibrary.setRenames(node, name: name));
  }

  void _move(String label, SetNode node, Map<String, String> names) {
    final tokens = widget.tokens!;
    for (final MapEntry(key: old, value: name) in names.entries) {
      if (names.containsKey(name)) continue;
      if (tokens.library.setNameBlocker(name, old: old) case final reason?) {
        return _tell(reason);
      }
    }
    tokens.edit(label, (library) => library.withRenamedSets(names));
    _follow(names);
  }

  /// The marked set stays the same under its new name.
  void _follow(Map<String, String> names) {
    if (names[widget.shown] case final name?) widget.onTap(name);
  }

  void _openMenu(SetNode node, Offset at) {
    final tokens = widget.tokens!;
    unawaited(
      showPpMenu(context, at, [
        if (node.isGroup)
          MenuEntry(tr('Add set to this group'), () => add(node.path)),
        MenuEntry(
          tr('Rename'),
          () => setState(() => _renaming = _keyOf(node)),
        ),
        if (!node.isGroup)
          MenuEntry(tr('Duplicate'), () {
            final name = tokens.library.freeName(node.path);
            tokens.edit(
              tr('Duplicate set'),
              (library) => library.withCopiedSet(node.path),
            );
            widget.onTap(name);
          }),
        MenuEntry(
          tr('Delete'),
          () => tokens.edit(
            tr('Delete set'),
            (library) => library.withoutSets(node.sets.toSet()),
          ),
        ),
      ]),
    );
  }

  // --- Moving ---------------------------------------------------------------

  _Side _sideAt(BuildContext row, Offset at, SetNode node) {
    final box = row.findRenderObject()! as RenderBox;
    final y = box.globalToLocal(at).dy / box.size.height;
    if (node.isGroup && y > 0.25 && y < 0.75) return _Side.inside;
    return y < 0.5 ? _Side.above : _Side.below;
  }

  void _accept(List<_Row> rows, int index, _Side side, SetNode node) {
    setState(() => _drop = null);
    final (node: over, :group, depth: _) = rows[index];
    if (over == null || _keyOf(over) == _keyOf(node)) return;
    // Below an open group is inside it, in front of its first set.
    final isInside =
        side == _Side.inside ||
        side == _Side.below &&
            over.isGroup &&
            !_folded.contains(over.path);
    final into = isInside ? over.path : group;
    final before = switch (side) {
      _Side.above => over,
      _Side.below => rows.elementAtOrNull(index + 1)?.node,
      _Side.inside => null,
    };
    if (into == node.parent &&
        before != null &&
        _keyOf(before) == _keyOf(node)) {
      return;
    }
    final tokens = widget.tokens!;
    if (tokens.library.moveBlocker(node, into) case final reason?) {
      return _tell(reason);
    }
    tokens.edit(
      tr('Move set'),
      (library) => library.withMovedSets(node, into, before),
    );
    _follow(TokenLibrary.setRenames(node, into: into));
  }

  // --- Structure ------------------------------------------------------------

  void _tap(SetNode node) {
    final now = DateTime.now();
    final again =
        _lastTap == _keyOf(node) &&
        _lastTime != null &&
        now.difference(_lastTime!) < _doubleTap;
    _lastTap = _keyOf(node);
    _lastTime = now;
    if (again && widget.tokens != null) {
      return setState(() => _renaming = _keyOf(node));
    }
    if (!node.isGroup) widget.onTap(node.path);
  }

  @override
  Widget build(BuildContext context) {
    final rows = _rows(widget.sets);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        for (final (index, row) in rows.indexed)
          switch (row.node) {
            null => _nameField(row, null),
            final node? when _keyOf(node) == _renaming => _nameField(row, node),
            final node? => _draggable(rows, index, node, _row(row, node, index)),
          },
      ],
    );
  }

  static const double _indent = 24;

  static double _inset(_Row row) =>
      row.depth * _indent +
      (row.node?.isGroup ?? false ? 0 : Sp.s) +
      (row.depth == 0 && !(row.node?.isGroup ?? false) ? Sp.s : 0);

  Widget _nameField(_Row row, SetNode? node) => SizedBox(
    height: kControlHeight,
    child: Padding(
      padding: EdgeInsets.only(left: _inset(row), right: Sp.xs),
      child: Row(
        children: [
          SizedBox(
            width: 20,
            child: PpIcon(node?.isGroup ?? false ? 'arrow-down' : 'document'),
          ),
          Expanded(
            child: PpTextField(
              key: ValueKey(('name', row.group, node?.path)),
              value: node?.name ?? '',
              hint: tr("Enter name (use '/' for groups)"),
              autofocus: true,
              onSubmitted: (name) => node == null
                  ? _create(row.group, name)
                  : _rename(node, name),
              onDone: () {
                setState(() => _renaming = _newIn = null);
                widget.onChanged?.call();
              },
            ),
          ),
        ],
      ),
    ),
  );

  Widget _draggable(List<_Row> rows, int index, SetNode node, Widget child) {
    if (widget.tokens == null) return child;
    final theme = PpTheme.of(context);
    final feedback = PpTheme(
      colors: theme.colors,
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: Sp.s, vertical: Sp.xs),
        decoration: BoxDecoration(
          color: theme.colors.backgroundQuaternary,
          borderRadius: BorderRadius.circular(8),
        ),
        child: Text(node.name, style: theme.type.bodySmall),
      ),
    );
    final target = Builder(
      builder: (row) => DragTarget<SetNode>(
        onMove: (details) {
          final drop = (row: index, side: _sideAt(row, details.offset, node));
          if (drop != _drop) setState(() => _drop = drop);
        },
        onLeave: (_) {
          if (_drop?.row == index) setState(() => _drop = null);
        },
        onAcceptWithDetails: (details) => _accept(
          rows,
          index,
          _sideAt(row, details.offset, node),
          details.data,
        ),
        builder: (context, _, _) => child,
      ),
    );
    // On tablets only after a long press, otherwise one could not scroll.
    return isTouchDevice
        ? LongPressDraggable<SetNode>(
            data: node,
            dragAnchorStrategy: pointerDragAnchorStrategy,
            feedback: feedback,
            child: target,
          )
        : Draggable<SetNode>(
            data: node,
            dragAnchorStrategy: pointerDragAnchorStrategy,
            feedback: feedback,
            child: target,
          );
  }

  BoxDecoration? _dropMark(int index, Color color) {
    if (_drop?.row != index) return null;
    final line = BorderSide(color: color, width: 2);
    return BoxDecoration(
      border: switch (_drop!.side) {
        _Side.above => Border(top: line),
        _Side.below => Border(bottom: line),
        _Side.inside => Border.fromBorderSide(line),
      },
    );
  }

  Widget _row(_Row row, SetNode node, int index) {
    final theme = PpTheme.of(context);
    final colors = theme.colors;
    final shown = !node.isGroup && node.path == widget.shown;
    final active = SetTree.isActive(node, widget.active);
    final hasMenu = widget.tokens != null;
    return Hover(
      builder: (context, hovered) {
        final foreground = shown || hovered
            ? colors.accentPrimary
            : colors.foregroundSecondary;
        return GestureDetector(
          behavior: HitTestBehavior.opaque,
          onTap: () => _tap(node),
          onSecondaryTapUp: hasMenu
              ? (details) => _openMenu(node, details.globalPosition)
              : null,
          child: Container(
            height: kControlHeight,
            color: shown
                ? colors.backgroundQuaternary
                : hovered
                ? colors.backgroundSecondary
                : null,
            foregroundDecoration: _dropMark(index, foreground),
            padding: EdgeInsets.only(left: _inset(row)),
            child: Row(
              children: [
                if (node.isGroup)
                  PpIconButton(
                    icon: _folded.contains(node.path)
                        ? 'arrow-right'
                        : 'arrow-down',
                    label: _folded.contains(node.path)
                        ? tr('Expand')
                        : tr('Collapse'),
                    width: 20,
                    small: true,
                    onTap: () => setState(() {
                      if (!_folded.remove(node.path)) _folded.add(node.path);
                    }),
                  )
                else
                  SizedBox(
                    width: 20,
                    child: PpIcon('document', color: foreground),
                  ),
                const SizedBox(width: Sp.xs),
                Expanded(
                  child: Text(
                    node.name,
                    semanticsLabel: node.path,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: theme.type.bodySmall.copyWith(color: foreground),
                  ),
                ),
                Semantics(
                  label: tr('Turn on “{0}”', [node.path]),
                  checked: active ?? false,
                  mixed: active == null ? true : null,
                  child: GestureDetector(
                    behavior: HitTestBehavior.opaque,
                    // Some are on: all off, as with all of them.
                    onTap: () =>
                        widget.onToggle(node, active: active == false),
                    child: Padding(
                      padding: const EdgeInsets.symmetric(
                        horizontal: 6,
                        vertical: Sp.s,
                      ),
                      child: PpTick(value: active),
                    ),
                  ),
                ),
                // Without a right mouse button.
                if (hasMenu && isTouchDevice)
                  Builder(
                    builder: (button) => PpIconButton(
                      icon: 'menu',
                      label: tr('Options'),
                      onTap: () {
                        final box = button.findRenderObject()! as RenderBox;
                        _openMenu(
                          node,
                          box.localToGlobal(Offset(0, box.size.height)),
                        );
                      },
                    ),
                  ),
              ],
            ),
          ),
        );
      },
    );
  }
}
