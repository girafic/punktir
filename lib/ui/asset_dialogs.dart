import 'package:flutter/widgets.dart';

import '../editor/editor_controller.dart';
import '../editor/library_editor.dart';
import '../editor/paint_edit.dart';
import '../format/json_utils.dart';
import '../l10n/l10n.dart';
import '../model/library.dart';
import 'color_picker.dart';
import 'controls.dart';
import 'dialogs.dart';
import 'paint_picker.dart';
import 'theme.dart';
import 'typography_fields.dart';

/// Asks for the name of a group. `null` when canceled.
Future<String?> askGroupName(
  BuildContext context, {
  required String title,
  String name = '',
  String? hint,
}) => showPpPopover<String>(
  context,
  barrier: const Color(0x99000000),
  builder: (context) =>
      _GroupNameDialog(title: title, name: name, hint: hint),
);

class _GroupNameDialog extends StatefulWidget {
  const _GroupNameDialog({
    required this.title,
    required this.name,
    required this.hint,
  });

  final String title;
  final String name;

  /// Below the field.
  final String? hint;

  @override
  State<_GroupNameDialog> createState() => _GroupNameDialogState();
}

class _GroupNameDialogState extends State<_GroupNameDialog> {
  late String _name = widget.name;

  void _close([String? name]) => Navigator.of(context).pop(name);

  @override
  Widget build(BuildContext context) {
    final usable = _name.trim().isNotEmpty;
    return PpDialog(
      title: widget.title,
      actions: [
        PpButton(label: tr('Cancel'), onTap: _close),
        PpButton(
          label: widget.title,
          primary: true,
          onTap: usable ? () => _close(_name.trim()) : null,
        ),
      ],
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        spacing: Sp.s,
        children: [
          PpTextField(
            value: widget.name,
            hint: tr('Group name'),
            autofocus: true,
            onChanged: (text) => setState(() => _name = text),
            onSubmitted: (text) => _name = text,
          ),
          if (widget.hint case final hint?)
            Text(hint, style: PpTheme.of(context).type.bodySmallMuted),
        ],
      ),
    );
  }
}

/// Edit a color or gradient of the library. Only “Save” applies it, this way it
/// stays one step for everything that uses it.
class AssetColorEditor extends StatefulWidget {
  const AssetColorEditor({
    super.key,
    required this.controller,
    required this.onSaved,
    this.item,
  });

  final EditorController controller;

  /// The color that changes, `null` for a new one.
  final LibraryItem? item;

  /// Gets the new value.
  final ValueChanged<Json> onSaved;

  @override
  State<AssetColorEditor> createState() => _AssetColorEditorState();
}

class _AssetColorEditorState extends State<AssetColorEditor> {
  late final _palette = widget.controller.palette;

  /// Like a fill, everything for editing exists for that already.
  late Json _entry = {
    'fillColor': ?widget.item?.json['color'],
    'fillColorGradient': ?widget.item?.json['gradient'],
    // Penpot's suggestion for a new color.
    if (widget.item == null) 'fillColor': '#406280',
    'fillOpacity': doubleOr(widget.item?.json['opacity'], 1),
  };

  void _save() {
    final gradient = gradientOf(_entry, 'fill');
    widget.onSaved({
      if (gradient != null)
        'gradient': gradient
      else
        'color': _entry['fillColor'] ?? '#000000',
      'opacity': _entry['fillOpacity'],
    });
    Navigator.of(context).pop();
  }

  @override
  Widget build(BuildContext context) => PaintPicker(
    entry: _entry,
    prefix: 'fill',
    palette: _palette,
    onChanged: (label, update, {part}) =>
        setState(() => _entry = update(_entry)),
    footer: PpButton(
      label: widget.item == null ? tr('Add color') : tr('Save color'),
      primary: true,
      onTap: _save,
    ),
  );
}

/// Name and font of a typography. Here too, only “Save” applies it.
class AssetTypographyEditor extends StatefulWidget {
  const AssetTypographyEditor({
    super.key,
    required this.controller,
    required this.item,
  });

  final EditorController controller;
  final LibraryItem item;

  @override
  State<AssetTypographyEditor> createState() => _AssetTypographyEditorState();
}

class _AssetTypographyEditorState extends State<AssetTypographyEditor> {
  late String _name = widget.item.fullName;
  late Json _attrs = {
    for (final key in LibraryEditor.typographyKeys) key: ?widget.item.json[key],
  };

  void _save() {
    PpTextField.commitActive();
    final assets = widget.controller.assets;
    widget.controller.batch(tr('Edit typography'), () {
      assets.updateTypography(widget.item, _attrs);
      final now = assets.find(AssetKind.typographies, widget.item.id);
      if (now != null) assets.rename(AssetKind.typographies, now, _name);
    });
    Navigator.of(context).pop();
  }

  @override
  Widget build(BuildContext context) => PickerFrame(
    children: [
      PpTextField(
        value: _name,
        hint: tr('Name'),
        onSubmitted: (text) => setState(() {
          if (text.trim().isNotEmpty) _name = text;
        }),
      ),
      const SizedBox(height: Sp.s),
      TypographyFields(
        controller: widget.controller,
        values: {
          ..._attrs,
          for (final key in const ['fontSize', 'lineHeight', 'letterSpacing'])
            key: doubleOr(_attrs[key], 0),
        },
        onChanged: (label, attrs, {mergeKey}) =>
            setState(() => _attrs = {..._attrs, ...attrs}),
      ),
      const SizedBox(height: Sp.m),
      PpButton(label: tr('Save typography'), primary: true, onTap: _save),
    ],
  );
}
