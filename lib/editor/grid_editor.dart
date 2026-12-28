import 'dart:math' as math;
import 'dart:ui';

import 'package:flutter/foundation.dart';

import '../format/json_utils.dart';
import '../l10n/l10n.dart';
import '../model/document.dart';
import '../model/shape.dart';
import '../render/camera.dart';
import 'duplicate.dart';
import 'editor_controller.dart';
import 'expression.dart';
import 'grid_cells.dart';
import 'grid_layout.dart';
import 'layout_attrs.dart';
import 'layout_edit.dart';
import 'reflow.dart';
import 'shape_factory.dart';
import 'structure.dart';

/// Column or row, counted from 0.
typedef TrackRef = ({int index, bool column});

/// Edit the grid of a board on the canvas: select and merge cells, drag columns
/// and rows. After `grid_layout/editor.cljs` and `shape_layout.cljs` in Penpot.
class GridEditor {
  GridEditor(this._editor);

  final EditorController _editor;

  String? _boardId;
  Set<String> _picked = const {};

  /// Remembered by “Copy rows” and “Copy columns”.
  ({bool column, List<int> indices})? _copied;

  /// Position of the columns and rows at the start of dragging.
  GridResult? _start;

  /// Column or row whose size is being entered as text.
  TrackRef? get editing => _editing;
  TrackRef? _editing;
  set editing(TrackRef? value) {
    if (value == _editing) return;
    _editing = value;
    _editor.refresh();
  }

  /// Column or row under the pointer in the sidebar.
  final ValueNotifier<TrackRef?> hovered = ValueNotifier(null);

  /// Board whose grid is being edited.
  Shape? get board {
    final shape = _editor.page?[_boardId ?? ''];
    return shape == null || !shape.isGrid ? null : shape;
  }

  bool get isActive => board != null;

  /// Selected cells, as far as they still exist.
  Set<String> get selection => {for (final cell in cells) cell.id};

  List<GridCell> get cells {
    final board = this.board;
    if (board == null || _picked.isEmpty) return const [];
    return [
      for (final cell in GridPlan(board).sorted)
        if (_picked.contains(cell.id)) cell,
    ];
  }

  void start(String id) {
    final shape = _editor.page?[id];
    if (shape == null || !shape.isGrid || shape.blocked) return;
    _editor
      ..stopTextEditing()
      ..paths.stop()
      ..crop.stop()
      ..select([id]);
    _forget();
    _boardId = id;
    _editor.refresh();
  }

  void stop() {
    if (_boardId == null) return;
    _forget();
    _editor.refresh();
  }

  /// Forgets cells that no longer exist, and ends with the board. Runs before
  /// every notification of the editor, while dragging only afterwards.
  void sync() {
    if (_boardId == null || _editor.isInteracting) return;
    if (board == null) return _forget();
    if (_picked.isNotEmpty) _picked = selection;
  }

  void _forget() {
    _boardId = null;
    _picked = const {};
    _copied = null;
    _editing = null;
    _start = null;
    hovered.value = null;
  }

  /// Brings the board to the center without zooming.
  void locate() {
    final center = board?.bounds.center;
    if (center == null) return;
    final zoom = _editor.camera.value.zoom;
    _editor.camera.value = Camera(
      zoom: zoom,
      pan: _editor.snapping.viewSize.center(Offset.zero) - center * zoom,
    );
  }

  // --- Selection ------------------------------------------------------------

  /// With [toggle] the cell is added, with [range] everything up to it. A
  /// selected one is dropped with both.
  void pick(String cellId, {bool toggle = false, bool range = false}) {
    final board = this.board;
    if (board == null) return;
    final now = selection;
    if (now.contains(cellId) && (toggle || range)) {
      _pick({...now}..remove(cellId));
    } else if (toggle) {
      _pick({...now, cellId});
    } else if (range) {
      final plan = GridPlan(board);
      final area = GridPlan.areaOf([
        for (final id in {...now, cellId}) plan.cells[id]!,
      ]);
      _pick({for (final cell in plan.cellsIn(area)) cell.id});
    } else {
      _pick({cellId});
    }
  }

  /// Selects all cells of a column or row.
  void pickTrack(TrackRef track) {
    final board = this.board;
    if (board == null) return;
    _pick({
      for (final cell in GridPlan(
        board,
      ).cellsAlong(track.index, column: track.column))
        cell.id,
    });
  }

  void clear() => _pick(const {});

  void _pick(Set<String> next) {
    _picked = next;
    _editor.refresh();
  }

  // --- Cells ----------------------------------------------------------------

  /// Whether the selection is a rectangle without gaps.
  bool get formsArea => GridPlan.isArea(cells);

  String? _edit(
    String label,
    void Function(GridPlan plan) edit, {
    bool moves = true,
    String? mergeKey,
  }) => switch (board) {
    null => null,
    final board => _editor.editGridOf(
      board,
      label,
      edit,
      moves: moves,
      mergeKey: mergeKey,
    ),
  };

  String? merge() {
    final ids = selection;
    return formsArea
        ? _edit(tr('Merge cells'), (plan) => plan.merge(ids))
        : null;
  }

  /// Turns the selection into an area that still needs a name.
  String? createArea() {
    final ids = selection;
    return formsArea
        ? _edit(
            tr('Create area'),
            (plan) => plan.nameArea(plan.merge(ids)!, ''),
          )
        : null;
  }

  /// Board that fills the selected cells. What lies in them goes inside.
  String? createBoard() {
    final grid = board;
    final page = _editor.page;
    final cells = this.cells;
    if (grid == null || page == null || !GridPlan.isArea(cells)) return null;
    final inside = {
      for (final cell in cells)
        for (final id in cell.shapes)
          if (page[id] != null) id,
    };
    final reason =
        _editor.gridBlocker(grid) ??
        inside
            .map((id) => relocateBlocker(page, page[id]!, grid))
            .nonNulls
            .firstOrNull;
    if (reason != null) return reason;
    final id = newId();
    _editor.replacePage(tr('Create board'), (page) {
      var next = inside.isEmpty
          ? _withEmptyBoard(page, grid, id, GridPlan.areaOf(cells))
          : newBoardAround(page, inside, boardId: id);
      next = next.withShapes({
        id: patchLayout(next[id]!, const {
          'layoutItemHSizing': 'fill',
          'layoutItemVSizing': 'fill',
        }),
      });
      return next.withShapes({
        grid.id: editGrid(next[grid.id]!, (plan) {
          final target = plan.merge([for (final cell in cells) cell.id]);
          if (target != null) plan.seat(id, target);
        }),
      });
    });
    return null;
  }

  static PenpotPage _withEmptyBoard(
    PenpotPage page,
    Shape grid,
    String id,
    GridArea area,
  ) {
    final result = gridOf(page, grid);
    final (x, width) = result.columns.range(area.column, area.columnSpan)!;
    final (y, height) = result.rows.range(area.row, area.rowSpan)!;
    final size = Size(math.max(0.01, width), math.max(0.01, height));
    final center = boardAxes(grid).apply(Offset(x + width / 2, y + height / 2));
    final made = createShape(
      id: id,
      tool: EditorTool.board,
      rect: Rect.fromCenter(
        center: center,
        width: size.width,
        height: size.height,
      ),
      parent: grid,
    ).patched(const {'fills': <Json>[], 'hideInViewer': true});
    return page.withShapes({
      id: made,
      grid.id: grid.patched({
        'shapes': [...grid.children, id],
      }),
    });
  }

  // --- Columns and rows -----------------------------------------------------

  static String nameOf({required bool column}) =>
      column ? tr('column') : tr('row');

  /// All sizes of one direction as they are in the file.
  List<Json> tracks({required bool column}) =>
      asJsonList(board?.json[column ? 'layoutGridColumns' : 'layoutGridRows']);

  String? addTrack({required bool column, int? index}) => _edit(
    tr('Add {0}', [nameOf(column: column)]),
    (plan) => plan.addTrack(column: column, index: index),
  );

  /// Removes a column or row, [withShapes] together with everything in it. One
  /// has to stay.
  String? removeTrack(TrackRef track, {bool withShapes = false}) {
    final board = this.board;
    final (:index, :column) = track;
    if (board == null || tracks(column: column).length < 2) return null;
    final name = nameOf(column: column);
    void drop(GridPlan plan) => plan.removeTrack(index, column: column);
    if (!withShapes) return _edit(tr('Delete {0}', [name]), drop);
    final reason = _editor.gridBlocker(board);
    if (reason != null) return reason;
    final doomed = {
      for (final cell in GridPlan(board).cellsAlong(index, column: column))
        ...cell.shapes,
    };
    String? notice;
    _editor.batch(tr('Delete {0} and shapes', [name]), () {
      if (doomed.isNotEmpty) {
        _editor.select(doomed);
        notice = _editor.deleteSelection();
      }
      _editor.replacePage(
        tr('Delete {0}', [name]),
        (page) => page.withShapes({board.id: editGrid(page[board.id]!, drop)}),
      );
      _editor.select([board.id]);
    });
    // The other selection in between has ended the mode.
    _boardId = board.id;
    _editor.refresh();
    return notice;
  }

  /// Moves a column or row before the gap [slot]. Without [withContent] only
  /// the size moves.
  String? moveTrack(TrackRef track, int slot, {bool withContent = true}) {
    final to = track.index < slot ? slot - 1 : slot;
    if (to == track.index) return null;
    return _edit(
      tr('Move {0}', [nameOf(column: track.column)]),
      (plan) => plan.moveTrack(
        track.index,
        to,
        column: track.column,
        withContent: withContent,
      ),
      moves: withContent,
    );
  }

  /// Inserts a copy right behind it, with its content.
  String? duplicateTrack(TrackRef track) => _copyTracks(
    tr('Duplicate {0}', [nameOf(column: track.column)]),
    [track.index],
    column: track.column,
    at: track.index + 1,
  );

  /// Whether the selection consists of whole columns or whole rows.
  bool completes({required bool column}) {
    final cells = this.cells;
    if (cells.isEmpty) return false;
    final area = GridPlan.areaOf(cells);
    final span = column ? area.rowSpan : area.columnSpan;
    return span == tracks(column: !column).length;
  }

  void copyTracks({required bool column}) {
    if (!completes(column: column)) return;
    final area = GridPlan.areaOf(cells);
    final first = (column ? area.column : area.row) - 1;
    final count = column ? area.columnSpan : area.rowSpan;
    _copied = (
      column: column,
      indices: [for (var i = 0; i < count; i++) first + i],
    );
    _editor.refresh();
  }

  bool get canPasteTracks {
    final board = this.board;
    final copied = _copied;
    return board != null &&
        copied != null &&
        copied.indices.last < tracks(column: copied.column).length &&
        _editor.gridBlocker(board) == null;
  }

  /// Appends copies of the remembered columns or rows at the end.
  String? pasteTracks() {
    final copied = _copied;
    if (copied == null || !canPasteTracks) return null;
    return _copyTracks(
      tr('Insert {0}s', [nameOf(column: copied.column)]),
      copied.indices,
      column: copied.column,
      at: tracks(column: copied.column).length,
    );
  }

  String? _copyTracks(
    String label,
    List<int> indices, {
    required bool column,
    required int at,
  }) {
    final board = this.board;
    final page = _editor.page;
    final document = _editor.document;
    if (board == null || page == null || document == null) return null;
    final reason = _editor.gridBlocker(board);
    if (reason != null) return reason;
    final plan = GridPlan(board);
    // What starts in an earlier column and only passes through does not count.
    final shapes = {
      for (final index in indices)
        for (final cell in plan.cellsAlong(index, column: column))
          if ((column ? cell.column : cell.row) == index + 1)
            for (final id in cell.shapes) ?page[id],
    };
    for (final shape in shapes) {
      final blocker = duplicateBlocker(document, page, shape);
      if (blocker != null) return tr('“{0}”: {1}', [shape.name, blocker]);
    }
    final copy = cloneShapes(
      page,
      source: page,
      originals: shapes,
      delta: Offset.zero,
    );
    final roots = inPaintOrder(page, {for (final shape in shapes) shape.id});
    final ids = {for (final (i, root) in roots.indexed) root.id: copy.ids[i]};
    _editor.replacePage(
      label,
      (_) => copy.page.withShapes({
        board.id: editGrid(copy.page[board.id]!, (plan) {
          for (final (offset, index) in indices.indexed) {
            plan.copyTrack(index, at + offset, ids, column: column);
          }
        }),
      }),
      components: copy.components,
    );
    return null;
  }

  /// Size as text, as shown on the canvas.
  static String sizeText(Json track) {
    final size = GridTrack.fromJson(track);
    return switch (size.type) {
      TrackType.fixed => '${formatNumber(size.value)}PX',
      TrackType.percent => '${formatNumber(size.value)}%',
      TrackType.flex => '${formatNumber(size.value)}FR',
      TrackType.auto => 'AUTO',
    };
  }

  /// Reads what someone enters as a size. What contains no number follows the
  /// content.
  static Json parseSize(String text) {
    final clean = text.trim().toUpperCase().replaceAll(',', '.');
    final number = double.tryParse(
      RegExp(r'^\d+(\.\d+)?').stringMatch(clean) ?? '',
    );
    if (clean.endsWith('%')) return {'type': 'percent', 'value': number ?? 50};
    if (clean.endsWith('FR')) return {'type': 'flex', 'value': number ?? 1};
    if (number != null) return {'type': 'fixed', 'value': number};
    return {'type': 'auto', 'value': null};
  }

  void setSize(TrackRef track, String text) {
    final sizes = tracks(column: track.column);
    if (track.index >= sizes.length) return;
    if (text.trim().toUpperCase() == sizeText(sizes[track.index])) return;
    _edit(
      tr('Size of {0}', [nameOf(column: track.column)]),
      (plan) =>
          plan.setTrack(track.index, parseSize(text), column: track.column),
      moves: false,
    );
  }

  // --- Dragging -------------------------------------------------------------

  /// Starts dragging on the grid. Reports why it is not possible.
  String? beginDrag({required bool moves}) {
    final board = this.board;
    final page = _editor.page;
    if (board == null || page == null) return null;
    final reason = moves ? _editor.gridBlocker(board) : null;
    if (reason != null) return reason;
    _editor.beginInteraction();
    _start = gridOf(page, board);
    return null;
  }

  void _preview(void Function(GridPlan plan) edit) {
    final id = _boardId;
    if (id == null) return;
    _editor.preview((base) {
      final next = editGrid(base[id]!, edit);
      return identical(next, base[id]) ? base : base.withShapes({id: next});
    });
  }

  /// Drags the side [side] of a cell to the field at [at], measured in the
  /// board. `resize-cell-handler` in Penpot.
  void dragCell(GridCell cell, CellSide side, Offset at) {
    final start = _start;
    if (start == null || !_editor.isInteracting) return;
    final row = start.rows.numberAt(at.dy) ?? cell.row;
    final column = start.columns.numberAt(at.dx) ?? cell.column;
    final bottom = cell.row + cell.rowSpan;
    final right = cell.column + cell.columnSpan;
    final top = side == CellSide.top ? math.min(bottom - 1, row) : cell.row;
    final left = side == CellSide.left
        ? math.min(right - 1, column)
        : cell.column;
    final low = side == CellSide.bottom ? math.max(cell.row, row) + 1 : bottom;
    final end = side == CellSide.right
        ? math.max(cell.column, column) + 1
        : right;
    if ((top, left, low, end) == (cell.row, cell.column, bottom, right)) {
      return _preview((_) {});
    }
    _preview(
      (plan) => plan.place(
        cell.id,
        row: top,
        column: left,
        rowSpan: low - top,
        columnSpan: end - left,
      ),
    );
  }

  /// Drags the border before the column or row [edge] by [delta]. Both
  /// neighbors get a fixed size. `use-resize-track` in Penpot.
  void dragEdge(TrackRef edge, double delta) {
    final start = _start;
    if (start == null || !_editor.isInteracting) return;
    final (:index, :column) = edge;
    final sizes = (column ? start.columns : start.rows).sizes;
    Json fixed(double size) => {
      'type': 'fixed',
      'value': math.max(
        0.0,
        _editor.snapping.onPixels ? size.roundToDouble() : size,
      ),
    };
    _preview((plan) {
      if (index > 0) {
        plan.setTrack(
          index - 1,
          fixed(sizes[index - 1] + delta),
          column: column,
        );
      }
      if (index < sizes.length) {
        plan.setTrack(index, fixed(sizes[index] - delta), column: column);
      }
    });
  }

  void commitDrag(String label) {
    _start = null;
    _editor.commitInteraction(label);
  }
}

/// Side of a cell.
enum CellSide { top, right, bottom, left }
