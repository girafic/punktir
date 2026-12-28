import 'dart:async';

import 'package:flutter/widgets.dart';

import '../l10n/l10n.dart';
import '../online/dashboard.dart';
import '../online/dashboard_desk.dart';
import '../online/imports.dart';
import 'controls.dart';
import 'dialogs.dart';
import 'theme.dart';

/// Imports files into a project, after `ui/dashboard/import.cljs` in Penpot:
/// looks at them first, then uploads one after the other. If a library is not
/// clear, it asks which one is meant.
Future<void> showImportDialog(
  BuildContext context, {
  required DashboardDesk desk,
  required DashProject project,
  required List<ImportPackage> packages,
}) => showPpPopover<void>(
  context,
  barrier: const Color(0x99000000),
  builder: (context) =>
      _ImportDialog(desk: desk, project: project, packages: packages),
);

enum _Stage { check, ready, running, done, libraries, summary }

class _ImportDialog extends StatefulWidget {
  const _ImportDialog({
    required this.desk,
    required this.project,
    required this.packages,
  });

  final DashboardDesk desk;
  final DashProject project;
  final List<ImportPackage> packages;

  @override
  State<_ImportDialog> createState() => _ImportDialogState();
}

class _ImportDialogState extends State<_ImportDialog> {
  _Stage _stage = _Stage.check;
  late final List<ImportPackage> _packages = [...widget.packages];

  /// Those that are on the server.
  final Set<ImportPackage> _done = {};
  final List<ImportedFile> _files = [];

  /// Library chosen for each missing one, by file.
  final Map<String, Map<String, String>> _chosen = {};
  int _page = 0;

  List<ImportedFile> get _open => [
    for (final file in _files)
      if (file.missing.isNotEmpty) file,
  ];

  int _count(Iterable<ImportPackage> packages) =>
      packages.fold(0, (sum, package) => sum + package.files.length);

  @override
  void initState() {
    super.initState();
    unawaited(_check());
  }

  Future<void> _check() async {
    for (final package in _packages) {
      // The list appears before a large one is unpacked.
      await Future<void>.delayed(Duration.zero);
      if (!mounted) return;
      setState(package.check);
    }
    setState(() => _stage = _Stage.ready);
  }

  Future<void> _run() async {
    setState(() => _stage = _Stage.running);
    for (final package in _packages.where((package) => package.isFine)) {
      final files = await widget.desk.import(widget.project, package);
      if (!mounted) return;
      setState(() {
        if (package.isFine) _done.add(package);
        _files.addAll(files);
      });
    }
    for (final file in _open) {
      // The same library gets the same answer in every file at first.
      _chosen[file.id] = {
        for (final library in file.missing)
          if (library.candidates.firstOrNull case final first?)
            library.id: first.id,
      };
    }
    setState(
      () => _stage = _open.isEmpty || _packages.any((p) => !p.isFine)
          ? _Stage.done
          : _Stage.libraries,
    );
  }

  Future<void> _link() async {
    Navigator.of(context).pop();
    await widget.desk.linkImported([
      for (final MapEntry(key: file, value: libraries) in _chosen.entries)
        for (final library in libraries.values)
          (fileId: file, libraryId: library),
    ]);
  }

  void _close() => Navigator.of(context).pop();

  void _turn(int by) => setState(() {
    final next = _page + by;
    if (next < 0) return;
    if (next < _open.length) {
      _page = next;
      _stage = _Stage.libraries;
    } else {
      _stage = _Stage.summary;
    }
  });

  @override
  Widget build(BuildContext context) => PpDialog(
    title: tr('Import file'),
    width: 720,
    actions: _actions(),
    child: switch (_stage) {
      _Stage.check || _Stage.ready || _Stage.running => _column([
        _phase(context),
        Flexible(child: _list(context)),
      ]),
      _Stage.done => _scrolling(_outcome(context)),
      _Stage.libraries => _scrolling(_libraries(context, _open[_page])),
      _Stage.summary => _scrolling(_summary(context)),
    },
  );

  static Widget _column(List<Widget> children) => Column(
    mainAxisSize: MainAxisSize.min,
    crossAxisAlignment: CrossAxisAlignment.stretch,
    spacing: Sp.l,
    children: children,
  );

  /// Many files do not fit into the window.
  static Widget _scrolling(List<Widget> children) =>
      SingleChildScrollView(child: _column(children));

  List<Widget> _actions() => switch (_stage) {
    _Stage.check || _Stage.ready => [
      PpButton(label: tr('Cancel'), onTap: _close),
      PpButton(
        label: tr('Continue'),
        primary: true,
        onTap: _stage == _Stage.ready && _packages.any((p) => p.isFine)
            ? () => unawaited(_run())
            : null,
      ),
    ],
    _Stage.running => const [],
    _Stage.done => [
      PpButton(
        label: tr('Accept'),
        primary: true,
        onTap: _open.isEmpty
            ? _close
            : () => setState(() => _stage = _Stage.libraries),
      ),
    ],
    _Stage.libraries => [
      if (_page > 0) PpButton(label: tr('Previous'), onTap: () => _turn(-1)),
      PpButton(
        label: tr('Skip'),
        onTap: () {
          _chosen[_open[_page].id] = {};
          _turn(1);
        },
      ),
      PpButton(
        label: _page == _open.length - 1
            ? tr('Connect selected libraries')
            : tr('Next file'),
        primary: true,
        onTap: () => _turn(1),
      ),
    ],
    _Stage.summary => [
      PpButton(
        label: tr('Back'),
        onTap: () => setState(() => _stage = _Stage.libraries),
      ),
      PpButton(
        label: tr('Confirm library links'),
        primary: true,
        onTap: () => unawaited(_link()),
      ),
    ],
  };

  /// What is happening right now.
  Widget _phase(BuildContext context) {
    final PpTheme(:colors, :type) = PpTheme.of(context);
    final fine = _packages.where((package) => package.isFine);
    final total = _count(fine);
    final done = _count(_done);
    final (title, text) = switch (_stage) {
      _Stage.check => (
        tr('Checking your files...'),
        tr('Making sure each file can be imported. This only takes a moment.'),
      ),
      _Stage.ready when fine.isEmpty => (
        tr('The following files have errors:'),
        tr('Files with errors will not be uploaded.'),
      ),
      _Stage.ready => (
        tr('Files ready'),
        tr('Your files can be imported. Continue to upload them.'),
      ),
      _ => (
        '${total == 1 ? tr('Importing 1 file') : tr('Importing {0} files', [total])}'
            ' · ${done == 1 ? tr('1 done') : tr('{0} done', [done])}',
        tr('Rebuilding pages, components and assets in your project.'),
      ),
    };
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      spacing: Sp.xs,
      children: [
        Text(
          title.toUpperCase(),
          semanticsLabel: title,
          style: type.bodyLarge,
        ),
        Text(
          text,
          style: type.bodyMedium.copyWith(color: colors.foregroundSecondary),
        ),
        if (_stage == _Stage.check || _stage == _Stage.running)
          const Padding(
            padding: EdgeInsets.only(top: Sp.xs),
            child: _ProgressBar(),
          ),
      ],
    );
  }

  Widget _list(BuildContext context) => ConstrainedBox(
    constraints: const BoxConstraints(maxHeight: 400),
    child: SingleChildScrollView(
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        spacing: Sp.l,
        children: [
          for (final package in _packages)
            for (final (index, file) in package.files.indexed)
              _entry(context, package, file, isFirst: index == 0),
          for (final package in _packages)
            if (package.files.isEmpty)
              _entry(
                context,
                package,
                (name: package.name, isShared: false),
                isFirst: true,
              ),
        ],
      ),
    ),
  );

  Widget _entry(
    BuildContext context,
    ImportPackage package,
    ({String name, bool isShared}) file, {
    required bool isFirst,
  }) {
    final PpTheme(:colors, :type) = PpTheme.of(context);
    return Row(
      spacing: Sp.m,
      children: [
        Container(
          width: 40,
          height: 40,
          alignment: Alignment.center,
          decoration: BoxDecoration(
            color: colors.backgroundTertiary,
            borderRadius: BorderRadius.circular(8),
          ),
          child: const PpIcon('document'),
        ),
        Expanded(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            spacing: Sp.xxs,
            children: [
              Row(
                spacing: Sp.m,
                children: [
                  Flexible(
                    child: Text(
                      file.name,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: type.bodyMedium,
                    ),
                  ),
                  if (file.isShared) const PpIcon('library'),
                ],
              ),
              Text(
                package.problem ?? _sizeOf(package.bytes.length),
                style: type.bodySmall.copyWith(
                  color: package.isFine
                      ? colors.foregroundSecondary
                      : colors.accentError,
                ),
              ),
            ],
          ),
        ),
        if (_done.contains(package))
          PpIcon('tick', color: colors.accentSuccess)
        else if (isFirst && _stage == _Stage.ready && _packages.length > 1)
          PpIconButton(
            icon: 'delete',
            label: tr('Delete “{0}”', [package.name]),
            onTap: () => setState(() => _packages.remove(package)),
          ),
      ],
    );
  }

  static String _sizeOf(int bytes) => bytes < 1000000
      ? '${(bytes / 1000).ceil()} KB'
      : '${(bytes / 1000000).toStringAsFixed(1)} MB';

  List<Widget> _outcome(BuildContext context) {
    final PpTheme(:colors, :type) = PpTheme.of(context);
    final muted = type.bodyMedium.copyWith(color: colors.foregroundSecondary);
    final done = _count(_done);
    final linked = _files.fold(0, (sum, file) => sum + file.linked.length);
    final broken = [
      for (final package in _packages)
        if (!package.isFine) package,
    ];
    return [
      if (done > 0)
        PpNote(
          done == 1
              ? tr('1 file has been imported successfully.')
              : tr('{0} files have been imported successfully.', [done]),
          kind: PpNoteKind.success,
        ),
      if (linked > 0)
        PpNote(
          linked == 1
              ? tr('1 library was automatically linked by name.')
              : tr(
                  '{0} libraries were automatically linked by name.',
                  [linked],
                ),
          kind: PpNoteKind.info,
        ),
      if (broken.isNotEmpty) ...[
        PpNote(
          tr('Not all files have been imported'),
          kind: PpNoteKind.error,
        ),
        Text(tr('The following files have errors:'), style: muted),
        for (final package in broken)
          Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            spacing: Sp.xs,
            children: [
              Text(package.name, style: type.bodyMedium),
              Text(package.problem!, style: muted),
            ],
          ),
      ],
    ];
  }

  List<Widget> _libraries(BuildContext context, ImportedFile file) {
    final PpTheme(:colors, :type) = PpTheme.of(context);
    final chosen = _chosen[file.id] ??= {};
    return [
      Row(
        spacing: Sp.s,
        children: [
          const PpIcon('document'),
          Expanded(child: Text(file.name, style: type.bodyLarge)),
        ],
      ),
      Text(
        tr(
          "Some libraries couldn't be linked automatically. Select the correct "
          'library for each:',
        ),
        style: type.bodyLarge.copyWith(color: colors.foregroundSecondary),
      ),
      for (final library in file.missing)
        Row(
          spacing: Sp.l,
          children: [
            Expanded(
              child: PpCheck(
                label: library.name,
                value: chosen.containsKey(library.id),
                onChanged: (on) => setState(
                  () => switch (library.candidates.firstOrNull) {
                    final first? when on => chosen[library.id] = first.id,
                    _ => chosen.remove(library.id),
                  },
                ),
              ),
            ),
            const PpIcon('row'),
            Expanded(
              child: PpSelect(
                label: tr('connect to'),
                enabled: chosen.containsKey(library.id),
                value: _labelOf(library, chosen[library.id]),
                selected: chosen[library.id],
                options: () => [
                  for (final (:id, :label) in library.candidates)
                    PpOption(id, label),
                ],
                onSelected: (option) =>
                    setState(() => chosen[library.id] = option.id),
              ),
            ),
          ],
        ),
    ];
  }

  static String _labelOf(MissingLibrary library, String? id) =>
      library.candidates
          .where((candidate) => candidate.id == id)
          .firstOrNull
          ?.label ??
      tr('No library selected');

  List<Widget> _summary(BuildContext context) {
    final PpTheme(:colors, :type) = PpTheme.of(context);
    final muted = type.bodyMedium.copyWith(color: colors.foregroundSecondary);
    return [
      Text(
        tr('Review the library links before confirming:'),
        style: type.bodyLarge.copyWith(color: colors.foregroundSecondary),
      ),
      for (final file in _files) ...[
        Row(
          spacing: Sp.s,
          children: [
            const PpIcon.small('document'),
            Expanded(child: Text(file.name, style: type.bodyMedium)),
          ],
        ),
        for (final name in file.linked)
          Row(
            spacing: Sp.l,
            children: [
              Expanded(child: Text(name, style: muted)),
              PpIcon.small('tick', color: colors.accentSuccess),
              Expanded(child: Text(tr('auto-linked'), style: muted)),
            ],
          ),
        for (final library in file.missing)
          Row(
            spacing: Sp.l,
            children: [
              Expanded(child: Text(library.name, style: muted)),
              const PpIcon.small('row'),
              Expanded(
                child: Text(
                  _labelOf(library, _chosen[file.id]?[library.id]),
                  style: type.bodyMedium,
                ),
              ),
            ],
          ),
      ],
    ];
  }
}

/// Bar without an end in sight, how long the server takes is not known.
class _ProgressBar extends StatefulWidget {
  const _ProgressBar();

  @override
  State<_ProgressBar> createState() => _ProgressBarState();
}

class _ProgressBarState extends State<_ProgressBar>
    with SingleTickerProviderStateMixin {
  late final AnimationController _motion = AnimationController(
    vsync: this,
    duration: const Duration(milliseconds: 1200),
  )..repeat();

  @override
  void dispose() {
    _motion.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final colors = PpTheme.of(context).colors;
    return ClipRRect(
      borderRadius: BorderRadius.circular(8),
      child: Container(
        height: 4,
        color: colors.backgroundTertiary,
        child: AnimatedBuilder(
          animation: _motion,
          builder: (context, child) => FractionalTranslation(
            translation: Offset(
              3.5 * Curves.easeInOut.transform(_motion.value) - 1,
              0,
            ),
            child: child,
          ),
          child: FractionallySizedBox(
            widthFactor: 0.4,
            alignment: Alignment.centerLeft,
            child: ColoredBox(color: colors.accentPrimary),
          ),
        ),
      ),
    );
  }
}
