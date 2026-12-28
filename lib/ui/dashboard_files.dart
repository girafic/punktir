import 'dart:async';
import 'dart:math' as math;
import 'dart:typed_data';

import 'package:flutter/gestures.dart';
import 'package:flutter/widgets.dart';

import '../l10n/l10n.dart';
import '../model/css_color.dart';
import '../online/dashboard.dart';
import '../online/dashboard_desk.dart';
import '../platform/held_keys.dart';
import 'canvas_menu.dart';
import 'controls.dart';
import 'dashboard_menus.dart';
import 'dialogs.dart';
import 'theme.dart';
import 'workspace_header.dart';

/// What is on its way when dragging a file. If it is selected, the rest of the
/// selection comes along.
class DashDrag {
  const DashDrag(this.file);

  final DashFile file;
}

/// How many tiles fit next to each other and how wide their pictures are,
/// `use-dynamic-grid-item-width` in Penpot.
class TileFit {
  const TileFit._(this.perRow, this.width);

  factory TileFit.of(double available, {double? item}) {
    final size = item ?? (available >= 1030 ? 280 : 230);
    final perRow = (available / size).floor().clamp(1, 10);
    final width =
        ((available - 32 - (perRow - 1) * Sp.xxl) / perRow - Sp.m).floor();
    return TileFit._(perRow, math.max(100, width - width % 2).toDouble());
  }

  final int perRow;
  final double width;

  double get height => (width * 2 / 3).ceilToDouble();
}

/// Since when or until when, with a capital first letter as in Penpot.
String dashTime(DashFile file) {
  if (file.deletedFrom case final end?) {
    final left = end.difference(DateTime.now());
    final days = left.inDays;
    return tr('Gone {0}', [
      days >= 1
          ? L10n.until('day', days)
          : L10n.until('hour', math.max(1, left.inHours)),
    ]);
  }
  final time = file.modified;
  if (time == null) return '';
  final ago = L10n.ago(time);
  return ago[0].toUpperCase() + ago.substring(1);
}

/// Single file as a tile, as a row or as a card of a library.
class DashTile extends StatefulWidget {
  const DashTile({
    super.key,
    required this.desk,
    required this.menus,
    required this.file,
    required this.fit,
    this.isRow = false,
    this.isLibrary = false,
  });

  /// As high as in Penpot.
  static const double libraryHeight = 612;

  final DashboardDesk desk;
  final DashboardMenus menus;
  final DashFile file;
  final TileFit fit;
  final bool isRow;

  /// Shows what the library contains instead of a picture.
  final bool isLibrary;

  @override
  State<DashTile> createState() => _DashTileState();
}

class _DashTileState extends State<DashTile> {
  DateTime? _tapped;

  DashboardDesk get _desk => widget.desk;
  DashFile get _file => widget.file;
  bool get _isTrash => _desk.section == DashSection.deleted;
  bool get _isSelected => _desk.selection.contains(_file.id);

  void _onTap() {
    final actions = widget.menus.actions;
    if (isTouchDevice && !_isTrash) return actions.open(_file);
    if (opensTab) {
      if (!_isTrash) actions.openInTab(_file);
      return;
    }
    final now = DateTime.now();
    final last = _tapped;
    _tapped = now;
    // A GestureDetector with onDoubleTap would hold back every single click.
    if (last != null && now.difference(last) < kDoubleTapTimeout) {
      _tapped = null;
      if (!_isTrash) actions.open(_file);
      return;
    }
    _desk.select(_file, toggle: HeldKeys.instance.isShiftPressed);
  }

  /// The menu applies to the selection if the file is part of it.
  void _openMenu(Offset at) {
    if (!_isSelected) _desk.select(_file);
    unawaited(
      showPpMenu(
        context,
        at,
        widget.menus.forFiles(context, _desk.withSelection(_file)),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final tile = Semantics(
      button: true,
      selected: _isSelected,
      child: Hover(
        builder: (context, hovered) => GestureDetector(
          behavior: HitTestBehavior.opaque,
          onTap: _onTap,
          onSecondaryTapUp: (details) => _openMenu(details.globalPosition),
          child: widget.isRow
              ? _row(context, hovered)
              : _card(context, hovered),
        ),
      ),
    );
    if (!_desk.canEdit ||
        _isTrash ||
        widget.isLibrary ||
        _desk.section == DashSection.search ||
        isTouchDevice) {
      return tile;
    }
    return Draggable<DashDrag>(
      data: DashDrag(_file),
      onDragStarted: () {
        if (!_isSelected) _desk.select(_file);
      },
      dragAnchorStrategy: pointerDragAnchorStrategy,
      feedback: PpTheme(
        colors: PpTheme.of(context).colors,
        child: _Dragged(
          desk: _desk,
          file: _file,
          count: _desk.withSelection(_file).length,
        ),
      ),
      child: tile,
    );
  }

  Widget _menuButton() => Builder(
    builder: (anchor) => PpIconButton(
      icon: 'menu',
      label: tr('Options for “{0}”', [_file.name]),
      onTap: () {
        final button = anchor.findRenderObject()! as RenderBox;
        _openMenu(
          button.localToGlobal(Offset(0, button.size.height + Sp.xs)),
        );
      },
    ),
  );

  Widget _name(TextStyle style) => _desk.editing == _file.id
      ? PpTextField(
          value: _file.name,
          autofocus: true,
          onSubmitted: (text) =>
              unawaited(_desk.renameFile(_file, text.trim())),
          onDone: () => _desk.editing = null,
        )
      : Text(
          _file.name,
          maxLines: 1,
          overflow: TextOverflow.ellipsis,
          style: style,
        );

  Widget _row(BuildContext context, bool hovered) {
    final PpTheme(:colors, :type) = PpTheme.of(context);
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: Sp.m, vertical: Sp.s),
      decoration: BoxDecoration(
        color: hovered || _isSelected ? colors.backgroundTertiary : null,
        borderRadius: BorderRadius.circular(8),
        border: Border.all(
          color: _isSelected
              ? colors.accentTertiary
              : colors.backgroundQuaternary,
          width: _isSelected ? 2 : 1,
        ),
      ),
      child: Row(
        spacing: Sp.m,
        children: [
          Expanded(
            child: Row(
              spacing: Sp.m,
              children: [
                Flexible(child: _name(type.bodySmall.copyWith(fontSize: 14))),
                if (_file.isShared && !widget.isLibrary)
                  const _LibraryBadge(size: 24),
              ],
            ),
          ),
          Text(dashTime(_file), style: type.bodySmallMuted),
          _menuButton(),
        ],
      ),
    );
  }

  Widget _card(BuildContext context, bool hovered) {
    final PpTheme(:colors, :type) = PpTheme.of(context);
    final fit = widget.fit;
    return Container(
      width: fit.width + Sp.m,
      height: widget.isLibrary ? DashTile.libraryHeight : null,
      padding: const EdgeInsets.fromLTRB(6, 6, 6, 0),
      decoration: BoxDecoration(
        color: hovered ? colors.backgroundTertiary : null,
        borderRadius: BorderRadius.circular(8),
      ),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          if (widget.isLibrary)
            Expanded(child: _framed(
                colors,
                _LibraryContent(desk: _desk, file: _file),
              ))
          else
            SizedBox(
              height: fit.height,
              child: _framed(
                colors,
                Stack(
                  fit: StackFit.expand,
                  children: [
                    DashThumbnail(desk: _desk, file: _file),
                    if (_file.isShared)
                      const Positioned(
                        top: Sp.m,
                        right: Sp.m,
                        child: _LibraryBadge(size: 32),
                      ),
                  ],
                ),
              ),
            ),
          Padding(
            padding: const EdgeInsets.only(left: Sp.s, top: Sp.s, bottom: Sp.s),
            child: Row(
              children: [
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      _name(type.bodyLarge),
                      Text(
                        dashTime(_file),
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: type.bodySmallMuted,
                      ),
                    ],
                  ),
                ),
                Opacity(
                  opacity: hovered || _isSelected || isTouchDevice ? 1 : 0,
                  child: _menuButton(),
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }

  /// For a selected one, the border goes around the picture.
  Widget _framed(PpColors colors, Widget child) => Container(
    foregroundDecoration: _isSelected
        ? BoxDecoration(
            borderRadius: BorderRadius.circular(8),
            border: Border.all(
              color: colors.accentTertiary,
              width: 4,
              strokeAlign: BorderSide.strokeAlignOutside,
            ),
          )
        : null,
    child: ClipRRect(
      borderRadius: BorderRadius.circular(8),
      child: Opacity(opacity: _isTrash ? 0.5 : 1, child: child),
    ),
  );
}

/// Thumbnail of a file. What the server does not have is drawn by the editor.
class DashThumbnail extends StatefulWidget {
  const DashThumbnail({super.key, required this.desk, required this.file});

  final DashboardDesk desk;
  final DashFile file;

  @override
  State<DashThumbnail> createState() => _DashThumbnailState();
}

class _DashThumbnailState extends State<DashThumbnail> {
  late Future<Uint8List?> _image = widget.desk.thumbnailOf(widget.file);

  @override
  void didUpdateWidget(DashThumbnail old) {
    super.didUpdateWidget(old);
    if (old.file.id != widget.file.id ||
        old.file.thumbnailId != widget.file.thumbnailId ||
        old.file.revision != widget.file.revision) {
      _image = widget.desk.thumbnailOf(widget.file);
    }
  }

  @override
  Widget build(BuildContext context) {
    final colors = PpTheme.of(context).colors;
    return ColoredBox(
      color: colors.backgroundTertiary,
      child: FutureBuilder<Uint8List?>(
        future: _image,
        builder: (context, snapshot) {
          final bytes = snapshot.data;
          final icon = Center(
            child: PpIcon('document', color: colors.foregroundSecondary),
          );
          if (bytes == null) {
            return snapshot.connectionState == ConnectionState.done
                ? icon
                : const SizedBox.expand();
          }
          return Image.memory(
            bytes,
            fit: BoxFit.contain,
            alignment: Alignment.topCenter,
            gaplessPlayback: true,
            errorBuilder: (_, _, _) => icon,
          );
        },
      ),
    );
  }
}

class _LibraryBadge extends StatelessWidget {
  const _LibraryBadge({required this.size});

  final double size;

  @override
  Widget build(BuildContext context) {
    final colors = PpTheme.of(context).colors;
    return Semantics(
      label: tr('Shared library'),
      child: Container(
        width: size,
        height: size,
        decoration: BoxDecoration(
          color: colors.accentPrimary,
          borderRadius: BorderRadius.circular(6),
        ),
        child: Center(
          child: PpIcon('library', color: colors.backgroundSecondary),
        ),
      ),
    );
  }
}

/// Hangs on the pointer while dragging.
class _Dragged extends StatelessWidget {
  const _Dragged({
    required this.desk,
    required this.file,
    required this.count,
  });

  final DashboardDesk desk;
  final DashFile file;
  final int count;

  @override
  Widget build(BuildContext context) {
    final PpTheme(:colors, :type) = PpTheme.of(context);
    return Container(
      width: 168,
      height: 112,
      decoration: BoxDecoration(
        borderRadius: BorderRadius.circular(4),
        border: Border.all(color: colors.accentPrimary, width: 4),
      ),
      child: Stack(
        fit: StackFit.expand,
        children: [
          DashThumbnail(desk: desk, file: file),
          Positioned(
            left: Sp.xs,
            top: Sp.xs,
            child: Container(
              width: 32,
              height: 32,
              decoration: BoxDecoration(
                shape: BoxShape.circle,
                color: colors.accentTertiary,
              ),
              child: Center(
                child: Text(
                  '$count',
                  style: type.bodyLarge.copyWith(
                    color: colors.backgroundSecondary,
                  ),
                ),
              ),
            ),
          ),
        ],
      ),
    );
  }
}

/// Components, colors and typographies of a library in extracts,
/// `grid-item-library*`.
class _LibraryContent extends StatelessWidget {
  const _LibraryContent({required this.desk, required this.file});

  final DashboardDesk desk;
  final DashFile file;

  @override
  Widget build(BuildContext context) {
    final PpTheme(:colors, :type) = PpTheme.of(context);
    final summary = file.summary;
    Widget line(Widget lead, String name, [String detail = '']) => Padding(
      padding: const EdgeInsets.only(top: Sp.xs),
      child: Row(
        spacing: Sp.s,
        children: [
          SizedBox.square(dimension: 24, child: Center(child: lead)),
          Expanded(
            child: Text.rich(
              TextSpan(
                text: name,
                children: [
                  if (detail.isNotEmpty)
                    TextSpan(text: '  $detail', style: type.bodySmallMuted),
                ],
              ),
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: type.bodySmall,
            ),
          ),
        ],
      ),
    );
    final all = [
      (
        tr('Components'),
        summary?.components ?? 0,
        [
          if (summary != null)
            for (final (:id, :name) in summary.componentSamples)
              line(_ComponentPicture(desk: desk, file: file, id: id), name),
        ],
      ),
      (
        tr('Colors'),
        summary?.colors ?? 0,
        [
          if (summary != null)
            for (final (:name, :color, :opacity) in summary.colorSamples)
              line(
                DecoratedBox(
                  decoration: BoxDecoration(
                    color: readCssColor(color)?.withValues(alpha: opacity),
                    borderRadius: BorderRadius.circular(4),
                  ),
                  child: const SizedBox.square(dimension: 20),
                ),
                name.isEmpty ? color.toUpperCase() : name,
                name.isEmpty ? '' : color.toUpperCase(),
              ),
        ],
      ),
      (
        tr('Typographies'),
        summary?.typographies ?? 0,
        [
          if (summary != null)
            for (final name in summary.typographyNames)
              line(Text(tr('Ag'), style: type.titleSmall), name),
        ],
      ),
    ];
    // An empty library shows all three with a zero.
    final isEmpty = all.every((section) => section.$2 == 0);
    final shown = [
      for (final section in all)
        if (isEmpty || section.$2 > 0) section,
    ];
    return ColoredBox(
      color: colors.backgroundTertiary,
      child: SingleChildScrollView(
        physics: const NeverScrollableScrollPhysics(),
        padding: const EdgeInsets.all(32),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            for (final (index, (title, count, lines)) in shown.indexed) ...[
              if (index > 0) const SizedBox(height: Sp.l),
              PpHeadline('$title ($count)'),
              ...lines,
              if (count > lines.length)
                Padding(
                  padding: const EdgeInsets.only(top: Sp.xs, left: Sp.xxs),
                  child: Text('(...)', style: type.bodySmall),
                ),
            ],
          ],
        ),
      ),
    );
  }
}

class _ComponentPicture extends StatefulWidget {
  const _ComponentPicture({
    required this.desk,
    required this.file,
    required this.id,
  });

  final DashboardDesk desk;
  final DashFile file;
  final String id;

  @override
  State<_ComponentPicture> createState() => _ComponentPictureState();
}

class _ComponentPictureState extends State<_ComponentPicture> {
  late Future<Uint8List?> _image = _load();

  Future<Uint8List?> _load() =>
      widget.desk.componentPicture(widget.file, widget.id);

  @override
  void didUpdateWidget(_ComponentPicture old) {
    super.didUpdateWidget(old);
    if (old.id != widget.id || old.file.revision != widget.file.revision) {
      _image = _load();
    }
  }

  @override
  Widget build(BuildContext context) => Container(
    width: 24,
    height: 24,
    padding: const EdgeInsets.all(2),
    decoration: BoxDecoration(
      color: PpTheme.of(context).colors.canvas,
      borderRadius: BorderRadius.circular(4),
    ),
    child: FutureBuilder<Uint8List?>(
      future: _image,
      builder: (context, snapshot) => switch (snapshot.data) {
        final bytes? => Image.memory(
          bytes,
          gaplessPlayback: true,
          filterQuality: FilterQuality.medium,
        ),
        null => const Center(child: PpIcon('component')),
      },
    ),
  );
}

/// Button that opens [menu] below it.
class DashMenuButton extends StatelessWidget {
  const DashMenuButton({super.key, required this.label, required this.menu});

  final String label;
  final List<MenuEntry> Function() menu;

  @override
  Widget build(BuildContext context) => Builder(
    builder: (anchor) => PpIconButton(
      icon: 'menu',
      label: label,
      onTap: () => openMenuBelow(anchor, menu()),
    ),
  );
}
