import 'package:flutter/widgets.dart';

import '../editor/paint_edit.dart';
import '../format/json_utils.dart';
import '../l10n/l10n.dart';
import 'color_row.dart';
import 'color_sliders.dart';
import 'controls.dart';
import 'theme.dart';

/// Stops of a gradient above the color field, `colorpicker/gradients.cljs` in
/// Penpot. The color picker below determines the color of the chosen stop.
class GradientPanel extends StatefulWidget {
  const GradientPanel({
    super.key,
    required this.gradient,
    required this.selected,
    required this.onSelected,
    required this.onType,
    required this.onStops,
    required this.onRotated,
  });

  final Json gradient;

  /// Chosen stop, counted from the left.
  final int selected;
  final ValueChanged<int> onSelected;
  final ValueChanged<String> onType;

  /// Replaces the stops and chooses one of them. [part] names the value that is
  /// being dragged, this becomes one step in the history.
  final void Function(
    String label,
    List<Json> stops, {
    required int selected,
    String? part,
  })
  onStops;
  final VoidCallback onRotated;

  @override
  State<GradientPanel> createState() => _GradientPanelState();
}

class _GradientPanelState extends State<GradientPanel> {
  static int _drags = 0;

  /// Stops and pointer when grabbing, plus the identifier of this drag.
  ({List<Json> stops, int index, double from, double at, String part})? _drag;

  List<Json> get _stops => gradientStops(widget.gradient);

  static double _offsetOf(Json stop) => doubleOr(stop['offset'], 0);
  static double _round(double value) => (value * 100).roundToDouble() / 100;

  void _move(double offset, {String? part, List<Json>? stops, int? index}) {
    final (moved, to) = withMovedStop(
      stops ?? _stops,
      index ?? widget.selected,
      _round(offset.clamp(0.0, 1.0)),
    );
    widget.onStops(tr('Stop position'), moved, selected: to, part: part);
  }

  void _addAt(double offset) {
    final at = _round(offset.clamp(0.0, 1.0));
    final stops = withStopAt(_stops, at);
    final index = stops.lastIndexWhere((stop) => _offsetOf(stop) == at);
    widget.onStops(tr('Add color stop'), stops, selected: index);
  }

  void _add() {
    final before = _stops;
    final stops = withAddedStop(before);
    final index = stops.indexWhere((stop) => !before.contains(stop));
    widget.onStops(tr('Add color stop'), stops, selected: index);
  }

  void _remove(int index) {
    final stops = _stops..removeAt(index);
    widget.onStops(
      tr('Remove color stop'),
      stops,
      selected: widget.selected.clamp(0, stops.length - 1),
    );
  }

  @override
  Widget build(BuildContext context) {
    final stops = _stops;
    return Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        SizedBox(height: 56, child: _preview(context, stops)),
        const SizedBox(height: Sp.xs),
        Row(
          children: [
            Expanded(
              child: PpSelect(
                label: tr('Gradient type'),
                value: widget.gradient['type'] == 'radial'
                    ? tr('Radial')
                    : tr('Linear'),
                options: () => [
                  PpOption('linear', tr('Linear')),
                  PpOption('radial', tr('Radial')),
                ],
                onSelected: (option) => widget.onType(option.id),
              ),
            ),
            PpIconButton(
              icon: 'reload',
              label: tr('Rotate gradient'),
              onTap: widget.onRotated,
            ),
            PpIconButton(
              icon: 'switch',
              label: tr('Flip gradient'),
              onTap: () => widget.onStops(
                tr('Flip gradient'),
                reversedStops(stops),
                selected: stops.length - 1 - widget.selected,
              ),
            ),
            PpIconButton(
              icon: 'add',
              label: tr('Add color stop'),
              onTap: _add,
            ),
          ],
        ),
        const SizedBox(height: Sp.xs),
        ConstrainedBox(
          constraints: const BoxConstraints(maxHeight: 140),
          child: ReorderableList(
            shrinkWrap: true,
            itemCount: stops.length,
            onReorderItem: (from, to) => widget.onStops(
              tr('Reorder color stops'),
              withReorderedStops(stops, from, to),
              selected: to,
            ),
            itemBuilder: (context, index) => KeyedSubtree(
              key: ValueKey(index),
              child: _row(context, index, stops),
            ),
          ),
        ),
        Container(
          height: 3,
          margin: const EdgeInsets.symmetric(horizontal: 6, vertical: Sp.s),
          color: PpTheme.of(context).colors.backgroundQuaternary,
        ),
      ],
    );
  }

  /// The gradient as a bar, with the stops on it for dragging. A click beside
  /// them creates a new one.
  Widget _preview(BuildContext context, List<Json> stops) {
    const side = 22.0;
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: Sp.m),
      child: LayoutBuilder(
        builder: (context, constraints) {
          final width = constraints.maxWidth;
          return Stack(
            clipBehavior: Clip.none,
            children: [
              Positioned(
                left: 0,
                right: 0,
                top: 28,
                height: 20,
                child: Semantics(
                  button: true,
                  label: tr('Add a color stop here'),
                  child: MouseRegion(
                    cursor: SystemMouseCursors.click,
                    child: GestureDetector(
                      behavior: HitTestBehavior.opaque,
                      onTapDown: (details) =>
                          _addAt(details.localPosition.dx / width),
                      child: CustomPaint(
                        painter: _StripPainter(
                          gradientSwatch({
                            ...widget.gradient,
                            'type': 'linear',
                          }),
                        ),
                      ),
                    ),
                  ),
                ),
              ),
              for (final (index, stop) in stops.indexed)
                Positioned(
                  left: _offsetOf(stop) * width - side / 2,
                  top: 0,
                  child: Semantics(
                    button: true,
                    selected: index == widget.selected,
                    label: tr('Color stop {0}', [index + 1]),
                    child: MouseRegion(
                      cursor: SystemMouseCursors.click,
                      child: GestureDetector(
                        behavior: HitTestBehavior.opaque,
                        onHorizontalDragDown: (details) {
                          widget.onSelected(index);
                          _drag = (
                            stops: stops,
                            index: index,
                            from: details.globalPosition.dx,
                            at: _offsetOf(stop),
                            part: 'stop-${_drags++}',
                          );
                        },
                        onHorizontalDragUpdate: (details) {
                          final drag = _drag;
                          if (drag == null) return;
                          _move(
                            drag.at +
                                (details.globalPosition.dx - drag.from) / width,
                            part: drag.part,
                            stops: drag.stops,
                            index: drag.index,
                          );
                        },
                        child: _marker(
                          context,
                          stop,
                          side,
                          selected: index == widget.selected,
                        ),
                      ),
                    ),
                  ),
                ),
            ],
          );
        },
      ),
    );
  }

  Widget _marker(
    BuildContext context,
    Json stop,
    double side, {
    required bool selected,
  }) {
    final colors = PpTheme.of(context).colors;
    return Column(
      spacing: 2,
      children: [
        Container(
          width: side,
          height: side,
          decoration: BoxDecoration(
            borderRadius: BorderRadius.circular(6),
            border: Border.all(color: colors.foregroundPrimary, width: 2),
            boxShadow: [
              if (selected)
                BoxShadow(color: colors.accentPrimary, spreadRadius: 2)
              else
                BoxShadow(color: colors.shadowDark, blurRadius: 4),
            ],
          ),
          child: ClipRRect(
            borderRadius: BorderRadius.circular(4),
            child: CustomPaint(
              painter: _StopPainter(
                parseHexColor(stop['color'], doubleOr(stop['opacity'], 1)) ??
                    const Color(0xFF000000),
              ),
            ),
          ),
        ),
        Container(
          width: 4,
          height: 4,
          decoration: BoxDecoration(
            color: colors.foregroundPrimary,
            shape: BoxShape.circle,
          ),
        ),
      ],
    );
  }

  Widget _row(BuildContext context, int index, List<Json> stops) {
    final colors = PpTheme.of(context).colors;
    final stop = stops[index];
    final hex = stop['color'] as String?;
    void patch(String label, Json attrs, {String? part}) => widget.onStops(
      label,
      [
        for (final (i, other) in stops.indexed)
          i == index ? {...other, ...attrs} : other,
      ],
      selected: index,
      part: part == null ? null : '$part-$index',
    );
    return Hover(
      cursor: MouseCursor.defer,
      builder: (context, hovered) => Listener(
        onPointerDown: (_) => widget.onSelected(index),
        child: Container(
          padding: const EdgeInsets.all(Sp.xxs),
          margin: const EdgeInsets.only(bottom: Sp.xxs),
          decoration: BoxDecoration(
            borderRadius: BorderRadius.circular(12),
            border: Border.all(
              color: index == widget.selected
                  ? colors.accentPrimaryMuted
                  : const Color(0x00000000),
            ),
          ),
          child: Row(
            children: [
              ReorderableDragStartListener(
                index: index,
                child: MouseRegion(
                  cursor: SystemMouseCursors.grab,
                  child: SizedBox(
                    width: Sp.m,
                    height: kControlHeight,
                    child: hovered || isTouchDevice
                        ? const Center(child: PpIcon.small('reorder'))
                        : null,
                  ),
                ),
              ),
              SizedBox(
                width: 58,
                child: PpNumberField(
                  label: tr('Position of stop {0}', [index + 1]),
                  text: '%',
                  value: (_offsetOf(stop) * 100).roundToDouble(),
                  min: 0,
                  max: 100,
                  // While dragging, two stops could change places.
                  discrete: true,
                  onChanged: (value, {required continuous}) =>
                      _move(value / 100, stops: stops, index: index),
                ),
              ),
              const SizedBox(width: Sp.xs),
              Expanded(
                child: PpColorRow(
                  color: parseHexColor(hex, doubleOr(stop['opacity'], 1)),
                  hex: hex,
                  opacity: (doubleOr(stop['opacity'], 1) * 100).roundToDouble(),
                  // The color picker is already open and shows this stop.
                  onOpen: (_, {required byToken}) {},
                  onColor: (value, {gesture}) =>
                      patch(tr('Stop color'), {'color': value}, part: gesture),
                  onOpacity: (value, {required continuous}) => patch(
                    tr('Stop opacity'),
                    {'opacity': value / 100},
                    part: continuous ? 'stop-opacity' : null,
                  ),
                ),
              ),
              PpIconButton(
                icon: 'remove',
                label: tr('Remove color stop'),
                width: 24,
                onTap: stops.length > 2 ? () => _remove(index) : null,
              ),
            ],
          ),
        ),
      ),
    );
  }
}

class _StripPainter extends CustomPainter {
  const _StripPainter(this.gradient);

  final Gradient? gradient;

  @override
  void paint(Canvas canvas, Size size) {
    final area = Offset.zero & size;
    canvas
      ..save()
      ..clipRRect(RRect.fromRectAndRadius(area, const Radius.circular(4)));
    paintCheckers(canvas, area);
    if (gradient case final gradient?) {
      canvas.drawRect(area, Paint()..shader = gradient.createShader(area));
    }
    canvas.restore();
  }

  @override
  bool shouldRepaint(_StripPainter old) => gradient != old.gradient;
}

/// The color of the stop on the left, with its opacity on the right.
class _StopPainter extends CustomPainter {
  const _StopPainter(this.color);

  final Color color;

  @override
  void paint(Canvas canvas, Size size) {
    paintCheckers(canvas, Offset.zero & size, cell: 4);
    final half = Rect.fromLTWH(0, 0, size.width / 2, size.height);
    canvas
      ..drawRect(half, Paint()..color = color.withValues(alpha: 1))
      ..drawRect(half.shift(Offset(half.width, 0)), Paint()..color = color);
  }

  @override
  bool shouldRepaint(_StopPainter old) => color != old.color;
}
