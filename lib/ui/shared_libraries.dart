import 'dart:async';

import 'package:flutter/widgets.dart';

import '../editor/editor_controller.dart';
import '../editor/library_update.dart';
import '../format/json_utils.dart';
import '../l10n/l10n.dart';
import '../model/library.dart';
import '../model/paint_source.dart';
import '../online/library_desk.dart';
import '../online/penpot_client.dart';
import '../platform/links.dart';
import '../render/canvas_renderer.dart';
import 'component_preview.dart';
import 'controls.dart';
import 'dialogs.dart';
import 'inspect_panel.dart' show SpecSwatch;
import 'theme.dart';

enum LibraryTab { file, shared, updates }

/// Libraries of a file on the server, like `libraries-dialog` in Penpot:
/// publish this file, link shared ones and take over what is new from them.
Future<void> showSharedLibraries(
  BuildContext context, {
  required EditorController controller,
  required CanvasRenderer renderer,
  required LibraryDesk desk,
  LibraryTab tab = LibraryTab.file,
}) => showPpPopover<void>(
  context,
  barrier: const Color(0x99000000),
  builder: (context) => _SharedLibraries(
    controller: controller,
    renderer: renderer,
    desk: desk,
    tab: tab,
  ),
);

/// Asks whether the open file is no longer to be a library for the team. The
/// files that use it are listed.
Future<bool> askToUnpublish(BuildContext context, LibraryDesk desk) async {
  final users = await desk.users();
  return context.mounted &&
      await askToDelete(
        context,
        title: tr('Unpublish Library'),
        text: users.isEmpty
            ? tr('Your team will no longer be able to use it.')
            : tr(
                'These files use it: {0}. Penpot copies what they already '
                'contain into their own libraries.',
                [users.join(', ')],
              ),
      );
}

class _SharedLibraries extends StatefulWidget {
  const _SharedLibraries({
    required this.controller,
    required this.renderer,
    required this.desk,
    required this.tab,
  });

  final EditorController controller;
  final CanvasRenderer renderer;
  final LibraryDesk desk;
  final LibraryTab tab;

  @override
  State<_SharedLibraries> createState() => _SharedLibrariesState();
}

/// How much a library contains.
typedef _Content = ({
  int components,
  int colors,
  int typographies,
  int tokens,
  int tokenSets,
  int tokenThemes,
});

class _SharedLibrariesState extends State<_SharedLibraries> {
  late LibraryTab _tab = widget.tab;
  String _query = '';
  bool _busy = false;
  String? _notice;
  bool _isError = false;

  /// Whether the list of changes is shown in full.
  bool _showsAll = false;

  LibraryDesk get _desk => widget.desk;
  EditorController get _controller => widget.controller;

  late final ComponentPreviews _previews = ComponentPreviews(
    _controller,
    widget.renderer,
  );

  @override
  void initState() {
    super.initState();
    _run(() async {
      await _desk.loadShared();
      await _desk.check();
    }, isQuiet: true);
  }

  /// Runs what needs the server. [done] is at the bottom of the dialog
  /// afterwards.
  Future<void> _run(
    Future<void> Function() action, {
    String? done,
    bool isQuiet = false,
  }) async {
    if (_busy) return;
    setState(() {
      _busy = !isQuiet;
      _notice = null;
      _isError = false;
    });
    try {
      await action();
      _notice = done ?? _notice;
    } on PenpotServerException catch (error) {
      _notice = error.message;
      _isError = true;
    } on Object catch (error) {
      _notice = tr('This did not work: {0}', [error]);
      _isError = true;
    }
    if (!isQuiet) _busy = false;
    if (mounted) setState(() {});
  }

  @override
  Widget build(BuildContext context) {
    final theme = PpTheme.of(context);
    return ListenableBuilder(
      listenable: Listenable.merge([_desk, _controller]),
      builder: (context, _) {
        final notice = _busy ? tr('One moment…') : _notice;
        return PpDialog(
          title: tr('Libraries'),
          width: 712,
          actions: [
            PpButton(
              label: tr('Done'),
              onTap: () => Navigator.of(context).pop(),
            ),
          ],
          // The file can close while the dialog is open.
          child: !_desk.isAvailable || _controller.page == null
              ? Text(
                  tr('The file is no longer open.'),
                  style: theme.type.bodySmallMuted,
                )
              : SizedBox(
                  height: 400,
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    spacing: Sp.m,
                    children: [
                      PpTabs<LibraryTab>(
                        tabs: [
                          (LibraryTab.file, tr('This file')),
                          (LibraryTab.shared, tr('Libraries')),
                          (
                            LibraryTab.updates,
                            _desk.updates.isEmpty
                                ? tr('Updates')
                                : tr('Updates ({0})', [_desk.updates.length]),
                          ),
                        ],
                        value: _tab,
                        onChanged: (tab) => setState(() => _tab = tab),
                      ),
                      Expanded(
                        child: switch (_tab) {
                          LibraryTab.file => _file(theme),
                          LibraryTab.shared => _shared(theme),
                          LibraryTab.updates => _updates(theme),
                        },
                      ),
                      if (notice != null)
                        Text(
                          notice,
                          style: theme.type.bodySmall.copyWith(
                            color: _isError ? theme.colors.accentError : null,
                          ),
                        ),
                    ],
                  ),
                ),
        );
      },
    );
  }

  // --- This file ------------------------------------------------------------

  String get _fileId => _controller.document!.mainFileId;

  _Content _contentOf(String fileId) {
    final shelf = _controller.libraryOf(fileId);
    final tokens = shelf.tokenStore.isOwn ? shelf.tokens : null;
    return (
      components: _controller.variants.componentsIn(fileId).length,
      colors: shelf.colors.length,
      typographies: shelf.typographies.length,
      tokens:
          tokens?.sets.fold<int>(0, (sum, set) => sum + set.tokens.length) ??
          0,
      tokenSets: tokens?.sets.length ?? 0,
      tokenThemes: tokens?.themes.length ?? 0,
    );
  }

  /// Linked libraries that need the library [id] themselves.
  List<LibraryLink> _usersOf(String id) => [
    for (final link in _desk.links)
      if (link.id != id &&
          (_desk.shared ?? const <SharedLibrary>[]).any(
            (library) => library.id == link.id && library.uses.contains(id),
          ))
        link,
  ];

  /// The linked libraries as a tree: each one is followed by those that it
  /// brings along, like `sort-linked-libraries`.
  List<({LibraryLink link, LibraryLink? parent})> _tree() {
    final links = [..._desk.links]
      ..sort((a, b) => a.name.toLowerCase().compareTo(b.name.toLowerCase()));
    final users = {for (final link in links) link.id: _usersOf(link.id)};
    bool isRoot(LibraryLink link) => !link.isIndirect || users[link.id]!.isEmpty;
    final result = <({LibraryLink link, LibraryLink? parent})>[];
    final seen = <String>{};
    void visit(LibraryLink link, LibraryLink? parent) {
      if (!seen.add(link.id)) return;
      result.add((link: link, parent: parent));
      for (final child in links) {
        if (!isRoot(child) && users[child.id]!.contains(link)) {
          visit(child, link);
        }
      }
    }

    for (final link in links.where(isRoot)) {
      visit(link, null);
    }
    // Libraries that only use each other have no root.
    for (final link in links) {
      visit(link, null);
    }
    return result;
  }

  String get _tokensSource =>
      _controller.libraryOf(_fileId).tokenStore.sourceId;

  /// Whether the tokens come from the file [id], or a button for that.
  Widget _source(PpTheme theme, String id) => _tokensSource == id
      ? Text(tr('Tokens source'), style: theme.type.bodySmallMuted)
      : PpButton(
          label: tr('Set as tokens source'),
          onTap: _busy
              ? null
              : () => setState(() {
                  _notice = _controller.tokens.takeFrom(id);
                  _isError = _notice != null;
                }),
        );

  Widget _file(PpTheme theme) {
    final links = _tree();
    final own = _contentOf(_fileId);
    return ListView(
      children: [
        PpSectionTitle(title: tr('Assets in this file')),
        _row(
          theme,
          tr('File library'),
          _summary(own, empty: tr('No assets yet')),
          isPlain: true,
          actions: [
            if (_tokensSource != _fileId || own.tokenSets > 0)
              _source(theme, _fileId),
            PpButton(
              label: _desk.isShared
                  ? tr('Unpublish')
                  : tr('Publish'),
              primary: !_desk.isShared,
              onTap: _busy ? null : () => _toggleShare(own),
            ),
          ],
        ),
        const SizedBox(height: Sp.m),
        PpSectionTitle(title: tr('Connected libraries')),
        if (links.isEmpty)
          _empty(
            theme,
            tr('No connected libraries yet.'),
            PpButton(
              label: tr('Add a shared library'),
              onTap: () => setState(() => _tab = LibraryTab.shared),
            ),
          ),
        for (final (:link, :parent) in links) _link(theme, link, parent),
      ],
    );
  }

  Widget _link(PpTheme theme, LibraryLink link, LibraryLink? parent) {
    final content = _contentOf(link.id);
    return _row(
      theme,
      link.name,
      [
        _summary(content),
        if (parent != null) '(${tr('Connected through')} ${parent.name})',
      ].where((line) => line.isNotEmpty).join('\n'),
      isNested: parent != null,
      actions: [
        if (content.tokenSets > 0 || _tokensSource == link.id)
          _source(theme, link.id),
        PpIconButton(
          icon: 'detach',
          label: tr('Disconnect “{0}”', [link.name]),
          onTap: _busy || link.isIndirect || _usersOf(link.id).isNotEmpty
              ? null
              : () => _run(
                  () => _desk.unlink(link.id),
                  done: tr('“{0}” has been disconnected.', [link.name]),
                ),
        ),
      ],
    );
  }

  Future<void> _toggleShare(_Content own) async {
    if (_desk.isShared) {
      var agreed = false;
      await _run(() async => agreed = await askToUnpublish(context, _desk));
      if (!agreed) return;
      return _run(
        () => _desk.share(isShared: false),
        done: tr('This file is no longer a shared library.'),
      );
    }
    if (_summary(own).isEmpty) {
      final agreed = await askToAgree(
        context,
        title: tr('Publish empty library'),
        text: tr(
          'Your library is empty. Are you sure you want to publish it?',
        ),
        label: tr('Publish'),
      );
      if (!agreed) return;
    }
    return _run(
      () => _desk.share(isShared: true),
      done: tr('Your team can now use this file as a library.'),
    );
  }

  // --- Shared libraries -----------------------------------------------------

  Widget _shared(PpTheme theme) {
    final all = [
      for (final library in _desk.shared ?? const <SharedLibrary>[])
        if (library.id != _fileId) library,
    ];
    final words = _query.trim().toLowerCase();
    final found = [
      for (final library in all)
        if (library.name.toLowerCase().contains(words)) library,
    ];
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      spacing: Sp.s,
      children: [
        PpSectionTitle(title: tr('Shared libraries')),
        PpTextField(
          value: _query,
          hint: tr('Search shared libraries'),
          leading: const SizedBox.square(
            dimension: 28,
            child: Center(child: PpIcon.small('search')),
          ),
          onChanged: (text) => setState(() => _query = text),
          onSubmitted: (text) => setState(() => _query = text),
        ),
        Expanded(
          child: found.isEmpty
              ? _desk.shared != null && words.isEmpty
                    ? _empty(
                        theme,
                        tr(
                          'There are no Shared Libraries at your team, you can '
                          'look for',
                        ),
                        PpButton(
                          label: tr('some templates in here'),
                          onTap: () => unawaited(
                            openLink('https://penpot.app/libraries-templates'),
                          ),
                        ),
                      )
                    : _empty(
                        theme,
                        _desk.shared != null
                            ? tr('No matches found for “{0}“', [_query.trim()])
                            : _isError
                            ? tr('The list is missing.')
                            : tr('Loading…'),
                      )
              : ListView(
                  children: [
                    for (final library in found) _library(theme, library),
                  ],
                ),
        ),
      ],
    );
  }

  Widget _library(PpTheme theme, SharedLibrary library) {
    final isLinked = _desk.links.any(
      (link) => link.id == library.id && !link.isIndirect,
    );
    return _row(
      theme,
      library.name,
      _summary((
        components: library.components,
        colors: library.colors,
        typographies: library.typographies,
        tokens: library.tokens,
        tokenSets: library.tokenSets,
        tokenThemes: library.tokenThemes,
      )),
      actions: [
        if (isLinked)
          Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              PpIcon.small('tick', color: theme.colors.accentTertiary),
              Text(
                tr('Added'),
                style: theme.type.bodySmall.copyWith(
                  color: theme.colors.accentTertiary,
                ),
              ),
            ],
          )
        else
          PpIconButton(
            icon: 'add',
            label: tr('Connect “{0}”', [library.name]),
            onTap: _busy
                ? null
                : () => _run(
                    () => _desk.link(library.id),
                    done: tr('“{0}” has been connected.', [library.name]),
                  ),
          ),
      ],
    );
  }

  // --- Updates --------------------------------------------------------------

  Widget _updates(PpTheme theme) {
    final updates = _desk.updates;
    if (updates.isEmpty) {
      return _empty(
        theme,
        tr('There are no Shared Libraries that need update'),
      );
    }
    return ListView(
      children: [
        PpSectionTitle(title: tr('Library updates')),
        for (final update in updates) _update(theme, update),
      ],
    );
  }

  /// The first five of a kind and, after them, a sign that there are more.
  List<Widget> _some<T>(List<T> items, Widget Function(T item) build) => [
    for (final item in _showsAll ? items : items.take(_few)) build(item),
    if (!_showsAll && items.length > _few)
      SizedBox(
        width: 180,
        child: Text('(…)', style: PpTheme.of(context).type.bodySmall),
      ),
  ];

  static const int _few = 5;

  bool _isLong(LibraryUpdate update) => [
    update.components,
    update.colors,
    update.typographies,
  ].any((items) => items.length > _few);

  Widget _update(PpTheme theme, LibraryUpdate update) => _row(
    theme,
    update.name,
    _summary((
      components: update.components.length,
      colors: update.colors.length,
      typographies: update.typographies.length,
      tokens: 0,
      tokenSets: 0,
      tokenThemes: 0,
    )),
    actions: [
      PpButton(
        label: tr('Update'),
        primary: true,
        onTap: () {
          _desk.update([update.id]);
          setState(
            () => _notice = tr('“{0}” has been applied.', [update.name]),
          );
        },
      ),
    ],
    below: Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      spacing: Sp.s,
      children: [
        Wrap(
          spacing: Sp.xxl,
          runSpacing: Sp.xs,
          children: [
            ..._some(
              update.components,
              (item) => _entry(
                theme,
                item,
                ComponentPreview(item, previews: _previews, size: 24),
              ),
            ),
            ..._some(
              update.colors,
              (item) => _entry(theme, item, switch (_paintOf(item)) {
                final source? => SpecSwatch(source),
                null => const PpIcon('img'),
              }),
            ),
            ..._some(
              update.typographies,
              (item) => _entry(
                theme,
                item,
                Text(
                  tr('Ag'),
                  style: theme.type.titleSmall.copyWith(
                    fontFamily: '${item.json['fontFamily']}',
                  ),
                ),
              ),
            ),
          ],
        ),
        if (!_showsAll && _isLong(update))
          PpButton(
            label: tr('see all changes'),
            onTap: () => setState(() => _showsAll = true),
          ),
      ],
    ),
  );

  static PaintSource? _paintOf(LibraryItem item) => PaintSource.parse({
    'fillColor': ?item.json['color'],
    'fillColorGradient': ?asJson(item.json['gradient']),
    'fillOpacity': doubleOr(item.json['opacity'], 1),
  }, 'fill');

  Widget _entry(PpTheme theme, LibraryItem item, Widget mark) => SizedBox(
    width: 180,
    child: Row(
      spacing: Sp.s,
      children: [
        mark,
        Expanded(
          child: Text(
            item.name,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: theme.type.bodySmall,
          ),
        ),
      ],
    ),
  );

  // --- Building blocks ------------------------------------------------------

  static String _summary(_Content content, {String? empty}) {
    String? count(int number, String one, String many) =>
        number == 0 ? null : '$number ${number == 1 ? one : many}';
    final lines = [
      [
        count(content.components, tr('component'), tr('components')),
        count(content.colors, tr('color'), tr('colors')),
        count(content.typographies, tr('typography'), tr('typographies')),
      ].nonNulls.join(' · '),
      [
        count(content.tokens, tr('token'), tr('tokens')),
        count(content.tokenSets, tr('set'), tr('sets')),
        count(content.tokenThemes, tr('theme'), tr('themes')),
      ].nonNulls.join(' · '),
    ].where((line) => line.isNotEmpty);
    return lines.isEmpty ? empty ?? '' : lines.join('\n');
  }

  Widget _row(
    PpTheme theme,
    String name,
    String detail, {
    List<Widget> actions = const [],
    Widget? below,
    bool isPlain = false,
    bool isNested = false,
  }) => Container(
    margin: EdgeInsets.only(bottom: Sp.s, left: isNested ? Sp.l : 0),
    padding: const EdgeInsets.all(Sp.m),
    decoration: isPlain
        ? null
        : BoxDecoration(
            borderRadius: BorderRadius.circular(8),
            border: Border.all(color: theme.colors.backgroundQuaternary),
          ),
    child: Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      spacing: Sp.m,
      children: [
        Row(
          spacing: Sp.s,
          children: [
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    name,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: theme.type.bodyLarge,
                  ),
                  if (detail.isNotEmpty)
                    Text(detail, style: theme.type.bodySmallMuted),
                ],
              ),
            ),
            ...actions,
          ],
        ),
        ?below,
      ],
    ),
  );

  Widget _empty(PpTheme theme, String text, [Widget? action]) => Padding(
    padding: const EdgeInsets.symmetric(vertical: 40),
    child: Column(
      spacing: Sp.m,
      children: [
        Text(
          text,
          textAlign: TextAlign.center,
          style: theme.type.bodySmallMuted,
        ),
        ?action,
      ],
    ),
  );
}
