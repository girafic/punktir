import 'package:flutter/foundation.dart';
import 'package:flutter/widgets.dart';

import '../editor/editor_controller.dart';
import '../editor/fonts.dart';
import '../editor/text_edit.dart';
import '../format/json_utils.dart';
import '../l10n/l10n.dart';
import '../render/font_check.dart';
import '../render/font_requests.dart';
import 'controls.dart';
import 'theme.dart';

/// Reports changed text attributes. [mergeKey] combines what comes while
/// dragging on a number field.
typedef TextAttrsChanged =
    void Function(String label, Json attrs, {String? mergeKey});

/// Font, size, style, spacing and case: everything that a typography of the
/// library determines too.
class TypographyFields extends StatelessWidget {
  const TypographyFields({
    super.key,
    required this.controller,
    required this.values,
    required this.onChanged,
    this.enabled = true,
  });

  final EditorController controller;

  /// As from `commonTextAttrs`: numbers as `double`, mixed values are missing.
  final Json values;
  final TextAttrsChanged onChanged;
  final bool enabled;

  @override
  Widget build(BuildContext context) {
    FontRequests.lister?.call();
    final fontId = values['fontId'];
    final family = values['fontFamily'];
    final missing = family is String && !fontIsAvailable(family);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      spacing: Sp.xs,
      children: [
        PpSelect(
          label: tr('Font Family'),
          value: _fontName ?? tr('Mixed Font Families'),
          selected: '$fontId',
          enabled: enabled,
          tip: true,
          searchable: true,
          hint: tr('Search font'),
          emptyNote: tr('No matching fonts'),
          options: _fontOptions,
          onSelected: _pickFont,
        ),
        if (missing)
          Text(
            FontRequests.loading.contains(family)
                ? tr('The font is loading.')
                : tr(
                    'Missing on this device, the canvas shows a substitute '
                    'font. See “File > Fonts”.',
                  ),
            style: PpTheme.of(context).type.bodySmallMuted,
          )
        else if (fontId is String && FontFamily.isInstalled(fontId))
          Text(
            tr(
              'Only on devices with this font. Penpot in the browser shows a '
              'substitute, unless the font is among those of the team.',
            ),
            style: PpTheme.of(context).type.bodySmallMuted,
          ),
        Row(
          spacing: Sp.xs,
          children: [
            Expanded(
              flex: 104,
              child: _number(
                tr('Font Size'),
                'text-font-size',
                'fontSize',
                min: 3,
                max: 1000,
                choices: const [8, 9, 10, 11, 12, 14, 16, 18, 24, 36, 48, 72],
              ),
            ),
            Expanded(
              flex: 176,
              child: PpSelect(
                // The styles change with the font, an open list closes then.
                key: ValueKey(fontId),
                label: tr('Font Style'),
                value: _variantLabel,
                tip: true,
                enabled: enabled && fontId is String,
                options: () => [
                  if (_findFont('$fontId') case final font?)
                    for (final variant in font.variants)
                      PpOption(variant.id, variant.label),
                ],
                onSelected: (option) {
                  final font = _findFont('$fontId');
                  if (font == null) return;
                  for (final variant in font.variants) {
                    if (variant.id == option.id) {
                      onChanged(tr('Weight'), font.attrsFor(variant));
                    }
                  }
                },
              ),
            ),
          ],
        ),
        Row(
          spacing: Sp.xs,
          children: [
            Expanded(
              child: _number(
                tr('Line height'),
                'text-lineheight',
                'lineHeight',
                step: 0.1,
              ),
            ),
            Expanded(
              child: _number(
                tr('Letter Spacing'),
                'text-letterspacing',
                'letterSpacing',
                min: -200,
                step: 0.1,
              ),
            ),
            TextChoice(
              values: values,
              attr: 'textTransform',
              title: tr('Text case'),
              off: 'none',
              options: [
                ('uppercase', 'text-uppercase', tr('Upper Case')),
                ('capitalize', 'text-mixed', tr('Capitalize')),
                ('lowercase', 'text-lowercase', tr('Lower Case')),
              ],
              onChanged: enabled ? onChanged : null,
            ),
          ],
        ),
      ],
    );
  }

  // --- Font -----------------------------------------------------------------

  List<FontFamily> _usedFonts() {
    final document = controller.document;
    return document == null ? const [] : controller.fonts.usedIn(document);
  }

  /// Searches the whole file, so only on a click.
  FontFamily? _findFont(String id) {
    final known = controller.fonts[id];
    if (known != null) return known;
    for (final font in _usedFonts()) {
      if (font.id == id) return font;
    }
    return null;
  }

  /// Name of the font, `null` for several.
  String? get _fontName {
    final id = values['fontId'];
    if (id is! String) return null;
    final known = controller.fonts[id];
    if (known != null) return known.name;
    return switch (values['fontFamily']) {
      final String family when FontFamily.isInstalled(id) => family,
      final String family => tr('{0} (team)', [family]),
      _ => id,
    };
  }

  List<PpOption> _fontOptions() => [
    for (final font in _usedFonts())
      PpOption(font.id, font.name, group: tr('In this file')),
    for (final font in controller.fonts.team)
      PpOption(font.id, font.name, group: tr('Team fonts')),
    for (final font in controller.fonts.device)
      PpOption(font.id, font.name, group: _deviceLabel),
    for (final font in controller.fonts.fonts)
      if (!controller.fonts.team.contains(font))
        PpOption(font.id, font.name, group: tr('All fonts')),
  ];

  static String get _deviceLabel => switch (defaultTargetPlatform) {
    TargetPlatform.macOS => tr('On this Mac'),
    TargetPlatform.iOS => tr('On this iPad'),
    TargetPlatform.android => tr('On this device'),
    _ => tr('On this computer'),
  };

  void _pickFont(PpOption option) {
    final font = _findFont(option.id);
    if (font != null) onChanged(tr('Font'), font.attrsFor(font.regular));
  }

  String get _variantLabel {
    final weight = values['fontWeight'];
    final style = values['fontStyle'];
    if (weight == null || style == null) return '--';
    return style == 'italic' ? tr('{0} italic', [weight]) : '$weight';
  }

  Widget _number(
    String label,
    String icon,
    String key, {
    double min = 0,
    double max = 200,
    double step = 1,
    List<double> choices = const [],
  }) => PpNumberField(
    label: label,
    icon: icon,
    choices: choices,
    value: values[key] as double?,
    min: min,
    max: max,
    step: step,
    enabled: enabled,
    onChanged: (value, {required continuous}) => onChanged(label, {
      key: textNumber(value),
    }, mergeKey: continuous ? key : null),
  );
}

/// Two letters in the font of a typography.
class TypographySample extends StatelessWidget {
  const TypographySample(this.typography, {super.key});

  final Json typography;

  @override
  Widget build(BuildContext context) {
    FontRequests.wantStyle(typography);
    return SizedBox(
      width: Sp.xxl,
      child: Text(
        tr('Ag'),
        maxLines: 1,
        softWrap: false,
        overflow: TextOverflow.visible,
        style: PpTheme.of(context).type.bodySmall.copyWith(
          fontSize: 14,
          height: 1,
          fontFamily: '${typography['fontFamily']}',
          fontWeight: FontWeight.lerp(
            FontWeight.w100,
            FontWeight.w900,
            (doubleOr(typography['fontWeight'], 400) - 100) / 800,
          ),
          fontStyle: typography['fontStyle'] == 'italic'
              ? FontStyle.italic
              : FontStyle.normal,
        ),
      ),
    );
  }
}

/// Choice from icons for a text attribute. With [off], a click on the active
/// value turns it off again.
class TextChoice extends StatelessWidget {
  const TextChoice({
    super.key,
    required this.values,
    required this.attr,
    required this.title,
    required this.options,
    required this.onChanged,
    this.off,
  });

  final Json values;
  final String attr;
  final String title;
  final List<(String value, String icon, String label)> options;
  final String? off;
  final TextAttrsChanged? onChanged;

  @override
  Widget build(BuildContext context) {
    final off = this.off;
    final onChanged = this.onChanged;
    return PpIconChoice(
      value: values[attr],
      options: options,
      onChanged: onChanged == null
          ? null
          : (value) => onChanged(title, {
              attr: off != null && values[attr] == value ? off : value,
            }),
    );
  }
}
