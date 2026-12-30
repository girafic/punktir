import 'dart:math' as math;
import 'dart:ui';

import 'package:flutter/foundation.dart';
import 'package:flutter/painting.dart' show Alignment;

import '../format/document_edit.dart';
import '../format/json_utils.dart';
import '../format/penpot_clipboard.dart';
import '../format/penpot_clipboard_writer.dart';
import '../format/penpot_package.dart';
import '../geometry/combine.dart';
import '../l10n/l10n.dart';
import '../model/document.dart';
import '../model/library.dart';
import '../model/matrix2d.dart';
import '../model/shape.dart';
import '../model/shape_map.dart';
import '../render/camera.dart';
import '../render/font_requests.dart';
import 'annotations.dart';
import 'arrange.dart';
import 'bools.dart';
import 'components.dart';
import 'duplicate.dart';
import 'fit_board.dart';
import 'focus_mode.dart';
import 'fonts.dart';
import 'grid_cells.dart';
import 'gradient_editor.dart';
import 'grid_editor.dart';
import 'grid_layout.dart';
import 'guide_editor.dart';
import 'history.dart';
import 'image_crop.dart';
import 'layout_edit.dart';
import 'library_editor.dart';
import 'library_files.dart';
import 'main_update.dart';
import 'paint_edit.dart';
import 'palette.dart';
import 'path_editor.dart';
import 'prototype_editor.dart';
import 'reflow.dart';
import 'resize.dart';
import 'rotate.dart';
import 'shape_colors.dart';
import 'shape_factory.dart';
import 'shape_props.dart';
import 'snapping.dart';
import 'stroke_paths.dart';
import 'structure.dart';
import 'styled_text.dart';
import 'svg_import.dart';
import 'swap_editor.dart';
import 'sync.dart';
import 'text_edit.dart';
import 'text_styles.dart';
import 'text_outline.dart';
import 'token_apply.dart';
import 'token_editor.dart';
import 'tokens.dart';
import 'transfer.dart';
import 'variant_editor.dart';
import 'variants.dart';

/// What the canvas shows and what things snap to, in Penpot `workspace-layout`.
enum ViewFlag {
  rulers,

  /// Name above every board.
  boardNames,

  /// Guides from the rulers and those of the boards.
  guides,
  lockedGuides,

  /// Snapping to the guides of the boards, to those from the rulers and to
  /// other elements.
  snapToGuides,
  snapToRulerGuides,
  alignment,

  /// Grid of whole units, visible from eightfold magnification, and rounding to
  /// it while dragging and drawing.
  pixelGrid,
  snapToPixels,
}

/// Row and column in a grid, starting at 1.
typedef _Cell = ({int row, int column});

/// Copied shapes. The document is kept so that they can be pasted into another
/// file as well.
class _Clip {
  _Clip(
    this.session,
    this.document,
    this.page,
    this.ids, {
    this.isProps = false,
  });

  final Object session;
  final PenpotDocument document;
  final PenpotPage page;
  final Set<String> ids;

  /// Only the properties are copied, not the shape.
  final bool isProps;

  /// Android's clipboard only holds about one megabyte.
  static final int _limit = defaultTargetPlatform == TargetPlatform.android
      ? 400 * 1024
      : penpotClipboardLimit;

  late final String _forPenpot = isProps
      ? writePenpotProps(document, page, extractProps(page[ids.single]!))
      : writePenpotClipboard(document, page, ids, newId: newId);
  bool get fitsPenpot => _forPenpot.length <= _limit;

  /// For the system clipboard. Penpot would not accept anything too large, in
  /// that case only the names are there.
  late final String text = fitsPenpot
      ? _forPenpot
      : [for (final shape in inPaintOrder(page, ids)) shape.name].join('\n');
}

/// State of the editor: document, page, selection and undo history.
///
/// Every change ends in [_record]. There it goes into the history, and copies
/// of components catch up.
class EditorController extends ChangeNotifier {
  EditorController({bool isReadOnly = false})
    : _isFrozen = isReadOnly,
      _isReadOnly = isReadOnly;

  /// Shows a state that cannot be changed at all, an earlier version.
  final bool _isFrozen;

  /// View only: selecting and measuring work, changing by hand does not. This
  /// is so while someone inspects the design, and always for those who may only
  /// view the file.
  bool get isReadOnly => _isReadOnly || !_mayEdit;
  bool _isReadOnly;
  set isReadOnly(bool value) {
    if (value != _isReadOnly) _limit(() => _isReadOnly = value);
  }

  /// What the role in the team allows. Without it, not even plugins and AI
  /// tools change anything.
  bool get mayEdit => _mayEdit;
  bool _mayEdit = true;
  set mayEdit(bool value) {
    if (value != _mayEdit) _limit(() => _mayEdit = value);
  }

  /// What is still open ends before [change] applies.
  void _limit(VoidCallback change) {
    if (!isReadOnly) {
      scalesContent = false;
      paths.stop();
      crop.stop();
      grids.stop();
      stopTextEditing();
      cancelInteraction();
      if (_tool != EditorTool.comment) _tool = EditorTool.select;
      _renaming = null;
    }
    change();
    notifyListeners();
  }

  static const int _historyLimit = 200;

  /// Separate from the rest so that panning and zooming do not rebuild any
  /// panels.
  final ValueNotifier<Camera> camera = ValueNotifier(const Camera());

  PenpotDocument? _document;
  int _pageIndex = 0;
  Set<String> _selection = const {};
  final Set<String> _expanded = {};
  final List<HistoryEntry> _undo = [];
  final List<HistoryEntry> _redo = [];
  HistoryEntry? _savedAt;
  PenpotPage? _interactionBase;

  /// State before dragging, if dragging started with a copy. [_interactionBase]
  /// is already the page with the copy then.
  ({PenpotPage page, Set<String> selection})? _interactionOrigin;
  SelectionFrame? _rotatedFrame;

  /// Duplicated last: the next time the distance is repeated.
  ({String original, String copy})? _lastDuplicate;
  _Clip? _clipboard;

  /// New with every opened file. This tells whether the clipboard comes from
  /// another one.
  Object _session = Object();
  EditorTool _tool = EditorTool.select;
  ({String id, String parentId, int? index, _Cell? cell, Offset start})? _draft;

  PenpotDocument? get document => _document;
  int get pageIndex => _pageIndex;
  PenpotPage? get page => _document?.pages[_pageIndex];
  Set<String> get selection => _selection;
  bool get canUndo => _undo.isNotEmpty;
  bool get canRedo => _redo.isNotEmpty;
  bool get isDirty =>
      _renamed || (_undo.isEmpty ? null : _undo.last) != _savedAt;
  bool isExpanded(String id) => _expanded.contains(id);

  EditorTool get tool => _tool;
  set tool(EditorTool value) {
    if (value == _tool) return;
    if (isReadOnly &&
        value != EditorTool.select &&
        value != EditorTool.comment) {
      return;
    }
    stopTextEditing();
    cancelInteraction();
    if (value != EditorTool.select) {
      crop.stop();
      grids.stop();
      _scalesContent = false;
    }
    if (value == EditorTool.select) {
      paths.finishLine();
    } else if (value != EditorTool.path) {
      paths.stop();
    } else {
      paths.resume();
    }
    _tool = value;
    notifyListeners();
  }

  /// Pen, freehand and editing points.
  late final PathEditor paths = PathEditor(this);

  late final TextStyles textStyles = TextStyles(this);

  /// Design tokens of the open file.
  late final TokenEditor tokens = TokenEditor(this);

  late final VariantEditor variants = VariantEditor(this);

  /// Swaps copies for other components.
  late final SwapEditor swaps = SwapEditor(this);

  late final AnnotationEditor annotations = AnnotationEditor(this);

  /// Colors and typographies of the open file.
  late final LibraryEditor assets = LibraryEditor(this);

  /// Libraries of other files in the package.
  late final LibraryFiles libraries = LibraryFiles(this);

  /// Links and flows of the prototype.
  late final PrototypeEditor prototype = PrototypeEditor(this);

  /// Cropping images.
  late final ImageCropper crop = ImageCropper(this);

  /// Guides from the rulers.
  late final GuideEditor guides = GuideEditor(this);

  /// Grid of a board on the canvas.
  late final GridEditor grids = GridEditor(this);

  /// Handles of a gradient while its color picker is open.
  late final GradientEditor gradients = GradientEditor(this);

  /// Snapping while dragging on the canvas.
  late final Snapping snapping = Snapping(this);

  Set<ViewFlag> get view => _view;
  final Set<ViewFlag> _view = {...ViewFlag.values}
    ..remove(ViewFlag.lockedGuides);

  bool shows(ViewFlag flag) => _view.contains(flag);

  void toggleView(ViewFlag flag) {
    if (!_view.remove(flag)) _view.add(flag);
    notifyListeners();
  }

  /// Shows only a part of the page.
  late final FocusMode focus = FocusMode(this);

  /// What can currently be seen and hit on the page, see [focus].
  PenpotPage? get shownPage => focus.isActive ? focus.page : page;

  /// For the parts of the editor that have a state of their own.
  void refresh() => notifyListeners();

  @override
  void notifyListeners() {
    focus.sync();
    grids.sync();
    super.notifyListeners();
  }

  List<Shape> get selectedShapes {
    final current = page;
    if (current == null) return const [];
    // Many parts of the interface ask for it with every frame.
    if (_selected case (
      :final page,
      :final selection,
      :final shapes,
    ) when identical(page, current) && identical(selection, _selection)) {
      return shapes;
    }
    final shapes = List<Shape>.unmodifiable([
      for (final id in _selection) ?current[id],
    ]);
    _selected = (page: current, selection: _selection, shapes: shapes);
    return shapes;
  }

  ({PenpotPage page, Set<String> selection, List<Shape> shapes})? _selected;

  // --- Document -----------------------------------------------------------

  /// How many times [open] has opened a file so far.
  int get openings => _openings;
  int _openings = 0;

  void open(PenpotDocument document) => _start(document);

  /// The same for one with changes from another window that nobody has saved.
  void openEdited(PenpotDocument document) {
    _start(document);
    _renamed = true;
    notifyListeners();
  }

  /// Closes the file. Unsaved work is gone afterwards.
  void close() => _start(null);

  void _start(PenpotDocument? document) {
    paths.reset();
    focus.reset();
    // Other tabs can still wait for theirs.
    if (_document case final old?) {
      FontRequests.provisional.removeWhere(
        (id, _) => old.pages.any((page) => page[id] != null),
      );
    }
    _document = document;
    _openings++;
    _pageIndex = 0;
    _selection = const {};
    libraries.approved.clear();
    _expanded.clear();
    _undo.clear();
    _redo.clear();
    _savedAt = null;
    _renamed = false;
    _interactionBase = null;
    _interactionOrigin = null;
    _gliding = null;
    _glided = null;
    _rotatedFrame = null;
    _lastDuplicate = null;
    _session = Object();
    _draft = null;
    _tool = EditorTool.select;
    _editingTextId = null;
    notifyListeners();
  }

  void markSaved() {
    _savedAt = _undo.isEmpty ? null : _undo.last;
    _renamed = false;
    notifyListeners();
  }

  void selectPage(int index) {
    if (index == _pageIndex) return;
    stopTextEditing();
    cancelInteraction();
    paths.stop();
    _pageIndex = index;
    _selection = const {};
    notifyListeners();
  }

  // --- Pages --------------------------------------------------------------

  /// Replaces the list of pages in one step and shows [show] afterwards.
  void _setPages(
    String label,
    List<PenpotPage> next,
    PenpotPage show, {
    Map<String, Uint8List>? entries,
    String? mergeKey,
  }) {
    stopTextEditing();
    cancelInteraction();
    paths.stop();
    final document = _document;
    if (document == null) return;
    // The order is stored in every page, counted per file.
    final counts = <String, int>{};
    PenpotPage numbered(PenpotPage p) {
      final index = counts.update(p.fileId, (n) => n + 1, ifAbsent: () => 0);
      return doubleOr(p.meta['index'], -1) == index
          ? p
          : p.withChanges(meta: {...p.meta, 'index': index});
    }

    final pages = [for (final p in next) numbered(p)];
    final index = next.indexWhere((p) => identical(p, show));
    _record(
      label,
      document,
      document.copyWith(pages: pages, entries: entries),
      pages[index],
      mergeKey: mergeKey,
    );
    _selection = const {};
    notifyListeners();
  }

  /// Color behind all boards of the open page.
  void setPageBackground(String hex, {String? mergeKey}) {
    final old = page;
    if (old == null || old.background == hex) return;
    // With a color of its own, the binding to a token ends too.
    _setPageMeta(
      tr('Canvas background'),
      {...old.meta, 'background': hex}..remove('backgroundToken'),
      mergeKey: mergeKey,
    );
  }

  /// Custom color and opacity (0 to 1) for the pixel grid of the page.
  void setPixelGrid(String hex, double opacity, {String? mergeKey}) {
    final old = page;
    if (old == null ||
        old.meta['pixelGridColor'] == hex &&
            old.meta['pixelGridOpacity'] == opacity) {
      return;
    }
    _setPageMeta(tr('Pixel grid color'), {
      ...old.meta,
      'pixelGridColor': hex,
      'pixelGridOpacity': opacity,
    }, mergeKey: mergeKey);
  }

  void _setPageMeta(String label, Json meta, {String? mergeKey}) {
    final old = page!;
    final next = old.withChanges(meta: meta);
    _setPages(
      label,
      [for (final p in _document!.pages) identical(p, old) ? next : p],
      next,
      mergeKey: mergeKey,
    );
  }

  void addPage() {
    final document = _document;
    if (document == null) return;
    final fileId = page!.fileId;
    final last = document.pages.lastIndexWhere((p) => p.fileId == fileId);
    final count = document.pages.where((p) => p.fileId == fileId).length;
    final next = blankPage(
      fileId: fileId,
      id: newId(),
      name: tr('Page {0}', [count + 1]),
      index: count,
    );
    _setPages(
      tr('Create page'),
      [...document.pages]..insert(last + 1, next),
      next,
    );
  }

  void renamePage(int index, String name) {
    final document = _document;
    final clean = name.trim();
    if (document == null ||
        clean.isEmpty ||
        document.pages[index].name == clean) {
      return;
    }
    final old = document.pages[index];
    final next = old.withChanges(meta: {...old.meta, 'name': clean});
    _setPages(tr('Rename page'), [
      for (final p in document.pages) identical(p, old) ? next : p,
    ], index == _pageIndex ? next : document.pages[_pageIndex]);
  }

  /// Why a page cannot be deleted, otherwise `null`.
  String? pageBlocker(int index) {
    final pages = _document?.pages ?? const <PenpotPage>[];
    if (pages.where((p) => p.fileId == pages[index].fileId).length < 2) {
      return tr('A file needs at least one page.');
    }
    return null;
  }

  String? deletePage(int index) {
    final reason = pageBlocker(index);
    if (reason != null) return reason;
    deletePages({_document!.pages[index]});
    return null;
  }

  /// Deletes several pages in one step. Every file keeps at least one. If all
  /// are included, the first one stays, as in Penpot.
  void deletePages(Set<PenpotPage> pages) {
    var document = _document;
    if (document == null) return;
    final doomed = {...pages};
    for (final fileId in {for (final page in pages) page.fileId}) {
      final all = document.pages.where((page) => page.fileId == fileId);
      if (all.every(doomed.contains)) doomed.remove(all.first);
    }
    final rest = [
      for (final page in document.pages)
        if (!doomed.contains(page)) page,
    ];
    if (rest.length == document.pages.length) return;
    // If the open page goes too, the first one is shown, as in Penpot.
    final open = document.pages[_pageIndex];
    for (final page in doomed) {
      document = withDeletedComponents(
        document!,
        page,
        page.objects.values.where((shape) => shape.isMainComponent),
      );
    }
    _setPages(
      doomed.length == 1
          ? tr('Delete page')
          : tr('Delete {0} pages', [doomed.length]),
      rest,
      doomed.contains(open) ? rest.first : open,
      entries: document!.entries,
    );
  }

  /// Whether a page can be moved there. Moving it to another file of the
  /// package is not possible.
  bool canMovePage(int from, int to) {
    final pages = _document?.pages ?? const <PenpotPage>[];
    return to >= 0 &&
        to < pages.length &&
        pages[from].fileId == pages[to].fileId;
  }

  void movePage(int from, int to) {
    final document = _document;
    if (document == null || from == to || !canMovePage(from, to)) return;
    final pages = [...document.pages];
    final moved = pages.removeAt(from);
    pages.insert(to, moved);
    _setPages(tr('Move page'), pages, document.pages[_pageIndex]);
  }

  /// Copy with new IDs directly behind the original. Main components become
  /// linked copies.
  void duplicatePage(int index) {
    final document = _document;
    if (document == null) return;
    final source = document.pages[index];
    final blank = blankPage(
      fileId: source.fileId,
      id: newId(),
      name: tr('{0} copy', [source.name]),
      index: index + 1,
    );
    // `cloneShapes` copies flows and guides together with the boards.
    final settings = {...source.meta}
      ..remove('flows')
      ..remove('guides');
    final (page: copy, :components, ids: _) = cloneShapes(
      blank.withChanges(meta: {...settings, ...blank.meta}),
      source: source,
      originals: [for (final id in source.root.children) ?source[id]],
      delta: Offset.zero,
      into: blank.root,
    );
    _cloned.addAll(components);
    _setPages(tr('Duplicate page'), [
      ...document.pages.take(index + 1),
      copy,
      ...document.pages.skip(index + 1),
    ], copy);
  }

  void renameDocument(String name) {
    final document = _document;
    final clean = name.trim();
    if (document == null || clean.isEmpty || clean == document.name) return;
    if (_isFrozen || !_mayEdit) return;
    _document = renamedDocument(document, clean);
    _renamed = true;
    notifyListeners();
  }

  /// The file name is not part of the history, but it still wants to be saved.
  bool _renamed = false;

  void _setPage(PenpotPage next) {
    _document = _document!.withPage(next);
    paths.sync();
  }

  // --- Selection ----------------------------------------------------------

  void select(Iterable<String> ids, {bool toggle = false}) {
    final next = toggle ? {..._selection} : <String>{};
    for (final id in ids) {
      if (toggle && next.contains(id)) {
        next.remove(id);
      } else {
        next.add(id);
      }
    }
    focus.sync();
    if (focus.isActive) next.removeWhere((id) => !focus.contains(id));
    if (setEquals(next, _selection)) return;
    if (_editingTextId != null && !next.contains(_editingTextId)) {
      stopTextEditing();
    }
    if (paths.shapeId != null && !next.contains(paths.shapeId)) paths.stop();
    if (!next.contains(crop.shape?.id)) crop.stop();
    if (next.length != 1 || !next.contains(grids.board?.id)) grids.stop();
    _selection = next;
    _reveal();
    notifyListeners();
  }

  /// Selects the next layer beside it, downwards in the list and from the top
  /// again at the end. [back] goes the other way round. Of several, the one
  /// selected first stays at first, as in Penpot.
  void selectSibling({bool back = false}) {
    final shape = page?[_selection.firstOrNull ?? ''];
    if (shape == null) return;
    if (_selection.length > 1) return select([shape.id]);
    final shown = shownPage!;
    final around = (shown[shape.parentId] ?? shown.root).children;
    final at = around.indexOf(shape.id);
    if (at < 0) return;
    // What is at the bottom of the list comes first in the file.
    select([around[(at + (back ? 1 : -1)) % around.length]]);
  }

  /// Selects everything next to the selection, without one everything that lies
  /// directly on the page. Locked and hidden layers are left out, as in Penpot.
  void selectAll() {
    final page = shownPage;
    if (page == null) return;
    final parents = {for (final shape in selectedShapes) shape.parentId};
    final parent = parents.length == 1 ? page[parents.single] : null;
    select([
      for (final id in (parent ?? page.root).children)
        if (page[id] case final shape? when !shape.hidden && !shape.blocked) id,
    ]);
  }

  /// Expands the layer list far enough to show the selection.
  void _reveal() {
    for (final id in _selection) {
      for (final ancestor in page!.ancestorsOf(id)) {
        _expanded.add(ancestor.id);
      }
    }
  }

  /// Children of the selection, like Enter in Penpot. For a single text or path
  /// editing starts, for an image cropping.
  void enterSelection() {
    if (isReadOnly) return;
    final shapes = selectedShapes;
    if (shapes.length == 1 && shapes.single.type == ShapeType.text) {
      startTextEditing(shapes.single.id);
      return;
    }
    if (shapes.length == 1 && shapes.single.type == ShapeType.path) {
      paths.start(shapes.single.id);
      return;
    }
    if (shapes.length == 1 &&
        shapes.single.children.isEmpty &&
        ImageCropper.canCrop(shapes.single)) {
      crop.start(shapes.single.id);
      return;
    }
    final children = [for (final shape in shapes) ...shape.children];
    if (children.isNotEmpty) select(children);
  }

  /// Parents of the selection, like Shift+Enter in Penpot.
  void leaveSelection() {
    final parents = {
      for (final shape in selectedShapes)
        if (shape.parentId != kRootId && focus.contains(shape.parentId))
          shape.parentId,
    };
    if (parents.isNotEmpty) select(parents);
  }

  void toggleExpanded(String id) {
    if (!_expanded.remove(id)) _expanded.add(id);
    notifyListeners();
  }

  // --- History ------------------------------------------------------------

  /// What follows every change: detach tokens and rearrange layouts. In this
  /// order, because what the layout calculates does not detach any token. At
  /// the end the guides follow their boards.
  static PenpotPage settle(PenpotPage before, PenpotPage changed) =>
      GuideEditor.follow(
        before,
        reflow(before, refreshBools(before, detachTokens(before, changed))),
      );

  /// Takes over changed shapes. Consecutive changes with the same [mergeKey]
  /// (dragging on a number field, arrow keys) become one step.
  void apply(String label, Map<String, Shape> changed, {String? mergeKey}) {
    final before = page;
    if (before == null || changed.isEmpty) return;
    _commit(
      label,
      before,
      settle(before, before.withShapes(changed)),
      mergeKey: mergeKey,
    );
    notifyListeners();
  }

  /// Records the step from [before] to [after] on the open page.
  void _commit(
    String label,
    PenpotPage before,
    PenpotPage after, {
    String? mergeKey,
    PenpotPage? left,
    bool isPlain = false,
  }) {
    final from = _document!.withPage(before);
    _record(
      label,
      from,
      from.withPage(after),
      after,
      mergeKey: mergeKey,
      left: left,
      isPlain: isPlain,
    );
  }

  /// Shows the state [to] with the page [show] and adds the step there to the
  /// history. If main components have changed, their copies on all pages catch
  /// up in the same step. [left] is the page before, if not given the one that
  /// is open. With [isPlain], nothing has to follow, see [_isPlain].
  void _record(
    String label,
    PenpotDocument from,
    PenpotDocument to,
    PenpotPage show, {
    String? mergeKey,
    PenpotPage? left,
    bool amends = false,
    bool isPlain = false,
  }) {
    if (_isFrozen || !_mayEdit) return;
    final next = isPlain
        ? to
        : syncCopies(
            from,
            settleVariants(
              from,
              renameComponents(
                from,
                withClonedComponents(to, _cloned, _foreign),
              ),
            ),
          );
    final index = to.pages.indexWhere((p) => identical(p, show));
    final keys = identical(from.entries, next.entries)
        ? const <String>{}
        : {
            for (final key in {...from.entries.keys, ...next.entries.keys})
              if (!identical(from.entries[key], next.entries[key])) key,
          };
    HistoryStand stand(PenpotDocument document, PenpotPage page) => (
      pages: document.pages,
      page: page,
      entries: {for (final key in keys) key: document.entries[key]},
    );
    final after = stand(next, next.pages[index]);
    final last = _undo.isEmpty ? null : _undo.last;
    final open = left ?? page!;
    if (last != null &&
        (amends || mergeKey != null && last.mergeKey == mergeKey) &&
        last != _savedAt &&
        keys.isEmpty &&
        identical(last.after.page, open)) {
      last.after = after;
    } else {
      final shown = from.latest(open);
      _push(HistoryEntry(label, stand(from, shown), after, mergeKey: mergeKey));
    }
    _document = next;
    _pageIndex = index;
    paths.sync();
  }

  void _push(HistoryEntry entry) {
    _redo.clear();
    _undo.add(entry);
    if (_undo.length > _historyLimit && !_batching && _blocks == 0) {
      _undo.removeAt(0);
    }
  }

  /// Open blocks, see [beginBlock].
  int _blocks = 0;
  HistoryEntry? _blockAfter;
  String _blockLabel = '';

  /// Everything up to the matching [endBlock] becomes one step in the history,
  /// even if time passes in between. Blocks may be nested.
  void beginBlock(String label) {
    if (_blocks++ > 0) return;
    _blockAfter = _undo.isEmpty ? null : _undo.last;
    _blockLabel = label;
  }

  void endBlock() {
    if (_blocks == 0 || --_blocks > 0) return;
    final mark = _blockAfter;
    _blockAfter = null;
    final start = mark == null ? 0 : _undo.lastIndexOf(mark) + 1;
    // Whoever has gone back further in the meantime no longer has the
    // beginning.
    if (mark == null || start > 0) {
      final steps = _undo.sublist(start);
      if (steps.length > 1) {
        final whole = HistoryEntry.merged(_blockLabel, steps);
        _undo.replaceRange(start, _undo.length, [whole]);
        if (_savedAt == steps.last) _savedAt = whole;
        notifyListeners();
      }
    }
    if (_undo.length > _historyLimit) {
      _undo.removeRange(0, _undo.length - _historyLimit);
    }
  }

  /// Runs [action] as if [ids] were selected. Afterwards the previous selection
  /// applies again, without what no longer exists.
  T withSelection<T>(Iterable<String> ids, T Function() action) {
    final kept = _selection;
    _selection = {...ids};
    try {
      return action();
    } finally {
      final current = page;
      _selection = {
        for (final id in kept)
          if (current?[id] != null) id,
      };
      notifyListeners();
    }
  }

  /// Newly copied main components → component that served as the template. They
  /// get their library entry with the step that inserts them.
  final Map<String, String> _cloned = {};

  /// Entries of such templates if they come from another file.
  final Map<String, Json> _foreign = {};

  bool _batching = false;

  /// Combines everything [action] changes on the page into one step in the
  /// history. If it throws an error, nothing has happened.
  T batch<T>(String label, T Function() action) {
    stopTextEditing();
    cancelInteraction();
    final before = _document;
    final index = _pageIndex;
    final selection = _selection;
    final undone = [..._redo];
    final depth = _undo.length;
    void rewind() => _undo.removeRange(depth, _undo.length);
    // A step can consist of smaller ones, it is only shortened at the end.
    final nested = _batching;
    _batching = true;
    try {
      final result = action();
      final after = _document;
      rewind();
      if (before != null && after != null && !identical(before, after)) {
        _record(label, before, after, page!, left: before.pages[index]);
      }
      return result;
    } on Object {
      rewind();
      _redo
        ..clear()
        ..addAll(undone);
      _document = before;
      _pageIndex = index;
      paths.sync();
      _selection = selection;
      rethrow;
    } finally {
      _batching = nested;
      if (_undo.length > _historyLimit && !nested && _blocks == 0) {
        _undo.removeAt(0);
      }
      notifyListeners();
    }
  }

  /// Creates [shape] in [parentId], at the very top if not specified. In a grid
  /// it goes into the next free cell.
  void insert(String label, Shape shape, String parentId) {
    final current = page;
    final parent = current?[parentId];
    if (current == null || parent == null) return;
    final index = parent.isFlex ? flowEnd(parent) : null;
    _replacePage(label, _withChild(current, parent, shape, index));
  }

  /// Replaces the whole page in one step, for rebuilds from `structure.dart`.
  void replacePage(
    String label,
    PenpotPage Function(PenpotPage page) edit, {
    String? mergeKey,
    Map<String, String> components = const {},
  }) {
    final current = page;
    if (current != null) {
      _cloned.addAll(components);
      _replacePage(label, edit(current), mergeKey: mergeKey);
    }
  }

  /// Replaces the whole document in one step, for changes that affect several
  /// pages or the library. No token is detached here, and [edit] arranges
  /// layouts itself.
  void replaceDocument(
    String label,
    PenpotDocument Function(PenpotDocument document) edit,
  ) {
    stopTextEditing();
    cancelInteraction();
    final from = _document;
    if (from == null) return;
    final to = edit(from);
    if (identical(from, to)) return;
    _record(label, from, to, to.pages[_pageIndex]);
    notifyListeners();
  }

  /// Like [replaceDocument], [edit] also gets the open page. New copies on it
  /// receive the values of their tokens afterwards.
  void changeDocument(
    String label,
    PenpotDocument Function(PenpotDocument document, PenpotPage page) edit,
  ) => replaceDocument(label, (document) {
    final open = page!;
    final next = edit(document, open);
    final now = next.latest(open);
    return identical(now, open) ? next : next.withPage(settleTokens(open, now));
  });

  /// Takes over [document], in which someone else has changed something. This
  /// is no step in the history. [carry] brings the own steps to the same state,
  /// so undo still only takes back own changes.
  void takeOver(
    PenpotDocument document,
    HistoryStand Function(HistoryStand stand) carry,
  ) {
    stopTextEditing();
    cancelInteraction();
    final open = page;
    if (open == null) return;
    for (final entry in history) {
      entry.rebase(carry);
    }
    _document = document;
    int find(String fileId) => document.pages.indexWhere(
      (page) => page.id == open.id && page.fileId == fileId,
    );
    // The file gets a new identifier when it is uploaded.
    final at = find(open.fileId);
    _pageIndex = math.max(0, at < 0 ? find(document.mainFileId) : at);
    if (page!.id != open.id) paths.stop();
    paths.sync();
    _selection = {
      for (final id in _selection)
        if (page![id] != null) id,
    };
    notifyListeners();
  }

  void undo() => _travel(1, back: true);

  void redo() => _travel(1, back: false);

  /// All steps, the oldest first, including those taken back.
  List<HistoryEntry> get history => [..._undo, ..._redo.reversed];

  /// This many of them currently apply. The last one is the current state.
  int get historyDepth => _undo.length;

  /// Forgets all steps. Whether something needs saving stays the same.
  void clearHistory() {
    cancelInteraction();
    _renamed = isDirty;
    _undo.clear();
    _redo.clear();
    _savedAt = null;
    notifyListeners();
  }

  /// Jumps to the state in which [depth] steps apply.
  void travelTo(int depth) {
    final way = depth.clamp(0, _undo.length + _redo.length) - _undo.length;
    if (way != 0) _travel(way.abs(), back: way < 0);
  }

  /// Replaces the page with a new state and arranges affected layouts.
  void _replacePage(String label, PenpotPage changed, {String? mergeKey}) {
    final before = page;
    if (before == null || identical(before, changed)) return;
    _commit(label, before, settle(before, changed), mergeKey: mergeKey);
    notifyListeners();
  }

  void _travel(int steps, {required bool back}) {
    if (!_mayEdit) return;
    cancelInteraction();
    _editingTextId = null;
    if (!(back ? canUndo : canRedo)) return;
    for (var i = 0; i < steps; i++) {
      _step(back: back);
    }
    notifyListeners();
  }

  void _step({required bool back}) {
    final entry = (back ? _undo : _redo).removeLast();
    (back ? _redo : _undo).add(entry);
    final next = back ? entry.before : entry.after;
    if (!identical(next.page, page) && next.page.id != page?.id) paths.stop();
    final document = _document!;
    _document = document.copyWith(
      pages: next.pages,
      entries: next.entries.isEmpty
          ? null
          : {
              for (final MapEntry(:key, :value) in document.entries.entries)
                if (!next.entries.containsKey(key)) key: value,
              for (final MapEntry(:key, :value) in next.entries.entries)
                key: ?value,
            },
    );
    _pageIndex = next.pages.indexWhere((p) => identical(p, next.page));
    paths.sync();
    _selection = {
      for (final id in _selection)
        if (next.page[id] != null) id,
    };
  }

  // --- Dragging on the canvas --------------------------------------------

  bool get isInteracting => _interactionBase != null;

  void beginInteraction() => _interactionBase ??= page;

  /// Shows a change until [commitInteraction] or [cancelInteraction] follows.
  /// [edit] gets the page from the start of dragging.
  void preview(PenpotPage Function(PenpotPage base) edit) {
    final base = _interactionBase;
    if (base == null) return;
    _setPage(settle(base, edit(base)));
    notifyListeners();
  }

  bool _trying = false;

  /// Shows what [update] would do to the selection, until [stopTrying]. Nothing
  /// is recorded.
  void trySelected(Shape Function(Shape shape) update) {
    if (!_trying && isInteracting) return;
    _trying = true;
    beginInteraction();
    preview(
      (base) => base.withShapes({
        for (final id in _selection)
          if (base[id] case final shape?) id: update(shape),
      }),
    );
  }

  void stopTrying() {
    if (!_trying) return;
    _trying = false;
    cancelInteraction();
  }

  /// Whole units, at high magnification also half ones.
  Offset snapped(Offset p) {
    if (!snapping.onPixels) return p;
    final step = camera.value.zoom >= 8 ? 0.5 : 1.0;
    return Offset(
      (p.dx / step).roundToDouble() * step,
      (p.dy / step).roundToDouble() * step,
    );
  }

  /// Preview, always relative to the state before dragging.
  ///
  /// With [pointer], the selection moves into the board under the pointer,
  /// already while dragging. Otherwise it would disappear behind the edge of
  /// the old one. In a layout it gets the place under the pointer, and the
  /// neighbors move aside.
  void dragSelectionBy(Offset delta, {Offset? pointer}) {
    final base = _interactionBase;
    if (base == null) return;
    if (_glidedBy(base, delta, pointer) case final step?) {
      _glided = (
        delta: delta,
        pointer: pointer,
        glide: step.glide,
        way: step.way,
        rest: step.rest,
      );
      _landing = null;
      _setPage(step.glide.by(step.way));
    } else {
      _glided = null;
      _drag(base, delta, pointer);
    }
    notifyListeners();
  }

  /// Fewer shapes than this are always worked out while they are dragged.
  @visibleForTesting
  int glidesFrom = 300;

  /// What moves as a whole in this dragging, with what it was found for. For
  /// every board that it gets into on the way, `landings` has the page with the
  /// selection in there, in a layout one for every place.
  ({
    PenpotPage base,
    Set<String> selection,
    PageGlide? glide,
    Map<Object, PageGlide?> landings,
  })?
  _gliding;

  /// The last step, if it was only shown that way. When let go, the selection
  /// moves by `rest`, in a layout not at all.
  ({
    Offset delta,
    Offset? pointer,
    PageGlide glide,
    Offset way,
    Offset rest,
  })?
  _glided;

  /// How a large selection just moves as a whole in this step, `null` if the
  /// step has to be worked out.
  ({PageGlide glide, Offset way, Offset rest})? _glidedBy(
    PenpotPage base,
    Offset delta,
    Offset? pointer,
  ) {
    if (!identical(_gliding?.base, base) ||
        !identical(_gliding?.selection, _selection)) {
      _gliding = (
        base: base,
        selection: _selection,
        glide: _glideOf(base),
        landings: {},
      );
    }
    final (glide: home, :landings, base: _, selection: _) = _gliding!;
    if (home == null) return null;
    var glide = home;
    final leaving = <String>{};
    if (pointer != null && delta != Offset.zero) {
      final target = _targetAt(base, pointer);
      final heading = _headingFor(base, target);
      if (heading.isNotEmpty) {
        final place = _placeAt(base, target, pointer);
        final into = landings.putIfAbsent((
          target.id,
          place.index,
          place.cell,
        ), () => _glideInto(base, home, heading, target, place));
        if (into == null) return null;
        glide = into;
        leaving.addAll([
          for (final shape in heading)
            if (shape.parentId != target.id) shape.id,
        ]);
      }
    }

    // The same as in `_drag` and `_lifted`.
    Offset? way;
    var isLifted = false;
    for (final id in glide.roots) {
      final (root, rests) = (base[id]!, glide.origin[id]!);
      final Offset own;
      if (pointer != null && _inLayout(glide.origin, rests)) {
        if (moveBlocker(root, on: base) != null) return null;
        own = root.bounds.topLeft + delta - rests.bounds.topLeft;
        isLifted = true;
      } else if (_inLayout(base, root) && !leaving.contains(id)) {
        return null;
      } else {
        own = snapping.wayOf(root.bounds, delta);
      }
      if (way != null && (own - way).distanceSquared > 1e-12) return null;
      way ??= own;
    }
    if (way == null || way == Offset.zero) return null;
    return (glide: glide, way: way, rest: isLifted ? Offset.zero : way);
  }

  /// [home] with [heading] in [target], still where it was on the page. `null`
  /// if something there depends on how far it is moved.
  PageGlide? _glideInto(
    PenpotPage base,
    PageGlide home,
    List<Shape> heading,
    Shape target,
    ({int? index, ({int row, int column})? cell}) place,
  ) {
    final homes = [target, ...base.ancestorsOf(target.id)];
    if (homes.any((s) => !s.isRoot && s.type != ShapeType.frame)) return null;
    final landing = settle(
      base,
      relocateShapes(
        base,
        {for (final shape in heading) shape.id},
        target.id,
        index: place.index,
        cell: place.cell,
      ),
    );
    return PageGlide(landing, home.roots);
  }

  /// `null` if the selection is small, or if anything beside it follows.
  PageGlide? _glideOf(PenpotPage base) {
    final roots = _topmost(base);
    if (roots.isEmpty || roots.any((s) => _shapeBlocker(s) != null)) {
      return null;
    }
    for (final root in roots) {
      final tokens = asJson(root.json['appliedTokens']);
      if (root.isCopy && !root.isComponentRoot ||
          tokens != null &&
              (tokens.containsKey('x') || tokens.containsKey('y')) ||
          base.ancestorsOf(root.id).any((a) => a.type != ShapeType.frame)) {
        return null;
      }
    }
    final glide = PageGlide(base, [for (final root in roots) root.id]);
    if (glide.ids.length < glidesFrom) return null;
    final guides = asJson(base.meta['guides'])?.values ?? const [];
    final isGuided = guides.any(
      (guide) => glide.ids.contains(asJson(guide)?['frameId']),
    );
    return isGuided ? null : glide;
  }

  /// Whether nothing else changes when [glide] moves: it is on the page or in
  /// ordinary boards, and no component or variant has it as a part.
  static bool _isPlain(PageGlide glide) => glide.roots.every(
    (id) =>
        !_inLayout(glide.origin, glide.origin[id]!) &&
        glide.origin
            .ancestorsOf(id)
            .every(
              (above) =>
                  above.type == ShapeType.frame &&
                  !above.isMainComponent &&
                  !above.isCopy &&
                  !above.isVariantContainer,
            ),
  );

  /// The selection moved by [delta], if it is large and nothing else changes.
  PenpotPage? _glidedOn(PenpotPage current, Offset delta) {
    if (_interactionBase != null || delta == Offset.zero) return null;
    final glide = _glideOf(current);
    if (glide == null || !_isPlain(glide)) return null;
    return current.glidedOn(glide.roots, delta) ?? glide.by(delta);
  }

  /// Works out the last step if it was only shown. `true` if it can stay that
  /// way, see [_isPlain].
  bool _settleGlide() {
    final (base, last) = (_interactionBase, _glided);
    _gliding = null;
    _glided = null;
    if (base == null || last == null) return false;
    if (_interactionOrigin == null &&
        identical(last.glide.origin, base) &&
        last.rest == last.way &&
        _isPlain(last.glide)) {
      return true;
    }
    _drag(base, last.delta, last.pointer);
    // So that nobody has to compare thousands of shapes afterwards.
    final known = last.glide.recognized(_landing ?? page!, last.rest);
    _landing = null;
    _setPage(known);
    return false;
  }

  /// Where the selection goes with the pointer at [pointer].
  Shape _targetAt(PenpotPage base, Offset pointer) => drawingParentAt(
    base,
    pointer,
    except: _selection,
    intoVariants: _topmost(base).every((s) => s.isMainComponent),
  );

  void _drag(PenpotPage base, Offset delta, Offset? pointer) {
    final free = _freeRoots(base);
    if (pointer == null || delta == Offset.zero) {
      _landing = null;
      _setPage(
        settle(
          base,
          base.withShapes(_translated(base, free, delta, dragged: true)),
        ),
      );
    } else {
      final target = _targetAt(base, pointer);
      final leaving = _headingFor(base, target);
      final moved = base.withShapes(
        _translated(
          base,
          [
            ...free,
            // When dragged out of a layout, the position under the pointer
            // counts.
            for (final shape in leaving)
              if (_inLayout(base, shape) && shape.parentId != target.id) shape,
          ],
          delta,
          dragged: true,
        ),
      );
      final place = _placeAt(base, target, pointer);
      final landing = settle(
        base,
        relocateShapes(
          moved,
          {for (final shape in leaving) shape.id},
          target.id,
          index: place.index,
          cell: place.cell,
        ),
      );
      _landing = landing;
      _setPage(_lifted(base, landing, delta));
    }
  }

  /// State after letting go, if it differs from the preview. While dragging,
  /// the selection sticks to the pointer, afterwards it jumps to its place in
  /// the layout.
  PenpotPage? _landing;

  /// Part of the selection that lands in [target] while dragging.
  List<Shape> _headingFor(PenpotPage base, Shape target) {
    String boardOf(Shape shape) {
      for (final ancestor in base.ancestorsOf(shape.id)) {
        if (ancestor.type == ShapeType.frame) return ancestor.id;
      }
      return kRootId;
    }

    return [
      for (final shape in _topmost(base))
        // Within the same layout it is only about the order.
        if ((boardOf(shape) != target.id || _inLayout(base, shape)) &&
            moveBlocker(shape, on: base) == null &&
            _relocateBlocker(base, shape, target) == null)
          shape,
    ];
  }

  /// Lifts what lands in a layout to the pointer for the preview.
  PenpotPage _lifted(PenpotPage base, PenpotPage landing, Offset delta) {
    final changed = <String, Shape>{};
    for (final root in _topmost(base)) {
      final settled = landing[root.id];
      if (settled == null ||
          !_inLayout(landing, settled) ||
          moveBlocker(root, on: base) != null) {
        continue;
      }
      final shift = root.bounds.topLeft + delta - settled.bounds.topLeft;
      if (shift == Offset.zero) continue;
      for (final shape in landing.subtreeOf(root.id)) {
        changed[shape.id] = shape.translated(shift.dx, shift.dy);
      }
    }
    return landing.withShapes(changed);
  }

  static bool _inLayout(PenpotPage page, Shape shape) =>
      (page[shape.parentId]?.hasLayout ?? false) && shape.inFlow;

  /// Records the dragging as a step. With [continues] it belongs to the
  /// previous step, if that one has the same [mergeKey].
  void commitInteraction(
    String label, {
    String? mergeKey,
    bool continues = false,
  }) {
    final isPlain = _settleGlide();
    final base = _interactionOrigin?.page ?? _interactionBase;
    final landing = _landing;
    snapping.reset();
    _interactionBase = null;
    _interactionOrigin = null;
    _rotatedFrame = null;
    _landing = null;
    if (landing != null) _setPage(landing);
    final current = page;
    if (base == null || current == null || identical(base, current)) return;
    _commit(
      label,
      base,
      current,
      mergeKey: mergeKey,
      left: continues ? base : null,
      isPlain: isPlain,
    );
    _reveal();
    notifyListeners();
    if (_refitsLater) refitTexts();
  }

  void cancelInteraction() {
    snapping.reset();
    guides.cancel();
    final origin = _interactionOrigin;
    final base = origin?.page ?? _interactionBase;
    _interactionBase = null;
    _interactionOrigin = null;
    _gliding = null;
    _glided = null;
    _rotatedFrame = null;
    _landing = null;
    _draft = null;
    if (origin != null) _selection = origin.selection;
    if (base == null || identical(base, page)) return;
    _setPage(base);
    notifyListeners();
  }

  // --- Moving -------------------------------------------------------------

  /// Why a shape can neither be rotated nor resized, otherwise `null`.
  static String? _shapeBlocker(Shape shape) =>
      shape.blocked ? tr('Locked') : null;

  /// Why a shape cannot be dragged, otherwise `null`.
  ///
  /// In a layout, dragging changes the order. In a component copy, the order
  /// belongs to the template.
  String? moveBlocker(Shape shape, {PenpotPage? on}) {
    final current = on ?? page;
    if (current == null) return null;
    final reason = _shapeBlocker(shape);
    if (reason != null || !_inLayout(current, shape)) return reason;
    final fixedOrder = current.ancestorsOf(shape.id).any((a) => a.isCopy);
    return fixedOrder ? tr('The layout sets the position') : null;
  }

  /// Why X and Y cannot be set, otherwise `null`.
  String? positionBlocker(Shape shape) {
    final current = page;
    if (current == null) return null;
    return _shapeBlocker(shape) ??
        (_inLayout(current, shape) ? tr('The layout sets the position') : null);
  }

  void moveSelectionBy(Offset delta, {String? mergeKey}) {
    final current = page;
    if (current == null) return;
    if (_glidedOn(current, delta) case final moved?) {
      _commit(
        tr('Move'),
        current,
        moved,
        mergeKey: _keyed(mergeKey),
        isPlain: true,
      );
      return notifyListeners();
    }
    apply(
      tr('Move'),
      _translated(current, _freeRoots(current), delta),
      mergeKey: _keyed(mergeKey),
    );
  }

  /// Where [shape] is, counted from its board.
  Offset positionOf(Shape shape) {
    final board = page?['${shape.form.json['frameId']}'];
    return shape.bounds.topLeft -
        (board == null || board.isRoot ? Offset.zero : board.selrect.topLeft);
  }

  /// Puts each of the selected shapes at [x] or [y], see [positionOf].
  void moveEachTo({double? x, double? y, String? mergeKey}) {
    final current = page;
    if (current == null) return;
    apply(
      tr('Move'),
      moveShapes(current, _freeRoots(current), (root) {
        final at = positionOf(root);
        return Offset(x == null ? 0 : x - at.dx, y == null ? 0 : y - at.dy);
      }),
      mergeKey: _keyed(mergeKey),
    );
  }

  /// Arrow keys. If the whole selection is in layouts, it moves on by one
  /// position or cell there, otherwise it moves by [delta].
  void nudgeSelection(Offset delta) {
    final current = page;
    if (current == null || _selection.isEmpty) return;
    final shapes = _topmost(current);
    if (!shapes.every((s) => _inLayout(current, s))) {
      moveSelectionBy(delta, mergeKey: 'nudge');
      return;
    }
    final byParent = <String, Set<String>>{};
    for (final shape in shapes) {
      if (moveBlocker(shape) == null) {
        byParent.putIfAbsent(shape.parentId, () => {}).add(shape.id);
      }
    }
    final grids = {
      for (final MapEntry(key: id, value: ids) in byParent.entries)
        if (current[id]!.isGrid) id: stepInGrid(current[id]!, ids, delta),
    };
    _applyOrder(tr('Reorder'), {
      for (final MapEntry(key: id, value: ids) in byParent.entries)
        if (!grids.containsKey(id))
          id: stepInFlow(
            current[id]!,
            ids,
            forward: delta.dx > 0 || delta.dy > 0,
          ),
    }, also: grids);
  }

  /// Takes over new orders per parent.
  void _applyOrder(
    String label,
    Map<String, List<String>> orders, {
    Map<String, Shape> also = const {},
  }) {
    final current = page!;
    apply(label, {
      for (final board in also.values)
        if (!identical(board, current[board.id])) board.id: board,
      for (final MapEntry(key: id, value: children) in orders.entries)
        if (!listEquals(children, current[id]!.children))
          id: current[id]!.patched({'shapes': children}),
    });
  }

  /// Part of the selection whose position is not determined by a layout.
  List<Shape> _freeRoots(PenpotPage base) => [
    for (final shape in _topmost(base))
      if (_shapeBlocker(shape) == null && !_inLayout(base, shape)) shape,
  ];

  /// With [dragged], each of the [roots] lands on whole units on its own, if
  /// snapping to pixels is turned on.
  Map<String, Shape> _translated(
    PenpotPage base,
    Iterable<Shape> roots,
    Offset delta, {
    bool dragged = false,
  }) => moveShapes(
    base,
    roots,
    (root) => dragged ? snapping.wayOf(root.bounds, delta) : delta,
  );

  // --- Aligning -----------------------------------------------------------

  /// Several are aligned to each other, a single one in its parent.
  bool get canAlign {
    final current = page;
    if (current == null) return false;
    final shapes = _topmost(current);
    return _freeRoots(current).isNotEmpty &&
        (shapes.length > 1 || shapes.single.parentId != kRootId);
  }

  bool get canDistribute {
    final current = page;
    return current != null &&
        _topmost(current).length > 2 &&
        _freeRoots(current).isNotEmpty;
  }

  void alignSelection(AlignEdge edge) {
    cancelInteraction();
    final current = page;
    if (current == null) return;
    _moveEach(tr('Align'), alignedBy(current, _topmost(current), edge));
  }

  void distributeSelection({required bool horizontal}) {
    cancelInteraction();
    final current = page;
    if (current == null) return;
    _moveEach(
      tr('Distribute'),
      distributedBy(_topmost(current), horizontal: horizontal),
    );
  }

  /// Moves every shape by its own offset. What a layout arranges stays where it
  /// is, but counts for the common frame.
  void _moveEach(String label, Map<String, Offset> deltas) {
    final current = page!;
    var next = current;
    for (final shape in _freeRoots(current)) {
      final delta = deltas[shape.id] ?? Offset.zero;
      if (delta.distance < 1e-6) continue;
      next = next.withShapes(_translated(next, [next[shape.id]!], delta));
    }
    if (!identical(next, current)) _replacePage(label, next);
  }

  // --- Flipping -----------------------------------------------------------

  /// Flips the selection at its center.
  void flipSelection({required bool horizontal}) {
    cancelInteraction();
    final current = page;
    if (current == null) return;
    final roots = [
      for (final shape in _topmost(current))
        if (_shapeBlocker(shape) == null && !shape.isVariantContainer) shape,
    ];
    apply(
      horizontal ? tr('Flip horizontal') : tr('Flip vertical'),
      flipShapes(current, roots, horizontal: horizontal),
    );
  }

  // --- Resizing -----------------------------------------------------------

  /// Makes the selected boards as large as their content. [boundsOf] provides
  /// the area of a child on the canvas.
  void fitBoards(Rect Function(Shape board, Shape child) boundsOf) {
    final current = page;
    if (current == null) return;
    final changed = <String, Shape>{};
    for (final shape in _topmost(current)) {
      if (shape.type != ShapeType.frame || resizeBlocker(shape) != null) {
        continue;
      }
      changed.addAll(
        fitBoard(current, shape, (child) => boundsOf(shape, child)),
      );
    }
    apply(tr('Resize to fit content'), changed);
  }

  /// Whether the selected boards appear in Penpot's view mode. No link leads to
  /// a hidden board there any more.
  void showBoardsInViewer(bool show) {
    final current = page;
    if (current == null) return;
    final boards = {
      for (final shape in selectedShapes)
        if (shape.type == ShapeType.frame) shape.id,
    };
    final changed = <String, Shape>{
      for (final id in boards)
        id: current[id]!.patched({'hideInViewer': !show}),
    };
    if (!show) {
      for (final shape in current.objects.having(ShapeTrait.interactions)) {
        final links = asJsonList(shape.json['interactions']);
        final kept = [
          for (final link in links)
            if (!boards.contains(link['destination'])) link,
        ];
        if (kept.length < links.length) {
          changed[shape.id] = (changed[shape.id] ?? shape).patched({
            'interactions': kept,
          });
        }
      }
    }
    apply(tr('Show in view mode'), changed);
  }

  /// Why a shape cannot be resized, otherwise `null`.
  String? resizeBlocker(Shape shape) {
    final current = page;
    if (current == null) return null;
    return _shapeBlocker(shape);
  }

  /// Frame for handles and resizing. It turns along when rotating, otherwise it
  /// would keep jumping to the new bounds with several shapes.
  SelectionFrame? get selectionFrame {
    final current = page;
    return _rotatedFrame ??
        (current == null ? null : SelectionFrame.of(_topmost(current)));
  }

  bool get canResizeSelection {
    final shapes = selectedShapes;
    return !isReadOnly &&
        shapes.isNotEmpty &&
        shapes.every((s) => resizeBlocker(s) == null);
  }

  /// Preview while dragging a handle, relative to the state before dragging.
  void dragHandleBy(
    ResizeHandle handle,
    Offset delta, {
    bool keepRatio = false,
    bool fromCenter = false,
  }) {
    final base = _interactionBase;
    if (base == null) return;
    final roots = _topmost(base);
    final frame = SelectionFrame.of(roots);
    if (frame == null) return;
    final locked = roots.length == 1 && roots.single.keepsRatio;
    final both = keepRatio || locked || scalesContent;
    Rect dragged({required bool onPixels}) => frame.dragged(
      handle,
      delta,
      keepRatio: both,
      fromCenter: fromCenter,
      onPixels: onPixels,
    );
    var resized = resizeShapes(
      base,
      roots,
      before: frame.corners,
      after: frame.cornersFor(dragged(onPixels: snapping.onPixels)),
      content: scalesContent
          ? dragged(onPixels: false).longestSide / frame.rect.longestSide
          : null,
    );
    if (snapping.onPixels && roots.length > 1) {
      resized = settleResized(base.withShapes(resized), roots, resized);
    }
    // Rounding changes both axes, only the dragged one was set by hand.
    final changed = finishResize(
      base,
      resized,
      roots,
      width: both || handle.dx != 0,
      height: both || handle.dy != 0,
    );
    _setPage(settle(base, base.withShapes(changed)));
    notifyListeners();
  }

  /// Resizing also enlarges fonts, strokes and distances, the mode
  /// “proportional scale” from Penpot.
  bool get scalesContent => _scalesContent;
  bool _scalesContent = false;
  set scalesContent(bool value) {
    if (value == _scalesContent || value && isReadOnly) return;
    if (value) {
      stopTextEditing();
      paths.stop();
      crop.stop();
      grids.stop();
      if (_tool != EditorTool.select) tool = EditorTool.select;
    }
    _scalesContent = value;
    notifyListeners();
  }

  /// What can be scaled this way. A variant set follows its content.
  List<Shape> get scalableShapes {
    final current = page;
    return current == null
        ? const []
        : [
            for (final shape in _topmost(current))
              if (!shape.isVariantContainer && resizeBlocker(shape) == null)
                shape,
          ];
  }

  /// Enlarges the selection with its content by [factor]. The point [anchor] of
  /// its frame stays where it is. `scale-selected` in Penpot.
  void scaleSelection(double factor, Alignment anchor) {
    final current = page;
    final roots = scalableShapes;
    if (current == null ||
        roots.isEmpty ||
        factor <= 0 ||
        (factor - 1).abs() < 1e-4) {
      return;
    }
    final box = roots
        .map((shape) => shape.bounds)
        .reduce((a, b) => a.expandToInclude(b));
    final fixed = anchor.withinRect(box);
    final after = Rect.fromPoints(
      fixed + (box.topLeft - fixed) * factor,
      fixed + (box.bottomRight - fixed) * factor,
    );
    apply(
      tr('Scale'),
      finishResize(
        current,
        resizeShapes(
          current,
          roots,
          before: Shape.cornersOf(box, Matrix2D.identity),
          after: Shape.cornersOf(after, Matrix2D.identity),
          content: factor,
        ),
        roots,
      ),
    );
  }

  /// Sets the size of every selected shape, the top left corner stays.
  void resizeEach(
    String label,
    Size Function(Shape shape) size, {
    String? mergeKey,
  }) {
    final current = page;
    if (current == null) return;
    final changed = <String, Shape>{};
    final roots = _topmost(
      current,
    ).where((s) => resizeBlocker(s) == null).toList();
    for (final shape in roots) {
      final frame = SelectionFrame(shape.selrect, shape.matrix);
      final next = size(shape);
      changed.addAll(
        resizeShapes(
          current,
          [shape],
          before: frame.corners,
          after: frame.cornersFor(
            frame.rect.topLeft &
                Size(next.width.clamp(0.01, 1e6), next.height.clamp(0.01, 1e6)),
          ),
        ),
      );
    }
    apply(
      label,
      finishResize(current, changed, roots),
      mergeKey: _keyed(mergeKey),
    );
  }

  List<Shape> get topmostSelected => switch (page) {
    null => const [],
    final current => _topmost(current),
  };

  /// Selection without shapes whose ancestor is selected as well.
  List<Shape> _topmost(PenpotPage base) => [
    for (final id in _selection)
      if (base[id] case final shape?
          when !base.ancestorsOf(id).any((a) => _selection.contains(a.id)))
        shape,
  ];

  /// Splits the selection into what [blocker] allows and a message about the
  /// rest.
  ({List<Shape> shapes, String? notice}) _allowed(
    PenpotPage base,
    String? Function(Shape shape) blocker,
  ) {
    final shapes = <Shape>[];
    String? notice;
    for (final shape in _topmost(base)) {
      final reason = blocker(shape);
      if (reason == null) {
        shapes.add(shape);
      } else {
        notice = tr('“{0}” was left as it is: {1}', [shape.name, reason]);
      }
    }
    return (shapes: shapes, notice: notice);
  }

  // --- Rotating -----------------------------------------------------------

  bool get canRotateSelection {
    final shapes = selectedShapes;
    final current = page;
    return current != null &&
        shapes.isNotEmpty &&
        shapes.every((s) => _shapeBlocker(s) == null);
  }

  /// Preview while rotating around the common center, relative to the state
  /// before.
  void dragRotationBy(double degrees) {
    final base = _interactionBase;
    if (base == null) return;
    final roots = _topmost(base);
    final frame = SelectionFrame.of(roots);
    if (frame == null) return;
    final center = frame.matrix.apply(frame.rect.center);
    _rotatedFrame = SelectionFrame(
      frame.rect,
      Matrix2D.rotation(degrees).around(center).multiply(frame.matrix),
    );
    _setPage(
      settle(
        base,
        base.withShapes(
          rotateShapes(base, roots, (_) => degrees, center: center),
        ),
      ),
    );
    notifyListeners();
  }

  /// Sets the angle of every selected shape, rotated around its center.
  void rotateEach(double degrees, {String? mergeKey}) {
    final current = page;
    if (current == null) return;
    final roots = _topmost(current).where((s) => _shapeBlocker(s) == null);
    apply(
      tr('Rotate'),
      rotateShapes(current, roots, (shape) => degrees - shape.rotation),
      mergeKey: _keyed(mergeKey),
    );
  }

  // --- Duplicating --------------------------------------------------------

  /// Duplicates the selection in place, boards beside it. Returns a message if
  /// something was not possible.
  String? duplicateSelection() {
    stopTextEditing();
    cancelInteraction();
    final document = _document;
    final current = page;
    if (document == null || current == null) return null;
    // Next to a variant another one is created, as in Penpot.
    if (selectedShapes.every((s) => s.json['variantId'] != null) &&
        variants.canAdd) {
      variants.add();
      return null;
    }
    final (:shapes, :notice) = _allowed(
      current,
      (s) => duplicateBlocker(document, current, s),
    );
    if (shapes.isEmpty) return notice;
    final first = inPaintOrder(current, {
      for (final shape in shapes) shape.id,
    }).first;
    final copy = cloneShapes(
      current,
      source: current,
      originals: shapes,
      delta: _duplicateOffset(current, first),
    );
    _cloned.addAll(copy.components);
    _replacePage(tr('Duplicate'), copy.page);
    _lastDuplicate = (original: first.id, copy: copy.ids.first);
    select(copy.ids);
    return notice;
  }

  /// `calc-duplicate-delta` from Penpot. If you moved the last copy and
  /// duplicate again, you get the same distance again.
  Offset _duplicateOffset(PenpotPage current, Shape first) {
    final last = _lastDuplicate;
    final original = current[last?.original ?? ''];
    final copy = current[last?.copy ?? ''];
    if (original != null &&
        copy != null &&
        (first.id == original.id || first.id == copy.id)) {
      return copy.selrect.topLeft * 2 -
          original.selrect.topLeft -
          first.selrect.topLeft;
    }
    return first.type == ShapeType.frame && !first.isComponentRoot
        ? Offset(first.selrect.width + 50, 0)
        : Offset.zero;
  }

  /// Starts dragging with a copy of the selection, the original stays.
  ///
  /// For this, the copy from grids and variants first lands on the page, and in
  /// the board under the pointer while dragging.
  String? beginDuplicateDrag() {
    cancelInteraction();
    final document = _document;
    final current = page;
    if (document == null || current == null) return null;
    final (:shapes, :notice) = _allowed(
      current,
      (s) => duplicateBlocker(document, current, s),
    );
    if (shapes.isEmpty) return notice;
    bool bound(Shape s) {
      final parent = current[s.parentId];
      // In the grid, a column would be added for the copy first otherwise.
      return parent != null && (parent.isVariantContainer || parent.isGrid);
    }

    final free = inPaintOrder(current, {
      for (final shape in shapes)
        if (!bound(shape)) shape.id,
    });
    final beside = cloneShapes(
      current,
      source: current,
      originals: free,
      delta: Offset.zero,
    );
    final onPage = cloneShapes(
      beside.page,
      source: current,
      originals: shapes.where(bound),
      delta: Offset.zero,
      into: beside.page.root,
    );
    _cloned
      ..addAll(beside.components)
      ..addAll(onPage.components);
    _interactionOrigin = (page: current, selection: _selection);
    final copied = settle(current, onPage.page);
    _interactionBase = copied;
    _setPage(copied);
    _selection = {...beside.ids, ...onPage.ids};
    if (free.isNotEmpty) {
      _lastDuplicate = (original: free.first.id, copy: beside.ids.first);
    }
    notifyListeners();
    return notice;
  }

  // --- Clipboard ----------------------------------------------------------

  bool get canPaste => _clipboard != null && !_clipboard!.isProps;

  /// The copied shapes for the system clipboard. Penpot in the browser can
  /// paste them that way. If something else is there when pasting, someone else
  /// was more recent.
  String? get clipboardText => _clipboard?.text;

  /// Whether [clipboardText] contains the shapes and not only their names.
  bool get clipboardFitsPenpot => _clipboard?.fitsPenpot ?? true;

  /// The words of all texts in the selection, one line per text.
  String get selectedWords => [
    if (page case final page?)
      for (final root in selectedShapes)
        for (final shape in page.subtreeOf(root.id))
          if (shape.type == ShapeType.text) plainText(shape),
  ].join('\n');

  bool get hasSelectedWords => _holds(
    'words',
    (page, shapes) => shapes.any(
      (root) => page
          .subtreeOf(root.id)
          .any((s) => s.type == ShapeType.text && plainText(s).isNotEmpty),
    ),
  );

  /// What of [text] from the clipboard fits into a text: of copied layers only
  /// the words, everything else unchanged.
  String wordsIn(String text) =>
      _isLayers(text) ? plainContent(_textsIn(text)?.content) : text;

  bool _isLayers(String text) =>
      text.isNotEmpty && (_clipboard?.text == text || isPenpotClipboard(text));

  /// The texts among copied layers.
  PenpotText? _textsIn(String text) {
    PenpotText? of(PenpotPage page, Set<String> ids) => switch (joinedTexts(
      page,
      ids,
    )) {
      null => null,
      final content => (content: content, fileId: page.fileId, teamId: null),
    };
    if (_clipboard case final clip? when clip.text == text) {
      return clip.isProps ? null : of(clip.page, clip.ids);
    }
    if (isPenpotProps(text) || isPenpotNodes(text)) return null;
    try {
      final (document: _, :page, :ids) = readPenpotClipboard(text);
      return of(page, ids);
    } on PenpotFormatException {
      return null;
    }
  }

  /// Text with its styles from the clipboard of the system: copied inside a
  /// text, here or in Penpot, or as layers. `null` if there is none.
  ///
  /// As in Penpot, other programs only bring words, see [textOfHtml].
  Json? styledTextIn({String text = '', String html = ''}) {
    final document = _document;
    final current = page;
    final found =
        readPenpotText(html) ?? (_isLayers(text) ? _textsIn(text) : null);
    return document == null || current == null || found == null
        ? null
        : cleanText(
            found,
            document: document,
            fileId: current.fileId,
            fonts: fonts,
          );
  }

  /// The characters from [start] to [end] of the text [id] for the clipboard:
  /// the words, and HTML that takes their styles to Penpot.
  ({String text, String html})? copyText(String id, int start, int end) {
    final current = page;
    final content = asJson(current?[id]?.json['content']);
    if (current == null || content == null || start >= end) return null;
    final part = sliceContent(content, start, end);
    final text = plainContent(part);
    return (
      text: text,
      html: writePenpotText(
        text,
        part,
        fileId: current.fileId,
        teamId: fonts.teamId,
      ),
    );
  }

  /// Remembers the current state of the selection. Pages are immutable, so
  /// later changes to the original do not matter.
  String? copySelection() {
    final document = _document;
    final current = page;
    if (document == null || current == null) return null;
    final (:shapes, :notice) = _allowed(
      current,
      (s) => copyBlocker(document, current, s),
    );
    if (shapes.isEmpty) return notice;
    _clipboard = _Clip(
      _session,
      document,
      withLooseParts(document, current, shapes),
      {for (final shape in shapes) shape.id},
    );
    notifyListeners();
    return notice;
  }

  String? cutSelection() {
    cancelInteraction();
    final current = page;
    if (current == null) return null;
    final before = _clipboard;
    _clipboard = null;
    final notice = copySelection();
    final copied = _clipboard;
    if (copied == null) {
      _clipboard = before;
      return notice;
    }
    select(copied.ids);
    return deleteSelection() ?? notice;
  }

  /// Pastes the copied shapes by the rules from `clipboard.cljs`.
  ///
  /// [at] is the position under the pointer. Without a pointer, the center of
  /// [visible] counts, the visible part. With [replace] they take the place of
  /// the selected element.
  String? paste({
    required Offset? at,
    required Rect visible,
    bool replace = false,
  }) {
    final clip = _clipboard;
    stopTextEditing();
    cancelInteraction();
    final current = page;
    if (clip == null || current == null || clip.isProps) return null;
    if (!identical(clip.session, _session)) {
      return pasteFrom(
        clip.document,
        clip.page,
        clip.ids,
        at,
        visible,
        replace: replace,
      );
    }
    final originals = inPaintOrder(clip.page, clip.ids);
    if (replace && _selection.length == 1) {
      final reason = _swapBlocker(clip.page, originals);
      if (reason == null) _pasteInstead(clip.page, originals);
      return reason;
    }
    _insertCopies(tr('Paste'), clip.page, originals, at, visible);
    return null;
  }

  /// Pastes [ids] from [source], a page of the other file [from]. Returns a
  /// notice if something had to change on the way.
  String? pasteFrom(
    PenpotDocument from,
    PenpotPage source,
    Set<String> ids,
    Offset? at,
    Rect visible, {
    bool replace = false,
  }) {
    stopTextEditing();
    cancelInteraction();
    if (page == null || ids.isEmpty) return null;
    final moved = transferShapes(
      from: from,
      source: source,
      ids: ids,
      to: _document!,
      fileId: page!.fileId,
    );
    final originals = inPaintOrder(moved.source, ids);
    final swaps = replace && _selection.length == 1;
    if (swaps) {
      final reason = _swapBlocker(
        moved.source,
        originals,
        asMains: moved.mains.isNotEmpty,
      );
      if (reason != null) return reason;
    }
    batch(tr('Paste'), () {
      _document = moved.document;
      if (swaps) {
        _pasteInstead(
          moved.source,
          originals,
          foreignMains: moved.mains,
          from: from,
        );
      } else {
        _insertCopies(
          tr('Paste'),
          moved.source,
          originals,
          at,
          visible,
          foreignMains: moved.mains,
          from: from,
        );
      }
    });
    return switch (moved.detached) {
      0 => null,
      1 => tr(
        'One copy is now detached from its component, which does not exist '
        'in this file.',
      ),
      final count => tr(
        '{0} copies are now detached from their components, which do not '
        'exist in this file.',
        [count],
      ),
    };
  }

  // Copy properties: appearance, layout and font without the shape.

  bool get canCopyProps => _selection.length == 1;

  void copyProps() {
    final document = _document;
    final current = page;
    if (document == null || current == null || !canCopyProps) return;
    _clipboard = _Clip(_session, document, current, {
      _selection.single,
    }, isProps: true);
    notifyListeners();
  }

  /// Whether properties were copied here last.
  bool get canPasteProps => _clipboard?.isProps ?? false;

  /// Applies the copied properties to the selection.
  String? pasteProps() {
    final clip = _clipboard;
    if (clip == null || !clip.isProps) return null;
    return identical(clip.session, _session)
        ? _applyProps(extractProps(clip.page[clip.ids.single]!))
        : pastePropsFrom(clip.document, clip.page, clip.ids.single);
  }

  /// The same with the properties of the shape [id] from the other file [from].
  String? pastePropsFrom(PenpotDocument from, PenpotPage source, String id) {
    final document = _document;
    if (document == null || _selection.isEmpty) return null;
    final page = PenpotPage(
      fileId: source.fileId,
      meta: source.meta,
      objects: {
        kRootId: source.root.patched({
          'shapes': [id],
        }),
        id: carrierOf(extractProps(source[id]!), id),
      },
    );
    final moved = transferShapes(
      from: from,
      source: page,
      ids: [id],
      to: document,
      fileId: this.page!.fileId,
    );
    String? notice;
    batch(tr('Paste properties'), () {
      _document = moved.document;
      notice = _applyProps(extractProps(moved.source[id]!));
    });
    return notice;
  }

  String? _applyProps(Json props) {
    stopTextEditing();
    cancelInteraction();
    final current = page;
    if (current == null || _selection.isEmpty) {
      return tr('First select what should get the properties.');
    }
    final free = [
      for (final shape in selectedShapes)
        if (!shape.blocked) shape.id,
    ];
    final next = withProps(current, free, props);
    if (!identical(next, current)) {
      apply(tr('Paste properties'), {
        for (final shape in next.changedSince(current)) shape.id: shape,
      });
    }
    return free.length < _selection.length
        ? tr('Locked layers stay as they are.')
        : null;
  }

  void _insertCopies(
    String label,
    PenpotPage source,
    List<Shape> originals,
    Offset? at,
    Rect visible, {
    Set<String>? foreignMains,
    PenpotDocument? from,
  }) {
    final current = page!;
    final box = originals
        .map((s) => s.bounds)
        .reduce((a, b) => a.expandToInclude(b));
    final place = _pastePlace(current, source, originals, box, at, visible);
    final parent = _pasteParent(
      current,
      place.parent,
      source,
      originals,
      asMains: foreignMains?.isNotEmpty ?? false,
    );
    final copy = _copiesOn(
      current,
      source,
      originals,
      into: parent,
      delta: place.delta,
      index: parent.id == place.parent.id ? place.index : null,
      cell: parent.id == place.parent.id ? place.cell : null,
      foreignMains: foreignMains,
      from: from,
    );
    _replacePage(label, copy.page);
    select(copy.ids);
  }

  /// Why the selected element cannot be exchanged for [originals], otherwise
  /// `null`.
  String? _swapBlocker(
    PenpotPage source,
    List<Shape> originals, {
    bool asMains = false,
  }) {
    final current = page!;
    final old = selectedShapes.single;
    final home = current[old.parentId]!;
    final reason = current.ancestorsOf(old.id).any((a) => a.isCopy)
        ? tr('part of a component copy')
        : _deleteBlocker(current, old, _document!.referencedShapes);
    if (reason != null) {
      return tr('“{0}” was left as it is: {1}', [old.name, reason]);
    }
    final place = _pasteParent(
      current,
      home,
      source,
      originals,
      asMains: asMains,
    );
    return place.id == home.id
        ? null
        : tr('This cannot be pasted into “{0}”.', [home.name]);
  }

  /// Puts [originals] in the place of the selected element, center on center,
  /// and deletes it. This is `replace?` in Penpot's `clipboard.cljs`.
  void _pasteInstead(
    PenpotPage source,
    List<Shape> originals, {
    Set<String>? foreignMains,
    PenpotDocument? from,
  }) {
    final label = tr('Paste to replace');
    final current = page!;
    final old = selectedShapes.single;
    final home = current[old.parentId]!;
    final doomed = current.subtreeOf(old.id).toList();
    final box = originals
        .map((s) => s.bounds)
        .reduce((a, b) => a.expandToInclude(b));
    batch(label, () {
      _document = withDeletedComponents(
        _document!,
        current,
        doomed.where((s) => s.isMainComponent),
      );
      final cleared = removeShapes(current, {for (final s in doomed) s.id});
      final copy = _copiesOn(
        cleared,
        source,
        originals,
        into: cleared[home.id]!,
        delta: old.bounds.center - box.center,
        index: home.children.indexOf(old.id),
        foreignMains: foreignMains,
        from: from,
      );
      final board = copy.page[home.id]!;
      _replacePage(
        label,
        copy.page.withShapes({
          home.id: editGrid(
            board,
            (plan) => plan.replace([
              old.id,
            ], board.children.lastWhere(copy.ids.contains)),
          ),
        }),
      );
      select(copy.ids);
    });
  }

  ({PenpotPage page, Set<String> ids}) _copiesOn(
    PenpotPage current,
    PenpotPage source,
    List<Shape> originals, {
    required Shape into,
    required Offset delta,
    int? index,
    _Cell? cell,
    Set<String>? foreignMains,
    PenpotDocument? from,
  }) {
    final copy = cloneShapes(
      current,
      source: source,
      originals: originals,
      delta: Offset(delta.dx.roundToDouble(), delta.dy.roundToDouble()),
      into: into,
      index: index,
      cell: cell,
      foreignMains: foreignMains,
    );
    _cloned.addAll(copy.components);
    if (from != null) {
      for (final MapEntry(key: id, value: old) in copy.components.entries) {
        final entry = libraryComponent(from, source.fileId, old);
        if (entry != null) _foreign[id] = entry;
      }
    }
    return (page: copy.page, ids: copy.ids.toSet());
  }

  ({Shape parent, Offset delta, int? index, _Cell? cell}) _pastePlace(
    PenpotPage current,
    PenpotPage source,
    List<Shape> originals,
    Rect box,
    Offset? at,
    Rect visible,
  ) {
    final selected = inPaintOrder(current, {
      for (final s in _topmost(current)) s.id,
    });
    if (selected.isEmpty) {
      final point = at ?? visible.center;
      final parent = drawingParentAt(current, point);
      final place = _placeAt(current, parent, point);
      return (
        parent: parent,
        delta: point - (at == null ? box.center : box.topLeft),
        index: place.index,
        cell: place.cell,
      );
    }
    // Above the topmost selected element. Copies of a variant go next to its
    // set, they may not go inside.
    final top = selected.last;
    final set = current[top.parentId];
    final base =
        set != null &&
            set.isVariantContainer &&
            originals.any((s) => s.json['variantId'] == set.id)
        ? set
        : top;
    final home = current[base.parentId]!;
    final above = home.children.indexOf(base.id) + 1;
    if (selected.length > 1 || base.type != ShapeType.frame) {
      return (
        parent: home,
        delta: (at ?? base.bounds.topLeft) - box.topLeft,
        index: above,
        cell: null,
      );
    }
    // Next to a board that was copied itself or has the same size.
    final copied =
        base.isVariantContainer ||
        originals.any(
          (s) => source.subtreeOf(s.id).any((inner) => inner.id == base.id),
        );
    final sameSize =
        originals.length == 1 &&
        originals.single.type == ShapeType.frame &&
        originals.single.selrect.size == base.selrect.size;
    if (copied || sameSize) {
      return (
        parent: home,
        delta: Offset(base.bounds.right + 50, base.bounds.top) - box.topLeft,
        index: above,
        cell: null,
      );
    }
    // Otherwise inside: to the same position as in the old board, but not
    // beyond its edges. What was free on the page goes to the center.
    final index = base.isFlex ? flowStart(base) : null;
    final origin =
        source[originals.first.json['frameId'] as String? ?? kRootId];
    if (origin == null || origin.isRoot) {
      return (
        parent: base,
        delta: base.bounds.center - box.center,
        index: index,
        cell: null,
      );
    }
    double inside(double offset, double length, double available) =>
        offset.clamp(0, available > length ? available - length : 0).toDouble();
    final offset = box.topLeft - origin.bounds.topLeft;
    final target =
        base.bounds.topLeft +
        Offset(
          inside(offset.dx, box.width, base.bounds.width),
          inside(offset.dy, box.height, base.bounds.height),
        );
    return (
      parent: base,
      delta: target - box.topLeft,
      index: index,
      cell: null,
    );
  }

  /// Nearest ancestor that may take [originals]. With [asMains], main
  /// components are created, and they may not be inside any other component.
  Shape _pasteParent(
    PenpotPage current,
    Shape wanted,
    PenpotPage source,
    List<Shape> originals, {
    bool asMains = false,
  }) {
    final components = {
      for (final shape in originals)
        for (final inner in source.subtreeOf(shape.id))
          ?inner.json['componentId'],
    };
    // Not another variant of its set either. When switched, it would be inside
    // itself.
    final sets = {
      for (final page in _document!.pages)
        for (final shape in page.objects.having(ShapeTrait.mainComponent))
          if (components.contains(shape.json['componentId']))
            ?shape.json['variantId'],
    };
    bool accepts(Shape parent) {
      final chain = [parent, ...current.ancestorsOf(parent.id)];
      return parent.isContainer &&
          !parent.isVariantContainer &&
          chain.every(
            (s) =>
                !s.blocked &&
                !s.isCopy &&
                !(asMains && s.isMainComponent) &&
                s.type != ShapeType.boolean &&
                // A component cannot contain itself.
                !components.contains(s.json['componentId']) &&
                !sets.contains(s.json['variantId']),
          );
    }

    var parent = wanted;
    while (!parent.isRoot && !accepts(parent)) {
      parent = current[parent.parentId] ?? current.root;
    }
    return parent;
  }

  /// Creates a new text layer from [text] of another program, or from [styled].
  void pasteText(
    String text, {
    required Offset? at,
    required Rect visible,
    Json? styled,
  }) {
    stopTextEditing();
    cancelInteraction();
    final current = page;
    final clean = styled == null
        ? text.replaceAll('\r\n', '\n').replaceAll('\r', '\n').trimRight()
        : plainContent(styled);
    if (current == null || clean.isEmpty) return;
    final point = at ?? visible.center;
    final parent = drawingParentAt(current, point);
    final id = newId();
    Shape build({required bool autoWidth, required double width}) {
      final shape = createShape(
        id: id,
        tool: EditorTool.text,
        rect:
            Offset(point.dx.roundToDouble(), point.dy.roundToDouble()) &
            Size(width, 17),
        parent: parent,
        autoWidth: autoWidth,
      );
      return fitText(
        shape.patched({
          'name': layerNameOf(clean),
          'content': styled ?? editContent(emptyTextContent, clean),
          'growType': autoWidth ? 'auto-width' : 'auto-height',
        }),
      );
    }

    // Wrap long lines, nothing gets wider than 700 in Penpot either.
    var shape = build(autoWidth: true, width: 1);
    if (shape.selrect.width > 700) shape = build(autoWidth: false, width: 700);
    final place = _placeAt(current, parent, point);
    _replacePage(
      tr('Paste text'),
      _withCell(
        _withChild(current, parent, shape, place.index),
        parent.id,
        id,
        place.cell,
      ),
    );
    select([id]);
  }

  // --- Groups -------------------------------------------------------------

  /// Single group that satisfies [test], for masks.
  Shape? _onlyGroup(bool Function(Shape group) test) {
    final shapes = selectedShapes;
    if (shapes.length != 1) return null;
    final shape = shapes.single;
    return shape.type == ShapeType.group &&
            !shape.isCopy &&
            !shape.blocked &&
            test(shape)
        ? shape
        : null;
  }

  bool get canUngroup =>
      selectedShapes.any((s) => s.isContainer && !s.isComponentRoot);

  bool get canMask => _selection.length > 1 || _onlyGroup(_maskable) != null;

  bool get canUnmask => _onlyGroup((g) => g.isMaskedGroup) != null;

  static bool _maskable(Shape group) =>
      !group.isMaskedGroup && group.children.length > 1;

  String? groupSelection() => _group(masked: false);

  /// The bottom element becomes the mask. A single group is converted directly,
  /// otherwise a new one is created.
  String? maskSelection() {
    final current = page;
    final group = _onlyGroup(_maskable);
    if (current == null || group == null) {
      return _selection.length > 1 ? _group(masked: true) : null;
    }
    cancelInteraction();
    _replacePage(tr('Create mask'), withMask(current, group.id, masked: true));
    return null;
  }

  void unmaskSelection() {
    final current = page;
    final group = _onlyGroup((g) => g.isMaskedGroup);
    if (current == null || group == null) return;
    cancelInteraction();
    _replacePage(tr('Remove mask'), withMask(current, group.id, masked: false));
  }

  String? _group({required bool masked}) {
    stopTextEditing();
    cancelInteraction();
    final current = page;
    if (current == null) return null;
    final parent = groupParent(current, {
      for (final s in _topmost(current)) s.id,
    });
    if (parent == null) return null;
    if (parent.isVariantContainer) {
      return tr('A component with variants can only contain variants.');
    }
    final (:shapes, :notice) = _allowed(
      current,
      (s) => relocateBlocker(current, s, parent),
    );
    final ids = {for (final shape in shapes) shape.id};
    // If the bottom element is dropped, its parent would be the wrong place.
    if (ids.isEmpty || groupParent(current, ids)?.id != parent.id) {
      return notice;
    }
    final id = newId();
    _replacePage(
      masked ? tr('Create mask') : tr('Group'),
      groupShapes(current, ids, groupId: id, masked: masked),
    );
    select([id]);
    return notice;
  }

  /// Puts the selection into a new board of the same size, like
  /// `create-artboard-from-selection` in Penpot.
  String? boardFromSelection() {
    stopTextEditing();
    cancelInteraction();
    final current = page;
    if (current == null || _selection.isEmpty) return null;
    final parent = groupParent(current, {
      for (final s in _topmost(current)) s.id,
    })!;
    if ([
      parent,
      ...current.ancestorsOf(parent.id),
    ].any((s) => s.type == ShapeType.boolean)) {
      return tr('A boolean shape cannot contain boards.');
    }
    final (:shapes, :notice) = _allowed(
      current,
      (s) => s.isVariantContainer
          ? tr('it is a component with variants')
          : s.json['variantId'] != null
          ? tr('belongs to a component with variants')
          : relocateBlocker(current, s, parent),
    );
    final ids = {for (final shape in shapes) shape.id};
    // If the bottom element is dropped, its parent would be the wrong place.
    if (ids.isEmpty || groupParent(current, ids)?.id != parent.id) {
      return notice;
    }
    final id = newId();
    _replacePage(
      tr('Selection to board'),
      newBoardAround(current, ids, boardId: id),
    );
    select([id]);
    return notice;
  }

  // --- Components ---------------------------------------------------------

  /// Answers about the selection from the start of dragging.
  final Map<String, ({PenpotPage page, Set<String> selection, bool answer})>
  _answers = {};

  /// Whether [test] holds for the selection. The menus ask for it all the time,
  /// and it means looking at everything in the selection. While dragging, the
  /// answer from the start counts, because no menu can be used then.
  bool _holds(
    String what,
    bool Function(PenpotPage page, List<Shape> shapes) test,
  ) {
    final base = _interactionBase;
    if (_answers[what] case (
      :final page,
      :final selection,
      :final answer,
    ) when identical(page, base) && identical(selection, _selection)) {
      return answer;
    }
    final current = base ?? page;
    if (current == null) return false;
    final answer = test(current, [for (final id in _selection) ?current[id]]);
    if (base == null) {
      _answers.remove(what);
    } else {
      _answers[what] = (page: base, selection: _selection, answer: answer);
    }
    return answer;
  }

  bool get canCreateComponent => _holds(
    'component',
    (page, shapes) =>
        shapes.isNotEmpty &&
        shapes.every((s) => componentBlocker(page, s) == null),
  );

  /// Turns the selection into a component, with [each] every element into one
  /// of its own.
  String? createComponentFromSelection({bool each = false}) {
    stopTextEditing();
    cancelInteraction();
    final current = page;
    if (current == null || _selection.isEmpty) return null;
    final shapes = _topmost(current);
    for (final shape in shapes) {
      final reason = componentBlocker(current, shape);
      if (reason != null) return tr('“{0}”: {1}', [shape.name, reason]);
    }
    final from = _document!;
    var document = from;
    final mains = <String>{};
    for (final ids
        in each
            ? [
                for (final shape in shapes) {shape.id},
              ]
            : [
                {for (final shape in shapes) shape.id},
              ]) {
      final made = createComponent(document, document.latest(current), ids);
      document = made.document;
      mains.add(made.mainId);
    }
    // A new board can shift a layout above it.
    final changed = document.pages.firstWhere(_isOpenPage);
    final settled = settle(current, changed);
    _record(
      each ? tr('Create components') : tr('Create component'),
      from,
      document.withPage(settled),
      settled,
    );
    _selection = mains;
    _reveal();
    notifyListeners();
    return null;
  }

  bool _isOpenPage(PenpotPage other) =>
      other.id == page!.id && other.fileId == page!.fileId;

  /// Topmost component copies in the selection that can be changed.
  List<Shape> get _selectedCopies {
    final current = page;
    if (current == null) return const [];
    return [
      for (final shape in selectedShapes)
        if (shape.isCopy &&
            shape.isComponentRoot &&
            !shape.blocked &&
            !current.ancestorsOf(shape.id).any((a) => a.isCopy))
          shape,
    ];
  }

  bool get canDetach => _selectedCopies.isNotEmpty;

  /// Detaches the selected copies from their main components.
  void detachSelection() {
    final copies = _selectedCopies;
    if (copies.isEmpty) return;
    stopTextEditing();
    cancelInteraction();
    var next = page!;
    for (final copy in copies) {
      next = detachCopy(_document!.withPage(next), next, copy.id);
    }
    _replacePage(tr('Detach instance'), next);
  }

  /// Whether a selected copy differs from its main component.
  bool get canResetCopy {
    final current = page;
    return current != null &&
        _selectedCopies.any(
          (copy) => current
              .subtreeOf(copy.id)
              .any((s) => asStringList(s.json['touched']).isNotEmpty),
        );
  }

  /// Discards the own changes of the selected copies.
  String? resetSelection() {
    final copies = _selectedCopies;
    if (copies.isEmpty) return null;
    stopTextEditing();
    cancelInteraction();
    String? notice;
    var next = page!;
    for (final copy in copies) {
      final reset = resetCopy(_document!.withPage(next), next, copy.id);
      if (reset == null) {
        notice = tr('The main component of “{0}” is missing in this file.', [
          copy.name,
        ]);
      }
      next = reset ?? next;
    }
    _replacePage(tr('Reset'), next);
    return notice;
  }

  /// Copy that can give something to its main component.
  Shape? get _givingCopy {
    final copy = _selectedCopies.singleOrNull;
    return copy != null && canResetCopy && mainOfSelection != null
        ? copy
        : null;
  }

  bool get canUpdateMain => _givingCopy != null;

  /// Library that holds the main component of the selection. `null` if it is
  /// the own file.
  String? get libraryOfMain => switch (mainOfSelection?.page.fileId) {
    final fileId? when fileId != page!.fileId => fileId,
    _ => null,
  };

  /// Gives the own changes of the selected copy to the main component. All
  /// other copies catch up, in this file and in the library it comes from.
  void updateMainComponent() {
    final id = _givingCopy?.id;
    if (id == null) return;
    final source = libraryOfMain;
    changeDocument(tr('Update main component'), (document, open) {
      final next = updateMain(document, open, id) ?? document;
      return source == null
          ? next
          : syncLibraries(
              document,
              // The component can be part of others there.
              syncCopies(document, next),
              {source},
              within: open.fileId,
            );
    });
  }

  /// Deleted components that the selected copies follow, with the file they
  /// belong to. Empty as soon as one of them cannot be brought back.
  Map<String, String> get _restorable {
    final document = _document;
    final copies = _selectedCopies;
    if (document == null || copies.length != _selection.length) return const {};
    final result = <String, String>{};
    for (final copy in copies) {
      final file = '${copy.json['componentFile']}';
      final id = '${copy.json['componentId']}';
      final entry = libraryComponent(document, file, id);
      if (entry == null ||
          entry['deleted'] != true ||
          asJson(asJson(entry['objects'])?['${entry['mainInstanceId']}']) ==
              null) {
        return const {};
      }
      result[id] = file;
    }
    return result;
  }

  bool get canRestoreMain => _restorable.isNotEmpty;

  /// Whether only variants return to their set.
  bool get restoresVariants {
    final document = _document!;
    return _restorable.entries.every((item) {
      final entry = libraryComponent(document, item.value, item.key)!;
      final main = asJson(
        asJson(entry['objects'])!['${entry['mainInstanceId']}'],
      )!;
      return document.pages.any(
        (p) =>
            p.fileId == item.value &&
            (p['${main['parentId']}']?.isVariantContainer ?? false),
      );
    });
  }

  /// Brings back the deleted main components of the selected copies. A single
  /// one is selected afterwards.
  void restoreMainComponents() {
    final components = _restorable;
    if (components.isEmpty) return;
    changeDocument(tr('Restore main component'), (document, _) {
      var next = document;
      for (final MapEntry(key: id, value: file) in components.entries) {
        next = restoreComponent(next, file, id)?.document ?? next;
      }
      return next;
    });
    if (components.length == 1) {
      _show(findMain(_document!, components.keys.single));
    }
  }

  /// Main component of a library entry.
  ({PenpotPage page, Shape shape})? mainOf(LibraryItem item) {
    final document = _document;
    if (document == null) return null;
    final id = '${item.json['mainInstanceId']}';
    for (final page in document.pages) {
      if (page.id != item.json['mainInstancePage']) continue;
      if (page[id] case final shape?) return (page: page, shape: shape);
    }
    // If it was moved to another page, only searching helps.
    return findMain(document, item.id);
  }

  /// Puts a copy of [item] on the page, into the board under [at] or into the
  /// middle of the visible part.
  String? insertComponent(
    LibraryItem item, {
    Offset? at,
    required Rect visible,
  }) {
    stopTextEditing();
    cancelInteraction();
    final current = page;
    if (current == null) return null;
    final main = mainOf(item);
    if (main == null) {
      return tr('The main component of “{0}” is missing in this file.', [
        item.name,
      ]);
    }
    _insertCopies(tr('Insert component'), main.page, [main.shape], at, visible);
    return null;
  }

  /// Main component of the selected copy, if it is in the package.
  bool get canShowMain => mainOfSelection != null;

  ({PenpotPage page, Shape shape})? get mainOfSelection {
    final shape = selectedShapes.singleOrNull;
    if (shape == null || !shape.isComponentRoot || shape.isMainComponent) {
      return null;
    }
    return findMain(_document!, '${shape.json['componentId']}');
  }

  /// Component to show in the library. The sidebar takes it and clears the
  /// field.
  final ValueNotifier<String?> shownAsset = ValueNotifier(null);

  /// Component of the selected main component or the selected set.
  String? get _assetOfSelection {
    final shape =
        selectedShapes.singleOrNull ?? variants.selectedSet?.container;
    final main = shape != null && shape.isVariantContainer
        ? variants.selectedSet?.variants.firstOrNull?.main
        : shape;
    return main == null || !main.isMainComponent
        ? null
        : '${main.json['componentId']}';
  }

  bool get canShowAsset => _assetOfSelection != null;

  void showAsset() => shownAsset.value = _assetOfSelection;

  /// Goes to the main component of the selection and selects it.
  void showMain() => _show(mainOfSelection);

  /// The same for a library entry.
  void showMainOf(LibraryItem item) => _show(mainOf(item));

  void _show(({PenpotPage page, Shape shape})? main) {
    if (main == null) return;
    selectPage(_document!.pages.indexWhere((p) => identical(p, main.page)));
    select([main.shape.id]);
  }

  /// Renames a component together with its main component.
  void renameComponent(LibraryItem item, String name) {
    final document = _document;
    final main = mainOf(item);
    final clean = splitComponentName(name);
    if (document == null || main == null || name.trim().isEmpty) return;
    final full = clean.path.isEmpty
        ? clean.name
        : '${clean.path} / ${clean.name}';
    if (full == main.shape.name) return;
    cancelInteraction();
    final set = main.page[main.shape.parentId];
    final named = set != null && set.isVariantContainer ? set : main.shape;
    final next = main.page.withShapes({
      named.id: named.patched({'name': full}),
    });
    final open = _isOpenPage(next) ? next : page!;
    _record(tr('Rename component'), document, document.withPage(next), open);
    notifyListeners();
  }

  // --- Boolean shapes -----------------------------------------------------

  /// Single selected group or boolean shape that can be converted.
  Shape? get _convertible {
    final shapes = selectedShapes;
    if (shapes.length != 1) return null;
    final shape = shapes.single;
    final fits =
        shape.type == ShapeType.boolean ||
        (shape.type == ShapeType.group && shape.children.isNotEmpty);
    return fits && !shape.blocked && !_isInCopy(shape) ? shape : null;
  }

  bool _isInCopy(Shape shape) =>
      shape.isCopy ||
      (page?.ancestorsOf(shape.id).any((a) => a.isCopy) ?? false);

  /// Kind of the selected boolean shape, otherwise `null`.
  BoolKind? get selectedBool {
    final shape = _convertible;
    return shape == null || shape.type != ShapeType.boolean
        ? null
        : BoolKind.parse(shape.json['boolType']);
  }

  bool get canCombine {
    final current = page;
    if (current == null || (_selection.length < 2 && _convertible == null)) {
      return false;
    }
    return selectedShapes.any((s) => outlineBlocker(current, s) == null);
  }

  /// Combines the selection. A single group is converted, a boolean shape
  /// changes its kind and becomes a group again if it is the same kind.
  String? combineSelection(BoolKind kind) {
    stopTextEditing();
    cancelInteraction();
    final current = page;
    if (current == null) return null;
    if (_convertible case final shape?) {
      final reason = outlineBlocker(current, shape);
      if (reason != null) return tr('“{0}” {1}', [shape.name, reason]);
      final PenpotPage next;
      if (shape.type == ShapeType.group) {
        next = groupToBool(current, shape.id, kind);
      } else if (shape.json['boolType'] == kind.name) {
        next = boolToGroup(current, shape.id);
      } else {
        next = current.withShapes({
          shape.id: shape.patched({'boolType': kind.name}),
        });
      }
      _replacePage(kind.layerName, next);
      return null;
    }

    final parent = combineParent(current, {
      for (final s in _topmost(current)) s.id,
    }, kind);
    if (parent == null) return null;
    final (:shapes, :notice) = _allowed(
      current,
      (s) => outlineBlocker(current, s) ?? relocateBlocker(current, s, parent),
    );
    final ids = {for (final shape in shapes) shape.id};
    if (ids.length < 2 || combineParent(current, ids, kind)?.id != parent.id) {
      return notice ?? tr('This needs at least two shapes.');
    }
    final id = newId();
    _replacePage(kind.layerName, combineShapes(current, ids, kind, boolId: id));
    select([id]);
    return notice;
  }

  String? _flattenBlocker(PenpotPage current, Shape shape) {
    if (shape.blocked) return tr('locked');
    if (_isInCopy(shape)) return tr('part of a component copy');
    if (shape.isComponentRoot) return tr('it is a component');
    if (shape.type == ShapeType.svgRaw) return tr('it is embedded SVG');
    return outlineBlocker(current, shape);
  }

  bool get canFlatten => _holds(
    'flatten',
    (page, shapes) => shapes.any((s) => _flattenBlocker(page, s) == null),
  );

  /// Converts the selection into plain paths.
  String? flattenSelection() {
    stopTextEditing();
    cancelInteraction();
    final current = page;
    if (current == null) return null;
    final (:shapes, :notice) = _allowed(
      current,
      (s) => _flattenBlocker(current, s),
    );
    if (shapes.isEmpty) return notice;
    var next = current;
    var skipped = notice;
    for (final shape in shapes) {
      final flat = flattenShape(next, shape.id);
      if (flat == null) {
        skipped = tr('“{0}” was left as it is: it has no outline', [
          shape.name,
        ]);
      }
      next = flat ?? next;
    }
    if (shapes.any((shape) => current.subtreeOf(shape.id).any(losesEmoji))) {
      skipped ??= tr('Emoji have no outline and were left out.');
    }
    _replacePage(tr('Flatten'), next);
    select([for (final shape in shapes) shape.id]);
    return skipped;
  }

  bool get canOutlineStrokes => _holds(
    'outline',
    (page, shapes) => shapes.any((s) => strokePathBlocker(page, s) == null),
  );

  /// Turns the strokes of the selection into paths of their own with the same
  /// area. The new layers are selected afterwards.
  String? outlineStrokes() {
    stopTextEditing();
    cancelInteraction();
    final current = page;
    if (current == null) return null;
    final (:shapes, :notice) = _allowed(
      current,
      (s) => strokePathBlocker(current, s),
    );
    if (shapes.isEmpty) return notice;
    final result = strokesToPaths(current, shapes, newId);
    _replacePage(tr('Stroke to path'), result.page);
    if (result.ids.isNotEmpty) select(result.ids);
    return result.notice ?? notice;
  }

  // --- Dissolving ---------------------------------------------------------

  /// Dissolves groups, boolean shapes and boards. Their content is selected
  /// afterwards.
  String? ungroupSelection() {
    stopTextEditing();
    cancelInteraction();
    final current = page;
    if (current == null) return null;
    final (:shapes, :notice) = _allowed(
      current,
      (s) => dissolveBlocker(current, s),
    );
    if (shapes.isEmpty) return notice;
    var next = current;
    for (final shape in shapes) {
      next = dissolveShape(next, shape.id);
    }
    _replacePage(tr('Ungroup'), next);
    select([for (final shape in shapes) ...shape.children]);
    return notice;
  }

  // --- Reordering ---------------------------------------------------------

  String? _relocateBlocker(PenpotPage base, Shape shape, Shape parent) =>
      relocateBlocker(base, shape, parent);

  /// Whether at least a part of the selection can be moved into [parentId].
  bool canRelocateTo(String parentId) {
    final current = page;
    final parent = current?[parentId];
    if (current == null || parent == null) return false;
    return _topmost(
      current,
    ).any((s) => _relocateBlocker(current, s, parent) == null);
  }

  /// Puts the selection at position [index] of the children of [parentId].
  /// Returns a message if something had to stay.
  String? relocateSelection(String parentId, int index) {
    cancelInteraction();
    final current = page;
    final parent = current?[parentId];
    if (current == null || parent == null) return null;
    final (:shapes, :notice) = _allowed(
      current,
      (s) => _relocateBlocker(current, s, parent),
    );
    final ids = {for (final shape in shapes) shape.id};
    _replacePage(
      tr('Reorder'),
      relocateShapes(current, ids, parentId, index: index),
    );
    _reveal();
    notifyListeners();
    return notice;
  }

  /// Moves the selection to the front or back within its parent.
  void reorderSelection(StackOrder order) {
    cancelInteraction();
    final current = page;
    if (current == null) return;
    final byParent = <String, Set<String>>{};
    for (final shape in _topmost(current)) {
      final parent = current[shape.parentId];
      if (parent == null || _relocateBlocker(current, shape, parent) != null) {
        continue;
      }
      byParent.putIfAbsent(parent.id, () => {}).add(shape.id);
    }
    _applyOrder(
      switch (order) {
        StackOrder.front => tr('Bring to front'),
        StackOrder.forward => tr('Bring forward'),
        StackOrder.backward => tr('Send backward'),
        StackOrder.back => tr('Send to back'),
      },
      {
        for (final MapEntry(key: id, value: ids) in byParent.entries)
          id: reorderChildren(current[id]!, ids, order),
      },
    );
  }

  // --- Creating -----------------------------------------------------------

  /// Starts a new shape with the current tool.
  void beginDrawing(Offset start) {
    final current = page;
    if (current == null || _tool == EditorTool.select) return;
    beginInteraction();
    final parent = drawingParentAt(current, start);
    final place = _placeAt(current, parent, start);
    _draft = (
      id: newId(),
      parentId: parent.id,
      index: place.index,
      cell: place.cell,
      start: _tool.isLine ? start : snapping.settle(start),
    );
  }

  /// Place in the layout of [parent] for something that lands at [point].
  /// Without a layout it goes to the very top.
  static ({int? index, _Cell? cell}) _placeAt(
    PenpotPage page,
    Shape parent,
    Offset point,
  ) => (
    index: parent.isFlex ? flowIndexAt(page, parent, point) : null,
    cell: parent.isGrid ? cellIndexAt(page, parent, point) : null,
  );

  static PenpotPage _withChild(
    PenpotPage page,
    Shape parent,
    Shape child,
    int? index,
  ) {
    final at = index ?? parent.children.length;
    return page.withShapes({
      child.id: child,
      parent.id: parent.patched({
        'shapes': [
          ...parent.children.take(at),
          child.id,
          ...parent.children.skip(at),
        ],
      }),
    });
  }

  static PenpotPage _withCell(
    PenpotPage page,
    String boardId,
    String childId,
    _Cell? cell,
  ) => cell == null
      ? page
      : page.withShapes({
          boardId: editGrid(page[boardId]!, (plan) {
            plan.push([childId], cell.row, cell.column);
          }),
        });

  /// With [snap], the dragged corner snaps.
  void drawTo(
    Offset point, {
    bool square = false,
    bool fromCenter = false,
    bool snap = false,
  }) {
    final draft = _draft;
    if (draft == null) return;
    if (_tool.isLine) return _drawLineTo(point, fixedAngle: square);
    if (snap) {
      final parent = _interactionBase![draft.parentId]!;
      point = snapping.cornerAt(point, id: draft.id, parent: parent);
    }
    var delta = snapping.settle(point) - draft.start;
    if (square) {
      final side = delta.dx.abs() < delta.dy.abs()
          ? delta.dx.abs()
          : delta.dy.abs();
      delta = Offset(delta.dx < 0 ? -side : side, delta.dy < 0 ? -side : side);
    }
    final rect = Rect.fromPoints(
      fromCenter ? draft.start - delta : draft.start,
      draft.start + delta,
    );
    final least = snapping.leastSize;
    _showDraft(
      rect.topLeft &
          Size(math.max(least, rect.width), math.max(least, rect.height)),
    );
    if (snap) snapping.markAround(page![draft.id]?.bounds);
  }

  /// As in Penpot, lines do not snap to anything, with [fixedAngle] only to
  /// angles. One is only created from ten screen pixels on.
  void _drawLineTo(Offset point, {required bool fixedAngle}) {
    final start = _draft!.start;
    if ((point - start).distance * camera.value.zoom <= 10) return;
    _showLine(start, fixedAngle ? Snapping.onAngle(start, point) : point);
  }

  /// Finishes drawing. A click without dragging creates a shape in the default
  /// size, as in Penpot, for text one that grows with its content.
  void finishDrawing({required bool dragged}) {
    final draft = _draft;
    final base = _interactionBase;
    if (draft == null || base == null) return;
    if (_tool.isLine) {
      if (page![draft.id] == null) {
        const half = Offset(50, 0);
        _showLine(draft.start - half, draft.start + half);
      }
    } else if (!dragged) {
      _showDraft(
        _tool == EditorTool.text
            ? draft.start & const Size(1, 17)
            : Rect.fromCenter(center: draft.start, width: 100, height: 100),
        autoWidth: _tool == EditorTool.text,
      );
    }
    if (_tool == EditorTool.board) {
      _adoptSiblings(base, draft.id, draft.parentId);
    }
    // While being drawn, the shape is free, only now does it line up.
    _setPage(
      settle(base, _withCell(page!, draft.parentId, draft.id, draft.cell)),
    );
    final isText = _tool == EditorTool.text;
    final label = tr('Create {0}', [_tool.label]);
    _draft = null;
    _tool = EditorTool.select;
    // The first typing belongs to creating it and is undone with it.
    commitInteraction(label, mergeKey: isText ? 'text/${draft.id}' : null);
    select([draft.id]);
    if (isText) startTextEditing(draft.id);
  }

  /// Creates a finished shape where it lies and selects it. [build] gets the ID
  /// and the parent.
  void insertDrawn(
    String label,
    Offset at,
    Shape? Function(String id, Shape parent) build,
  ) {
    final current = page;
    if (current == null) return;
    final parent = drawingParentAt(current, at);
    final id = newId();
    final shape = build(id, parent);
    _tool = EditorTool.select;
    if (shape != null) {
      final place = _placeAt(current, parent, at);
      _replacePage(
        label,
        _withCell(
          _withChild(current, parent, shape, place.index),
          parent.id,
          id,
          place.cell,
        ),
      );
      select([id]);
    }
    notifyListeners();
  }

  void _showDraft(Rect rect, {bool autoWidth = false}) => _placeDraft(
    (id, parent) => fitText(
      createShape(
        id: id,
        tool: _tool,
        rect: rect,
        parent: parent,
        autoWidth: autoWidth,
      ),
    ),
  );

  void _showLine(Offset from, Offset to) => _placeDraft(
    (id, parent) => createLine(
      id: id,
      from: from,
      to: to,
      parent: parent,
      arrow: _tool == EditorTool.arrow,
    ),
  );

  void _placeDraft(Shape Function(String id, Shape parent) build) {
    final draft = _draft!;
    final base = _interactionBase!;
    final parent = base[draft.parentId]!;
    _setPage(_withChild(base, parent, build(draft.id, parent), draft.index));
    notifyListeners();
  }

  /// A new board takes in what lies completely below it.
  void _adoptSiblings(PenpotPage base, String boardId, String parentId) {
    final current = page!;
    final board = current[boardId]!;
    final parent = current[parentId]!;
    // In layouts and components, moving things would change more than intended.
    if (parent.hasLayout ||
        parent.isComponentRoot ||
        current.ancestorsOf(parentId).any((a) => a.isComponentRoot)) {
      return;
    }
    final adopted = [
      for (final id in parent.children)
        if (id != boardId)
          if (current[id] case final shape?
              when !shape.hidden &&
                  !shape.blocked &&
                  _covers(board.bounds, shape.bounds))
            shape,
    ];
    if (adopted.isEmpty) return;
    final ids = {for (final shape in adopted) shape.id};
    final changed = <String, Shape>{
      parentId: parent.patched({
        'shapes': [
          for (final id in parent.children)
            if (!ids.contains(id)) id,
        ],
      }),
      boardId: board.patched({
        'shapes': [for (final shape in adopted) shape.id],
      }),
    };
    for (final root in adopted) {
      for (final shape in base.subtreeOf(root.id)) {
        changed[shape.id] = shape.patched({
          if (shape.id == root.id) 'parentId': boardId,
          // Boards nested deeper stay responsible for their children.
          if (shape.json['frameId'] == parentId) 'frameId': boardId,
        });
      }
    }
    _setPage(current.withShapes(changed));
  }

  static bool _covers(Rect outer, Rect inner) =>
      outer.left <= inner.left &&
      outer.top <= inner.top &&
      outer.right >= inner.right &&
      outer.bottom >= inner.bottom;

  // --- Deleting -----------------------------------------------------------

  /// Deletes the selection by Penpot's rules. Returns a message if something
  /// had to stay.
  String? deleteSelection() {
    // Take it back first, otherwise the preview would become the basis.
    cancelInteraction();
    _editingTextId = null;
    final base = page;
    if (base == null || _selection.isEmpty) return null;
    final referenced = _document!.referencedShapes;
    final changed = <String, Shape>{};
    final doomed = <String>{};
    String? notice;

    for (final shape in _topmost(base)) {
      // In component copies things are hidden instead of deleted, otherwise the
      // copy no longer matches its template.
      if (base.ancestorsOf(shape.id).any((a) => a.isCopy)) {
        changed[shape.id] = shape.patched({
          'hidden': true,
        }, touch: 'visibility-group');
        continue;
      }
      final reason = _deleteBlocker(base, shape, referenced);
      if (reason != null) {
        notice = tr('“{0}” was left as it is: {1}', [shape.name, reason]);
        continue;
      }
      doomed.addAll(base.subtreeOf(shape.id).map((s) => s.id));
    }
    doomed.addAll(emptiedGroups(base, {...doomed}));

    if (doomed.isEmpty) {
      apply(tr('Hide'), unhuggedAround(base, changed));
      return notice;
    }
    final after = settle(
      base,
      removeShapes(base, doomed, changed: unhuggedAround(base, changed)),
    );
    final mains = {
      for (final id in doomed) base[id]!,
    }.where((s) => s.isMainComponent);
    final from = _document!.withPage(base);
    _record(
      tr('Delete'),
      from,
      withDeletedComponents(from, base, mains).withPage(after),
      after,
    );
    _selection = {
      for (final id in _selection)
        if (!doomed.contains(id) && !changed.containsKey(id)) id,
    };
    notifyListeners();
    return notice;
  }

  String? _deleteBlocker(PenpotPage base, Shape shape, Set<String> referenced) {
    if (shape.blocked) return tr('locked');
    bool isSafe(Shape inner) =>
        !referenced.contains(inner.id) ||
        inner.isMainComponent ||
        base.ancestorsOf(inner.id).any((a) => a.isMainComponent);
    for (final inner in base.subtreeOf(shape.id)) {
      // Only occurs in old files, otherwise the template is in its main
      // component and the copies catch up.
      if (!isSafe(inner)) return tr('copies of a component refer to it');
    }
    return null;
  }

  // --- Text ---------------------------------------------------------------

  /// Text that is being edited on the canvas.
  String? get editingTextId => _editingTextId;
  String? _editingTextId;

  void startTextEditing(String id) {
    final shape = page?[id];
    if (isReadOnly ||
        shape == null ||
        shape.type != ShapeType.text ||
        shape.blocked ||
        id == _editingTextId) {
      return;
    }
    stopTextEditing();
    cancelInteraction();
    select([id]);
    final text = plainText(shape);
    _nameFollowsText = text.isEmpty || shape.name == layerNameOf(text);
    _editingTextId = id;
    // The text editor starts with selected text.
    _textRange = (start: 0, end: text.length);
    notifyListeners();
  }

  /// Selection in the text that is being edited.
  ({int start, int end})? get textRange =>
      _editingTextId == null ? null : _textRange;
  ({int start, int end})? _textRange;

  void selectText(int start, int end) {
    if (_editingTextId == null || _textRange == (start: start, end: end)) {
      return;
    }
    _textRange = (start: start, end: end);
    notifyListeners();
  }

  /// Until someone renames it, a text layer is named after its text.
  bool _nameFollowsText = false;

  /// Ends editing. An empty text disappears, as in Penpot, one that was just
  /// created without a trace in the history.
  void stopTextEditing() {
    final id = _editingTextId;
    if (id == null) return;
    _editingTextId = null;
    final shape = page?[id];
    if (shape != null && plainText(shape).isEmpty) {
      final last = _undo.lastOrNull;
      if (last != null && last.before.page[id] == null && last != _savedAt) {
        _undo.removeLast();
        _document = _document!.copyWith(pages: last.before.pages);
        paths.sync();
        _selection = const {};
      } else {
        _selection = {id};
        deleteSelection();
      }
    }
    notifyListeners();
  }

  /// Replaces the text and keeps the styles, or takes those from [styled], the
  /// whole tree for [text]. Texts that grow automatically adjust their size.
  void setText(String id, String text, {Json? styled}) {
    final current = page;
    final shape = current?[id];
    final content = asJson(shape?.json['content']) ?? emptyTextContent;
    if (current == null ||
        shape == null ||
        styled == null && text == plainContent(content)) {
      return;
    }
    var edited = withContent(shape, styled ?? editContent(content, text));
    if (id == _editingTextId && _nameFollowsText && text.isNotEmpty) {
      edited = edited.patched({'name': layerNameOf(text)}, touch: 'name-group');
    }
    final changed = {id: fitText(edited)};
    refitGroupsAround(current, changed);
    apply(tr('Edit text'), changed, mergeKey: 'text/$id');
  }

  // --- Text style ---------------------------------------------------------

  /// Fonts to choose from. The interface loads the full list later.
  FontCatalog fonts = const FontCatalog();

  /// Shapes that the selection stands for if groups have nothing of their own
  /// but their content does, `:children` in Penpot. With [throughBoards],
  /// boards stand for their content too.
  List<Shape> selectedContent({bool throughBoards = false}) {
    final shapes = selectedShapes;
    bool isThrough(Shape shape) =>
        shape.type == ShapeType.group ||
        throughBoards && shape.type == ShapeType.frame;
    final current = page;
    if (current == null || !shapes.any(isThrough)) return shapes;
    final result = <String, Shape>{};
    void visit(Shape shape) {
      if (!isThrough(shape)) {
        result[shape.id] = shape;
        return;
      }
      for (final id in shape.children) {
        if (current[id] case final child?) visit(child);
      }
    }

    shapes.forEach(visit);
    return result.values.toList();
  }

  /// Texts that the sidebar refers to. A single board has a panel of its own,
  /// without its texts.
  List<Shape> get selectedTexts => [
    for (final shape in selectedContent(
      throughBoards:
          _selection.length > 1 ||
          page?[_selection.firstOrNull ?? '']?.type == ShapeType.group,
    ))
      if (shape.type == ShapeType.text) shape,
  ];

  /// Text trees that the sidebar refers to: the selection in the text editor or
  /// all selected texts.
  List<Json> get selectedContents => [
    for (final shape in selectedTexts) ?shownContentOf(shape),
  ];

  /// Of the text [shape], what the sidebar refers to.
  Json? shownContentOf(Shape shape) {
    final content = asJson(shape.form.json['content']);
    final range = textRange;
    return content == null || range == null || shape.id != _editingTextId
        ? content
        : sliceContent(content, range.start, range.end);
  }

  /// Sets text attributes in Penpot's notation, `null` removes one. While
  /// editing, it applies to the selection, see [formatContent].
  void formatText(String label, Json attrs, {String? mergeKey}) =>
      formatEachText(label, (_) => attrs, mergeKey: mergeKey);

  /// Like [formatText] with attributes that depend on what a text has now, see
  /// [commonTextAttrs]. `null` leaves it alone.
  void formatEachText(
    String label,
    Json? Function(Json values) attrsOf, {
    String? mergeKey,
  }) {
    final current = page;
    if (current == null) return;
    final changed = <String, Shape>{};
    for (final shape in selectedTexts) {
      if (shape.blocked) continue;
      final content = asJson(shape.json['content']) ?? emptyTextContent;
      final range = shape.id == _editingTextId ? textRange : null;
      final attrs = attrsOf(
        commonTextAttrs([
          range == null
              ? content
              : sliceContent(content, range.start, range.end),
        ]),
      );
      if (attrs == null) continue;
      final next = formatContent(
        content,
        attrs,
        range: shape.id == _editingTextId ? _textRange : null,
      );
      changed[shape.id] = fitText(withContent(shape, next));
    }
    if (changed.isEmpty) return;
    refitGroupsAround(current, changed);
    apply(label, changed, mergeKey: _keyed(mergeKey));
  }

  bool _refitsLater = false;

  /// Measures texts again whose font was still missing while editing. This
  /// belongs to the last step and does not become one of its own.
  void refitTexts() {
    final current = page;
    if (current == null) return;
    // In the middle of dragging it would get in the way of the step.
    if (_refitsLater = _interactionBase != null) return;
    final changed = <String, Shape>{};
    for (final MapEntry(:key, :value)
        in FontRequests.provisional.entries.toList()) {
      final shape = current[key];
      // On another page or already different again.
      if (shape == null || !identical(shape.json['content'], value)) continue;
      final fitted = fitText(shape);
      if (!identical(fitted, shape)) changed[key] = fitted;
    }
    if (changed.isEmpty) return;
    refitGroupsAround(current, changed);
    final from = _document!;
    final to = settle(current, current.withShapes(changed));
    _record(tr('Fit text'), from, from.withPage(to), to, amends: true);
    notifyListeners();
  }

  /// How the text grows with its content: `auto-width`, `auto-height`, `fixed`.
  void setGrowType(String growType) {
    final current = page;
    if (current == null) return;
    final changed = {
      for (final shape in selectedTexts)
        if (!shape.blocked && shape.json['growType'] != growType)
          shape.id: fitText(
            shape.patched({'growType': growType}, touch: 'text-font-group'),
          ),
    };
    if (changed.isEmpty) return;
    refitGroupsAround(current, changed);
    apply(tr('Text size'), changed);
  }

  // --- Attributes ---------------------------------------------------------

  /// With [content], what lies in selected groups changes instead of them.
  void updateSelected(
    String label,
    Shape Function(Shape shape) update, {
    bool Function(Shape shape)? where,
    bool content = false,
    String? mergeKey,
  }) {
    final changed = <String, Shape>{};
    for (final shape in content ? selectedContent() : selectedShapes) {
      if (where != null && !where(shape)) continue;
      final next = update(shape);
      if (!identical(next, shape)) changed[shape.id] = next;
    }
    apply(label, changed, mergeKey: _keyed(mergeKey));
  }

  final List<int> _digits = [];
  Duration _firstDigit = Duration.zero;
  int _digitRuns = 0;

  /// Opacity through the number keys: 4 is 40 %, 0 is 100 %.
  void pressOpacity(int digit, Duration at) {
    if (_digits.isEmpty ||
        at - _firstDigit > const Duration(milliseconds: 600)) {
      _digits.clear();
      _firstDigit = at;
      _digitRuns++;
    }
    _digits.add(digit);
    final opacity = _digits.length == 1 && digit == 0
        ? 1.0
        : int.parse(_digits.join()) / math.pow(10, _digits.length);
    updateSelected(
      tr('Opacity'),
      (s) => s.patched({'opacity': opacity}, touch: 'layer-effects-group'),
      where: (s) => !s.blocked,
      mergeKey: 'digits-$_digitRuns',
    );
  }

  /// Steps are only combined as long as the same selection is being edited.
  String? _keyed(String? mergeKey) =>
      mergeKey == null ? null : '$mergeKey/${_selection.join(',')}';

  /// Colors for the color picker.
  ColorPalette get palette => ColorPalette.of(
    _document!,
    page!,
    onAdd: (hex, opacity) =>
        assets.addColor({'color': hex, 'opacity': opacity}),
  );

  /// Colors on the selection and everything inside it.
  List<UsedColor> get selectionColors {
    final current = page;
    return current == null ? const [] : colorsIn(current, _topmost(current));
  }

  /// Changes a color wherever it occurred in the selection.
  void recolor(
    UsedColor color,
    Json Function(Json paint) edit, {
    String? mergeKey,
  }) {
    final current = page;
    if (current == null) return;
    apply(
      tr('Selected colors'),
      recolored(current, color.places, edit),
      mergeKey: _keyed(mergeKey),
    );
  }

  /// Sets [hex] or [item] as the top fill or stroke, in selected groups on
  /// everything inside, like `apply-color-from-palette` in Penpot. Returns why
  /// it did not work.
  String? applyPaletteColor({
    String? hex,
    LibraryItem? item,
    String? fileId,
    double opacity = 1,
    bool asStroke = false,
    String? mergeKey,
  }) {
    final current = page;
    if (current == null) return null;
    final kind = asStroke ? PaintKind.stroke : PaintKind.fill;
    Json paint(Json entry) => item == null
        ? withColor(entry, kind.prefix, color: hex, opacity: opacity)
        : withLibraryColor(entry, kind.prefix, item, fileId ?? current.fileId);
    if (!asStroke && _editingTextId != null) {
      formatText(tr('Text color'), {
        'fills': [paint(const {})],
      }, mergeKey: mergeKey);
      return null;
    }
    final targets = <Shape>[];
    void collect(Shape shape) {
      if (shape.type == ShapeType.group) {
        shape.children.map((id) => current[id]).nonNulls.forEach(collect);
      } else if (kind.appliesTo(shape)) {
        targets.add(shape);
      }
    }

    selectedShapes.forEach(collect);
    if (targets.isEmpty) return tr('First select something that has a color.');
    final changed = <String, Shape>{};
    for (final shape in targets) {
      if (shape.blocked) continue;
      if (shape.type == ShapeType.text && !asStroke) {
        final content = asJson(shape.json['content']) ?? emptyTextContent;
        changed[shape.id] = withContent(
          shape,
          formatContent(content, {
            'fills': [paint(const {})],
          }),
        );
      } else {
        final ready = kind.of(shape).isEmpty ? addPaint(shape, kind) : shape;
        changed[shape.id] = patchPaint(ready, kind, 0, paint);
      }
    }
    if (changed.isEmpty) return tr('The selection is locked.');
    apply(kind.label, changed, mergeKey: _keyed(mergeKey));
    return null;
  }

  /// Applies a typography from the library to selected text. Returns why it did
  /// not work.
  String? applyTypography(LibraryItem item, {String? fileId}) {
    if (selectedTexts.isEmpty) return tr('First select a text layer.');
    formatText(tr('Text style'), typographyAttrs(item, fileId ?? page!.fileId));
    return null;
  }

  /// Library of the open file.
  FileLibrary get library => libraryOf(page!.fileId);

  /// Library of the file [fileId]. A package often holds several, and a page
  /// can also belong to one that came along.
  FileLibrary libraryOf(String fileId) {
    final document = _document!;
    if (!identical(document.entries, _librariesOf)) {
      _librariesOf = document.entries;
      _libraries.clear();
    }
    return _libraries[fileId] ??= FileLibrary(document, fileId);
  }

  Object? _librariesOf;
  final Map<String, FileLibrary> _libraries = {};

  // --- Images -------------------------------------------------------------

  /// Stores an image in the file and returns the entry for a fill.
  Json addImage(ImageAsset image) {
    final (next, mediaId) = withImage(_document!, page!.fileId, image, newId);
    _document = next;
    notifyListeners();
    return image.reference(mediaId);
  }

  /// Inserts images in their original size around [center], side by side.
  void insertImages(List<ImageAsset> images, Offset center) {
    if (page == null || images.isEmpty) return;
    const gap = 20.0;
    final total = images.fold(-gap, (sum, image) => sum + image.width + gap);
    var left = (center.dx - total / 2).roundToDouble();
    final ids = <String>[];
    batch(tr('Insert image'), () {
      for (final image in images) {
        final reference = addImage(image);
        final top = (center.dy - image.height / 2).roundToDouble();
        final rect = Rect.fromLTWH(
          left,
          top,
          image.width.toDouble(),
          image.height.toDouble(),
        );
        insertDrawn(tr('Insert image'), rect.center, (id, parent) {
          ids.add(id);
          return createShape(
            id: id,
            tool: EditorTool.rect,
            rect: rect,
            parent: parent,
          ).patched({
            'name': image.name,
            'proportion': image.width / image.height,
            'proportionLock': true,
            'fills': [withImagePaint(const {}, 'fill', reference)],
          });
        });
        left += image.width + gap;
      }
    });
    select(ids);
  }

  /// Turns every one of [images] and [svgs] into a component around [center].
  void addComponents(
    List<ImageAsset> images,
    List<SvgFile> svgs,
    Offset center,
  ) {
    if (page == null || images.isEmpty && svgs.isEmpty) return;
    batch(tr('Create components'), () {
      for (final image in images) {
        insertImages([image], center);
        createComponentFromSelection();
      }
      for (final svg in svgs) {
        insertSvg(svg, center);
        createComponentFromSelection();
      }
    });
  }

  /// Inserts [file] as a group around [center]. Reports what could not be taken
  /// over.
  ///
  /// Without [into], the position decides which board it goes into.
  String? insertSvg(SvgFile file, Offset center, {String? into}) {
    final current = page;
    if (current == null) return null;
    final parent = into == null
        ? drawingParentAt(current, center)
        : current[into]!;
    final corner = center - file.size.center(Offset.zero);
    final result = batch(tr('Paste SVG'), () {
      final result = svgShapes(
        file,
        parent: parent,
        topLeft: Offset(corner.dx.roundToDouble(), corner.dy.roundToDouble()),
        fonts: [...fonts.fonts, ...fonts.usedIn(_document!)],
        addImage: addImage,
      );
      final (:index, :cell) = into == null
          ? _placeAt(page!, parent, center)
          : (index: parent.isFlex ? flowEnd(parent) : null, cell: null);
      final root = result.rootId;
      _replacePage(
        tr('Paste SVG'),
        _withCell(
          _withChild(
            page!.withShapes(result.shapes),
            parent,
            result.shapes[root]!,
            index,
          ),
          parent.id,
          root,
          cell,
        ),
      );
      return result;
    });
    select([result.rootId]);
    final notes = [
      if (result.skipped.isNotEmpty)
        tr('Not imported: {0}', [result.skipped.join(', ')]),
      if (result.onlyInPenpot.isNotEmpty)
        tr('Only visible in Penpot: {0}', [result.onlyInPenpot.join(', ')]),
    ];
    return notes.isEmpty ? null : notes.join('. ');
  }

  void setHidden(Shape shape, bool hidden) => setAllHidden([shape], hidden);

  void setAllHidden(Iterable<Shape> shapes, bool hidden) => apply(
    hidden ? tr('Hide') : tr('Show'),
    unhuggedAround(page!, {
      for (final shape in shapes)
        if (shape.hidden != hidden)
          shape.id: shape.patched({
            'hidden': hidden,
          }, touch: 'visibility-group'),
    }),
  );

  // --- Layout -------------------------------------------------------------

  /// Why no layout can be applied to the selection, otherwise `null`.
  String? _layoutBlocker(PenpotPage current, List<Shape> shapes) {
    for (final shape in shapes) {
      if (shape.blocked) return tr('“{0}” is locked', [shape.name]);
    }
    if (_isPlainBoard(shapes)) return null;
    if (shapes.any((s) => current[s.parentId]?.isVariantContainer ?? false)) {
      return tr('A component with variants can only contain variants');
    }
    final parent = groupParent(current, {for (final shape in shapes) shape.id});
    if (parent == null) return tr('Nothing selected');
    for (final shape in shapes) {
      final reason = relocateBlocker(current, shape, parent);
      if (reason != null) return tr('“{0}”: {1}', [shape.name, reason]);
    }
    return null;
  }

  static bool _isPlainBoard(List<Shape> shapes) =>
      shapes.length == 1 &&
      shapes.single.type == ShapeType.frame &&
      !shapes.single.hasLayout;

  bool get canAddLayout => _selection.isNotEmpty && !canRemoveLayout;

  bool get canRemoveLayout {
    final shapes = selectedShapes;
    return shapes.isNotEmpty && shapes.every((s) => s.hasLayout && !s.blocked);
  }

  /// Shift+A as in Penpot, with Ctrl for a grid: a board gets a layout,
  /// everything else a board with a layout around it. If the selection already
  /// has one, it disappears.
  String? toggleLayout([LayoutKind kind = LayoutKind.flex]) {
    stopTextEditing();
    cancelInteraction();
    final current = page;
    if (current == null || _selection.isEmpty) return null;
    if (canRemoveLayout) {
      _replacePage(tr('Remove layout'), _selection.fold(current, removeLayout));
      return null;
    }
    return setLayout(kind);
  }

  /// Gives the selection a layout of [kind]. A board that already has one gets
  /// it instead.
  String? setLayout(LayoutKind kind) {
    stopTextEditing();
    cancelInteraction();
    final current = page;
    if (current == null || _selection.isEmpty) return null;
    final shapes = _topmost(current);
    if (shapes.singleOrNull case final board? when board.hasLayout) {
      if (_shapeBlocker(board) case final reason?) return reason;
      if (kind == LayoutKind.flex ? board.isFlex : board.isGrid) return null;
      _replacePage(
        tr('Add {0}', [kind.label]),
        addLayout(current, board.id, kind),
      );
      return null;
    }
    final reason = _layoutBlocker(current, shapes);
    if (reason != null) return reason;
    if (_isPlainBoard(shapes)) {
      _replacePage(
        tr('Add {0}', [kind.label]),
        addLayout(current, shapes.single.id, kind),
      );
      return null;
    }
    if (shapes.any(
      (s) => current.ancestorsOf(s.id).any((a) => a.type == ShapeType.boolean),
    )) {
      return tr('A boolean shape cannot contain boards.');
    }
    final id = newId();
    _replacePage(
      tr('Add {0}', [kind.label]),
      wrapInLayout(
        current,
        {for (final shape in shapes) shape.id},
        boardId: id,
        kind: kind,
      ),
    );
    select([id]);
    return null;
  }

  /// Sets layout attributes of the selection. [where] limits for which shapes.
  void setLayoutAttrs(
    String label,
    Json Function(Shape shape) attrs, {
    bool Function(Shape shape)? where,
    String? mergeKey,
  }) {
    final current = page;
    if (current == null) return;
    var next = current;
    for (final shape in selectedShapes) {
      if (where != null && !where(shape)) continue;
      next = withLayoutAttrs(next, [shape.id], attrs(shape));
    }
    if (identical(next, current)) return;
    apply(label, {
      for (final shape in next.changedSince(current)) shape.id: shape,
    }, mergeKey: _keyed(mergeKey));
  }

  // --- Grid ---------------------------------------------------------------

  /// Grid whose rows and columns can currently be adjusted.
  Shape? get selectedGrid {
    final shapes = selectedShapes;
    return shapes.length == 1 && shapes.single.isGrid ? shapes.single : null;
  }

  /// Cell of the selected element together with its grid.
  ({Shape grid, GridCell cell})? get selectedCell {
    final shapes = selectedShapes;
    final parent = shapes.length == 1 ? page![shapes.single.parentId] : null;
    if (parent == null || !parent.isGrid) return null;
    final cell = GridPlan(parent).cellOf(shapes.single.id);
    return cell == null ? null : (grid: parent, cell: cell);
  }

  /// Why the rows and columns of [grid] cannot be rebuilt, otherwise `null`. In
  /// copies, the order of the children belongs to the template.
  String? gridBlocker(Shape grid) {
    if (grid.blocked) return tr('Locked');
    return grid.isCopy ||
            (page?.ancestorsOf(grid.id).any((a) => a.isCopy) ?? false)
        ? tr('part of a component copy')
        : null;
  }

  /// Changes rows, columns or cells of [grid]. [moves] tells whether children
  /// can change their cell. Returns a message if that is not possible.
  String? editGridOf(
    Shape grid,
    String label,
    void Function(GridPlan plan) edit, {
    bool moves = true,
    String? mergeKey,
  }) {
    final reason = moves ? gridBlocker(grid) : null;
    if (reason != null) return reason;
    final next = editGrid(grid, edit);
    if (!identical(next, grid)) {
      apply(label, {grid.id: next}, mergeKey: _keyed(mergeKey));
    }
    return null;
  }

  void setBlocked(Shape shape, bool blocked) => setAllBlocked([shape], blocked);

  void setAllBlocked(Iterable<Shape> shapes, bool blocked) =>
      apply(blocked ? tr('Lock') : tr('Unlock'), {
        for (final shape in shapes)
          if (shape.blocked != blocked)
            shape.id: shape.patched({
              'blocked': blocked,
            }, touch: 'modifiable-group'),
      });

  /// Element whose name is being edited in the layer list.
  String? get renaming => _renaming;
  String? _renaming;
  set renaming(String? value) {
    if (value == _renaming) return;
    _renaming = value;
    notifyListeners();
  }

  /// Locks or releases the ratio of width and height of the selection. If it
  /// differs, it applies to all afterwards.
  void toggleProportions() {
    final on = !selectedShapes.every((shape) => shape.keepsRatio);
    updateSelected(
      tr('Aspect ratio'),
      (shape) => shape.patched({
        'proportionLock': on,
        if (on)
          'proportion': shape.selrect.height == 0
              ? 1
              : shape.selrect.width / shape.selrect.height,
      }, touch: 'geometry-group'),
    );
  }

  /// Whether the selected board is the thumbnail of the file. `null` if not
  /// exactly one board is selected.
  bool? get isThumbnail => switch (selectedShapes) {
    [final only] when only.type == ShapeType.frame =>
      only.json['useForThumbnail'] == true,
    _ => null,
  };

  /// Makes the selected board the thumbnail of the file in Penpot. There is
  /// only one.
  void toggleThumbnail() {
    final on = isThumbnail;
    if (on == null) return;
    final id = _selection.single;
    replaceDocument(tr('Thumbnail'), (document) {
      var next = document;
      for (final page in document.pages) {
        if (page.fileId != this.page!.fileId) continue;
        next = next.withPage(
          page.withShapes({
            for (final shape in page.objects.values)
              if (shape.id == id)
                shape.id: on
                    ? shape.patched(const {}, remove: ['useForThumbnail'])
                    : shape.patched(const {'useForThumbnail': true})
              else if (shape.json['useForThumbnail'] == true)
                shape.id: shape.patched(const {}, remove: ['useForThumbnail']),
          }),
        );
      }
      return next;
    });
  }

  void rename(Shape shape, String name) {
    final trimmed = name.trim();
    if (shape.isMainComponent && shape.json['variantId'] != null) {
      // The name belongs to the set, variants differ in their properties.
      if (trimmed.isNotEmpty && trimmed != variants.formulaOf(shape)) {
        variants.setFormula(shape, trimmed);
      }
      return;
    }
    if (trimmed.isEmpty || trimmed == shape.name) return;
    apply(tr('Rename'), {
      shape.id: shape.patched({'name': trimmed}, touch: 'name-group'),
    });
  }

  // --- Camera -------------------------------------------------------------

  Rect get contentBounds => _boundsOf(shownPage?.root.children ?? const []);

  Rect get selectionBounds => _boundsOf(_selection);

  Rect _boundsOf(Iterable<String> ids) {
    Rect? result;
    for (final id in ids) {
      final shape = page?[id];
      if (shape == null || shape.hidden) continue;
      result = result?.expandToInclude(shape.bounds) ?? shape.bounds;
    }
    return result ?? Rect.zero;
  }

  @override
  void dispose() {
    camera.dispose();
    guides.hovered.dispose();
    grids.hovered.dispose();
    super.dispose();
  }
}
