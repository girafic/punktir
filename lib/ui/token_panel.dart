import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/widgets.dart';

import '../editor/editor_controller.dart';
import '../editor/token_editor.dart';
import '../editor/token_usage.dart';
import '../editor/token_values.dart';
import '../l10n/l10n.dart';
import '../model/token_tree.dart';
import '../model/tokens.dart';
import 'canvas_menu.dart';
import 'controls.dart';
import 'dialogs.dart';
import 'drop.dart';
import 'theme.dart';
import 'theme_dialog.dart';
import 'token_dialog.dart';
import 'token_menu.dart';
import 'token_pill.dart';
import 'token_sets.dart';
import 'tooltip.dart';

/// Design tokens of the file: themes, sets and the tokens of the chosen set,
/// `tokens/sidebar.cljs` in Penpot. Tapping attaches a token to the selection
/// or detaches it again, the menu offers all places one by one.
class TokenPanel extends StatefulWidget {
  const TokenPanel({
    super.key,
    required this.controller,
    required this.onNotice,
    required this.onImport,
    required this.onExport,
    required this.onManage,
    this.onOpenLibrary,
  });

  final EditorController controller;
  final ValueChanged<String> onNotice;
  final VoidCallback onImport;
  final VoidCallback onExport;

  /// Opens the list of libraries.
  final VoidCallback onManage;

  /// Opens the file of a library.
  final ValueChanged<String>? onOpenLibrary;

  @override
  State<TokenPanel> createState() => _TokenPanelState();
}

/// What stays the same in a file while other tabs are open.
class _TokenView {
  /// Set whose tokens are visible.
  String? shown;

  /// Expanded kinds per set. As in Penpot, they are closed at first.
  final Set<(String, TokenType)> open = {};

  /// Collapsed groups. All are open at first.
  final Set<(TokenType, String)> folded = {};
}

class _TokenPanelState extends State<TokenPanel> {
  static const double _minSets = 38;
  static const String _slot = 'Token sets';

  static final Expando<Map<String, _TokenView>> _views = Expando();

  final GlobalKey<SetTreeState> _tree = GlobalKey();

  /// Height of everything above the tokens.
  double _height = 200;

  /// The list of sets was still empty, but the first name is being entered.
  bool _isNaming = false;

  TokenEditor get _tokens => widget.controller.tokens;
  bool get _canEdit => _tokens.lock == null && !widget.controller.isReadOnly;

  _TokenView get _view =>
      (_views[widget.controller] ??= {})[widget.controller.page!.fileId] ??=
          _TokenView();

  /// Without a choice the first one.
  TokenSet? get _set {
    final library = _tokens.library;
    return library[_view.shown ?? ''] ?? library.sets.firstOrNull;
  }

  Object? _previewKey;
  Map<String, ResolvedToken> _preview = const {};

  /// Values of the set [set], as if it were turned on and the last one.
  Map<String, ResolvedToken> _previewOf(String set) {
    final library = _tokens.library;
    final key = (library, set);
    if (key != _previewKey) {
      _previewKey = key;
      _preview = resolveTokens({...library.active, ...?library[set]?.tokens});
    }
    return _preview;
  }

  void _tell(String? notice) {
    if (notice != null) widget.onNotice(notice);
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final saved = PageStorage.maybeOf(
      context,
    )?.readState(context, identifier: _slot);
    if (saved is double) _height = saved;
  }

  void _resize(double by, double room) {
    setState(
      () => _height = (math.min(_height, room) + by).clamp(_minSets, room),
    );
    PageStorage.maybeOf(
      context,
    )?.writeState(context, _height, identifier: _slot);
  }

  @override
  Widget build(BuildContext context) {
    final library = _tokens.library;
    return LayoutBuilder(
      builder: (context, constraints) {
        // At most 60 percent of the height.
        final room = math.max(_minSets, constraints.maxHeight * 0.6);
        return Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            SizedBox(
              height: math.min(_height, room),
              child: ListView(
                padding: const EdgeInsets.only(top: Sp.xs),
                children: [
                  _source(context),
                  _themes(context, library),
                  _sets(context, library),
                ],
              ),
            ),
            _divider(context, room),
            Expanded(child: _list(context, library)),
            _footer(context, library),
          ],
        );
      },
    );
  }

  Widget _divider(BuildContext context, double room) => MouseRegion(
    cursor: SystemMouseCursors.resizeUpDown,
    child: GestureDetector(
      behavior: HitTestBehavior.opaque,
      onVerticalDragUpdate: (details) => _resize(details.delta.dy, room),
      child: Container(
        height: 6,
        alignment: Alignment.bottomCenter,
        child: Container(
          height: 2,
          color: PpTheme.of(context).colors.backgroundQuaternary,
        ),
      ),
    ),
  );

  Widget _footer(BuildContext context, TokenLibrary library) {
    final theme = PpTheme.of(context);
    return Container(
      padding: const EdgeInsets.all(Sp.s),
      decoration: BoxDecoration(
        color: theme.colors.backgroundPrimary,
        boxShadow: [BoxShadow(color: theme.colors.shadowDark, blurRadius: 4)],
      ),
      alignment: Alignment.centerRight,
      child: Builder(
        builder: (anchor) => PpButton(
          label: tr('Tools'),
          icon: 'import-export',
          onTap: () => _openBelow(anchor, [
            if (_canEdit) MenuEntry(tr('Import'), widget.onImport),
            MenuEntry(tr('Export'), widget.onExport, enabled: !library.isEmpty),
          ]),
        ),
      ),
    );
  }

  // --- Source ---------------------------------------------------------------

  Widget _source(BuildContext context) {
    final theme = PpTheme.of(context);
    final store = _tokens.store;
    final open = widget.onOpenLibrary;
    return Container(
      color: theme.colors.backgroundSecondary,
      margin: const EdgeInsets.only(bottom: Sp.xs),
      padding: const EdgeInsets.only(left: Sp.m),
      height: kControlHeight,
      child: Row(
        children: [
          const SizedBox(width: Sp.xs),
          const PpIcon('tokens'),
          const SizedBox(width: Sp.s),
          Text(tr('Source:'), style: theme.type.bodySmallMuted),
          const SizedBox(width: Sp.s),
          Expanded(
            child: PpTooltip(
              message: _tokens.lock ?? '',
              child: Text(
                store.isOwn
                    ? tr('This file')
                    : store.document.fileName(store.sourceId),
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: store.isOwn
                    ? theme.type.bodySmallMuted.copyWith(
                        fontStyle: FontStyle.italic,
                      )
                    : theme.type.bodySmall,
              ),
            ),
          ),
          if (!widget.controller.isReadOnly)
            Builder(
              builder: (anchor) => PpIconButton(
                icon: 'switch',
                label: tr('Change token source'),
                onTap: () => _changeSource(anchor),
              ),
            ),
          if (!store.isOwn && !store.isMissing && open != null)
            PpIconButton(
              icon: 'open-link',
              label: tr("Open tokens' source"),
              onTap: () => open(store.sourceId),
            ),
        ],
      ),
    );
  }

  /// Files in the same document whose tokens could apply here. Without any,
  /// one has to be added first.
  void _changeSource(BuildContext anchor) {
    final store = _tokens.store;
    final others = [
      for (final id in store.candidates)
        if (id != store.fileId) id,
    ];
    if (others.isEmpty && store.isOwn) return widget.onManage();
    _openBelow(anchor, [
      for (final id in [store.fileId, ...others])
        MenuEntry(
          id == store.fileId ? tr('This file') : store.document.fileName(id),
          () => _tell(id == store.sourceId ? null : _tokens.takeFrom(id)),
          checked: id == store.sourceId,
        ),
      MenuEntry(tr('Manage library'), widget.onManage, gap: true),
    ]);
  }

  // --- Themes ---------------------------------------------------------------

  void _openThemes() => unawaited(showThemes(context, _tokens));

  Widget _themes(BuildContext context, TokenLibrary library) {
    final themes = library.themes;
    return Padding(
      padding: const EdgeInsets.only(left: Sp.m, right: Sp.m),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Padding(
            padding: const EdgeInsets.all(Sp.s),
            child: PpHeadline(tr('Themes')),
          ),
          if (themes.isEmpty)
            _Empty(
              text: tr('There are no themes.'),
              padding: const EdgeInsets.all(Sp.m),
              onCreate: _canEdit ? _openThemes : null,
            )
          else
            Row(
              spacing: Sp.xs,
              children: [
                Expanded(child: _themeChoice(library)),
                if (_canEdit) PpButton(label: tr('Edit'), onTap: _openThemes),
              ],
            ),
        ],
      ),
    );
  }

  Widget _themeChoice(TokenLibrary library) {
    final active = library.activeThemes.toList();
    return PpDrop(
      enabled: !widget.controller.isReadOnly,
      field: (context, drop) {
        final theme = PpTheme.of(context);
        return Semantics(
          button: true,
          expanded: drop.isOpen,
          label: tr('Themes'),
          child: Hover(
            builder: (context, hovered) => GestureDetector(
              behavior: HitTestBehavior.opaque,
              onTap: drop.toggle,
              child: Container(
                height: kControlHeight,
                padding: const EdgeInsets.symmetric(horizontal: Sp.s),
                decoration: BoxDecoration(
                  color: hovered
                      ? theme.colors.backgroundQuaternary
                      : theme.colors.backgroundTertiary,
                  borderRadius: BorderRadius.circular(8),
                ),
                child: Row(
                  children: [
                    Expanded(
                      child: Text(
                        switch (active) {
                          [] => tr('No theme active'),
                          [final theme] when theme.group.isEmpty => theme.name,
                          [final theme] => '${theme.group} / ${theme.name}',
                          _ => tr('{0} active themes', [active.length]),
                        },
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: theme.type.bodySmall,
                      ),
                    ),
                    const PpIcon.small('arrow-down'),
                  ],
                ),
              ),
            ),
          ),
        );
      },
      list: (context, drop) => PpDropBox(
        height: drop.height,
        child: SingleChildScrollView(
          padding: const EdgeInsets.symmetric(horizontal: Sp.xs),
          child: _themeList(library, drop),
        ),
      ),
    );
  }

  Widget _themeList(TokenLibrary library, PpDropState drop) {
    final colors = PpTheme.of(context).colors;
    Widget entry(
      String label,
      VoidCallback onTap, {
      bool inGroup = false,
      bool active = false,
      String? icon,
    }) => Semantics(
      button: true,
      selected: active,
      child: Hover(
        builder: (context, hovered) => GestureDetector(
          behavior: HitTestBehavior.opaque,
          onTap: () {
            drop.close();
            onTap();
          },
          child: Container(
            height: kControlHeight,
            padding: EdgeInsets.only(left: inGroup ? Sp.l : Sp.s, right: Sp.s),
            decoration: BoxDecoration(
              color: hovered ? colors.backgroundQuaternary : null,
              borderRadius: BorderRadius.circular(8),
            ),
            child: Row(
              children: [
                Expanded(
                  child: Text(
                    label,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: PpTheme.of(context).type.bodySmall,
                  ),
                ),
                if (active) PpIcon.small('tick', color: colors.accentPrimary),
                if (icon != null) PpIcon.small(icon),
              ],
            ),
          ),
        ),
      ),
    );

    return Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        for (final group in library.themeGroups) ...[
          if (group.isNotEmpty)
            Padding(
              padding: const EdgeInsets.all(Sp.s),
              child: PpHeadline(group),
            ),
          for (final theme in library.themes)
            if (theme.group == group)
              entry(
                theme.name,
                () => _tokens.edit(
                  tr('Switch theme'),
                  (library) => library.withThemeActive(
                    theme,
                    active: !library.isThemeActive(theme),
                  ),
                ),
                inGroup: true,
                active: library.isThemeActive(theme),
              ),
        ],
        if (_canEdit) ...[
          Container(
            height: 1,
            margin: const EdgeInsets.symmetric(vertical: Sp.xs),
            color: colors.backgroundQuaternary,
          ),
          entry(tr('Edit themes'), _openThemes, icon: 'arrow-right'),
        ],
      ],
    );
  }

  // --- Sets -----------------------------------------------------------------

  void _addSet() {
    if (_tree.currentState case final tree?) return tree.add();
    // The tree only comes with the first name.
    setState(() => _isNaming = true);
    WidgetsBinding.instance.addPostFrameCallback((_) {
      _tree.currentState?.add();
      _isNaming = false;
    });
  }

  Widget _sets(BuildContext context, TokenLibrary library) => Column(
    crossAxisAlignment: CrossAxisAlignment.stretch,
    children: [
      Padding(
        padding: const EdgeInsets.only(left: Sp.l, right: Sp.m),
        child: PpSectionTitle(
          title: tr('Sets'),
          trailing: _canEdit
              ? PpIconButton(
                  icon: 'add',
                  label: tr('Add set'),
                  onTap: _addSet,
                )
              : null,
        ),
      ),
      if (library.isEmpty && !_isNaming && !(_tree.currentState?.isNaming ?? false))
        _Empty(
          text: tr('There are no sets yet.'),
          padding: const EdgeInsets.fromLTRB(Sp.xxl, Sp.m, Sp.m, Sp.m),
          onCreate: _canEdit ? _addSet : null,
        )
      else
        SetTree(
          key: _tree,
          sets: library.setTree,
          active: library.activeSets,
          shown: _set?.name,
          tokens: _canEdit ? _tokens : null,
          onNotice: widget.onNotice,
          onTap: (set) => setState(() => _view.shown = set),
          onToggle: (node, {required active}) => _tokens.edit(
            active ? tr('Turn on set') : tr('Turn off set'),
            (library) =>
                library.withSetsActive(node.sets.toSet(), active: active),
          ),
          onChanged: () => setState(() {}),
        ),
    ],
  );

  // --- Tokens ---------------------------------------------------------------

  Widget _list(BuildContext context, TokenLibrary library) {
    final theme = PpTheme.of(context);
    final set = _set;
    final byType = <TokenType, List<DesignToken>>{};
    for (final token in set?.tokens.values ?? const <DesignToken>[]) {
      if (token.type case final type?) (byType[type] ??= []).add(token);
    }
    // What there is comes first, each by its English name as in the file.
    final types = [...TokenType.values]
      ..sort((a, b) {
        final (first, second) = (byType[a] == null, byType[b] == null);
        if (first != second) return first ? 1 : -1;
        return a.order.compareTo(b.order);
      });
    final usage = _tokens.usage;
    return ListView(
      padding: const EdgeInsets.fromLTRB(Sp.m, 0, Sp.m, Sp.xl),
      children: [
        Padding(
          padding: const EdgeInsets.fromLTRB(Sp.s, Sp.l, Sp.s, Sp.s),
          child: Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            spacing: Sp.xs,
            children: [
              Expanded(
                child: PpHeadline(tr('TOKENS - {0}', [set?.name ?? ''])),
              ),
              if (set != null && !library.activeSets.contains(set.name))
                PpTooltip(
                  message: tr(
                    'This set is not active. Change theme or activate this set '
                    'to see changes in the viewport',
                  ),
                  child: Row(
                    spacing: Sp.xs,
                    children: [
                      const PpIcon('hide'),
                      Text(
                        tr('Inactive'),
                        style: theme.type.bodySmallMuted.copyWith(
                          fontStyle: FontStyle.italic,
                        ),
                      ),
                    ],
                  ),
                ),
            ],
          ),
        ),
        for (final type in types)
          _group(set?.name ?? '', type, byType[type] ?? const [], usage),
      ],
    );
  }

  Widget _group(
    String set,
    TokenType type,
    List<DesignToken> tokens,
    TokenUsage usage,
  ) {
    final key = (set, type);
    final open = tokens.isNotEmpty && _view.open.contains(key);
    return Column(
      key: ValueKey(key),
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        _FoldRow(
          label: type.plural,
          icon: type.icon,
          count: tokens.isEmpty ? null : tokens.length,
          open: tokens.isEmpty ? null : open,
          onTap: () => setState(
            () => open ? _view.open.remove(key) : _view.open.add(key),
          ),
          trailing: _canEdit
              ? PpIconButton(
                  icon: 'add',
                  label: tr('Add token: {0}', [type.plural]),
                  onTap: () => _edit(set, type: type),
                )
              : null,
        ),
        if (open)
          Padding(
            padding: const EdgeInsets.only(left: Sp.s, bottom: Sp.s),
            child: _nodes(set, type, TokenNode.treeOf(tokens), usage),
          ),
      ],
    );
  }

  /// One level of the tree: tokens side by side, every group in a line of its
  /// own below. [above] is a token called like the group it is in.
  Widget _nodes(
    String set,
    TokenType type,
    List<TokenNode> nodes,
    TokenUsage usage, {
    DesignToken? above,
  }) {
    final single = [
      ?above,
      for (final node in nodes)
        if (!node.isGroup) node.token!,
    ];
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      spacing: Sp.xs,
      children: [
        if (single.isNotEmpty)
          Wrap(
            spacing: Sp.xs,
            runSpacing: Sp.xs,
            children: [for (final token in single) _pill(token, usage)],
          ),
        for (final node in nodes)
          if (node.isGroup) _folder(set, type, node, usage),
      ],
    );
  }

  Widget _folder(String set, TokenType type, TokenNode node, TokenUsage usage) {
    final key = (type, node.path);
    final open = !_view.folded.contains(key);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        _FoldRow(
          label: node.name,
          open: open,
          onTap: () => setState(
            () => open ? _view.folded.add(key) : _view.folded.remove(key),
          ),
          onMenu: _canEdit
              ? (at) => _openGroupMenu(set, type, node.path, at)
              : null,
        ),
        if (open)
          Container(
            margin: const EdgeInsets.only(left: Sp.s, bottom: Sp.xs),
            padding: const EdgeInsets.only(left: Sp.s),
            decoration: BoxDecoration(
              border: Border(
                left: BorderSide(
                  color: PpTheme.of(context).colors.backgroundQuaternary,
                  width: 2,
                ),
              ),
            ),
            child: _nodes(set, type, node.children, usage, above: node.token),
          ),
      ],
    );
  }

  void _openGroupMenu(String set, TokenType type, String path, Offset at) {
    void edit({required bool copy}) => unawaited(
      showPpPopover<void>(
        context,
        barrier: const Color(0x99000000),
        builder: (_) => TokenGroupDialog(
          tokens: _tokens,
          set: set,
          type: type,
          path: path,
          copy: copy,
        ),
      ),
    );
    unawaited(
      showPpMenu(context, at, [
        MenuEntry(tr('Rename'), () => edit(copy: false)),
        MenuEntry(tr('Duplicate'), () => edit(copy: true)),
        MenuEntry(
          tr('Delete'),
          () => _tell(_tokens.removeGroup(set, type, path)),
        ),
      ]),
    );
  }

  bool get _isTyping => widget.controller.editingTextId != null;

  Widget _pill(DesignToken token, TokenUsage usage) {
    final now = _tokens.resolved[token.name];
    // If another set is currently active, this value does not count.
    final value = now?.token.set == token.set
        ? now!
        : _previewOf(token.set)[token.name]!;
    return TokenButton(
      token: token,
      value: value,
      usage: usage,
      onTap: () {
        // Numbers can mean too much, those have to be chosen in the menu.
        if (value.error != null ||
            token.type == TokenType.number ||
            widget.controller.isReadOnly ||
            usage.isEmpty) {
          return;
        }
        _tell(
          _isTyping
              ? tr(
                  "Tokens can't be applied while editing text. Select the text "
                  'layer instead.',
                )
              : _tokens.toggle(token),
        );
      },
      onMenu: (at) {
        if (widget.controller.isReadOnly) return;
        unawaited(
          showPpMenu(
            context,
            at,
            TokenMenu(
              _tokens,
              token,
              onNotice: widget.onNotice,
              canApply: value.error == null && !_isTyping,
              onEdit: _canEdit ? () => _edit(token.set, token: token) : null,
            ).entries,
          ),
        );
      },
    );
  }

  void _edit(String set, {TokenType? type, DesignToken? token}) {
    // The first token creates its set.
    final name = set.isEmpty ? 'Global' : set;
    unawaited(
      showPpPopover<void>(
        context,
        barrier: const Color(0x99000000),
        builder: (_) => TokenDialog(
          controller: widget.controller,
          set: name,
          type: type,
          token: token,
          onSaved: (type) => setState(() => _view.open.add((name, type))),
        ),
      ),
    );
  }

  void _openBelow(BuildContext anchor, List<MenuEntry> entries) {
    final box = anchor.findRenderObject()! as RenderBox;
    unawaited(
      showPpMenu(
        context,
        box.localToGlobal(Offset(0, box.size.height)),
        entries,
      ),
    );
  }
}

/// Says that there is nothing yet, with a link to create it.
class _Empty extends StatelessWidget {
  const _Empty({required this.text, required this.padding, this.onCreate});

  final String text;
  final EdgeInsets padding;
  final VoidCallback? onCreate;

  @override
  Widget build(BuildContext context) {
    final theme = PpTheme.of(context);
    return Padding(
      padding: padding,
      child: Wrap(
        spacing: Sp.xs,
        children: [
          Text(text, style: theme.type.bodySmallMuted),
          if (onCreate case final onCreate?)
            Hover(
              builder: (context, _) => GestureDetector(
                behavior: HitTestBehavior.opaque,
                onTap: onCreate,
                child: Text(
                  tr('Create one.'),
                  style: theme.type.bodySmall.copyWith(
                    color: theme.colors.accentPrimary,
                  ),
                ),
              ),
            ),
        ],
      ),
    );
  }
}

/// Heading of a kind or a group of tokens, `layer_button.cljs` in Penpot.
class _FoldRow extends StatelessWidget {
  const _FoldRow({
    required this.label,
    required this.open,
    required this.onTap,
    this.icon,
    this.count,
    this.onMenu,
    this.trailing,
  });

  final String label;

  /// `null` if there is nothing in it.
  final bool? open;
  final VoidCallback onTap;
  final String? icon;
  final int? count;
  final ValueChanged<Offset>? onMenu;
  final Widget? trailing;

  @override
  Widget build(BuildContext context) {
    final theme = PpTheme.of(context);
    final open = this.open;
    return SizedBox(
      height: kControlHeight,
      child: Row(
        children: [
          Expanded(
            child: Semantics(
              button: open != null,
              expanded: open,
              child: Hover(
                cursor: open == null
                    ? SystemMouseCursors.basic
                    : SystemMouseCursors.click,
                builder: (context, _) => GestureDetector(
                  behavior: HitTestBehavior.opaque,
                  onTap: open == null ? null : onTap,
                  onSecondaryTapUp: onMenu == null
                      ? null
                      : (details) => onMenu!(details.globalPosition),
                  onLongPressStart: onMenu == null
                      ? null
                      : (details) => onMenu!(details.globalPosition),
                  child: Row(
                    spacing: Sp.xs,
                    children: [
                      if (open != null)
                        PpIcon(open ? 'arrow-down' : 'arrow-right'),
                      if (icon case final icon?) PpIcon(icon),
                      Flexible(
                        child: Text(
                          label,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: open ?? false
                              ? theme.type.bodySmall
                              : theme.type.bodySmallMuted,
                        ),
                      ),
                      if (count case final count?)
                        Container(
                          padding: const EdgeInsets.all(Sp.xs),
                          decoration: BoxDecoration(
                            color: theme.colors.backgroundTertiary,
                            borderRadius: BorderRadius.circular(6),
                          ),
                          child: Text(
                            '$count',
                            style: theme.type.bodySmallMuted.copyWith(
                              height: 1,
                            ),
                          ),
                        ),
                    ],
                  ),
                ),
              ),
            ),
          ),
          ?trailing,
        ],
      ),
    );
  }
}
