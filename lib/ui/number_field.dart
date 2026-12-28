import 'package:flutter/widgets.dart';

import '../editor/expression.dart';
import '../editor/token_editor.dart';
import '../editor/token_values.dart';
import '../l10n/l10n.dart';
import '../model/shape.dart';
import '../model/tokens.dart';
import '../platform/held_keys.dart';
import 'controls.dart';
import 'drop.dart';
import 'theme.dart';
import 'tooltip.dart';

/// Connects a number field to the design tokens, `numeric-input-wrapper*` in
/// Penpot.
class NumberTokens {
  const NumberTokens({
    required this.editor,
    required this.attrs,
    required this.onNotice,
    this.of,
    this.onlyFirst = false,
  });

  final TokenEditor editor;

  /// What the field sets, as in `appliedTokens`.
  final Set<String> attrs;

  /// Gets the reason if something was not possible.
  final ValueChanged<String> onNotice;

  /// Shapes that the field is about, otherwise the selected ones.
  final Iterable<Shape> Function()? of;

  /// Tokens only go to the first stroke. This one is another.
  final bool onlyFirst;

  ({String? name, bool isMixed}) get attached => onlyFirst
      ? (name: null, isMixed: false)
      : editor.attachedTo(attrs, of: of?.call());

  List<(TokenType, List<ResolvedToken>)> get groups => editor.usableFor(attrs);

  void pick(DesignToken token) {
    if (token.name == attached.name) return;
    if (editor.attachTo(token, attrs) case final notice?) onNotice(notice);
  }

  void detach(String name) => editor.detachFrom(name, attrs);
}

/// Number field with an icon or a short form. Dragging on it changes the value
/// continuously, with Shift in steps of ten and with Ctrl in tenths.
class PpNumberField extends StatefulWidget {
  const PpNumberField({
    super.key,
    required this.label,
    required this.value,
    required this.onChanged,
    this.icon,
    this.text,
    this.bare = false,
    this.min = double.negativeInfinity,
    this.max = double.infinity,
    this.step = 1,
    this.enabled = true,
    this.discrete = false,
    this.empty,
    this.radius = const BorderRadius.all(Radius.circular(8)),
    this.onCleared,
    this.tokens,
    this.choices = const [],
  });

  final String label;
  final String? icon;

  /// Short form instead of an icon, without both [label] is there.
  final String? text;

  /// Nothing in front of the number.
  final bool bare;

  /// `null` stands for different values in the selection.
  final double? value;

  /// [continuous] is set while dragging, it becomes one undo step then.
  final void Function(double value, {required bool continuous}) onChanged;
  final double min;
  final double max;

  /// Step for arrow keys and dragging.
  final double step;
  final bool enabled;
  final BorderRadius radius;

  /// Is in the field as long as [value] is missing.
  final String? empty;

  /// Is called when someone empties the field.
  final VoidCallback? onCleared;

  /// Every value counts on its own: dragging does not work because it would
  /// apply all the values in between.
  final bool discrete;

  /// Offers design tokens and shows the one that sets the value.
  final NumberTokens? tokens;

  /// Common values that a list below the field offers.
  final List<double> choices;

  @override
  State<PpNumberField> createState() => _PpNumberFieldState();
}

class _PpNumberFieldState extends State<PpNumberField> {
  /// Seven columns of the sidebar, like `--seven-columns-width`.
  static const double _listWidth = 248;

  double _dragStart = 0;
  double _dragDelta = 0;

  /// Typed after a brace, only matching tokens are there then.
  String _query = '';

  /// Token chosen with the arrow keys.
  String? _marked;

  void _emit(double value, {bool continuous = false}) {
    final next = value.clamp(widget.min, widget.max);
    if (next != widget.value) widget.onChanged(next, continuous: continuous);
  }

  void _onSubmitted(String text) {
    if (text.trim().isEmpty && widget.value != null) widget.onCleared?.call();
    final value = evaluateExpression(text);
    if (value != null) _emit(value);
  }

  // --- Tokens ---------------------------------------------------------------

  List<(TokenType, List<ResolvedToken>)> _matching(NumberTokens tokens) {
    final query = _query.toLowerCase();
    return [
      for (final (type, all) in tokens.groups)
        if ([
              for (final token in all)
                if (token.token.name.toLowerCase().contains(query)) token,
            ]
            case final found when found.isNotEmpty)
          (type, found),
    ];
  }

  /// `{` opens the list and `}` applies the name in between.
  void _onTyped(PpDropState drop, NumberTokens tokens, String text) {
    final start = text.lastIndexOf('{');
    if (start < 0) return;
    final typed = text.substring(start + 1);
    if (typed.endsWith('}')) {
      final name = typed.substring(0, typed.length - 1).trim();
      drop.close();
      for (final (_, all) in tokens.groups) {
        for (final token in all) {
          if (token.token.name == name) return _pick(drop, tokens, token.token);
        }
      }
      return;
    }
    setState(() {
      _query = typed.trim();
      _marked = null;
    });
    drop.open();
  }

  void _pick(PpDropState drop, NumberTokens tokens, DesignToken token) {
    drop.close();
    // What was typed for the search is not a value.
    PpTextField.commitActive();
    tokens.pick(token);
  }

  void _pickMarked(PpDropState drop, NumberTokens tokens) {
    final all = [for (final (_, found) in _matching(tokens)) ...found];
    if (all.isEmpty) return drop.close();
    final token = all.where((t) => t.token.name == _marked).firstOrNull;
    _pick(drop, tokens, (token ?? all.first).token);
  }

  void _mark(NumberTokens tokens, int step) {
    final names = [
      for (final (_, found) in _matching(tokens))
        for (final token in found) token.token.name,
    ];
    if (names.isEmpty) return;
    final now = _marked == null ? -1 : names.indexOf(_marked!);
    final next = now < 0 ? (step > 0 ? 0 : -1) : now + step;
    setState(() => _marked = names[next % names.length]);
  }

  // --- View -----------------------------------------------------------------

  @override
  Widget build(BuildContext context) {
    final tokens = widget.tokens;
    if (widget.choices.isNotEmpty) {
      return _framed(
        PpDrop(
          enabled: widget.enabled,
          field: (context, drop) => _field(drop, null, isMixed: false),
          list: _choiceList,
        ),
      );
    }
    if (tokens == null) return _framed(_field(null, null, isMixed: false));
    final (:name, :isMixed) = tokens.attached;
    if (name == null && tokens.groups.isEmpty) {
      return _framed(_field(null, null, isMixed: isMixed));
    }
    return _framed(
      PpDrop(
        width: _listWidth,
        enabled: widget.enabled && !tokens.onlyFirst,
        onClosed: () => setState(() {
          _query = '';
          _marked = null;
        }),
        field: (context, drop) => name == null
            ? _field(drop, tokens, isMixed: isMixed)
            : _tokenField(context, drop, tokens, name),
        list: (context, drop) => TokenOptions(
          groups: _matching(tokens),
          height: drop.height,
          applied: name,
          marked: _marked,
          note: tokens.groups.isEmpty
              ? tr('No applicable tokens in active sets or themes.')
              : tr('No matches found.'),
          onPicked: (token) => _pick(drop, tokens, token),
        ),
      ),
    );
  }

  Widget _choiceList(BuildContext context, PpDropState drop) {
    final PpTheme(:colors, :type) = PpTheme.of(context);
    return PpDropBox(
      height: drop.height,
      child: ListView(
        shrinkWrap: true,
        padding: EdgeInsets.zero,
        children: [
          for (final choice in widget.choices)
            Hover(
              builder: (context, hovered) => GestureDetector(
                behavior: HitTestBehavior.opaque,
                onTap: () {
                  drop.close();
                  PpTextField.commitActive();
                  _emit(choice);
                },
                child: Container(
                  height: kControlHeight,
                  padding: const EdgeInsets.symmetric(horizontal: Sp.s),
                  decoration: BoxDecoration(
                    color: hovered ? colors.backgroundQuaternary : null,
                    borderRadius: BorderRadius.circular(8),
                  ),
                  child: Row(
                    children: [
                      Expanded(
                        child: Text(
                          formatNumber(choice),
                          style: type.bodySmall.copyWith(
                            color: choice == widget.value
                                ? colors.accentPrimary
                                : null,
                          ),
                        ),
                      ),
                      if (choice == widget.value)
                        PpIcon.small('tick', color: colors.accentPrimary),
                    ],
                  ),
                ),
              ),
            ),
        ],
      ),
    );
  }

  Widget _framed(Widget field) => PpTooltip(
    message: widget.label,
    child: Semantics(label: widget.label, child: field),
  );

  Widget _field(
    PpDropState? drop,
    NumberTokens? tokens, {
    required bool isMixed,
  }) {
    final value = isMixed ? null : widget.value;
    final start = value ?? 0;
    final canStep = widget.enabled && value != null;
    final canPick = drop != null && tokens != null && widget.enabled;
    final isOpen = tokens != null && (drop?.isOpen ?? false);
    return PpTextField(
      value: value == null ? widget.empty ?? tr('Mixed') : formatNumber(value),
      numeric: true,
      big: value != null,
      radius: widget.radius,
      enabled: widget.enabled,
      onSubmitted: _onSubmitted,
      onChanged: canPick && !tokens.onlyFirst
          ? (text) => _onTyped(drop, tokens, text)
          : null,
      onEnter: isOpen ? () => _pickMarked(drop!, tokens!) : null,
      onEscape: drop?.close,
      onStep: isOpen
          ? (delta) => _mark(tokens!, delta > 0 ? -1 : 1)
          : canStep
          ? (delta) => _emit(
              start + delta * widget.step,
              continuous: !widget.discrete,
            )
          : null,
      scrub: !canStep || widget.discrete || isOpen
          ? null
          : PpScrub(
              onStart: () {
                _dragStart = start;
                _dragDelta = 0;
              },
              onUpdate: (delta) {
                _dragDelta += delta;
                final keys = HeldKeys.instance;
                final factor = keys.isShiftPressed
                    ? 10
                    : keys.isCommandPressed
                    ? 0.1
                    : 1;
                _emit(
                  _dragStart +
                      _dragDelta.roundToDouble() * factor * widget.step,
                  continuous: true,
                );
              },
            ),
      leading: _leading(context),
      suffix: widget.choices.isEmpty
          ? null
          : Hover(
              builder: (context, hovered) => GestureDetector(
                behavior: HitTestBehavior.opaque,
                onTap: widget.enabled ? drop?.toggle : null,
                child: SizedBox(
                  width: Sp.xxl,
                  height: kControlHeight,
                  child: Center(
                    child: PpIcon.small(
                      'arrow-down',
                      color: hovered
                          ? PpTheme.of(context).colors.foregroundPrimary
                          : null,
                    ),
                  ),
                ),
              ),
            ),
      trailing: !canPick
          ? null
          : PpIconButton(
              icon: 'tokens',
              label: tokens.onlyFirst
                  ? tr(
                      'Design tokens can only be applied to the first fill or '
                      'stroke in the list.',
                    )
                  : tr('Open token list'),
              onTap: tokens.onlyFirst ? null : drop.toggle,
            ),
    );
  }

  Widget? _leading(BuildContext context) {
    if (widget.bare) return null;
    if (widget.icon case final icon?) {
      return SizedBox(
        width: 26,
        height: kControlHeight,
        child: Align(
          alignment: Alignment.centerLeft,
          child: Padding(
            padding: const EdgeInsets.only(left: Sp.xs),
            child: PpIcon.small(icon),
          ),
        ),
      );
    }
    return Container(
      constraints: const BoxConstraints(minWidth: 26, maxWidth: 66),
      height: kControlHeight,
      padding: const EdgeInsets.symmetric(horizontal: 6),
      child: Align(
        widthFactor: 1,
        child: Text(
          widget.text ?? widget.label,
          maxLines: 1,
          overflow: TextOverflow.ellipsis,
          style: PpTheme.of(context).type.bodySmallMuted,
        ),
      ),
    );
  }

  /// The value comes from a token, `token-field*` in Penpot.
  Widget _tokenField(
    BuildContext context,
    PpDropState drop,
    NumberTokens tokens,
    String name,
  ) {
    final colors = PpTheme.of(context).colors;
    final leading = _leading(context);
    final value = widget.value;
    return Hover(
      cursor: MouseCursor.defer,
      builder: (context, hovered) => Container(
        height: kControlHeight,
        decoration: BoxDecoration(
          color: !widget.enabled
              ? colors.backgroundPrimary
              : hovered
              ? colors.backgroundQuaternary
              : colors.backgroundTertiary,
          borderRadius: widget.radius,
          border: Border.all(
            color: widget.enabled
                ? const Color(0x00000000)
                : colors.backgroundQuaternary,
          ),
        ),
        child: Stack(
          clipBehavior: Clip.none,
          fit: StackFit.expand,
          children: [
            Row(
              children: [
                leading ?? const SizedBox(width: Sp.xs),
                Expanded(
                  child: Align(
                    alignment: Alignment.centerLeft,
                    child: TokenPill(
                      label: value == null
                          ? tokens.editor.resolved[name]?.label ?? '--'
                          : formatNumber(value),
                      message: tokens.editor.troubleWith(name) ?? name,
                      isBroken: tokens.editor.troubleWith(name) != null,
                      onTap: widget.enabled ? drop.toggle : null,
                    ),
                  ),
                ),
                const SizedBox(width: Sp.xs),
              ],
            ),
            if (widget.enabled && !drop.isOpen && (hovered || isTouchDevice))
              PpTextField.atEnd(
                context,
                PpIconButton(
                  icon: 'broken-link',
                  label: tr('Detach token'),
                  onTap: () => tokens.detach(name),
                ),
              ),
          ],
        ),
      ),
    );
  }
}

/// Value of a token inside a field.
class TokenPill extends StatelessWidget {
  const TokenPill({
    super.key,
    required this.label,
    required this.message,
    required this.isBroken,
    required this.onTap,
  });

  final String label;

  /// Name of the token, or why it has no effect.
  final String message;
  final bool isBroken;
  final VoidCallback? onTap;

  @override
  Widget build(BuildContext context) {
    final PpTheme(:colors, :type) = PpTheme.of(context);
    final plain = isBroken || onTap == null;
    return PpTooltip(
      message: message,
      child: Semantics(
        container: true,
        button: true,
        enabled: onTap != null,
        label: message,
        child: Hover(
          cursor: onTap == null
              ? SystemMouseCursors.basic
              : SystemMouseCursors.click,
          builder: (context, hovered) {
            final lit = hovered && !plain;
            return GestureDetector(
              behavior: HitTestBehavior.opaque,
              onTap: onTap,
              child: Stack(
                clipBehavior: Clip.none,
                children: [
                  Container(
                    height: 24,
                    padding: const EdgeInsets.symmetric(horizontal: 6),
                    decoration: BoxDecoration(
                      color: lit
                          ? colors.tokenBackground
                          : plain
                          ? null
                          : colors.backgroundTertiary,
                      borderRadius: BorderRadius.circular(6),
                      border: Border.all(
                        color: lit
                            ? colors.tokenForeground
                            : colors.tokenBorder,
                      ),
                    ),
                    child: Align(
                      widthFactor: 1,
                      child: Text(
                        label,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: type.code.copyWith(
                          color: lit
                              ? colors.foregroundPrimary
                              : plain
                              ? colors.foregroundSecondary
                              : colors.tokenForeground,
                        ),
                      ),
                    ),
                  ),
                  if (isBroken)
                    Positioned(
                      right: -2,
                      top: -2,
                      child: Container(
                        width: 10,
                        height: 10,
                        decoration: BoxDecoration(
                          shape: BoxShape.circle,
                          color: colors.foregroundError,
                          border: Border.all(
                            color: colors.backgroundPrimary,
                            width: 2,
                          ),
                        ),
                      ),
                    ),
                ],
              ),
            );
          },
        ),
      ),
    );
  }
}

/// Tokens to choose from, by kind and with their value,
/// `options-dropdown*` in Penpot.
class TokenOptions extends StatefulWidget {
  const TokenOptions({
    super.key,
    required this.groups,
    required this.height,
    required this.onPicked,
    required this.note,
    this.applied,
    this.marked,
    this.header,
  });

  final List<(TokenType, List<ResolvedToken>)> groups;

  /// At most this high.
  final double height;
  final ValueChanged<DesignToken> onPicked;

  /// Is there instead of tokens if there are none.
  final String note;

  /// Names of the tokens that are attached now and chosen with the keys.
  final String? applied;
  final String? marked;

  /// Stays at the top.
  final Widget? header;

  @override
  State<TokenOptions> createState() => _TokenOptionsState();
}

class _TokenOptionsState extends State<TokenOptions> {
  static const double _row = kControlHeight;

  final ScrollController _scroll = ScrollController();

  @override
  void didUpdateWidget(TokenOptions oldWidget) {
    super.didUpdateWidget(oldWidget);
    final marked = widget.marked;
    if (marked == null || marked == oldWidget.marked) return;
    // The chosen one has to be visible.
    var top = 0.0;
    for (final (index, (_, tokens)) in widget.groups.indexed) {
      top += _row + (index == 0 ? 0 : _gap);
      final at = tokens.indexWhere((token) => token.token.name == marked);
      if (at < 0) {
        top += tokens.length * _row;
        continue;
      }
      top += at * _row;
      break;
    }
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted || !_scroll.hasClients) return;
      final ScrollPosition(:pixels, :viewportDimension) = _scroll.position;
      if (top < pixels) {
        _scroll.jumpTo(top);
      } else if (top + _row > pixels + viewportDimension) {
        _scroll.jumpTo(top + _row - viewportDimension);
      }
    });
  }

  @override
  void dispose() {
    _scroll.dispose();
    super.dispose();
  }

  /// Line between two kinds.
  static const double _gap = 9;

  @override
  Widget build(BuildContext context) {
    final PpTheme(:colors, :type) = PpTheme.of(context);
    // A large library has thousands, only those in sight are built.
    final rows = <Object>[
      for (final (index, (kind, tokens)) in widget.groups.indexed) ...[
        if (index > 0) _gap,
        kind,
        ...tokens,
      ],
    ];
    return PpDropBox(
      height: widget.height,
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          ?widget.header,
          if (rows.isEmpty)
            Padding(
              padding: const EdgeInsets.all(Sp.s),
              child: Text(widget.note, style: type.bodySmallMuted),
            )
          else
            Flexible(
              child: ListView.builder(
                controller: _scroll,
                shrinkWrap: rows.length < 16,
                padding: EdgeInsets.zero,
                itemCount: rows.length,
                itemBuilder: (context, index) => switch (rows[index]) {
                  final TokenType kind => Container(
                    height: _row,
                    alignment: Alignment.centerLeft,
                    padding: const EdgeInsets.symmetric(horizontal: Sp.s),
                    child: PpHeadline(kind.plural),
                  ),
                  final ResolvedToken token => _option(context, token),
                  _ => Container(
                    height: 1,
                    margin: const EdgeInsets.symmetric(vertical: Sp.xs),
                    color: colors.backgroundQuaternary,
                  ),
                },
              ),
            ),
        ],
      ),
    );
  }

  Widget _option(BuildContext context, ResolvedToken token) {
    final PpTheme(:colors, :type) = PpTheme.of(context);
    final name = token.token.name;
    final active = name == widget.applied;
    final parts = token.value is Map;
    return PpTooltip(
      message: parts ? '$name\n${token.label}' : name,
      child: Semantics(
        button: true,
        selected: active,
        child: Hover(
          builder: (context, hovered) => GestureDetector(
            behavior: HitTestBehavior.opaque,
            onTap: () => widget.onPicked(token.token),
            child: Container(
              height: _row,
              padding: const EdgeInsets.symmetric(horizontal: 7),
              decoration: BoxDecoration(
                color: hovered || active ? colors.backgroundQuaternary : null,
                borderRadius: BorderRadius.circular(8),
                border: Border.all(
                  color: name == widget.marked
                      ? colors.accentPrimary
                      : const Color(0x00000000),
                ),
              ),
              child: Row(
                spacing: 6,
                children: [
                  if (active)
                    PpIcon.small('tick', color: colors.accentPrimary)
                  else
                    const SizedBox(width: Sp.l),
                  Expanded(
                    child: Text(
                      name,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: type.bodySmall,
                    ),
                  ),
                  if (!parts)
                    Container(
                      constraints: const BoxConstraints(maxWidth: 96),
                      padding: const EdgeInsets.symmetric(
                        horizontal: Sp.xs,
                        vertical: Sp.xxs,
                      ),
                      decoration: BoxDecoration(
                        color: colors.backgroundPrimary,
                        borderRadius: BorderRadius.circular(6),
                      ),
                      child: Text(
                        token.value == null ? '--' : token.label,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: type.code.copyWith(
                          color: colors.foregroundSecondary,
                        ),
                      ),
                    ),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }
}
