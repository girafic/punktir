import 'dart:async';

import 'package:flutter/widgets.dart';

import '../l10n/l10n.dart';
import '../online/dashboard_desk.dart';
import '../online/team_fonts.dart';
import 'controls.dart';
import 'dashboard_files.dart';
import 'dashboard_menus.dart';
import 'loader.dart';
import 'theme.dart';

/// Fonts of the team: upload, rename and delete, after
/// `ui/dashboard/fonts.cljs`.
class DashFonts extends StatefulWidget {
  const DashFonts({super.key, required this.desk, required this.menus});

  final DashboardDesk desk;
  final DashboardMenus menus;

  @override
  State<DashFonts> createState() => _DashFontsState();
}

class _DashFontsState extends State<DashFonts> {
  static const double _nameWidth = 200;

  String _term = '';

  /// New name of the font that is being edited.
  String? _family;

  DashboardDesk get _desk => widget.desk;

  void _stopEditing() {
    _family = null;
    _desk.editing = null;
  }

  void _rename(TeamFont font) {
    final family = _family?.trim() ?? '';
    _stopEditing();
    if (family.isNotEmpty && family != font.family) {
      unawaited(_desk.renameFont(font, family));
    }
  }

  @override
  Widget build(BuildContext context) => LayoutBuilder(
    builder: (context, constraints) {
      // As much stays free on the left as in Penpot, as long as there is room.
      final isWide = constraints.maxWidth >= 1000;
      final uploads = _desk.uploads;
      return SingleChildScrollView(
        padding: EdgeInsets.fromLTRB(isWide ? 120 : Sp.xl, 0, Sp.xl, 120),
        child: Align(
          alignment: Alignment.topLeft,
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 1000),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              spacing: Sp.xs,
              children: [
                if (_desk.canEdit) ...[
                  SizedBox(height: isWide ? 112 : Sp.l),
                  _hero(context),
                  const SizedBox(height: Sp.xxxl),
                  if (uploads.isNotEmpty) _uploadAll(context),
                  for (final upload in uploads) _pending(context, upload),
                ],
                const SizedBox(height: Sp.xxl),
                ..._installed(context),
              ],
            ),
          ),
        ),
      );
    },
  );

  Widget _hero(BuildContext context) {
    final PpTheme(:colors, :type) = PpTheme.of(context);
    return Align(
      alignment: Alignment.centerLeft,
      child: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 500),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          spacing: Sp.xxl,
          children: [
            Text(tr('Upload custom fonts'), style: type.titleLarge),
            Text(
              tr(
                'Any web font you upload here will be added to the font family '
                'list available at the text properties of the files of this '
                'team. Fonts with the same font family name will be grouped as '
                'a single font family. You can upload fonts with the following '
                'formats: TTF, OTF and WOFF (only one will be needed).',
              ),
              style: type.bodyLarge.copyWith(
                color: colors.foregroundSecondary,
              ),
            ),
            PpButton(
              label: tr('Add custom font'),
              primary: true,
              onTap: widget.menus.actions.addFonts,
            ),
            PpNote(
              tr(
                'Only upload fonts that you own or that you may use in Penpot '
                'according to their license.',
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _row(BuildContext context, List<Widget> children) => Container(
    padding: const EdgeInsets.symmetric(horizontal: Sp.xxl, vertical: Sp.m),
    decoration: BoxDecoration(
      color: PpTheme.of(context).colors.backgroundTertiary,
      borderRadius: BorderRadius.circular(4),
    ),
    child: Row(spacing: Sp.l, children: children),
  );

  Widget _uploadAll(BuildContext context) {
    final isBusy = _desk.uploads.any((upload) => upload.isUploading);
    return _row(context, [
      Expanded(
        child: Text(
          _desk.uploads.length == 1
              ? tr('1 font added')
              : tr('{0} fonts added', [_desk.uploads.length]),
          style: PpTheme.of(context).type.bodyMedium,
        ),
      ),
      PpButton(
        label: tr('Upload all'),
        primary: true,
        onTap: isBusy ? null : () => _desk.uploadFonts(_desk.uploads),
      ),
      PpButton(
        label: tr('Dismiss all'),
        onTap: isBusy ? null : _desk.dismissUpload,
      ),
    ]);
  }

  Widget _pending(BuildContext context, FontUpload upload) => _row(context, [
    SizedBox(
      width: _nameWidth,
      child: PpTextField(
        key: ObjectKey(upload),
        value: upload.family,
        enabled: !upload.isUploading,
        onSubmitted: (text) => _desk.renameUpload(upload, text.trim()),
      ),
    ),
    _Cut(label: upload.label),
    Expanded(
      child: Text(
        upload.fileNames.join(', '),
        maxLines: 1,
        overflow: TextOverflow.ellipsis,
        style: PpTheme.of(context).type.bodySmallMuted,
      ),
    ),
    PpButton(
      label: upload.isUploading ? tr('Uploading…') : tr('Upload'),
      primary: true,
      onTap: upload.isUploading
          ? null
          : () {
              PpTextField.commitActive();
              unawaited(_desk.uploadFonts([upload]));
            },
    ),
    PpIconButton(
      icon: 'close',
      label: tr('Do not upload “{0}”', [upload.family]),
      onTap: upload.isUploading ? null : () => _desk.dismissUpload(upload),
    ),
  ]);

  List<Widget> _installed(BuildContext context) {
    final PpTheme(:colors, :type) = PpTheme.of(context);
    final fonts = _desk.fonts;
    if (fonts == null || fonts.isEmpty) {
      return [
        Padding(
          padding: const EdgeInsets.only(top: Sp.l),
          child: Container(
            height: 160,
            decoration: BoxDecoration(
              border: Border.all(color: colors.backgroundQuaternary),
              borderRadius: BorderRadius.circular(8),
            ),
            child: Column(
              mainAxisAlignment: MainAxisAlignment.center,
              children: [
                if (fonts == null)
                  const PpLoader(width: 32)
                else
                  const PpIcon.sized('text', 32),
                Text(
                  fonts == null
                      ? tr('Loading fonts …')
                      : _desk.canEdit
                      ? tr('Custom fonts you upload will appear here.')
                      : '${tr('No custom fonts yet.')}\n'
                            '${tr(
                              'Once a project member uploads a custom font, it '
                              'will be displayed here.',
                            )}',
                  textAlign: TextAlign.center,
                  style: type.bodyMedium.copyWith(
                    color: colors.foregroundSecondary,
                  ),
                ),
              ],
            ),
          ),
        ),
      ];
    }
    final words = _term.toLowerCase();
    return [
      Padding(
        padding: const EdgeInsets.all(Sp.xs),
        child: Text(
          tr('Installed fonts'),
          style: type.titleSmall.copyWith(color: colors.foregroundSecondary),
        ),
      ),
      Padding(
        padding: const EdgeInsets.only(left: Sp.xxl, bottom: Sp.xs),
        child: Row(
          spacing: Sp.l,
          children: [
            SizedBox(width: _nameWidth, child: PpHeadline(tr('Font Family'))),
            Expanded(child: PpHeadline(tr('Styles'))),
            SizedBox(
              width: 152,
              child: PpTextField(
                value: _term,
                hint: tr('Search font'),
                onChanged: (text) => setState(() => _term = text),
                onSubmitted: (text) => setState(() => _term = text),
              ),
            ),
          ],
        ),
      ),
      for (final font in fonts)
        if (font.family.toLowerCase().contains(words)) _font(context, font),
    ];
  }

  Widget _font(BuildContext context, TeamFont font) => _row(context, [
    SizedBox(
      width: _nameWidth,
      child: _desk.editing == font.id
          ? PpTextField(
              value: _family ?? font.family,
              autofocus: true,
              onChanged: (text) => setState(() => _family = text),
              onSubmitted: (_) {},
              onEnter: () => _rename(font),
              onEscape: _stopEditing,
            )
          : Text(
              font.family,
              maxLines: 2,
              overflow: TextOverflow.ellipsis,
              style: PpTheme.of(context).type.bodyMedium,
            ),
    ),
    Expanded(
      child: Wrap(
        spacing: 6,
        runSpacing: 6,
        children: [
          for (final cut in font.cuts)
            _Cut(
              label: cut.label,
              onDelete: _desk.canEdit
                  ? () => widget.menus.deleteCut(context, font, cut)
                  : null,
            ),
        ],
      ),
    ),
    if (_desk.editing == font.id) ...[
      PpButton(
        label: tr('Save'),
        primary: true,
        onTap: () => _rename(font),
      ),
      PpIconButton(
        icon: 'close',
        label: tr('Cancel'),
        onTap: _stopEditing,
      ),
    ] else if (_desk.canEdit)
      DashMenuButton(
        label: tr('Options for “{0}”', [font.family]),
        menu: () => widget.menus.forFont(context, font),
      ),
  ]);
}

/// Style of a font. The cross for deleting appears under the mouse.
class _Cut extends StatelessWidget {
  const _Cut({required this.label, this.onDelete});

  final String label;
  final VoidCallback? onDelete;

  @override
  Widget build(BuildContext context) {
    final PpTheme(:colors, :type) = PpTheme.of(context);
    final onDelete = this.onDelete;
    return Hover(
      cursor: MouseCursor.defer,
      builder: (context, hovered) => Container(
        padding: const EdgeInsets.symmetric(horizontal: Sp.m, vertical: Sp.s),
        decoration: BoxDecoration(
          color: colors.backgroundQuaternary,
          borderRadius: BorderRadius.circular(8),
        ),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          spacing: Sp.xs,
          children: [
            Text(label, style: type.bodyMedium),
            if (onDelete != null)
              Semantics(
                container: true,
                button: true,
                label: tr('Delete style {0}', [label]),
                child: Hover(
                  builder: (context, _) => GestureDetector(
                    behavior: HitTestBehavior.opaque,
                    onTap: onDelete,
                    child: Opacity(
                      opacity: hovered || isTouchDevice ? 1 : 0,
                      child: const PpIcon.small('close'),
                    ),
                  ),
                ),
              ),
          ],
        ),
      ),
    );
  }
}
