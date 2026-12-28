import 'package:flutter/widgets.dart';

import '../editor/editor_controller.dart';
import '../editor/prototype_editor.dart';
import '../l10n/l10n.dart';
import '../model/interaction.dart';
import '../model/shape.dart';
import 'controls.dart';
import 'theme.dart';

/// Tab “Prototype”: flows and interactions of the selection, without a
/// selection all flows of the page. Structure from `menus/interactions.cljs` of
/// Penpot.
class PrototypePanel extends StatelessWidget {
  const PrototypePanel({
    super.key,
    required this.controller,
    required this.onPlay,
    required this.onNotice,
  });

  final EditorController controller;

  /// Opens the viewer at this board.
  final ValueChanged<String> onPlay;
  final ValueChanged<String> onNotice;

  PrototypeEditor get _prototype => controller.prototype;

  @override
  Widget build(BuildContext context) {
    final shape = controller.selectedShapes.firstOrNull;
    final links = shape == null ? const <Interaction>[] : Interaction.of(shape);
    final canLink = shape != null && PrototypeEditor.canLink(shape);
    return ListView(
      padding: const EdgeInsets.symmetric(vertical: Sp.s),
      children: [
        if (shape == null)
          _flows()
        else if (shape.type == ShapeType.frame)
          _flowOf(shape),
        if (canLink)
          PpSection(
            title: tr('Interactions'),
            trailing: PpIconButton(
              icon: 'add',
              label: tr('Add interaction'),
              onTap: () => _prototype.add(shape.id),
            ),
            children: [
              for (final (index, link) in links.indexed)
                Padding(
                  padding: EdgeInsets.only(top: index == 0 ? 0 : Sp.m),
                  child: _InteractionItem(
                    key: ValueKey('${shape.id}-$index'),
                    controller: controller,
                    shape: shape,
                    index: index,
                    link: link,
                    onNotice: onNotice,
                  ),
                ),
            ],
          ),
        if (links.isEmpty) ...[
          if (canLink)
            _Hint(
              icon: 'add',
              text: tr('Click the + button to add interactions.'),
            ),
          _Hint(
            icon: 'interaction',
            text:
                tr(
                  'Select a shape, board or group to drag a connection to '
                  'other board.',
                ),
          ),
          _Hint(
            icon: 'play',
            text: tr(
              'Use the play button at the header to run the prototype view.',
            ),
          ),
        ],
      ],
    );
  }

  Widget _flows() {
    final flows = _prototype.flows;
    return PpSection(
      title: tr('Flow starts'),
      collapsible: flows.isNotEmpty,
      children: [for (final flow in flows) _flow(flow)],
    );
  }

  Widget _flowOf(Shape board) {
    final flow = _prototype.flowFrom(board.id);
    return PpSection(
      title: tr('Flow'),
      collapsible: flow != null,
      trailing: flow != null
          ? null
          : PpIconButton(
              icon: 'add',
              label: tr('Add flow start'),
              onTap: () => _prototype.addFlow(board.id),
            ),
      children: [if (flow != null) _flow(flow)],
    );
  }

  Widget _flow(PrototypeFlow flow) => _Pill(
    height: kControlHeight,
    left: PpIconButton(
      icon: 'play',
      label: tr('Play from “{0}”', [flow.name]),
      onTap: () => onPlay(flow.board),
    ),
    right: PpIconButton(
      icon: 'remove',
      label: tr('Remove flow start'),
      onTap: () => _prototype.removeFlow(flow.id),
    ),
    child: PpTextField(
      key: ValueKey(flow.id),
      value: flow.name,
      radius: BorderRadius.zero,
      onSubmitted: (name) => _prototype.renameFlow(flow.id, name),
    ),
  );
}

/// Row with a button at each end, `prototype-pill` in Penpot.
class _Pill extends StatelessWidget {
  const _Pill({
    required this.height,
    required this.left,
    required this.right,
    required this.child,
  });

  final double height;
  final Widget left;
  final Widget right;
  final Widget child;

  @override
  Widget build(BuildContext context) {
    final colors = PpTheme.of(context).colors;
    return ClipRRect(
      borderRadius: BorderRadius.circular(8),
      child: SizedBox(
        height: height,
        child: Row(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          spacing: 1,
          children: [
            ColoredBox(color: colors.backgroundTertiary, child: left),
            Expanded(child: child),
            ColoredBox(color: colors.backgroundTertiary, child: right),
          ],
        ),
      ),
    );
  }
}

class _Hint extends StatelessWidget {
  const _Hint({required this.icon, required this.text});

  final String icon;
  final String text;

  @override
  Widget build(BuildContext context) {
    final theme = PpTheme.of(context);
    return Padding(
      padding: const EdgeInsets.only(top: 32),
      child: Center(
        child: SizedBox(
          width: 200,
          child: Column(
            spacing: Sp.m,
            children: [
              Container(
                width: 48,
                height: 48,
                alignment: Alignment.center,
                decoration: BoxDecoration(
                  color: theme.colors.backgroundTertiary,
                  shape: BoxShape.circle,
                ),
                child: PpIcon(icon),
              ),
              Text(
                text,
                textAlign: TextAlign.center,
                style: theme.type.bodySmallMuted,
              ),
            ],
          ),
        ),
      ),
    );
  }
}

/// An interaction, expanded with all settings.
class _InteractionItem extends StatefulWidget {
  const _InteractionItem({
    super.key,
    required this.controller,
    required this.shape,
    required this.index,
    required this.link,
    required this.onNotice,
  });

  final EditorController controller;
  final Shape shape;
  final int index;
  final Interaction link;
  final ValueChanged<String> onNotice;

  @override
  State<_InteractionItem> createState() => _InteractionItemState();
}

class _InteractionItemState extends State<_InteractionItem> {
  bool _open = false;

  PrototypeEditor get _prototype => widget.controller.prototype;
  Interaction get _link => widget.link;
  Shape get _shape => widget.shape;

  void _update(
    Interaction Function(Interaction link) edit, {
    String? mergeKey,
  }) => _prototype.update(_shape.id, widget.index, edit, mergeKey: mergeKey);

  String _nameOf(String? id) => widget.controller.page?[id ?? '']?.name ?? '';

  String get _summary {
    final target = _nameOf(_link.destination);
    String to(String fallback) => target.isEmpty
        ? fallback
        : tr('“{0}”', [target]);
    return switch (_link.action) {
      'navigate' => tr('Navigate to: {0}', [to(tr('(not set)'))]),
      'open-overlay' => tr('Open overlay: {0}', [to(tr('(not set)'))]),
      'toggle-overlay' => tr('Toggle overlay: {0}', [to(tr('(not set)'))]),
      'close-overlay' => tr('Close overlay: {0}', [to(tr('(self)'))]),
      final action => Interaction.actions[action] ?? action,
    };
  }

  @override
  Widget build(BuildContext context) {
    final type = PpTheme.of(context).type;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      spacing: Sp.xs,
      children: [
        _Pill(
          height: 48,
          left: PpIconButton(
            icon: 'hsva',
            label: tr('Interaction options'),
            active: _open,
            onTap: () => setState(() => _open = !_open),
          ),
          right: PpIconButton(
            icon: 'remove',
            label: tr('Remove interaction'),
            onTap: () => _prototype.remove(_shape.id, widget.index),
          ),
          child: Container(
            color: PpTheme.of(context).colors.backgroundTertiary,
            padding: const EdgeInsets.symmetric(horizontal: Sp.s),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              mainAxisAlignment: MainAxisAlignment.center,
              children: [
                Text(
                  Interaction.events[_link.event] ?? _link.event,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: type.bodySmall,
                ),
                Text(
                  _summary,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: type.bodySmallMuted,
                ),
              ],
            ),
          ),
        ),
        if (_open) ...[
          ..._basics(),
          if (_link.isOverlay) ..._overlay(),
          if (_link.canAnimate) ..._animation(),
        ],
      ],
    );
  }

  static List<PpOption> _options(Map<String, String> source) => [
    for (final MapEntry(:key, :value) in source.entries) PpOption(key, value),
  ];

  Widget _row(String label, Widget field) => Row(
    children: [
      Expanded(
        flex: 3,
        child: Text(
          label,
          maxLines: 2,
          overflow: TextOverflow.ellipsis,
          style: PpTheme.of(context).type.bodySmallMuted,
        ),
      ),
      const SizedBox(width: Sp.xs),
      Expanded(flex: 5, child: field),
    ],
  );

  /// Without a label, but flush with the fields above.
  Widget _field(Widget field) => Row(
    children: [
      const Spacer(flex: 3),
      const SizedBox(width: Sp.xs),
      Expanded(
        flex: 5,
        child: Align(alignment: Alignment.centerLeft, child: field),
      ),
    ],
  );

  Widget _check(String label, bool value, ValueChanged<bool> onChanged) =>
      _field(
        SizedBox(
          height: kControlHeight,
          child: PpCheck(label: label, value: value, onChanged: onChanged),
        ),
      );

  List<Widget> _basics() {
    final isBoard = _shape.type == ShapeType.frame;
    final targets = _prototype.targetsFor(_shape)
      ..sort((a, b) => a.name.toLowerCase().compareTo(b.name.toLowerCase()));
    final empty = _link.action == 'close-overlay'
        ? tr('self')
        : tr('Not set');
    final target = _nameOf(_link.destination);
    return [
      _row(
        tr('Trigger'),
        PpSelect(
          label: tr('Trigger'),
          value: Interaction.events[_link.event] ?? _link.event,
          selected: _link.event,
          options: () => _options({
            for (final MapEntry(:key, :value) in Interaction.events.entries)
              if (key == _link.event ||
                  !const {'mouse-over', 'mouse-press'}.contains(key) &&
                      (isBoard || key != 'after-delay'))
                key: value,
          }),
          onSelected: (option) => _update((l) => l.withEvent(option.id)),
        ),
      ),
      if (_link.hasDelay)
        _row(
          tr('Delay'),
          _milliseconds(tr('Delay'), _link.delay, (value, key) {
            _update((l) => l.withDelay(value), mergeKey: key);
          }),
        ),
      _row(
        tr('Action'),
        PpSelect(
          label: tr('Action'),
          value: Interaction.actions[_link.action] ?? _link.action,
          selected: _link.action,
          options: () => _options(Interaction.actions),
          onSelected: (option) => _update((l) => l.withAction(option.id)),
        ),
      ),
      if (_link.hasDestination)
        _row(
          tr('Destination'),
          PpSelect(
            label: tr('Destination'),
            value: target.isEmpty ? empty : target,
            selected: _link.destination ?? '',
            searchable: true,
            options: () => [
              PpOption('', empty),
              for (final board in targets) PpOption(board.id, board.name),
            ],
            onSelected: (option) => _update(
              (l) => l.withDestination(option.id.isEmpty ? null : option.id),
            ),
          ),
        ),
      if (_link.hasPreserveScroll)
        _check(
          tr('Preserve scroll position'),
          _link.preserveScroll,
          (value) => _update((l) => l.withPreserveScroll(value)),
        ),
      if (_link.hasUrl)
        _row(
          'URL',
          PpTextField(
            value: _link.url,
            hint: 'http://example.com',
            onSubmitted: (text) {
              final url = Interaction.normalizeUrl(text);
              if (url == null) {
                widget.onNotice(tr('This is not a web address: {0}', [text]));
              } else {
                _update((l) => l.withUrl(url));
              }
            },
          ),
        ),
    ];
  }

  Widget _milliseconds(
    String label,
    int value,
    void Function(double value, String? mergeKey) onChanged,
  ) => PpNumberField(
    label: tr('{0} in milliseconds', [label]),
    text: 'MS',
    value: value.toDouble(),
    min: 0,
    step: 50,
    onChanged: (value, {required continuous}) =>
        onChanged(value.roundToDouble(), continuous ? label : null),
  );

  static const List<List<(String, String)>> _corners = [
    [
      ('top-left', 'corner-top-left'),
      ('top-center', 'corner-top'),
      ('top-right', 'corner-top-right'),
    ],
    [('', ''), ('center', 'corner-center'), ('', '')],
    [
      ('bottom-left', 'corner-bottom-left'),
      ('bottom-center', 'corner-bottom'),
      ('bottom-right', 'corner-bottom-right'),
    ],
  ];

  List<Widget> _overlay() {
    final page = widget.controller.page!;
    void place(String type) =>
        _update((l) => l.withOverlayPosType(type, _shape, page));
    final around = [
      for (final above in page.ancestorsOf(_shape.id))
        if (above.type == ShapeType.frame) above,
    ];
    final self = tr('{0} (self)', [_shape.name]);
    final relative = _link.relativeTo;
    return [
      _row(
        tr('Position'),
        PpSelect(
          label: tr('Overlay position'),
          value: Interaction.positions[_link.overlayPosType] ?? '',
          selected: _link.overlayPosType,
          options: () => _options(Interaction.positions),
          onSelected: (option) => place(option.id),
        ),
      ),
      _row(
        tr('Relative to'),
        PpSelect(
          label: tr('Relative to'),
          value: relative == null
              ? tr('Auto')
              : relative == _shape.id
              ? self
              : _nameOf(relative),
          selected: relative ?? '',
          options: () => [
            if (!_link.isManual) ...[
              PpOption('', tr('Auto')),
              for (final board in around) PpOption(board.id, board.name),
            ],
            PpOption(_shape.id, self),
          ],
          onSelected: (option) => _update(
            (l) => l.withRelativeTo(option.id.isEmpty ? null : option.id),
          ),
        ),
      ),
      _field(
        DecoratedBox(
          decoration: BoxDecoration(
            color: PpTheme.of(context).colors.backgroundTertiary,
            borderRadius: BorderRadius.circular(8),
          ),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              for (final row in _corners)
                Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    for (final (type, icon) in row)
                      if (type.isEmpty)
                        const SizedBox.square(dimension: kControlHeight)
                      else
                        PpIconButton(
                          icon: icon,
                          label: tr(
                            'Overlay: {0}',
                            [Interaction.positions[type]],
                          ),
                          active: _link.overlayPosType == type,
                          onTap: () => place(
                            _link.overlayPosType == type ? 'manual' : type,
                          ),
                        ),
                  ],
                ),
            ],
          ),
        ),
      ),
      _check(
        tr('Close when clicking outside'),
        _link.closesOutside,
        (value) => _update((l) => l.withClosesOutside(value)),
      ),
      _check(
        tr('Add background overlay'),
        _link.dimsBackground,
        (value) => _update((l) => l.withDimsBackground(value)),
      ),
    ];
  }

  List<Widget> _animation() {
    final animation = _link.animation;
    final navigates = _link.action == 'navigate';
    final type = animation?.type;
    return [
      _row(
        tr('Animation'),
        PpSelect(
          label: tr('Animation'),
          value: Interaction.animations[type] ?? tr('None'),
          selected: type ?? '',
          options: () => [
            PpOption('', tr('None')),
            ..._options({
              for (final MapEntry(:key, :value)
                  in Interaction.animations.entries)
                if (navigates || key != 'push') key: value,
            }),
          ],
          onSelected: (option) => _update(
            (l) => l.withAnimationType(option.id.isEmpty ? null : option.id),
          ),
        ),
      ),
      if (animation != null) ...[
        if (navigates && type == 'slide')
          _field(
            PpTextChoice<bool>(
              options: [(false, tr('In')), (true, tr('Out'))],
              value: animation.isOut,
              onChanged: (out) =>
                  _update((l) => l.withAnimation({'way': out ? 'out' : 'in'})),
            ),
          ),
        if (type != 'dissolve')
          _field(
            PpIconChoice(
              value: animation.direction,
              options: [
                ('right', 'row', trIn('direction', 'Right')),
                ('left', 'row-reverse', trIn('direction', 'Left')),
                ('down', 'column', tr('Move down')),
                ('up', 'column-reverse', tr('Move up')),
              ],
              onChanged: (value) =>
                  _update((l) => l.withAnimation({'direction': value})),
            ),
          ),
        _row(
          tr('Duration'),
          _milliseconds(tr('Duration'), animation.duration.inMilliseconds, (
            value,
            key,
          ) {
            _update(
              (l) => l.withAnimation({'duration': value.round()}),
              mergeKey: key,
            );
          }),
        ),
        _row(
          tr('Easing'),
          PpSelect(
            label: tr('Easing'),
            value: Interaction.easings[animation.easing] ?? animation.easing,
            selected: animation.easing,
            options: () => [
              for (final MapEntry(:key, :value) in Interaction.easings.entries)
                PpOption(key, value, icon: 'easing-$key'),
            ],
            onSelected: (option) =>
                _update((l) => l.withAnimation({'easing': option.id})),
          ),
        ),
        if (navigates && type == 'slide')
          _check(
            tr('Offset effect'),
            animation.hasOffsetEffect,
            (value) => _update((l) => l.withAnimation({'offsetEffect': value})),
          ),
      ],
    ];
  }
}
