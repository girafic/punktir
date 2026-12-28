import 'dart:typed_data';

import 'package:flutter/widgets.dart';

import '../editor/expression.dart';
import '../l10n/l10n.dart';
import '../model/shape.dart';
import '../spec/export_files.dart';
import 'controls.dart';
import 'dialogs.dart';
import 'theme.dart';

/// A file that can be exported. Without [spec] it is a page in a common PDF.
typedef ExportItem = ({Shape shape, ExportSpec? spec});

/// Shows what gets exported and lets the user deselect some of it. `null` when
/// canceled. After `exports/assets.cljs` in Penpot.
Future<List<ExportItem>?> askWhatToExport(
  BuildContext context, {
  required String title,
  required List<ExportItem> items,
  required Future<Uint8List> Function(Shape shape) preview,
}) => showPpPopover<List<ExportItem>>(
  context,
  barrier: const Color(0x99000000),
  builder: (context) =>
      ExportDialog(title: title, items: items, preview: preview),
);

class ExportDialog extends StatefulWidget {
  const ExportDialog({
    super.key,
    required this.title,
    required this.items,
    required this.preview,
  });

  final String title;
  final List<ExportItem> items;

  /// Small picture of the element.
  final Future<Uint8List> Function(Shape shape) preview;

  @override
  State<ExportDialog> createState() => _ExportDialogState();
}

class _ExportDialogState extends State<ExportDialog> {
  late final Set<int> _chosen = {
    for (var i = 0; i < widget.items.length; i++) i,
  };

  /// An element can occur several times, it is drawn once.
  final Map<String, Future<Uint8List>> _previews = {};

  void _close([List<ExportItem>? items]) => Navigator.of(context).pop(items);

  void _toggleAll() => setState(() {
    if (_chosen.length == widget.items.length) {
      _chosen.clear();
    } else {
      _chosen.addAll([for (var i = 0; i < widget.items.length; i++) i]);
    }
  });

  @override
  Widget build(BuildContext context) {
    final type = PpTheme.of(context).type;
    final items = widget.items;
    if (items.isEmpty) {
      return PpDialog(
        title: widget.title,
        text:
            tr(
              'There are no elements with export settings. You can add them '
              'in the Design tab under “Export”.',
            ),
        actions: [PpButton(label: tr('Close'), onTap: _close)],
      );
    }
    return PpDialog(
      title: widget.title,
      width: 480,
      actions: [
        PpButton(label: tr('Cancel'), onTap: _close),
        PpButton(
          label: tr('Export'),
          primary: true,
          onTap: _chosen.isEmpty
              ? null
              : () => _close([
                  for (final (index, item) in items.indexed)
                    if (_chosen.contains(index)) item,
                ]),
        ),
      ],
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Semantics(
            checked: _chosen.length == items.length,
            mixed: _chosen.isNotEmpty && _chosen.length < items.length,
            child: GestureDetector(
              behavior: HitTestBehavior.opaque,
              onTap: _toggleAll,
              child: SizedBox(
                height: kControlHeight,
                child: Row(
                  spacing: Sp.s,
                  children: [
                    PpTick(
                      value: _chosen.isEmpty
                          ? false
                          : _chosen.length == items.length
                          ? true
                          : null,
                    ),
                    Expanded(
                      child: Text(
                        tr(
                          '{0} of {1} elements selected',
                          [_chosen.length, items.length],
                        ),
                        style: type.bodySmall,
                      ),
                    ),
                  ],
                ),
              ),
            ),
          ),
          const SizedBox(height: Sp.xs),
          Flexible(
            child: ConstrainedBox(
              constraints: const BoxConstraints(maxHeight: 355),
              child: ListView.builder(
                shrinkWrap: true,
                padding: EdgeInsets.zero,
                itemCount: items.length,
                itemBuilder: (context, index) => _row(context, index),
              ),
            ),
          ),
        ],
      ),
    );
  }

  Widget _row(BuildContext context, int index) {
    final theme = PpTheme.of(context);
    final (:shape, :spec) = widget.items[index];
    final chosen = _chosen.contains(index);
    final size = shape.selrect.size * (spec?.scale ?? 1);
    return Semantics(
      checked: chosen,
      child: GestureDetector(
        behavior: HitTestBehavior.opaque,
        onTap: () =>
            setState(() => chosen ? _chosen.remove(index) : _chosen.add(index)),
        child: SizedBox(
          height: 40,
          child: Row(
            spacing: Sp.s,
            children: [
              PpTick(value: chosen),
              SizedBox(
                width: 32,
                height: 32,
                child: FutureBuilder<Uint8List>(
                  future: _previews[shape.id] ??= widget.preview(shape),
                  builder: (context, snapshot) => switch (snapshot.data) {
                    final data? => Image.memory(
                      data,
                      gaplessPlayback: true,
                      filterQuality: FilterQuality.medium,
                    ),
                    null => const SizedBox.shrink(),
                  },
                ),
              ),
              Expanded(
                child: Text(
                  '${shape.name}${spec?.suffix ?? ''}',
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: theme.type.bodySmall,
                ),
              ),
              if (spec != null) ...[
                if (spec.hasScale)
                  Text(
                    '${formatNumber(size.width)}x${formatNumber(size.height)}',
                    style: theme.type.bodySmallMuted,
                  ),
                SizedBox(
                  width: 44,
                  child: Text(
                    spec.label,
                    textAlign: TextAlign.end,
                    style: theme.type.bodySmallMuted,
                  ),
                ),
              ],
            ],
          ),
        ),
      ),
    );
  }
}
