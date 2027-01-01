import 'package:flutter/foundation.dart';
import 'package:flutter/gestures.dart';
import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_svg/flutter_svg.dart';

import '../l10n/l10n.dart';
import '../platform/key_map.dart';
import 'drop.dart';
import 'text_menu.dart';
import 'theme.dart';
import 'tooltip.dart';

export 'number_field.dart';

/// Shortcut with Cmd on Apple devices, otherwise with Ctrl.
SingleActivator commandKey(LogicalKeyboardKey key, {bool shift = false}) {
  final cmd = usesCmdKey;
  return SingleActivator(key, meta: cmd, control: !cmd, shift: shift);
}

/// Calls [action] after the next frame and makes sure that there is one.
void afterFrame(VoidCallback action) => WidgetsBinding.instance
  ..addPostFrameCallback((_) => action())
  ..ensureVisualUpdate();

class PpIcon extends StatelessWidget {
  const PpIcon(this.name, {super.key, this.color})
    : _drawn = _defaultBox,
      _box = _defaultBox;

  /// Drawn smaller but takes the same amount of space. Penpot calls this size
  /// “s” and uses it in lists, fields and headings.
  const PpIcon.small(this.name, {super.key, this.color})
    : _drawn = 12,
      _box = _defaultBox;

  /// Large, where there is nothing else.
  const PpIcon.sized(this.name, double size, {super.key, this.color})
    : _drawn = size,
      _box = size;

  static const double _defaultBox = 16;

  final String name;
  final Color? color;
  final double _drawn;
  final double _box;

  @override
  Widget build(BuildContext context) => SizedBox.square(
    dimension: _box,
    child: Center(
      child: SvgPicture.asset(
        'assets/icons/$name.svg',
        width: _drawn,
        height: _drawn,
        colorFilter: ColorFilter.mode(
          color ?? PpTheme.of(context).colors.foregroundSecondary,
          BlendMode.srcIn,
        ),
      ),
    ),
  );
}

/// Without a mouse there is no hovering. What only appears then otherwise is
/// always here.
bool get isTouchDevice =>
    defaultTargetPlatform == TargetPlatform.iOS ||
    defaultTargetPlatform == TargetPlatform.android;

/// Builds with the hover state of the mouse.
class Hover extends StatefulWidget {
  const Hover({
    super.key,
    required this.builder,
    this.cursor = SystemMouseCursors.click,
    this.onHover,
    this.onLeave,
  });

  final Widget Function(BuildContext context, bool hovered) builder;
  final MouseCursor cursor;

  /// Is called with its own context as soon as the mouse gets there.
  final ValueChanged<BuildContext>? onHover;
  final VoidCallback? onLeave;

  @override
  State<Hover> createState() => _HoverState();
}

class _HoverState extends State<Hover> {
  bool _hovered = false;

  @override
  Widget build(BuildContext context) => MouseRegion(
    cursor: widget.cursor,
    onEnter: (_) {
      setState(() => _hovered = true);
      widget.onHover?.call(context);
    },
    onExit: (_) {
      setState(() => _hovered = false);
      widget.onLeave?.call();
    },
    child: widget.builder(context, _hovered),
  );
}

class PpButton extends StatelessWidget {
  const PpButton({
    super.key,
    required this.label,
    required this.onTap,
    this.primary = false,
    this.danger = false,
    this.icon,
  });

  final String label;
  final VoidCallback? onTap;
  final bool primary;

  /// In front of the label.
  final String? icon;

  /// Deletes something.
  final bool danger;

  @override
  Widget build(BuildContext context) {
    final colors = PpTheme.of(context).colors;
    return Semantics(
      // Otherwise the button merges with the text beside it.
      container: true,
      button: true,
      enabled: onTap != null,
      child: Hover(
        cursor: onTap == null
            ? SystemMouseCursors.basic
            : SystemMouseCursors.click,
        builder: (context, hovered) => GestureDetector(
          onTap: onTap,
          child: Opacity(
            opacity: onTap == null ? 0.4 : 1,
            child: Container(
              height: kControlHeight,
              padding: const EdgeInsets.symmetric(horizontal: Sp.m),
              decoration: BoxDecoration(
                color: danger
                    ? colors.accentError
                    : !primary
                    ? colors.backgroundTertiary
                    : hovered && onTap != null
                    ? colors.accentTertiary
                    : colors.accentPrimary,
                borderRadius: BorderRadius.circular(8),
              ),
              // Only as wide as necessary, unless the space is fixed.
              child: Center(
                widthFactor: 1,
                child: _content(
                  danger
                      ? colors.staticWhite
                      : primary
                      ? colors.backgroundSecondary
                      : hovered && onTap != null
                      ? colors.accentPrimary
                      : null,
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }

  Widget _content(Color? color) {
    final text = PpHeadline(label, color: color);
    if (icon case final icon?) {
      return Row(
        mainAxisSize: MainAxisSize.min,
        spacing: Sp.xs,
        children: [
          PpIcon(icon, color: color),
          Flexible(child: text),
        ],
      );
    }
    return text;
  }
}

class PpIconButton extends StatelessWidget {
  const PpIconButton({
    super.key,
    required this.icon,
    required this.label,
    required this.onTap,
    this.active = false,
    this.width = kControlHeight,
    this.color,
    this.quarterTurns = 0,
    this.small = false,
  });

  final String icon;

  /// Is there as soon as the mouse rests on the button, and for screen readers.
  final String label;
  final VoidCallback? onTap;
  final bool active;
  final double width;

  /// Color of the icon at rest.
  final Color? color;

  /// Only rotates the icon.
  final int quarterTurns;

  /// See [PpIcon.small].
  final bool small;

  @override
  Widget build(BuildContext context) {
    final colors = PpTheme.of(context).colors;
    return PpTooltip(
      message: label,
      child: Semantics(
        // Otherwise the button merges with the text beside it.
        container: true,
        button: true,
        enabled: onTap != null,
        label: label,
        child: Hover(
          cursor: onTap == null
              ? SystemMouseCursors.basic
              : SystemMouseCursors.click,
          builder: (context, hovered) {
            final lit = hovered && onTap != null;
            final tint = active || lit ? colors.accentPrimary : color;
            return GestureDetector(
              onTap: onTap,
              behavior: HitTestBehavior.opaque,
              child: Container(
                width: width,
                height: kControlHeight,
                alignment: Alignment.center,
                decoration: BoxDecoration(
                  color: active
                      ? colors.backgroundQuaternary
                      : lit
                      ? colors.backgroundTertiary
                      : null,
                  borderRadius: BorderRadius.circular(8),
                ),
                child: Opacity(
                  opacity: onTap == null ? 0.35 : 1,
                  child: RotatedBox(
                    quarterTurns: quarterTurns,
                    child: small
                        ? PpIcon.small(icon, color: tint)
                        : PpIcon(icon, color: tint),
                  ),
                ),
              ),
            );
          },
        ),
      ),
    );
  }
}

/// Tabs in a bar. [leading] and [trailing] are buttons beside them.
class PpTabs<T> extends StatelessWidget {
  const PpTabs({
    super.key,
    required this.tabs,
    required this.value,
    required this.onChanged,
    this.leading,
    this.trailing,
  });

  final List<(T value, String label)> tabs;
  final T value;
  final ValueChanged<T> onChanged;
  final Widget? leading;
  final Widget? trailing;

  @override
  Widget build(BuildContext context) {
    final colors = PpTheme.of(context).colors;
    return Container(
      margin: const EdgeInsets.symmetric(horizontal: Sp.m),
      padding: const EdgeInsets.all(Sp.xxs),
      decoration: BoxDecoration(
        color: colors.backgroundSecondary,
        borderRadius: BorderRadius.circular(8),
      ),
      child: Row(
        spacing: Sp.xxs,
        children: [
          ?leading,
          for (final (tab, label) in tabs)
            Expanded(
              // Long words get more room.
              flex: label.length + 2,
              child: Semantics(
                button: true,
                selected: tab == value,
                child: Hover(
                  builder: (context, hovered) => GestureDetector(
                    behavior: HitTestBehavior.opaque,
                    onTap: () => onChanged(tab),
                    child: Container(
                      height: kControlHeight,
                      alignment: Alignment.center,
                      padding: const EdgeInsets.symmetric(horizontal: Sp.xs),
                      decoration: BoxDecoration(
                        color: tab == value
                            ? colors.backgroundQuaternary
                            : null,
                        borderRadius: BorderRadius.circular(8),
                      ),
                      child: PpHeadline(
                        label,
                        color: tab == value
                            ? colors.accentPrimary
                            : hovered
                            ? colors.foregroundPrimary
                            : null,
                      ),
                    ),
                  ),
                ),
              ),
            ),
          ?trailing,
        ],
      ),
    );
  }
}

/// Row of icons of which at most one is active. The options are value, icon and
/// label for screen readers.
class PpIconChoice extends StatelessWidget {
  const PpIconChoice({
    super.key,
    required this.options,
    required this.value,
    required this.onChanged,
    this.upright = false,
  });

  final List<(String value, String icon, String label)> options;
  final Object? value;
  final ValueChanged<String>? onChanged;

  /// Rotates the icons for the vertical direction.
  final bool upright;

  @override
  Widget build(BuildContext context) {
    final colors = PpTheme.of(context).colors;
    final onChanged = this.onChanged;
    return Align(
      alignment: Alignment.centerLeft,
      widthFactor: 1,
      heightFactor: 1,
      child: DecoratedBox(
        decoration: BoxDecoration(
          color: colors.backgroundTertiary,
          borderRadius: BorderRadius.circular(8),
        ),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            for (final (option, icon, label) in options)
              PpIconButton(
                icon: icon,
                label: label,
                active: option == value,
                quarterTurns: upright ? 1 : 0,
                onTap: onChanged == null ? null : () => onChanged(option),
              ),
          ],
        ),
      ),
    );
  }
}

/// Like [PpIconChoice], but with text and as wide as the space.
class PpTextChoice<T> extends StatelessWidget {
  const PpTextChoice({
    super.key,
    required this.options,
    required this.value,
    required this.onChanged,
  });

  final List<(T value, String label)> options;
  final T value;
  final ValueChanged<T> onChanged;

  @override
  Widget build(BuildContext context) {
    final colors = PpTheme.of(context).colors;
    return DecoratedBox(
      decoration: BoxDecoration(
        color: colors.backgroundTertiary,
        borderRadius: BorderRadius.circular(8),
      ),
      child: Row(
        children: [
          for (final (option, label) in options)
            Expanded(
              child: Semantics(
                button: true,
                selected: option == value,
                child: Hover(
                  builder: (context, hovered) => GestureDetector(
                    behavior: HitTestBehavior.opaque,
                    onTap: () => onChanged(option),
                    child: Container(
                      height: kControlHeight,
                      alignment: Alignment.center,
                      decoration: BoxDecoration(
                        color: option == value
                            ? colors.backgroundQuaternary
                            : null,
                        borderRadius: BorderRadius.circular(8),
                      ),
                      child: PpHeadline(
                        label,
                        color: option == value || hovered
                            ? colors.accentPrimary
                            : null,
                      ),
                    ),
                  ),
                ),
              ),
            ),
        ],
      ),
    );
  }
}

/// Single-line text field based on [EditableText], without Material.
///
/// Applies on Enter and when leaving, Escape discards.
class PpTextField extends StatefulWidget {
  const PpTextField({
    super.key,
    required this.value,
    required this.onSubmitted,
    this.onStep,
    this.leading,
    this.numeric = false,
    this.secret = false,
    this.autofocus = false,
    this.enabled = true,
    this.big = false,
    this.radius = const BorderRadius.all(Radius.circular(8)),
    this.style,
    this.hint = '',
    this.onChanged,
    this.onEnter,
    this.onEscape,
    this.onDone,
    this.scrub,
    this.trailing,
    this.suffix,
    this.height = kControlHeight,
  });

  final double height;
  final String value;
  final ValueChanged<String> onSubmitted;

  /// Dragging sideways changes the value. While typing, only on [leading].
  final PpScrub? scrub;

  /// Button at the end that covers the text, as long as the mouse is on the
  /// field or someone is typing.
  final Widget? trailing;

  /// Always at the end, beside the text.
  final Widget? suffix;

  /// Puts [button] at the end of a field, over what is there.
  static Widget atEnd(BuildContext context, Widget button) => Positioned(
    top: -1,
    right: -1,
    child: DecoratedBox(
      decoration: BoxDecoration(
        color: PpTheme.of(context).colors.backgroundQuaternary,
        borderRadius: BorderRadius.circular(8),
      ),
      child: button,
    ),
  );

  /// Enter leaves the focus in the field then.
  final VoidCallback? onEnter;

  /// Comes after resetting to [value].
  final VoidCallback? onEscape;

  /// Font of the number fields.
  final bool big;
  final BorderRadius radius;
  final TextStyle? style;

  /// Shown in the empty field.
  final String hint;

  /// Every input at once, for a search for example.
  final ValueChanged<String>? onChanged;

  /// Arrow keys up and down, with Shift in steps of ten.
  final ValueChanged<double>? onStep;
  final Widget? leading;
  final bool numeric;

  /// Shows dots instead of the text.
  final bool secret;
  final bool autofocus;
  final bool enabled;
  final VoidCallback? onDone;

  /// Applies an input in progress at once.
  ///
  /// The canvas calls this before every action. Otherwise the change of focus
  /// only arrives afterwards, and the value ends up on the new selection.
  static void commitActive() {
    if (_PpTextAreaState._active?.widget case final area? when area.commits) {
      area.onDone();
    }
    final active = _PpTextFieldState._active;
    active?._submit();
    active?._leave();
  }

  @override
  State<PpTextField> createState() => _PpTextFieldState();
}

/// The on-screen keyboard of a tablet has a Tab key too, but it types a tab
/// there. Here it leads to the next field, like that of a real keyboard.
class TabKeyFormatter extends TextInputFormatter {
  TabKeyFormatter(this.onTab);

  final VoidCallback onTab;

  @override
  TextEditingValue formatEditUpdate(
    TextEditingValue oldValue,
    TextEditingValue newValue,
  ) {
    if (!newValue.text.contains('\t') || oldValue.text.contains('\t')) {
      return newValue;
    }
    afterFrame(onTab);
    return oldValue;
  }
}

/// Dragging on a field that holds a number.
class PpScrub {
  const PpScrub({required this.onStart, required this.onUpdate});

  final VoidCallback onStart;

  /// Gets how far the mouse moved to the right.
  final ValueChanged<double> onUpdate;
}

class _PpTextFieldState extends State<PpTextField>
    implements TextSelectionGestureDetectorBuilderDelegate {
  static _PpTextFieldState? _active;

  /// Text already handed over, until the new value comes back from outside.
  String? _pending;

  late final TextEditingController _controller = TextEditingController(
    text: widget.value,
  );
  final FocusNode _focus = FocusNode();
  late final TextSelectionGestureDetectorBuilder _gestures =
      TextSelectionGestureDetectorBuilder(delegate: this);

  @override
  final GlobalKey<EditableTextState> editableTextKey =
      GlobalKey<EditableTextState>();

  @override
  bool get forcePressEnabled => false;

  @override
  bool get selectionEnabled => widget.enabled;

  @override
  void initState() {
    super.initState();
    _focus.addListener(_onFocusChanged);
    if (widget.autofocus) {
      // `autofocus` of EditableText only works if nothing has the focus yet.
      // Here the canvas almost always has it.
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) _focus.requestFocus();
      });
    }
  }

  @override
  void didUpdateWidget(PpTextField oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.value != oldWidget.value) {
      // While typing, the own text comes back, the cursor stays in place then.
      if (widget.value != _controller.text) _controller.text = widget.value;
      _pending = null;
    }
  }

  void _onFocusChanged() {
    if (_focus.hasFocus) {
      _active = this;
      _controller.selection = TextSelection(
        baseOffset: 0,
        extentOffset: _controller.text.length,
      );
    } else {
      if (identical(_active, this)) _active = null;
      _submit();
      widget.onDone?.call();
    }
    if (mounted) setState(() {});
  }

  void _submit() {
    final text = _controller.text;
    if (text == widget.value || text == _pending) return;
    _pending = text;
    widget.onSubmitted(text);
    // Invalid or limited inputs jump back to the real value.
    afterFrame(() {
      _pending = null;
      if (mounted && _controller.text != widget.value) {
        _controller.text = widget.value;
      }
    });
  }

  void _revert() {
    _controller.text = widget.value;
    _leave();
    widget.onEscape?.call();
  }

  /// The focus goes back to the canvas, so that its shortcuts work again.
  void _leave() =>
      _focus.unfocus(disposition: UnfocusDisposition.previouslyFocusedChild);

  @override
  void dispose() {
    if (identical(_active, this)) _active = null;
    _focus
      ..removeListener(_onFocusChanged)
      ..dispose();
    _controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final theme = PpTheme.of(context);
    final colors = theme.colors;
    final type = theme.type.bodySmall;
    final step = widget.onStep;
    final field = CallbackShortcuts(
      bindings: {
        const SingleActivator(LogicalKeyboardKey.escape): _revert,
        if (step != null) ...{
          const SingleActivator(LogicalKeyboardKey.arrowUp): () => step(1),
          const SingleActivator(LogicalKeyboardKey.arrowDown): () => step(-1),
          const SingleActivator(LogicalKeyboardKey.arrowUp, shift: true): () =>
              step(10),
          const SingleActivator(
            LogicalKeyboardKey.arrowDown,
            shift: true,
          ): () =>
              step(-10),
          const SingleActivator(LogicalKeyboardKey.arrowUp, alt: true): () =>
              step(0.1),
          const SingleActivator(LogicalKeyboardKey.arrowDown, alt: true): () =>
              step(-0.1),
        },
      },
      child: EditableText(
        key: editableTextKey,
        controller: _controller,
        focusNode: _focus,
        readOnly: !widget.enabled,
        style: (widget.style ?? (widget.big ? theme.type.number : type))
            .copyWith(
              color: widget.enabled ? null : colors.foregroundSecondary,
            ),
        cursorColor: colors.accentPrimary,
        backgroundCursorColor: colors.foregroundSecondary,
        // Otherwise the marking would stay on a tablet when someone goes on
        // with another field.
        selectionColor: _focus.hasFocus ? colors.accentBackgroundSelect : null,
        cursorWidth: 1,
        rendererIgnoresPointer: true,
        obscureText: widget.secret,
        keyboardAppearance: colors.brightness,
        inputFormatters: [if (isTouchDevice) TabKeyFormatter(_focus.nextFocus)],
        contextMenuBuilder: ppTextMenu,
        keyboardType: widget.numeric
            ? const TextInputType.numberWithOptions(decimal: true, signed: true)
            : TextInputType.text,
        autocorrect: false,
        enableSuggestions: false,
        onChanged: widget.onChanged,
        // Without a function of its own, the field hands over the focus.
        // Otherwise EditableText would hand over the focus itself, and to
        // nobody. Then all shortcuts would come to nothing until one clicks on
        // the canvas.
        onEditingComplete: () {},
        onSubmitted: (_) =>
            widget.onEnter == null ? _leave() : widget.onEnter!(),
        onTapOutside: (_) => _leave(),
      ),
    );
    final row = Row(
      children: [
        if (widget.leading case final leading?)
          _scrubbed(leading, active: true),
        Expanded(
          child: IgnorePointer(
            // A click still starts typing, see [_scrubbed].
            ignoring: _scrubs,
            child: _gestures.buildGestureDetector(
              behavior: HitTestBehavior.translucent,
              child: Padding(
                padding: EdgeInsets.only(
                  left: widget.leading == null ? Sp.s : 0,
                  right: Sp.xs,
                ),
                child: Align(
                  alignment: Alignment.centerLeft,
                  child: widget.hint.isEmpty
                      ? field
                      : Stack(
                          alignment: Alignment.centerLeft,
                          children: [
                            ValueListenableBuilder<TextEditingValue>(
                              valueListenable: _controller,
                              builder: (context, value, _) => Text(
                                value.text.isEmpty ? widget.hint : '',
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                                style: theme.type.bodySmallMuted,
                              ),
                            ),
                            field,
                          ],
                        ),
                ),
              ),
            ),
          ),
        ),
        ?widget.suffix,
      ],
    );
    final trailing = widget.trailing;
    return Hover(
      cursor: _scrubs
          ? SystemMouseCursors.resizeLeftRight
          : SystemMouseCursors.text,
      builder: (context, hovered) => Container(
        height: widget.height,
        decoration: BoxDecoration(
          color: _focus.hasFocus || !widget.enabled
              ? colors.backgroundPrimary
              : hovered
              ? colors.backgroundQuaternary
              : colors.backgroundTertiary,
          borderRadius: widget.radius,
          border: Border.all(
            color: _focus.hasFocus
                ? colors.accentPrimary
                : widget.enabled
                ? const Color(0x00000000)
                : colors.backgroundQuaternary,
          ),
        ),
        child: Stack(
          clipBehavior: Clip.none,
          fit: StackFit.expand,
          children: [
            Listener(
              onPointerSignal: step == null ? null : _onWheel,
              child: _scrubbed(row, active: _scrubs),
            ),
            if (trailing != null &&
                (hovered || _focus.hasFocus || isTouchDevice))
              PpTextField.atEnd(context, trailing),
          ],
        ),
      ),
    );
  }

  /// Whether dragging anywhere on the field changes the value.
  bool get _scrubs => widget.scrub != null && !_focus.hasFocus;

  /// The same widgets when it is not [active], so that nothing gets lost while
  /// the focus comes.
  Widget _scrubbed(Widget child, {required bool active}) {
    final scrub = widget.scrub;
    if (scrub == null) return child;
    return MouseRegion(
      cursor: active ? SystemMouseCursors.resizeLeftRight : MouseCursor.defer,
      child: GestureDetector(
        behavior: active
            ? HitTestBehavior.opaque
            : HitTestBehavior.deferToChild,
        onTap: active ? _focus.requestFocus : null,
        onHorizontalDragStart: active ? (_) => scrub.onStart() : null,
        onHorizontalDragUpdate: active
            ? (details) => scrub.onUpdate(details.delta.dx)
            : null,
        child: child,
      ),
    );
  }

  /// The mouse wheel changes the value while typing.
  void _onWheel(PointerSignalEvent event) {
    if (event is! PointerScrollEvent || !_focus.hasFocus) return;
    GestureBinding.instance.pointerSignalResolver.register(
      event,
      (event) => widget.onStep?.call(
        (event as PointerScrollEvent).scrollDelta.dy < 0 ? 1 : -1,
      ),
    );
  }
}

/// Search field with a button for filters in front of it, like `search-bar*`
/// with content in Penpot.
class PpFilterField extends StatelessWidget {
  const PpFilterField({
    super.key,
    required this.field,
    required this.label,
    required this.active,
    required this.onFilter,
  });

  /// Corners of the text field beside the button.
  static const BorderRadius fieldRadius = BorderRadius.horizontal(
    right: Radius.circular(8),
  );

  final PpTextField field;

  /// For screen readers.
  final String label;

  /// Something is filtered.
  final bool active;

  /// Gets the context of the button, the menu goes below it.
  final ValueChanged<BuildContext> onFilter;

  @override
  Widget build(BuildContext context) {
    final colors = PpTheme.of(context).colors;
    return Row(
      spacing: 2,
      children: [
        Semantics(
          container: true,
          button: true,
          toggled: active,
          label: label,
          child: Hover(
            builder: (context, hovered) => GestureDetector(
              behavior: HitTestBehavior.opaque,
              onTap: () => onFilter(context),
              child: Container(
                width: kControlHeight,
                height: kControlHeight,
                alignment: Alignment.center,
                decoration: BoxDecoration(
                  color: active || hovered
                      ? colors.backgroundQuaternary
                      : colors.backgroundTertiary,
                  borderRadius: const BorderRadius.horizontal(
                    left: Radius.circular(8),
                    right: Radius.circular(2),
                  ),
                ),
                child: PpIcon(
                  'filter',
                  color: active || hovered ? colors.accentPrimary : null,
                ),
              ),
            ),
          ),
        ),
        Expanded(child: field),
      ],
    );
  }
}

/// Multiline text field without a border that grows with its content.
///
/// Enter starts a new line. Whoever uses it decides what a click beside it
/// does.
class PpTextArea extends StatefulWidget {
  const PpTextArea({
    super.key,
    required this.controller,
    required this.focusNode,
    required this.maxLength,
    required this.onDone,
    required this.onCancel,
    this.minHeight = 0,
    this.maxHeight = double.infinity,
    this.padding = const EdgeInsets.all(Sp.m),
    this.hint = '',
    this.commits = true,
    this.bindings = const {},
  });

  final TextEditingController controller;
  final FocusNode focusNode;
  final int maxLength;
  final double minHeight;

  /// Beyond that, the text in it can be scrolled.
  final double maxHeight;
  final EdgeInsets padding;

  /// Shown in the empty field.
  final String hint;

  /// Whether [PpTextField.commitActive] applies the text. What others see at
  /// once only goes out on explicit request.
  final bool commits;

  /// Further shortcuts in the field.
  final Map<ShortcutActivator, VoidCallback> bindings;

  /// Cmd/Ctrl and Enter, or something else needs the finished state.
  final VoidCallback onDone;

  /// Escape.
  final VoidCallback onCancel;

  @override
  State<PpTextArea> createState() => _PpTextAreaState();
}

class _PpTextAreaState extends State<PpTextArea>
    implements TextSelectionGestureDetectorBuilderDelegate {
  static _PpTextAreaState? _active;

  late final TextSelectionGestureDetectorBuilder _gestures =
      TextSelectionGestureDetectorBuilder(delegate: this);

  @override
  final GlobalKey<EditableTextState> editableTextKey =
      GlobalKey<EditableTextState>();

  @override
  bool get forcePressEnabled => false;

  @override
  bool get selectionEnabled => true;

  @override
  void initState() {
    super.initState();
    _active = this;
    // `autofocus` does not work as long as the canvas has the focus.
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) widget.focusNode.requestFocus();
    });
  }

  @override
  void dispose() {
    if (identical(_active, this)) _active = null;
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final PpTheme(:colors, :type) = PpTheme.of(context);
    final field = EditableText(
      key: editableTextKey,
      controller: widget.controller,
      focusNode: widget.focusNode,
      style: type.bodySmall,
      cursorColor: colors.accentPrimary,
      backgroundCursorColor: colors.foregroundSecondary,
      selectionColor: colors.accentBackgroundSelect,
      cursorWidth: 1,
      maxLines: null,
      keyboardType: TextInputType.multiline,
      keyboardAppearance: colors.brightness,
      inputFormatters: [LengthLimitingTextInputFormatter(widget.maxLength)],
      rendererIgnoresPointer: true,
      contextMenuBuilder: ppTextMenu,
      onTapOutside: (_) {},
    );
    return CallbackShortcuts(
      bindings: {
        const SingleActivator(LogicalKeyboardKey.escape): widget.onCancel,
        commandKey(LogicalKeyboardKey.enter): widget.onDone,
        ...widget.bindings,
      },
      child: Hover(
        cursor: SystemMouseCursors.text,
        builder: (context, _) => _gestures.buildGestureDetector(
          behavior: HitTestBehavior.translucent,
          child: Container(
            constraints: BoxConstraints(
              minHeight: widget.minHeight,
              maxHeight: widget.maxHeight,
            ),
            padding: widget.padding,
            child: widget.hint.isEmpty
                ? field
                : Stack(children: [_hint(type), field]),
          ),
        ),
      ),
    );
  }

  Widget _hint(PpType type) => ValueListenableBuilder(
    valueListenable: widget.controller,
    builder: (context, value, hint) =>
        value.text.isEmpty ? hint! : const SizedBox.shrink(),
    child: IgnorePointer(child: Text(widget.hint, style: type.bodySmallMuted)),
  );
}

/// One of several options, like the choice below Penpot's search.
class PpRadio extends StatelessWidget {
  const PpRadio({
    super.key,
    required this.label,
    required this.selected,
    required this.onTap,
  });

  final String label;
  final bool selected;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final PpTheme(:colors, :type) = PpTheme.of(context);
    return Semantics(
      container: true,
      inMutuallyExclusiveGroup: true,
      checked: selected,
      child: GestureDetector(
        behavior: HitTestBehavior.opaque,
        onTap: onTap,
        child: Row(
          mainAxisSize: MainAxisSize.min,
          spacing: 6,
          children: [
            Container(
              width: Sp.m,
              height: Sp.m,
              padding: const EdgeInsets.all(1),
              decoration: BoxDecoration(
                shape: BoxShape.circle,
                border: Border.all(
                  color: selected
                      ? colors.accentPrimary
                      : colors.foregroundSecondary,
                ),
              ),
              child: selected
                  ? DecoratedBox(
                      decoration: BoxDecoration(
                        shape: BoxShape.circle,
                        color: colors.accentPrimary,
                      ),
                    )
                  : null,
            ),
            Flexible(
              child: Text(
                label,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: selected ? type.bodySmall : type.bodySmallMuted,
              ),
            ),
          ],
        ),
      ),
    );
  }
}

/// Checkbox, `null` means partially.
class PpTick extends StatelessWidget {
  const PpTick({super.key, required this.value});

  final bool? value;

  @override
  Widget build(BuildContext context) {
    final colors = PpTheme.of(context).colors;
    final filled = value ?? true;
    return Container(
      width: 16,
      height: 16,
      decoration: BoxDecoration(
        color: filled ? colors.accentPrimary : colors.backgroundTertiary,
        borderRadius: BorderRadius.circular(4),
        border: Border.all(
          color: filled ? colors.accentPrimary : colors.foregroundSecondary,
        ),
      ),
      child: filled
          ? PpIcon.small(
              value == null ? 'remove' : 'tick',
              color: colors.backgroundSecondary,
            )
          : null,
    );
  }
}

/// Says which mode is on.
class PpBadge extends StatelessWidget {
  const PpBadge(this.label, {super.key});

  final String label;

  @override
  Widget build(BuildContext context) {
    final PpTheme(:colors, :type) = PpTheme.of(context);
    return Container(
      constraints: const BoxConstraints(minWidth: 80),
      height: 20,
      alignment: Alignment.center,
      padding: const EdgeInsets.symmetric(horizontal: Sp.xs),
      decoration: BoxDecoration(
        border: Border.all(color: colors.accentPrimary),
        borderRadius: BorderRadius.circular(6),
      ),
      child: Text(
        label,
        style: type.bodySmall.copyWith(color: colors.accentPrimary),
      ),
    );
  }
}

enum PpNoteKind { plain, info, warning, success, error }

/// Framed hint in a page or dialog, `context-notification` in Penpot.
class PpNote extends StatelessWidget {
  const PpNote(this.text, {super.key, this.kind = PpNoteKind.plain});

  final String text;
  final PpNoteKind kind;

  @override
  Widget build(BuildContext context) {
    final PpTheme(:colors, :type) = PpTheme.of(context);
    final (icon, accent, background) = switch (kind) {
      PpNoteKind.plain => ('msg-neutral', null, colors.backgroundPrimary),
      PpNoteKind.info => ('help', colors.accentInfo, colors.backgroundInfo),
      PpNoteKind.warning => (
        'msg-neutral',
        colors.accentWarning,
        colors.backgroundWarning,
      ),
      PpNoteKind.success => (
        'tick',
        colors.accentSuccess,
        colors.backgroundSuccess,
      ),
      PpNoteKind.error => (
        'delete-text',
        colors.accentError,
        colors.backgroundError,
      ),
    };
    return Container(
      padding: const EdgeInsets.all(Sp.s),
      decoration: BoxDecoration(
        color: background,
        borderRadius: BorderRadius.circular(8),
        border: Border.all(color: accent ?? colors.backgroundQuaternary),
      ),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        spacing: Sp.s,
        children: [
          PpIcon(icon, color: accent ?? colors.foregroundPrimary),
          Expanded(child: Text(text, style: type.bodySmall)),
        ],
      ),
    );
  }
}

/// Checkbox with a label.
class PpCheck extends StatelessWidget {
  const PpCheck({
    super.key,
    required this.label,
    required this.value,
    required this.onChanged,
  });

  final String label;
  final bool value;
  final ValueChanged<bool> onChanged;

  @override
  Widget build(BuildContext context) {
    final theme = PpTheme.of(context);
    return Semantics(
      checked: value,
      child: GestureDetector(
        behavior: HitTestBehavior.opaque,
        onTap: () => onChanged(!value),
        child: Row(
          children: [
            PpTick(value: value),
            const SizedBox(width: Sp.s),
            Expanded(child: Text(label, style: theme.type.bodySmallMuted)),
          ],
        ),
      ),
    );
  }
}

/// Turns something on and off, [value] is `null` if both occur.
class PpSwitch extends StatelessWidget {
  const PpSwitch({
    super.key,
    required this.label,
    required this.value,
    required this.onChanged,
  });

  /// For screen readers.
  final String label;
  final bool? value;
  final ValueChanged<bool> onChanged;

  @override
  Widget build(BuildContext context) {
    final colors = PpTheme.of(context).colors;
    final value = this.value;
    return Semantics(
      container: true,
      toggled: value ?? false,
      label: label,
      child: Hover(
        builder: (context, hovered) => GestureDetector(
          behavior: HitTestBehavior.opaque,
          onTap: () => onChanged(!(value ?? false)),
          child: Container(
            width: 30,
            height: 18,
            padding: const EdgeInsets.all(Sp.xxs),
            alignment: switch (value) {
              true => Alignment.centerRight,
              false => Alignment.centerLeft,
              null => Alignment.center,
            },
            decoration: BoxDecoration(
              color: value ?? true
                  ? colors.accentTertiary
                  : colors.foregroundSecondary,
              borderRadius: BorderRadius.circular(12),
            ),
            child: Container(
              width: 14,
              height: value == null ? 4 : 14,
              decoration: BoxDecoration(
                color: hovered ? colors.staticWhite : colors.accentOff,
                borderRadius: BorderRadius.circular(8),
              ),
            ),
          ),
        ),
      ),
    );
  }
}

/// Area whose fields do not end the editing of a text on the canvas when they
/// get the focus.
class KeepsTextEditing extends StatefulWidget {
  const KeepsTextEditing({super.key, required this.child});

  final Widget child;

  /// Whether [node] is in such an area.
  static bool covers(FocusNode node) =>
      node.ancestors.any((n) => n is _KeepNode);

  @override
  State<KeepsTextEditing> createState() => _KeepsTextEditingState();
}

class _KeepNode extends FocusNode {
  _KeepNode() : super(canRequestFocus: false, skipTraversal: true);
}

class _KeepsTextEditingState extends State<KeepsTextEditing> {
  final _KeepNode _node = _KeepNode();

  @override
  void dispose() {
    _node.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) =>
      Focus(focusNode: _node, child: widget.child);
}

/// Choice from a list that opens below the field, above everything else. With
/// [searchable] there is a search field at the top.
class PpSelect extends StatefulWidget {
  const PpSelect({
    super.key,
    required this.label,
    required this.value,
    required this.options,
    required this.onSelected,
    this.icon,
    this.selected,
    this.listWidth = 0,
    this.searchable = false,
    this.enabled = true,
    this.radius = const BorderRadius.all(Radius.circular(8)),
    this.hint,
    this.emptyNote,
    this.onPreview,
    this.tip = false,
  });

  /// For screen readers.
  final String label;

  /// Label of the current value.
  final String value;

  /// Identifier of the chosen entry, otherwise the label counts.
  final String? selected;

  /// Is in the field instead of [value] when there is little room.
  final String? icon;

  /// Only asked when opening. The list of fonts is long.
  final List<PpOption> Function() options;
  final ValueChanged<PpOption> onSelected;

  /// The list is at least this wide, otherwise like the field.
  final double listWidth;
  final bool searchable;
  final bool enabled;
  final BorderRadius radius;

  /// In the empty search field.
  final String? hint;

  /// Is there if the search finds nothing.
  final String? emptyNote;

  /// Gets the entry the mouse rests on, and `null` when it leaves or the list
  /// closes.
  final ValueChanged<PpOption?>? onPreview;

  /// Shows [label] when the mouse rests on the field.
  final bool tip;

  @override
  State<PpSelect> createState() => _PpSelectState();
}

/// Entry in [PpSelect]. [group] is a heading above the first entry of a group.
class PpOption {
  const PpOption(
    this.id,
    this.label, {
    this.group,
    this.icon,
    this.detail,
    this.gap = false,
  });

  final String id;
  final String label;
  final String? group;
  final String? icon;

  /// Beside the label, less visible.
  final String? detail;

  /// A line separates the entry from the one above it.
  final bool gap;
}

class _PpSelectState extends State<PpSelect> {
  static const double _rowHeight = kControlHeight;

  List<PpOption> _options = const [];
  String _query = '';

  void _toggle(PpDropState drop) {
    if (drop.isOpen) return _close(drop);
    _options = widget.options();
    drop.open();
  }

  /// The search field gives back the focus before it disappears. Otherwise all
  /// keys would come to nothing afterwards.
  void _close(PpDropState drop) {
    if (widget.searchable) PpTextField.commitActive();
    drop.close();
  }

  PpOption? _previewed;

  void _preview(PpOption? option) {
    if (option?.id == _previewed?.id) return;
    _previewed = option;
    widget.onPreview?.call(option);
  }

  void _pick(PpDropState drop, PpOption option) {
    _preview(null);
    _close(drop);
    widget.onSelected(option);
  }

  @override
  Widget build(BuildContext context) => PpDrop(
    width: widget.listWidth,
    enabled: widget.enabled,
    onClosed: () {
      if (widget.searchable) PpTextField.commitActive();
      _query = '';
      _preview(null);
    },
    field: _field,
    list: _list,
  );

  Widget _field(BuildContext context, PpDropState drop) {
    final theme = PpTheme.of(context);
    final colors = theme.colors;
    final field = Semantics(
      button: true,
      enabled: widget.enabled,
      label: widget.label,
      child: Hover(
        cursor: widget.enabled
            ? SystemMouseCursors.click
            : SystemMouseCursors.basic,
        builder: (context, hovered) {
          final lit = (hovered || drop.isOpen) && widget.enabled;
          final tint = lit ? colors.foregroundPrimary : colors.iconDefault;
          return GestureDetector(
            behavior: HitTestBehavior.opaque,
            onTap: widget.enabled ? () => _toggle(drop) : null,
            child: Container(
              height: kControlHeight,
              padding: const EdgeInsets.symmetric(horizontal: 7),
              decoration: BoxDecoration(
                color: !widget.enabled
                    ? colors.backgroundPrimary
                    : lit
                    ? colors.backgroundQuaternary
                    : colors.backgroundTertiary,
                borderRadius: widget.radius,
                border: Border.all(
                  color: widget.enabled
                      ? const Color(0x00000000)
                      : colors.backgroundQuaternary,
                ),
              ),
              child: Row(
                children: [
                  if (widget.icon case final icon?)
                    Expanded(
                      child: Align(
                        alignment: Alignment.centerLeft,
                        child: PpIcon(icon, color: tint),
                      ),
                    )
                  else
                    Expanded(
                      child: Padding(
                        padding: const EdgeInsets.only(left: Sp.xxs),
                        child: Text(
                          widget.value,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: widget.enabled
                              ? theme.type.bodySmall
                              : theme.type.bodySmallMuted,
                        ),
                      ),
                    ),
                  const SizedBox(width: Sp.xs),
                  PpIcon.small('arrow-down', color: tint),
                ],
              ),
            ),
          );
        },
      ),
    );
    return widget.tip ? PpTooltip(message: widget.label, child: field) : field;
  }

  Widget _list(BuildContext context, PpDropState drop) {
    final options = _options;
    final theme = PpTheme.of(context);
    final query = _query.trim().toLowerCase();
    final shown = query.isEmpty
        ? options
        : [
            for (final option in options)
              if (option.label.toLowerCase().contains(query)) option,
          ];
    return PpDropBox(
      height: drop.height,
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          if (widget.searchable)
            Padding(
              padding: const EdgeInsets.fromLTRB(Sp.xs, 0, Sp.xs, Sp.xs),
              child: PpTextField(
                value: _query,
                autofocus: true,
                hint: widget.hint ?? tr('Search'),
                onSubmitted: (_) {},
                onChanged: (text) => setState(() => _query = text),
                leading: const SizedBox.square(
                  dimension: 28,
                  child: Center(child: PpIcon.small('search')),
                ),
              ),
            ),
          Flexible(
            child: ListView.builder(
              shrinkWrap: shown.length < 16,
              padding: EdgeInsets.zero,
              itemCount: shown.length,
              itemBuilder: (context, index) => _row(
                context,
                drop,
                shown[index],
                heading:
                    index == 0 || shown[index - 1].group != shown[index].group
                    ? shown[index].group
                    : null,
              ),
            ),
          ),
          if (shown.isEmpty)
            Padding(
              padding: const EdgeInsets.all(Sp.s),
              child: Text(
                widget.emptyNote ?? tr('Nothing found'),
                style: theme.type.bodySmallMuted,
              ),
            ),
        ],
      ),
    );
  }

  Widget _row(
    BuildContext context,
    PpDropState drop,
    PpOption option, {
    required String? heading,
  }) {
    final theme = PpTheme.of(context);
    final colors = theme.colors;
    final active = widget.selected == null
        ? option.label == widget.value
        : option.id == widget.selected;
    final row = Hover(
      onHover: (_) => _preview(option),
      onLeave: () => _preview(null),
      builder: (context, hovered) => GestureDetector(
        behavior: HitTestBehavior.opaque,
        onTap: () => _pick(drop, option),
        child: Container(
          height: _rowHeight,
          padding: const EdgeInsets.symmetric(horizontal: Sp.s),
          decoration: BoxDecoration(
            color: hovered || active ? colors.backgroundQuaternary : null,
            borderRadius: BorderRadius.circular(8),
          ),
          child: Row(
            spacing: Sp.xs,
            children: [
              if (option.icon case final icon?)
                PpIcon(icon, color: active ? colors.accentPrimary : null),
              Expanded(
                child: Text.rich(
                  TextSpan(
                    text: option.label,
                    children: [
                      if (option.detail case final detail?)
                        TextSpan(
                          text: '  $detail',
                          style: active ? null : theme.type.bodySmallMuted,
                        ),
                    ],
                  ),
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: theme.type.bodySmall.copyWith(
                    color: active ? colors.accentPrimary : null,
                  ),
                ),
              ),
              if (active) PpIcon('tick', color: colors.accentPrimary),
            ],
          ),
        ),
      ),
    );
    if (heading == null && !option.gap) return row;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        if (option.gap)
          Container(
            height: 1,
            margin: const EdgeInsets.symmetric(vertical: Sp.xs),
            color: colors.backgroundQuaternary,
          ),
        if (heading != null)
          Padding(
            padding: const EdgeInsets.fromLTRB(Sp.s, Sp.s, Sp.s, Sp.xs),
            child: PpHeadline(heading),
          ),
        row,
      ],
    );
  }
}

/// Heading of a section with buttons to its right.
class PpSectionTitle extends StatelessWidget {
  const PpSectionTitle({
    super.key,
    required this.title,
    this.trailing,
    this.open = true,
    this.onToggle,
  });

  final String title;
  final Widget? trailing;
  final bool open;

  /// Expands and collapses the section. Without it there is no arrow.
  final VoidCallback? onToggle;

  @override
  Widget build(BuildContext context) {
    final colors = PpTheme.of(context).colors;
    return SizedBox(
      height: kControlHeight,
      child: Row(
        children: [
          Expanded(
            child: onToggle == null
                ? Align(
                    alignment: Alignment.centerLeft,
                    child: Padding(
                      padding: const EdgeInsets.only(left: Sp.xxs),
                      child: PpHeadline(title),
                    ),
                  )
                : Hover(
                    builder: (context, hovered) {
                      final tint = hovered ? colors.foregroundPrimary : null;
                      return GestureDetector(
                        behavior: HitTestBehavior.opaque,
                        onTap: onToggle,
                        child: Row(
                          children: [
                            PpIcon.small(
                              open ? 'arrow-down' : 'arrow-right',
                              color: tint,
                            ),
                            Expanded(child: PpHeadline(title, color: tint)),
                          ],
                        ),
                      );
                    },
                  ),
          ),
          ?trailing,
        ],
      ),
    );
  }
}

/// Section of the design tab, with content it can be collapsed.
class PpSection extends StatefulWidget {
  const PpSection({
    super.key,
    required this.title,
    required this.children,
    this.trailing,
    this.collapsible = true,
    this.bleeds = false,
  });

  final String title;
  final Widget? trailing;
  final List<Widget> children;
  final bool collapsible;

  /// The content reaches the edge of the sidebar on the left.
  final bool bleeds;

  /// 12 on the left as well as on the right, plus the room for the scrollbar on
  /// the right.
  static const EdgeInsets padding = EdgeInsets.only(left: Sp.m, right: 22);

  @override
  State<PpSection> createState() => _PpSectionState();
}

class _PpSectionState extends State<PpSection> {
  bool _open = true;

  /// Sections out of sight get lost, their state should stay.
  String get _slot => tr('Section {0}', [widget.title]);

  void _restore() => _open =
      PageStorage.maybeOf(context)?.readState(context, identifier: _slot)
          as bool? ??
      true;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _restore();
  }

  @override
  void didUpdateWidget(PpSection oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.title != widget.title) {
      _restore();
    } else if (oldWidget.children.isEmpty) {
      // What was just added should be visible.
      _open = true;
    }
  }

  void _toggle() {
    setState(() => _open = !_open);
    PageStorage.maybeOf(context)?.writeState(context, _open, identifier: _slot);
  }

  @override
  Widget build(BuildContext context) => Padding(
    padding: PpSection.padding.copyWith(
      left: widget.bleeds ? 0 : null,
      // There is twice as much below open content as below a heading.
      bottom: _open && widget.children.isNotEmpty ? Sp.l : Sp.s,
    ),
    child: Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      spacing: Sp.xs,
      children: [
        Padding(
          padding: EdgeInsets.only(left: widget.bleeds ? Sp.m : 0),
          child: PpSectionTitle(
            title: widget.title,
            trailing: widget.trailing,
            open: _open,
            onToggle: widget.collapsible && widget.children.isNotEmpty
                ? _toggle
                : null,
          ),
        ),
        if (_open || !widget.collapsible) ...widget.children,
      ],
    ),
  );
}
