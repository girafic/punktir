import 'dart:math' as math;

import 'package:flutter/widgets.dart';

import '../editor/components.dart';
import '../editor/editor_controller.dart';
import '../l10n/l10n.dart';
import '../model/library.dart';
import '../render/canvas_renderer.dart';
import 'component_preview.dart';
import 'component_section.dart';
import 'controls.dart';
import 'theme.dart';

typedef _Entry = ({LibraryItem item, int variants});

/// Design tab while swapping: from one of the libraries, one can choose which
/// component takes the place of the selected copies. It starts in the folder of
/// the current one.
class ComponentSwapPanel extends StatefulWidget {
  const ComponentSwapPanel({
    super.key,
    required this.controller,
    required this.renderer,
    required this.onDone,
    required this.onNotice,
  });

  final EditorController controller;
  final CanvasRenderer renderer;

  /// Back to the other settings.
  final VoidCallback onDone;
  final ValueChanged<String> onNotice;

  @override
  State<ComponentSwapPanel> createState() => _ComponentSwapPanelState();
}

class _ComponentSwapPanelState extends State<ComponentSwapPanel> {
  /// A tile is at least this wide.
  static const double _tile = 96;

  late final ComponentPreviews _previews = ComponentPreviews(
    widget.controller,
    widget.renderer,
  );

  late String _fileId;
  String _path = '';
  String _query = '';
  bool _asTiles = false;

  @override
  void initState() {
    super.initState();
    final swaps = widget.controller.swaps;
    final open = widget.controller.page!.fileId;
    final items = [for (final copy in swaps.copies) ?swaps.componentOf(copy)];
    final files = {
      for (final copy in swaps.copies) '${copy.json['componentFile']}',
    };
    _fileId = open;
    if (files.length == 1) {
      if (swaps.libraries.any((l) => l.id == files.single)) {
        _fileId = files.single;
      }
      _path = _common([
        for (final item in items) _parts(item.path),
      ]).join(' / ');
    }
  }

  static List<String> _parts(String path) => [
    for (final part in path.split('/'))
      if (part.trim().isNotEmpty) part.trim(),
  ];

  /// Folder that contains all [paths].
  static List<String> _common(List<List<String>> paths) {
    if (paths.isEmpty) return const [];
    var length = paths.map((p) => p.length).reduce(math.min);
    for (var i = 0; i < length; i++) {
      if (paths.any((p) => p[i] != paths.first[i])) length = i;
    }
    return paths.first.sublist(0, length);
  }

  void _pick(LibraryItem item) {
    final notice = widget.controller.swaps.swapTo(item);
    if (notice != null) widget.onNotice(notice);
    widget.onDone();
  }

  @override
  Widget build(BuildContext context) {
    final controller = widget.controller;
    final all = controller.variants.componentsIn(_fileId);
    final query = _query.trim().toLowerCase();
    final items = [
      for (final entry in all)
        if (query.isEmpty
            ? _parts(entry.item.path).join(' / ') == _path
            : entry.item.fullName.toLowerCase().contains(query))
          entry,
    ];
    final prefix = _path.isEmpty ? '' : '$_path / ';
    final groups = {
      if (query.isEmpty)
        for (final entry in all)
          if (_parts(entry.item.path).join(' / ') case final own
              when own != _path && own.startsWith(prefix))
            own.substring(prefix.length).split(' / ').first,
    }.toList()..sort();

    return LayoutBuilder(
      builder: (context, constraints) {
        final width = constraints.maxWidth - PpSection.padding.horizontal;
        final columns = math.max(
          1,
          ((width + Sp.xs) / (_tile + Sp.xs)).floor(),
        );
        final tiles = (items.length / columns).ceil();
        // Folders and components are mixed in the list, sorted by name.
        final rows = <Object>[...groups, if (!_asTiles) ...items];
        if (!_asTiles) {
          String nameOf(Object row) => switch (row) {
            final String name => name,
            final _Entry entry =>
              query.isEmpty ? entry.item.name : entry.item.fullName,
            _ => '',
          }.toLowerCase();
          rows.sort((a, b) => nameOf(a).compareTo(nameOf(b)));
        }
        final count = rows.length + (_asTiles ? tiles : 0);
        return ListView.builder(
          padding: PpSection.padding.copyWith(top: Sp.s, bottom: Sp.xl),
          itemCount: 1 + math.max(1, count),
          itemBuilder: (context, index) {
            if (index == 0) return _head(context, query.isNotEmpty);
            if (count == 0) return _empty(context, query.isNotEmpty);
            final at = index - 1;
            if (at >= rows.length) {
              final from = (at - rows.length) * columns;
              return _tilesOf(
                items.sublist(from, math.min(from + columns, items.length)),
                columns,
              );
            }
            return switch (rows[at]) {
              final String name => _group(context, name),
              final _Entry entry => _item(
                context,
                entry,
                query.isEmpty ? entry.item.name : _dotted(entry.item.fullName),
              ),
              _ => const SizedBox.shrink(),
            };
          },
        );
      },
    );
  }

  Widget _head(BuildContext context, bool searching) {
    final theme = PpTheme.of(context);
    final muted = theme.type.bodySmallMuted;
    final libraries = widget.controller.swaps.libraries;
    final own = _fileId == widget.controller.page!.fileId;
    final name =
        libraries.where((l) => l.id == _fileId).firstOrNull?.name ?? '';
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        _back(context, PpHeadline.new, tr('Component'), widget.onDone),
        const SizedBox(height: Sp.xs),
        ComponentPill(controller: widget.controller, onNotice: widget.onNotice),
        const SizedBox(height: Sp.m),
        PpSectionTitle(title: tr('Swap component')),
        PpTextField(
          value: _query,
          hint: tr('Search {0}', [name]),
          leading: const SizedBox.square(
            dimension: 28,
            child: Center(child: PpIcon.small('search')),
          ),
          onChanged: (text) => setState(() => _query = text),
          onSubmitted: (text) => setState(() => _query = text),
        ),
        const SizedBox(height: Sp.xs),
        PpSelect(
          label: tr('Library'),
          value: name,
          selected: _fileId,
          options: () => [for (final l in libraries) PpOption(l.id, l.name)],
          onSelected: (option) => setState(() {
            _fileId = option.id;
            _path = '';
          }),
        ),
        const SizedBox(height: Sp.l),
        Row(
          children: [
            Expanded(
              child: Padding(
                padding: const EdgeInsets.only(left: Sp.xxs),
                child: Text(
                  own ? tr('LOCAL LIBRARY').toUpperCase() : name,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: muted,
                ),
              ),
            ),
            PpIconChoice(
              options: [
                ('list', 'view-as-list', tr('List view')),
                ('grid', 'flex-grid', tr('Grid view')),
              ],
              value: _asTiles ? 'grid' : 'list',
              onChanged: (value) => setState(() => _asTiles = value == 'grid'),
            ),
          ],
        ),
        const SizedBox(height: Sp.xs),
        if (!searching && _path.isNotEmpty)
          _back(
            context,
            (text, {key, color}) => Text(
              text,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: muted.copyWith(color: color),
            ),
            _dotted(_path),
            () => setState(() {
              final parts = _parts(_path);
              _path = parts.take(parts.length - 1).join(' / ');
            }),
          ),
      ],
    );
  }

  /// Penpot separates folders with dots when showing them.
  static String _dotted(String path) => _parts(path).join(' • ');

  Widget _back(
    BuildContext context,
    Widget Function(String text, {Key? key, Color? color}) label,
    String text,
    VoidCallback onTap,
  ) => Semantics(
    button: true,
    child: Hover(
      builder: (context, hovered) {
        final tint = hovered
            ? PpTheme.of(context).colors.foregroundPrimary
            : null;
        return GestureDetector(
          behavior: HitTestBehavior.opaque,
          onTap: onTap,
          child: SizedBox(
            height: kControlHeight,
            child: Row(
              spacing: Sp.xs,
              children: [
                PpIcon.small('arrow-left', color: tint),
                Expanded(child: label(text, color: tint)),
              ],
            ),
          ),
        );
      },
    ),
  );

  Widget _empty(BuildContext context, bool searching) => Padding(
    padding: const EdgeInsets.symmetric(horizontal: Sp.s),
    child: Text(
      searching
          ? tr('No assets found')
          : tr('There are no assets in this library yet'),
      style: PpTheme.of(context).type.bodySmallMuted,
    ),
  );

  Widget _group(BuildContext context, String name) => Semantics(
    button: true,
    child: Hover(
      builder: (context, hovered) {
        final theme = PpTheme.of(context);
        return GestureDetector(
          behavior: HitTestBehavior.opaque,
          onTap: () => setState(
            () => _path = joinComponentName((path: _path, name: name)),
          ),
          child: SizedBox(
            height: kControlHeight + Sp.xs,
            child: Row(
              children: [
                Expanded(
                  child: Text(
                    name,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: theme.type.bodySmall,
                  ),
                ),
                PpIcon.small(
                  'arrow-right',
                  color: hovered ? theme.colors.foregroundPrimary : null,
                ),
              ],
            ),
          ),
        );
      },
    ),
  );

  /// Whether all selected copies already belong to [item].
  bool _isCurrent(LibraryItem item) => widget.controller.swaps.copies.every(
    (copy) => copy.json['componentId'] == item.id,
  );

  Widget _item(BuildContext context, _Entry entry, String name) {
    final (:item, :variants) = entry;
    final colors = PpTheme.of(context).colors;
    final loops = widget.controller.swaps.loops(item);
    return Padding(
      padding: const EdgeInsets.only(bottom: Sp.xs),
      child: _Choice(
        label: name,
        onTap: loops ? null : () => _pick(item),
        builder: (context, hovered) => Container(
          height: 44,
          padding: const EdgeInsets.fromLTRB(1, 1, Sp.m, 1),
          decoration: BoxDecoration(
            color: hovered && !loops
                ? colors.backgroundQuaternary
                : colors.backgroundTertiary,
            borderRadius: BorderRadius.circular(8),
            border: Border.all(
              color: _isCurrent(item)
                  ? colors.accentPrimary
                  : const Color(0x00000000),
            ),
          ),
          child: Row(
            spacing: Sp.s,
            children: [
              ComponentPreview(item, previews: _previews, size: 40, radius: 6),
              Expanded(
                child: Text(
                  name,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: PpTheme.of(context).type.bodySmall.copyWith(
                    color: loops ? colors.foregroundSecondary : null,
                  ),
                ),
              ),
              if (variants > 0) _variantIcon(colors),
            ],
          ),
        ),
      ),
    );
  }

  static Widget _variantIcon(PpColors colors) =>
      PpIcon.small('variant', color: colors.accentSecondary);

  Widget _tilesOf(List<_Entry> entries, int columns) => Padding(
    padding: const EdgeInsets.only(bottom: Sp.xs),
    child: Row(
      spacing: Sp.xs,
      children: [
        for (final entry in entries) Expanded(child: _tileFor(entry)),
        for (var i = entries.length; i < columns; i++) const Spacer(),
      ],
    ),
  );

  /// Tile whose name only appears under the mouse.
  Widget _tileFor(_Entry entry) {
    final (:item, :variants) = entry;
    final colors = PpTheme.of(context).colors;
    final loops = widget.controller.swaps.loops(item);
    return _Choice(
      label: item.fullName,
      onTap: loops ? null : () => _pick(item),
      builder: (context, hovered) => Container(
        foregroundDecoration: BoxDecoration(
          color: loops ? colors.canvas.withValues(alpha: 0.6) : null,
          borderRadius: BorderRadius.circular(8),
          border: _isCurrent(item)
              ? Border.all(color: colors.accentPrimary, width: 2)
              : null,
        ),
        child: Stack(
          children: [
            LayoutBuilder(
              builder: (context, box) => ComponentPreview(
                item,
                previews: _previews,
                size: box.maxWidth,
                radius: 8,
              ),
            ),
            if (hovered)
              Positioned(
                left: Sp.xs,
                right: Sp.xs,
                bottom: Sp.xs,
                child: Container(
                  height: Sp.xxl,
                  padding: const EdgeInsets.all(Sp.xs),
                  decoration: BoxDecoration(
                    color: colors.backgroundPrimary,
                    borderRadius: BorderRadius.circular(4),
                  ),
                  child: Text(
                    item.name,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: PpTheme.of(context).type.bodySmall,
                  ),
                ),
              ),
            if (variants > 0)
              Positioned(
                top: Sp.xxs,
                right: Sp.xxs,
                child: Container(
                  width: Sp.xxl,
                  height: Sp.xxl,
                  alignment: Alignment.center,
                  decoration: BoxDecoration(
                    color: colors.backgroundTertiary,
                    borderRadius: BorderRadius.circular(8),
                  ),
                  child: _variantIcon(colors),
                ),
              ),
          ],
        ),
      ),
    );
  }
}

/// Entry that can be tapped, unless [onTap] is missing.
class _Choice extends StatelessWidget {
  const _Choice({
    required this.label,
    required this.onTap,
    required this.builder,
  });

  final String label;
  final VoidCallback? onTap;
  final Widget Function(BuildContext context, bool hovered) builder;

  @override
  Widget build(BuildContext context) => Semantics(
    button: true,
    enabled: onTap != null,
    label: label,
    child: Hover(
      cursor: onTap == null
          ? SystemMouseCursors.basic
          : SystemMouseCursors.click,
      builder: (context, hovered) => GestureDetector(
        behavior: HitTestBehavior.opaque,
        onTap: onTap,
        child: builder(context, hovered),
      ),
    ),
  );
}
