import 'package:flutter/widgets.dart';

import '../editor/editor_controller.dart';
import '../editor/library_editor.dart';
import '../editor/text_edit.dart';
import '../format/json_utils.dart';
import '../l10n/l10n.dart';
import '../model/library.dart';
import '../model/tokens.dart';
import '../render/font_check.dart';
import 'controls.dart';
import 'drop.dart';
import 'more_row.dart';
import 'selection_kind.dart';
import 'selection_memo.dart';
import 'theme.dart';
import 'tooltip.dart';
import 'typography_fields.dart';

/// Design tab: font, alignment and color. When typing on the canvas, everything
/// applies to the selected part, otherwise to the selected texts.
class TextSection extends StatefulWidget {
  const TextSection({
    super.key,
    required this.controller,
    required this.onNotice,
  });

  final EditorController controller;

  /// Gets the reason if something was not possible.
  final ValueChanged<String> onNotice;

  @override
  State<TextSection> createState() => _TextSectionState();
}

class _TextSectionState extends State<TextSection> {
  static const Set<String> _typography = {'typography'};

  final SelectionMemo<Json> _memo = SelectionMemo();

  /// What is rarely used has to be expanded first.
  bool _showsMore = false;

  /// Shows what the typography consists of.
  bool _showsTypography = false;

  /// Search for a token.
  String _query = '';

  EditorController get controller => widget.controller;

  Json get _values => controller.editingTextId != null
      ? commonTextAttrs(controller.selectedContents)
      : _memo.of(
          controller,
          () => commonTextAttrs(controller.selectedContents),
        );

  @override
  Widget build(BuildContext context) {
    final values = _values;
    final token = controller.tokens.attachedTo(
      _typography,
      of: controller.selectedTexts,
    );
    final hasMixedLinks = !values.containsKey('typographyRefId');
    final linked = _linked(values);
    final hasToken = token.name != null || token.isMixed;
    final isPlain = !hasToken && !hasMixedLinks && linked == null;
    return PpSection(
      title: switch (SelectionKind.of(controller.selectedShapes)) {
        SelectionKind.single => tr('Text'),
        SelectionKind.group => tr('Group text'),
        SelectionKind.several => tr('Selection text'),
      },
      trailing: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          if (linked == null &&
              controller.tokens.usableFor(_typography).isNotEmpty)
            _tokenButton(token.name),
          if (isPlain && LibraryEditor.typographyKeys.every(values.containsKey))
            _createButton(values),
        ],
      ),
      children: [
        if (token.isMixed)
          MixedRow(
            text: hasMixedLinks
                ? tr('Mixed assets and tokens')
                : tr('Mixed tokens'),
            label: tr('Detach all tokens'),
            icon: 'detach',
            onRemove: hasMixedLinks ? null : _detachTokens,
          )
        else if (token.name case final name?)
          _tokenRow(context, name)
        else if (hasMixedLinks)
          MixedRow(
            text: tr('Mixed assets'),
            label: tr('Unlink all assets'),
            icon: 'detach',
            onRemove: _unlink,
          )
        else if (linked != null)
          _linkedTypography(context, linked)
        else
          TypographyFields(
            controller: controller,
            values: values,
            onChanged: _format,
          ),
        const SizedBox(height: Sp.xs),
        ..._options(values, hasToken: hasToken),
      ],
    );
  }

  void _format(String label, Json attrs, {String? mergeKey}) =>
      controller.formatText(label, attrs, mergeKey: mergeKey);

  // --- Tokens ---------------------------------------------------------------

  Widget _tokenButton(String? applied) => PpDrop(
    width: 252,
    onClosed: () {
      PpTextField.commitActive();
      _query = '';
    },
    field: (context, drop) => PpIconButton(
      icon: 'tokens',
      label: tr('Open token list'),
      active: drop.isOpen,
      onTap: drop.toggle,
    ),
    list: (context, drop) => TokenOptions(
      groups: [
        for (final (type, all) in controller.tokens.usableFor(_typography))
          if ([
                for (final token in all)
                  if (token.token.name.toLowerCase().contains(
                    _query.trim().toLowerCase(),
                  ))
                    token,
              ]
              case final found when found.isNotEmpty)
            (type, found),
      ],
      height: drop.height,
      applied: applied,
      note: tr('No matches found.'),
      header: Padding(
        padding: const EdgeInsets.fromLTRB(Sp.xs, 0, Sp.xs, Sp.xs),
        child: PpTextField(
          value: _query,
          autofocus: true,
          hint: tr('Search by token name'),
          onSubmitted: (_) {},
          onChanged: (text) => setState(() => _query = text),
          leading: const SizedBox.square(
            dimension: 28,
            child: Center(child: PpIcon.small('search')),
          ),
        ),
      ),
      onPicked: (token) {
        drop.close();
        _pickToken(token);
      },
    ),
  );

  void _pickToken(DesignToken token) {
    final notice = controller.tokens.attachTo(token, _typography);
    if (notice != null) widget.onNotice(notice);
  }

  void _detachTokens() => controller.batch(tr('Detach all tokens'), () {
    final names = {
      for (final text in controller.selectedTexts)
        ?asJson(text.json['appliedTokens'])?['typography'],
    };
    for (final name in names) {
      controller.tokens.detachFrom('$name', _typography);
    }
  });

  /// `token-typography-row*` in Penpot.
  Widget _tokenRow(BuildContext context, String name) {
    final PpTheme(:colors, :type) = PpTheme.of(context);
    final tokens = controller.tokens;
    final trouble = tokens.troubleWith(name);
    final value = tokens.resolved[name]?.label ?? '';
    return PpTooltip(
      message: trouble ?? '$name\n$value',
      child: Hover(
        cursor: MouseCursor.defer,
        builder: (context, hovered) => Container(
          height: kControlHeight,
          padding: const EdgeInsets.only(left: Sp.s),
          decoration: BoxDecoration(
            color: trouble != null
                ? colors.backgroundPrimary
                : hovered
                ? colors.tokenBackground
                : colors.backgroundTertiary,
            borderRadius: BorderRadius.circular(8),
            border: Border.all(
              color: hovered && trouble == null
                  ? colors.tokenAccent
                  : colors.tokenBorder,
            ),
          ),
          child: Row(
            spacing: Sp.s,
            children: [
              Stack(
                clipBehavior: Clip.none,
                children: [
                  const PpIcon('text-typography'),
                  if (trouble != null)
                    Positioned(
                      right: -4,
                      top: -2,
                      child: Container(
                        width: 6,
                        height: 6,
                        decoration: BoxDecoration(
                          color: colors.foregroundError,
                          shape: BoxShape.circle,
                        ),
                      ),
                    ),
                ],
              ),
              Expanded(
                child: Text(
                  name,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: type.bodySmall.copyWith(
                    color: trouble != null
                        ? colors.foregroundSecondary
                        : hovered
                        ? colors.foregroundPrimary
                        : colors.tokenForeground,
                  ),
                ),
              ),
              if (hovered || isTouchDevice)
                PpIconButton(
                  icon: 'detach',
                  label: tr('Detach token'),
                  onTap: () => tokens.detachFrom(name, _typography),
                ),
            ],
          ),
        ),
      ),
    );
  }

  // --- Typography -----------------------------------------------------------

  Widget _createButton(Json values) {
    final family = values['fontFamily'];
    // Without the font, the typography could not be used anywhere.
    final isMissing =
        controller.fonts['${values['fontId']}'] == null &&
        family is String &&
        !fontIsAvailable(family);
    return PpIconButton(
      icon: 'add',
      label: isMissing
          ? tr(
              'The font used by this text ({0}) is no longer available. '
              'Reupload the font to create a typography style',
              [family],
            )
          : tr('Create typography style'),
      onTap: isMissing ? null : controller.assets.addTypography,
    );
  }

  /// Typography that all texts come from. A deleted one does not count.
  ({LibraryItem item, String fileId})? _linked(Json values) {
    final id = values['typographyRefId'];
    final fileId = values['typographyRefFile'];
    if (id is! String || fileId is! String) return null;
    final item = controller
        .libraryOf(fileId)
        .typographies
        .where((item) => item.id == id)
        .firstOrNull;
    return item == null ? null : (item: item, fileId: fileId);
  }

  void _unlink() => _format(tr('Detach typography'), {
    'typographyRefId': null,
    'typographyRefFile': null,
  });

  /// `typography-entry*` in Penpot. What it consists of can only be changed
  /// here if it belongs to this file.
  Widget _linkedTypography(
    BuildContext context,
    ({LibraryItem item, String fileId}) linked,
  ) {
    final PpTheme(:colors, :type) = PpTheme.of(context);
    final (:item, :fileId) = linked;
    final isOwn = fileId == controller.page!.fileId;
    final font =
        controller.fonts['${item.json['fontId']}']?.name ??
        '${item.json['fontFamily']}';
    if (_showsTypography && isOwn) {
      return Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        spacing: Sp.xs,
        children: [
          Row(
            spacing: Sp.xs,
            children: [
              Center(widthFactor: 1, child: TypographySample(item.json)),
              Expanded(
                child: PpTextField(
                  key: ValueKey(item.id),
                  value: item.name,
                  onSubmitted: (name) => controller.assets.rename(
                    AssetKind.typographies,
                    item,
                    item.path.isEmpty ? name : '${item.path}/$name',
                  ),
                ),
              ),
              PpIconButton(
                icon: 'tick',
                label: tr('Close'),
                onTap: () => setState(() => _showsTypography = false),
              ),
            ],
          ),
          TypographyFields(
            controller: controller,
            values: {
              ...item.json,
              for (final key in const [
                'fontSize',
                'lineHeight',
                'letterSpacing',
              ])
                key: doubleOr(item.json[key], 0),
            },
            onChanged: (label, attrs, {mergeKey}) =>
                controller.assets.updateTypography(item, attrs),
          ),
        ],
      );
    }
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      spacing: Sp.xs,
      children: [
        PpTooltip(
          message: item.name == font ? item.name : '${item.name} ($font)',
          child: Hover(
            cursor: MouseCursor.defer,
            builder: (context, hovered) => Container(
              height: kControlHeight,
              padding: const EdgeInsets.only(left: Sp.m),
              decoration: BoxDecoration(
                color: hovered
                    ? colors.backgroundQuaternary
                    : colors.backgroundTertiary,
                borderRadius: BorderRadius.circular(8),
              ),
              child: Row(
                spacing: Sp.xs,
                children: [
                  TypographySample(item.json),
                  Expanded(
                    child: Text.rich(
                      TextSpan(
                        text: item.name,
                        children: [
                          if (font != item.name)
                            TextSpan(
                              text: '  $font',
                              style: type.bodySmallMuted,
                            ),
                        ],
                      ),
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: type.bodySmall,
                    ),
                  ),
                  if (hovered || _showsTypography || isTouchDevice) ...[
                    PpIconButton(
                      icon: 'detach',
                      label: tr('Detach'),
                      onTap: _unlink,
                    ),
                    PpIconButton(
                      icon: 'menu',
                      label: tr('Open'),
                      active: _showsTypography,
                      onTap: () => setState(
                        () => _showsTypography = !_showsTypography,
                      ),
                    ),
                  ],
                ],
              ),
            ),
          ),
        ),
        if (_showsTypography)
          for (final (label, key) in [
            (tr('Font Style'), 'fontVariantId'),
            (tr('Font Size'), 'fontSize'),
            (tr('Line height'), 'lineHeight'),
            (tr('Letter Spacing'), 'letterSpacing'),
            (tr('Text case'), 'textTransform'),
          ])
            SizedBox(
              height: 28,
              child: Row(
                spacing: Sp.s,
                children: [
                  const SizedBox(width: Sp.xs),
                  Expanded(child: Text(label, style: type.bodySmallMuted)),
                  Expanded(
                    child: Text(
                      '${item.json[key] ?? '--'}',
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: type.bodySmall,
                    ),
                  ),
                ],
              ),
            ),
      ],
    );
  }

  // --- Alignment and more ---------------------------------------------------

  List<Widget> _options(Json values, {required bool hasToken}) {
    Widget choice(
      String key,
      String title,
      List<(String, String, String)> options, {
      String? off,
      bool enabled = true,
    }) => TextChoice(
      values: values,
      attr: key,
      title: title,
      options: options,
      off: off,
      onChanged: enabled ? _format : null,
    );
    return [
      Row(
        mainAxisAlignment: MainAxisAlignment.spaceBetween,
        children: [
          choice('textAlign', tr('Align'), [
            ('left', 'text-align-left', tr('Align left')),
            ('center', 'text-align-center', tr('Align center')),
            ('right', 'text-align-right', tr('Align right')),
            ('justify', 'text-justify', tr('Justify')),
          ]),
          PpIconChoice(
            value: _growType,
            options: [
              ('fixed', 'text-fixed', tr('Fixed')),
              ('auto-width', 'text-auto-width', tr('Auto width')),
              ('auto-height', 'text-auto-height', tr('Auto height')),
            ],
            onChanged: controller.setGrowType,
          ),
          PpIconButton(
            icon: 'menu',
            label: tr('Options'),
            active: _showsMore,
            onTap: () => setState(() => _showsMore = !_showsMore),
          ),
        ],
      ),
      if (_showsMore)
        Row(
          mainAxisAlignment: MainAxisAlignment.spaceBetween,
          children: [
            choice('verticalAlign', tr('Vertical align'), [
              ('top', 'text-top', tr('Align top')),
              ('center', 'text-middle', tr('Align middle')),
              ('bottom', 'text-bottom', tr('Align bottom')),
            ]),
            // A token determines the lines too.
            choice('textDecoration', tr('Line'), off: 'none', [
              ('underline', 'text-underlined', tr('Underline')),
              ('line-through', 'text-stroked', tr('Strikethrough')),
            ], enabled: !hasToken),
            choice('textDirection', tr('Text direction'), [
              ('ltr', 'text-ltr', tr('LTR')),
              ('rtl', 'text-rtl', tr('RTL')),
            ]),
          ],
        ),
    ];
  }

  Object? get _growType {
    final values = {
      for (final shape in controller.selectedTexts)
        shape.json['growType'] ?? 'fixed',
    };
    return values.length == 1 ? values.first : null;
  }
}
