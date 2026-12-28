import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/gestures.dart';
import 'package:flutter/widgets.dart';

import '../editor/editor_controller.dart';
import '../editor/fonts.dart';
import '../format/json_utils.dart';
import '../l10n/l10n.dart';
import '../model/library.dart';
import '../model/paint_source.dart';
import '../platform/held_keys.dart';
import '../render/font_requests.dart';
import 'canvas_menu.dart';
import 'controls.dart';
import 'dialogs.dart';
import 'inspect_panel.dart';
import 'recent_colors.dart';
import 'theme.dart';
import 'tooltip.dart';

/// What is in the panel at the bottom edge.
enum PaletteKind { colors, typographies }

enum _Source {
  recent('Recent colors'),
  library('File library'),
  page('Colors on this page');

  const _Source(this._label);

  final String _label;
  String get label => tr(_label);
}

typedef _Swatch = ({
  String name,
  PaintSource paint,
  String? hex,
  LibraryItem? item,
});

/// Color and typography palette below the canvas, `workspace/palette.cljs` in
/// Penpot. A click applies the entry to the selection, with Alt or after a long
/// press as a stroke.
class PaletteBar extends StatefulWidget {
  const PaletteBar({
    super.key,
    required this.controller,
    required this.kind,
    required this.collapsed,
    required this.onKind,
    required this.onCollapse,
    required this.onNotice,
  });

  final EditorController controller;

  /// Open palette, `null` only shows the buttons.
  final PaletteKind? kind;

  /// Only the handle at the edge is visible.
  final bool collapsed;
  final ValueChanged<PaletteKind?> onKind;
  final VoidCallback onCollapse;
  final ValueChanged<String> onNotice;

  static const double height = 72;

  /// Width of the buttons as long as no palette is open.
  static const double closedWidth = 88;

  @override
  State<PaletteBar> createState() => _PaletteBarState();
}

class _PaletteBarState extends State<PaletteBar> {
  static const double _minHeight = 54;
  static const double _maxHeight = 80;

  double _height = PaletteBar.height;
  _Source? _chosen;
  bool _searching = false;
  String _query = '';
  final ScrollController _scroll = ScrollController();

  EditorController get _controller => widget.controller;

  @override
  void dispose() {
    _scroll.dispose();
    super.dispose();
  }

  _Source get _source =>
      _chosen ??
      (_controller.library.colors.isNotEmpty ? _Source.library : _Source.page);

  List<_Swatch> _swatches(_Source source) => switch (source) {
    _Source.recent => [
      for (final hex in RecentColors.instance.value) _plain(hex),
    ],
    _Source.page => [for (final hex in _controller.palette.used) _plain(hex)],
    _Source.library => [
      for (final item in _controller.library.colors)
        if (_paintOf(item) case final paint?)
          (
            name: item.name,
            paint: paint,
            hex: item.json['color'] as String?,
            item: item,
          ),
    ],
  };

  static _Swatch _plain(String hex) => (
    name: hex,
    paint: PaintSource(color: parseHexColor(hex)),
    hex: hex,
    item: null,
  );

  static PaintSource? _paintOf(LibraryItem item) {
    final opacity = doubleOr(item.json['opacity'], 1);
    final gradient = GradientSpec.parse(item.json['gradient'], opacity);
    if (gradient != null) return PaintSource(gradient: gradient);
    final color = parseHexColor(item.json['color'], opacity);
    return color == null ? null : PaintSource(color: color);
  }

  void _apply(_Swatch swatch, {required bool asStroke}) {
    final notice = _controller.applyPaletteColor(
      hex: swatch.hex,
      item: swatch.item,
      asStroke: asStroke,
    );
    if (notice != null) return widget.onNotice(notice);
    if (swatch.hex case final hex?) RecentColors.instance.add(hex);
  }

  void _applyTypography(LibraryItem item) {
    final notice = _controller.applyTypography(item);
    if (notice != null) widget.onNotice(notice);
  }

  void _openMenu(BuildContext anchor) {
    final box = anchor.findRenderObject()! as RenderBox;
    unawaited(
      showPpMenu(context, box.localToGlobal(Offset.zero), [
        for (final source in _Source.values.reversed)
          MenuEntry(
            '${source.label} (${_swatches(source).length})',
            () => setState(() {
              _chosen = source;
              _query = '';
              if (_scroll.hasClients) _scroll.jumpTo(0);
            }),
            checked: source == _source,
          ),
      ]),
    );
  }

  /// The mouse wheel goes up and down, the palette goes sideways.
  void _onSignal(PointerSignalEvent event) {
    if (event is! PointerScrollEvent || !_scroll.hasClients) return;
    GestureBinding.instance.pointerSignalResolver.register(
      event,
      (_) => _moveBy(event.scrollDelta.dy + event.scrollDelta.dx),
    );
  }

  void _moveBy(double delta, {bool animated = false}) {
    if (!_scroll.hasClients) return;
    final position = _scroll.position;
    final to = (position.pixels + delta).clamp(0.0, position.maxScrollExtent);
    if (animated) {
      unawaited(
        _scroll.animateTo(
          to,
          duration: const Duration(milliseconds: 200),
          curve: Curves.easeOut,
        ),
      );
    } else {
      _scroll.jumpTo(to);
    }
  }

  @override
  Widget build(BuildContext context) {
    final colors = PpTheme.of(context).colors;
    final kind = widget.kind;
    if (widget.collapsed) {
      return _frame(
        colors,
        width: 22,
        radius: const BorderRadius.horizontal(right: Radius.circular(8)),
        child: _handle(colors, tr('Show palettes')),
      );
    }
    final stacked = _height > 72;
    final buttons = [
      for (final (value, icon, label) in [
        (PaletteKind.colors, 'drop', tr('Color palette')),
        (PaletteKind.typographies, 'text-palette', tr('Typographies')),
      ])
        PpIconButton(
          icon: icon,
          label: label,
          active: kind == value,
          small: true,
          onTap: () => widget.onKind(kind == value ? null : value),
        ),
    ];
    final body = Row(
      mainAxisSize: kind == null ? MainAxisSize.min : MainAxisSize.max,
      children: [
        const SizedBox(width: Sp.s),
        if (stacked)
          Column(mainAxisAlignment: MainAxisAlignment.center, children: buttons)
        else
          ...buttons,
        if (kind == null)
          SizedBox(width: 12, child: _handle(colors, tr('Hide palettes')))
        else ...[
          if (kind == PaletteKind.colors)
            Builder(
              builder: (anchor) => PpIconButton(
                icon: 'menu',
                label: tr('Palette options'),
                small: true,
                onTap: () => _openMenu(anchor),
              ),
            ),
          Expanded(
            child: Listener(
              onPointerSignal: _onSignal,
              child: kind == PaletteKind.colors
                  ? ListenableBuilder(
                      listenable: RecentColors.instance,
                      builder: (context, _) => _colorList(context),
                    )
                  : _typographyList(context),
            ),
          ),
          const SizedBox(width: Sp.xs),
        ],
      ],
    );
    return _frame(
      colors,
      width: kind == null ? null : double.infinity,
      radius: BorderRadius.circular(8),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          MouseRegion(
            cursor: SystemMouseCursors.resizeUpDown,
            child: GestureDetector(
              behavior: HitTestBehavior.opaque,
              onVerticalDragUpdate: (details) => setState(
                () => _height = (_height - details.delta.dy).clamp(
                  _minHeight,
                  _maxHeight,
                ),
              ),
              child: SizedBox(
                height: Sp.s,
                width: kind == null ? 84 : double.infinity,
              ),
            ),
          ),
          Expanded(child: body),
          const SizedBox(height: 4),
        ],
      ),
    );
  }

  Widget _frame(
    PpColors colors, {
    required double? width,
    required BorderRadius radius,
    required Widget child,
  }) => Container(
    width: width,
    height: _height,
    decoration: BoxDecoration(
      color: colors.backgroundPrimary,
      borderRadius: radius,
      border: Border.all(color: colors.backgroundQuaternary, width: 2),
    ),
    child: child,
  );

  Widget _handle(PpColors colors, String label) => PpTooltip(
    message: label,
    child: Semantics(
      button: true,
      label: label,
      child: MouseRegion(
        cursor: SystemMouseCursors.click,
        child: GestureDetector(
          behavior: HitTestBehavior.opaque,
          onTap: widget.onCollapse,
          child: Center(
            child: Container(
              width: 4,
              height: 40,
              decoration: BoxDecoration(
                color: colors.backgroundQuaternary,
                borderRadius: BorderRadius.circular(4),
              ),
            ),
          ),
        ),
      ),
    ),
  );

  // --- Content --------------------------------------------------------------

  Widget _hint(BuildContext context, String text) => Center(
    child: Text(
      text,
      maxLines: 2,
      textAlign: TextAlign.center,
      overflow: TextOverflow.ellipsis,
      style: PpTheme.of(context).type.bodySmallMuted,
    ),
  );

  /// Entries next to each other. If not all fit, arrows lead further.
  Widget _strip({
    required double width,
    required double gap,
    required int count,
    required IndexedWidgetBuilder item,
  }) => LayoutBuilder(
    builder: (context, constraints) {
      final needed = count * (width + gap) - gap;
      final list = ListView.separated(
        controller: _scroll,
        primary: false,
        scrollDirection: Axis.horizontal,
        itemCount: count,
        separatorBuilder: (_, _) => SizedBox(width: gap),
        itemBuilder: (context, index) =>
            SizedBox(width: width, child: item(context, index)),
      );
      if (needed <= constraints.maxWidth) return list;
      final step = math.max(width + gap, constraints.maxWidth / 2);
      return Row(
        children: [
          PpIconButton(
            icon: 'arrow-left',
            label: tr('Further left'),
            width: Sp.xxl,
            small: true,
            onTap: () => _moveBy(-step, animated: true),
          ),
          Expanded(child: list),
          PpIconButton(
            icon: 'arrow-right',
            label: tr('Further right'),
            width: Sp.xxl,
            small: true,
            onTap: () => _moveBy(step, animated: true),
          ),
        ],
      );
    },
  );

  Widget _colorList(BuildContext context) {
    final all = _swatches(_source);
    final query = _query.trim().toLowerCase();
    final shown = [
      for (final swatch in all)
        if (swatch.name.toLowerCase().contains(query)) swatch,
    ];
    final withNames = _height > 64;
    return Row(
      spacing: Sp.xs,
      children: [
        if (all.isNotEmpty) ...[
          if (_searching)
            SizedBox(
              width: 150,
              child: PpTextField(
                value: _query,
                hint: tr('Search'),
                autofocus: true,
                onChanged: (text) => setState(() => _query = text),
                onSubmitted: (text) => setState(() => _query = text),
              ),
            ),
          PpIconButton(
            icon: 'search',
            label: tr('Search colors'),
            small: true,
            active: _searching,
            onTap: () => setState(() {
              _searching = !_searching;
              _query = '';
            }),
          ),
        ],
        Expanded(
          child: shown.isEmpty
              ? _hint(
                  context,
                  all.isNotEmpty
                      ? tr('Nothing found.')
                      : switch (_source) {
                          _Source.library =>
                            tr('There are no colors in the library yet.'),
                          _Source.recent => tr('No color picked yet.'),
                          _Source.page => tr(
                            'There are no colors on this page.',
                          ),
                        },
                )
              : _strip(
                  width: withNames ? 64 : 32,
                  gap: Sp.s,
                  count: shown.length,
                  item: (context, index) =>
                      _colorCell(context, shown[index], withNames),
                ),
        ),
      ],
    );
  }

  Widget _colorCell(BuildContext context, _Swatch swatch, bool withName) =>
      PpTooltip(
        message: swatch.name,
        child: Semantics(
          button: true,
          label: swatch.name,
          child: MouseRegion(
            cursor: SystemMouseCursors.click,
            child: GestureDetector(
              behavior: HitTestBehavior.opaque,
              onTap: () => _apply(
                swatch,
                asStroke: HeldKeys.instance.isAltPressed,
              ),
              onLongPress: () => _apply(swatch, asStroke: true),
              child: Column(
                mainAxisAlignment: MainAxisAlignment.center,
                spacing: Sp.xs,
                children: [
                  SpecSwatch(swatch.paint, size: 24),
                  if (withName)
                    Text(
                      swatch.name,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: PpTheme.of(context).type.bodySmallMuted,
                    ),
                ],
              ),
            ),
          ),
        ),
      );

  Widget _typographyList(BuildContext context) {
    final items = _controller.library.typographies;
    if (items.isEmpty) {
      return _hint(
        context,
        tr('There are no typographies in the library yet.'),
      );
    }
    return Padding(
      padding: const EdgeInsets.only(left: Sp.s),
      child: _strip(
        width: 136,
        gap: Sp.s,
        count: items.length,
        item: (context, index) => _typographyCell(context, items[index]),
      ),
    );
  }

  Widget _typographyCell(BuildContext context, LibraryItem item) {
    final theme = PpTheme.of(context);
    final json = item.json;
    final family = '${json['fontFamily'] ?? sourceSans.family}';
    final font = _controller.fonts.fonts
        .where((font) => font.id == json['fontId'])
        .firstOrNull;
    FontRequests.wantStyle(json);
    final muted = theme.type.bodySmallMuted;
    Widget line(String text, TextStyle style) =>
        Text(text, maxLines: 1, overflow: TextOverflow.ellipsis, style: style);
    return Semantics(
      button: true,
      label: item.name,
      child: Hover(
        builder: (context, hovered) => GestureDetector(
          behavior: HitTestBehavior.opaque,
          onTap: () => _applyTypography(item),
          child: Container(
            padding: const EdgeInsets.symmetric(horizontal: Sp.s),
            decoration: BoxDecoration(
              color: hovered
                  ? theme.colors.backgroundQuaternary
                  : theme.colors.backgroundTertiary,
              borderRadius: BorderRadius.circular(8),
            ),
            child: Column(
              mainAxisAlignment: MainAxisAlignment.center,
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                line(
                  item.name,
                  theme.type.bodySmall.copyWith(
                    fontFamily: family,
                    fontWeight:
                        FontWeight.values[(doubleOr(json['fontWeight'], 400) ~/
                                    100 -
                                1)
                            .clamp(0, 8)],
                    fontStyle: json['fontStyle'] == 'italic'
                        ? FontStyle.italic
                        : null,
                  ),
                ),
                if (_height > 64) line(font?.name ?? family, muted),
                if (_height > 72)
                  line('${json['fontSize']}px | ${json['fontWeight']}', muted),
              ],
            ),
          ),
        ),
      ),
    );
  }
}
