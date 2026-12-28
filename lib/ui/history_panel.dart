import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter/widgets.dart';

import '../editor/editor_controller.dart';
import '../editor/history.dart';
import '../l10n/l10n.dart';
import '../platform/key_map.dart';
import 'canvas_menu.dart';
import 'controls.dart';
import 'layers_panel.dart';
import 'theme.dart';

/// In Penpot Ctrl Alt H. macOS hides the other programs with that, so on Apple
/// devices it is the key with which Safari shows its history.
String get historyKeys =>
    usesCmdKey ? MenuEntry.command('Y') : MenuEntry.command('H', alt: true);

/// All steps since opening, the latest on top. A click jumps there, undone ones
/// stay until something new is added. Like the tab “Actions” in Penpot's
/// `sidebar/history.cljs`.
class HistoryPanel extends StatefulWidget {
  const HistoryPanel({super.key, required this.controller});

  final EditorController controller;

  @override
  State<HistoryPanel> createState() => _HistoryPanelState();
}

class _HistoryPanelState extends State<HistoryPanel> {
  final Set<HistoryEntry> _open = {};
  late final Timer _clock;

  @override
  void initState() {
    super.initState();
    // So that “just now” does not stay there.
    _clock = Timer.periodic(
      const Duration(seconds: 30),
      (_) => setState(() {}),
    );
  }

  @override
  void dispose() {
    _clock.cancel();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final controller = widget.controller;
    final steps = controller.history;
    if (steps.isEmpty) {
      return PanelHint(
        icon: 'history',
        text: tr('There are no history changes so far'),
      );
    }
    return ListView.builder(
      padding: const EdgeInsets.all(Sp.m),
      itemCount: steps.length,
      itemBuilder: (context, index) {
        final depth = steps.length - index;
        final entry = steps[depth - 1];
        return _Step(
          key: ObjectKey(entry),
          entry: entry,
          isUndone: depth > controller.historyDepth,
          isCurrent: depth == controller.historyDepth,
          isOpen: _open.contains(entry),
          onTap: () {
            PpTextField.commitActive();
            // An open field can just have extended the history.
            final at = controller.history.indexOf(entry);
            if (at >= 0) controller.travelTo(at + 1);
          },
          onToggle: () => setState(() {
            if (!_open.remove(entry)) _open.add(entry);
          }),
        );
      },
    );
  }
}

class _Step extends StatelessWidget {
  const _Step({
    super.key,
    required this.entry,
    required this.isUndone,
    required this.isCurrent,
    required this.isOpen,
    required this.onTap,
    required this.onToggle,
  });

  final HistoryEntry entry;
  final bool isUndone;
  final bool isCurrent;
  final bool isOpen;
  final VoidCallback onTap;
  final VoidCallback onToggle;

  /// Nobody reads more names.
  static const int _maxNames = 30;

  static bool get _isTouch =>
      defaultTargetPlatform == TargetPlatform.iOS ||
      defaultTargetPlatform == TargetPlatform.android;

  static String _iconOf(HistorySubject subject) {
    final icons = {for (final shape in subject.shapes) layerIcon(shape)};
    if (icons.isNotEmpty) return icons.length == 1 ? icons.single : 'layers';
    if (subject.pages.isNotEmpty) return 'document';
    for (final (folder, icon) in const [
      ('/components/', 'component'),
      ('/colors/', 'drop'),
      ('/typographies/', 'text-palette'),
    ]) {
      if (subject.entries.any((path) => path.contains(folder))) return icon;
    }
    return 'document';
  }

  @override
  Widget build(BuildContext context) {
    final PpTheme(:colors, :type) = PpTheme.of(context);
    final subject = entry.subject;
    final names = subject.names;
    final about = switch (names.length) {
      0 => '',
      1 => '${names.single} · ',
      final count when subject.pages.isNotEmpty => tr('{0} pages · ', [count]),
      final count => tr('{0} layers · ', [count]),
    };
    return Semantics(
      button: true,
      selected: isCurrent,
      child: Hover(
        builder: (context, hovered) => GestureDetector(
          behavior: HitTestBehavior.opaque,
          onTap: onTap,
          child: Container(
            constraints: const BoxConstraints(minHeight: 32),
            margin: const EdgeInsets.all(Sp.xs),
            padding: const EdgeInsets.fromLTRB(Sp.s, Sp.xs, Sp.xxs, Sp.xs),
            decoration: BoxDecoration(
              color: hovered
                  ? colors.backgroundQuaternary
                  : isUndone
                  ? colors.backgroundPrimary
                  : colors.backgroundTertiary,
              border: Border.all(
                width: 2,
                color: isUndone
                    ? colors.backgroundQuaternary
                    : const Color(0x00000000),
              ),
              borderRadius: BorderRadius.circular(8),
            ),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Row(
                  children: [
                    PpIcon.small(
                      _iconOf(subject),
                      color: hovered ? colors.foregroundPrimary : null,
                    ),
                    const SizedBox(width: Sp.xs),
                    Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        spacing: Sp.xxs,
                        children: [
                          Text(
                            entry.label,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: type.bodySmall,
                          ),
                          Text(
                            '$about${L10n.ago(entry.time)}',
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: type.bodySmallMuted.copyWith(fontSize: 10),
                          ),
                        ],
                      ),
                    ),
                    if (names.length > 1)
                      Opacity(
                        opacity: hovered || isOpen || _isTouch ? 1 : 0,
                        child: PpIconButton(
                          icon: 'arrow-right',
                          label: tr('Show details'),
                          width: Sp.xxl,
                          small: true,
                          quarterTurns: isOpen ? 1 : 0,
                          onTap: onToggle,
                        ),
                      ),
                  ],
                ),
                if (isOpen && names.length > 1)
                  Padding(
                    padding: const EdgeInsets.only(top: Sp.s, left: Sp.xl),
                    child: Text(
                      [
                        ...names.take(_maxNames),
                        if (names.length > _maxNames)
                          tr('and {0} more', [names.length - _maxNames]),
                      ].join('\n'),
                      style: type.bodySmallMuted,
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

/// Is there where there would be a list otherwise, `empty-state` in Penpot.
class PanelHint extends StatelessWidget {
  const PanelHint({super.key, required this.icon, required this.text});

  final String icon;
  final String text;

  @override
  Widget build(BuildContext context) => Align(
    alignment: Alignment.topCenter,
    child: Padding(
      padding: const EdgeInsets.only(top: 32),
      child: SizedBox(
        width: 200,
        child: Column(
          spacing: Sp.m,
          children: [
            SizedBox.square(
              dimension: 48,
              child: Padding(
                padding: const EdgeInsets.all(Sp.s),
                child: FittedBox(child: PpIcon(icon)),
              ),
            ),
            Text(
              text,
              textAlign: TextAlign.center,
              style: PpTheme.of(context).type.bodySmallMuted,
            ),
          ],
        ),
      ),
    ),
  );
}
