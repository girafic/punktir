import 'dart:async';

import 'package:flutter/widgets.dart';

import '../l10n/l10n.dart';
import '../online/comment_desk.dart';
import '../online/version_desk.dart';
import '../online/versions.dart';
import 'canvas_menu.dart';
import 'comments.dart';
import 'controls.dart';
import 'history_panel.dart';
import 'theme.dart';
import 'workspace_header.dart';

/// Versions of the file on the server, the tab “History” in Penpot's
/// `sidebar/versions.cljs`.
class VersionsPanel extends StatefulWidget {
  const VersionsPanel({
    super.key,
    required this.desk,
    required this.people,
    required this.onPreview,
    required this.onRestore,
    this.shownId,
  });

  final VersionDesk desk;

  /// Knows names and pictures.
  final CommentDesk people;
  final ValueChanged<FileVersion> onPreview;
  final ValueChanged<FileVersion> onRestore;

  /// Version that is currently visible.
  final String? shownId;

  @override
  State<VersionsPanel> createState() => _VersionsPanelState();
}

class _VersionsPanelState extends State<VersionsPanel> {
  /// Expanded days.
  final Set<(DateTime, bool)> _open = {};

  VersionDesk get _desk => widget.desk;

  @override
  void initState() {
    super.initState();
    unawaited(_desk.refresh());
  }

  List<MenuEntry> _menuOf(FileVersion version) {
    final me = widget.people.me?.id;
    final isMine = me != null && version.authorId == me;
    return [
      if (version.isPinned && isMine)
        MenuEntry(tr('Rename'), () => _desk.editing = version.id),
      MenuEntry(tr('Preview version'), () => widget.onPreview(version)),
      MenuEntry(
        version.isPinned ? tr('Restore') : tr('Restore version'),
        () => widget.onRestore(version),
      ),
      if (!version.isPinned)
        MenuEntry(tr('Pin version'), () => _desk.pin(version))
      else ...[
        if (version.isLocked && version.lockedBy == me)
          MenuEntry(tr('Unlock'), () => _desk.lock(version, isLocked: false))
        else if (isMine && !version.isLocked)
          MenuEntry(tr('Lock'), () => _desk.lock(version, isLocked: true)),
        if (!version.isLocked || version.lockedBy == me)
          MenuEntry(tr('Delete'), () => _desk.delete(version)),
      ],
    ];
  }

  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: Listenable.merge([_desk, widget.people]),
    builder: (context, _) {
      final type = PpTheme.of(context).type;
      final versions = _desk.versions;
      final entries = _desk.entries;
      return Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Padding(
            padding: const EdgeInsets.fromLTRB(Sp.m, Sp.m, Sp.m, 0),
            child: _filter(),
          ),
          if (versions == null)
            Expanded(
              child: PanelHint(
                icon: _desk.problem == null ? 'clock' : 'history',
                text: _desk.problem ?? tr('Loading…'),
              ),
            )
          else ...[
            Padding(
              padding: const EdgeInsets.fromLTRB(Sp.xl, Sp.s, Sp.m, Sp.s),
              child: PpSectionTitle(
                title: tr('Save version'),
                trailing: PpIconButton(
                  icon: 'pin',
                  label: tr('Save version'),
                  onTap: () => unawaited(_desk.create()),
                ),
              ),
            ),
            Expanded(
              child: versions.isEmpty
                  ? PanelHint(
                      icon: 'history',
                      text: tr('There are no versions yet'),
                    )
                  : ListView.separated(
                      padding: const EdgeInsets.symmetric(horizontal: Sp.m),
                      itemCount: entries.length,
                      separatorBuilder: (_, _) => const SizedBox(height: 6),
                      itemBuilder: (context, index) => _entry(entries[index]),
                    ),
            ),
            Padding(
              padding: const EdgeInsets.all(Sp.l),
              child: Text(
                tr(
                  'Penpot only keeps autosaved versions for a while, pinned '
                  'ones stay.',
                ),
                style: type.bodySmallMuted,
              ),
            ),
          ],
        ],
      );
    },
  );

  Widget _filter() {
    final me = widget.people.me?.id;
    const all = 'all';
    final options = [
      PpOption(all, tr('All versions')),
      if (me != null) PpOption(me, tr('My versions')),
      for (final id in _desk.authors)
        if (id != me)
          if (widget.people.personWith(id) case final person?)
            PpOption(id, tr('Versions by {0}', [person.name])),
    ];
    final selected = _desk.author ?? all;
    return PpSelect(
      label: tr('Versions filter'),
      value: options
          .firstWhere(
            (option) => option.id == selected,
            orElse: () => options.first,
          )
          .label,
      selected: selected,
      options: () => options,
      onSelected: (option) =>
          _desk.author = option.id == all ? null : option.id,
    );
  }

  Widget _entry(VersionEntry entry) {
    final version = entry.versions.first;
    if (entry.isGroup) {
      final day = (entry.time, version.isRepair);
      return _Group(
        key: ValueKey(day),
        entry: entry,
        shownId: widget.shownId,
        isOpen: _open.contains(day),
        onToggle: () => setState(() {
          if (!_open.remove(day)) _open.add(day);
        }),
        menuOf: _menuOf,
      );
    }
    return _Pinned(
      key: ValueKey(version.id),
      version: version,
      people: widget.people,
      isShown: version.id == widget.shownId,
      isEditing: version.id == _desk.editing,
      onRename: (label) => _desk.rename(version, label),
      onDone: () {
        if (_desk.editing == version.id) _desk.editing = null;
      },
      menu: () => _menuOf(version),
    );
  }
}

/// Border around an entry, `milestone` in Penpot.
class _Frame extends StatelessWidget {
  const _Frame({
    required this.isShown,
    required this.leading,
    required this.child,
    this.trailing,
  });

  final bool isShown;
  final Widget? leading;
  final Widget child;
  final Widget? trailing;

  @override
  Widget build(BuildContext context) {
    final colors = PpTheme.of(context).colors;
    return Hover(
      cursor: MouseCursor.defer,
      builder: (context, hovered) => Container(
        padding: const EdgeInsets.fromLTRB(0, Sp.s, Sp.xs, Sp.s),
        decoration: BoxDecoration(
          borderRadius: BorderRadius.circular(8),
          border: Border.all(
            color: hovered || isShown
                ? colors.accentPrimary
                : const Color(0x00000000),
          ),
        ),
        child: Row(
          children: [
            SizedBox(
              width: Sp.xxl + Sp.l,
              child: Align(alignment: Alignment.centerRight, child: leading),
            ),
            const SizedBox(width: Sp.s),
            Expanded(child: child),
            ?trailing,
          ],
        ),
      ),
    );
  }
}

class _MenuButton extends StatelessWidget {
  const _MenuButton({required this.entries});

  final List<MenuEntry> Function() entries;

  @override
  Widget build(BuildContext context) => Builder(
    builder: (anchor) => PpIconButton(
      icon: 'menu',
      label: tr('Open version menu'),
      onTap: () => openMenuBelow(anchor, entries()),
    ),
  );
}

class _Pinned extends StatelessWidget {
  const _Pinned({
    super.key,
    required this.version,
    required this.people,
    required this.isShown,
    required this.isEditing,
    required this.onRename,
    required this.onDone,
    required this.menu,
  });

  final FileVersion version;
  final CommentDesk people;
  final bool isShown;
  final bool isEditing;
  final ValueChanged<String> onRename;
  final VoidCallback onDone;
  final List<MenuEntry> Function() menu;

  @override
  Widget build(BuildContext context) {
    final type = PpTheme.of(context).type;
    final author = version.authorId;
    return _Frame(
      isShown: isShown,
      leading: PersonAvatar(
        desk: people,
        person: author == null ? null : people.personWith(author),
      ),
      trailing: _MenuButton(entries: menu),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          if (isEditing)
            PpTextField(
              value: version.label,
              autofocus: true,
              onSubmitted: (text) {
                if (text.trim().isNotEmpty) onRename(text.trim());
              },
              onDone: onDone,
            )
          else
            Row(
              children: [
                Flexible(
                  child: Text(
                    version.title,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: type.bodySmall,
                  ),
                ),
                if (version.isLocked)
                  const Padding(
                    padding: EdgeInsets.only(left: Sp.s),
                    child: PpIcon.small('lock'),
                  ),
              ],
            ),
          Text(L10n.ago(version.created), style: type.bodySmallMuted),
        ],
      ),
    );
  }
}

/// Everything the server saved by itself on one day.
class _Group extends StatelessWidget {
  const _Group({
    super.key,
    required this.entry,
    required this.shownId,
    required this.isOpen,
    required this.onToggle,
    required this.menuOf,
  });

  final VersionEntry entry;
  final String? shownId;
  final bool isOpen;
  final VoidCallback onToggle;
  final List<MenuEntry> Function(FileVersion version) menuOf;

  @override
  Widget build(BuildContext context) {
    final PpTheme(:colors, :type) = PpTheme.of(context);
    final count = entry.versions.length;
    return _Frame(
      isShown: entry.versions.any((version) => version.id == shownId),
      leading: null,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        spacing: Sp.xxs,
        children: [
          Text(entry.versions.first.title, style: type.bodySmall),
          Semantics(
            button: true,
            expanded: isOpen,
            child: Hover(
              builder: (context, hovered) => GestureDetector(
                behavior: HitTestBehavior.opaque,
                onTap: onToggle,
                child: Row(
                  mainAxisSize: MainAxisSize.min,
                  spacing: Sp.xs,
                  children: [
                    PpIcon.small('clock', color: colors.accentWarning),
                    Flexible(
                      child: Text(
                        count == 1
                            ? tr('1 autosaved version')
                            : tr('{0} autosave versions', [count]),
                        style: type.bodySmallMuted.copyWith(
                          color: hovered ? colors.accentPrimary : null,
                        ),
                      ),
                    ),
                    PpIcon.small(isOpen ? 'arrow-down' : 'arrow-right'),
                  ],
                ),
              ),
            ),
          ),
          if (isOpen)
            for (final version in entry.versions)
              Row(
                children: [
                  Expanded(
                    child: Text(
                      FileVersion.timeOf(version.created),
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: type.bodySmallMuted.copyWith(
                        color: version.id == shownId
                            ? colors.accentPrimary
                            : null,
                      ),
                    ),
                  ),
                  _MenuButton(entries: () => menuOf(version)),
                ],
              ),
        ],
      ),
    );
  }
}
