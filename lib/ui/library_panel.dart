import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/foundation.dart';
import 'package:flutter/widgets.dart';

import '../editor/editor_controller.dart';
import '../editor/library_editor.dart';
import '../format/json_utils.dart';
import '../l10n/l10n.dart';
import '../model/library.dart';
import '../model/paint_source.dart';
import '../platform/held_keys.dart';
import '../render/canvas_renderer.dart';
import 'asset_dialogs.dart';
import 'canvas_menu.dart';
import 'color_picker.dart';
import 'component_preview.dart';
import 'controls.dart';
import 'dialogs.dart';
import 'inspect_panel.dart';
import 'theme.dart';
import 'tooltip.dart';
import 'typography_fields.dart';

/// Library of the file and the linked ones: components, colors and
/// typographies, by groups.
///
/// - A click on a component puts a copy into the middle of the viewport,
///   dragging puts it at a particular position.
/// - A click on a color or typography applies it to the selection, colors with
///   Alt to the stroke.
/// - Several entries can be selected with Cmd/Ctrl or Shift.
/// - Dragged onto a group they move there, dragged onto an entry beside them a
///   new one is created.
class LibraryPanel extends StatefulWidget {
  const LibraryPanel({
    super.key,
    required this.controller,
    required this.renderer,
    required this.onInsert,
    required this.onShow,
    required this.onNotice,
    required this.onManage,
    this.onAddImages,
    this.onOpenLibrary,
  });

  final EditorController controller;
  final CanvasRenderer renderer;
  final ValueChanged<LibraryItem> onInsert;

  /// Chooses images that become components.
  final VoidCallback? onAddImages;

  /// Opens the file of a linked library.
  final ValueChanged<String>? onOpenLibrary;

  /// Jumps to the main component.
  final ValueChanged<LibraryItem> onShow;

  /// Gets the reason if something was not possible.
  final ValueChanged<String> onNotice;

  /// Opens the list of libraries.
  final VoidCallback onManage;

  @override
  State<LibraryPanel> createState() => _LibraryPanelState();
}

/// Entries of the library that are being dragged: into another group,
/// components onto the canvas too.
class AssetDrag {
  const AssetDrag(this.kind, this.item, this.items, {this.source});

  final AssetKind kind;

  /// Library that it comes from. `null` is the open file.
  final String? source;

  /// The entry that was grabbed.
  final LibraryItem item;

  /// Everything that comes along, including [item].
  final List<LibraryItem> items;
}

/// Rows of the list. It is flat, so that even large libraries only build what
/// is visible.
sealed class _Row {
  const _Row(this.kind, this.source);

  final AssetKind kind;

  /// Library that the row belongs to. `null` is the open file.
  final String? source;
}

/// Heading of a library.
class _LibraryRow extends _Row {
  const _LibraryRow(
    String? id,
    this.name, {
    required this.open,
    required this.hasTokens,
  }) : super(AssetKind.components, id);

  final String name;
  final bool open;

  /// The tokens of the open file come from here.
  final bool hasTokens;
}

class _SectionRow extends _Row {
  const _SectionRow(super.kind, super.source, this.count);

  final int count;
}

class _GroupRow extends _Row {
  const _GroupRow(super.kind, super.source, this.path, this.depth);

  final String path;
  final int depth;

  String get name => path.split(' / ').last;
}

class _ItemRow extends _Row {
  const _ItemRow(super.kind, super.source, this.item, this.depth);

  final LibraryItem item;
  final int depth;
}

/// Several components next to each other in the grid view.
class _TilesRow extends _Row {
  const _TilesRow(super.kind, super.source, this.items);

  final List<LibraryItem> items;
}

class _HintRow extends _Row {
  const _HintRow(super.kind, super.source, this.text);

  final String text;
}

/// What stays the same while other tabs are open.
class _AssetView {
  String query = '';

  /// Only entries of this kind are listed, `null` means all.
  AssetKind? only;

  /// Collapsed groups per library.
  final Set<(String?, AssetKind, String)> closed = {};

  /// Expanded sections. As in Penpot, they are closed at first, and so are the
  /// linked libraries.
  final Set<(String?, AssetKind)> sections = {};
  final Set<String?> libraries = {null};
}

/// How entries are listed, for all files.
class _AssetOrder {
  bool descending = false;
  bool asTiles = true;
  final Map<String, _AssetView> views = {};
}

class _LibraryPanelState extends State<LibraryPanel> {
  static const double _indent = Sp.m;

  /// A tile is at least this wide.
  static const double _tile = 88;

  /// With fewer hits, a search shows them all at once.
  static const int _fewHits = 60;

  static final Expando<_AssetOrder> _orders = Expando();

  _AssetOrder get _order => _orders[widget.controller] ??= _AssetOrder();
  _AssetView get _view =>
      _order.views[widget.controller.page!.fileId] ??= _AssetView();

  /// Entry whose name is being changed.
  String? _renaming;

  /// Selected entries, all of one kind.
  Set<String> _picked = const {};
  AssetKind? _pickedKind;

  late final ComponentPreviews _previews = ComponentPreviews(
    widget.controller,
    widget.renderer,
  );

  /// Number of variants per set.
  final Map<String, int> _variants = {};

  LibraryEditor get _assets => widget.controller.assets;

  final ScrollController _scroll = ScrollController();
  final GlobalKey _shownKey = GlobalKey();

  /// Entry that the list last scrolled to.
  String? _shown;
  int _columns = 1;

  @override
  void initState() {
    super.initState();
    widget.controller.shownAsset.addListener(_reveal);
    if (widget.controller.shownAsset.value != null) scheduleMicrotask(_reveal);
  }

  @override
  void dispose() {
    widget.controller.shownAsset.removeListener(_reveal);
    _scroll.dispose();
    super.dispose();
  }

  /// Expands what lies above the wanted entry, marks it and scrolls there. For
  /// variants, their set is there.
  void _reveal() {
    final shown = widget.controller.shownAsset;
    final id = shown.value;
    if (id == null || !mounted) return;
    shown.value = null;
    const kind = AssetKind.components;
    final file = widget.controller.page!.fileId;
    final setId = widget.controller
        .libraryOf(file)
        .components
        .where((item) => item.id == id)
        .firstOrNull
        ?.json['variantId'];
    final view = _view
      ..query = ''
      ..only = null;
    final item = _itemsOf(kind)
        .where(
          (item) =>
              item.id == id || setId != null && item.json['variantId'] == setId,
        )
        .firstOrNull;
    if (item == null) return;
    setState(() {
      view
        ..libraries.add(null)
        ..sections.add((null, kind));
      var path = '';
      for (final part in _clean(item.path).split(' / ')) {
        path = path.isEmpty ? part : '$path / $part';
        view.closed.remove((null, kind, path));
      }
      _pickedKind = kind;
      _picked = {item.id};
      _shown = item.id;
    });
    WidgetsBinding.instance.addPostFrameCallback((_) => _scrollToShown());
  }

  /// First roughly by the heights of the rows above, so that the wanted one
  /// gets built at all, then exactly.
  void _scrollToShown() {
    if (!mounted || !_scroll.hasClients) return;
    if (_shownKey.currentContext == null) {
      var offset = 0.0;
      for (final row in _rows(_columns)) {
        final found = switch (row) {
          _ItemRow(:final item) => item.id == _shown,
          _TilesRow(:final items) => items.any((item) => item.id == _shown),
          _ => false,
        };
        if (found) break;
        offset += switch (row) {
          _TilesRow() => 124,
          _ItemRow(kind: AssetKind.components) => 52,
          _ItemRow() => 36,
          _ => 32,
        };
      }
      _scroll.jumpTo(offset.clamp(0, _scroll.position.maxScrollExtent));
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted && _shownKey.currentContext != null) _scrollToShown();
      });
      return;
    }
    unawaited(
      Scrollable.ensureVisible(_shownKey.currentContext!, alignment: 0.5),
    );
  }

  // --- Rows -----------------------------------------------------------------

  /// Entries the way they are in the list. Of variants only the main one.
  List<LibraryItem> _itemsOf(AssetKind kind, [String? source]) {
    final controller = widget.controller;
    final file = source ?? controller.page!.fileId;
    final query = _view.query.trim().toLowerCase();
    final shelf = controller.libraryOf(file);
    final List<LibraryItem> all;
    switch (kind) {
      case AssetKind.components:
        final sets = controller.variants.componentsIn(file);
        _variants.addAll({for (final set in sets) set.item.id: set.variants});
        all = [for (final set in sets) set.item];
      case AssetKind.colors:
        all = shelf.colors;
      case AssetKind.typographies:
        all = shelf.typographies;
    }
    final items = [
      for (final item in all)
        if (item.fullName.toLowerCase().contains(query)) item,
    ];
    return _order.descending ? items.reversed.toList() : items;
  }

  List<_Row> _rows(int columns) => [
    ..._libraryOf(null, tr('Local library'), columns),
    for (final library in widget.controller.libraries.linked)
      ..._libraryOf(library.id, library.name, columns),
  ];

  /// While searching, only with what was found.
  Iterable<_Row> _libraryOf(String? id, String name, int columns) sync* {
    final view = _view;
    final searching = view.query.trim().isNotEmpty;
    final kinds = [
      for (final kind in view.only == null ? AssetKind.values : [view.only!])
        if (!searching || _itemsOf(kind, id).isNotEmpty) kind,
    ];
    final store = widget.controller.library.tokenStore;
    final open = searching || view.libraries.contains(id);
    yield _LibraryRow(
      id,
      name,
      open: open,
      hasTokens: store.sourceId == (id ?? store.fileId),
    );
    if (!open) return;
    for (final kind in kinds) {
      yield* _sectionOf(kind, columns, id);
    }
    if (kinds.isEmpty) {
      yield _HintRow(AssetKind.components, id, tr('No assets found'));
    }
  }

  /// A search opens everything, unless there is too much.
  bool _isOpen(AssetKind kind, String? source, int count) =>
      _view.query.trim().isNotEmpty && count < _fewHits ||
      _view.sections.contains((source, kind));

  Iterable<_Row> _sectionOf(
    AssetKind kind,
    int columns, [
    String? source,
  ]) sync* {
    final items = _itemsOf(kind, source);
    yield _SectionRow(kind, source, items.length);
    if (items.isEmpty || !_isOpen(kind, source, items.length)) return;
    yield* _level(kind, source, items, '', 0, columns);
  }

  /// First what is directly in [path], then the groups in it.
  Iterable<_Row> _level(
    AssetKind kind,
    String? source,
    List<LibraryItem> items,
    String path,
    int depth,
    int columns,
  ) sync* {
    final here = [
      for (final item in items)
        if (_clean(item.path) == path) item,
    ];
    if (kind == AssetKind.components && _order.asTiles) {
      for (var i = 0; i < here.length; i += columns) {
        yield _TilesRow(
          kind,
          source,
          here.sublist(i, math.min(i + columns, here.length)),
        );
      }
    } else {
      for (final item in here) {
        yield _ItemRow(kind, source, item, depth);
      }
    }
    final prefix = path.isEmpty ? '' : '$path / ';
    final groups = {
      for (final item in items)
        if (_clean(item.path) case final own
            when own != path && own.startsWith(prefix))
          own.substring(prefix.length).split(' / ').first,
    };
    for (final name in groups) {
      final inner = '$prefix$name';
      yield _GroupRow(kind, source, inner, depth);
      // When searching, nothing should stay hidden.
      if (_isFolded(kind, source, inner)) continue;
      yield* _level(
        kind,
        source,
        [
          for (final item in items)
            if ('${_clean(item.path)} / '.startsWith('$inner / ')) item,
        ],
        inner,
        depth + 1,
        columns,
      );
    }
  }

  /// Folders of old files sometimes have no spaces around the slash.
  static String _clean(String path) => path
      .split('/')
      .map((part) => part.trim())
      .where((part) => part.isNotEmpty)
      .join(' / ');

  bool _isFolded(AssetKind kind, String? source, String path) =>
      _view.query.isEmpty && _view.closed.contains((source, kind, path));

  // --- Actions --------------------------------------------------------------

  void _toggle<T>(Set<T> set, T entry) => setState(() {
    if (!set.remove(entry)) set.add(entry);
  });

  void _tap(AssetKind kind, LibraryItem item, [String? source]) {
    final keyboard = HeldKeys.instance;
    // Entries of other files can only be used, not organized.
    if (source != null) return _use(kind, item, source);
    if (keyboard.isShiftPressed) return _pickRange(kind, item);
    if (keyboard.isCommandPressed) {
      setState(() {
        final same = _pickedKind == kind ? _picked : const <String>{};
        _pickedKind = kind;
        _picked = same.contains(item.id)
            ? same.difference({item.id})
            : {...same, item.id};
      });
      return;
    }
    if (_picked.isNotEmpty) setState(() => _picked = const {});
    _use(kind, item);
  }

  void _use(AssetKind kind, LibraryItem item, [String? source]) {
    if (widget.controller.isReadOnly) return;
    switch (kind) {
      case AssetKind.components:
        widget.onInsert(item);
      case AssetKind.colors:
        _tell(
          widget.controller.applyPaletteColor(
            item: item,
            fileId: source,
            asStroke: HeldKeys.instance.isAltPressed,
          ),
        );
      case AssetKind.typographies:
        _tell(widget.controller.applyTypography(item, fileId: source));
    }
  }

  void _pickRange(AssetKind kind, LibraryItem item) {
    final ids = [
      for (final row in _rows(1))
        if (row.kind == kind && row.source == null)
          ...switch (row) {
            _ItemRow(:final item) => [item.id],
            _TilesRow(:final items) => [for (final item in items) item.id],
            _ => const <String>[],
          },
    ];
    final known = _pickedKind == kind ? ids.indexWhere(_picked.contains) : -1;
    final to = ids.indexOf(item.id);
    final from = known < 0 ? to : known;
    setState(() {
      _pickedKind = kind;
      _picked = {...ids.getRange(math.min(from, to), math.max(from, to) + 1)};
    });
  }

  void _tell(String? notice) {
    if (notice != null) widget.onNotice(notice);
  }

  /// Entries that the menu of [item] applies to: all selected ones if it is
  /// part of them.
  List<LibraryItem> _targets(AssetKind kind, LibraryItem item) =>
      _pickedKind == kind && _picked.length > 1 && _picked.contains(item.id)
      ? [
          for (final other in _itemsOf(kind))
            if (_picked.contains(other.id)) other,
        ]
      : [item];

  void _openMenu(
    BuildContext row,
    AssetKind kind,
    LibraryItem item,
    Offset at, [
    String? source,
  ]) {
    if (widget.controller.isReadOnly) return;
    if (source != null) {
      return unawaited(
        showPpMenu(context, at, [
          if (kind == AssetKind.components) ...[
            MenuEntry(tr('Paste'), () => widget.onInsert(item)),
            MenuEntry(tr('Show main component'), () => widget.onShow(item)),
          ] else
            MenuEntry(
              tr('Apply to selection'),
              () => _use(kind, item, source),
            ),
        ]),
      );
    }
    final targets = _targets(kind, item);
    final single = targets.length == 1;
    final group = MenuEntry(tr('Group'), () => _group(kind, targets));
    final combines = kind == AssetKind.components
        ? _assets.canCombine(targets)
        : null;
    unawaited(
      showPpMenu(context, at, [
        if (kind == AssetKind.components) ...[
          if (single) ...[
            MenuEntry(tr('Paste'), () => widget.onInsert(item)),
            MenuEntry(tr('Rename'), () => _rename(item)),
          ],
          if (targets.every((item) => item.json['variantId'] == null))
            MenuEntry(
              tr('Duplicate main'),
              () => _assets.duplicateComponents(targets),
            ),
          group,
          if (single)
            MenuEntry(tr('Show main component'), () => widget.onShow(item)),
          if (combines != null)
            MenuEntry(
              combines
                  ? tr('Combine as variants')
                  : tr('Components need to be in the same page'),
              () => _assets.combine(targets),
              enabled: combines,
            ),
          MenuEntry(tr('Delete'), () {
            _assets.deleteComponents(targets);
            setState(() => _picked = const {});
          }),
        ] else ...[
          if (single) ...[
            MenuEntry(tr('Rename'), () => _rename(item)),
            MenuEntry(
              tr('Edit'),
              () => _edit(row, kind, item),
              // An image is replaced on the fill.
              enabled: item.json['image'] == null,
            ),
            MenuEntry(tr('Duplicate'), () => _assets.duplicate(kind, item)),
          ],
          MenuEntry(tr('Delete'), () {
            _assets.delete(kind, targets);
            setState(() => _picked = const {});
          }),
          group,
        ],
      ]),
    );
  }

  void _openGroupMenu(AssetKind kind, String path, Offset at) => unawaited(
    showPpMenu(context, at, [
      MenuEntry(tr('Rename'), () async {
        final name = await askGroupName(
          context,
          title: tr('Rename group'),
          name: path.split(' / ').last,
        );
        if (name != null) _assets.renameGroup(kind, path, name);
      }),
      MenuEntry(tr('Ungroup'), () => _assets.ungroup(kind, path)),
      MenuEntry(
        tr('Delete group'),
        () => unawaited(_deleteGroup(kind, path)),
      ),
      if (kind == AssetKind.components &&
          _assets.canCombine(_assets.inGroup(kind, path)) == true)
        MenuEntry(
          tr('Combine as variants'),
          () => _assets.combine(_assets.inGroup(kind, path)),
        ),
    ]),
  );

  Future<void> _deleteGroup(AssetKind kind, String path) async {
    final items = _assets.inGroup(kind, path);
    final agreed = await askToDelete(
      context,
      title: tr('Delete group'),
      text: items.length == 1
          ? tr('Are you sure you want to delete this asset?')
          : tr('Are you sure you want to delete these {0} assets?', [
              items.length,
            ]),
    );
    if (!agreed) return;
    kind == AssetKind.components
        ? _assets.deleteComponents(items)
        : _assets.delete(kind, items);
  }

  void _rename(LibraryItem item) => setState(() => _renaming = item.id);

  Future<void> _group(AssetKind kind, List<LibraryItem> items) async {
    final name = await askGroupName(
      context,
      title: tr('Create a group'),
      hint: tr(
        'Your items are going to be named automatically as "group name / item '
        'name"',
      ),
    );
    if (name == null || !mounted) return;
    _assets.group(kind, items, name);
    setState(() => _picked = const {});
  }

  void _edit(BuildContext row, AssetKind kind, LibraryItem item) => unawaited(
    showBeside(
      row,
      (context) => kind == AssetKind.colors
          ? AssetColorEditor(
              controller: widget.controller,
              item: item,
              onSaved: (paint) => _assets.updateColor(item, paint),
            )
          : AssetTypographyEditor(controller: widget.controller, item: item),
    ),
  );

  /// New entry. Afterwards the cursor is in the name, as in Penpot.
  void _add(BuildContext anchor, AssetKind kind) {
    setState(() => _view.sections.add((null, kind)));
    switch (kind) {
      case AssetKind.components:
        widget.onAddImages?.call();
      case AssetKind.colors:
        unawaited(
          showBeside(
            anchor,
            (context) => AssetColorEditor(
              controller: widget.controller,
              onSaved: (paint) => _rename(_assets.addColor(paint)),
            ),
          ),
        );
      case AssetKind.typographies:
        _rename(_assets.addTypography());
    }
  }

  // --- Structure ------------------------------------------------------------

  @override
  Widget build(BuildContext context) => LayoutBuilder(
    builder: (context, constraints) {
      final columns = math.max(
        1,
        ((constraints.maxWidth - 2 * Sp.m + Sp.xs) / (_tile + Sp.xs)).floor(),
      );
      _columns = columns;
      final rows = _rows(columns);
      return Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          _toolbar(),
          Expanded(
            child: ListView.builder(
              controller: _scroll,
              padding: const EdgeInsets.only(bottom: Sp.xl),
              itemCount: rows.length,
              itemBuilder: (context, index) => switch (rows[index]) {
                final _LibraryRow row => _libraryTitle(row),
                final _SectionRow row => _section(row),
                final _GroupRow row => _groupTitle(row),
                final _ItemRow row => _item(row),
                final _TilesRow row => _tiles(row, columns),
                final _HintRow row => Padding(
                  padding: const EdgeInsets.fromLTRB(Sp.l, Sp.xs, Sp.m, Sp.m),
                  child: Text(
                    row.text,
                    style: PpTheme.of(context).type.bodySmallMuted,
                  ),
                ),
              },
            ),
          ),
        ],
      );
    },
  );

  Widget _libraryTitle(_LibraryRow row) {
    final open = widget.onOpenLibrary;
    return Padding(
      padding: const EdgeInsets.fromLTRB(Sp.m, Sp.s, Sp.m, 0),
      child: PpSectionTitle(
        title: row.name,
        open: row.open,
        onToggle: () => _toggle(_view.libraries, row.source),
        trailing: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            if (row.hasTokens)
              PpTooltip(
                message: tr('This is the current Tokens source'),
                child: const SizedBox.square(
                  dimension: kControlHeight,
                  child: Center(child: PpIcon('tokens')),
                ),
              ),
            if (row.source case final id? when open != null)
              PpIconButton(
                icon: 'open-link',
                label: tr('Open library file'),
                onTap: () => open(id),
              ),
          ],
        ),
      ),
    );
  }

  Widget _toolbar() => Padding(
    padding: const EdgeInsets.fromLTRB(Sp.m, Sp.m, Sp.m, Sp.xs),
    child: Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      spacing: Sp.xs,
      children: [
        PpButton(label: tr('Manage library'), onTap: widget.onManage),
        _searchRow(),
      ],
    ),
  );

  Widget _searchRow() => Row(
    spacing: Sp.xs,
    children: [
      Expanded(
        child: PpFilterField(
          label: tr('Filter'),
          active: _view.only != null,
          onFilter: _openFilter,
          field: PpTextField(
            value: _view.query,
            hint: tr('Search assets'),
            radius: PpFilterField.fieldRadius,
            onChanged: (text) => setState(() => _view.query = text),
            onSubmitted: (text) => setState(() => _view.query = text),
          ),
        ),
      ),
      PpIconButton(
        icon: _order.descending ? 'asc-sort' : 'desc-sort',
        label: tr('Sort'),
        onTap: () => setState(() => _order.descending = !_order.descending),
      ),
    ],
  );

  void _openFilter(BuildContext anchor) {
    PpTextField.commitActive();
    final box = anchor.findRenderObject()! as RenderBox;
    unawaited(
      showPpMenu(
        context,
        box.localToGlobal(Offset(0, box.size.height + Sp.xs)),
        [
          for (final kind in [null, ...AssetKind.values])
            MenuEntry(
              kind?.label ?? tr('All assets'),
              () => setState(() => _view.only = kind),
              checked: _view.only == kind,
            ),
        ],
      ),
    );
  }

  Widget _section(_SectionRow row) {
    final open = _isOpen(row.kind, row.source, row.count);
    return _folder(
      row,
      '',
      padding: const EdgeInsets.symmetric(horizontal: Sp.m),
      child: PpSectionTitle(
        title: '${row.kind.label} (${row.count})',
        open: open,
        onToggle: row.count == 0
            ? null
            : () => _toggle(_view.sections, (row.source, row.kind)),
        trailing: Row(
          mainAxisSize: MainAxisSize.min,
          spacing: Sp.xs,
          children: [
            if (row.kind == AssetKind.components && open && row.count > 0)
              PpIconChoice(
                value: _order.asTiles ? 'grid' : 'list',
                options: [
                  ('list', 'view-as-list', tr('List view')),
                  ('grid', 'flex-grid', tr('Grid view')),
                ],
                onChanged: (value) =>
                    setState(() => _order.asTiles = value == 'grid'),
              ),
            if (row.source == null && !widget.controller.isReadOnly)
              _addButton(row.kind),
          ],
        ),
      ),
    );
  }

  Widget _addButton(AssetKind kind) {
    // Which of several texts should it be?
    final many =
        kind == AssetKind.typographies &&
        widget.controller.selectedTexts.length > 1;
    if (kind == AssetKind.components && widget.onAddImages == null) {
      return const SizedBox.shrink();
    }
    return Builder(
      builder: (anchor) => PpIconButton(
        icon: 'add',
        label: switch (kind) {
          AssetKind.components => tr('Add component'),
          AssetKind.colors => tr('Add color'),
          AssetKind.typographies =>
            many
                ? tr('Select one text to create a typography style')
                : tr('Add typography'),
        },
        onTap: many ? null : () => _add(anchor, kind),
      ),
    );
  }

  Widget _groupTitle(_GroupRow row) {
    final isFixed = row.source != null || widget.controller.isReadOnly;
    void menu(Offset at) {
      if (!isFixed) _openGroupMenu(row.kind, row.path, at);
    }

    return Hover(
      builder: (context, hovered) {
        final theme = PpTheme.of(context);
        final tint = hovered ? theme.colors.foregroundPrimary : null;
        return GestureDetector(
          behavior: HitTestBehavior.opaque,
          onTap: () =>
              _toggle(_view.closed, (row.source, row.kind, row.path)),
          onSecondaryTapUp: (details) => menu(details.globalPosition),
          onLongPressStart: (details) => menu(details.globalPosition),
          child: _folder(
            row,
            row.path,
            padding: EdgeInsets.only(
              left: Sp.m + row.depth * _indent,
              right: Sp.m,
            ),
            child: SizedBox(
              height: 28,
              child: Row(
                children: [
                  PpIcon.small(
                    _isFolded(row.kind, row.source, row.path)
                        ? 'arrow-right'
                        : 'arrow-down',
                    color: tint,
                  ),
                  Expanded(
                    child: Text(
                      row.name,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: theme.type.bodySmallMuted.copyWith(color: tint),
                    ),
                  ),
                  if (hovered && !isFixed)
                    _MenuButton(
                      label: tr('Component group options'),
                      onOpen: menu,
                    ),
                ],
              ),
            ),
          ),
        );
      },
    );
  }

  Widget _item(_ItemRow row) {
    final _ItemRow(:kind, :source, :item, :depth) = row;
    final padding = EdgeInsets.only(
      left: Sp.m + depth * _indent,
      right: Sp.m,
      bottom: Sp.xs,
    );
    if (item.id == _renaming) {
      return Padding(
        padding: padding,
        child: PpTextField(
          key: ValueKey(item.id),
          value: item.fullName,
          autofocus: true,
          onSubmitted: (name) => _assets.rename(kind, item, name),
          onDone: () => setState(() => _renaming = null),
        ),
      );
    }
    final child = _Entry(
      picked: _pickedKind == kind && _picked.contains(item.id),
      tall: kind == AssetKind.components,
      onTap: () => _tap(kind, item, source),
      onMenu: (row, at) => _openMenu(row, kind, item, at, source),
      child: switch (kind) {
        AssetKind.components => _component(item),
        AssetKind.colors => _color(item),
        AssetKind.typographies => _typography(item),
      },
    );
    return Padding(
      padding: padding,
      child: _findable(item, source, _draggable(kind, item, child, source)),
    );
  }

  Widget _findable(LibraryItem item, String? source, Widget child) =>
      source == null && item.id == _shown
      ? KeyedSubtree(key: _shownKey, child: child)
      : child;

  Widget _draggable(
    AssetKind kind,
    LibraryItem item,
    Widget child, [
    String? source,
  ]) {
    if (widget.controller.isReadOnly) return child;
    final items = source == null ? _targets(kind, item) : [item];
    final drag = AssetDrag(kind, item, items, source: source);
    if (source != null) {
      // From another file it only goes onto the canvas.
      return kind == AssetKind.components ? _dragged(drag, child) : child;
    }
    return DragTarget<AssetDrag>(
      onWillAcceptWithDetails: (details) =>
          _canDropOn(details.data, kind, item),
      onAcceptWithDetails: (details) => _dropOn(details.data, item),
      builder: (context, over, _) =>
          _dragged(drag, _dropMark(over.isNotEmpty, child)),
    );
  }

  Widget _dragged(AssetDrag drag, Widget child) {
    final touch =
        defaultTargetPlatform == TargetPlatform.iOS ||
        defaultTargetPlatform == TargetPlatform.android;
    return Draggable<AssetDrag>(
      data: drag,
      // With the finger the list scrolls vertically, with the mouse it does
      // not.
      affinity: touch ? Axis.horizontal : null,
      dragAnchorStrategy: pointerDragAnchorStrategy,
      feedback: PpTheme(
        colors: PpTheme.of(context).colors,
        child: _feedback(drag.kind, drag.item, drag.items.length),
      ),
      child: child,
    );
  }

  Widget _feedback(AssetKind kind, LibraryItem item, int count) {
    final theme = PpTheme.of(context);
    return Opacity(
      opacity: 0.9,
      child: Row(
        mainAxisSize: MainAxisSize.min,
        spacing: Sp.xs,
        children: [
          if (kind == AssetKind.components) _preview(item, 40),
          if (kind != AssetKind.components || count > 1)
            Container(
              padding: const EdgeInsets.symmetric(
                horizontal: Sp.s,
                vertical: Sp.xs,
              ),
              decoration: BoxDecoration(
                color: theme.colors.backgroundQuaternary,
                borderRadius: BorderRadius.circular(8),
              ),
              child: Text(
                count > 1 ? tr('{0} entries', [count]) : item.name,
                style: theme.type.bodySmall,
              ),
            ),
        ],
      ),
    );
  }

  // --- Dropping -------------------------------------------------------------

  Widget _dropMark(bool active, Widget child) => DecoratedBox(
    position: DecorationPosition.foreground,
    decoration: BoxDecoration(
      borderRadius: BorderRadius.circular(8),
      border: Border.all(
        color: active
            ? PpTheme.of(context).colors.accentPrimary
            : const Color(0x00000000),
      ),
    ),
    child: child,
  );

  /// Heading on which entries get into the folder [path].
  Widget _folder(
    _Row row,
    String path, {
    required EdgeInsets padding,
    required Widget child,
  }) => DragTarget<AssetDrag>(
    onWillAcceptWithDetails: (details) =>
        row.source == null &&
        details.data.source == null &&
        details.data.kind == row.kind &&
        details.data.items.any((item) => _clean(item.path) != path),
    onAcceptWithDetails: (details) => _moveTo(details.data, path),
    builder: (context, over, _) =>
        Padding(padding: padding, child: _dropMark(over.isNotEmpty, child)),
  );

  void _moveTo(AssetDrag drag, String path) {
    _assets.moveTo(drag.kind, drag.items, path);
    setState(() {
      _picked = const {};
      _view.sections.add((null, drag.kind));
      _view.closed.remove((null, drag.kind, path));
    });
  }

  static bool _canDropOn(AssetDrag drag, AssetKind kind, LibraryItem target) =>
      drag.source == null &&
      drag.kind == kind &&
      drag.items.every((item) => item.id != target.id);

  /// Next to an entry of the same group, a new one is created together with it,
  /// otherwise it goes into its group.
  void _dropOn(AssetDrag drag, LibraryItem target) {
    final path = _clean(target.path);
    if (drag.items.every((item) => _clean(item.path) == path)) {
      unawaited(_group(drag.kind, [...drag.items, target]));
    } else {
      _moveTo(drag, path);
    }
  }

  Widget _component(LibraryItem item) {
    final theme = PpTheme.of(context);
    final variants = _variants[item.id] ?? 0;
    return Row(
      children: [
        _preview(item, 40),
        const SizedBox(width: Sp.s),
        Expanded(child: _label(item.name)),
        if (variants > 0) ...[
          Text('$variants', style: theme.type.bodySmallMuted),
          const SizedBox(width: Sp.xs),
          const PpIcon('variant'),
        ],
      ],
    );
  }

  Widget _color(LibraryItem item) {
    final opacity = doubleOr(item.json['opacity'], 1);
    final gradient = asJson(item.json['gradient']);
    final hex = item.json['color'];
    // Penpot shows the value beside the name, unless it is the name.
    final value = gradient != null
        ? gradient['type'] == 'radial'
              ? tr('Radial gradient')
              : tr('Linear gradient')
        : hex is String
        ? '$hex${opacity < 1 ? ' ${(opacity * 100).round()}%' : ''}'
        : tr('Image');
    final source = PaintSource.parse({
      'fillColor': ?hex,
      'fillColorGradient': ?gradient,
      'fillOpacity': opacity,
    }, 'fill');
    return Row(
      spacing: Sp.s,
      children: [
        if (source == null) const PpIcon('img') else SpecSwatch(source),
        Expanded(
          child: item.name == hex ? _label(value) : _label(item.name, value),
        ),
      ],
    );
  }

  Widget _typography(LibraryItem item) {
    final json = item.json;
    final font = widget.controller.fonts['${json['fontId']}'];
    return Row(
      spacing: Sp.s,
      children: [
        TypographySample(json),
        Expanded(
          child: _label(
            item.name,
            '${font?.name ?? json['fontFamily']} ${json['fontSize']}',
          ),
        ),
      ],
    );
  }

  Widget _label(String name, [String detail = '']) {
    final type = PpTheme.of(context).type;
    return Text.rich(
      TextSpan(
        text: name,
        children: [
          if (detail.isNotEmpty)
            TextSpan(text: '  $detail', style: type.bodySmallMuted),
        ],
      ),
      maxLines: 1,
      overflow: TextOverflow.ellipsis,
      style: type.bodySmall,
    );
  }

  // --- Preview and grid -----------------------------------------------------

  Widget _tiles(_TilesRow row, int columns) => Padding(
    padding: const EdgeInsets.fromLTRB(Sp.m, 0, Sp.m, Sp.xs),
    child: Row(
      spacing: Sp.xs,
      children: [
        for (final item in row.items)
          Expanded(
            child: _findable(
              item,
              row.source,
              _draggable(
                AssetKind.components,
                item,
                _tileOf(item, row.source),
                row.source,
              ),
            ),
          ),
        for (var i = row.items.length; i < columns; i++) const Spacer(),
      ],
    ),
  );

  Widget _tileOf(LibraryItem item, [String? source]) {
    final theme = PpTheme.of(context);
    if (item.id == _renaming) {
      return PpTextField(
        key: ValueKey(item.id),
        value: item.fullName,
        autofocus: true,
        onSubmitted: (name) => _assets.rename(AssetKind.components, item, name),
        onDone: () => setState(() => _renaming = null),
      );
    }
    final picked =
        _pickedKind == AssetKind.components && _picked.contains(item.id);
    return Hover(
      builder: (context, hovered) => GestureDetector(
        behavior: HitTestBehavior.opaque,
        onTap: () => _tap(AssetKind.components, item, source),
        onSecondaryTapUp: (details) => _openMenu(
          context,
          AssetKind.components,
          item,
          details.globalPosition,
          source,
        ),
        onLongPressStart: (details) => _openMenu(
          context,
          AssetKind.components,
          item,
          details.globalPosition,
          source,
        ),
        child: Container(
          padding: const EdgeInsets.all(Sp.xs),
          decoration: BoxDecoration(
            color: hovered
                ? theme.colors.backgroundQuaternary
                : theme.colors.backgroundTertiary,
            borderRadius: BorderRadius.circular(8),
            border: Border.all(
              color: picked
                  ? theme.colors.accentPrimary
                  : const Color(0x00000000),
            ),
          ),
          child: Column(
            spacing: Sp.xs,
            children: [
              LayoutBuilder(
                builder: (context, box) => _preview(item, box.maxWidth),
              ),
              Text(
                item.name,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: theme.type.bodySmall,
              ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _preview(LibraryItem item, double size) =>
      ComponentPreview(item, previews: _previews, size: size);
}

/// Row of an entry with its menu. The button for it is under the mouse, without
/// a mouse a long press is enough.
class _Entry extends StatelessWidget {
  const _Entry({
    required this.picked,
    required this.tall,
    required this.onTap,
    required this.onMenu,
    required this.child,
  });

  final bool picked;
  final bool tall;
  final VoidCallback onTap;

  /// Gets the context of the row, the editor opens beside it.
  final void Function(BuildContext row, Offset at) onMenu;
  final Widget child;

  @override
  Widget build(BuildContext context) => Hover(
    builder: (row, hovered) {
      final colors = PpTheme.of(context).colors;
      return GestureDetector(
        behavior: HitTestBehavior.opaque,
        onTap: onTap,
        onSecondaryTapUp: (details) => onMenu(row, details.globalPosition),
        onLongPressStart: (details) => onMenu(row, details.globalPosition),
        child: Container(
          height: tall ? 48 : kControlHeight,
          padding: EdgeInsets.only(
            left: tall ? Sp.xs : Sp.s,
            right: hovered ? 0 : Sp.s,
          ),
          decoration: BoxDecoration(
            color: hovered
                ? colors.backgroundQuaternary
                : colors.backgroundTertiary,
            borderRadius: BorderRadius.circular(8),
            border: Border.all(
              color: picked ? colors.accentPrimary : const Color(0x00000000),
            ),
          ),
          child: Row(
            children: [
              Expanded(child: child),
              if (hovered)
                _MenuButton(
                  label: tr('Options'),
                  onOpen: (at) => onMenu(row, at),
                ),
            ],
          ),
        ),
      );
    },
  );
}

class _MenuButton extends StatelessWidget {
  const _MenuButton({required this.label, required this.onOpen});

  final String label;
  final ValueChanged<Offset> onOpen;

  @override
  Widget build(BuildContext context) => Builder(
    builder: (button) => PpIconButton(
      icon: 'menu',
      label: label,
      width: 28,
      onTap: () {
        final box = button.findRenderObject()! as RenderBox;
        onOpen(box.localToGlobal(Offset(0, box.size.height)));
      },
    ),
  );
}
