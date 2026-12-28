import 'dart:async';

import 'package:flutter/widgets.dart';

import '../editor/editor_controller.dart';
import '../editor/sync.dart';
import '../format/json_utils.dart';
import '../l10n/l10n.dart';
import '../model/guide.dart';
import '../model/shape.dart';
import 'canvas_menu.dart';
import 'color_row.dart';
import 'controls.dart';
import 'dialogs.dart';
import 'theme.dart';

/// Section “Guides” of a board: squares, columns and rows.
class GuidesSection extends StatefulWidget {
  const GuidesSection({
    super.key,
    required this.controller,
    required this.board,
  });

  final EditorController controller;
  final Shape board;

  @override
  State<GuidesSection> createState() => _GuidesSectionState();
}

class _GuidesSectionState extends State<GuidesSection> {
  /// Row whose further settings are open.
  int? _open;

  EditorController get _controller => widget.controller;

  @override
  void didUpdateWidget(GuidesSection oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.board.id != widget.board.id) _open = null;
  }

  void _set(List<BoardGrid> grids, {String? mergeKey}) =>
      _controller.updateSelected(
        tr('Guides'),
        (shape) => shape.patched({
          'grids': [for (final grid in grids) grid.json],
        }, touch: syncGroups['grids']),
        mergeKey: mergeKey,
      );

  @override
  Widget build(BuildContext context) {
    final grids = BoardGrid.of(widget.board);
    return PpSection(
      title: tr('Guides'),
      trailing: PpIconButton(
        icon: 'add',
        label: tr('Add guide'),
        onTap: () => _set([
          ...grids,
          BoardGrid({
            'type': BoardGridType.square.name,
            'params': BoardGrid.defaultsFor(
              _controller.page!,
              BoardGridType.square,
            ),
            'display': true,
          }),
        ]),
      ),
      children: [
        for (final (index, grid) in grids.indexed) ...[
          _row(grids, index, grid),
          if (_open == index && grid.isVisible)
            ..._details(
              grid,
              (next, {mergeKey}) =>
                  _set([...grids]..[index] = next, mergeKey: mergeKey),
              index,
            ),
        ],
      ],
    );
  }

  Widget _row(List<BoardGrid> grids, int index, BoardGrid grid) {
    final board = widget.board.selrect;
    final square = grid.type == BoardGridType.square;
    final length = grid.type == BoardGridType.row ? board.height : board.width;
    void put(BoardGrid next, {String? mergeKey}) =>
        _set([...grids]..[index] = next, mergeKey: mergeKey);
    return Row(
      spacing: Sp.xs,
      children: [
        PpIconButton(
          icon: 'menu',
          label: tr('More settings'),
          active: _open == index && grid.isVisible,
          onTap: grid.isVisible
              ? () => setState(() => _open = _open == index ? null : index)
              : null,
        ),
        Expanded(
          child: PpSelect(
            label: tr('Type'),
            value: grid.type.label,
            enabled: grid.isVisible,
            options: () => [
              for (final type in BoardGridType.values)
                PpOption(type.name, type.label),
            ],
            onSelected: (option) => put(
              grid.patched({
                'type': option.id,
                'params': BoardGrid.defaultsFor(
                  _controller.page!,
                  BoardGridType.values.byName(option.id),
                ),
              }),
            ),
          ),
        ),
        SizedBox(
          width: 60,
          child: PpNumberField(
            label: square ? tr('Size') : tr('Count'),
            icon: null,
            text: square ? 'px' : '#',
            value: grid.size,
            empty: tr('Auto'),
            min: square ? 0.01 : 1,
            enabled: grid.isVisible,
            onChanged: (value, {required continuous}) => put(
              grid.withParams({'size': value}),
              mergeKey: continuous ? 'guide-size/$index' : null,
            ),
            // Without a number, it results from the width, as many as fit.
            onCleared: square
                ? null
                : () => put(
                    grid.withParams({
                      'size': null,
                      'itemLength': grid.defaultItemLength(length),
                    }),
                  ),
          ),
        ),
        PpIconButton(
          icon: grid.isVisible ? 'shown' : 'hide',
          label: tr('Toggle guide'),
          onTap: () => put(grid.patched({'display': !grid.isVisible})),
        ),
        PpIconButton(
          icon: 'remove',
          label: tr('Remove guide'),
          onTap: () {
            setState(() => _open = null);
            _set([...grids]..removeAt(index));
          },
        ),
      ],
    );
  }

  List<Widget> _details(
    BoardGrid grid,
    void Function(BoardGrid grid, {String? mergeKey}) put,
    int index,
  ) {
    final color = PpColorRow(
      color: parseHexColor(grid.hex),
      hex: grid.hex,
      opacity: grid.opacity * 100,
      palette: () => _controller.palette,
      onColor: (hex, {gesture}) => put(
        grid.withParams({
          'color': {'color': hex, 'opacity': grid.opacity},
        }),
        mergeKey: gesture,
      ),
      onOpacity: (value, {required continuous}) => put(
        grid.withParams({
          'color': {'color': grid.hex, 'opacity': value / 100},
        }),
        mergeKey: continuous ? 'guide-opacity/$index' : null,
      ),
    );
    final defaults = Builder(
      builder: (context) => PpIconButton(
        icon: 'menu',
        label: tr('Default values'),
        onTap: () => _openDefaults(context, grid, put),
      ),
    );
    if (grid.type == BoardGridType.square) {
      return [
        Row(
          spacing: Sp.xs,
          children: [
            Expanded(child: color),
            defaults,
          ],
        ),
      ];
    }

    final row = grid.type == BoardGridType.row;
    final alignments = {
      'stretch': tr('Stretch'),
      'left': row ? tr('Top') : tr('Left'),
      'center': tr('Center'),
      'right': row ? tr('Bottom') : tr('Right'),
    };
    PpNumberField field(
      String label,
      String icon,
      String key,
      double? value, {
      required String empty,
      required double? cleared,
    }) => PpNumberField(
      label: label,
      icon: icon,
      value: value,
      empty: empty,
      onChanged: (value, {required continuous}) => put(
        // Without a fixed width and without a number there would be nothing to
        // distribute.
        grid.withParams({
          key: key == 'itemLength' && value == 0 ? null : value,
          if (key == 'itemLength' && value == 0 && grid.size == null)
            'size': 12,
        }),
        mergeKey: continuous ? 'guide-$key/$index' : null,
      ),
      onCleared: () => put(
        grid.withParams({
          key: cleared,
          if (key == 'itemLength' && grid.size == null) 'size': 12,
        }),
      ),
    );
    return [
      PpSelect(
        label: tr('Alignment'),
        value: alignments[grid.alignment] ?? tr('Stretch'),
        selected: grid.alignment,
        options: () => [
          for (final MapEntry(:key, :value) in alignments.entries)
            PpOption(key, value),
        ],
        onSelected: (option) => put(grid.withParams({'type': option.id})),
      ),
      color,
      Row(
        spacing: Sp.xs,
        children: [
          Expanded(
            child: field(
              row ? tr('Height') : tr('Width'),
              row ? 'character-h' : 'character-w',
              'itemLength',
              grid.itemLength,
              empty: tr('Auto'),
              cleared: null,
            ),
          ),
          Expanded(
            child: field(
              tr('Gutter'),
              row ? 'gap-vertical' : 'gap-horizontal',
              'gutter',
              grid.gutter,
              empty: '0',
              cleared: 0,
            ),
          ),
          Expanded(
            child: field(
              trIn('guides', 'Margin'),
              row ? 'margin-top-bottom' : 'margin-left-right',
              'margin',
              grid.margin,
              empty: '0',
              cleared: 0,
            ),
          ),
          defaults,
        ],
      ),
    ];
  }

  void _openDefaults(
    BuildContext anchor,
    BoardGrid grid,
    void Function(BoardGrid grid) put,
  ) {
    final box = anchor.findRenderObject()! as RenderBox;
    final page = _controller.page!;
    final defaults = BoardGrid.defaultsFor(page, grid.type);
    final same = sameJson(defaults, grid.params);
    unawaited(
      showPpMenu(context, box.localToGlobal(Offset(0, box.size.height)), [
        MenuEntry(
          tr('Use default'),
          () => put(grid.patched({'params': defaults})),
          enabled: !same,
        ),
        MenuEntry(
          tr('Set as default'),
          () => _controller.guides.setDefault(grid),
          enabled: !same,
        ),
      ]),
    );
  }
}
