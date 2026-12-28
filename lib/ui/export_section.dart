import 'dart:async';

import 'package:flutter/widgets.dart';

import '../editor/editor_controller.dart';
import '../editor/sync.dart';
import '../format/json_utils.dart';
import '../l10n/l10n.dart';
import '../model/shape.dart';
import '../spec/export_files.dart';
import 'controls.dart';
import 'more_row.dart';
import 'theme.dart';

/// Section “Export”. The settings are on the shape in the file, as in Penpot.
class ExportSection extends StatefulWidget {
  const ExportSection({
    super.key,
    required this.controller,
    required this.onExport,
  });

  final EditorController controller;

  /// Exports the selection with the settings that are on it.
  final FutureOr<void> Function() onExport;

  @override
  State<ExportSection> createState() => _ExportSectionState();
}

class _ExportSectionState extends State<ExportSection> {
  bool _isBusy = false;

  EditorController get controller => widget.controller;

  Future<void> _export() async {
    setState(() => _isBusy = true);
    try {
      await widget.onExport();
    } finally {
      if (mounted) setState(() => _isBusy = false);
    }
  }

  static const List<double> _scales = [0.5, 0.75, 1, 1.5, 2, 3, 4, 6];

  void _set(List<ExportSpec> specs, {String? mergeKey}) =>
      controller.updateSelected(
        tr('Export'),
        (shape) => shape.patched({
          'exports': [for (final spec in specs) spec.json],
        }, touch: syncGroups['exports']),
        mergeKey: mergeKey,
      );

  static String _scale(double value) => '${numberText(value, digits: 2)}x';

  @override
  Widget build(BuildContext context) {
    final shapes = controller.selectedShapes;
    final specs = ExportSpec.of(shapes.first);
    final mixed = shapes.any(
      (Shape shape) => !sameJson(
        shape.json['exports'] ?? const <Object>[],
        shapes.first.json['exports'] ?? const <Object>[],
      ),
    );
    final count = shapes.length;
    return PpSection(
      title: count > 1 ? tr('Export selection') : tr('Export'),
      trailing: PpIconButton(
        icon: 'add',
        label: tr('Add export'),
        onTap: () => _set([if (!mixed) ...specs, ExportSpec.initial]),
      ),
      children: [
        if (mixed)
          MixedRow(
            label: tr('Remove export'),
            onRemove: () => _set(const []),
          )
        else
          for (final (index, spec) in specs.indexed) _row(specs, index, spec),
        if (specs.isNotEmpty || mixed)
          PpButton(
            label: _isBusy
                ? tr('Exporting…')
                : count == 1
                ? tr('Export 1 element')
                : tr('Export {0} elements', [count]),
            onTap: _isBusy ? null : () => unawaited(_export()),
          ),
      ],
    );
  }

  Widget _row(List<ExportSpec> specs, int index, ExportSpec spec) {
    void patch(Json change, {String? mergeKey}) =>
        _set([...specs]..[index] = spec.patched(change), mergeKey: mergeKey);
    return Row(
      spacing: Sp.xs,
      children: [
        Expanded(
          flex: 3,
          child: PpSelect(
            label: tr('Format'),
            value: spec.label,
            selected: spec.type,
            options: () => [
              for (final MapEntry(:key, :value) in ExportSpec.formats.entries)
                PpOption(key, value),
            ],
            onSelected: (option) => patch({'type': option.id}),
          ),
        ),
        if (spec.hasScale)
          Expanded(
            flex: 3,
            child: PpSelect(
              label: tr('Size'),
              value: _scale(spec.scale),
              selected: _scale(spec.scale),
              options: () => [
                for (final value in _scales)
                  PpOption(_scale(value), _scale(value)),
              ],
              onSelected: (option) => patch({
                'scale': double.parse(option.id.replaceFirst('x', '')),
              }),
            ),
          ),
        Expanded(
          flex: 3,
          child: PpTextField(
            value: spec.suffix,
            hint: tr('Suffix'),
            onSubmitted: (text) => patch({'suffix': text.trim()}),
          ),
        ),
        PpIconButton(
          icon: 'remove',
          label: tr('Remove export'),
          onTap: () => _set([...specs]..removeAt(index)),
        ),
      ],
    );
  }
}
