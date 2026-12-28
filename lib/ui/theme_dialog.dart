import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/widgets.dart';

import '../editor/shape_factory.dart';
import '../editor/token_editor.dart';
import '../l10n/l10n.dart';
import '../model/tokens.dart';
import 'canvas_menu.dart';
import 'controls.dart';
import 'dialogs.dart';
import 'theme.dart';
import 'token_sets.dart';
import 'tooltip.dart';

/// All themes of the file: turn them on and off, create and change them,
/// `themes/create_modal.cljs` in Penpot.
Future<void> showThemes(BuildContext context, TokenEditor tokens) =>
    showPpPopover<void>(
      context,
      barrier: const Color(0x99000000),
      builder: (_) => ThemesDialog(tokens: tokens),
    );

class ThemesDialog extends StatefulWidget {
  const ThemesDialog({super.key, required this.tokens});

  final TokenEditor tokens;

  @override
  State<ThemesDialog> createState() => _ThemesDialogState();
}

class _ThemesDialogState extends State<ThemesDialog> {
  TokenEditor get _tokens => widget.tokens;

  /// Without a theme, it starts with the first one.
  late bool _isEditing = _tokens.library.themes.isEmpty;
  late bool _hasList = !_isEditing;

  /// Theme that is being changed, `null` is a new one.
  TokenTheme? _theme;
  String _group = '';
  String _name = '';
  Set<String> _sets = const {};
  String? _error;

  void _edit(TokenTheme? theme) => setState(() {
    _isEditing = true;
    _theme = theme;
    _group = theme?.group ?? '';
    _name = theme?.name ?? '';
    _sets = theme?.sets ?? const {};
    _error = null;
  });

  void _back() => setState(() {
    _isEditing = false;
    _hasList = true;
  });

  void _close() => unawaited(Navigator.of(context).maybePop());

  void _change(VoidCallback update) => setState(() {
    update();
    _error = _name.trim().isEmpty
        ? null
        : _tokens.library.themeNameBlocker(_group, _name, id: _theme?.id);
  });

  void _save() {
    PpTextField.commitActive();
    if (_name.trim().isEmpty || _error != null) return;
    final id = _theme?.id ?? newId();
    _tokens.edit(
      _theme == null ? tr('Create theme') : tr('Edit theme'),
      (library) =>
          library.withTheme(id: id, group: _group, name: _name, sets: _sets),
    );
    _back();
  }

  void _delete(TokenTheme theme) => _tokens.edit(
    tr('Delete theme'),
    (library) => library.withoutTheme(theme),
  );

  @override
  Widget build(BuildContext context) => _isEditing ? _form() : _list();

  // --- List -----------------------------------------------------------------

  Widget _list() {
    final theme = PpTheme.of(context);
    final library = _tokens.library;
    final hasThemes = library.themes.isNotEmpty;
    return PpDialog(
      title: tr('Themes list'),
      text: hasThemes
          ? tr(
              'Here you can manage your themes, enable / disable them and '
              'configure its active sets.',
            )
          : null,
      width: 512,
      actions: [
        PpButton(label: tr('Close'), onTap: _close),
        PpButton(
          label: tr('Add new theme'),
          primary: true,
          onTap: () => _edit(null),
        ),
      ],
      child: hasThemes
          ? SingleChildScrollView(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                spacing: 32,
                children: [
                  for (final group in library.themeGroups)
                    _groupOf(theme, library, group),
                ],
              ),
            )
          : Padding(
              padding: const EdgeInsets.symmetric(vertical: 72),
              child: Column(
                mainAxisSize: MainAxisSize.min,
                spacing: Sp.m,
                children: [
                  Text(
                    tr('You currently have no themes.'),
                    style: theme.type.bodyLarge,
                  ),
                  Text(
                    tr('Create your first theme now.'),
                    style: theme.type.bodySmallMuted,
                  ),
                ],
              ),
            ),
    );
  }

  Widget _groupOf(PpTheme theme, TokenLibrary library, String group) => Column(
    crossAxisAlignment: CrossAxisAlignment.stretch,
    spacing: 6,
    children: [
      if (group.isNotEmpty)
        Padding(
          padding: const EdgeInsets.only(bottom: 6),
          child: Row(
            spacing: Sp.xs,
            children: [
              const PpIcon('group'),
              Expanded(
                child: Text(
                  group,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: theme.type.bodySmallMuted,
                ),
              ),
            ],
          ),
        ),
      for (final entry in library.themes)
        if (entry.group == group) _themeRow(theme, library, entry),
    ],
  );

  Widget _themeRow(PpTheme theme, TokenLibrary library, TokenTheme entry) {
    final active = library.isThemeActive(entry);
    final count = entry.sets.length;
    return Row(
      spacing: 6,
      children: [
        PpSwitch(
          label: entry.name,
          value: active,
          onChanged: (value) => setState(
            () => _tokens.edit(
              tr('Switch theme'),
              (library) => library.withThemeActive(entry, active: value),
            ),
          ),
        ),
        Expanded(
          child: Text(
            entry.name,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: theme.type.bodySmall,
          ),
        ),
        PpTooltip(
          message: tr('Edit theme and manage sets'),
          child: Semantics(
            button: true,
            child: Hover(
              builder: (context, hovered) => GestureDetector(
                onTap: () => _edit(entry),
                child: Container(
                  height: kControlHeight,
                  padding: const EdgeInsets.only(left: Sp.m, right: 6),
                  decoration: BoxDecoration(
                    color: theme.colors.backgroundTertiary,
                    borderRadius: BorderRadius.circular(8),
                  ),
                  child: Row(
                    spacing: Sp.xs,
                    children: [
                      Text(
                        count == 0
                            ? tr('No active sets')
                            : tr('{0} active sets', [count]),
                        style: hovered
                            ? theme.type.bodySmall
                            : theme.type.bodySmallMuted,
                      ),
                      const PpIcon('arrow-right'),
                    ],
                  ),
                ),
              ),
            ),
          ),
        ),
        PpIconButton(
          icon: 'delete',
          label: tr('Delete theme'),
          onTap: () => setState(() => _delete(entry)),
        ),
      ],
    );
  }

  // --- Form -----------------------------------------------------------------

  Widget _form() {
    final theme = PpTheme.of(context);
    final old = _theme;
    final library = _tokens.library;
    return PpDialog(
      title: old == null ? tr('Add new theme') : tr('Edit theme'),
      width: 512,
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        spacing: Sp.xl,
        children: [
          if (_hasList) _backButton(theme),
          Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            spacing: Sp.m,
            children: [
              Expanded(flex: 3, child: _groupField(theme, library)),
              Expanded(flex: 5, child: _nameField(theme)),
            ],
          ),
          Text(
            tr(
              'Define what token sets should be used as part of this theme '
              'option:',
            ),
            style: theme.type.bodySmallMuted,
          ),
          Flexible(
            child: Container(
              constraints: const BoxConstraints(maxHeight: 452),
              clipBehavior: Clip.antiAlias,
              decoration: BoxDecoration(
                borderRadius: BorderRadius.circular(8),
                border: Border.all(color: theme.colors.backgroundQuaternary),
              ),
              child: library.isEmpty
                  ? Padding(
                      padding: const EdgeInsets.all(Sp.m),
                      child: Text(
                        tr('There are no sets defined yet. Create one first.'),
                        textAlign: TextAlign.center,
                        style: theme.type.bodySmallMuted,
                      ),
                    )
                  : SingleChildScrollView(
                      child: SetTree(
                        sets: library.setTree,
                        active: _sets,
                        onToggle: (node, {required active}) =>
                            _toggle(node.sets, active),
                        onTap: (set) => _toggle([set], !_sets.contains(set)),
                      ),
                    ),
            ),
          ),
          Row(
            spacing: 6,
            children: [
              if (old != null)
                PpButton(
                  label: tr('Delete'),
                  onTap: () {
                    _delete(old);
                    _back();
                  },
                ),
              const Spacer(),
              PpButton(label: tr('Cancel'), onTap: _close),
              PpButton(
                label: tr('Save theme'),
                primary: true,
                onTap: _name.trim().isEmpty || _error != null ? null : _save,
              ),
            ],
          ),
        ],
      ),
    );
  }

  void _toggle(Iterable<String> sets, bool active) => setState(
    () => _sets = active
        ? {..._sets, ...sets}
        : _sets.difference(sets.toSet()),
  );

  Widget _backButton(PpTheme theme) => Align(
    alignment: Alignment.centerLeft,
    child: Hover(
      builder: (context, hovered) {
        final color = hovered
            ? theme.colors.accentPrimary
            : theme.colors.foregroundSecondary;
        return GestureDetector(
          behavior: HitTestBehavior.opaque,
          onTap: _back,
          child: Row(
            mainAxisSize: MainAxisSize.min,
            spacing: Sp.xs,
            children: [
              Transform.rotate(
                angle: math.pi,
                child: PpIcon('arrow-right', color: color),
              ),
              Text(
                tr('Back to theme list'),
                style: theme.type.bodySmall.copyWith(color: color),
              ),
            ],
          ),
        );
      },
    ),
  );

  Widget _groupField(PpTheme theme, TokenLibrary library) {
    final groups = library.themeGroups.where((g) => g.isNotEmpty).toList();
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      spacing: Sp.xs,
      children: [
        Text(tr('Group'), style: theme.type.bodySmallMuted),
        PpTextField(
          value: _group,
          hint: tr('Add group (i.e. Mode)'),
          onChanged: (text) => _change(() => _group = text),
          onSubmitted: (text) => _change(() => _group = text),
          suffix: groups.isEmpty
              ? null
              : Builder(
                  builder: (anchor) => PpIconButton(
                    icon: 'arrow-down',
                    label: tr('Group'),
                    small: true,
                    width: Sp.xxl,
                    onTap: () => _chooseGroup(anchor, groups),
                  ),
                ),
        ),
      ],
    );
  }

  void _chooseGroup(BuildContext anchor, List<String> groups) {
    PpTextField.commitActive();
    final box = anchor.findRenderObject()! as RenderBox;
    unawaited(
      showPpMenu(
        context,
        box.localToGlobal(Offset(0, box.size.height + Sp.xs)),
        [
          for (final group in groups)
            MenuEntry(
              group,
              () => _change(() => _group = group),
              checked: group == _group,
            ),
        ],
      ),
    );
  }

  Widget _nameField(PpTheme theme) => Column(
    crossAxisAlignment: CrossAxisAlignment.stretch,
    spacing: Sp.xs,
    children: [
      Text(tr('Theme'), style: theme.type.bodySmallMuted),
      PpTextField(
        value: _name,
        hint: tr('Add a theme (i.e. Light)'),
        autofocus: true,
        onChanged: (text) => _change(() => _name = text),
        onSubmitted: (text) => _change(() => _name = text),
        onEnter: _save,
      ),
      if (_error case final error?)
        Text(
          error,
          style: theme.type.bodySmall.copyWith(
            color: theme.colors.foregroundError,
          ),
        ),
    ],
  );
}
