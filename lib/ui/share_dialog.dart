import 'dart:async';

import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';

import '../l10n/l10n.dart';
import '../model/document.dart';
import '../online/penpot_client.dart';
import '../online/remote_file.dart';
import '../online/share_links.dart';
import 'controls.dart';
import 'dialogs.dart';
import 'theme.dart';

/// “Share prototypes”, after `viewer/share_link.cljs` in Penpot. [pageId] is
/// the page that is currently visible.
Future<void> showShareDialog(
  BuildContext context, {
  required RemoteDocument remote,
  required String pageId,
  required bool isSaved,
}) => showPpPopover<void>(
  context,
  builder: (context) =>
      _ShareDialog(remote: remote, pageId: pageId, isSaved: isSaved),
);

class _ShareDialog extends StatefulWidget {
  const _ShareDialog({
    required this.remote,
    required this.pageId,
    required this.isSaved,
  });

  final RemoteDocument remote;
  final String pageId;

  /// Whether the server has everything that is visible here.
  final bool isSaved;

  @override
  State<_ShareDialog> createState() => _ShareDialogState();
}

class _ShareDialogState extends State<_ShareDialog> {
  static const double _width = 500;

  RemoteDocument get _remote => widget.remote;
  String get _fileId => _remote.file.id;

  /// Only what exists on the server can be shared.
  late final List<PenpotPage> _pages = [
    for (final page in _remote.base.pages)
      if (page.fileId == _fileId) page,
  ];
  late final String _current =
      (_pages.where((page) => page.id == widget.pageId).firstOrNull ??
              _pages.first)
          .id;

  /// `null` as long as they have not been loaded.
  List<ShareLink>? _links;
  late Set<String> _shared = {_current};
  ShareScope _comment = ShareScope.team;
  ShareScope _inspect = ShareScope.team;

  bool _showsRights = false;
  bool _asksToDelete = false;
  bool _busy = false;
  String? _notice;
  bool _isError = false;
  Timer? _timer;

  ShareLink? get _link => _links
      ?.where((link) => link.isFor(_shared, _comment, _inspect))
      .firstOrNull;

  String _addressOf(ShareLink link) => _remote.client
      .shared(
        link,
        fileId: _fileId,
        pageId: _pages.firstWhere((page) => link.pages.contains(page.id)).id,
      )
      .toString();

  @override
  void initState() {
    super.initState();
    unawaited(
      _run(() async => _links = await _remote.client.shareLinks(_fileId)),
    );
  }

  @override
  void dispose() {
    _timer?.cancel();
    super.dispose();
  }

  Future<void> _run(Future<void> Function() action) async {
    if (_busy) return;
    setState(() {
      _busy = true;
      _notice = null;
      _isError = false;
    });
    try {
      await action();
    } on PenpotServerException catch (error) {
      _notice = error.message;
      _isError = true;
    }
    if (mounted) setState(() => _busy = false);
  }

  Future<void> _create() => _run(() async {
    final link = await _remote.client.createShareLink(
      _fileId,
      pages: _shared,
      comment: _comment,
      inspect: _inspect,
    );
    _links = [...?_links, link];
  });

  Future<void> _delete(ShareLink link) => _run(() async {
    _asksToDelete = false;
    await _remote.client.deleteShareLink(link.id);
    _links = [
      for (final other in _links!)
        if (other.id != link.id) other,
    ];
  });

  Future<void> _copy(ShareLink link) async {
    await Clipboard.setData(ClipboardData(text: _addressOf(link)));
    if (!mounted) return;
    setState(() {
      _notice = tr('Link copied successfully');
      _isError = false;
    });
    _timer?.cancel();
    _timer = Timer(const Duration(seconds: 2), () {
      if (mounted) setState(() => _notice = null);
    });
  }

  void _set(VoidCallback change) => setState(() {
    change();
    _asksToDelete = false;
    _notice = null;
  });

  /// There has to be at least one page.
  void _toggle(String id) {
    if (_shared.length == 1 && _shared.contains(id)) return;
    _set(
      () => _shared = _shared.contains(id)
          ? ({..._shared}..remove(id))
          : {..._shared, id},
    );
  }

  bool get _sharesAll => _shared.length == _pages.length;

  @override
  Widget build(BuildContext context) {
    final PpTheme(:colors, :type) = PpTheme.of(context);
    final link = _link;
    return SafeArea(
      child: Align(
        alignment: Alignment.topRight,
        child: Container(
          width: _width,
          margin: const EdgeInsets.fromLTRB(Sp.m, 52, Sp.m, Sp.m),
          padding: const EdgeInsets.all(Sp.xxxl),
          decoration: BoxDecoration(
            color: colors.backgroundPrimary,
            borderRadius: BorderRadius.circular(8),
            border: Border.all(color: colors.backgroundQuaternary, width: 2),
          ),
          child: SingleChildScrollView(
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Row(
                  children: [
                    Expanded(
                      child: PpHeadline(
                        tr('Share prototypes'),
                        color: colors.foregroundPrimary,
                      ),
                    ),
                    PpIconButton(
                      icon: 'close',
                      label: tr('Close'),
                      onTap: () => Navigator.of(context).pop(),
                    ),
                  ],
                ),
                const SizedBox(height: Sp.xxl),
                if (_links == null)
                  Text(
                    _notice ?? tr('Loading…'),
                    style: type.bodySmallMuted.copyWith(
                      color: _isError ? colors.accentError : null,
                    ),
                  )
                else ...[
                  if (link != null && _asksToDelete)
                    ..._question(link)
                  else
                    ..._offer(link),
                  if (!_asksToDelete) ...[
                    const SizedBox(height: Sp.xxl),
                    ..._rights(),
                  ],
                ],
              ],
            ),
          ),
        ),
      ),
    );
  }

  List<Widget> _offer(ShareLink? link) {
    final PpTheme(:colors, :type) = PpTheme.of(context);
    return [
      if (link != null) ...[
        Container(
          height: kControlHeight,
          padding: const EdgeInsets.only(left: Sp.s),
          decoration: BoxDecoration(
            color: colors.backgroundTertiary,
            borderRadius: BorderRadius.circular(8),
          ),
          child: Row(
            children: [
              Expanded(
                child: Text(
                  _addressOf(link),
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: type.bodySmall,
                ),
              ),
              PpIconButton(
                icon: 'clipboard',
                label: tr('Copy link'),
                onTap: () => unawaited(_copy(link)),
              ),
            ],
          ),
        ),
        const SizedBox(height: Sp.s),
      ],
      Row(
        spacing: Sp.s,
        children: [
          Expanded(
            child: Text(
              _notice ?? tr('Anyone with link will have access'),
              style: type.bodySmallMuted.copyWith(
                color: _notice == null
                    ? null
                    : _isError
                    ? colors.accentError
                    : colors.accentPrimary,
              ),
            ),
          ),
          if (link == null)
            PpButton(
              label: tr('Get link'),
              primary: true,
              onTap: _busy ? null : _create,
            )
          else
            PpButton(
              label: tr('Destroy link'),
              danger: true,
              onTap: _busy ? null : () => setState(() => _asksToDelete = true),
            ),
        ],
      ),
      if (!widget.isSaved) ...[
        const SizedBox(height: Sp.s),
        Text(
          tr(
            'This shows the state on the server. Your latest changes have not '
            'been saved there yet.',
          ),
          style: type.bodySmallMuted,
        ),
      ],
    ];
  }

  List<Widget> _question(ShareLink link) => [
    Text(
      tr(
        'Are you sure you want to remove this link? Nobody will be able to '
        'access the file with it any more.',
      ),
      style: PpTheme.of(context).type.bodySmallMuted,
    ),
    const SizedBox(height: Sp.xxl),
    Row(
      mainAxisAlignment: MainAxisAlignment.end,
      spacing: Sp.xs,
      children: [
        PpButton(
          label: tr('Cancel'),
          onTap: () => setState(() => _asksToDelete = false),
        ),
        PpButton(
          label: tr('Destroy link'),
          danger: true,
          onTap: _busy ? null : () => _delete(link),
        ),
      ],
    ),
  ];

  List<Widget> _rights() => [
    PpSectionTitle(
      title: tr('Manage permissions'),
      open: _showsRights,
      onToggle: () => setState(() => _showsRights = !_showsRights),
    ),
    if (_showsRights) ...[
      const SizedBox(height: Sp.s),
      _row(
        tr('Pages shared'),
        ConstrainedBox(
          constraints: const BoxConstraints(maxHeight: 216),
          child: SingleChildScrollView(child: _pageList()),
        ),
      ),
      for (final (title, scope, choose) in [
        (
          tr('Can comment'),
          _comment,
          (ShareScope value) => _comment = value,
        ),
        (
          tr('Can inspect code'),
          _inspect,
          (ShareScope value) => _inspect = value,
        ),
      ]) ...[
        const SizedBox(height: Sp.s),
        _row(
          title,
          PpSelect(
            label: title,
            value: scope.label,
            options: () => [
              for (final value in ShareScope.values)
                PpOption(value.name, value.label),
            ],
            onSelected: (option) =>
                _set(() => choose(ShareScope.values.byName(option.id))),
          ),
        ),
      ],
    ],
  ];

  Widget _row(String title, Widget child) => Row(
    crossAxisAlignment: CrossAxisAlignment.start,
    children: [
      SizedBox(
        width: 172,
        height: kControlHeight,
        child: Align(
          alignment: Alignment.centerLeft,
          child: Text(title, style: PpTheme.of(context).type.bodySmallMuted),
        ),
      ),
      Expanded(child: child),
    ],
  );

  Widget _pageList() {
    final PpTheme(:colors, :type) = PpTheme.of(context);
    Widget line(String label, bool value, VoidCallback onTap, [Widget? tail]) =>
        Container(
          height: kControlHeight,
          decoration: BoxDecoration(
            border: Border(
              bottom: BorderSide(color: colors.backgroundQuaternary),
            ),
          ),
          child: Row(
            children: [
              Expanded(
                child: PpCheck(
                  label: label,
                  value: value,
                  onChanged: (_) => onTap(),
                ),
              ),
              ?tail,
            ],
          ),
        );
    final count = _shared.length;
    return Column(
      children: [
        if (_pages.length > 1)
          line(
            tr('Select All'),
            _sharesAll,
            () => _set(
              () => _shared = _sharesAll
                  ? {_current}
                  : {for (final page in _pages) page.id},
            ),
            Text(
              count == 1
                  ? tr('1 page shared')
                  : tr('{0} pages shared', [count]),
              style: type.bodySmallMuted,
            ),
          ),
        for (final page in _pages)
          line(
            page.id == _current ? tr('{0} (current)', [page.name]) : page.name,
            _shared.contains(page.id),
            () => _toggle(page.id),
          ),
      ],
    );
  }
}
