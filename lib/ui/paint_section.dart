import 'dart:async';

import 'package:flutter/widgets.dart';

import '../editor/editor_controller.dart';
import '../editor/image_crop.dart';
import '../editor/paint_edit.dart';
import '../editor/palette.dart';
import '../editor/text_edit.dart';
import '../format/json_utils.dart';
import '../l10n/l10n.dart';
import '../model/shape.dart';
import '../platform/file_gateway.dart';
import 'color_picker.dart';
import 'color_row.dart';
import 'color_tokens.dart';
import 'controls.dart';
import 'more_row.dart';
import 'paint_picker.dart';
import 'selection_kind.dart';
import 'selection_memo.dart';
import 'stroke_options.dart';
import 'theme.dart';

/// Design tab: fills, strokes or shadows of the selection, the topmost entry
/// first. Fills and strokes of a group are those of its content.
class PaintSection extends StatefulWidget {
  const PaintSection({
    super.key,
    required this.controller,
    required this.shapes,
    required this.kind,
    required this.onNotice,
  });

  final EditorController controller;

  /// The selection.
  final List<Shape> shapes;
  final PaintKind kind;

  /// Gets the reason if something was not possible.
  final ValueChanged<String> onNotice;

  /// Whether something in the selection can have a [kind].
  static bool appliesTo(EditorController controller, PaintKind kind) =>
      _ownersIn(controller, kind).isNotEmpty;

  static Iterable<Shape> _ownersIn(
    EditorController controller,
    PaintKind kind,
  ) =>
      (kind == PaintKind.shadow
              ? controller.selectedShapes
              : controller.selectedContent())
          .where(kind.appliesTo);

  @override
  State<PaintSection> createState() => _PaintSectionState();
}

class _PaintSectionState extends State<PaintSection> {
  final SelectionMemo<({List<Json>? entries, String? token})> _memo =
      SelectionMemo();

  /// Shadows whose values are shown.
  final Set<int> _opened = {};

  EditorController get controller => widget.controller;
  List<Shape> get shapes => widget.shapes;
  PaintKind get kind => widget.kind;
  ValueChanged<String> get onNotice => widget.onNotice;

  Iterable<Shape> get _owners => PaintSection._ownersIn(controller, kind);

  /// When typing on the canvas, it is about the fills of the selected text.
  bool get _isMarking =>
      kind == PaintKind.fill && controller.editingTextId != null;

  /// Common entries, `null` for different ones. The first entry can have a
  /// token on its color.
  ({List<Json>? entries, String? token}) get _common => _isMarking
      ? (
          entries: commonTextFills(controller.selectedContents.firstOrNull),
          token: null,
        )
      : _memo.of(controller, () {
          final owners = _owners.toList();
          final token = kind == PaintKind.shadow
              ? null
              : controller.tokens.attachedTo(_colorAttr, of: owners);
          return (
            entries: token?.isMixed ?? false
                ? null
                : sharedPaints(owners, kind),
            token: token?.name,
          );
        });

  List<Json>? get _entries => _common.entries;

  Set<String> get _colorAttr =>
      kind == PaintKind.fill ? const {'fill'} : const {'strokeColor'};

  void _edit(String label, PaintsEdit edit, {String? mergeKey}) {
    if (_isMarking) {
      controller.formatText(label, {
        'fills': edit(_entries ?? const []),
      }, mergeKey: mergeKey);
    } else {
      controller.updateSelected(
        label,
        (shape) => editPaints(shape, kind, edit),
        where: kind.appliesTo,
        content: kind != PaintKind.shadow,
        mergeKey: mergeKey,
      );
    }
  }

  void _patch(
    String label,
    int index,
    Json Function(Json entry) update, {
    String? mergeKey,
  }) => _edit(
    label,
    patchingPaint(index, update),
    mergeKey: mergeKey == null ? null : '$mergeKey-$index',
  );

  String get _title => switch ((kind, SelectionKind.of(shapes))) {
    (PaintKind.fill, SelectionKind.single) => tr('Fill'),
    (PaintKind.fill, SelectionKind.group) => tr('Group fill'),
    (PaintKind.fill, SelectionKind.several) => tr('Selection fill'),
    (PaintKind.stroke, SelectionKind.single) => tr('Stroke'),
    (PaintKind.stroke, SelectionKind.group) => tr('Group stroke'),
    (PaintKind.stroke, SelectionKind.several) => tr('Selection stroke'),
    (PaintKind.shadow, SelectionKind.single) => tr('Shadow'),
    (PaintKind.shadow, SelectionKind.group) => tr('Group shadow'),
    (PaintKind.shadow, SelectionKind.several) => tr('Selection shadows'),
  };

  String get _adding => switch (kind) {
    PaintKind.fill => tr('Add fill'),
    PaintKind.stroke => tr('Add stroke color'),
    PaintKind.shadow => tr('Add shadow'),
  };

  String get _removing => switch (kind) {
    PaintKind.fill => tr('Remove fill'),
    PaintKind.stroke => tr('Remove stroke'),
    PaintKind.shadow => tr('Remove shadow'),
  };

  @override
  Widget build(BuildContext context) {
    final label = kind.label;
    final entries = _entries;
    final full = kind.limit != null && (entries?.length ?? 0) >= kind.limit!;
    return PpSection(
      title: _title,
      // The handle for reordering is in the margin on the left.
      bleeds: true,
      trailing: entries == null
          ? null
          : PpIconButton(
              icon: 'add',
              label: _adding,
              onTap: full ? null : () => _edit(_adding, addingPaint(kind)),
            ),
      children: [
        if (entries == null)
          Padding(
            padding: const EdgeInsets.only(left: Sp.m),
            child: MixedRow(
              label: _removing,
              onRemove: () => _edit(_removing, (_) => const []),
            ),
          )
        else if (entries.length == 1)
          _entry(context, 0, entries.single, movable: false)
        else if (entries.isNotEmpty)
          ReorderableList(
            shrinkWrap: true,
            physics: const NeverScrollableScrollPhysics(),
            itemCount: entries.length,
            onReorderItem: (from, to) =>
                _edit(tr('Reorder {0}', [label]), movingPaint(from, to)),
            itemBuilder: (context, index) => Padding(
              key: ValueKey('${kind.listKey}-$index'),
              padding: EdgeInsets.only(
                bottom: index == entries.length - 1
                    ? 0
                    : kind == PaintKind.stroke
                    ? Sp.m
                    : Sp.xs,
              ),
              child: _entry(context, index, entries[index], movable: true),
            ),
          ),
        if (kind == PaintKind.fill &&
            shapes.every((s) => s.type == ShapeType.frame))
          Padding(
            padding: const EdgeInsets.only(left: Sp.m, top: Sp.s),
            child: PpCheck(
              label: tr('Show in exports'),
              value: shapes.every((s) => s.json['hideFillOnExport'] != true),
              onChanged: (value) => controller.updateSelected(
                tr('Show in exports'),
                (s) =>
                    s.patched({'hideFillOnExport': !value}, touch: kind.touch),
              ),
            ),
          ),
      ],
    );
  }

  Widget _entry(
    BuildContext context,
    int index,
    Json entry, {
    required bool movable,
  }) {
    final hidden = entry['hidden'] == true;
    final options = switch (kind) {
      PaintKind.fill => const <Widget>[],
      PaintKind.stroke => [
        StrokeOptions(
          key: ValueKey('${shapes.map((s) => s.id).join()}-$index'),
          stroke: entry,
          shapes: _owners.toList(),
          tokens: (attrs) => NumberTokens(
            editor: controller.tokens,
            attrs: attrs,
            of: () => _owners,
            onNotice: onNotice,
            onlyFirst: index > 0,
          ),
          onChanged: (label, update, {mergeKey}) =>
              _patch(label, index, update, mergeKey: mergeKey),
        ),
      ],
      PaintKind.shadow =>
        _opened.contains(index) && !hidden
            ? _shadowOptions(index, entry)
            : const <Widget>[],
    };
    final content = Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      spacing: Sp.xs,
      children: [
        Row(
          children: [
            Expanded(
              child: kind == PaintKind.shadow
                  ? _shadowKind(index, entry)
                  : _color(index, entry),
            ),
            const SizedBox(width: Sp.xs),
            if (kind != PaintKind.fill) _visibility(index, entry),
            PpIconButton(
              icon: 'remove',
              label: kind == PaintKind.fill ? tr('Remove color') : _removing,
              onTap: () => _edit(_removing, removingPaint(index)),
            ),
          ],
        ),
        ...options,
      ],
    );
    if (!movable) {
      return Padding(
        padding: const EdgeInsets.only(left: Sp.m),
        child: content,
      );
    }
    return Hover(
      cursor: MouseCursor.defer,
      builder: (context, hovered) => Row(
        crossAxisAlignment: CrossAxisAlignment.start,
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
          Expanded(child: content),
        ],
      ),
    );
  }

  // --- Color or gradient --------------------------------------------------

  Future<void> _pickImage(int index) async {
    try {
      final images = await FileGateway.openImages(multiple: false);
      if (images.isEmpty) return;
      final reference = controller.addImage(images.single);
      _patch(
        tr('Image'),
        index,
        (e) => withImagePaint(e, kind.prefix, reference),
      );
    } on Object catch (error) {
      onNotice('$error');
    }
  }

  /// As in Penpot, tokens only go to the first fill and the first stroke.
  ColorTokens? _tokens(int index) {
    if (_isMarking || kind == PaintKind.shadow) return null;
    final editor = controller.tokens;
    return ColorTokens(
      controller: controller,
      onlyFirst: index > 0,
      applied: () => index > 0 ? null : _common.token,
      onPicked: (token) {
        if (editor.attachTo(token, _colorAttr) case final notice?) {
          onNotice(notice);
        }
      },
      onDetached: (name) => editor.detachFrom(name, _colorAttr),
    );
  }

  /// The color picker follows the document, what it shows depends on the kind
  /// of color.
  void _openPicker(BuildContext anchor, int index, {required bool byToken}) {
    // This goes through the whole page, once is enough.
    final palette = controller.palette;
    final gradients = controller.gradients;
    if (!_isMarking) gradients.open(kind, index);
    unawaited(
      showBeside(
        anchor,
        // The handles of the gradient can still be grabbed on the canvas.
        passes: (global) => gradients.isOver?.call(global) ?? false,
        (context) => ListenableBuilder(
          listenable: controller,
          builder: (context, _) {
            final entries = _entries;
            if (entries == null || index >= entries.length) {
              return const SizedBox.shrink();
            }
            final entry = entries[index];
            return PaintPicker(
              entry: entry,
              prefix: kind.prefix,
              palette: palette,
              tokens: _tokens(index),
              byToken: byToken,
              onLibrary: (item, fileId) => _patch(
                kind.label,
                index,
                (e) => withLibraryColor(e, kind.prefix, item, fileId),
              ),
              onPickImage: () => unawaited(_pickImage(index)),
              image: _image(context, index, entry),
              stop: gradients.stop,
              onStop: (stop) => gradients.stop = stop,
              onChanged: (label, update, {part}) => _patch(
                '${kind.label}: $label',
                index,
                update,
                mergeKey: part == null ? null : '${kind.prefix}-$part',
              ),
            );
          },
        ),
      ).whenComplete(gradients.close),
    );
  }

  Widget _image(BuildContext context, int index, Json entry) {
    final key = '${kind.prefix}Image';
    final only = controller.selectedShapes.singleOrNull;
    return Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        PpCheck(
          label: tr('Keep aspect ratio'),
          value: asJson(entry[key])?['keepAspectRatio'] == true,
          onChanged: (value) => _patch(tr('Aspect ratio'), index, (e) {
            final image = asJson(e[key]);
            return image == null
                ? e
                : {
                    ...e,
                    key: {...image, 'keepAspectRatio': value},
                  };
          }),
        ),
        const SizedBox(height: Sp.s),
        PpButton(
          label: tr('Replace image'),
          onTap: () => unawaited(_pickImage(index)),
        ),
        if (kind == PaintKind.fill &&
            only != null &&
            ImageCropper.canCrop(only) &&
            ImageCropper.indexIn(only) == index) ...[
          const SizedBox(height: Sp.xs),
          PpButton(
            label: tr('Crop image'),
            onTap: () {
              // Otherwise the picker would lie above the canvas.
              Navigator.of(context).pop();
              controller.crop.start(only.id);
            },
          ),
        ],
      ],
    );
  }

  void _setColor(int index, String hex, {String? gesture}) => _patch(
    kind.label,
    index,
    (e) => withColor(e, kind.prefix, color: hex),
    mergeKey: gesture,
  );

  void _setOpacity(int index, double value, {String? mergeKey}) => _patch(
    tr('{0}: opacity', [kind.label]),
    index,
    (e) => withColor(e, kind.prefix, opacity: value),
    mergeKey: mergeKey,
  );

  // --- Shadows ------------------------------------------------------------

  Widget _shadowKind(int index, Json shadow) {
    final options = [
      PpOption('drop-shadow', tr('Drop shadow')),
      PpOption('inner-shadow', tr('Inner shadow')),
    ];
    final style = shadow['style'] as String? ?? 'drop-shadow';
    return MoreRow(
      isOpen: _opened.contains(index),
      onToggle: shadow['hidden'] == true
          ? null
          : () => setState(
              () => _opened.contains(index)
                  ? _opened.remove(index)
                  : _opened.add(index),
            ),
      label: tr('Shadow type'),
      value: options.where((o) => o.id == style).firstOrNull?.label ?? style,
      options: options,
      onSelected: (option) =>
          _patch(tr('Shadow type'), index, (e) => {...e, 'style': option.id}),
    );
  }

  List<Widget> _shadowOptions(int index, Json shadow) {
    final color = asJson(shadow['color']);
    final hex = color?['color'] as String?;
    Widget number(
      int flex,
      String label,
      String text,
      String key, {
      double min = double.negativeInfinity,
    }) => Expanded(
      flex: flex,
      child: PpNumberField(
        label: label,
        text: text,
        value: doubleOr(shadow[key], 0),
        min: min,
        onChanged: (value, {required continuous}) => _patch(
          label,
          index,
          (e) => {...e, key: value},
          mergeKey: continuous ? 'shadow-$key' : null,
        ),
      ),
    );
    return [
      Row(
        spacing: Sp.xs,
        children: [
          number(68, tr('Shadow X'), 'X', 'offsetX'),
          number(104, tr('Shadow blur'), tr('Blur'), 'blur', min: 0),
          number(104, tr('Shadow spread'), tr('Spread'), 'spread'),
        ],
      ),
      Row(
        spacing: Sp.xs,
        children: [
          number(68, tr('Shadow Y'), 'Y', 'offsetY'),
          Expanded(
            flex: 212,
            child: PpColorRow(
              color: parseHexColor(hex, doubleOr(color?['opacity'], 1)),
              hex: hex,
              opacity: (doubleOr(color?['opacity'], 1) * 100).roundToDouble(),
              palette: () => controller.palette,
              onColor: (value, {gesture}) => _patch(
                tr('Shadow color'),
                index,
                (e) => withShadowColor(e, color: value),
                mergeKey: gesture,
              ),
              onOpacity: (value, {required continuous}) => _patch(
                tr('Shadow opacity'),
                index,
                (e) => withShadowColor(e, opacity: value / 100),
                mergeKey: continuous ? 'shadow-opacity' : null,
              ),
            ),
          ),
        ],
      ),
    ];
  }

  /// Color of the library that [entry] comes from.
  LinkedColor? _link(int index, Json entry) {
    final reference = '${kind.prefix}ColorRefId';
    final file = '${kind.prefix}ColorRefFile';
    final id = entry[reference];
    final name = id == null
        ? null
        : controller
              .libraryOf('${entry[file]}')
              .colors
              .where((color) => color.id == id)
              .firstOrNull
              ?.name;
    return name == null
        ? null
        : LinkedColor(
            name: name,
            onDetach: () => _patch(
              tr('Detach'),
              index,
              (e) => {...e}
                ..remove(reference)
                ..remove(file),
            ),
          );
  }

  Widget _color(int index, Json entry) {
    final prefix = kind.prefix;
    final hex = entry['${prefix}Color'] as String?;
    final gradient = gradientOf(entry, prefix);
    return PpColorRow(
      color: parseHexColor(hex),
      hex: gradient == null ? hex : null,
      gradient: gradientSwatch(gradient),
      placeholder: gradient == null
          ? tr('Image')
          : gradient['type'] == 'radial'
          ? tr('Radial gradient')
          : tr('Linear gradient'),
      opacity: (doubleOr(entry['${prefix}Opacity'], 1) * 100).roundToDouble(),
      tokens: _tokens(index),
      link: _link(index, entry),
      onOpen: (anchor, {required byToken}) =>
          _openPicker(anchor, index, byToken: byToken),
      onColor: (value, {gesture}) => _setColor(index, value, gesture: gesture),
      onOpacity: (value, {required continuous}) => _setOpacity(
        index,
        value / 100,
        mergeKey: continuous ? '${kind.prefix}-opacity' : null,
      ),
    );
  }

  Widget _visibility(int index, Json entry) {
    final hidden = entry['hidden'] == true;
    return PpIconButton(
      icon: hidden ? 'hide' : 'shown',
      label: kind == PaintKind.shadow
          ? tr('Toggle shadow')
          : tr('Toggle stroke'),
      onTap: () => _patch(
        hidden ? tr('Show {0}', [kind.label]) : tr('Hide {0}', [kind.label]),
        index,
        (e) => withPaintAttrs(e, {'hidden': !hidden}),
      ),
    );
  }
}
