import 'package:flutter/widgets.dart';

import '../editor/fonts.dart';
import '../l10n/l10n.dart';
import '../platform/font_sources.dart';
import '../platform/font_store.dart';
import 'controls.dart';
import 'dialogs.dart';
import 'theme.dart';

/// Fonts of the open file: where they come from, which ones are missing, and
/// own files for them. [onPick] asks for font files, with a name only for this
/// family, and returns what became of it.
Future<void> showFonts(
  BuildContext context, {
  required FontStore store,
  required List<FontFamily> fonts,
  required Future<String?> Function(String? family) onPick,
}) => showPpPopover<void>(
  context,
  barrier: const Color(0x99000000),
  builder: (context) => ListenableBuilder(
    listenable: store,
    builder: (context, _) =>
        _FontDialog(store: store, fonts: fonts, onPick: onPick),
  ),
);

/// Asks where Google Fonts should come from.
class FontSourceField extends StatelessWidget {
  const FontSourceField({super.key, required this.store});

  final FontStore store;

  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: store,
    builder: (context, _) => Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      mainAxisSize: MainAxisSize.min,
      spacing: Sp.xs,
      children: [
        Text(
          tr('Download fonts from'),
          style: PpTheme.of(context).type.bodySmall,
        ),
        PpSelect(
          label: tr('Download fonts from'),
          value: store.source.label,
          selected: store.source.name,
          options: () => [
            for (final source in FontSource.values)
              PpOption(source.name, source.label),
          ],
          onSelected: (option) =>
              store.source = FontSource.values.byName(option.id),
        ),
        Text(
          store.source.hint,
          style: PpTheme.of(context).type.bodySmallMuted,
        ),
      ],
    ),
  );
}

class _FontDialog extends StatefulWidget {
  const _FontDialog({
    required this.store,
    required this.fonts,
    required this.onPick,
  });

  final FontStore store;
  final List<FontFamily> fonts;
  final Future<String?> Function(String? family) onPick;

  @override
  State<_FontDialog> createState() => _FontDialogState();
}

class _FontDialogState extends State<_FontDialog> {
  /// What happened last. The message at the bottom of the window would be
  /// behind the dialog.
  String? _notice;

  Future<void> _pick(String? family) async {
    final notice = await widget.onPick(family);
    if (mounted && notice != null) setState(() => _notice = notice);
  }

  Future<void> _find(Set<String> families) async {
    final found = await widget.store.findInstalled(families);
    if (!mounted) return;
    setState(
      () => _notice = found.isEmpty
          ? tr('None of the missing fonts is installed on this device.')
          : tr('Found on this device: {0}.', [found.join(', ')]),
    );
  }

  Future<void> _remove(String family) async {
    await widget.store.removeOwn(family);
    if (!mounted) return;
    setState(
      () => _notice = tr(
        'The files for “{0}” have been removed. The editor keeps drawing with '
        'them until the next start.',
        [family],
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final store = widget.store;
    final fonts = [
      for (final font in widget.fonts)
        (font, store.stateOf(font.id, font.family)),
    ]..sort((a, b) => (a.$2.isMissing ? 0 : 1) - (b.$2.isMissing ? 0 : 1));
    final missing = {
      for (final (font, state) in fonts)
        if (state.isMissing) font.family,
    };
    return PpDialog(
      title: tr('Fonts'),
      text:
          _notice ??
          tr(
            'The editor downloads the fonts of a file when it is opened and '
            'keeps them for later. For others you can choose TTF, OTF or WOFF files. They do not '
            'become part of the Penpot file.',
          ),
      width: 480,
      actions: [
        if (store.mustAsk && missing.isNotEmpty)
          PpButton(
            label: tr('Search this device'),
            onTap: () => _find(missing),
          ),
        PpButton(label: tr('Add font files'), onTap: () => _pick(null)),
        PpButton(
          label: tr('Done'),
          primary: true,
          onTap: () => Navigator.of(context).pop(),
        ),
      ],
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        mainAxisSize: MainAxisSize.min,
        spacing: Sp.l,
        children: [
          Flexible(
            child: SingleChildScrollView(
              child: Column(
                spacing: Sp.xs,
                children: [
                  for (final (font, state) in fonts) _row(font, state),
                ],
              ),
            ),
          ),
          FontSourceField(store: store),
        ],
      ),
    );
  }

  Widget _row(FontFamily font, FontState state) {
    final PpTheme(:type, :colors) = PpTheme.of(context);
    final isOwn = state == FontState.own;
    return Row(
      spacing: Sp.xs,
      children: [
        Expanded(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                font.name,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: type.bodySmall,
              ),
              Text(
                state.label,
                style: state.isMissing
                    ? type.bodySmallMuted.copyWith(color: colors.accentPrimary)
                    : type.bodySmallMuted,
              ),
            ],
          ),
        ),
        if (state.isMissing || isOwn || state == FontState.device)
          PpIconButton(
            icon: 'add',
            label: tr('Choose files for “{0}”', [font.family]),
            onTap: () => _pick(font.family),
          ),
        if (isOwn)
          PpIconButton(
            icon: 'remove',
            label: tr('Remove files for “{0}”', [font.family]),
            onTap: () => _remove(font.family),
          ),
      ],
    );
  }
}
