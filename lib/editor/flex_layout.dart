import 'dart:math' as math;
import 'dart:ui';

import '../format/json_utils.dart';
import '../model/shape.dart';

/// Flex settings of a board, read from the Penpot attributes.
class FlexSpec {
  factory FlexSpec(Shape board) {
    final json = board.json;
    final direction = json['layoutFlexDir'] as String? ?? 'row';
    final gap = asJson(json['layoutGap']);
    final padding = asJson(json['layoutPadding']);
    double side(String key) => doubleOr(padding?[key], 0);
    // Penpot's sidebar writes even simple padding to all four sides, and its
    // renderer reads it that way. The type only tells which fields are visible.
    final simple = json['layoutPaddingType'] == 'simple';
    return FlexSpec._(
      row: !direction.startsWith('column'),
      reverse: direction.endsWith('reverse'),
      wraps: json['layoutWrapType'] == 'wrap',
      rowGap: doubleOr(gap?['rowGap'], 0),
      columnGap: doubleOr(gap?['columnGap'], 0),
      top: side('p1'),
      right: side('p2'),
      bottom: doubleOr(padding?['p3'], simple ? side('p1') : 0),
      left: doubleOr(padding?['p4'], simple ? side('p2') : 0),
      justify: json['layoutJustifyContent'] as String?,
      align: json['layoutAlignItems'] as String?,
      content: json['layoutAlignContent'] as String? ?? 'stretch',
      hugsWidth: json['layoutItemHSizing'] == 'auto',
      hugsHeight: json['layoutItemVSizing'] == 'auto',
    );
  }

  const FlexSpec._({
    required this.row,
    required this.reverse,
    required this.wraps,
    required this.rowGap,
    required this.columnGap,
    required this.top,
    required this.right,
    required this.bottom,
    required this.left,
    required this.justify,
    required this.align,
    required this.content,
    required this.hugsWidth,
    required this.hugsHeight,
  });

  /// The same layout with a fixed size on the given axes.
  FlexSpec fixed({required bool width, required bool height}) => FlexSpec._(
    row: row,
    reverse: reverse,
    wraps: wraps,
    rowGap: rowGap,
    columnGap: columnGap,
    top: top,
    right: right,
    bottom: bottom,
    left: left,
    justify: justify,
    align: align,
    content: content,
    hugsWidth: hugsWidth && !width,
    hugsHeight: hugsHeight && !height,
  );

  final bool row;
  final bool reverse;
  final bool wraps;
  final double rowGap;
  final double columnGap;
  final double top;
  final double right;
  final double bottom;
  final double left;

  /// `layoutJustifyContent`: distribution on the main axis.
  final String? justify;

  /// `layoutAlignItems`: position on the cross axis.
  final String? align;

  /// `layoutAlignContent`: distribution of several lines.
  final String content;
  final bool hugsWidth;
  final bool hugsHeight;
}

/// Children of [board] that its layout arranges, in flow direction. Without
/// `reverse`, the flow starts at the top entry of the layer list.
List<Shape> flowOf(Shape board, Shape? Function(String id) lookup) {
  // Grids keep their old flex direction in the file, it does not count there.
  final forward = board.isFlex && FlexSpec(board).reverse;
  final ids = forward ? board.children : board.children.reversed;
  return [
    for (final id in ids)
      if (lookup(id) case final child? when child.inFlow) child,
  ];
}

/// A child in the layout with its current size in the axes of the board.
/// Applies to flex and grid.
class FlexItem {
  /// [content] is the space needed by a layout that fills the space itself. It
  /// does not get smaller than that.
  factory FlexItem(Shape shape, Size size, {Size content = Size.zero}) {
    final json = shape.json;
    final fillsWidth = json['layoutItemHSizing'] == 'fill';
    final fillsHeight = json['layoutItemVSizing'] == 'fill';
    final margin = asJson(json['layoutItemMargin']);
    double side(String key) => doubleOr(margin?[key], 0);
    final multiple = json['layoutItemMarginType'] == 'multiple';
    // Limits only apply to children that fill the space.
    double limit(String key, bool fills, double fixed, double fallback) {
      if (!fills) return math.max(0.01, fixed);
      final value = asDouble(json[key]);
      return value == null ? fallback : math.max(0.01, value);
    }

    return FlexItem._(
      id: shape.id,
      size: Size(math.max(0.01, size.width), math.max(0.01, size.height)),
      fillsWidth: fillsWidth,
      fillsHeight: fillsHeight,
      ownMinWidth: limit('layoutItemMinW', fillsWidth, size.width, 0.01),
      ownMinHeight: limit('layoutItemMinH', fillsHeight, size.height, 0.01),
      minWidth: math.max(
        limit('layoutItemMinW', fillsWidth, size.width, 0.01),
        fillsWidth ? content.width : 0,
      ),
      maxWidth: limit(
        'layoutItemMaxW',
        fillsWidth,
        size.width,
        double.infinity,
      ),
      minHeight: math.max(
        limit('layoutItemMinH', fillsHeight, size.height, 0.01),
        fillsHeight ? content.height : 0,
      ),
      maxHeight: limit(
        'layoutItemMaxH',
        fillsHeight,
        size.height,
        double.infinity,
      ),
      top: side('m1'),
      right: side('m2'),
      bottom: side(multiple ? 'm3' : 'm1'),
      left: side(multiple ? 'm4' : 'm2'),
      alignSelf: json['layoutItemAlignSelf'] as String?,
    );
  }

  const FlexItem._({
    required this.id,
    required this.size,
    required this.fillsWidth,
    required this.fillsHeight,
    required this.ownMinWidth,
    required this.ownMinHeight,
    required this.minWidth,
    required this.maxWidth,
    required this.minHeight,
    required this.maxHeight,
    required this.top,
    required this.right,
    required this.bottom,
    required this.left,
    required this.alignSelf,
  });

  final String id;
  final Size size;
  final bool fillsWidth;
  final bool fillsHeight;

  /// Limit as set, without the content.
  final double ownMinWidth;
  final double ownMinHeight;
  final double minWidth;
  final double maxWidth;
  final double minHeight;
  final double maxHeight;
  final double top;
  final double right;
  final double bottom;
  final double left;
  final String? alignSelf;
}

/// A [FlexItem] as seen from the main axis. This way the same calculation works
/// for rows and columns.
class _Item {
  _Item(this.source, {required bool row})
    : mainSize = row ? source.size.width : source.size.height,
      crossSize = row ? source.size.height : source.size.width,
      fillsMain = row ? source.fillsWidth : source.fillsHeight,
      fillsCross = row ? source.fillsHeight : source.fillsWidth,
      minMain = row ? source.minWidth : source.minHeight,
      maxMain = row ? source.maxWidth : source.maxHeight,
      minCross = row ? source.minHeight : source.minWidth,
      maxCross = row ? source.maxHeight : source.maxWidth,
      before = row ? source.left : source.top,
      after = row ? source.right : source.bottom,
      crossBefore = row ? source.top : source.left,
      crossAfter = row ? source.bottom : source.right;

  final FlexItem source;
  final double mainSize;
  final double crossSize;
  final bool fillsMain;
  final bool fillsCross;
  final double minMain;
  final double maxMain;
  final double minCross;
  final double maxCross;
  final double before;
  final double after;
  final double crossBefore;
  final double crossAfter;

  double get margin => before + after;
  double get crossMargin => crossBefore + crossAfter;
}

/// Result in local coordinates of the board, origin at the top left.
class FlexResult {
  const FlexResult({
    required this.rects,
    required this.lines,
    required this.hug,
  });

  final Map<String, Rect> rects;

  /// IDs per row (for columns: per column), in flow direction.
  final List<List<String>> lines;

  /// Size of the board if its content determines it.
  final Size hug;
}

double _sum(Iterable<double> values) => values.fold(0.0, (a, b) => a + b);

/// Distributes [total] to values between [mins] and [maxs]. All grow at the
/// same speed, whoever reaches the maximum passes the rest on.
List<double> _share(List<double> mins, List<double> maxs, double total) {
  final values = [...mins];
  var left = total - _sum(mins);
  while (left > 0) {
    var growing = 0;
    for (var i = 0; i < values.length; i++) {
      if ((maxs[i] - values[i]).abs() > 0.001) growing++;
    }
    if (growing == 0) break;
    final each = left / growing;
    final before = left;
    for (var i = 0; i < values.length; i++) {
      final step = values[i] + each > maxs[i] ? maxs[i] - values[i] : each;
      values[i] += step;
      left -= step;
    }
    if (left <= 1e-9 || left == before) break;
  }
  return values;
}

/// Calculates a flex layout. [items] are in flow direction.
///
/// Corresponds to `layout_data.cljc` and `positions.cljc` from Penpot,
/// converted to main and cross axis. Checked against 7,567 boards from Penpot's
/// own templates and 200,000 random layouts.
FlexResult arrangeFlex(FlexSpec spec, Size board, List<FlexItem> items) {
  if (items.isEmpty) {
    return FlexResult(rects: const {}, lines: const [], hug: board);
  }
  final row = spec.row;
  final innerWidth = math.max(0.01, board.width - spec.left - spec.right);
  final innerHeight = math.max(0.01, board.height - spec.top - spec.bottom);
  final main = row ? innerWidth : innerHeight;
  final cross = row ? innerHeight : innerWidth;
  final gap = row ? spec.columnGap : spec.rowGap;
  final lineGap = row ? spec.rowGap : spec.columnGap;
  final hugsMain = row ? spec.hugsWidth : spec.hugsHeight;
  final hugsCross = row ? spec.hugsHeight : spec.hugsWidth;
  final between = spec.justify == 'space-between';
  final around = spec.justify == 'space-around';
  final evenly = spec.justify == 'space-evenly';

  // Build lines. Penpot includes the gap for the next child and tolerates half
  // a unit.
  final lines = <List<_Item>>[];
  for (final source in items) {
    final item = _Item(source, row: row);
    if (lines.isEmpty) {
      lines.add([item]);
      continue;
    }
    final line = lines.last;
    if (spec.wraps && !hugsMain) {
      final gaps = line.length + (evenly ? 2 : (around ? 1 : 0));
      final needed =
          _sum(line.map((i) => i.minMain + i.margin)) +
          item.minMain +
          item.margin +
          gap * gaps;
      if (needed > main + 0.5) {
        lines.add([item]);
        continue;
      }
    }
    line.add(item);
  }

  // Size of every line on both axes.
  final count = lines.length;
  double gapsOf(int n) => gap * (evenly ? n + 1 : (around ? n : n - 1));
  final mainSizes = <double>[];
  final crossMins = <double>[];
  final crossMaxs = <double>[];
  for (final line in lines) {
    final least = _sum(line.map((i) => i.minMain + i.margin));
    final most = _sum(line.map((i) => i.maxMain + i.margin));
    mainSizes.add(
      hugsMain
          ? least
          : math.max(least, math.min(main - gapsOf(line.length), most)),
    );
    crossMins.add(line.map((i) => i.minCross + i.crossMargin).reduce(math.max));
    crossMaxs.add(line.map((i) => i.maxCross + i.crossMargin).reduce(math.max));
  }
  final crossSpace = cross - (count - 1) * lineGap;
  final crossMost = _sum(crossMaxs);
  final List<double> crossSizes;
  if (hugsCross) {
    crossSizes = crossMins;
  } else if (crossMost <= crossSpace) {
    final extra = spec.content == 'stretch'
        ? (crossSpace - crossMost) / count
        : 0.0;
    crossSizes = [for (final size in crossMaxs) size + extra];
  } else if (_sum(crossMins) >= crossSpace) {
    crossSizes = crossMins;
  } else {
    crossSizes = _share(crossMins, crossMaxs, crossSpace);
  }

  // Start of the first line and distance between the lines.
  final free = cross - _sum(crossSizes);
  final freeBesidesGaps = free - (count - 1) * lineGap;
  final position = spec.wraps ? spec.content : spec.align;
  var linePosition = switch (position) {
    'center' => freeBesidesGaps / 2,
    'end' => freeBesidesGaps,
    'space-around' => math.max((count - 1) * lineGap, free / count / 2),
    'space-evenly' => math.max((count - 1) * lineGap, free / (count + 1)),
    _ => 0.0,
  };
  final spreadGap = hugsCross
      ? lineGap
      : switch (spec.content) {
          'stretch' || 'space-around' => free / count,
          'space-between' => count > 1 ? free / (count - 1) : 0.0,
          'space-evenly' => free / (count + 1),
          _ => lineGap,
        };

  final rects = <String, Rect>{};
  var crossLeft = cross;
  var hugMain = 0.0;
  for (var k = 0; k < count; k++) {
    final line = lines[k];
    final n = line.length;
    final size = mainSizes[k];
    final crossSize = crossSizes[k];
    final crossLimit = math.min(crossSize, crossLeft);
    crossLeft -= crossSize + lineGap;

    // Distance before every child and between them.
    var lead = 0.0;
    var space = gap;
    if (evenly) {
      lead = hugsMain ? gap : math.max(gap, (main - size) / (n + 1));
      space = 0;
    } else if (around) {
      final share = math.max(gap, (main - size) / n) / 2;
      lead = hugsMain ? gap : share;
      // Different for rows and columns, that is how it is in Penpot too.
      space = hugsMain && row ? 0 : share;
    } else if (between && !hugsMain && n > 1) {
      space = math.max(gap, (main - size) / (n - 1));
    }
    var at = switch (spec.justify) {
      'center' => (main - size - gap * (n - 1)) / 2,
      'end' => main - size - gap * (n - 1),
      _ => 0.0,
    };

    final grown = _share(
      [for (final item in line) item.minMain],
      [for (final item in line) item.maxMain],
      size - _sum(line.map((i) => i.margin)),
    );
    for (final (i, item) in line.indexed) {
      final length = item.fillsMain ? math.max(0.01, grown[i]) : item.mainSize;
      final thickness = item.fillsCross
          ? math.min(
              math.max(
                math.max(crossLimit - item.crossMargin, 0.01),
                item.minCross,
              ),
              math.max(item.maxCross, 0.01),
            )
          : item.crossSize;
      final self = item.source.alignSelf;
      final own = self == 'start' || self == 'center' || self == 'end';
      final offset = switch (own ? self : spec.align) {
        'center' =>
          (crossSize - thickness + item.crossBefore - item.crossAfter) / 2,
        'end' => crossSize - thickness - item.crossAfter,
        'start' => item.crossBefore,
        _ => 0.0,
      };
      final start = at + item.before + lead;
      rects[item.source.id] = row
          ? Rect.fromLTWH(
              spec.left + start,
              spec.top + linePosition + offset,
              length,
              thickness,
            )
          : Rect.fromLTWH(
              spec.left + linePosition + offset,
              spec.top + start,
              thickness,
              length,
            );
      at += length + space + item.margin + lead;
    }
    linePosition += crossSize + math.max(lineGap, spreadGap);

    // Space the line needs if the board follows it.
    final inner = around && !row
        ? gap + math.max(gap, (main - size) / n) / 2
        : gap;
    final edges = around || evenly ? 2 * gap : 0.0;
    hugMain = math.max(
      hugMain,
      _sum(line.map((i) => i.minMain + i.margin)) + (n - 1) * inner + edges,
    );
  }

  final hugCross =
      _sum(crossMins) +
      (count - 1) * lineGap +
      (spec.content == 'space-evenly' ? 2 * lineGap : 0);
  return FlexResult(
    rects: rects,
    lines: [
      for (final line in lines) [for (final item in line) item.source.id],
    ],
    hug: Size(
      (row ? hugMain : hugCross) + spec.left + spec.right,
      (row ? hugCross : hugMain) + spec.top + spec.bottom,
    ),
  );
}
