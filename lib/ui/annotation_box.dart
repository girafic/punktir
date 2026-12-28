import 'package:flutter/foundation.dart';
import 'package:flutter/widgets.dart';

import '../editor/annotations.dart';
import '../editor/editor_controller.dart';
import '../l10n/l10n.dart';
import '../model/shape.dart';
import 'controls.dart';
import 'dialogs.dart';
import 'theme.dart';

/// Annotation of a component in the design tab, like `component-annotation*` in
/// Penpot. Read-only on copies.
class AnnotationBox extends StatefulWidget {
  const AnnotationBox({
    super.key,
    required this.controller,
    required this.shape,
  });

  final EditorController controller;
  final Shape shape;

  /// Whether there is something to show or write on [shape].
  static bool appliesTo(EditorController controller, Shape shape) =>
      controller.annotations.isCreating(shape) ||
      controller.annotations.of(shape) != null;

  @override
  State<AnnotationBox> createState() => _AnnotationBoxState();
}

class _AnnotationBoxState extends State<AnnotationBox> {
  late final TextEditingController _text = TextEditingController(text: _saved);
  final FocusNode _focus = FocusNode(debugLabel: 'Annotation');
  bool _edits = false;

  AnnotationEditor get _annotations => widget.controller.annotations;

  String get _saved => _annotations.of(widget.shape) ?? '';

  bool get _writes => _edits || _annotations.isCreating(widget.shape);

  static bool get _isTouch =>
      defaultTargetPlatform == TargetPlatform.iOS ||
      defaultTargetPlatform == TargetPlatform.android;

  @override
  void dispose() {
    _annotations.forget(widget.shape);
    _text.dispose();
    _focus.dispose();
    super.dispose();
  }

  void _edit() {
    _text.text = _saved;
    setState(() => _edits = true);
  }

  void _discard() {
    _close();
    _annotations.cancel();
  }

  /// A click beside it saves too, as with every other field here. Without text,
  /// everything stays as it was.
  void _save() {
    if (!_writes) return;
    final text = _text.text;
    if (text.trim().isEmpty) return _discard();
    _close();
    _annotations.write(widget.shape, text);
  }

  Future<void> _delete() async {
    final shape = widget.shape;
    final agreed = await askToDelete(
      context,
      title: tr('Delete annotation'),
      text: tr('Are you sure you want to delete this annotation?'),
    );
    if (agreed) _annotations.write(shape, null);
  }

  void _close() {
    // Back to the canvas, so that its shortcuts work again.
    _focus.unfocus(disposition: UnfocusDisposition.previouslyFocusedChild);
    setState(() => _edits = false);
  }

  @override
  Widget build(BuildContext context) {
    final PpTheme(:colors, :type) = PpTheme.of(context);
    final writes = _writes;
    final open = writes || _annotations.isOpen;
    return TapRegion(
      // Other text fields and the menu in the text belong to it.
      groupId: writes ? EditableText : null,
      onTapOutside: writes ? (_) => _save() : null,
      child: Container(
        decoration: BoxDecoration(
          borderRadius: BorderRadius.circular(8),
          border: Border.all(
            color: writes ? colors.accentPrimary : const Color(0x00000000),
          ),
        ),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Hover(
              builder: (context, hovered) => Container(
                height: kControlHeight,
                decoration: open
                    ? BoxDecoration(
                        border: Border(
                          bottom: BorderSide(
                            color: colors.backgroundQuaternary,
                          ),
                        ),
                      )
                    : null,
                child: Row(
                  children: [
                    Expanded(child: writes ? _heading(type) : _toggle(type)),
                    if (writes)
                      ..._writing()
                    else if (open &&
                        widget.shape.isMainComponent &&
                        (hovered || _isTouch))
                      ..._reading(),
                  ],
                ),
              ),
            ),
            if (writes)
              ..._field(type)
            else if (open)
              Padding(
                padding: const EdgeInsets.all(Sp.m),
                child: Text(_saved, style: type.bodySmall),
              ),
          ],
        ),
      ),
    );
  }

  Widget _heading(PpType type) => Padding(
    padding: const EdgeInsets.only(left: Sp.m),
    child: Text(
      _edits ? tr('Edit annotation') : tr('Create annotation'),
      maxLines: 1,
      overflow: TextOverflow.ellipsis,
      style: type.bodySmallMuted,
    ),
  );

  Widget _toggle(PpType type) {
    final open = _annotations.isOpen;
    return Semantics(
      button: true,
      expanded: open,
      child: GestureDetector(
        behavior: HitTestBehavior.opaque,
        onTap: () => _annotations.isOpen = !open,
        child: Row(
          children: [
            Padding(
              padding: const EdgeInsets.symmetric(horizontal: Sp.xs),
              child: PpIcon.small(open ? 'arrow-down' : 'arrow-right'),
            ),
            Expanded(child: Text(tr('Annotation'), style: type.bodySmallMuted)),
          ],
        ),
      ),
    );
  }

  List<Widget> _writing() => [
    ValueListenableBuilder(
      valueListenable: _text,
      builder: (context, value, _) => PpIconButton(
        icon: 'tick',
        label: tr('Save annotation'),
        onTap: value.text.trim().isEmpty ? null : _save,
      ),
    ),
    PpIconButton(icon: 'close', label: tr('Discard'), onTap: _discard),
  ];

  List<Widget> _reading() => [
    PpIconButton(icon: 'curve', label: tr('Edit annotation'), onTap: _edit),
    PpIconButton(
      icon: 'delete',
      label: tr('Delete annotation'),
      onTap: _delete,
    ),
  ];

  List<Widget> _field(PpType type) => [
    PpTextArea(
      controller: _text,
      focusNode: _focus,
      maxLength: AnnotationEditor.maxLength,
      minHeight: 252,
      onDone: _save,
      onCancel: _discard,
    ),
    Padding(
      padding: const EdgeInsets.only(right: Sp.s, bottom: Sp.s),
      child: ValueListenableBuilder(
        valueListenable: _text,
        builder: (context, value, _) => Text(
          '${value.text.characters.length}/${AnnotationEditor.maxLength}',
          textAlign: TextAlign.right,
          style: type.bodySmallMuted,
        ),
      ),
    ),
  ];
}
