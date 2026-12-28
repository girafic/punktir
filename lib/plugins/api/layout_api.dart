import '../../editor/grid_cells.dart';
import '../../editor/grid_layout.dart';
import '../../editor/layout_edit.dart';
import '../../format/json_utils.dart';
import '../../model/shape.dart';
import 'checks.dart';
import 'plugin_api.dart';
import 'wire.dart';

/// Layouts, their rows and columns and what is on the children, after
/// `flex.cljs` and `grid.cljs`.
class LayoutApi extends ApiPart {
  LayoutApi(super.api);

  static const Set<String> _spread = {
    'start',
    'center',
    'end',
    'space-between',
    'space-around',
    'space-evenly',
    'stretch',
  };
  static const Set<String> _align = {'start', 'end', 'center', 'stretch'};
  static const Set<String> _sizing = {'fill', 'fix', 'auto'};
  static const Set<String> _sideTypes = {'simple', 'multiple'};

  /// Property → key, allowed values and default.
  static const Map<String, (String, Set<String>, String)> _container = {
    'alignItems': ('layoutAlignItems', _align, 'start'),
    'alignContent': ('layoutAlignContent', _spread, 'stretch'),
    'justifyItems': ('layoutJustifyItems', _align, 'start'),
    'justifyContent': ('layoutJustifyContent', _spread, 'start'),
    'paddingType': ('layoutPaddingType', _sideTypes, 'simple'),
    'wrap': ('layoutWrapType', {'wrap', 'nowrap'}, 'nowrap'),
    'horizontalSizing': ('layoutItemHSizing', _sizing, 'fix'),
    'verticalSizing': ('layoutItemVSizing', _sizing, 'fix'),
  };

  static const Map<String, (String, Set<String>, String)> _child = {
    'horizontalSizing': ('layoutItemHSizing', _sizing, 'fix'),
    'verticalSizing': ('layoutItemVSizing', _sizing, 'fix'),
    'alignSelf': ('layoutItemAlignSelf', _align, 'auto'),
    'marginType': ('layoutItemMarginType', _sideTypes, 'simple'),
  };

  static const Map<String, String> _limits = {
    'maxWidth': 'layoutItemMaxW',
    'minWidth': 'layoutItemMinW',
    'maxHeight': 'layoutItemMaxH',
    'minHeight': 'layoutItemMinH',
  };

  /// Sides that a property stands for. The first one is read.
  static const Map<String, List<int>> _sides = {
    'vertical': [1, 3],
    'horizontal': [2, 4],
    'top': [1],
    'right': [2],
    'bottom': [3],
    'left': [4],
  };

  static const Set<String> _flexDirections = {
    'row',
    'row-reverse',
    'column',
    'column-reverse',
  };

  static List<int>? _sidesIn(String name, String suffix) =>
      name.endsWith(suffix)
      ? _sides[name.substring(0, name.length - suffix.length)]
      : null;

  // --- Reading ------------------------------------------------------------

  @override
  Object? read(PluginRef ref, String name) {
    final shape = api.shapeOf(ref);
    if (shape == null) return null;
    final json = shape.json;
    double side(String key, String prefix, List<int> sides) =>
        doubleOr(asJson(json[key])?['$prefix${sides.first}'], 0);
    switch (ref.kind) {
      case 'track':
        final track = _tracks(
          shape,
          _isColumn(ref),
        ).elementAtOrNull(ref.data['n'] as int);
        return track?[name];
      case 'layoutCell':
        final cell = _cellOf(ref);
        return cell == null
            ? null
            : switch (name) {
                'areaName' => cell.json['areaName'],
                _ => cell.json[name],
              };
      case 'layoutChild':
        if (_child[name] case (final key, _, final fallback)?) {
          return json[key] ?? fallback;
        }
        if (_limits[name] case final key?) return json[key];
        if (_sidesIn(name, 'Margin') case final sides?) {
          return side('layoutItemMargin', 'm', sides);
        }
        return switch (name) {
          'absolute' => shape.isAbsolute,
          'zIndex' => doubleOr(json['layoutItemZIndex'], 0),
          _ => ApiPart.unknown(ref, name),
        };
    }
    if (_container[name] case (final key, _, final fallback)?) {
      return json[key] ?? fallback;
    }
    if (_sidesIn(name, 'Padding') case final sides?) {
      return side('layoutPadding', 'p', sides);
    }
    return switch (name) {
      'dir' => json[ref.kind == 'flex' ? 'layoutFlexDir' : 'layoutGridDir'],
      'rowGap' || 'columnGap' => doubleOr(asJson(json['layoutGap'])?[name], 0),
      'rows' || 'columns' => [
        for (var i = 0; i < _tracks(shape, name == 'columns').length; i++)
          ref.part('track', {'c': name == 'columns', 'n': i}),
      ],
      _ => ApiPart.unknown(ref, name),
    };
  }

  static List<Json> _tracks(Shape board, bool columns) =>
      asJsonList(board.json[columns ? 'layoutGridColumns' : 'layoutGridRows']);

  static bool _isColumn(PluginRef ref) => ref.data['c'] == true;

  GridCell? _cellOf(PluginRef ref) {
    final page = api.pageOf(ref);
    final parent = page?[page[ref.id]?.parentId ?? ''];
    return parent == null || !parent.isGrid
        ? null
        : GridPlan(parent).cellOf(ref.id);
  }

  // --- Writing ------------------------------------------------------------

  /// Sets attributes of the layout and rearranges it.
  void apply(PluginRef ref, Json attrs) {
    if (attrs.isEmpty) return;
    api.updatePage(
      api.pageOf(ref)!,
      (page) => withLayoutAttrs(page, [ref.id], attrs),
    );
  }

  @override
  void write(PluginRef ref, String name, Object? value) {
    final shape = api.needShape(ref);
    void set(String key, Object? value) {
      api.needWrite(name, on: ref);
      apply(ref, {key: value});
    }

    void sides(String key, String prefix, List<int> sides, Object value) {
      api.needWrite(name, on: ref);
      final next = {
        for (var i = 1; i <= 4; i++) '$prefix$i': 0,
        ...?asJson(shape.json[key]),
        for (final side in sides) '$prefix$side': value,
      };
      apply(ref, {key: next, '${key}Type': sidesType(next, prefix)});
    }

    switch (ref.kind) {
      case 'track':
        return _writeTrack(ref, shape, name, value);
      case 'layoutCell':
        return _writeCell(ref, name, value);
      case 'layoutChild':
        if (_child[name] case (final key, final allowed, _)?) {
          return set(key, needOneOf(name, value, allowed));
        }
        if (_limits[name] case final key?) {
          return set(key, plainNumber(needNumber(name, value, min: 0)));
        }
        if (_sidesIn(name, 'Margin') case final list?) {
          final margin = plainNumber(needNumber(name, value));
          return sides('layoutItemMargin', 'm', list, margin);
        }
        return switch (name) {
          'absolute' => set('layoutItemAbsolute', needBool(name, value)),
          'zIndex' => set('layoutItemZIndex', needInt(name, value)),
          _ => ApiPart.unknown(ref, name),
        };
    }
    if (_container[name] case (final key, final allowed, _)?) {
      return set(key, needOneOf(name, value, allowed));
    }
    if (_sidesIn(name, 'Padding') case final list?) {
      final padding = plainNumber(needNumber(name, value, min: 0));
      return sides('layoutPadding', 'p', list, padding);
    }
    switch (name) {
      case 'dir' when ref.kind == 'flex':
        set('layoutFlexDir', needOneOf(name, value, _flexDirections));
      case 'dir':
        final direction = needOneOf(name, value, const {'row', 'column'});
        api.needWrite(name, on: ref);
        _editGrid(
          ref,
          (plan) => plan.setDirection(rowFirst: direction == 'row'),
        );
      case 'rowGap' || 'columnGap':
        final gap = plainNumber(needNumber(name, value, min: 0));
        api.needWrite(name, on: ref);
        apply(ref, {
          'layoutGap': {
            'rowGap': 0,
            'columnGap': 0,
            ...?asJson(shape.json['layoutGap']),
            name: gap,
          },
        });
      default:
        ApiPart.unknown(ref, name);
    }
  }

  void _editGrid(PluginRef ref, void Function(GridPlan plan) edit) =>
      api.updatePage(
        api.pageOf(ref)!,
        (page) => page.withShapes({ref.id: editGrid(page[ref.id]!, edit)}),
      );

  static const Set<String> _trackTypes = {'percent', 'flex', 'auto', 'fixed'};

  static Json _parseTrack(String code, Object? type, Object? value) {
    final kind = needOneOf('$code-type', type, _trackTypes);
    return {
      'type': kind,
      if (kind != 'auto')
        'value': plainNumber(needNumber('$code-value', value, min: 0)),
    };
  }

  void _writeTrack(PluginRef ref, Shape shape, String name, Object? value) {
    final index = ref.data['n'] as int;
    final track = _tracks(shape, _isColumn(ref)).elementAtOrNull(index);
    if (track == null) throw NotValid(name, 'Track not found');
    final Json next;
    switch (name) {
      case 'type':
        next = {...track, 'type': needOneOf(name, value, _trackTypes)};
      case 'value':
        next = {
          ...track,
          'value': plainNumber(needNumber(name, value, min: 0)),
        };
      default:
        ApiPart.unknown(ref, name);
    }
    api.needWrite(name, on: ref);
    _editGrid(
      ref,
      (plan) => plan.setTrack(index, next, column: _isColumn(ref)),
    );
  }

  void _writeCell(PluginRef ref, String name, Object? value) {
    final Object checked = switch (name) {
      'row' ||
      'rowSpan' ||
      'column' ||
      'columnSpan' => needInt('$name-value', value),
      'areaName' => needText('$name-value', value),
      'position' => needOneOf('$name-value', value, const {
        'auto',
        'manual',
        'area',
      }),
      'alignSelf' || 'justifySelf' => needOneOf('$name-value', value, const {
        'auto',
        ..._align,
      }),
      _ => ApiPart.unknown(ref, name),
    };
    api.needWrite(name, on: ref);
    final cell = _cellOf(ref);
    if (cell == null) throw NotValid('$name-cell', 'cell not found');
    final page = api.pageOf(ref)!;
    final board = PluginRef('grid', {...ref.data, 'i': page[ref.id]!.parentId});
    int at(String key, int now) =>
        name == key ? (checked as int).clamp(1, 1000) : now;
    _editGrid(board, (plan) {
      switch (name) {
        case 'areaName':
          plan.nameArea(cell.id, checked as String);
        case 'position' when checked == 'auto':
          plan.release(cell.id);
        case 'position' when checked == 'manual':
          plan.pin(cell.id);
        case 'position':
          plan.nameArea(cell.id, cell.json['areaName'] as String? ?? '');
        case 'alignSelf' || 'justifySelf':
          plan.align(cell.id, {name: checked});
        default:
          plan.place(
            cell.id,
            row: at('row', cell.row),
            column: at('column', cell.column),
            rowSpan: at('rowSpan', cell.rowSpan),
            columnSpan: at('columnSpan', cell.columnSpan),
          );
      }
    });
  }

  // --- Methods ------------------------------------------------------------

  @override
  Object? call(PluginRef ref, String name, List<Object?> arguments) {
    Object? arg(int index) => arguments.elementAtOrNull(index);
    final shape = api.needShape(ref);
    final page = api.pageOf(ref)!;
    final column = name.contains('Column');
    final count = _tracks(shape, column).length;
    switch (name) {
      case 'remove':
        api.needWrite(name, on: ref);
        api.updatePage(page, (page) => removeLayout(page, ref.id));
      case 'appendChild' when ref.kind == 'flex':
        final child = api.shapes.needChild(ref, arg(0), name, childCode: name);
        final reverse = '${shape.json['layoutFlexDir']}'.endsWith('-reverse');
        api.shapes.relocate(
          child,
          shape.id,
          api.naturalChildOrdering && !reverse ? 0 : shape.children.length,
        );
      case 'appendChild':
        final row = needInt('appendChild-row', arg(1), min: 0);
        final place = needInt('appendChild-column', arg(2), min: 0);
        final child = api.shapes.needChild(ref, arg(0), name);
        api.shapes.relocate(
          child,
          shape.id,
          shape.children.length,
          cell: (row: row < 1 ? 1 : row, column: place < 1 ? 1 : place),
        );
      case 'addRow' || 'addColumn':
        final track = _parseTrack(name, arg(0), arg(1));
        api.needWrite(name, on: ref);
        _editGrid(ref, (plan) => plan.addTrack(column: column, track: track));
      case 'addRowAtIndex' || 'addColumnAtIndex':
        final index = needInt('$name-index', arg(0), min: 0, max: count);
        final track = _parseTrack(name, arg(1), arg(2));
        api.needWrite(name, on: ref);
        _editGrid(
          ref,
          (plan) => plan.addTrack(column: column, index: index, track: track),
        );
      case 'removeRow' || 'removeColumn':
        final index = needInt(name, arg(0), min: 0, max: count - 1);
        api.needWrite(name, on: ref);
        _editGrid(ref, (plan) => plan.removeTrack(index, column: column));
      case 'setRow' || 'setColumn':
        final index = needInt('$name-index', arg(0), min: 0, max: count - 1);
        final track = _parseTrack(name, arg(1), arg(2));
        api.needWrite(name, on: ref);
        _editGrid(ref, (plan) => plan.setTrack(index, track, column: column));
      default:
        ApiPart.unknown(ref, name);
    }
    return undefined;
  }
}
