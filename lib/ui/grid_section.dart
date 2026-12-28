import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/widgets.dart';

import '../editor/editor_controller.dart';
import '../editor/expression.dart';
import '../editor/grid_cells.dart';
import '../editor/grid_editor.dart';
import '../editor/grid_layout.dart';
import '../format/json_utils.dart';
import '../l10n/l10n.dart';
import '../model/shape.dart';
import '../platform/links.dart';
import 'controls.dart';
import 'theme.dart';
import 'tooltip.dart';

/// Columns or rows of a grid with their size.
class GridTracks extends StatefulWidget {
  const GridTracks({
    super.key,
    required this.controller,
    required this.grid,
    required this.column,
    required this.onNotice,
  });

  final EditorController controller;
  final Shape grid;

  /// Columns, otherwise rows.
  final bool column;
  final ValueChanged<String> onNotice;

  @override
  State<GridTracks> createState() => _GridTracksState();
}

class _GridTracksState extends State<GridTracks> {
  static const List<PpOption> _types = [
    PpOption('flex', 'FR'),
    PpOption('auto', 'AUTO'),
    PpOption('fixed', 'PX'),
    PpOption('percent', '%'),
  ];

  /// Shows a row per track.
  bool _isOpen = false;

  EditorController get controller => widget.controller;
  Shape get grid => widget.grid;
  bool get column => widget.column;
  ValueChanged<String> get onNotice => widget.onNotice;

  String get _one => column ? tr('column') : tr('row');

  void _edit(
    String label,
    void Function(GridPlan plan) edit, {
    bool moves = true,
    String? mergeKey,
  }) {
    final notice = controller.editGridOf(
      grid,
      label,
      edit,
      moves: moves,
      mergeKey: mergeKey,
    );
    if (notice != null) onNotice(notice);
  }

  void _resize(int index, String type, double? value, {String? mergeKey}) =>
      _edit(
        tr('Size of {0}', [_one]),
        (plan) => plan.setTrack(index, {
          'type': type,
          'value': value,
        }, column: column),
        moves: false,
        mergeKey: mergeKey,
      );

  @override
  Widget build(BuildContext context) {
    final tracks = asJsonList(
      grid.json[column ? 'layoutGridColumns' : 'layoutGridRows'],
    );
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      spacing: Sp.xs,
      children: [
        _header(context, tracks),
        if (_isOpen)
          ReorderableList(
            shrinkWrap: true,
            physics: const NeverScrollableScrollPhysics(),
            itemCount: tracks.length,
            onReorderItem: (from, to) => _edit(
              tr('Move {0}', [_one]),
              (plan) => plan.moveTrack(from, to, column: column),
            ),
            itemBuilder: (context, index) => Padding(
              key: ValueKey('${column ? 'c' : 'r'}-$index'),
              padding: const EdgeInsets.only(bottom: Sp.xs),
              child: _track(index, tracks[index], removable: tracks.length > 1),
            ),
          ),
      ],
    );
  }

  /// How many there are and their sizes in short. A click shows them one by
  /// one.
  Widget _header(BuildContext context, List<Json> tracks) {
    final PpTheme(:colors, :type) = PpTheme.of(context);
    final title = column ? tr('Columns') : tr('Rows');
    final sizes = [
      for (final json in tracks)
        switch (GridTrack.fromJson(json)) {
          GridTrack(type: TrackType.auto) => 'auto',
          GridTrack(type: TrackType.flex, :final value) =>
            '${formatNumber(value)}fr',
          GridTrack(type: TrackType.percent, :final value) =>
            '${formatNumber(value)}%',
          GridTrack(:final value) => '${formatNumber(value)}px',
        },
    ].join(', ');
    return DecoratedBox(
      decoration: BoxDecoration(
        color: colors.backgroundTertiary,
        borderRadius: BorderRadius.circular(8),
      ),
      child: Row(
        children: [
          Expanded(
            child: PpTooltip(
              message: sizes,
              child: Semantics(
                container: true,
                button: true,
                expanded: _isOpen,
                child: Hover(
                  builder: (context, hovered) => GestureDetector(
                    behavior: HitTestBehavior.opaque,
                    onTap: () => setState(() => _isOpen = !_isOpen),
                    child: SizedBox(
                      height: kControlHeight,
                      child: Row(
                        children: [
                          SizedBox(
                            width: kControlHeight,
                            child: Center(
                              child: PpIcon(
                                'menu',
                                color: _isOpen || hovered
                                    ? colors.accentPrimary
                                    : null,
                              ),
                            ),
                          ),
                          Text(
                            '$title ${tracks.length}',
                            style: type.bodySmall,
                          ),
                          const SizedBox(width: Sp.s),
                          Expanded(
                            child: Text(
                              sizes,
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: type.bodySmallMuted,
                            ),
                          ),
                        ],
                      ),
                    ),
                  ),
                ),
              ),
            ),
          ),
          PpIconButton(
            icon: 'add',
            label: tr('Add {0}', [_one]),
            onTap: () {
              setState(() => _isOpen = true);
              _edit(
                tr('Add {0}', [_one]),
                (plan) => plan.addTrack(column: column),
              );
            },
          ),
        ],
      ),
    );
  }

  Widget _track(int index, Json json, {required bool removable}) {
    final track = GridTrack.fromJson(json);
    final sized = track.type != TrackType.auto;
    final TrackRef ref = (index: index, column: column);
    final hovered = controller.grids.hovered;
    return MouseRegion(
      onEnter: (_) => hovered.value = ref,
      onExit: (_) {
        if (hovered.value == ref) hovered.value = null;
      },
      child: _fields(index, track, sized: sized, removable: removable),
    );
  }

  Widget _fields(
    int index,
    GridTrack track, {
    required bool sized,
    required bool removable,
  }) {
    return Row(
      children: [
        // Dragging reorders, a click selects all cells in it.
        ReorderableDragStartListener(
          index: index,
          child: PpIconButton(
            icon: column ? 'flex-vertical' : 'flex-horizontal',
            label: column ? tr('Select column') : tr('Select row'),
            width: 24,
            onTap: () =>
                controller.grids.pickTrack((index: index, column: column)),
          ),
        ),
        Expanded(
          child: PpNumberField(
            label: '$_one ${index + 1}',
            value: sized ? track.value : null,
            min: 0,
            step: track.type == TrackType.flex ? 0.1 : 1,
            enabled: sized,
            onChanged: (value, {required continuous}) => _resize(
              index,
              track.type.name,
              value,
              mergeKey: continuous ? 'track-$column-$index' : null,
            ),
          ),
        ),
        const SizedBox(width: Sp.xs),
        Expanded(
          child: PpSelect(
            label: tr('Size of {0} {1}', [_one, index + 1]),
            value: _types
                .firstWhere((option) => option.id == track.type.name)
                .label,
            options: () => _types,
            onSelected: (option) =>
                _resize(index, option.id, switch (option.id) {
                  'flex' => 1.0,
                  'fixed' => 100.0,
                  'percent' => 20.0,
                  _ => null,
                }),
          ),
        ),
        PpIconButton(
          icon: 'remove',
          label: tr('Remove {0}', [_one]),
          onTap: removable
              ? () => _edit(
                  tr('Remove {0}', [_one]),
                  (plan) => plan.removeTrack(index, column: column),
                )
              : null,
        ),
      ],
    );
  }
}

/// Opens the grid on the canvas.
class GridEditButton extends StatelessWidget {
  const GridEditButton({super.key, required this.onTap});

  final VoidCallback? onTap;

  @override
  Widget build(BuildContext context) => Padding(
    padding: const EdgeInsets.only(bottom: Sp.xs),
    child: Row(
      spacing: Sp.xs,
      children: [
        Expanded(
          child: PpButton(label: tr('Edit grid'), onTap: onTap),
        ),
        const LayoutHelp(),
      ],
    ),
  );
}

/// Opens Penpot's guide to layouts.
class LayoutHelp extends StatelessWidget {
  const LayoutHelp({super.key});

  static const String _guide =
      'https://help.penpot.app/user-guide/flexible-layouts/';

  @override
  Widget build(BuildContext context) => PpIconButton(
    icon: 'help',
    label: tr('Help Center'),
    onTap: () => unawaited(openLink(_guide)),
  );
}

/// Cell of the selected element or the selected cells of a grid: kind, position
/// and alignment. After `grid_cell.cljs` in Penpot.
class GridCellFields extends StatelessWidget {
  const GridCellFields({
    super.key,
    required this.controller,
    required this.grid,
    required this.cells,
    required this.onNotice,
  });

  final EditorController controller;
  final Shape grid;
  final List<GridCell> cells;
  final ValueChanged<String> onNotice;

  void _edit(
    String label,
    void Function(GridPlan plan) edit, {
    bool moves = true,
    String? mergeKey,
  }) {
    final notice = controller.editGridOf(
      grid,
      label,
      edit,
      moves: moves,
      mergeKey: mergeKey,
    );
    if (notice != null) onNotice(notice);
  }

  void _setMode(String mode) => switch (mode) {
    'auto' => _edit(tr('Automatic cell'), (plan) {
      for (final cell in cells) {
        plan.release(cell.id);
      }
    }),
    'manual' => _edit(tr('Manual cell'), (plan) {
      for (final cell in cells) {
        if (cell.position != 'manual') plan.pin(cell.id);
      }
    }),
    // Several become one here.
    _ => _edit(tr('Create area'), (plan) {
      final id = plan.merge([for (final cell in cells) cell.id]);
      if (id != null) plan.nameArea(id, '');
    }),
  };

  void _name(GridCell cell, String name) {
    if (name.trim() == (cell.areaName ?? '')) return;
    // In CSS an area has to be a rectangle, two of the same name would not be
    // one.
    final taken = GridPlan(grid).cells.values.any(
      (other) => other.id != cell.id && other.areaName == name.trim(),
    );
    if (taken) {
      return onNotice(tr('The area “{0}” already exists.', [name.trim()]));
    }
    _edit(
      tr('Name area'),
      (plan) => plan.nameArea(cell.id, name),
      moves: false,
    );
  }

  void _place(
    GridCell cell, {
    int? row,
    int? column,
    int? rowSpan,
    int? columnSpan,
  }) => _edit(
    tr('Edit cell'),
    (plan) => plan.place(
      cell.id,
      row: row ?? cell.row,
      column: column ?? cell.column,
      rowSpan: rowSpan ?? cell.rowSpan,
      columnSpan: columnSpan ?? cell.columnSpan,
    ),
  );

  /// A cell that spans several fields is always fixed, as in Penpot.
  static String _modeOf(GridCell cell) =>
      cell.position == 'auto' && !cell.isSingle ? 'manual' : cell.position;

  @override
  Widget build(BuildContext context) {
    final modes = {for (final cell in cells) _modeOf(cell)};
    final mode = modes.length == 1 ? modes.single : null;
    final only = cells.length == 1 ? cells.single : null;
    final canName = GridPlan.isArea(cells);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      spacing: Sp.xs,
      children: [
        PpTextChoice<String?>(
          options: [
            ('auto', tr('Auto')),
            ('manual', tr('Manual')),
            // Cells with gaps between them do not become an area.
            if (canName) ('area', tr('Area')),
          ],
          value: mode,
          onChanged: (next) {
            if (next != null && next != mode) _setMode(next);
          },
        ),
        if (only != null && mode == 'area')
          PpTextField(
            key: ValueKey('area-${only.id}'),
            value: only.areaName ?? '',
            hint: tr('Area name'),
            autofocus: only.areaName == null,
            onSubmitted: (name) => _name(only, name),
          ),
        if (only != null) ..._position(only, free: mode != 'auto'),
        Row(
          mainAxisAlignment: MainAxisAlignment.spaceBetween,
          children: [
            _align('alignSelf', tr('Vertical'), [
              ('start', 'column-top', tr('top')),
              ('center', 'column-center', tr('center')),
              ('end', 'column-bottom', tr('bottom')),
              ('stretch', 'column-stretch', tr('stretch')),
            ]),
            _align('justifySelf', tr('Horizontal'), [
              ('start', 'row-left', tr('left')),
              ('center', 'row-center', tr('center')),
              ('end', 'row-right', tr('right')),
              ('stretch', 'row-stretch', tr('stretch')),
            ]),
          ],
        ),
        GridEditButton(
          onTap: grid.blocked
              ? null
              : () => controller.grids
                  ..start(grid.id)
                  ..clear(),
        ),
      ],
    );
  }

  /// Automatic cells only have one place, fixed ones a start and an end. The
  /// end is the line after it.
  List<Widget> _position(GridCell cell, {required bool free}) {
    final column = _count(
      free ? tr('Column from') : tr('Column'),
      cell.column,
      (value) => _place(cell, column: value),
      icon: 'flex-vertical',
    );
    final row = _count(
      free ? tr('Row from') : tr('Row'),
      cell.row,
      (value) => _place(cell, row: value),
      icon: 'flex-horizontal',
    );
    Widget pair(Widget a, Widget b) => Row(
      spacing: Sp.xs,
      children: [
        Expanded(child: a),
        Expanded(child: b),
      ],
    );
    if (!free) return [pair(column, row)];
    return [
      pair(
        column,
        _count(
          tr('Column to'),
          cell.column + cell.columnSpan,
          (value) => _place(cell, columnSpan: math.max(1, value - cell.column)),
        ),
      ),
      pair(
        row,
        _count(
          tr('Row to'),
          cell.row + cell.rowSpan,
          (value) => _place(cell, rowSpan: math.max(1, value - cell.row)),
        ),
      ),
    ];
  }

  Widget _count(
    String label,
    int value,
    ValueChanged<int> onChanged, {
    String? icon,
  }) => PpNumberField(
    label: label,
    icon: icon,
    value: value.toDouble(),
    min: 1,
    max: 100,
    discrete: true,
    onChanged: (next, {required continuous}) {
      if (next.round() != value) onChanged(next.round());
    },
  );

  Widget _align(
    String key,
    String axis,
    List<(String value, String icon, String label)> options,
  ) {
    final values = {for (final cell in cells) cell.json[key] ?? 'auto'};
    final value = values.length == 1 ? values.single : null;
    return PpIconChoice(
      value: value,
      options: [
        for (final (id, icon, label) in options)
          (id, 'align-self-$icon', '$axis $label'),
      ],
      onChanged: (next) => _edit(tr('Align in cell'), (plan) {
        for (final cell in cells) {
          plan.align(cell.id, {key: next == value ? null : next});
        }
      }, moves: false),
    );
  }
}
