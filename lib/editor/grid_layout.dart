import 'dart:math' as math;
import 'dart:ui';

import '../format/json_utils.dart';
import '../model/shape.dart';
import 'flex_layout.dart';

/// How the size of a row or column comes about.
enum TrackType { flex, auto, fixed, percent }

class GridTrack {
  const GridTrack(this.type, this.value);

  factory GridTrack.fromJson(Json json) => GridTrack(switch (json['type']) {
    'auto' => TrackType.auto,
    'fixed' => TrackType.fixed,
    'percent' => TrackType.percent,
    _ => TrackType.flex,
  }, doubleOr(json['value'], 1));

  final TrackType type;
  final double value;
}

/// Cell of a grid. Rows and columns are counted from 1.
class GridCell {
  const GridCell(this.json);

  final Json json;

  String get id => '${json['id']}';
  int get row => doubleOr(json['row'], 1).round();
  int get column => doubleOr(json['column'], 1).round();
  int get rowSpan => doubleOr(json['rowSpan'], 1).round();
  int get columnSpan => doubleOr(json['columnSpan'], 1).round();
  String get position => json['position'] as String? ?? 'auto';
  List<String> get shapes => asStringList(json['shapes']);

  /// Name of a named area, otherwise `null`.
  String? get areaName {
    final name = json['areaName'];
    return position == 'area' && name is String && name.isNotEmpty
        ? name
        : null;
  }

  bool get isSingle => rowSpan == 1 && columnSpan == 1;

  bool covers(int row, int column) =>
      row >= this.row &&
      row < this.row + rowSpan &&
      column >= this.column &&
      column < this.column + columnSpan;

  GridCell copyWith(Json attrs) => GridCell({...json, ...attrs});
}

/// Grid settings of a board, read from the Penpot attributes.
class GridSpec {
  factory GridSpec(Shape board) {
    final json = board.json;
    // Distances and size by content have the same names as in the flex layout.
    final shared = FlexSpec(board);
    return GridSpec._(
      columns: [
        for (final t in asJsonList(json['layoutGridColumns']))
          GridTrack.fromJson(t),
      ],
      rows: [
        for (final t in asJsonList(json['layoutGridRows']))
          GridTrack.fromJson(t),
      ],
      cells: [
        for (final entry
            in (asJson(json['layoutGridCells']) ?? const {}).values)
          if (asJson(entry) case final cell?) GridCell(cell),
      ],
      rowGap: shared.rowGap,
      columnGap: shared.columnGap,
      top: shared.top,
      right: shared.right,
      bottom: shared.bottom,
      left: shared.left,
      alignItems: json['layoutAlignItems'] as String?,
      justifyItems: json['layoutJustifyItems'] as String?,
      alignContent: json['layoutAlignContent'] as String?,
      justifyContent: json['layoutJustifyContent'] as String?,
      hugsWidth: shared.hugsWidth,
      hugsHeight: shared.hugsHeight,
    );
  }

  const GridSpec._({
    required this.columns,
    required this.rows,
    required this.cells,
    required this.rowGap,
    required this.columnGap,
    required this.top,
    required this.right,
    required this.bottom,
    required this.left,
    required this.alignItems,
    required this.justifyItems,
    required this.alignContent,
    required this.justifyContent,
    required this.hugsWidth,
    required this.hugsHeight,
  });

  /// The same layout with a different setting for which axes follow the
  /// content.
  GridSpec hugging({required bool width, required bool height}) => GridSpec._(
    columns: columns,
    rows: rows,
    cells: cells,
    rowGap: rowGap,
    columnGap: columnGap,
    top: top,
    right: right,
    bottom: bottom,
    left: left,
    alignItems: alignItems,
    justifyItems: justifyItems,
    alignContent: alignContent,
    justifyContent: justifyContent,
    hugsWidth: width,
    hugsHeight: height,
  );

  final List<GridTrack> columns;
  final List<GridTrack> rows;
  final List<GridCell> cells;
  final double rowGap;
  final double columnGap;
  final double top;
  final double right;
  final double bottom;
  final double left;
  final String? alignItems;
  final String? justifyItems;
  final String? alignContent;
  final String? justifyContent;
  final bool hugsWidth;
  final bool hugsHeight;
}

/// Finished rows or columns in local coordinates of the board.
class TrackLayout {
  const TrackLayout(this.starts, this.sizes, this.gap);

  final List<double> starts;
  final List<double> sizes;

  /// Distance after distributing, can be larger than set.
  final double gap;

  int get length => sizes.length;

  /// Start and length from number [first] across [span], `null` outside.
  (double, double)? range(int first, int span) {
    final from = first - 1;
    final to = math.min(from + span, length);
    if (from < 0 || from >= to) return null;
    var size = gap * (to - from - 1);
    for (var i = from; i < to; i++) {
      size += sizes[i];
    }
    return (starts[from], size);
  }

  /// Number at position [at], or the nearest one beside it. `null` without
  /// entries.
  int? numberAt(double at) {
    int? nearest;
    var best = double.infinity;
    for (var i = 0; i < length; i++) {
      final end = starts[i] + sizes[i];
      if (at >= starts[i] && at <= end) return i + 1;
      final distance = math.min((at - starts[i]).abs(), (at - end).abs());
      if (distance < best) {
        best = distance;
        nearest = i + 1;
      }
    }
    return nearest;
  }
}

/// Result in local coordinates of the board, origin at the top left.
class GridResult {
  const GridResult({
    required this.rects,
    required this.columns,
    required this.rows,
    required this.hug,
  });

  /// Children with a cell. All others stay where they are.
  final Map<String, Rect> rects;
  final TrackLayout columns;
  final TrackLayout rows;

  /// Size of the board if its content determines it.
  final Size hug;

  Rect? rectOf(GridCell cell) {
    final x = columns.range(cell.column, cell.columnSpan);
    final y = rows.range(cell.row, cell.rowSpan);
    return x == null || y == null
        ? null
        : Rect.fromLTWH(x.$1, y.$1, x.$2, y.$2);
  }
}

/// What a child needs at least on one axis, including its margin.
typedef _Need = ({int first, int span, double size});

/// Calculates a grid layout, after `grid_layout/layout_data.cljc` and
/// `positions.cljc` from Penpot. Both axes follow the same calculation.
GridResult arrangeGrid(GridSpec spec, Size board, List<FlexItem> items) {
  final cells = {
    for (final cell in spec.cells)
      for (final id in cell.shapes) id: cell,
  };
  final placed = [
    for (final item in items)
      if (cells[item.id] case final cell?) (item, cell),
  ];
  final columns = _tracks(
    spec.columns,
    [
      for (final (item, cell) in placed)
        (
          first: cell.column,
          span: cell.columnSpan,
          size: item.minWidth + item.left + item.right,
        ),
    ],
    start: spec.left,
    space: math.max(0.01, board.width - spec.left - spec.right),
    gap: spec.columnGap,
    content: spec.justifyContent,
    hugs: spec.hugsWidth,
  );
  final rows = _tracks(
    spec.rows,
    [
      for (final (item, cell) in placed)
        (
          first: cell.row,
          span: cell.rowSpan,
          size: item.minHeight + item.top + item.bottom,
        ),
    ],
    start: spec.top,
    space: math.max(0.01, board.height - spec.top - spec.bottom),
    gap: spec.rowGap,
    content: spec.alignContent,
    hugs: spec.hugsHeight,
  );

  double extent(TrackLayout tracks) => tracks.length == 0
      ? 0
      : tracks.starts.last + tracks.sizes.last - tracks.starts.first;
  final result = GridResult(
    rects: {},
    columns: columns,
    rows: rows,
    hug: columns.length == 0 || rows.length == 0
        ? board
        : Size(
            extent(columns) + spec.left + spec.right,
            extent(rows) + spec.top + spec.bottom,
          ),
  );
  for (final (item, cell) in placed) {
    final area = result.rectOf(cell);
    if (area == null) continue;
    double filled(double size, double min, double max) =>
        math.max(min, math.min(math.max(size, 0.01), math.max(max, 0.01)));
    final width = item.fillsWidth
        ? filled(
            area.width - item.left - item.right,
            item.ownMinWidth,
            item.maxWidth,
          )
        : item.size.width;
    final height = item.fillsHeight
        ? filled(
            area.height - item.top - item.bottom,
            item.ownMinHeight,
            item.maxHeight,
          )
        : item.size.height;
    String? own(String key) {
      final value = cell.json[key] as String?;
      return value == 'auto' ? null : value;
    }

    final x = switch (own('justifySelf') ?? spec.justifyItems) {
      'end' => area.right - item.right - width,
      'center' => area.center.dx + (item.left - item.right - width) / 2,
      _ => area.left + item.left,
    };
    final y = switch (own('alignSelf') ?? spec.alignItems) {
      'end' => area.bottom - item.bottom - height,
      // Vertically the margin counts in full, not half. That is how it is in
      // Penpot.
      'center' => area.center.dy + item.top - item.bottom - height / 2,
      _ => area.top + item.top,
    };
    result.rects[item.id] = Rect.fromLTWH(x, y, width, height);
  }
  return result;
}

double _total(Iterable<double> values) => values.fold(0.0, (a, b) => a + b);

TrackLayout _tracks(
  List<GridTrack> tracks,
  List<_Need> needs, {
  required double start,
  required double space,
  required double gap,
  required String? content,
  required bool hugs,
}) {
  final n = tracks.length;
  if (n == 0) return TrackLayout(const [], const [], gap);
  bool isFlex(int i) => tracks[i].type == TrackType.flex;
  bool isAuto(int i) => tracks[i].type == TrackType.auto;
  final sizes = [
    for (final track in tracks)
      switch (track.type) {
        TrackType.percent => space * track.value / 100,
        TrackType.fixed => track.value,
        _ => 0.01,
      },
  ];

  // Content that lies in a single row or column.
  for (final need in needs) {
    final i = need.first - 1;
    if (need.span != 1 || i < 0 || i >= n) continue;
    if (isFlex(i) || isAuto(i)) sizes[i] = math.max(sizes[i], need.size);
  }

  // Content across several. Penpot leaves out the last entry if the area
  // reaches the edge.
  final wide = [
    for (final need in needs)
      if (need.span > 1) need,
  ]..sort((a, b) => b.span.compareTo(a.span));
  List<int> reach(_Need need) => [
    for (
      var i = (need.first - 1).clamp(0, n - 1);
      i < (need.first - 1 + need.span).clamp(0, n - 1);
      i++
    )
      i,
  ];
  bool crossesFlex(_Need need) => reach(need).any(isFlex);

  final autos = <int, double>{};
  for (final need in wide) {
    if (crossesFlex(need)) continue;
    var rest = need.size - gap * (need.span - 1);
    final open = <int>[];
    for (final i in reach(need)) {
      if (isAuto(i)) {
        open.add(i);
      } else {
        rest -= sizes[i];
      }
    }
    double allocate(List<int> indices, double amount) {
      var left = amount;
      for (final (k, i) in indices.indexed) {
        final share = left / (indices.length - k);
        final next = math.max(math.max(autos[i] ?? 0.01, share), sizes[i]);
        autos[i] = next;
        left -= next;
      }
      return left;
    }

    rest = allocate([
      for (final i in open)
        if (!autos.containsKey(i)) i,
    ], math.max(rest, 0));
    allocate(open, math.max(rest, 0));
  }
  autos.forEach((i, size) => sizes[i] = math.max(sizes[i], size));

  final fixed = _total([
    for (var i = 0; i < n; i++)
      if (!isFlex(i)) sizes[i],
  ]);
  final fractions = _total([
    for (var i = 0; i < n; i++)
      if (isFlex(i)) math.max(1, tracks[i].value),
  ]);

  final flexes = <int, double>{};
  for (final need in wide) {
    if (!crossesFlex(need)) continue;
    var rest = need.size - gap * (need.span - 1);
    var share = 0.0;
    final open = <int>[];
    final from = (need.first - 1).clamp(0, n);
    for (var i = from; i < (need.first - 1 + need.span).clamp(from, n); i++) {
      if (isFlex(i)) {
        open.add(i);
        share += tracks[i].value;
      } else {
        rest -= sizes[i];
      }
    }
    if (share <= 0) continue;
    final unit = math.max(rest, 0) / share;
    for (final i in open) {
      flexes[i] = math.max(
        math.max(unit * tracks[i].value, flexes[i] ?? 0.01),
        sizes[i],
      );
    }
  }
  flexes.forEach((i, size) => sizes[i] = math.max(sizes[i], size));

  // Distribute free space by fractions, but nobody below their minimum.
  final gaps = gap * (n - 1);
  final double unit;
  if (hugs) {
    unit = [
      0.01,
      for (var i = 0; i < n; i++)
        if (isFlex(i) && tracks[i].value > 0) sizes[i] / tracks[i].value,
    ].reduce(math.max);
  } else {
    unit = fractions == 0 ? 0 : math.max(0, space - fixed - gaps) / fractions;
  }
  final assigned = {
    for (var i = 0; i < n; i++)
      if (isFlex(i)) i: unit * tracks[i].value,
  };
  // Every round sets at least one more entry to its minimum.
  for (var round = 0; round <= n; round++) {
    var missing = 0.0;
    var free = 0.0;
    for (final i in assigned.keys.toList()) {
      if (assigned[i]! <= sizes[i]) {
        missing += sizes[i] - assigned[i]!;
        assigned[i] = sizes[i];
      } else {
        free += tracks[i].value;
      }
    }
    if (hugs || free == 0 || missing.abs() < 0.0001) break;
    for (final i in assigned.keys.toList()) {
      if (assigned[i]! > sizes[i]) {
        assigned[i] = assigned[i]! - missing / free * tracks[i].value;
      }
    }
  }
  assigned.forEach((i, size) => sizes[i] = math.max(sizes[i], size));

  final automatic = [
    for (var i = 0; i < n; i++)
      if (isAuto(i)) i,
  ];
  if (content == 'stretch' && !hugs && automatic.isNotEmpty) {
    final extra =
        math.max(0.0, space - _total(sizes) - gaps) / automatic.length;
    for (final i in automatic) {
      sizes[i] += extra;
    }
  }

  final rest = space - _total(sizes);
  final wideGap = hugs
      ? gap
      : switch (content) {
          'space-evenly' => math.max(gap, rest / (n + 1)),
          'space-around' => math.max(gap, rest / n),
          'space-between' => n == 1 ? gap : math.max(gap, rest / (n - 1)),
          _ => gap,
        };
  var at = start;
  if (!hugs) {
    at += switch (content) {
      'end' => rest - gaps,
      'center' => (rest - gaps) / 2,
      'space-around' => wideGap / 2,
      'space-evenly' => wideGap,
      _ => 0,
    };
  }
  final starts = <double>[];
  for (final size in sizes) {
    starts.add(at);
    at += size + wideGap;
  }
  return TrackLayout(starts, sizes, wideGap);
}
