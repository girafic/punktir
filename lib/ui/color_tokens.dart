import 'package:flutter/widgets.dart';

import '../editor/color_tokens.dart';
import '../editor/editor_controller.dart';
import '../editor/token_values.dart';
import '../l10n/l10n.dart';
import '../model/css_color.dart';
import '../model/tokens.dart';
import 'color_sliders.dart';
import 'controls.dart';
import 'theme.dart';

/// Connects the color picker to the design tokens, for a particular color.
class ColorTokens {
  const ColorTokens({
    required this.controller,
    required this.applied,
    required this.onPicked,
    required this.onDetached,
    this.onlyFirst = false,
  });

  final EditorController controller;

  /// Token that is attached to the color now.
  final String? Function() applied;

  final ValueChanged<DesignToken> onPicked;

  /// Detaches the token, the color stays.
  final ValueChanged<String> onDetached;

  /// Tokens only go to the first fill and the first stroke. This one is
  /// another.
  final bool onlyFirst;

  List<ColorTokenGroup> get groups =>
      colorTokenGroups(controller.tokens.library, controller.tokens.resolved);
}

/// Color tokens in the color picker, `color_tokens.cljs` in Penpot.
class ColorTokenList extends StatefulWidget {
  const ColorTokenList({super.key, required this.tokens});

  final ColorTokens tokens;

  @override
  State<ColorTokenList> createState() => _ColorTokenListState();
}

class _ColorTokenListState extends State<ColorTokenList> {
  /// Collapsed and as a grid, until the app closes.
  static final Set<String> _closed = {};
  static final Set<String> _asGrid = {};

  final GlobalKey _marked = GlobalKey();
  String _query = '';

  @override
  void initState() {
    super.initState();
    // The applied token should be visible right away.
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (_marked.currentContext case final item?) {
        Scrollable.ensureVisible(item, alignment: 0.5);
      }
    });
  }

  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: widget.tokens.controller,
    builder: (context, _) {
      final all = widget.tokens.groups;
      final groups = searchColorTokens(all, _query);
      final applied = widget.tokens.applied();
      // The same token can be in several sets, the key only once.
      final home = groups.indexWhere(
        (group) => group.tokens.any((token) => token.token.name == applied),
      );
      return Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        spacing: Sp.s,
        children: [
          if (all.isNotEmpty)
            PpTextField(
              value: _query,
              hint: tr('Search token'),
              autofocus: true,
              leading: const SizedBox.square(
                dimension: 28,
                child: Center(child: PpIcon.small('search')),
              ),
              onSubmitted: (_) {},
              onChanged: (text) => setState(() {
                _query = text;
                _closed.clear();
              }),
            ),
          if (groups.isEmpty)
            Padding(
              padding: const EdgeInsets.symmetric(
                horizontal: Sp.xxl,
                vertical: Sp.s,
              ),
              child: Text(
                all.isEmpty
                    ? tr('There are no color tokens in the active sets.')
                    : tr('No color token matches.'),
                textAlign: TextAlign.center,
                style: PpTheme.of(context).type.bodySmallMuted,
              ),
            )
          else
            Flexible(
              child: ConstrainedBox(
                constraints: const BoxConstraints(maxHeight: 390),
                child: SingleChildScrollView(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    spacing: Sp.s,
                    children: [
                      for (final (index, group) in groups.indexed)
                        _group(
                          context,
                          group,
                          applied,
                          mark: index == home ? _marked : null,
                        ),
                    ],
                  ),
                ),
              ),
            ),
        ],
      );
    },
  );

  Widget _group(
    BuildContext context,
    ColorTokenGroup group,
    String? applied, {
    required Key? mark,
  }) {
    final theme = PpTheme.of(context);
    final label = group.label;
    final closed = _closed.contains(label);
    final grid = _asGrid.contains(label);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        SizedBox(
          height: kControlHeight,
          child: Row(
            children: [
              Expanded(
                child: Semantics(
                  button: true,
                  expanded: !closed,
                  child: GestureDetector(
                    behavior: HitTestBehavior.opaque,
                    onTap: () => setState(
                      () => closed ? _closed.remove(label) : _closed.add(label),
                    ),
                    child: Row(
                      spacing: Sp.xs,
                      children: [
                        PpIcon.small(closed ? 'arrow-right' : 'arrow-down'),
                        Expanded(
                          child: Text(
                            label,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: theme.type.bodySmallMuted,
                          ),
                        ),
                      ],
                    ),
                  ),
                ),
              ),
              if (!closed)
                PpIconButton(
                  icon: grid ? 'view-as-list' : 'flex-grid',
                  label: grid ? tr('List view') : tr('Grid view'),
                  onTap: () => setState(
                    () => grid ? _asGrid.remove(label) : _asGrid.add(label),
                  ),
                ),
            ],
          ),
        ),
        if (!closed)
          if (grid)
            Wrap(
              spacing: Sp.s,
              runSpacing: Sp.s,
              children: [
                for (final token in group.tokens)
                  if (token.token.name == applied)
                    _tile(theme, token, key: mark, on: true)
                  else
                    _tile(theme, token),
              ],
            )
          else
            for (final token in group.tokens)
              if (token.token.name == applied)
                _row(theme, token, key: mark, on: true)
              else
                _row(theme, token),
      ],
    );
  }

  static PpSwatch _swatch(ResolvedToken token, {double size = 24}) {
    final color = token.value! as CssColor;
    return PpSwatch(hex: color.hex, opacity: color.opacity, size: size);
  }

  Widget _tile(
    PpTheme theme,
    ResolvedToken token, {
    Key? key,
    bool on = false,
  }) => Semantics(
    key: key,
    button: true,
    selected: on,
    label: token.token.name,
    child: GestureDetector(
      onTap: () => widget.tokens.onPicked(token.token),
      child: DecoratedBox(
        position: DecorationPosition.foreground,
        decoration: BoxDecoration(
          borderRadius: BorderRadius.circular(4),
          border: on ? Border.all(color: theme.colors.accentPrimary) : null,
        ),
        child: _swatch(token),
      ),
    ),
  );

  Widget _row(
    PpTheme theme,
    ResolvedToken token, {
    Key? key,
    bool on = false,
  }) => Semantics(
    key: key,
    button: true,
    selected: on,
    child: Hover(
      builder: (context, hovered) => GestureDetector(
        behavior: HitTestBehavior.opaque,
        onTap: () => widget.tokens.onPicked(token.token),
        child: Container(
          height: 28,
          padding: const EdgeInsets.symmetric(horizontal: Sp.xs),
          margin: const EdgeInsets.only(bottom: Sp.xs),
          decoration: BoxDecoration(
            color: hovered || on ? theme.colors.backgroundTertiary : null,
            borderRadius: BorderRadius.circular(8),
          ),
          child: Row(
            spacing: Sp.xs,
            children: [
              _swatch(token, size: 16),
              Expanded(
                child: Text(
                  token.token.name,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: theme.type.bodySmall,
                ),
              ),
              if (on) PpIcon.small('tick', color: theme.colors.accentPrimary),
            ],
          ),
        ),
      ),
    ),
  );
}

/// Row of a color that has a token attached, `color-token-row*` in Penpot.
class ColorTokenRow extends StatelessWidget {
  const ColorTokenRow({
    super.key,
    required this.name,
    required this.tokens,
    required this.onOpen,
    this.hex,
    this.opacity = 1,
  });

  final String name;
  final ColorTokens tokens;

  /// Opens the color picker at the tokens.
  final ValueChanged<BuildContext> onOpen;
  final String? hex;
  final double opacity;

  @override
  Widget build(BuildContext context) {
    final theme = PpTheme.of(context);
    final colors = theme.colors;
    final token = tokens.controller.tokens.resolved[name];
    // Turned off, deleted or faulty: the color stays, the reference does not
    // count.
    final broken = token == null || token.value is! CssColor;
    return Hover(
      builder: (context, hovered) => Semantics(
        container: true,
        label: broken
            ? tr('Token {0} does not apply here', [name])
            : tr('Token {0}', [name]),
        child: GestureDetector(
          behavior: HitTestBehavior.opaque,
          onTap: () => onOpen(context),
          child: Container(
            height: kControlHeight,
            decoration: BoxDecoration(
              color: broken
                  ? colors.backgroundPrimary
                  : hovered
                  ? colors.tokenBackground
                  : colors.backgroundTertiary,
              borderRadius: BorderRadius.circular(8),
              border: Border.all(
                color: hovered && !broken
                    ? colors.tokenAccent
                    : colors.tokenBorder,
              ),
            ),
            child: Row(
              children: [
                Padding(
                  padding: const EdgeInsets.symmetric(horizontal: 6),
                  child: Stack(
                    clipBehavior: Clip.none,
                    children: [
                      PpSwatch(hex: hex, opacity: opacity, size: 16),
                      if (broken)
                        Positioned(
                          right: -5,
                          top: -2,
                          child: Container(
                            width: 4,
                            height: 4,
                            decoration: BoxDecoration(
                              color: colors.foregroundError,
                              shape: BoxShape.circle,
                            ),
                          ),
                        ),
                    ],
                  ),
                ),
                Expanded(
                  child: Text(
                    name,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: theme.type.bodySmall.copyWith(
                      color: broken
                          ? colors.foregroundSecondary
                          : hovered
                          ? colors.foregroundPrimary
                          : colors.tokenForeground,
                    ),
                  ),
                ),
                // Without a mouse there is no hovering.
                if (hovered || isTouchDevice) ...[
                  PpIconButton(
                    icon: 'detach',
                    label: tr('Detach token'),
                    onTap: () => tokens.onDetached(name),
                  ),
                  PpIconButton(
                    icon: 'tokens',
                    label: tr('Select token'),
                    onTap: () => onOpen(context),
                  ),
                ],
              ],
            ),
          ),
        ),
      ),
    );
  }
}
