import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/foundation.dart';
import 'package:flutter/widgets.dart';

import '../editor/editor_controller.dart';
import '../editor/layer_search.dart';
import '../format/json_utils.dart';
import '../l10n/l10n.dart';
import '../model/document.dart';
import '../model/shape.dart';
import '../platform/held_keys.dart';
import 'canvas_menu.dart';
import 'controls.dart';
import 'dialogs.dart';
import 'theme.dart';

/// Height of a layer, with a 2 pixel margin at the top and bottom for the drop
/// target.
const double _rowHeight = kControlHeight + 4;

/// Tab “Layers”: the pages at the top, the tree of the open page below.
class LayersTab extends StatefulWidget {
  const LayersTab({
    super.key,
    required this.controller,
    required this.search,
    required this.onNotice,
    this.onMenu,
    this.onZoom,
  });

  final EditorController controller;
  final LayerSearch search;
  final ValueChanged<String> onNotice;

  /// Shows the selection as large as possible.
  final VoidCallback? onZoom;

  /// Opens the menu for the selection at this position of the window.
  final ValueChanged<Offset>? onMenu;

  @override
  State<LayersTab> createState() => _LayersTabState();
}

class _LayersTabState extends State<LayersTab> {
  static const double _minPages = 72;
  static const double _maxPages = 440;

  bool _pagesOpen = true;
  double _pagesHeight = 200;

  static const String _slot = 'Pages';

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final saved = PageStorage.maybeOf(
      context,
    )?.readState(context, identifier: _slot);
    if (saved is (bool, double)) {
      _pagesOpen = saved.$1;
      _pagesHeight = saved.$2;
    }
  }

  void _setPages({bool? open, double? height}) {
    setState(() {
      _pagesOpen = open ?? _pagesOpen;
      _pagesHeight = (height ?? _pagesHeight).clamp(_minPages, _maxPages);
    });
    PageStorage.maybeOf(
      context,
    )?.writeState(context, (_pagesOpen, _pagesHeight), identifier: _slot);
  }

  @override
  Widget build(BuildContext context) => LayoutBuilder(
    builder: (context, constraints) => Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Padding(
          padding: const EdgeInsets.fromLTRB(Sp.s, Sp.m, Sp.m, Sp.xs),
          child: PpSectionTitle(
            title: tr('Pages'),
            open: _pagesOpen,
            onToggle: () => _setPages(open: !_pagesOpen),
            trailing: widget.controller.isReadOnly
                // Who may never change anything knows it.
                ? widget.controller.mayEdit
                      ? PpBadge(tr('View only'))
                      : null
                : PpIconButton(
                    icon: 'add',
                    label: tr('Add page'),
                    onTap: widget.controller.addPage,
                  ),
          ),
        ),
        if (_pagesOpen)
          SizedBox(
            // In low windows there is still room for the layers.
            height: math.max(
              0,
              math.min(_pagesHeight, constraints.maxHeight / 2) -
                  kControlHeight -
                  Sp.l,
            ),
            child: PagesList(
              controller: widget.controller,
              onNotice: widget.onNotice,
            ),
          ),
        MouseRegion(
          cursor: SystemMouseCursors.resizeUpDown,
          child: GestureDetector(
            behavior: HitTestBehavior.opaque,
            onVerticalDragUpdate: _pagesOpen
                ? (details) =>
                      _setPages(height: _pagesHeight + details.delta.dy)
                : null,
            child: Container(
              height: 6,
              alignment: Alignment.bottomCenter,
              child: Container(
                height: 2,
                color: PpTheme.of(context).colors.backgroundQuaternary,
              ),
            ),
          ),
        ),
        if (widget.controller.focus.isActive)
          _FocusBar(controller: widget.controller),
        if (widget.search.isOpen || !widget.controller.focus.isActive)
          Padding(
            padding: EdgeInsets.fromLTRB(
              widget.search.isOpen ? Sp.m : 18,
              6,
              Sp.m,
              Sp.s,
            ),
            child: widget.search.isOpen ? _searchBar(context) : _title(),
          ),
        Expanded(
          child: LayersList(
            controller: widget.controller,
            onNotice: widget.onNotice,
            search: widget.search,
            onMenu: widget.onMenu,
            onZoom: widget.onZoom,
          ),
        ),
      ],
    ),
  );

  Widget _title() => PpSectionTitle(
    title: widget.controller.page?.name ?? '',
    trailing: PpIconButton(
      icon: 'search',
      label: tr('Search'),
      onTap: () => widget.search.toggle(replaces: false),
    ),
  );

  Widget _searchBar(BuildContext context) {
    final search = widget.search;
    final type = PpTheme.of(context).type;
    final count = search.results.length;
    final any = search.canReplace;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      spacing: Sp.xs,
      children: [
        Row(
          spacing: Sp.xs,
          children: [
            Expanded(
              child: PpFilterField(
                label: tr('Filter'),
                active: search.kinds.isNotEmpty,
                onFilter: _openFilter,
                field: PpTextField(
                  key: ValueKey(search.openings),
                  value: search.query,
                  autofocus: true,
                  hint: tr('Find'),
                  radius: PpFilterField.fieldRadius,
                  onSubmitted: (_) {},
                  onChanged: (text) => search.query = text,
                  onEnter: search.step,
                  onEscape: search.close,
                ),
              ),
            ),
            PpIconButton(
              icon: 'menu',
              label: tr('Find and replace'),
              active: search.replaces,
              onTap: search.toggleReplace,
            ),
            PpIconButton(
              icon: 'close',
              label: tr('Close search'),
              onTap: () {
                PpTextField.commitActive();
                search.close();
              },
            ),
          ],
        ),
        if (search.replaces)
          Row(
            spacing: Sp.xs,
            children: [
              Expanded(
                child: PpTextField(
                  value: search.replacement,
                  hint: tr('Replace with…'),
                  onSubmitted: (_) {},
                  onChanged: (text) => search.replacement = text,
                  onEnter: search.replaceOne,
                  onEscape: search.close,
                ),
              ),
              if (search.query.isNotEmpty)
                Text(
                  !any
                      ? tr('No matches')
                      : switch (search.position) {
                          null when count == 1 => tr('1 match'),
                          null => tr('{0} matches', [count]),
                          final at => '${at + 1} / $count',
                        },
                  style: type.bodySmallMuted,
                ),
              if (any) ...[
                PpIconButton(
                  icon: 'arrow-down',
                  quarterTurns: 2,
                  label: tr('Previous match'),
                  width: Sp.xxl,
                  onTap: () => search.step(-1),
                ),
                PpIconButton(
                  icon: 'arrow-down',
                  label: tr('Next match'),
                  width: Sp.xxl,
                  onTap: search.step,
                ),
              ],
            ],
          ),
        SizedBox(
          height: kControlHeight,
          child: Row(
            spacing: Sp.l,
            children: [
              for (final scope in SearchScope.values)
                Flexible(
                  child: PpRadio(
                    label: scope.label,
                    selected: scope == search.scope,
                    onTap: () => search.scope = scope,
                  ),
                ),
            ],
          ),
        ),
        if (search.replaces)
          Row(
            spacing: Sp.xs,
            children: [
              Expanded(
                child: PpButton(
                  label: tr('Replace'),
                  onTap: any ? search.replaceOne : null,
                ),
              ),
              Expanded(
                child: PpButton(
                  label: tr('Replace all'),
                  onTap: any ? _replaceAll : null,
                ),
              ),
            ],
          ),
        if (search.kinds.isNotEmpty)
          Wrap(
            spacing: Sp.xs,
            runSpacing: Sp.xs,
            children: [
              for (final kind in LayerKind.values)
                if (search.kinds.contains(kind))
                  _FilterTag(kind, onTap: () => search.removeKind(kind)),
            ],
          ),
      ],
    );
  }

  void _openFilter(BuildContext anchor) {
    PpTextField.commitActive();
    final box = anchor.findRenderObject()! as RenderBox;
    final search = widget.search;
    unawaited(
      showPpMenu(
        context,
        box.localToGlobal(Offset(0, box.size.height + Sp.xs)),
        [
          for (final kind in LayerKind.values)
            MenuEntry(
              kind.label,
              () => search.addKind(kind),
              icon: kind.icon,
              checked: search.kinds.contains(kind),
            ),
        ],
      ),
    );
  }

  void _replaceAll() {
    final count = widget.search.replaceAll();
    widget.onNotice(
      count == 1
          ? tr('Replaced in one layer.')
          : tr('Replaced in {0} layers.', [count]),
    );
  }
}

/// A kind of layers that the search is limited to. A click removes it.
class _FilterTag extends StatelessWidget {
  const _FilterTag(this.kind, {required this.onTap});

  final LayerKind kind;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final PpTheme(:colors, :type) = PpTheme.of(context);
    return Semantics(
      container: true,
      button: true,
      label: tr('Remove filter: {0}', [kind.label]),
      excludeSemantics: true,
      child: Hover(
        builder: (context, hovered) => GestureDetector(
          behavior: HitTestBehavior.opaque,
          onTap: onTap,
          child: Container(
            height: Sp.xxl,
            padding: const EdgeInsets.symmetric(horizontal: 6),
            decoration: BoxDecoration(
              color: colors.backgroundTertiary,
              borderRadius: BorderRadius.circular(6),
            ),
            child: Row(
              mainAxisSize: MainAxisSize.min,
              spacing: 6,
              children: [
                PpIcon.small(kind.icon, color: colors.foregroundPrimary),
                Text(kind.label, style: type.bodySmall),
                PpIcon.small(
                  'close-small',
                  color: hovered
                      ? colors.accentPrimary
                      : colors.foregroundPrimary,
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

/// Header of the layer list in focus mode: what it is about and the way back.
class _FocusBar extends StatelessWidget {
  const _FocusBar({required this.controller});

  final EditorController controller;

  @override
  Widget build(BuildContext context) {
    final PpTheme(:colors, :type) = PpTheme.of(context);
    final ids = controller.focus.ids;
    final only = ids.length == 1 ? controller.page![ids.single] : null;
    return Semantics(
      button: true,
      label: tr('Focus off'),
      child: Hover(
        builder: (context, hovered) => GestureDetector(
          behavior: HitTestBehavior.opaque,
          onTap: controller.focus.toggle,
          child: Container(
            height: kControlHeight,
            margin: const EdgeInsets.only(top: 6, bottom: Sp.s),
            padding: const EdgeInsets.only(left: Sp.s, right: Sp.m),
            child: Row(
              spacing: Sp.xs,
              children: [
                PpIcon(
                  'arrow-left',
                  color: hovered ? colors.accentPrimary : null,
                ),
                Expanded(
                  child: Text(
                    only == null ? tr('Layers') : _nameOf(only),
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: type.bodySmallMuted,
                  ),
                ),
                PpBadge(tr('Focus mode')),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

class PagesList extends StatefulWidget {
  const PagesList({
    super.key,
    required this.controller,
    required this.onNotice,
  });

  final EditorController controller;
  final ValueChanged<String> onNotice;

  @override
  State<PagesList> createState() => _PagesListState();
}

class _PagesListState extends State<PagesList> {
  /// Page whose name is being changed.
  String? _renaming;

  /// Several chosen pages. Empty as long as it is only about the open one.
  Set<String> _chosen = {};

  /// From here on, Shift selects everything up to the clicked page.
  String? _anchor;

  /// Keys when pressing down. By the time a double click is ruled out, they are
  /// often released again.
  ({bool range, bool adds}) _keys = (range: false, adds: false);

  EditorController get _controller => widget.controller;
  List<PenpotPage> get _pages => _controller.document?.pages ?? const [];

  /// Empty page “---”, a line for structuring in Penpot.
  static bool _isDivider(PenpotPage page) =>
      page.name.trim() == '---' && page.root.children.isEmpty;

  void _onPointerDown(PointerDownEvent _) {
    final keyboard = HeldKeys.instance;
    _keys = (
      range: keyboard.isShiftPressed,
      adds: keyboard.isCommandPressed,
    );
  }

  void _onTap(int index) {
    final page = _pages[index];
    final current = _controller.page?.id ?? page.id;
    if (_isDivider(page)) return;
    if (_keys.range) {
      final from = _pages.indexWhere((p) => p.id == (_anchor ?? current));
      if (from < 0) return;
      final (first, last) = from < index ? (from, index) : (index, from);
      setState(
        () => _chosen = {
          for (final page in _pages.sublist(first, last + 1)) page.id,
        },
      );
    } else if (_keys.adds) {
      final next = _chosen.isEmpty ? {current} : {..._chosen};
      if (!next.remove(page.id)) next.add(page.id);
      setState(() {
        _chosen = next;
        _anchor = page.id;
      });
    } else {
      setState(() {
        _chosen = {};
        _anchor = page.id;
      });
      _controller.selectPage(index);
    }
  }

  void _openMenu(BuildContext context, int index, Offset at) {
    if (_controller.isReadOnly) return;
    final page = _pages[index];
    if (_chosen.length > 1 && _chosen.contains(page.id)) {
      unawaited(
        showPpMenu(context, at, [MenuEntry(tr('Delete pages'), _deleteChosen)]),
      );
      return;
    }
    unawaited(
      showPpMenu(context, at, [
        // The last page has to stay.
        if (_pages.length > 1)
          MenuEntry(tr('Delete'), () => _delete(page.id)),
        MenuEntry(tr('Rename'), () => setState(() => _renaming = page.id)),
        MenuEntry(tr('Duplicate'), () => _controller.duplicatePage(index)),
        // With the mouse, dragging does this.
        if (isTouchDevice && _controller.canMovePage(index, index - 1))
          MenuEntry(
            tr('Move up'),
            () => _controller.movePage(index, index - 1),
          ),
        if (isTouchDevice && _controller.canMovePage(index, index + 1))
          MenuEntry(
            tr('Move down'),
            () => _controller.movePage(index, index + 1),
          ),
      ]),
    );
  }

  Future<void> _deleteChosen() async {
    final agreed = await askToDelete(
      context,
      title: tr('Delete pages'),
      text:
          tr(
            'Are you sure you want to delete the {0} selected pages?',
            [_chosen.length],
          ),
    );
    if (!agreed || !mounted) return;
    _controller.deletePages({
      for (final page in _pages)
        if (_chosen.contains(page.id)) page,
    });
    setState(() => _chosen = {});
  }

  Future<void> _delete(String id) async {
    final agreed = await askToDelete(
      context,
      title: tr('Delete page'),
      text: tr('Are you sure you want to delete this page?'),
    );
    final index = _pages.indexWhere((page) => page.id == id);
    if (!agreed || index < 0) return;
    final notice = _controller.deletePage(index);
    if (notice != null) widget.onNotice(notice);
  }

  @override
  Widget build(BuildContext context) {
    final pages = _pages;
    _chosen.retainAll({for (final page in pages) page.id});
    return ReorderableList(
      itemCount: pages.length,
      itemExtent: kControlHeight,
      onReorderItem: _controller.movePage,
      proxyDecorator: (child, _, _) => Opacity(opacity: 0.8, child: child),
      itemBuilder: (context, index) => ReorderableDragStartListener(
        key: ValueKey((pages[index].fileId, pages[index].id)),
        index: index,
        // On tablets, the finger scrolls the list.
        enabled:
            !isTouchDevice &&
            !_controller.isReadOnly &&
            _renaming == null &&
            pages.length > 1,
        child: _item(context, index),
      ),
    );
  }

  Widget _item(BuildContext context, int index) {
    final PpTheme(:colors, :type) = PpTheme.of(context);
    final document = _controller.document!;
    final page = document.pages[index];
    if (page.id == _renaming) {
      return Padding(
        padding: const EdgeInsets.symmetric(horizontal: Sp.s),
        child: PpTextField(
          value: page.name,
          autofocus: true,
          // A line without a name disappears completely, as in Penpot.
          onSubmitted: (name) => name.trim().isEmpty && _isDivider(page)
              ? _controller.deletePages({page})
              : _controller.renamePage(index, name),
          onDone: () => setState(() => _renaming = null),
        ),
      );
    }
    final isDivider = _isDivider(page);
    final isActive = _chosen.isEmpty
        ? index == _controller.pageIndex
        : _chosen.contains(page.id);
    final canEdit = !_controller.isReadOnly;
    return Hover(
      builder: (context, hovered) {
        final color = isActive || hovered ? colors.accentPrimary : null;
        return Listener(
          onPointerDown: _onPointerDown,
          child: GestureDetector(
            behavior: HitTestBehavior.opaque,
            onTap: () => _onTap(index),
            onDoubleTap: canEdit && (isDivider || index == _controller.pageIndex)
                ? () => setState(() => _renaming = page.id)
                : null,
            onSecondaryTapUp: (details) =>
                _openMenu(context, index, details.globalPosition),
            onLongPressStart: (details) =>
                _openMenu(context, index, details.globalPosition),
            child: isDivider
                ? Center(
                    child: Container(
                      height: 1,
                      margin: const EdgeInsets.symmetric(horizontal: Sp.s),
                      color: colors.backgroundQuaternary,
                    ),
                  )
                : Container(
                    color: hovered
                        ? colors.backgroundSecondary
                        : isActive
                        ? colors.backgroundQuaternary
                        : null,
                    padding: const EdgeInsets.only(left: Sp.s, right: Sp.xs),
                    child: Row(
                      children: [
                        PpIcon.small('document', color: color),
                        const SizedBox(width: Sp.xs + Sp.xxs),
                        Expanded(
                          child: Text(
                            // Pages of libraries that came along are below.
                            page.fileId == document.mainFileId
                                ? page.name
                                : '${document.fileName(page.fileId)} / '
                                      '${page.name}',
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: type.bodySmallMuted.copyWith(color: color),
                          ),
                        ),
                        if (hovered && canEdit && document.pages.length > 1)
                          PpIconButton(
                            icon: 'delete',
                            label: tr('Delete page'),
                            small: true,
                            width: Sp.xxl,
                            onTap: () => _delete(page.id),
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

/// Icon for the type of a shape, as in Penpot's layer list.
String layerIcon(Shape shape) {
  if (LayerSearch.isVariant(shape)) return 'variant';
  if (shape.isComponentRoot) {
    return shape.isMainComponent ? 'component' : 'component-copy';
  }
  return switch (shape.type) {
    ShapeType.frame =>
      shape.isVariantContainer
          ? 'component'
          : shape.isGrid
          ? 'flex-grid'
          : !shape.hasLayout
          ? 'board'
          : '${shape.json['layoutFlexDir']}'.startsWith('column')
          ? 'flex-horizontal'
          : 'flex-vertical',
    ShapeType.group => shape.isMaskedGroup ? 'mask' : 'group',
    ShapeType.boolean => switch (shape.json['boolType']) {
      'difference' => 'boolean-difference',
      'intersection' => 'boolean-intersection',
      'exclude' => 'boolean-exclude',
      _ => 'boolean-union',
    },
    ShapeType.path => 'path',
    ShapeType.text => 'text',
    ShapeType.circle => 'ellipse',
    ShapeType.svgRaw => 'svg',
    ShapeType.image => 'img',
    ShapeType.rect =>
      shape.fills.any((f) => f.image != null) ? 'img' : 'rectangle',
  };
}

/// Variants all have the name of their set, so their values count here.
String _nameOf(Shape shape) => LayerSearch.isVariant(shape)
    ? shape.json['variantError'] as String? ??
          shape.json['variantName'] as String? ??
          ''
    : shape.name;

class _Row {
  const _Row(
    this.shape,
    this.depth, {
    this.parentSelected = false,
    this.inComponent = false,
    this.isMask = false,
    this.showsChildren = true,
  });

  final Shape shape;
  final int depth;
  final bool parentSelected;

  /// Belongs to a component or copy, as a child too.
  final bool inComponent;
  final bool isMask;

  /// When searching, every layer stands on its own.
  final bool showsChildren;
}

/// Marks the dragging of a layer. What moves is in the selection.
class _LayerDrag {
  const _LayerDrag();
}

enum _Side { above, inside, below }

typedef _Drop = ({String rowId, _Side side, String parentId, int index});

/// Layer tree. Only expanded nodes get into the flat list, only visible rows
/// get built.
///
/// The drop target results from the height of the pointer in the list. Single
/// targets per row would be outdated when scrolling automatically.
class LayersList extends StatefulWidget {
  const LayersList({
    super.key,
    required this.controller,
    required this.onNotice,
    required this.search,
    this.onMenu,
    this.onZoom,
  });

  final EditorController controller;
  final VoidCallback? onZoom;

  /// Gets the reason if something cannot be moved there.
  final ValueChanged<String> onNotice;

  /// Opens the menu for the selection at this position of the window.
  final ValueChanged<Offset>? onMenu;

  /// If it is on, only the matches are here, without a tree.
  final LayerSearch search;

  @override
  State<LayersList> createState() => _LayersListState();
}

class _LayersListState extends State<LayersList> {
  final ScrollController _scroll = ScrollController();
  EdgeDraggingAutoScroller? _autoScroller;
  Offset _pointer = Offset.zero;
  bool _dragging = false;
  _Drop? _drop;

  EditorController get _controller => widget.controller;

  @override
  void dispose() {
    _autoScroller?.stopAutoScroll();
    _scroll.dispose();
    super.dispose();
  }

  List<_Row> _flatten(PenpotPage page) {
    final rows = <_Row>[];
    if (widget.search.isActive) {
      return [
        for (final shape in widget.search.results)
          _Row(
            shape,
            0,
            inComponent:
                _startsComponent(shape) ||
                page.ancestorsOf(shape.id).any(_startsComponent),
            showsChildren: false,
          ),
      ];
    }
    void visit(
      Shape parent,
      int depth, {
      required bool parentSelected,
      required bool inComponent,
    }) {
      // Penpot shows the topmost layer first.
      for (final id in parent.children.reversed) {
        final shape = page[id];
        if (shape == null) continue;
        final isMask = parent.isMaskedGroup && id == parent.children.first;
        final belongs = inComponent || _startsComponent(shape);
        rows.add(
          _Row(
            shape,
            depth,
            parentSelected: parentSelected,
            inComponent: belongs,
            isMask: isMask,
          ),
        );
        if (shape.children.isNotEmpty && _controller.isExpanded(id)) {
          visit(
            shape,
            depth + 1,
            parentSelected:
                parentSelected || _controller.selection.contains(id),
            inComponent: belongs,
          );
        }
      }
    }

    visit(page.root, 0, parentSelected: false, inComponent: false);
    return rows;
  }

  /// Match that was last brought into view.
  String? _followed;

  /// Keeps the selected match of the search in view.
  void _follow(List<_Row> rows) {
    final at = widget.search.isActive ? widget.search.position : null;
    final id = at == null ? null : rows[at].shape.id;
    if (id == _followed) return;
    _followed = id;
    if (at == null) return;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted || !_scroll.hasClients) return;
      final position = _scroll.position;
      final top = at * _rowHeight;
      final bottom = top + _rowHeight - position.viewportDimension;
      if (position.pixels > top) {
        position.jumpTo(top);
      } else if (position.pixels < bottom) {
        position.jumpTo(bottom);
      }
    });
  }

  static bool _startsComponent(Shape shape) =>
      shape.isComponentRoot || shape.isVariantContainer;

  // --- Drag and drop ------------------------------------------------------

  void _onMove(DragTargetDetails<_LayerDrag> details) {
    _dragging = true;
    _pointer = details.offset;
    _updateDrop();
    final scrollable = _scroll.position.context;
    if (scrollable is! ScrollableState) return;
    if (!identical(_autoScroller?.scrollable, scrollable)) {
      _autoScroller = EdgeDraggingAutoScroller(
        scrollable,
        velocityScalar: 30,
        onScrollViewScrolled: _onAutoScrolled,
      );
    }
    _scrollAtEdge();
  }

  void _scrollAtEdge() => _autoScroller?.startAutoScrollIfNecessary(
    Rect.fromCenter(center: _pointer, width: 1, height: kControlHeight),
  );

  void _onAutoScrolled() {
    if (!mounted || !_dragging) return;
    _updateDrop();
    _scrollAtEdge();
  }

  void _updateDrop() {
    final next = _dropAt(_pointer);
    if (next != _drop) setState(() => _drop = next);
  }

  void _endDrag() {
    _dragging = false;
    _autoScroller?.stopAutoScroll();
    if (_drop != null) setState(() => _drop = null);
  }

  void _onAccept(DragTargetDetails<_LayerDrag> details) {
    final drop = _dropAt(details.offset);
    _endDrag();
    if (drop == null) return;
    final notice = _controller.relocateSelection(drop.parentId, drop.index);
    if (notice != null) widget.onNotice(notice);
  }

  /// The positions correspond to `on-drop` in Penpot's `layer_item.cljs`.
  _Drop? _dropAt(Offset global) {
    final page = _controller.page;
    final list = context.findRenderObject();
    if (page == null || list is! RenderBox || widget.search.isActive) {
      return null;
    }
    final rows = _flatten(_controller.shownPage!);
    if (rows.isEmpty) return null;

    final position =
        (list.globalToLocal(global).dy + _scroll.offset) / _rowHeight;
    final index = position.floor();
    final _Drop drop;
    if (index >= rows.length && _controller.focus.isActive) {
      return null;
    } else if (index >= rows.length) {
      // Below the last row: to the very back of the page.
      drop = (
        rowId: rows.last.shape.id,
        side: _Side.below,
        parentId: kRootId,
        index: 0,
      );
    } else {
      final shape = rows[index < 0 ? 0 : index].shape;
      final fraction = index < 0 ? 0.0 : position - index;
      final accepts = shape.isContainer;
      final side = accepts && fraction > 0.25 && fraction < 0.75
          ? _Side.inside
          : (fraction < 0.5 ? _Side.above : _Side.below);
      final at = page[shape.parentId]!.children.indexOf(shape.id);
      final opened =
          shape.children.isNotEmpty && _controller.isExpanded(shape.id);
      drop = switch (side) {
        _Side.inside => (
          rowId: shape.id,
          side: side,
          parentId: shape.id,
          index: 0,
        ),
        _Side.above => (
          rowId: shape.id,
          side: side,
          parentId: shape.parentId,
          index: at + 1,
        ),
        // The first row of an open group begins below it.
        _Side.below when opened => (
          rowId: shape.id,
          side: side,
          parentId: shape.id,
          index: shape.children.length,
        ),
        _Side.below => (
          rowId: shape.id,
          side: side,
          parentId: shape.parentId,
          index: at,
        ),
      };
    }
    return _controller.canRelocateTo(drop.parentId) ? drop : null;
  }

  @override
  Widget build(BuildContext context) {
    final page = _controller.shownPage;
    if (page == null) return const SizedBox.shrink();
    final rows = _flatten(page);
    _follow(rows);
    return DragTarget<_LayerDrag>(
      onMove: _onMove,
      onLeave: (_) => _endDrag(),
      onAcceptWithDetails: _onAccept,
      builder: (context, _, _) => ListView.builder(
        controller: _scroll,
        itemCount: rows.length,
        itemExtent: _rowHeight,
        itemBuilder: (context, index) => _LayerRow(
          key: ValueKey(rows[index].shape.id),
          row: rows[index],
          controller: _controller,
          onMenu: widget.onMenu,
          onZoom: widget.onZoom,
          drop: _drop?.rowId == rows[index].shape.id ? _drop?.side : null,
        ),
      ),
    );
  }
}

class _LayerRow extends StatefulWidget {
  const _LayerRow({
    super.key,
    required this.row,
    required this.controller,
    this.onMenu,
    this.onZoom,
    required this.drop,
  });

  final _Row row;
  final EditorController controller;
  final ValueChanged<Offset>? onMenu;

  /// Double click on the icon.
  final VoidCallback? onZoom;

  /// Where something would currently be dropped here.
  final _Side? drop;

  @override
  State<_LayerRow> createState() => _LayerRowState();
}

class _LayerRowState extends State<_LayerRow> {
  static const Duration _doubleTap = Duration(milliseconds: 350);

  bool _renaming = false;
  DateTime? _lastTap;

  /// By double click or from the menu.
  bool get _isRenaming =>
      _renaming || widget.controller.renaming == widget.row.shape.id;

  /// Detect a double tap ourselves: with `onDoubleTap`, every selection would
  /// only take effect after its waiting time.
  void _onTap({bool onIcon = false}) {
    final now = DateTime.now();
    final last = _lastTap;
    _lastTap = now;
    if (last != null && now.difference(last) < _doubleTap) {
      if (onIcon) return widget.onZoom?.call();
      if (!widget.controller.isReadOnly) {
        return setState(() => _renaming = true);
      }
    }
    final keyboard = HeldKeys.instance;
    widget.controller.select(
      [widget.row.shape.id],
      toggle:
          keyboard.isShiftPressed ||
          keyboard.isCommandPressed,
    );
  }

  void _openMenu(TapUpDetails details) {
    PpTextField.commitActive();
    _onDragStarted();
    widget.onMenu!(details.globalPosition);
  }

  /// Drags the selection. If this row was not part of it, it becomes the
  /// selection.
  void _onDragStarted() {
    final id = widget.row.shape.id;
    if (!widget.controller.selection.contains(id)) {
      widget.controller.select([id]);
    }
  }

  /// On tablets only after a long press, otherwise one could not scroll.
  Widget _draggable({required Widget child}) {
    if (_isRenaming || widget.controller.isReadOnly) return child;
    final feedback = _DragLabel(controller: widget.controller, name: _name);
    final touch =
        defaultTargetPlatform == TargetPlatform.iOS ||
        defaultTargetPlatform == TargetPlatform.android;
    return touch
        ? LongPressDraggable<_LayerDrag>(
            data: const _LayerDrag(),
            dragAnchorStrategy: pointerDragAnchorStrategy,
            onDragStarted: _onDragStarted,
            feedback: feedback,
            child: child,
          )
        : Draggable<_LayerDrag>(
            data: const _LayerDrag(),
            dragAnchorStrategy: pointerDragAnchorStrategy,
            onDragStarted: _onDragStarted,
            feedback: feedback,
            child: child,
          );
  }

  BoxDecoration? _dropMark(Color color) {
    final line = BorderSide(color: color, width: 2);
    return switch (widget.drop) {
      null => null,
      _Side.above => BoxDecoration(border: Border(top: line)),
      _Side.below => BoxDecoration(border: Border(bottom: line)),
      _Side.inside => BoxDecoration(border: Border.fromBorderSide(line)),
    };
  }

  String get _name => _nameOf(widget.row.shape);

  String get _icon {
    final shape = widget.row.shape;
    if (widget.row.isMask) return 'mask';
    return layerIcon(shape);
  }

  @override
  Widget build(BuildContext context) {
    final controller = widget.controller;
    final shape = widget.row.shape;
    final theme = PpTheme.of(context);
    final colors = theme.colors;
    final selected = controller.selection.contains(shape.id);
    final expandable = shape.children.isNotEmpty && widget.row.showsChildren;

    final row = Hover(
      builder: (context, hovered) {
        final foreground = selected || hovered
            ? colors.accentPrimary
            : widget.row.inComponent
            ? colors.accentSecondary
            : colors.foregroundSecondary;
        final background = selected
            ? colors.backgroundQuaternary
            : hovered
            ? colors.backgroundSecondary
            : widget.row.parentSelected
            ? colors.backgroundTertiary
            : colors.backgroundPrimary;
        return GestureDetector(
          behavior: HitTestBehavior.opaque,
          onTap: _onTap,
          onSecondaryTapUp: controller.isReadOnly || widget.onMenu == null
              ? null
              : _openMenu,
          child: Container(
            color: background,
            foregroundDecoration: _dropMark(colors.accentPrimary),
            padding: EdgeInsets.only(
              left: Sp.xxs + widget.row.depth * Sp.xxl,
              right: Sp.xxs,
            ),
            child: Row(
              children: [
                GestureDetector(
                  behavior: HitTestBehavior.opaque,
                  onTap: expandable
                      ? () => controller.toggleExpanded(shape.id)
                      : null,
                  child: SizedBox(
                    width: Sp.xxl,
                    height: _rowHeight,
                    child: expandable
                        ? Padding(
                            padding: const EdgeInsets.only(left: Sp.xs),
                            child: PpIcon.small(
                              controller.isExpanded(shape.id)
                                  ? 'arrow-down'
                                  : 'arrow-right',
                              color: foreground,
                            ),
                          )
                        : null,
                  ),
                ),
                Opacity(
                  opacity: shape.hidden && !hovered ? 0.7 : 1,
                  child: GestureDetector(
                    behavior: HitTestBehavior.opaque,
                    onTap: () => _onTap(onIcon: true),
                    child: SizedBox(
                      width: Sp.xxl,
                      height: _rowHeight,
                      child: Stack(
                        alignment: const Alignment(0.5, 0),
                        children: [
                          // Placed freely in the layout of its board.
                          if (shape.isAbsolute)
                            Container(
                              width: 12,
                              height: 12,
                              decoration: BoxDecoration(
                                color: foreground.withValues(alpha: 0.4),
                                borderRadius: BorderRadius.circular(2),
                              ),
                            ),
                          PpIcon.small(_icon, color: foreground),
                        ],
                      ),
                    ),
                  ),
                ),
                const SizedBox(width: Sp.xs),
                Expanded(
                  child: _isRenaming
                      ? PpTextField(
                          value: LayerSearch.isVariant(shape)
                              ? controller.variants.formulaOf(shape)
                              : _name,
                          autofocus: true,
                          onSubmitted: (name) => controller.rename(shape, name),
                          onDone: () {
                            setState(() => _renaming = false);
                            controller.renaming = null;
                          },
                        )
                      : Opacity(
                          opacity: shape.hidden && !hovered ? 0.7 : 1,
                          child: Text(
                            _name.isEmpty ? tr('(no values)') : _name,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: theme.type.bodySmall.copyWith(
                              color: foreground,
                            ),
                          ),
                        ),
                ),
                if ((hovered || selected) && !controller.isReadOnly ||
                    shape.hidden)
                  PpIconButton(
                    icon: shape.hidden ? 'hide' : 'shown',
                    label: shape.hidden ? tr('Show') : tr('Hide'),
                    width: Sp.xxl,
                    small: true,
                    color: selected ? foreground : null,
                    onTap: () => controller.setHidden(shape, !shape.hidden),
                  ),
                if ((hovered || selected) && !controller.isReadOnly ||
                    shape.blocked)
                  PpIconButton(
                    icon: shape.blocked ? 'lock' : 'unlock',
                    label: shape.blocked ? tr('Unlock') : tr('Lock'),
                    width: Sp.xxl,
                    small: true,
                    color: selected ? foreground : null,
                    onTap: () => controller.setBlocked(shape, !shape.blocked),
                  ),
              ],
            ),
          ),
        );
      },
    );
    return _draggable(child: row);
  }
}

/// Small tag at the pointer while dragging.
class _DragLabel extends StatelessWidget {
  const _DragLabel({required this.controller, required this.name});

  final EditorController controller;
  final String name;

  @override
  Widget build(BuildContext context) {
    final theme = PpTheme.of(context);
    final count = controller.selection.length;
    return Transform.translate(
      offset: const Offset(Sp.m, Sp.xs),
      child: Container(
        height: kControlHeight,
        constraints: const BoxConstraints(maxWidth: kPanelWidth),
        padding: const EdgeInsets.symmetric(horizontal: Sp.m),
        decoration: BoxDecoration(
          color: theme.colors.backgroundQuaternary,
          borderRadius: BorderRadius.circular(8),
        ),
        // `widthFactor`, otherwise the tag would always be as wide as allowed.
        child: Center(
          widthFactor: 1,
          child: Text(
            count > 1 ? tr('{0} layers', [count]) : name,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: theme.type.bodySmall,
          ),
        ),
      ),
    );
  }
}
