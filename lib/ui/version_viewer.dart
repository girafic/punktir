import 'dart:async';

import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';

import '../editor/editor_controller.dart';
import '../editor/layer_search.dart';
import '../l10n/l10n.dart';
import '../model/document.dart';
import '../online/comment_desk.dart';
import '../online/penpot_client.dart';
import '../online/version_desk.dart';
import '../online/versions.dart';
import '../render/canvas_renderer.dart';
import '../render/dart_ui_renderer.dart';
import 'canvas_scrollbars.dart';
import 'controls.dart';
import 'layers_panel.dart';
import 'rulers.dart';
import 'theme.dart';
import 'versions_panel.dart';
import 'viewport.dart';

/// Shows a version of the file without changing anything, `enter-preview` in
/// Penpot. Pages, layers and canvas are those of the version, the list stays on
/// the right.
class VersionViewer extends StatefulWidget {
  const VersionViewer({
    super.key,
    required this.desk,
    required this.people,
    required this.version,
    required this.origin,
    required this.pageId,
    required this.showRulers,
    required this.onOpened,
    required this.onRestore,
    required this.onClose,
  });

  final VersionDesk desk;
  final CommentDesk people;
  final FileVersion version;

  /// Is above the name of the file.
  final String origin;

  /// Page that is open in the editor.
  final String? pageId;
  final bool showRulers;

  /// The content is there, for example to load missing fonts.
  final ValueChanged<PenpotDocument> onOpened;
  final ValueChanged<FileVersion> onRestore;
  final VoidCallback onClose;

  @override
  State<VersionViewer> createState() => _VersionViewerState();
}

class _VersionViewerState extends State<VersionViewer> {
  final EditorController _controller = EditorController(isReadOnly: true);
  final CanvasRenderer _renderer = DartUiRenderer(measures: true);
  final FocusNode _focus = FocusNode(debugLabel: 'Version');
  final FocusNode _canvasFocus = FocusNode(debugLabel: 'Canvas of the version');
  final GlobalKey<EditorViewportState> _viewport = GlobalKey();
  late final LayerSearch _search = LayerSearch(
    _controller,
    onReveal: () => _viewport.currentState?.showSelection(),
  );

  late FileVersion _version = widget.version;
  String? _problem;

  @override
  void initState() {
    super.initState();
    unawaited(_load(widget.version));
  }

  @override
  void dispose() {
    _search.dispose();
    _controller.dispose();
    _renderer.dispose();
    _focus.dispose();
    _canvasFocus.dispose();
    super.dispose();
  }

  Future<void> _load(FileVersion version) async {
    final pageId = _controller.page?.id ?? widget.pageId;
    setState(() {
      _version = version;
      _problem = null;
    });
    try {
      final document = await widget.desk.open(version);
      // Another one can be chosen by now.
      if (!mounted || !identical(version, _version)) return;
      _renderer.attach(document);
      _controller.open(document);
      final index = document.pages.indexWhere((page) => page.id == pageId);
      if (index > 0) _controller.selectPage(index);
      widget.onOpened(document);
      setState(() {});
    } on PenpotServerException catch (error) {
      if (mounted && identical(version, _version)) {
        setState(() => _problem = error.message);
      }
    }
  }

  KeyEventResult _onKey(FocusNode node, KeyEvent event) {
    if (event is KeyUpEvent) return KeyEventResult.ignored;
    final viewport = _viewport.currentState;
    final isShifted = HardwareKeyboard.instance.isShiftPressed;
    if (event.logicalKey == LogicalKeyboardKey.escape) {
      if (_controller.selection.isEmpty) {
        widget.onClose();
      } else {
        _controller.select(const []);
      }
    } else if (isShifted && event.physicalKey == PhysicalKeyboardKey.digit0) {
      viewport?.zoomTo(1);
    } else if (isShifted && event.physicalKey == PhysicalKeyboardKey.digit1) {
      viewport?.zoomToFit();
    } else if (isShifted && event.physicalKey == PhysicalKeyboardKey.digit2) {
      viewport?.zoomToSelection();
    } else if (event.character == '+') {
      viewport?.zoomBy(1.3);
    } else if (event.character == '-') {
      viewport?.zoomBy(1 / 1.3);
    } else {
      return KeyEventResult.ignored;
    }
    return KeyEventResult.handled;
  }

  @override
  Widget build(BuildContext context) {
    final colors = PpTheme.of(context).colors;
    return Focus(
      focusNode: _focus,
      autofocus: true,
      onKeyEvent: _onKey,
      child: ColoredBox(
        color: colors.backgroundPrimary,
        child: SafeArea(
          child: ListenableBuilder(
            listenable: _controller,
            builder: (context, _) {
              // In narrow windows, the canvas keeps the room.
              final isWide = MediaQuery.sizeOf(context).width >= 900;
              return Row(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  if (isWide) SizedBox(width: kPanelWidth, child: _left()),
                  Expanded(child: _canvas(context)),
                  if (isWide) SizedBox(width: kPanelWidth, child: _right()),
                ],
              );
            },
          ),
        ),
      ),
    );
  }

  Widget _left() {
    final type = PpTheme.of(context).type;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Container(
          height: kHeaderHeight,
          padding: const EdgeInsets.fromLTRB(Sp.l, Sp.m, Sp.m, Sp.s),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            mainAxisAlignment: MainAxisAlignment.center,
            children: [
              PpHeadline(widget.origin),
              Text(
                _controller.document?.name ?? '',
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: type.titleSmall,
              ),
            ],
          ),
        ),
        PpTabs<bool>(
          tabs: [(true, tr('Layers'))],
          value: true,
          onChanged: (_) {},
        ),
        if (_controller.document != null)
          Expanded(
            child: LayersTab(
              controller: _controller,
              search: _search,
              onNotice: (_) {},
            ),
          ),
      ],
    );
  }

  Widget _right() => Column(
    crossAxisAlignment: CrossAxisAlignment.stretch,
    children: [
      const SizedBox(height: kHeaderHeight),
      PpTabs<bool>(
        tabs: [(true, tr('History'))],
        value: true,
        onChanged: (_) {},
        trailing: PpIconButton(
          icon: 'close',
          label: tr('Close preview'),
          onTap: widget.onClose,
        ),
      ),
      Expanded(
        child: VersionsPanel(
          desk: widget.desk,
          people: widget.people,
          shownId: _version.id,
          onPreview: _load,
          onRestore: widget.onRestore,
        ),
      ),
    ],
  );

  Widget _canvas(BuildContext context) {
    final PpTheme(:colors, :type) = PpTheme.of(context);
    return ColoredBox(
      color: colors.backgroundSecondary,
      child: Stack(
        fit: StackFit.expand,
        children: [
          if (_controller.document == null)
            Center(
              child: Text(
                _problem ?? tr('Loading version…'),
                textAlign: TextAlign.center,
                style: type.bodySmallMuted,
              ),
            )
          else ...[
            ClipRect(
              child: EditorViewport(
                key: _viewport,
                controller: _controller,
                renderer: _renderer,
                focusNode: _canvasFocus,
                onMenu: (_, {guide, grid}) {},
                onNotice: (_) {},
                onPlay: (_) {},
                onPress: () {},
                onComment: (_) {},
              ),
            ),
            CanvasScrollbars(controller: _controller),
            Rulers(controller: _controller, visible: widget.showRulers),
          ],
          Positioned(
            top: widget.showRulers ? 28 : Sp.s,
            left: Sp.l,
            right: Sp.l,
            child: Center(child: _banner(context)),
          ),
        ],
      ),
    );
  }

  Widget _banner(BuildContext context) {
    final PpTheme(:colors, :type) = PpTheme.of(context);
    return Container(
      constraints: const BoxConstraints(maxWidth: 640),
      padding: const EdgeInsets.all(Sp.m),
      decoration: BoxDecoration(
        color: colors.backgroundTertiary,
        borderRadius: BorderRadius.circular(8),
        border: Border.all(color: colors.accentDefault),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        spacing: Sp.s,
        children: [
          Flexible(
            child: Padding(
              padding: const EdgeInsets.only(right: Sp.s),
              child: Text(
                _controller.document != null && _problem != null
                    ? _problem!
                    : tr('Preview of the version: {0}', [_version.title]),
                style: type.bodySmall,
              ),
            ),
          ),
          PpButton(label: tr('Exit'), onTap: widget.onClose),
          PpButton(
            label: tr('Restore'),
            primary: true,
            onTap: () => widget.onRestore(_version),
          ),
        ],
      ),
    );
  }
}
