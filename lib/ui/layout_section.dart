import 'package:flutter/widgets.dart';

import '../editor/editor_controller.dart';
import '../editor/layout_edit.dart';
import '../format/json_utils.dart';
import '../l10n/l10n.dart';
import '../model/shape.dart';
import 'canvas_menu.dart';
import 'controls.dart';
import 'grid_section.dart';
import 'theme.dart';
import 'workspace_header.dart';

/// Design tab: layout of a board and size of its children.
class LayoutSection extends StatelessWidget {
  const LayoutSection({
    super.key,
    required this.controller,
    required this.shapes,
    required this.onNotice,
    this.editsGrid = false,
  });

  final EditorController controller;
  final List<Shape> shapes;

  /// Gets the reason if no layout can be created.
  final ValueChanged<String> onNotice;

  /// Instead of the whole section only the grid itself, with columns and rows.
  final bool editsGrid;

  void _add(LayoutKind kind) {
    final notice = controller.setLayout(kind);
    if (notice != null) onNotice(notice);
  }

  void _remove() {
    final notice = controller.toggleLayout();
    if (notice != null) onNotice(notice);
  }

  NumberTokens _tokens(Set<String> attrs) => NumberTokens(
    editor: controller.tokens,
    attrs: attrs,
    onNotice: onNotice,
  );

  /// Common value of the selection, otherwise `null`.
  Object? _shared(String key, {String? part, Object? fallback}) {
    Object? read(Shape shape) {
      final value = part == null
          ? shape.json[key]
          : asJson(shape.json[key])?[part];
      final plain = value ?? fallback;
      return plain is num ? plain.toDouble() : plain;
    }

    final first = read(shapes.first);
    return shapes.every((s) => read(s) == first) ? first : null;
  }

  bool _inLayout(Shape shape) =>
      controller.page?[shape.parentId]?.hasLayout ?? false;

  bool _inFlex(Shape shape) =>
      controller.page?[shape.parentId]?.isFlex ?? false;

  @override
  Widget build(BuildContext context) {
    if (editsGrid) return _gridEdition(shapes.single);
    final layout = shapes.every((s) => s.hasLayout);
    final items = shapes.every(_inLayout);
    final grid = controller.selectedGrid;
    final cell = controller.selectedCell;
    final isFlex = shapes.every((s) => s.isFlex);
    final isGrid = shapes.every((s) => s.isGrid);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        PpSection(
          title: tr('Layout'),
          trailing: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              Builder(
                builder: (anchor) => PpIconButton(
                  // A single layout can turn into the other kind.
                  icon: layout && shapes.length == 1 ? 'menu' : 'add',
                  label: tr('Add layout'),
                  onTap: () => openMenuBelow(anchor, [
                    for (final kind in LayoutKind.values)
                      MenuEntry(kind.label, () => _add(kind)),
                  ]),
                ),
              ),
              if (controller.canRemoveLayout)
                PpIconButton(
                  icon: 'remove',
                  label: tr('Remove layout'),
                  onTap: _remove,
                ),
            ],
          ),
          children: [
            if (isFlex) ..._flexBoard(),
            if (grid != null)
              GridEditButton(
                onTap: grid.blocked
                    ? null
                    : () => controller.grids.start(grid.id),
              ),
            if (isGrid) ..._gridBoard(grid),
            if (layout) ..._spacing(),
          ],
        ),
        if (layout || items)
          PpSection(
            title: switch ((items, isFlex, isGrid)) {
              (true, _, _) when shapes.every(_inFlex) => tr('Flex element'),
              (true, _, _) => tr('Grid element'),
              (_, true, _) => tr('Flex board'),
              (_, _, true) => tr('Grid board'),
              _ => tr('Layout board'),
            },
            children: [
              if (items) _position(),
              _sizing(items: items && !_absolute, board: layout),
              if (items) ..._item(inFlex: shapes.every(_inFlex)),
              ..._limits(),
              if (cell != null)
                GridCellFields(
                  controller: controller,
                  grid: cell.grid,
                  cells: [cell.cell],
                  onNotice: onNotice,
                ),
            ],
          ),
      ],
    );
  }

  /// As long as the grid is open on the canvas, `grid-layout-edition` in
  /// Penpot.
  Widget _gridEdition(Shape grid) => PpSection(
    title: tr('Grid layout'),
    collapsible: false,
    trailing: Row(
      mainAxisSize: MainAxisSize.min,
      spacing: Sp.xs,
      children: [
        const LayoutHelp(),
        PpButton(label: tr('Exit'), onTap: controller.grids.stop),
      ],
    ),
    children: [
      ..._gridBoard(grid),
      ..._spacing(),
      for (final column in const [true, false])
        GridTracks(
          controller: controller,
          grid: grid,
          column: column,
          onNotice: onNotice,
        ),
    ],
  );

  void _set(String label, Json attrs, {String? mergeKey}) =>
      controller.setLayoutAttrs(label, (_) => attrs, mergeKey: mergeKey);

  /// Changes single sides of [key] and leaves the others alone.
  void _setParts(String label, String key, Json parts, {String? mergeKey}) =>
      controller.setLayoutAttrs(
        label,
        (shape) => {
          key: {...?asJson(shape.json[key]), ...parts},
        },
        mergeKey: mergeKey,
      );

  // --- Board --------------------------------------------------------------

  /// Value, part of the icon name, and label.
  static List<(String, String, String)> get _spread => [
    ('start', 'start', tr('Start')),
    ('center', 'center', tr('Center')),
    ('end', 'end', tr('End')),
    ('space-between', 'between', tr('Space between')),
    ('space-around', 'around', tr('Space around')),
    ('space-evenly', 'evenly', tr('Space evenly')),
  ];

  List<Widget> _flexBoard() {
    final direction = _shared('layoutFlexDir', fallback: 'row') as String?;
    final axis = direction?.startsWith('column') ?? false ? 'column' : 'row';
    final wraps = _shared('layoutWrapType', fallback: 'nowrap') == 'wrap';
    return [
      Padding(
        padding: const EdgeInsets.only(bottom: Sp.xs),
        child: Row(
          spacing: Sp.xs,
          children: [
            PpIconChoice(
              value: _shared('layoutAlignItems'),
              options: [
                for (final (value, icon, label) in _spread.take(3))
                  (value, 'align-items-$axis-$icon', tr('Align: {0}', [label])),
              ],
              onChanged: (value) =>
                  _set(tr('Align'), {'layoutAlignItems': value}),
            ),
            const Spacer(),
            PpIconChoice(
              value: direction,
              options: [
                ('row', 'row', tr('Row')),
                ('row-reverse', 'row-reverse', tr('Row reverse')),
                ('column', 'column', tr('Column')),
                ('column-reverse', 'column-reverse', tr('Column reverse')),
              ],
              onChanged: (value) =>
                  _set(tr('Direction'), {'layoutFlexDir': value}),
            ),
            const Spacer(),
            PpIconButton(
              icon: 'wrap',
              label: tr('Wrap'),
              active: wraps,
              onTap: () => _set(tr('Wrap'), {
                'layoutWrapType': wraps ? 'nowrap' : 'wrap',
              }),
            ),
          ],
        ),
      ),
      Padding(
        padding: const EdgeInsets.only(bottom: Sp.s),
        child: Row(
          mainAxisAlignment: MainAxisAlignment.spaceBetween,
          children: [
            PpIconChoice(
              value: _shared('layoutJustifyContent'),
              options: [
                for (final (value, icon, label) in _spread)
                  (
                    value,
                    'justify-content-$axis-$icon',
                    tr('Justify: {0}', [label]),
                  ),
              ],
              onChanged: (value) =>
                  _set(tr('Distribute'), {'layoutJustifyContent': value}),
            ),
            const LayoutHelp(),
          ],
        ),
      ),
      if (wraps)
        Padding(
          padding: const EdgeInsets.only(bottom: Sp.s),
          child: PpIconChoice(
            value: _shared('layoutAlignContent'),
            options: [
              for (final (value, icon, label) in _spread)
                (value, 'align-content-$axis-$icon', tr('Rows: {0}', [label])),
            ],
            // Without a choice, the rows share the space, as in Penpot.
            onChanged: (value) => _set(tr('Distribute rows'), {
              'layoutAlignContent': _shared('layoutAlignContent') == value
                  ? 'stretch'
                  : value,
            }),
          ),
        ),
    ];
  }

  /// Align children in their cells and distribute columns and rows.
  List<Widget> _gridBoard(Shape? grid) {
    Widget items(String key, List<String> icons, String axis) => PpIconChoice(
      value: _shared(key),
      options: [
        for (final (index, (value, _, label)) in _spread.take(3).indexed)
          (value, 'align-self-${icons[index]}', '$axis: $label'),
      ],
      onChanged: (value) => _set(tr('Align'), {key: value}),
    );
    Widget tracks(String key, String icon, String axis) => PpIconChoice(
      value: _shared(key),
      options: [
        for (final (value, name, label) in _spread)
          if (value != 'space-evenly')
            (value, 'align-content-$icon-$name', '$axis: $label'),
        // Columns that fit their content fill up the free space.
        ('stretch', 'align-content-$icon-stretch', '$axis: ${tr('Stretch')}'),
      ],
      onChanged: (value) => _set(tr('Distribute'), {key: value}),
    );
    return [
      Row(
        mainAxisAlignment: MainAxisAlignment.spaceBetween,
        children: [
          if (grid != null)
            PpIconChoice(
              value: grid.json['layoutGridDir'] ?? 'row',
              options: [
                ('row', 'row', tr('Fill rows first')),
                ('column', 'column', tr('Fill columns first')),
              ],
              onChanged: (value) {
                final notice = controller.editGridOf(
                  grid,
                  tr('Direction'),
                  (plan) => plan.setDirection(rowFirst: value == 'row'),
                );
                if (notice != null) onNotice(notice);
              },
            ),
          items('layoutAlignItems', const [
            'column-top',
            'column-center',
            'column-bottom',
          ], tr('Vertical')),
          items('layoutJustifyItems', const [
            'row-left',
            'row-center',
            'row-right',
          ], tr('Horizontal')),
        ],
      ),
      tracks('layoutAlignContent', 'row', tr('Rows')),
      Row(
        mainAxisAlignment: MainAxisAlignment.spaceBetween,
        children: [
          tracks('layoutJustifyContent', 'column', tr('Columns')),
          if (editsGrid)
            PpIconButton(
              icon: 'locate',
              label: tr('Locate grid layout'),
              onTap: controller.grids.locate,
            ),
        ],
      ),
    ];
  }

  List<Widget> _spacing() {
    // In a single line, there is only one gap that does something.
    final isLine =
        shapes.every((s) => s.isFlex) &&
        _shared('layoutWrapType', fallback: 'nowrap') != 'wrap';
    final direction = '${_shared('layoutFlexDir', fallback: 'row')}';
    final isColumn = direction.startsWith('column');
    return [
      _triple(
        _side(tr('Spacing'), tr('Row gap'), 'gap-vertical', 'layoutGap', [
          'rowGap',
        ], enabled: !isLine || isColumn),
        _side(tr('Spacing'), tr('Column gap'), 'gap-horizontal', 'layoutGap', [
          'columnGap',
        ], enabled: !isLine || !isColumn),
      ),
      ..._sides(
        labels: (
          each: tr('Show 4 sided padding options'),
          whole: tr('Padding'),
          vertical: tr('Vertical padding'),
          horizontal: tr('Horizontal padding'),
          sides: [
            tr('Top padding'),
            tr('Right padding'),
            tr('Bottom padding'),
            tr('Left padding'),
          ],
        ),
        icon: 'padding',
        key: 'layoutPadding',
        typeKey: 'layoutPaddingType',
        letter: 'p',
        min: 0,
      ),
    ];
  }

  // --- Child --------------------------------------------------------------

  bool get _absolute => _shared('layoutItemAbsolute', fallback: false) == true;

  /// In the flow or placed freely, and how far up the element is.
  Widget _position() => Row(
    spacing: Sp.xs,
    children: [
      Expanded(
        flex: 176,
        child: PpTextChoice(
          value: _absolute,
          options: [(false, tr('Static')), (true, tr('Absolute'))],
          onChanged: (value) => _set(tr('Place freely'), {
            'layoutItemAbsolute': value,
            if (!value) 'layoutItemZIndex': null,
          }),
        ),
      ),
      Expanded(
        flex: 104,
        child: PpNumberField(
          label: 'z-index',
          text: 'Z',
          empty: '--',
          value: _shared('layoutItemZIndex') as double?,
          onChanged: (value, {required continuous}) => _set(
            'z-index',
            {'layoutItemZIndex': value.round()},
            mergeKey: continuous ? 'layoutItemZIndex' : null,
          ),
          onCleared: () => _set('z-index', {'layoutItemZIndex': null}),
        ),
      ),
    ],
  );

  List<Widget> _item({required bool inFlex}) {
    final parent = controller.page?[shapes.first.parentId];
    final column = '${parent?.json['layoutFlexDir']}'.startsWith('column');
    final self = _shared('layoutItemAlignSelf');
    return [
      // In a grid, the element aligns itself in its cell.
      if (inFlex && !_absolute)
        PpIconChoice(
          value: self,
          options: [
            for (final (value, label) in [
              ('start', tr('Start')),
              ('center', tr('Center')),
              ('end', tr('End')),
            ])
              (
                value,
                'align-items-${column ? 'column' : 'row'}-$value',
                tr('Align self: {0}', [label]),
              ),
          ],
          onChanged: (value) => _set(tr('Align self'), {
            'layoutItemAlignSelf': self == value ? null : value,
          }),
        ),
      if (!_absolute)
        ..._sides(
          labels: (
            each: tr('Margin per side'),
            whole: tr('Margin'),
            vertical: tr('Vertical margin'),
            horizontal: tr('Horizontal margin'),
            sides: [
              tr('Top margin'),
              tr('Right margin'),
              tr('Bottom margin'),
              tr('Left margin'),
            ],
          ),
          icon: 'margin',
          key: 'layoutItemMargin',
          typeKey: 'layoutItemMarginType',
          letter: 'm',
        ),
    ];
  }

  Widget _sizing({required bool items, required bool board}) {
    Widget axis(String label, String key, {required bool upright}) {
      // If not given, a fixed size applies.
      final value = _shared(key, fallback: 'fix');
      return PpIconChoice(
        value: value,
        upright: upright,
        options: [
          ('fix', 'fixed-width', tr('{0}: fixed', [label])),
          if (items) ('fill', 'fill-content', tr('{0}: fill', [label])),
          if (board) ('auto', 'hug-content', tr('{0}: fit content', [label])),
        ],
        onChanged: (next) => _set(label, {key: next}),
      );
    }

    return Row(
      spacing: Sp.xs,
      children: [
        axis(tr('Width'), 'layoutItemHSizing', upright: false),
        axis(tr('Height'), 'layoutItemVSizing', upright: true),
      ],
    );
  }

  /// Minimum and maximum size for everything that fills the space.
  List<Widget> _limits() {
    final width = _shared('layoutItemHSizing') == 'fill';
    final height = _shared('layoutItemVSizing') == 'fill';
    Widget limit(String label, String text, String key) => PpNumberField(
      label: label,
      text: text,
      min: 0,
      empty: '--',
      value: _shared(key) as double?,
      tokens: _tokens({key}),
      onChanged: (value, {required continuous}) =>
          _set(label, {key: value}, mergeKey: continuous ? key : null),
      onCleared: () => _set(label, {key: null}),
    );
    return [
      if (width)
        _triple(
          limit(tr('Min width'), 'MIN W', 'layoutItemMinW'),
          limit(tr('Max width'), 'MAX W', 'layoutItemMaxW'),
        ),
      if (height)
        _triple(
          limit(tr('Min height'), 'MIN H', 'layoutItemMinH'),
          limit(tr('Max height'), 'MAX H', 'layoutItemMaxH'),
        ),
    ];
  }

  // --- Distances ----------------------------------------------------------

  /// Two fields for top/bottom and left/right, or four for every side.
  List<Widget> _sides({
    required ({
      String each,
      String whole,
      String vertical,
      String horizontal,
      List<String> sides,
    })
    labels,
    required String icon,
    required String key,
    required String typeKey,
    required String letter,
    double min = double.negativeInfinity,
  }) {
    final each = _shared(typeKey, fallback: 'simple') == 'multiple';
    final label = labels.whole;
    Widget side(String name, String suffix, List<int> parts) => _side(
      label,
      name,
      '$icon-$suffix',
      key,
      [for (final part in parts) '$letter$part'],
      min: min,
    );
    final toggle = PpIconButton(
      icon: icon == 'padding' ? 'padding-extended' : icon,
      label: labels.each,
      active: each,
      onTap: () => each
          // Back to two values: bottom and right follow top and left.
          ? controller.setLayoutAttrs(label, (shape) {
              final sides = asJson(shape.json[key]) ?? const {};
              return {
                typeKey: 'simple',
                key: {
                  ...sides,
                  '${letter}3': sides['${letter}1'],
                  '${letter}4': sides['${letter}2'],
                },
              };
            })
          : _set(label, {typeKey: 'multiple'}),
    );
    return [
      each
          ? _triple(
              side(labels.sides[0], 'top', [1]),
              side(labels.sides[1], 'right', [2]),
              toggle,
            )
          : _triple(
              side(labels.vertical, 'top-bottom', [1, 3]),
              side(labels.horizontal, 'left-right', [2, 4]),
              toggle,
            ),
      if (each)
        _triple(
          side(labels.sides[2], 'bottom', [3]),
          side(labels.sides[3], 'left', [4]),
        ),
    ];
  }

  Widget _side(
    String title,
    String label,
    String icon,
    String key,
    List<String> parts, {
    double min = 0,
    bool enabled = true,
  }) => PpNumberField(
    label: label,
    icon: icon,
    min: min,
    enabled: enabled,
    // Two sides in one field can be different too.
    value:
        {
              for (final part in parts) _shared(key, part: part, fallback: 0),
            }.singleOrNull
            as double?,
    tokens: _tokens({...parts}),
    onChanged: (value, {required continuous}) => _setParts(title, key, {
      for (final part in parts) part: value,
    }, mergeKey: continuous ? '$key/${parts.first}' : null),
  );

  /// Two fields and room for a button to their right.
  static Widget _triple(Widget left, Widget right, [Widget? button]) => Row(
    spacing: Sp.xs,
    children: [
      Expanded(child: left),
      Expanded(child: right),
      button ?? const SizedBox(width: kControlHeight),
    ],
  );
}
