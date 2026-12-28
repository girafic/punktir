import 'dart:math' as math;
import 'dart:ui';

import '../format/json_utils.dart';
import '../l10n/l10n.dart';
import 'document.dart';
import 'shape.dart';

/// Guide from the ruler, stored in the `guides` of the page.
class Guide {
  const Guide({
    required this.id,
    required this.isVertical,
    required this.position,
    this.board,
    this.color = colorHex,
  });

  /// Penpot's `new-danger`, applies without a color of its own.
  static const String colorHex = '#ff3277';

  /// Colors in the menu of a guide.
  static Map<String, String> get palette => {
    colorHex: tr('Pink'),
    '#4dabf7': tr('Blue'),
    '#51cf66': tr('Green'),
    '#fcc419': tr('Yellow'),
    '#ff922b': tr('Orange'),
    '#cc5de8': tr('Purple'),
    '#ffffff': tr('White'),
    '#868e96': tr('Gray'),
  };

  final String id;

  /// Vertical guides have the axis `x` in the file.
  final bool isVertical;

  /// In page coordinates, even for a guide on a board.
  final double position;

  /// Board that the guide belongs to. Without one it runs across the whole
  /// canvas.
  final Shape? board;
  final String color;

  double along(Offset point) => isVertical ? point.dx : point.dy;

  /// Position as shown at the guide: from the edge of its board.
  double get offset =>
      position - (board == null ? 0 : along(board!.selrect.topLeft));

  /// Whether the guide is visible. Outside its board it is not, and in nested
  /// or rotated boards Penpot does not show any either.
  bool get isVisible => switch (board) {
    null => true,
    final board =>
      board.parentId == kRootId &&
          board.rotation % 360 == 0 &&
          position >= along(board.selrect.topLeft) &&
          position <= along(board.selrect.bottomRight),
  };

  Guide movedTo(double position, {required Shape? board}) => Guide(
    id: id,
    isVertical: isVertical,
    position: position,
    board: board,
    color: color,
  );
}

List<Guide> guidesOf(PenpotPage page) => [
  for (final guide
      in (asJson(page.meta['guides']) ?? const {}).values.map(asJson).nonNulls)
    if (guide case {'id': final String id, 'axis': 'x' || 'y'})
      Guide(
        id: id,
        isVertical: guide['axis'] == 'x',
        position: doubleOr(guide['position'], 0),
        board: page['${guide['frameId']}'],
        color: '${guide['color'] ?? Guide.colorHex}',
      ),
];

enum BoardGridType {
  square('Square'),
  column('Columns'),
  row('Rows');

  const BoardGridType(this._label);

  final String _label;
  String get label => tr(_label);
}

/// Guides of a board: squares, columns or rows, in the file under `grids`.
/// Calculated as in `geom/grid.cljc`.
class BoardGrid {
  const BoardGrid(this.json);

  final Json json;

  static List<BoardGrid> of(Shape board) => [
    for (final grid in asJsonList(board.json['grids'])) BoardGrid(grid),
  ];

  /// Values of a new guide if the page does not define its own.
  static Json defaultsFor(PenpotPage page, BoardGridType type) =>
      asJson(asJson(page.meta['defaultGrids'])?[type.name]) ??
      switch (type) {
        BoardGridType.square => const {
          'size': 16,
          'color': {'color': '#59B9E2', 'opacity': 0.4},
        },
        _ => const {
          'size': 12,
          'type': 'stretch',
          'gutter': 8,
          'margin': 0,
          'color': {'color': '#DE4762', 'opacity': 0.1},
        },
      };

  static const int _defaultItems = 12;

  /// Nobody draws more lines, and nobody could tell them apart.
  static const int _most = 2000;

  BoardGridType get type => switch (json['type']) {
    'column' => BoardGridType.column,
    'row' => BoardGridType.row,
    _ => BoardGridType.square,
  };

  bool get isVisible => json['display'] != false;
  Json get params => asJson(json['params']) ?? const {};

  /// Side length of the squares or number of columns, `null` for automatic.
  double? get size => _number('size');
  double? get itemLength => _number('itemLength');
  double get gutter => _number('gutter') ?? 0;
  double get margin => _number('margin') ?? 0;

  /// `stretch`, `left`, `center` or `right`, for rows `left` means top.
  String get alignment => '${params['type'] ?? 'stretch'}';

  Json get _color => asJson(params['color']) ?? const {};

  /// Old files still have `value` instead of `color` here.
  String get hex => '${_color['color'] ?? _color['value'] ?? '#DE4762'}';
  double get opacity => doubleOr(_color['opacity'], 1);

  double? _number(String key) => switch (params[key]) {
    final num value => value.toDouble(),
    _ => null,
  };

  BoardGrid patched(Json patch) => BoardGrid({...json, ...patch});

  BoardGrid withParams(Json patch) => patched({
    'params': {...params, ...patch},
  });

  /// Width of a column if twelve should fit into [length].
  double defaultItemLength(double length) =>
      (length - (margin + margin - gutter) - gutter * _defaultItems) /
      _defaultItems;

  /// Distance between two columns as it results in [board].
  double gutterIn(Rect board) => type == BoardGridType.square
      ? 0
      : _spread(type == BoardGridType.column ? board.width : board.height).gap;

  ({int count, double item, double start, double gap}) _spread(double length) {
    final item = itemLength ?? defaultItemLength(length);
    final wanted =
        size ?? ((length - (margin + margin - gutter)) / (item + gutter));
    if (!wanted.isFinite || wanted < 1) {
      return (count: 0, item: 0, start: 0, gap: 0);
    }
    final count = math.min(wanted.floor(), _most);
    final width =
        itemLength ??
        length / count - gutter + gutter / count - margin * 2 / count;
    final filled = width * count + gutter * (count - 1);
    return (
      count: count,
      item: width,
      start: switch (alignment) {
        'right' => length - filled - margin,
        'center' => (length - filled) / 2,
        _ => margin,
      },
      gap: alignment != 'stretch'
          ? gutter
          : count == 1
          ? 0
          : math.max(
              math.max(0, gutter),
              (length - width * count - margin * 2) / (count - 1),
            ),
    );
  }

  /// Areas of the columns or rows in [board].
  List<Rect> areasIn(Rect board) {
    if (type == BoardGridType.square) return const [];
    final column = type == BoardGridType.column;
    final spread = _spread(column ? board.width : board.height);
    return [
      for (var i = 0; i < spread.count; i++)
        if (spread.start + (spread.item + spread.gap) * i case final at)
          column
              ? Rect.fromLTWH(
                  board.left + at,
                  board.top,
                  spread.item,
                  board.height,
                )
              : Rect.fromLTWH(
                  board.left,
                  board.top + at,
                  board.width,
                  spread.item,
                ),
    ];
  }

  /// Points at which something snaps on the horizontal or, with [vertical], on
  /// the vertical axis.
  Iterable<Offset> snapPoints(Rect board, {required bool vertical}) sync* {
    switch (type) {
      case BoardGridType.square:
        final step = size ?? 0;
        final length = vertical ? board.height : board.width;
        if (step <= 0 || length / step > _most) return;
        for (var at = step; at < length; at += step) {
          if (vertical) {
            yield board.topLeft.translate(0, at);
            yield board.topRight.translate(0, at);
          } else {
            yield board.topLeft.translate(at, 0);
            yield board.bottomLeft.translate(at, 0);
          }
        }
      case BoardGridType.column when !vertical:
      case BoardGridType.row when vertical:
        for (final area in areasIn(board)) {
          yield* [
            area.topLeft,
            area.topRight,
            area.bottomRight,
            area.bottomLeft,
          ];
        }
      default:
        return;
    }
  }
}
