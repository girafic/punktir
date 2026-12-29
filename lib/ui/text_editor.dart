import 'dart:math' as math;

import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';

import '../editor/editor_controller.dart';
import '../editor/shape_factory.dart';
import '../editor/text_edit.dart';
import '../format/html_text.dart';
import '../format/json_utils.dart';
import '../model/matrix2d.dart';
import '../model/shape.dart';
import '../model/text_content.dart';
import '../platform/key_map.dart';
import '../platform/text_clipboard.dart';
import '../render/camera.dart';
import '../render/text_layout.dart';
import '../render/text_style.dart';
import 'controls.dart';
import 'text_keys.dart';
import 'text_menu.dart';
import 'theme.dart';

/// Holds the input and shows it with the styles from the text tree.
class StyledTextController extends TextEditingController {
  StyledTextController({
    required super.text,
    required this.content,
    required this.box,
  });

  /// Current text tree, asked anew with every build.
  final Json Function() content;

  /// Area for gradients, in coordinates of the text editor.
  final Rect Function() box;

  @override
  TextSpan buildTextSpan({
    required BuildContext context,
    TextStyle? style,
    required bool withComposing,
  }) {
    // If the tree does not match the input yet, adapt it here already. The
    // editor wants exactly as many characters as the input has.
    final paragraphs = TextContent.parse(
      editContent(content(), text),
    ).paragraphs;
    final underlined = withComposing && value.isComposingRangeValid
        ? value.composing
        : null;
    final children = <TextSpan>[];
    var offset = 0;

    // The IME input in progress gets underlined, split spans for that.
    void add(String shown, TextStyle runStyle) {
      final start = offset;
      offset += shown.length;
      if (underlined == null ||
          underlined.end <= start ||
          underlined.start >= offset) {
        children.add(TextSpan(text: shown, style: runStyle));
        return;
      }
      final a = math.max(underlined.start - start, 0);
      final b = math.min(underlined.end - start, shown.length);
      if (a > 0) {
        children.add(TextSpan(text: shown.substring(0, a), style: runStyle));
      }
      children.add(
        TextSpan(
          text: shown.substring(a, b),
          style: runStyle.copyWith(decoration: TextDecoration.underline),
        ),
      );
      if (b < shown.length) {
        children.add(TextSpan(text: shown.substring(b), style: runStyle));
      }
    }

    for (final (index, paragraph) in paragraphs.indexed) {
      var runStyle = style ?? const TextStyle();
      for (final span in paragraph.spans) {
        runStyle = spanStyle(span, box(), blended: true);
        // “ß” becomes “SS” in capitals, then the length no longer matches.
        add(
          span.text.length == span.raw.length ? span.text : span.raw,
          runStyle,
        );
      }
      if (index < paragraphs.length - 1) add('\n', runStyle);
    }
    return TextSpan(style: style, children: children);
  }
}

/// Pastes only the words. Text on the canvas is the only place where that makes
/// a difference.
class PastePlainIntent extends Intent {
  const PastePlainIntent(this.cause);

  final SelectionChangedCause cause;
}

/// Text editor directly on the canvas, rotated and scaled like the shape.
///
/// The renderer leaves out the text in the meantime. Every input goes into the
/// document at once, the history combines them into one step.
class CanvasTextEditor extends StatefulWidget {
  const CanvasTextEditor({
    super.key,
    required this.controller,
    required this.shapeId,
    required this.viewportSize,
    required this.onPointer,
    required this.onLeave,
  });

  final EditorController controller;
  final String shapeId;
  final Size viewportSize;

  /// Reports every pointer that goes down in the text. This happens before the
  /// canvas above sees the same pointer.
  final ValueChanged<int> onPointer;

  /// Gives the focus back to the canvas.
  final VoidCallback onLeave;

  @override
  State<CanvasTextEditor> createState() => _CanvasTextEditorState();
}

class _CanvasTextEditorState extends State<CanvasTextEditor>
    implements TextSelectionGestureDetectorBuilderDelegate {
  late final StyledTextController _text;
  final FocusNode _focus = FocusNode(debugLabel: 'Text on the canvas');
  final UndoHistoryController _history = UndoHistoryController();
  late final TextSelectionGestureDetectorBuilder _gestures =
      TextSelectionGestureDetectorBuilder(delegate: this);
  double _keyboard = 0;

  @override
  final GlobalKey<EditableTextState> editableTextKey =
      GlobalKey<EditableTextState>();

  @override
  bool get forcePressEnabled => false;

  @override
  bool get selectionEnabled => true;

  Shape? get _shape => widget.controller.page?[widget.shapeId];

  Json _content() => asJson(_shape?.json['content']) ?? emptyTextContent;

  @override
  void initState() {
    super.initState();
    final text = plainContent(_content());
    _text = StyledTextController(
      text: text,
      content: _content,
      box: () => Offset.zero & (_shape?.selrect.size ?? Size.zero),
    )..selection = TextSelection(baseOffset: 0, extentOffset: text.length);
    _text.addListener(_onSelectionChanged);
    _focus.addListener(_onFocusChanged);
    // `autofocus` does not work as long as the canvas has the focus.
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) _focus.requestFocus();
    });
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final keyboard = MediaQuery.viewInsetsOf(context).bottom;
    if (keyboard > _keyboard) {
      WidgetsBinding.instance.addPostFrameCallback((_) => _avoidKeyboard());
    }
    _keyboard = keyboard;
  }

  /// Moves the view up when the on-screen keyboard covers the text.
  void _avoidKeyboard() {
    final shape = _shape;
    if (!mounted || shape == null) return;
    final camera = widget.controller.camera;
    final bottom = camera.value.toScreen(shape.bounds.bottomLeft).dy;
    final covered = bottom + Sp.xxl - (widget.viewportSize.height - _keyboard);
    if (covered > 0) camera.value = camera.value.panned(Offset(0, -covered));
  }

  /// The design tab shows and changes the style of the selected text.
  void _onSelectionChanged() {
    final selection = _text.selection;
    if (selection.isValid) {
      widget.controller.selectText(selection.start, selection.end);
    }
  }

  void _onFocusChanged() {
    if (_focus.hasFocus) return;
    // When switching to another program, the focus only goes to the root.
    final next = FocusManager.instance.primaryFocus;
    if (next == null || next == FocusManager.instance.rootScope) return;
    if (KeepsTextEditing.covers(next)) return;
    widget.controller.stopTextEditing();
  }

  void _leave() {
    widget.controller.stopTextEditing();
    widget.onLeave();
  }

  /// Text trees since the last change of a style, by their words. This is how
  /// undo and redo of the input bring the styles back.
  final Map<String, Json> _states = {};
  static const int _mostStates = 100;
  Json? _last;
  bool _isStepping = false;

  void _setText(String text, {Json? styled}) {
    final before = _content();
    if (!identical(before, _last)) {
      _states
        ..clear()
        ..[plainContent(before)] = before;
    }
    widget.controller.setText(
      widget.shapeId,
      text,
      styled: styled ?? (_isStepping ? _states[text] : null),
    );
    _states[text] = _last = _content();
    if (_states.length > _mostStates) _states.remove(_states.keys.first);
  }

  /// Undoes or redoes a part of the input.
  void _step(VoidCallback action) {
    _isStepping = true;
    action();
    _isStepping = false;
  }

  /// Puts the selected text on the clipboard with its styles. If [cuts], it
  /// disappears, but not before it is there.
  Future<void> _copy(SelectionChangedCause cause, {required bool cuts}) async {
    final value = _text.value;
    final selection = value.selection;
    final copied = selection.isValid
        ? widget.controller.copyText(
            widget.shapeId,
            selection.start,
            selection.end,
          )
        : null;
    if (copied == null) return;
    await TextClipboard.write(copied.text, html: copied.html);
    if (cuts && mounted && _text.text == value.text) {
      _replace(selection, '', cause);
    }
  }

  /// Text from Penpot or from here keeps its styles, all other text takes those
  /// of the place where it ends up. With [plain] every text does. Of copied
  /// layers only the texts arrive.
  Future<void> _paste(SelectionChangedCause cause, {bool plain = false}) async {
    final controller = widget.controller;
    final (:text, :html) = await TextClipboard.read();
    final selection = _text.selection;
    if (!mounted || !selection.isValid) return;
    final styled = plain
        ? null
        : controller.styledTextIn(text: text, html: html);
    final words = styled != null
        ? plainContent(styled)
        : ((plain ? null : textOfHtml(html)) ?? controller.wordsIn(text))
              .replaceAll(RegExp('\r\n?'), '\n');
    if (words.isEmpty) return;
    if (styled != null) {
      final next = pasteContent(
        _content(),
        selection.start,
        selection.end,
        styled,
      );
      _setText(plainContent(next), styled: next);
    }
    _replace(selection, words, cause);
  }

  void _replace(TextRange range, String words, SelectionChangedCause cause) {
    final field = editableTextKey.currentState;
    if (field == null) return;
    final value = _text.value;
    field.userUpdateTextEditingValue(
      value
          .copyWith(
            selection: TextSelection.collapsed(offset: range.end),
          )
          .replaced(range, words),
      cause,
    );
    if (cause == SelectionChangedCause.toolbar) field.hideToolbar();
  }

  /// First the input goes back step by step, then the history of the document.
  void _undo() {
    if (_history.value.canUndo) {
      _step(_history.undo);
    } else {
      widget.onLeave();
      widget.controller.undo();
    }
  }

  @override
  void dispose() {
    // If the editing ends from outside, for example through the layer list, the
    // shortcuts of the canvas apply again afterwards.
    if (_focus.hasFocus) widget.onLeave();
    _focus
      ..removeListener(_onFocusChanged)
      ..dispose();
    _text
      ..removeListener(_onSelectionChanged)
      ..dispose();
    _history.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => ValueListenableBuilder<Camera>(
    valueListenable: widget.controller.camera,
    builder: (context, camera, _) {
      final shape = _shape;
      if (shape == null) return const SizedBox.shrink();
      return _positioned(context, shape, camera);
    },
  );

  Widget _positioned(BuildContext context, Shape shape, Camera camera) {
    final box = shape.selrect;
    final content = shape.text;
    final first = content.paragraphs.firstOrNull;
    final autoWidth = shape.json['growType'] == 'auto-width';

    // The cursor stays equally thick at every zoom level. Flutter subtracts its
    // space and one pixel of distance from the wrapping width, that is added
    // here.
    final cursorWidth = 1.5 / camera.zoom;
    final slack = autoWidth ? 1.0 : 0.0;
    final width = box.width + slack + cursorWidth + 1;
    final align = first == null ? TextAlign.left : alignOf(first);
    final shift = switch (align) {
      TextAlign.center => -slack / 2,
      TextAlign.right || TextAlign.end => -slack,
      _ => 0.0,
    };

    final matrix =
        Matrix2D(camera.zoom, 0, 0, camera.zoom, camera.pan.dx, camera.pan.dy)
            .multiply(shape.matrix)
            .multiply(Matrix2D(1, 0, 0, 1, box.left + shift, box.top));
    final colors = PpTheme.of(context).colors;
    final span = first?.spans.firstOrNull;

    return Transform(
      transform: Matrix4.fromFloat64List(matrix.toMatrix4()),
      // A layer of its own, so that gradients count from (0, 0).
      child: RepaintBoundary(
        child: Listener(
          behavior: HitTestBehavior.opaque,
          onPointerDown: (event) => widget.onPointer(event.pointer),
          child: CustomPaint(
            painter: _MarkerPainter(shape, Offset(-shift, 0)),
            child: SizedBox(
              width: width,
              height: box.height,
              child: OverflowBox(
                alignment: switch (content.verticalAlign) {
                  'center' => Alignment.centerLeft,
                  'bottom' => Alignment.bottomLeft,
                  _ => Alignment.topLeft,
                },
                minHeight: 0,
                maxHeight: double.infinity,
                child: CallbackShortcuts(
                  bindings: {
                    const SingleActivator(LogicalKeyboardKey.escape): _leave,
                    commandKey(LogicalKeyboardKey.enter): _leave,
                    commandKey(LogicalKeyboardKey.keyZ): _undo,
                    commandKey(LogicalKeyboardKey.keyZ, shift: true): () =>
                        _step(_history.redo),
                    commandKey(LogicalKeyboardKey.keyV, shift: true): () =>
                        _paste(SelectionChangedCause.keyboard, plain: true),
                  },
                  child: Focus(
                    canRequestFocus: false,
                    skipTraversal: true,
                    onKeyEvent: (_, event) =>
                        onTextStyleKey(
                          widget.controller,
                          event,
                          pressedModifiers,
                          (_) {},
                        )
                        ? KeyEventResult.handled
                        : KeyEventResult.ignored,
                    child: _gestures.buildGestureDetector(
                      behavior: HitTestBehavior.translucent,
                      child: Actions(
                        actions: {
                          PasteTextIntent: CallbackAction<PasteTextIntent>(
                            onInvoke: (intent) => _paste(intent.cause),
                          ),
                          PastePlainIntent: CallbackAction<PastePlainIntent>(
                            onInvoke: (intent) =>
                                _paste(intent.cause, plain: true),
                          ),
                          CopySelectionTextIntent:
                              CallbackAction<CopySelectionTextIntent>(
                                onInvoke: (intent) => _copy(
                                  intent.cause,
                                  cuts: intent.collapseSelection,
                                ),
                              ),
                        },
                        child: EditableText(
                          key: editableTextKey,
                          controller: _text,
                          focusNode: _focus,
                          undoController: _history,
                          style: span == null
                              ? const TextStyle()
                              : spanStyle(
                                  span,
                                  Offset.zero & box.size,
                                  blended: true,
                                ),
                          strutStyle: StrutStyle.disabled,
                          // The system-wide text size does not apply to the
                          // document.
                          textScaler: TextScaler.noScaling,
                          textAlign: align,
                          textDirection: first?.rtl ?? false
                              ? TextDirection.rtl
                              : TextDirection.ltr,
                          maxLines: null,
                          keyboardType: TextInputType.multiline,
                          keyboardAppearance: colors.brightness,
                          cursorColor: colors.accentTertiary,
                          backgroundCursorColor: colors.foregroundSecondary,
                          selectionColor: colors.accentTertiary.withValues(
                            alpha: 0.3,
                          ),
                          cursorWidth: cursorWidth,
                          rendererIgnoresPointer: true,
                          contextMenuBuilder: (context, field) => ppTextMenu(
                            context,
                            field,
                            onCopy: ({required cuts}) => _copy(
                              SelectionChangedCause.toolbar,
                              cuts: cuts,
                            ),
                            onPaste: () =>
                                _paste(SelectionChangedCause.toolbar),
                          ),
                          scrollPhysics: const NeverScrollableScrollPhysics(),
                          clipBehavior: Clip.none,
                          autocorrect: false,
                          enableSuggestions: false,
                          smartDashesType: SmartDashesType.disabled,
                          smartQuotesType: SmartQuotesType.disabled,
                          onChanged: _setText,
                          // The canvas decides what a click beside it does.
                          onTapOutside: (_) {},
                        ),
                      ),
                    ),
                  ),
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}

/// Bullets of a list. The editor itself knows none.
class _MarkerPainter extends CustomPainter {
  _MarkerPainter(this.shape, this.origin);

  final Shape shape;
  final Offset origin;

  @override
  void paint(Canvas canvas, Size size) {
    if (!shape.text.paragraphs.any((p) => p.isListItem)) return;
    // Gradients count from the corner of the text box.
    final local = shape.selrect.topLeft;
    canvas
      ..save()
      ..translate(origin.dx - local.dx, origin.dy - local.dy);
    TextLayout.build(shape).drawMarkers(canvas, local);
    canvas.restore();
  }

  @override
  bool shouldRepaint(_MarkerPainter oldDelegate) =>
      !identical(shape, oldDelegate.shape) || origin != oldDelegate.origin;
}
