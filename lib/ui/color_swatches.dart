import 'package:flutter/widgets.dart';

import '../editor/palette.dart';
import '../format/json_utils.dart';
import '../l10n/l10n.dart';
import '../model/library.dart';
import 'color_row.dart';
import 'color_sliders.dart';
import 'controls.dart';
import 'recent_colors.dart';
import 'theme.dart';
import 'tooltip.dart';

/// A color below the color picker. [item] is missing for recently used ones.
typedef ShelvedColor = ({
  String? hex,
  double opacity,
  Json? gradient,
  LibraryItem? item,
  String? fileId,
});

/// Recently used colors and libraries below the color picker,
/// `colorpicker/libraries.cljs` in Penpot.
class ColorSwatches extends StatefulWidget {
  const ColorSwatches({
    super.key,
    required this.palette,
    required this.gradients,
    required this.onPicked,
    required this.onAdd,
  });

  final ColorPalette palette;

  /// Offer gradients too.
  final bool gradients;
  final ValueChanged<ShelvedColor> onPicked;

  /// Adds the current color to the library.
  final LibraryItem Function()? onAdd;

  @override
  State<ColorSwatches> createState() => _ColorSwatchesState();
}

class _ColorSwatchesState extends State<ColorSwatches> {
  static const String _recent = 'recent';
  static const String _file = 'file';
  static const String _page = 'page';

  /// Choice and view apply until the app closes.
  static String _source = _recent;
  static bool _asList = false;

  static const int _columns = 8;

  /// Just added. [ColorPalette] is the state when opening.
  final List<LibraryItem> _added = [];
  final Set<String> _closed = {};

  List<(String, String)> get _sources => [
    (_recent, tr('Recent colors')),
    (_file, tr('File library')),
    (_page, tr('Colors on this page')),
    for (final shelf in widget.palette.linked) (shelf.fileId, shelf.name),
  ];

  String get _shown =>
      _sources.any((source) => source.$1 == _source) ? _source : _recent;

  static ShelvedColor _plain(String hex) =>
      (hex: hex, opacity: 1, gradient: null, item: null, fileId: null);

  List<ShelvedColor> _shelf(List<LibraryItem> items, String fileId) => [
    for (final item in items)
      if (asJson(item.json['gradient']) case final gradient
          when item.json['color'] is String ||
              (widget.gradients && gradient != null))
        (
          hex: item.json['color'] as String?,
          opacity: doubleOr(item.json['opacity'], 1),
          gradient: gradient,
          item: item,
          fileId: fileId,
        ),
  ];

  List<ShelvedColor> get _colors {
    final palette = widget.palette;
    return switch (_shown) {
      _recent => [for (final hex in RecentColors.instance.value) _plain(hex)],
      _page => [for (final hex in palette.used) _plain(hex)],
      _file => _shelf([..._added, ...palette.library], palette.fileId),
      final id => _shelf(
        palette.linked.firstWhere((shelf) => shelf.fileId == id).colors,
        id,
      ),
    };
  }

  @override
  Widget build(BuildContext context) {
    final sources = _sources;
    final shown = _shown;
    final colors = _colors;
    final add = widget.onAdd;
    return Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        const SizedBox(height: Sp.s),
        Row(
          children: [
            Expanded(
              child: PpSelect(
                label: tr('Color source'),
                value: sources.firstWhere((source) => source.$1 == shown).$2,
                selected: shown,
                options: () => [
                  for (final (id, name) in sources) PpOption(id, name),
                ],
                onSelected: (option) => setState(() {
                  _source = option.id;
                  _closed.clear();
                }),
              ),
            ),
            const SizedBox(width: Sp.xs),
            PpIconButton(
              icon: _asList ? 'view-as-icons' : 'view-as-list',
              label: _asList ? tr('Grid view') : tr('List view'),
              onTap: () => setState(() => _asList = !_asList),
            ),
            if (shown == _file && add != null)
              PpIconButton(
                icon: 'add',
                label: tr('Add color to library'),
                onTap: () {
                  final item = add();
                  setState(() => _added.add(item));
                },
              ),
          ],
        ),
        const SizedBox(height: Sp.s),
        if (colors.isEmpty)
          _empty(context)
        else
          Flexible(
            child: ConstrainedBox(
              constraints: const BoxConstraints(maxHeight: 168),
              child: _asList
                  ? ListView(
                      shrinkWrap: true,
                      padding: EdgeInsets.zero,
                      children: _rows(context, colors),
                    )
                  : GridView.count(
                      shrinkWrap: true,
                      padding: EdgeInsets.zero,
                      crossAxisCount: _columns,
                      mainAxisSpacing: Sp.xs,
                      crossAxisSpacing: Sp.xs,
                      children: [for (final color in colors) _tile(color)],
                    ),
            ),
          ),
      ],
    );
  }

  Widget _empty(BuildContext context) {
    final theme = PpTheme.of(context);
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: Sp.l),
      child: Column(
        spacing: Sp.s,
        children: [
          PpIcon('swatches', color: theme.colors.foregroundSecondary),
          Text(
            switch (_shown) {
              _recent => tr('There are no recent colors yet'),
              _page => tr('There are no colors on this page yet'),
              _ => tr('There are no colors in the library yet'),
            },
            textAlign: TextAlign.center,
            style: theme.type.bodySmallMuted,
          ),
        ],
      ),
    );
  }

  static String _nameOf(ShelvedColor color) =>
      color.item?.name ?? color.hex ?? '';

  Widget _swatch(ShelvedColor color) => PpSwatch(
    hex: color.hex,
    opacity: color.opacity,
    gradient: gradientSwatch(color.gradient),
  );

  Widget _tile(ShelvedColor color) => PpTooltip(
    message: _nameOf(color),
    child: Semantics(
      button: true,
      label: _nameOf(color),
      child: MouseRegion(
        cursor: SystemMouseCursors.click,
        child: GestureDetector(
          behavior: HitTestBehavior.opaque,
          onTap: () => widget.onPicked(color),
          child: Center(child: _swatch(color)),
        ),
      ),
    ),
  );

  /// With headings for the folders, which can be collapsed.
  List<Widget> _rows(BuildContext context, List<ShelvedColor> colors) {
    final folders = <String, List<ShelvedColor>>{};
    for (final color in colors) {
      (folders[color.item?.path ?? ''] ??= []).add(color);
    }
    return [
      // What is in no folder comes first.
      for (final path in folders.keys.toList()..sort()) ...[
        if (path.isNotEmpty) _folder(context, path),
        if (!_closed.contains(path))
          for (final color in folders[path]!) _row(context, color),
      ],
    ];
  }

  Widget _folder(BuildContext context, String path) {
    final theme = PpTheme.of(context);
    final closed = _closed.contains(path);
    return Semantics(
      button: true,
      expanded: !closed,
      child: GestureDetector(
        behavior: HitTestBehavior.opaque,
        onTap: () =>
            setState(() => closed ? _closed.remove(path) : _closed.add(path)),
        child: SizedBox(
          height: kControlHeight,
          child: Row(
            spacing: Sp.xs,
            children: [
              PpIcon.small(closed ? 'arrow-right' : 'arrow-down'),
              Expanded(
                child: Text(
                  path,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: theme.type.bodySmallMuted,
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _row(BuildContext context, ShelvedColor color) {
    final theme = PpTheme.of(context);
    final extra = color.gradient != null
        ? color.gradient!['type'] == 'radial'
              ? ' (radial)'
              : ' (linear)'
        : color.opacity < 1
        ? ' (${(color.opacity * 100).round()} %)'
        : '';
    return Semantics(
      button: true,
      child: Hover(
        builder: (context, hovered) => GestureDetector(
          behavior: HitTestBehavior.opaque,
          onTap: () => widget.onPicked(color),
          child: Container(
            height: kControlHeight,
            padding: const EdgeInsets.symmetric(horizontal: Sp.xs),
            decoration: BoxDecoration(
              color: hovered ? theme.colors.backgroundQuaternary : null,
              borderRadius: BorderRadius.circular(8),
            ),
            child: Row(
              spacing: Sp.xs,
              children: [
                _swatch(color),
                Expanded(
                  child: Text.rich(
                    TextSpan(
                      text: _nameOf(color),
                      children: [
                        TextSpan(text: extra, style: theme.type.bodySmallMuted),
                      ],
                    ),
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: theme.type.bodySmall,
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}
