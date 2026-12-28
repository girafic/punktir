import 'package:flutter/widgets.dart';

import '../editor/token_usage.dart';
import '../editor/token_values.dart';
import '../format/json_utils.dart';
import '../l10n/l10n.dart';
import '../model/css_color.dart';
import '../model/tokens.dart';
import 'controls.dart';
import 'theme.dart';
import 'tooltip.dart';

/// Color of a token as a dot.
class TokenSwatch extends StatelessWidget {
  const TokenSwatch(this.color, {super.key, this.size = 14});

  final CssColor color;
  final double size;

  @override
  Widget build(BuildContext context) => Container(
    width: size,
    height: size,
    decoration: BoxDecoration(
      shape: BoxShape.circle,
      color: parseHexColor(color.hex, color.opacity),
      border: Border.all(color: PpTheme.of(context).colors.accentDefault),
    ),
  );
}

/// A token in the sidebar. It says whether it is attached to the selection, to
/// all of it or in part, and whether its value is valid, `token_pill.cljs` in
/// Penpot.
class TokenButton extends StatelessWidget {
  const TokenButton({
    super.key,
    required this.token,
    required this.value,
    required this.usage,
    required this.onTap,
    required this.onMenu,
  });

  final DesignToken token;
  final ResolvedToken value;
  final TokenUsage usage;
  final VoidCallback onTap;
  final ValueChanged<Offset> onMenu;

  static const double height = 24;

  /// Kinds with a sign for how far they are attached.
  static const Set<TokenType> _withStatus = {
    TokenType.borderRadius,
    TokenType.rotation,
    TokenType.sizing,
    TokenType.dimension,
    TokenType.opacity,
    TokenType.spacing,
    TokenType.strokeWidth,
  };

  /// What the token says about itself when the mouse rests on it.
  static String describe(DesignToken token, ResolvedToken value) => [
    '${tr('Name')}: ${token.name}',
    tr('Original value: {0}', [_format(token.value)]),
    tr('Resolved value: {0}', [value.label]),
    if (token.type == TokenType.number) tr('Right click to see options'),
  ].join('\n');

  static String _format(Object? value) => switch (value) {
    final Map<Object?, Object?> parts => [
      '',
      for (final MapEntry(:key, :value) in parts.entries)
        '- $key: ${_format(value)}',
    ].join('\n'),
    final List<Object?> list => list
        .map(_format)
        .join(list.any((item) => item is Map) ? '\n' : ', '),
    _ => '$value',
  };

  @override
  Widget build(BuildContext context) {
    final theme = PpTheme.of(context);
    final colors = theme.colors;
    final attrs = TokenUsage.attrsOf(token.type!);
    final attached = usage.isEmpty ? true : usage.isOn(token.name, attrs);
    final isApplied = !usage.isEmpty && attached != false;
    final isUnusable = !usage.isEmpty && !isApplied && !usage.fits(attrs);
    final error = value.error;
    return PpTooltip(
      message: error ?? describe(token, value),
      child: Semantics(
        button: true,
        selected: isApplied,
        child: Hover(
          cursor: isUnusable
              ? SystemMouseCursors.basic
              : SystemMouseCursors.click,
          builder: (context, hovered) {
            final foreground = error != null
                ? hovered
                      ? colors.foregroundPrimary
                      : colors.foregroundError
                : hovered
                ? colors.foregroundPrimary
                : isApplied
                ? colors.tokenForeground
                : colors.foregroundSecondary;
            final fill = error != null || !isApplied && !hovered
                ? colors.backgroundTertiary
                : colors.tokenBackground;
            final line = error != null
                ? hovered || isApplied
                      ? colors.foregroundError
                      : fill
                : isApplied
                ? hovered
                      ? colors.tokenForeground
                      : colors.tokenBorder
                : fill;
            final accent = error != null
                ? colors.foregroundError
                : isApplied
                ? colors.tokenAccent
                : colors.backgroundQuaternary;
            final sign = switch (value.value) {
              _ when error != null => PpIcon('broken-link', color: accent),
              final CssColor color => TokenSwatch(color, size: 16),
              _ when _withStatus.contains(token.type) => PpIcon(
                switch (attached) {
                  true => 'token-status-full',
                  null => 'token-status-partial',
                  false => 'token-status-non-applied',
                },
                color: accent,
              ),
              _ => null,
            };
            return GestureDetector(
              behavior: HitTestBehavior.opaque,
              onTap: onTap,
              onSecondaryTapUp: (details) => onMenu(details.globalPosition),
              onLongPressStart: (details) => onMenu(details.globalPosition),
              child: Opacity(
                opacity: isUnusable ? 0.4 : 1,
                child: Container(
                  height: height,
                  padding: EdgeInsets.only(
                    left: sign == null ? Sp.s : Sp.xs,
                    right: Sp.s,
                  ),
                  decoration: BoxDecoration(
                    color: fill,
                    borderRadius: BorderRadius.circular(8),
                    border: Border.all(color: line),
                  ),
                  child: Row(
                    mainAxisSize: MainAxisSize.min,
                    spacing: 6,
                    children: [
                      ?sign,
                      Flexible(
                        child: Text(
                          // The groups are above it.
                          token.name.split('.').last,
                          semanticsLabel: token.name,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: theme.type.code.copyWith(color: foreground),
                        ),
                      ),
                    ],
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
