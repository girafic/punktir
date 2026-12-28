import 'dart:math' as math;
import 'dart:ui';

import '../format/json_utils.dart';
import '../model/document.dart';
import '../model/shape.dart';
import 'grid_layout.dart';
import 'layout_attrs.dart';
import 'shape_factory.dart';

/// Row or column as Penpot creates it on its own.
const Json kDefaultTrack = {'type': 'flex', 'value': 1};

/// Rectangle of fields. Rows and columns are counted from 1.
typedef GridArea = ({int row, int column, int rowSpan, int columnSpan});

/// Working copy of the rows, columns and cells of a grid.
///
/// Follows `types/shape/layout.cljc` from Penpot: every cell holds at most one
/// child, and the cells cover the grid without gaps. `auto` cells fill up in
/// order, `manual` cells keep their child.
class GridPlan {
  GridPlan(Shape board)
    : columns = asJsonList(board.json['layoutGridColumns']),
      rows = asJsonList(board.json['layoutGridRows']),
      rowFirst = board.json['layoutGridDir'] != 'column',
      cells = {
        for (final entry
            in (asJson(board.json['layoutGridCells']) ?? const {}).values)
          if (asJson(entry) case final cell?) '${cell['id']}': GridCell(cell),
      };

  /// Grid from the current position of the [children], like `calculate-params`
  /// in Penpot. What overlaps horizontally shares a column.
  GridPlan.arranged(List<Shape> children)
    : columns = [],
      rows = [],
      rowFirst = true,
      cells = {} {
    if (children.isEmpty) {
      _create(row: 1, column: 1, rowSpan: 2, columnSpan: 2);
      columns.addAll(const [kDefaultTrack, kDefaultTrack]);
      rows.addAll(const [kDefaultTrack, kDefaultTrack]);
      return;
    }
    final (byColumn, widths) = _bands(children, (r) => (r.left, r.right));
    final (byRow, heights) = _bands(children, (r) => (r.top, r.bottom));
    columnSizes = widths;
    rowSizes = heights;
    columns.addAll([for (final _ in byColumn) kDefaultTrack]);
    rows.addAll([for (final _ in byRow) kDefaultTrack]);
    rowFirst = columns.length > rows.length;
    _create(
      row: 1,
      column: 1,
      rowSpan: rows.length,
      columnSpan: columns.length,
    );
    // After the first gap everything stays where it is.
    var automatic = true;
    for (var row = 1; row <= rows.length; row++) {
      for (var column = 1; column <= columns.length; column++) {
        final cell = cellAt(row, column)!;
        final shared = byRow[row - 1].where(byColumn[column - 1].contains);
        automatic = automatic && shared.isNotEmpty;
        _update(cell, {
          if (shared.isNotEmpty) 'shapes': [shared.first],
          if (!automatic) 'position': 'manual',
        });
      }
    }
  }

  List<Json> columns;
  List<Json> rows;

  /// Whether cells fill to the right first and then downwards.
  bool rowFirst;
  final Map<String, GridCell> cells;

  /// Extent of the rows from which [GridPlan.arranged] was created.
  List<double> columnSizes = const [];
  List<double> rowSizes = const [];

  static (List<Set<String>>, List<double>) _bands(
    List<Shape> shapes,
    (double, double) Function(Rect r) range,
  ) {
    final sorted = [for (final s in shapes) (id: s.id, range: range(s.bounds))]
      ..sort((a, b) => a.range.$1.compareTo(b.range.$1));
    final bands = <Set<String>>[];
    final sizes = <double>[];
    var end = double.negativeInfinity;
    for (final (:id, :range) in sorted) {
      final (from, to) = range;
      // Equal edges count as overlapping, merely touching does not.
      final joins =
          bands.isNotEmpty && (from < end - 0.001 || (to - end).abs() < 0.001);
      if (joins) {
        bands.last.add(id);
        sizes[sizes.length - 1] += math.max(0, to - end);
        end = math.max(end, to);
      } else {
        bands.add({id});
        sizes.add(to - from);
        end = to;
      }
    }
    return (bands, sizes);
  }

  /// Changed attributes compared to [board].
  Json changesTo(Shape board) {
    final now = <String, Object?>{
      'layoutGridDir': rowFirst ? 'row' : 'column',
      'layoutGridColumns': columns,
      'layoutGridRows': rows,
      'layoutGridCells': {for (final cell in cells.values) cell.id: cell.json},
    };
    return {
      for (final MapEntry(:key, :value) in now.entries)
        if (!sameJson(board.json[key], value)) key: value,
    };
  }

  List<GridCell> get sorted => cells.values.toList()
    ..sort((a, b) {
      final row = a.row.compareTo(b.row);
      final column = a.column.compareTo(b.column);
      return rowFirst
          ? (row != 0 ? row : column)
          : (column != 0 ? column : row);
    });

  GridCell? cellAt(int row, int column) {
    for (final cell in cells.values) {
      if (cell.covers(row, column)) return cell;
    }
    return null;
  }

  GridCell? cellOf(String shapeId) {
    for (final cell in cells.values) {
      if (cell.shapes.contains(shapeId)) return cell;
    }
    return null;
  }

  /// Smallest rectangle around [cells], `cells-coordinates` in Penpot.
  static GridArea areaOf(Iterable<GridCell> cells) {
    final row = cells.map((c) => c.row).reduce(math.min);
    final column = cells.map((c) => c.column).reduce(math.min);
    return (
      row: row,
      column: column,
      rowSpan: cells.map((c) => c.row + c.rowSpan).reduce(math.max) - row,
      columnSpan:
          cells.map((c) => c.column + c.columnSpan).reduce(math.max) - column,
    );
  }

  /// Whether [cells] together form a rectangle without gaps,
  /// `valid-area-cells?`.
  static bool isArea(Iterable<GridCell> cells) {
    if (cells.isEmpty) return false;
    final area = areaOf(cells);
    final fields = cells.fold(0, (sum, c) => sum + c.rowSpan * c.columnSpan);
    return fields == area.rowSpan * area.columnSpan;
  }

  /// Cells that extend into [area].
  Iterable<GridCell> cellsIn(GridArea area) => sorted.where(
    (cell) =>
        cell.row < area.row + area.rowSpan &&
        cell.row + cell.rowSpan > area.row &&
        cell.column < area.column + area.columnSpan &&
        cell.column + cell.columnSpan > area.column,
  );

  /// Cells of the column or row [index], even if they only pass through it.
  List<GridCell> cellsAlong(int index, {required bool column}) => [
    for (final cell in sorted)
      if (index + 1 >= _start(cell, column) &&
          index + 1 < _start(cell, column) + _span(cell, column))
        cell,
  ];

  void _update(GridCell cell, Json attrs) =>
      cells[cell.id] = cell.copyWith(attrs);

  void _create({
    required int row,
    required int column,
    required int rowSpan,
    required int columnSpan,
    bool merged = false,
  }) {
    void add(int row, int column, int rowSpan, int columnSpan) {
      final id = newId();
      cells[id] = GridCell({
        'id': id,
        'row': row,
        'column': column,
        'rowSpan': rowSpan,
        'columnSpan': columnSpan,
        'position': 'auto',
        'alignSelf': 'auto',
        'justifySelf': 'auto',
        'shapes': const <String>[],
      });
    }

    if (merged) {
      add(row, column, rowSpan, columnSpan);
      return;
    }
    for (var r = row; r < row + rowSpan; r++) {
      for (var c = column; c < column + columnSpan; c++) {
        add(r, c, 1, 1);
      }
    }
  }

  // --- Distributing children ----------------------------------------------

  /// Gives every child exactly one cell, like `assign-cells`. If there is not
  /// enough space, columns or rows are added. [children] without those placed
  /// freely.
  void assign(Iterable<String> children) {
    _settle(children.toSet());
    final placed = {for (final cell in cells.values) ...cell.shapes};
    final pending = [
      for (final id in children)
        if (!placed.contains(id)) id,
    ];
    if (pending.isEmpty) return;
    if (columns.isEmpty) addTrack(column: true);
    if (rows.isEmpty) addTrack(column: false);
    int free() => cells.values.where((cell) => cell.shapes.isEmpty).length;
    while (free() < pending.length) {
      addTrack(column: rowFirst);
    }
    final open = [
      for (final cell in sorted)
        if (cell.shapes.isEmpty) cell,
    ];
    for (final (i, id) in pending.indexed) {
      _update(open[i], {
        'shapes': [id],
        'position': 'auto',
      });
    }
  }

  /// Whether exactly [children] have their cells.
  bool _seats(List<String> children) {
    final seated = [for (final cell in cells.values) ...cell.shapes];
    return seated.length == children.length &&
        seated.toSet().containsAll(children);
  }

  /// `assign-cell-positions`: forgets foreign children and closes gaps between
  /// the cells that fill by themselves.
  void _settle(Set<String> children) {
    final seen = <String>{};
    for (final cell in cells.values.toList()) {
      final kept = cell.shapes
          .where(children.contains)
          .where(seen.add)
          .take(1)
          .toList();
      if (kept.length != cell.shapes.length) _update(cell, {'shapes': kept});
    }
    // Everything behind the first empty or fixed cell is fixed.
    var automatic = true;
    for (final cell in sorted) {
      final fixes =
          cell.position == 'auto' &&
          (!cell.isSingle || (!automatic && cell.shapes.isNotEmpty));
      if (fixes) _update(cell, {'position': 'manual'});
      if (fixes || cell.shapes.isEmpty || cell.position == 'manual') {
        automatic = false;
      }
    }
    _refill([
      for (final cell in sorted)
        if (cell.position == 'auto' && cell.isSingle) cell,
    ]);
  }

  /// Moves the children of [order] up one after the other.
  void _refill(List<GridCell> order, [Iterable<String>? shapes]) {
    final next = (shapes ?? [for (final cell in order) ...cell.shapes])
        .toList();
    for (final (i, cell) in order.indexed) {
      final wanted = i < next.length ? [next[i]] : const <String>[];
      if (!sameJson(cell.shapes, wanted)) _update(cell, {'shapes': wanted});
    }
  }

  /// Puts [ids] down starting at the cell at [row] and [column]. What lies
  /// there moves on to the next free cell.
  void push(List<String> ids, int row, int column) {
    // Back into its own cell: nothing to do, it even stays automatic.
    if (ids.length == 1 &&
        (cellAt(row, column)?.shapes.contains(ids.single) ?? false)) {
      return;
    }
    for (final cell in cells.values.toList()) {
      if (cell.shapes.any(ids.contains)) {
        _update(cell, {'shapes': const <String>[]});
      }
    }
    final order = [for (final cell in sorted) cell.id];
    final start = order.indexWhere((id) => cells[id]!.covers(row, column));
    if (start < 0) return;
    for (final (i, id) in ids.indexed) {
      final at = start + i;
      if (at >= order.length) return;
      _pushOn(order, at);
      _update(cells[order[at]]!, {
        'position': 'manual',
        'shapes': [id],
      });
    }
  }

  /// Clears cell [index] of [order]. If something no longer fits at the end, it
  /// has no cell and [assign] finds a new one.
  void _pushOn(List<String> order, int index) {
    var carried = cells[order[index]]!;
    if (carried.shapes.isEmpty) return;
    _update(carried, {'shapes': const <String>[]});
    for (final id in order.skip(index + 1)) {
      final next = cells[id]!;
      _update(next, {'shapes': carried.shapes, 'position': carried.position});
      if (next.shapes.isEmpty) return;
      carried = next;
    }
  }

  /// Gives [to] the first cell that holds one of [from]. For groups and boards
  /// that take the place of their content, and the other way round.
  void replace(Iterable<String> from, String to) {
    for (final cell in sorted) {
      if (!cell.shapes.any(from.contains)) continue;
      _update(cell, {
        'shapes': [to],
      });
      return;
    }
  }

  /// Distributes the children to the occupied cells by their order in
  /// [children], the topmost first.
  void reseat(List<String> children) {
    final taken = [
      for (final cell in sorted)
        if (cell.shapes.isNotEmpty) cell,
    ];
    final inCells = {for (final cell in taken) ...cell.shapes};
    _refill(taken, children.reversed.where(inCells.contains));
  }

  /// Swaps the content of two cells.
  void swap(String a, String b) {
    final first = cells[a]!;
    final second = cells[b]!;
    _update(first, {'shapes': second.shapes, 'position': second.position});
    _update(second, {'shapes': first.shapes, 'position': first.position});
  }

  /// Children in the order of their cells, the first one is on top. Whoever has
  /// no cell keeps its place. `reorder-grid-children` in Penpot.
  List<String> ordered(List<String> children) {
    final known = children.toSet();
    final inCells = {
      for (final cell in sorted)
        for (final id in cell.shapes)
          if (known.contains(id)) id,
    };
    final next = inCells.toList();
    return [
      for (final id in children) inCells.contains(id) ? next.removeLast() : id,
    ];
  }

  // --- Rows and columns ---------------------------------------------------

  List<Json> _tracks(bool column) => column ? columns : rows;

  void _setTracks(bool column, List<Json> tracks) {
    if (column) {
      columns = tracks;
    } else {
      rows = tracks;
    }
  }

  static int _start(GridCell cell, bool column) =>
      column ? cell.column : cell.row;

  static int _span(GridCell cell, bool column) =>
      column ? cell.columnSpan : cell.rowSpan;

  /// Inserts a column or row, at position [index] or at the end. Cells spanning
  /// it grow along.
  void addTrack({
    required bool column,
    int? index,
    Json track = kDefaultTrack,
  }) {
    final tracks = _tracks(column);
    final at = index ?? tracks.length;
    final number = at + 1;
    for (final cell in cells.values.toList()) {
      final start = _start(cell, column);
      final span = _span(cell, column);
      if (start >= number) {
        _update(cell, {column ? 'column' : 'row': start + 1});
      } else if (start + span > number) {
        _update(cell, {column ? 'columnSpan' : 'rowSpan': span + 1});
      }
    }
    for (var other = 1; other <= _tracks(!column).length; other++) {
      final row = column ? other : number;
      final col = column ? number : other;
      if (cellAt(row, col) == null) {
        _create(row: row, column: col, rowSpan: 1, columnSpan: 1);
      }
    }
    _setTracks(column, [...tracks.take(at), track, ...tracks.skip(at)]);
  }

  /// Replaces all sizes of one direction. What is too much is dropped at the
  /// end.
  void setTracks(List<Json> tracks, {required bool column}) {
    while (_tracks(column).length < tracks.length) {
      addTrack(column: column);
    }
    while (_tracks(column).length > tracks.length) {
      removeTrack(_tracks(column).length - 1, column: column);
    }
    _setTracks(column, [...tracks]);
  }

  void setTrack(int index, Json track, {required bool column}) =>
      _setTracks(column, [..._tracks(column)]..[index] = track);

  /// Removes a column or row. [assign] distributes its children afterwards.
  void removeTrack(int index, {required bool column}) {
    final number = index + 1;
    for (final cell in cells.values.toList()) {
      final start = _start(cell, column);
      final span = _span(cell, column);
      if (start > number) {
        _update(cell, {column ? 'column' : 'row': start - 1});
      } else if (start + span > number) {
        if (span == 1) {
          cells.remove(cell.id);
        } else {
          _update(cell, {column ? 'columnSpan' : 'rowSpan': span - 1});
        }
      }
    }
    _setTracks(column, [..._tracks(column)]..removeAt(index));
  }

  /// Moves a column or row to position [to]. Cells spanning several fields fall
  /// apart where this would tear them. Without [withContent] only the size
  /// moves, like `reorder-grid-track` in Penpot.
  void moveTrack(
    int from,
    int to, {
    required bool column,
    bool withContent = true,
  }) {
    if (from == to) return;
    if (withContent) {
      _splitAfter(from, column: column);
      _splitAfter(from - 1, column: column);
      _splitAfter(from < to ? to : to - 1, column: column);
      for (final cell in cells.values.toList()) {
        final at = _start(cell, column) - 1;
        final next = at == from
            ? to
            : from < to && at > from && at <= to
            ? at - 1
            : from > to && at >= to && at < from
            ? at + 1
            : at;
        if (next != at) _update(cell, {column ? 'column' : 'row': next + 1});
      }
    }
    final tracks = [..._tracks(column)];
    tracks.insert(to, tracks.removeAt(from));
    _setTracks(column, tracks);
  }

  /// Splits cells that extend beyond the end of the column or row [index]. The
  /// content stays in front, `remove-cell-areas-after` in Penpot.
  void _splitAfter(int index, {required bool column}) {
    final number = index + 1;
    for (final cell in cells.values.toList()) {
      final start = _start(cell, column);
      final before = number - start + 1;
      final after = _span(cell, column) - before;
      if (before < 1 || after < 1) continue;
      final key = column ? 'column' : 'row';
      _update(cell, {'${key}Span': before});
      final id = newId();
      cells[id] = GridCell({
        for (final MapEntry(:key, :value) in cell.json.entries)
          if (key != 'areaName') key: value,
        'id': id,
        key: number + 1,
        '${key}Span': after,
        'shapes': const <String>[],
        // The first part keeps the name, the rest is no longer an area.
        if (cell.position == 'area') 'position': 'manual',
      });
    }
  }

  /// Inserts a copy of the column or row [from] at position [to]. [copies]
  /// names the copy for every child in it. `duplicate-row-at` and
  /// `duplicate-cells` in Penpot.
  void copyTrack(
    int from,
    int to,
    Map<String, String> copies, {
    required bool column,
  }) {
    _splitAfter(from, column: column);
    addTrack(column: column, index: to, track: _tracks(column)[from]);
    final fresh = {
      for (final cell in cellsAlong(to, column: column))
        _start(cell, !column): cell,
    };
    final across = column ? 'rowSpan' : 'columnSpan';
    for (final cell in cellsAlong(
      to <= from ? from + 1 : from,
      column: column,
    )) {
      final match = fresh.remove(_start(cell, !column));
      if (match == null) continue;
      _update(match, {
        across: _span(cell, !column),
        'position': cell.position == 'area' ? 'manual' : cell.position,
        for (final key in const ['alignSelf', 'justifySelf'])
          if (cell.json[key] != null) key: cell.json[key],
        if (_span(cell, column) == 1)
          'shapes': [for (final id in cell.shapes) ?copies[id]],
      });
    }
    // Now the copy of a cell spanning several fields lies on top of it.
    for (final cell in fresh.values) {
      cells.remove(cell.id);
    }
  }

  /// Switches whether rows or columns fill first. Children in `auto` cells flow
  /// around, fixed ones stay.
  void setDirection({required bool rowFirst}) {
    if (rowFirst == this.rowFirst) return;
    List<GridCell> flowing() => [
      for (final cell in sorted)
        if (cell.position == 'auto' && cell.isSingle) cell,
    ];
    final shapes = [for (final cell in flowing()) ...cell.shapes];
    this.rowFirst = rowFirst;
    _refill(flowing(), shapes);
  }

  // --- Cells --------------------------------------------------------------

  /// Sets position and extent of a cell, like `resize-cell-area`. Cells below
  /// it disappear, their content moves on. If it extends beyond the grid, the
  /// grid grows.
  void place(
    String cellId, {
    required int row,
    required int column,
    required int rowSpan,
    required int columnSpan,
  }) {
    if (row < 1 || column < 1 || rowSpan < 1 || columnSpan < 1) return;
    final before = cells[cellId]!;
    while (columns.length < column + columnSpan - 1) {
      addTrack(column: true);
    }
    while (rows.length < row + rowSpan - 1) {
      addTrack(column: false);
    }
    final target = GridCell({
      ...before.json,
      // A named area stays one, even if it moves.
      'position': before.position == 'area' ? 'area' : 'manual',
      'row': row,
      'column': column,
      'rowSpan': rowSpan,
      'columnSpan': columnSpan,
    });
    // The old place becomes free and falls apart into single cells.
    cells.remove(cellId);
    _create(
      row: before.row,
      column: before.column,
      rowSpan: before.rowSpan,
      columnSpan: before.columnSpan,
    );
    bool covered(GridCell cell) =>
        cell.row >= row &&
        cell.column >= column &&
        cell.row + cell.rowSpan <= row + rowSpan &&
        cell.column + cell.columnSpan <= column + columnSpan;
    bool crosses(GridCell cell) =>
        cell.row < row + rowSpan &&
        cell.column < column + columnSpan &&
        cell.row + cell.rowSpan > row &&
        cell.column + cell.columnSpan > column;

    final order = [for (final cell in sorted) cell.id];
    final gone = [
      for (final cell in sorted)
        if (covered(cell)) cell.id,
    ];
    for (final id in gone) {
      _pushOn(order, order.indexOf(id));
    }
    gone.forEach(cells.remove);
    for (final cell in cells.values.toList()) {
      if (crosses(cell)) {
        _cut(cell, row, column, row + rowSpan, column + columnSpan);
      }
    }
    cells[cellId] = target;
  }

  /// Shrinks [cell] by the area up to before [rowEnd] and [columnEnd]. The
  /// first remainder keeps the content.
  void _cut(GridCell cell, int row, int column, int rowEnd, int columnEnd) {
    final bottom = cell.row + cell.rowSpan;
    final right = cell.column + cell.columnSpan;
    final top = math.max(cell.row, row);
    final low = math.min(bottom, rowEnd);
    final rests = [
      if (cell.row < row)
        (cell.row, cell.column, row - cell.row, cell.columnSpan),
      if (cell.column < column)
        (top, cell.column, low - top, column - cell.column),
      if (right > columnEnd) (top, columnEnd, low - top, right - columnEnd),
      if (bottom > rowEnd)
        (rowEnd, cell.column, bottom - rowEnd, cell.columnSpan),
    ];
    for (final (i, (r, c, rs, cs)) in rests.indexed) {
      if (i == 0) {
        _update(cell, {'row': r, 'column': c, 'rowSpan': rs, 'columnSpan': cs});
      } else {
        _create(row: r, column: c, rowSpan: rs, columnSpan: cs, merged: true);
      }
    }
  }

  /// Turns the cells [ids] into a single one across all fields, like
  /// `merge-cells`. The content of the first one gets the place, the rest moves
  /// on.
  String? merge(Iterable<String> ids) {
    final picked = [for (final id in ids) ?cells[id]];
    if (picked.isEmpty) return null;
    final area = areaOf(picked);
    final target = cellAt(area.row, area.column);
    if (target == null) return null;
    place(
      target.id,
      row: area.row,
      column: area.column,
      rowSpan: area.rowSpan,
      columnSpan: area.columnSpan,
    );
    return target.id;
  }

  /// Puts [child] into a cell and takes it out of every other one.
  void seat(String child, String cellId) {
    for (final cell in cells.values.toList()) {
      if (cell.id != cellId && cell.shapes.contains(child)) {
        _update(cell, {'shapes': const <String>[]});
      }
    }
    _update(cells[cellId]!, {
      'shapes': [child],
    });
  }

  /// Leaves a cell to the automatic flow again.
  void release(String cellId) {
    final cell = cells[cellId]!;
    if (cell.position == 'auto' && cell.isSingle) return;
    place(
      cellId,
      row: cell.row,
      column: cell.column,
      rowSpan: 1,
      columnSpan: 1,
    );
    _rename(cellId, null, {'position': 'auto', 'shapes': const <String>[]});
  }

  /// Holds a cell in its place, `change-cells-mode` with `:manual`.
  void pin(String cellId) => _rename(cellId, null, {'position': 'manual'});

  /// Turns a cell into an area with the name [name]. An empty name is not one
  /// yet.
  void nameArea(String cellId, String name) =>
      _rename(cellId, name.trim(), {'position': 'area'});

  void _rename(String cellId, String? name, Json attrs) {
    cells[cellId] = GridCell({
      for (final MapEntry(:key, :value) in cells[cellId]!.json.entries)
        if (key != 'areaName') key: value,
      if (name != null && name.isNotEmpty) 'areaName': name,
      ...attrs,
    });
  }

  /// Sets attributes of a cell, `null` removes one.
  void align(String cellId, Json attrs) => cells[cellId] = GridCell({
    for (final MapEntry(:key, :value) in {
      ...cells[cellId]!.json,
      ...attrs,
    }.entries)
      if (value != null || !attrs.containsKey(key)) key: value,
  });
}

/// Children of [board] that need a cell. Hidden ones keep theirs.
List<String> cellChildren(Shape board, Shape? Function(String id) lookup) => [
  for (final id in board.children)
    if (lookup(id) case final child? when !child.isAbsolute) id,
];

/// Distributes children to cells where something about them has changed since
/// [before], and brings them into their order.
PenpotPage assignCells(PenpotPage before, PenpotPage after) {
  if (identical(before, after)) return after;
  final boards = <String>{};
  for (final shape in after.changedSince(before)) {
    final old = before[shape.id];
    if (old != null && shape.movedSince(old) != null) continue;
    if (shape.isGrid && (old == null || _cellsDiffer(old, shape))) {
      boards.add(shape.id);
    }
    if (old != null && old.isAbsolute != shape.isAbsolute) {
      if (after[shape.parentId] case final parent? when parent.isGrid) {
        boards.add(parent.id);
      }
    }
  }
  final changed = <String, Shape>{};
  for (final id in boards) {
    final board = after[id]!;
    final plan = GridPlan(board);
    final children = cellChildren(board, (id) => after[id]);
    // Copies have their cells from the main component, everything is
    // distributed there.
    if (board.isCopy && plan._seats(children)) continue;
    if (_reordered(before[id], board)) plan.reseat(board.children);
    plan.assign(children);
    final attrs = plan.changesTo(board);
    final order = plan.ordered(board.children);
    if (attrs.isEmpty && sameJson(order, board.children)) continue;
    // Nobody changed this by hand, in copies it does not count as an own
    // change.
    changed[id] = board.patched({...attrs, 'shapes': order});
  }
  return after.withShapes(changed);
}

/// Whether only the order of the children is different. Then someone changed it
/// in the layer list and the cells follow, otherwise it is the other way round.
bool _reordered(Shape? old, Shape now) {
  if (old == null ||
      !old.isGrid ||
      old.children.length != now.children.length) {
    return false;
  }
  return sameJson(old.json['layoutGridCells'], now.json['layoutGridCells']) &&
      !sameJson(old.children, now.children) &&
      old.children.toSet().containsAll(now.children);
}

bool _cellsDiffer(Shape a, Shape b) => const [
  'layout',
  'layoutGridDir',
  'layoutGridColumns',
  'layoutGridRows',
  'layoutGridCells',
  'shapes',
].any((key) => !sameJson(a.json[key], b.json[key]));

/// Lets [edit] work on the grid of [board]. Without a grid nothing happens.
Shape editGrid(Shape board, void Function(GridPlan plan) edit) {
  if (!board.isGrid) return board;
  final plan = GridPlan(board);
  edit(plan);
  return patchLayout(board, plan.changesTo(board));
}
