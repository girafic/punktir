import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/gestures.dart';
import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';

import '../editor/editor_controller.dart';
import '../editor/hit_test.dart';
import '../editor/prototype_player.dart';
import '../l10n/l10n.dart';
import '../model/document.dart';
import '../model/interaction.dart';
import '../model/shape.dart';
import '../online/comment_desk.dart';
import '../online/comments.dart';
import '../platform/desktop_window.dart';
import '../platform/held_keys.dart';
import '../render/camera.dart';
import '../render/canvas_renderer.dart';
import 'canvas_menu.dart';
import 'comments.dart';
import 'controls.dart';
import 'inspect_panel.dart';
import 'overlay_painter.dart';
import 'tabs.dart';
import 'theme.dart';
import 'tooltip.dart';
import 'viewer_boards.dart';
import 'viewer_inspect.dart';
import 'workspace_header.dart';

/// When the viewer shows what can be clicked.
enum _Hints {
  never("Don't show interactions"),
  always('Show interactions'),
  onClick('Show interactions on click');

  const _Hints(this._label);

  final String _label;
  String get label => tr(_label);
}

/// What the viewer needs for commenting.
typedef ViewerComments = ({
  CommentDesk desk,
  ValueChanged<bool> onHidesResolved,
});

/// Plays the prototype of the open page, Penpot's view mode.
///
/// - G and C switches to comments, G and I to the inspect tab, G and V back, G
///   and W closes the viewer
/// - Arrow keys, space and Enter go through the boards, Home starts from the
///   beginning
/// - Plus, minus and Shift+0, Shift+1 change the zoom, F switches between
///   fitting and filling, Shift+F fills the screen
/// - Escape closes the viewer
class PrototypeViewer extends StatefulWidget {
  const PrototypeViewer({
    super.key,
    required this.controller,
    required this.renderer,
    required this.boardId,
    required this.onUrl,
    required this.onExport,
    required this.onHome,
    required this.onClose,
    this.origin,
    this.onShare,
    this.comments,
    this.section = ViewSection.interactions,
  });

  /// Page and selection apply on the canvas afterwards too.
  final EditorController controller;
  final CanvasRenderer renderer;

  /// Board that it starts with.
  final String? boardId;

  /// An address that the prototype wants to open.
  final ValueChanged<String> onUrl;

  /// Outputs the selection of the inspect tab.
  final FutureOr<void> Function() onExport;

  /// Leads to the dashboard, [onClose] back to the file.
  final VoidCallback onHome;
  final VoidCallback onClose;

  /// Project that the file is in.
  final String? origin;

  /// What is open at first.
  final ViewSection section;

  /// Share links only exist for files on the server.
  final VoidCallback? onShare;

  /// The same goes for comments.
  final ViewerComments? comments;

  @override
  State<PrototypeViewer> createState() => _PrototypeViewerState();
}

class _PrototypeViewerState extends State<PrototypeViewer>
    with SingleTickerProviderStateMixin {
  EditorController get _controller => widget.controller;

  late PenpotPage _page = _controller.page!;
  late PrototypePlayer _player = _playerFor(widget.boardId);

  PrototypePlayer _playerFor(String? boardId) => PrototypePlayer(
    _page,
    boardId: boardId,
    onUrl: widget.onUrl,
    onScroll: _onScroll,
  )..addListener(_onPlayer);

  /// Pages of the file itself, without those of its libraries.
  List<PenpotPage> get _pages => [
    for (final page in _controller.document!.pages)
      if (page.fileId == _page.fileId) page,
  ];

  void _openPage(PenpotPage page) {
    if (page.id == _page.id) return;
    widget.comments?.desk.close();
    _controller.selectPage(
      _controller.document!.pages.indexWhere((other) => identical(other, page)),
    );
    _player.dispose();
    _layers.clear();
    _page = page;
    _player = _playerFor(flowsOf(page).firstOrNull?.board)
      ..isPaused = _section != ViewSection.interactions;
    _onScroll(keep: false);
    _onPlayer();
  }

  late final AnimationController _change = AnimationController(vsync: this)
    ..addStatusListener((status) {
      if (status == AnimationStatus.completed) _player.changed();
    });
  int _turn = 0;

  final ScrollController _vertical = ScrollController();
  final ScrollController _horizontal = ScrollController();
  final FocusNode _focus = FocusNode(debugLabel: 'Prototype');

  /// Fixed zoom, `null` follows the window. Penpot begins with 100 %.
  double? _zoom = 1;
  bool _fills = false;

  /// For the menu that shows the zoom and stays open.
  final ValueNotifier<int> _zoomTurn = ValueNotifier(0);
  _Hints _hints = _Hints.onClick;
  bool _flashing = false;
  Timer? _flash;

  final Map<String, ({PenpotPage scrolling, PenpotPage? fixed})> _layers = {};

  ({PenpotPage scrolling, PenpotPage? fixed}) _layersOf(Shape board) =>
      _layers[board.id] ??= scrollLayers(_page, board);

  // --- Areas ----------------------------------------------------------------

  late ViewSection _section = _offers(widget.section)
      ? widget.section
      : ViewSection.interactions;

  bool get _isCommenting => _section == ViewSection.comments;
  bool get _isInspecting => _section == ViewSection.inspect;

  bool _offers(ViewSection section) =>
      section != ViewSection.comments || widget.comments != null;

  void _show(ViewSection section) {
    if (section == _section || !_offers(section)) return;
    widget.comments?.desk.close();
    setState(() {
      _section = section;
      _showsBoards = false;
    });
    _player.isPaused = section != ViewSection.interactions;
    _inspectBoard();
    _focus.requestFocus();
  }

  // --- Boards ---------------------------------------------------------------

  /// The small pictures of the boards below the header.
  bool _showsBoards = false;
  bool _expandsBoards = false;

  void _hideBoards() => setState(() => _showsBoards = _expandsBoards = false);

  // --- Full screen ----------------------------------------------------------

  bool _isFull = false;

  /// In full screen, header and buttons are gone until one clicks beside the
  /// board.
  bool _showsBars = false;
  bool _wasFull = false;

  bool get _hidesBars => _isFull && !_showsBars && !_showsBoards;

  void _fill({required bool on}) {
    if (on == _isFull) return;
    if (on) _wasFull = DesktopWindow.isFull.value;
    setState(() {
      _isFull = on;
      _showsBars = false;
    });
    TabScope.tabOf(context)?.isFull = on;
    if (!DesktopWindow.isSupported) {
      unawaited(
        SystemChrome.setEnabledSystemUIMode(
          on ? SystemUiMode.immersiveSticky : SystemUiMode.edgeToEdge,
        ),
      );
    } else if (!_wasFull) {
      unawaited(DesktopWindow.fill(on: on));
    }
  }

  /// The system can end full screen by itself.
  void _onWindow() {
    if (_isFull && !_wasFull && !DesktopWindow.isFull.value) _fill(on: false);
  }

  // --- Inspect --------------------------------------------------------------

  final ViewportUiState _marks = ViewportUiState();
  double _inspectWidth = kPanelWidth;

  /// The layers need room beside the board.
  bool _hasLayers = true;

  /// At first, the board itself is selected.
  void _inspectBoard() {
    if (!_isInspecting || _player.boards.isEmpty) return;
    _controller.select([_player.board.id]);
    _marks.measure(on: true, target: _player.board.id);
  }

  Shape _shapeAt(Shape board, Offset local, double zoom) => inspectedAt(
    _page,
    board,
    board.selrect.topLeft + local / zoom,
    zoom: zoom,
  );

  Widget _inspectedBoard(Shape board, double zoom) => MouseRegion(
    onHover: (event) => _marks.measure(
      on: true,
      target: _shapeAt(board, event.localPosition, zoom).id,
    ),
    onExit: (_) => _marks.measure(on: true, target: board.id),
    child: GestureDetector(
      behavior: HitTestBehavior.opaque,
      onTapUp: (details) => _controller.select([
        _shapeAt(board, details.localPosition, zoom).id,
      ], toggle: HeldKeys.instance.isShiftPressed),
      child: _still(board, zoom),
    ),
  );

  void _widen(double by) => setState(
    () => _inspectWidth = (_inspectWidth - by).clamp(
      kPanelWidth,
      math.max(kPanelWidth, math.min(kRightPanelMax, _outer.width / 2)),
    ),
  );

  Widget _specs(BuildContext context) => SizedBox(
    width: _inspectWidth,
    child: Stack(
      fit: StackFit.expand,
      children: [
        _specPanel(context),
        Positioned(
          left: 0,
          top: 0,
          bottom: 0,
          child: ResizeEdge(onDrag: _widen),
        ),
      ],
    ),
  );

  Widget _specPanel(BuildContext context) => ColoredBox(
    color: PpTheme.of(context).colors.backgroundPrimary,
    child: ListenableBuilder(
      listenable: _controller,
      builder: (context, _) => InspectPanel(
        controller: _controller,
        onExport: widget.onExport,
        onWiden: () => setState(
          () => _inspectWidth = _inspectWidth > kPanelWidth
              ? kPanelWidth
              : math.min(kRightPanelMax * 0.8, _outer.width / 2),
        ),
      ),
    ),
  );

  // --- Comments -------------------------------------------------------------

  bool _listsComments = false;

  /// The list covers this much on the right.
  double get _listWidth => _isCommenting && _listsComments ? kPanelWidth : 0;

  /// Position of the board in the window, bubbles and borders follow it.
  final ValueNotifier<Camera> _camera = ValueNotifier(const Camera());

  void _updateCamera() {
    if (!mounted ||
        _section == ViewSection.interactions ||
        _player.boards.isEmpty) {
      return;
    }
    final area = _player.board.selrect;
    final zoom = _zoomFor(_window);
    final scrolled = _scrolled();
    // What is larger than the window starts at its edge.
    double start(double window, double length, double scrolled) =>
        length >= window ? -scrolled : (window - length) / 2;
    final corner = Offset(
      start(_window.width, area.width * zoom, scrolled.dx),
      start(_window.height, area.height * zoom, scrolled.dy),
    );
    final next = Camera(pan: corner - area.topLeft * zoom, zoom: zoom);
    if (next.pan != _camera.value.pan || next.zoom != _camera.value.zoom) {
      _camera.value = next;
    }
  }

  /// A click first closes what is open, the next one starts a new comment.
  void _placeComment(Shape board, Offset local, double zoom) {
    final desk = widget.comments!.desk;
    _focus.requestFocus();
    final isOpen = desk.open != null || desk.expanded.isNotEmpty;
    isOpen
        ? desk.close()
        : desk.startDraft(board.selrect.topLeft + local / zoom);
  }

  /// Opens a thread from the list and brings it into view.
  void _showComment(CommentThread thread) {
    final desk = widget.comments!.desk;
    final at = _camera.value.toScreen(desk.placeOn(_page, thread));
    for (final (controller, place, length) in [
      (_horizontal, at.dx, _window.width - _listWidth),
      (_vertical, at.dy, _window.height),
    ]) {
      if (!controller.hasClients || place > 48 && place < length - 48) continue;
      final position = controller.position;
      controller.jumpTo(
        (controller.offset + place - length / 2).clamp(
          position.minScrollExtent,
          position.maxScrollExtent,
        ),
      );
    }
    unawaited(desk.show(thread));
  }

  Widget _commentBoard(Shape board, double zoom) => MouseRegion(
    cursor: SystemMouseCursors.precise,
    child: GestureDetector(
      behavior: HitTestBehavior.opaque,
      onTapUp: (details) =>
          _placeComment(board, details.localPosition, zoom),
      child: _still(board, zoom),
    ),
  );

  List<Widget> _commentLayers(BuildContext context) {
    final (:desk, :onHidesResolved) = widget.comments!;
    final colors = PpTheme.of(context).colors;
    return [
      Positioned.fill(
        right: _listWidth,
        child: CommentLayer(
          controller: _controller,
          desk: desk,
          camera: _camera,
          board: _player.board,
          onDone: _focus.requestFocus,
        ),
      ),
      if (_listsComments)
        Positioned(
          top: 0,
          right: 0,
          bottom: 0,
          width: kPanelWidth,
          child: ColoredBox(
            color: colors.backgroundPrimary,
            child: CommentPanel(
              controller: _controller,
              desk: desk,
              where: (thread) => desk.isOn(_player.board, _page, thread),
              onOpen: _showComment,
              onHidesResolved: onHidesResolved,
            ),
          ),
        ),
    ];
  }

  // --- Flow -----------------------------------------------------------------

  String? _shownBoard;

  void _onPlayer() {
    final board = _player.boards.isEmpty ? null : _player.board.id;
    if (board != _shownBoard) {
      if (_isCommenting) widget.comments!.desk.close();
      _shownBoard = board;
      _inspectBoard();
    }
    final change = _player.change;
    if (change != null && change.turn != _turn) {
      _turn = change.turn;
      _change
        ..duration = change.animation.duration
        ..forward(from: 0);
    }
    if (mounted) setState(() {});
  }

  void _onScroll({required bool keep}) {
    if (keep) return;
    for (final controller in [_vertical, _horizontal]) {
      if (controller.hasClients) controller.jumpTo(0);
    }
  }

  void _onMiss() {
    if (_hints != _Hints.onClick) return;
    _flash?.cancel();
    setState(() => _flashing = true);
    _flash = Timer(const Duration(milliseconds: 500), () {
      if (mounted) setState(() => _flashing = false);
    });
  }

  @override
  void initState() {
    super.initState();
    _vertical.addListener(_updateCamera);
    _horizontal.addListener(_updateCamera);
    DesktopWindow.isFull.addListener(_onWindow);
    if (widget.comments?.desk case final desk?) {
      _outerError = desk.onError;
      desk.onError = _showNotice;
    }
    // Whoever else listens to the editor is still being built.
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) _inspectBoard();
    });
  }

  ValueChanged<String>? _outerError;
  String? _notice;
  Timer? _noticeTimer;

  void _showNotice(String text) {
    if (!mounted) return;
    _noticeTimer?.cancel();
    setState(() => _notice = text);
    _noticeTimer = Timer(const Duration(seconds: 5), () {
      if (mounted) setState(() => _notice = null);
    });
  }

  @override
  void dispose() {
    if (_outerError case final outer?) widget.comments?.desk.onError = outer;
    _noticeTimer?.cancel();
    DesktopWindow.isFull.removeListener(_onWindow);
    if (_isFull && !_wasFull) {
      unawaited(
        DesktopWindow.isSupported
            ? DesktopWindow.fill(on: false)
            : SystemChrome.setEnabledSystemUIMode(SystemUiMode.edgeToEdge),
      );
    }
    _flash?.cancel();
    _camera.dispose();
    _marks.dispose();
    _change.dispose();
    _zoomTurn.dispose();
    _player.dispose();
    _vertical.dispose();
    _horizontal.dispose();
    _focus.dispose();
    super.dispose();
  }

  // --- Zoom -----------------------------------------------------------------

  double _zoomFor(Size window) {
    if (_zoom case final zoom?) return zoom;
    final size = _player.board.selrect.size;
    if (size.isEmpty) return 1;
    final across = window.width / size.width;
    final down = window.height / size.height;
    return _fills ? math.max(across, down) : math.min(across, down);
  }

  /// Area for the board, without the header and the sidebars of the inspect
  /// mode.
  Size _window = Size.zero;
  Size _outer = Size.zero;

  void _fit({required bool fills}) => setState(() {
    _zoom = null;
    _fills = fills;
    _zoomTurn.value++;
  });

  void _zoomTo(double zoom) => setState(() {
    _zoom = zoom.clamp(0.01, 200);
    _zoomTurn.value++;
  });

  void _zoomBy(double factor) => _zoomTo(_zoomFor(_window) * factor);

  /// When G came last. With the key after it, the mode changes.
  DateTime _lastG = DateTime(0);

  KeyEventResult _onKey(FocusNode node, KeyEvent event) {
    if (event is KeyUpEvent) return KeyEventResult.ignored;
    // While writing a comment, the keys belong to the text. What it does with
    // Escape itself does not arrive here.
    if (!node.hasPrimaryFocus && event.logicalKey != LogicalKeyboardKey.escape) {
      return KeyEventResult.ignored;
    }
    final keyboard = HardwareKeyboard.instance;
    if (keyboard.isMetaPressed || keyboard.isControlPressed) {
      if (!_isInspecting ||
          _player.boards.isEmpty ||
          event.logicalKey != LogicalKeyboardKey.keyA) {
        return KeyEventResult.ignored;
      }
      _controller.select(ViewerLayers.idsIn(_page, _player.board));
      return KeyEventResult.handled;
    }
    final shift = keyboard.isShiftPressed;
    final isAfterG =
        DateTime.now().difference(_lastG) < const Duration(seconds: 1);
    switch (event.logicalKey) {
      case LogicalKeyboardKey.escape:
        final hasClosed =
            _isCommenting && (widget.comments?.desk.close() ?? false);
        if (hasClosed) break;
        if (_showsBoards) {
          _hideBoards();
        } else if (_isFull) {
          _fill(on: false);
        } else {
          widget.onClose();
        }
      case LogicalKeyboardKey.keyG:
        _lastG = DateTime.now();
      case LogicalKeyboardKey.keyC when isAfterG:
        _show(ViewSection.comments);
      case LogicalKeyboardKey.keyV when isAfterG:
        _show(ViewSection.interactions);
      case LogicalKeyboardKey.keyI when isAfterG:
        _show(ViewSection.inspect);
      case LogicalKeyboardKey.keyW when isAfterG:
        widget.onClose();
      case LogicalKeyboardKey.enter when keyboard.isAltPressed:
        _fill(on: !_isFull);
      case LogicalKeyboardKey.keyF when shift:
        _fill(on: !_isFull);
      case LogicalKeyboardKey.keyF:
        _fit(fills: _zoom == null && !_fills);
      case LogicalKeyboardKey.space || LogicalKeyboardKey.enter:
        _player.step(shift ? -1 : 1);
      case LogicalKeyboardKey.arrowRight ||
          LogicalKeyboardKey.arrowDown ||
          LogicalKeyboardKey.pageDown:
        _player.step(1);
      case LogicalKeyboardKey.arrowLeft ||
          LogicalKeyboardKey.arrowUp ||
          LogicalKeyboardKey.pageUp:
        _player.step(-1);
      case LogicalKeyboardKey.home:
        _player.restart();
      default:
        if (event.character == '+' || event.character == '=') {
          _zoomBy(1.3);
        } else if (event.character == '-') {
          _zoomBy(1 / 1.3);
        } else if (shift && event.physicalKey == PhysicalKeyboardKey.digit0) {
          _zoomTo(1);
        } else if (shift && event.physicalKey == PhysicalKeyboardKey.digit1) {
          _fit(fills: false);
        } else {
          return KeyEventResult.ignored;
        }
    }
    return KeyEventResult.handled;
  }

  // --- Structure ------------------------------------------------------------

  @override
  Widget build(BuildContext context) {
    final theme = PpTheme.of(context);
    // The position is only certain once this frame is built.
    if (_section != ViewSection.interactions) afterFrame(_updateCamera);
    return Focus(
      focusNode: _focus,
      autofocus: true,
      onKeyEvent: _onKey,
      child: ColoredBox(
        color: theme.colors.backgroundPrimary,
        child: SafeArea(
          child: LayoutBuilder(
            builder: (context, constraints) {
              final wide = constraints.maxWidth >= 720;
              final top = _isFull ? 0.0 : _headerHeight;
              final hasBoard = _player.boards.isNotEmpty;
              _outer = constraints.biggest;
              _hasLayers = constraints.maxWidth >= 1000;
              final sides = !_isInspecting || !hasBoard
                  ? 0.0
                  : _inspectWidth + (_hasLayers ? ViewerLayers.width : 0);
              _window = Size(
                math.max(1, constraints.maxWidth - sides),
                math.max(1, constraints.maxHeight - top),
              );
              return Stack(
                fit: StackFit.expand,
                children: [
                  Positioned.fill(
                    top: top,
                    child: hasBoard
                        ? _content(context)
                        : Center(
                            child: Text(
                              tr('No boards found on the page.'),
                              style: theme.type.bodySmallMuted,
                            ),
                          ),
                  ),
                  if (_showsBoards && hasBoard) ...[
                    Positioned.fill(
                      top: _headerHeight,
                      child: GestureDetector(
                        behavior: HitTestBehavior.opaque,
                        onTap: _hideBoards,
                        child: ColoredBox(color: theme.colors.overlayDefault),
                      ),
                    ),
                    Positioned(
                      top: _headerHeight,
                      left: 0,
                      right: 0,
                      bottom: _expandsBoards ? 0 : null,
                      child: _boards(),
                    ),
                  ],
                  _headerPlace(
                    ColoredBox(
                      color: theme.colors.backgroundPrimary,
                      child: _header(context, wide: wide),
                    ),
                  ),
                ],
              );
            },
          ),
        ),
      ),
    );
  }

  static const double _headerHeight = 48;

  /// In full screen, the header slides in when the pointer arrives at the top.
  Widget _headerPlace(Widget header) => Positioned(
    top: 0,
    left: 0,
    right: 0,
    height: _headerHeight,
    child: !_isFull
        ? header
        : Hover(
            builder: (context, hovered) {
              final isShown = hovered || !_hidesBars;
              return ClipRect(
                child: AnimatedSlide(
                  offset: Offset(0, isShown ? 0 : -1),
                  duration: const Duration(milliseconds: 200),
                  child: header,
                ),
              );
            },
          ),
  );

  Widget _boards() => ViewerBoards(
    key: ValueKey((_page.id, _expandsBoards)),
    renderer: widget.renderer,
    page: _page,
    boards: _player.boards,
    current: _player.index,
    isExpanded: _expandsBoards,
    onExpand: (value) => setState(() => _expandsBoards = value),
    onOpen: (board) {
      _player.goTo(board.id);
      if (_expandsBoards) _hideBoards();
      _focus.requestFocus();
    },
    onClose: _hideBoards,
  );

  Widget _content(BuildContext context) => Row(
    crossAxisAlignment: CrossAxisAlignment.stretch,
    children: [
      if (_isInspecting && _hasLayers)
        SizedBox(
          key: ValueKey(_player.board.id),
          width: ViewerLayers.width,
          child: ViewerLayers(
            controller: _controller,
            page: _page,
            board: _player.board,
          ),
        ),
      Expanded(
        key: ValueKey(tr('Stage')),
        child: Stack(
          fit: StackFit.expand,
          children: [
            ColoredBox(
              color: PpTheme.of(context).colors.backgroundSecondary,
              child: _scrollArea(),
            ),
            if (_isInspecting)
              Positioned.fill(
                child: ViewerMarks(
                  controller: _controller,
                  page: _page,
                  camera: _camera,
                  state: _marks,
                ),
              ),
            if (!_hidesBars) ..._controls(context),
            if (_isCommenting) ..._commentLayers(context),
            if (_notice case final notice?) _noticeBox(context, notice),
          ],
        ),
      ),
      if (_isInspecting) _specs(context),
    ],
  );

  /// Click beside the board.
  void _onBeside() {
    if (_isFull) setState(() => _showsBars = !_showsBars);
  }

  Widget _scrollArea() {
    final zoom = _zoomFor(_window);
    final from = _player.change?.from;
    final size = _player.board.selrect.size * zoom;
    final stage = from == null
        ? size
        : Size(
            math.max(size.width, from.selrect.width * zoom),
            math.max(size.height, from.selrect.height * zoom),
          );
    return Listener(
      // Nothing happens beside the board, the viewer shows that in the same
      // way.
      onPointerDown: (_) => _focus.requestFocus(),
      child: SingleChildScrollView(
        controller: _vertical,
        child: SingleChildScrollView(
          controller: _horizontal,
          scrollDirection: Axis.horizontal,
          // Innermost, otherwise scrolling would come before zooming.
          child: Listener(
            behavior: HitTestBehavior.opaque,
            onPointerSignal: _onSignal,
            child: GestureDetector(
              behavior: HitTestBehavior.opaque,
              onTap: _isFull ? _onBeside : null,
              child: ConstrainedBox(
                constraints: BoxConstraints(
                  minWidth: _window.width,
                  minHeight: _window.height,
                ),
                child: Center(
                  child: SizedBox.fromSize(
                    size: stage,
                    child: _stage(zoom, stage),
                  ),
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }

  void _onSignal(PointerSignalEvent event) {
    if (event is! PointerScrollEvent || !HeldKeys.instance.isCommandPressed) {
      return;
    }
    GestureBinding.instance.pointerSignalResolver.register(
      event,
      (_) => _zoomBy(event.scrollDelta.dy > 0 ? 1 / 1.15 : 1.15),
    );
  }

  Widget _stage(double zoom, Size stage) {
    final change = _player.change;
    final board = _player.board;
    Widget centered(Shape board, {required bool isLive}) => Center(
      child: OverflowBox(
        maxWidth: double.infinity,
        maxHeight: double.infinity,
        minWidth: 0,
        minHeight: 0,
        child: SizedBox.fromSize(
          size: board.selrect.size * zoom,
          child: !isLive
              ? _still(board, zoom)
              : switch (_section) {
                  ViewSection.interactions => _live(board, zoom),
                  ViewSection.comments => _commentBoard(board, zoom),
                  ViewSection.inspect => _inspectedBoard(board, zoom),
                },
        ),
      ),
    );

    final Widget boards;
    if (change == null) {
      boards = centered(board, isLive: true);
    } else {
      final old = centered(change.from, isLive: false);
      final next = centered(board, isLive: true);
      boards = ClipRect(
        child: AnimatedBuilder(
          animation: _change,
          builder: (context, _) => _transition(
            change.animation,
            _change.value,
            old: old,
            next: next,
            oldSize: change.from.selrect.size * zoom,
            nextSize: board.selrect.size * zoom,
            stage: stage,
          ),
        ),
      );
    }
    final origin = Offset(
      (stage.width - board.selrect.width * zoom) / 2,
      (stage.height - board.selrect.height * zoom) / 2,
    );
    return Stack(
      clipBehavior: Clip.none,
      children: [
        Positioned.fill(child: boards),
        for (final overlay in _player.overlays) ...[
          if (overlay.closesOutside || overlay.dimsBackground)
            Positioned.fill(
              child: Listener(
                behavior: HitTestBehavior.opaque,
                onPointerDown: (_) => _player.clickOutside(overlay),
                child: ColoredBox(
                  color: Color(overlay.dimsBackground ? 0x33000000 : 0),
                ),
              ),
            ),
          _Overlay(
            key: ObjectKey(overlay),
            overlay: overlay,
            at: origin + overlay.at * zoom,
            size: overlay.board.selrect.size * zoom,
            stage: stage,
            scroll: overlay.isFixed
                ? Listenable.merge([_vertical, _horizontal])
                : null,
            scrolled: _scrolled,
            onClosed: () => _player.closed(overlay),
            child: _live(overlay.board, zoom),
          ),
        ],
      ],
    );
  }

  Offset _scrolled() => Offset(
    _horizontal.hasClients ? _horizontal.offset : 0,
    _vertical.hasClients ? _vertical.offset : 0,
  );

  Widget _still(Shape board, double zoom) => widget.renderer.buildBoard(
    page: _page,
    boardId: board.id,
    zoom: zoom,
  );

  /// Board that listens to the pointer.
  Widget _live(Shape board, double zoom) {
    final layers = _layersOf(board);
    final hints =
        _hints == _Hints.always || _hints == _Hints.onClick && _flashing;
    final scroll = Listenable.merge([_vertical, _horizontal]);
    return _LiveBoard(
      key: ValueKey(board.id),
      player: _player,
      board: board,
      zoom: zoom,
      fixed: layers.fixed,
      scrolled: _scrolled,
      onMiss: _onMiss,
      child: Stack(
        fit: StackFit.expand,
        clipBehavior: Clip.none,
        children: [
          widget.renderer.buildBoard(
            page: layers.scrolling,
            boardId: board.id,
            zoom: zoom,
          ),
          if (layers.fixed case final fixed?)
            AnimatedBuilder(
              animation: scroll,
              builder: (context, child) =>
                  Transform.translate(offset: _scrolled(), child: child),
              child: widget.renderer.buildBoard(
                page: fixed,
                boardId: board.id,
                zoom: zoom,
              ),
            ),
          if (hints)
            CustomPaint(
              painter: _HintPainter(
                spots: _player.hotspotsOf(board),
                origin: board.selrect.topLeft,
                zoom: zoom,
                color: PpTheme.of(context).colors.accentTertiary,
              ),
            ),
        ],
      ),
    );
  }

  Widget _transition(
    BoardAnimation animation,
    double time, {
    required Widget old,
    required Widget next,
    required Size oldSize,
    required Size nextSize,
    required Size stage,
  }) {
    final t = _curve(animation.easing).transform(time);
    final way = animation.vector;
    Widget moved(Widget child, Offset offset, [double opacity = 1]) =>
        Transform.translate(
          offset: offset,
          child: Opacity(opacity: opacity.clamp(0, 1), child: child),
        );
    // Distance until a centered board is completely outside.
    Offset out(Size size) => Offset(
      way.dx * (size.width + stage.width) / 2,
      way.dy * (size.height + stage.height) / 2,
    );

    switch (animation.type) {
      case 'push':
        final all = Offset(way.dx * stage.width, way.dy * stage.height);
        return Stack(
          fit: StackFit.expand,
          children: [moved(old, all * t), moved(next, all * (t - 1))],
        );
      case 'slide' when animation.isOut:
        final offset = out(oldSize);
        final behind = animation.hasOffsetEffect
            ? moved(next, offset * (0.2 * (t - 1)), t)
            : next;
        return Stack(
          fit: StackFit.expand,
          children: [behind, moved(old, offset * t)],
        );
      case 'slide':
        final offset = out(nextSize);
        final behind = animation.hasOffsetEffect
            ? moved(old, offset * (0.2 * t), 1 - t)
            : old;
        return Stack(
          fit: StackFit.expand,
          children: [behind, moved(next, offset * (t - 1))],
        );
      default:
        // First the new one covers, then the old one disappears. Otherwise the
        // background would show through in between.
        final late = _curve(
          animation.easing,
        ).transform(((time - 1 / 3) * 1.5).clamp(0, 1));
        return Stack(
          fit: StackFit.expand,
          children: [
            Opacity(opacity: (1 - 2 * late).clamp(0, 1), child: old),
            Opacity(opacity: (2 * t).clamp(0, 1), child: next),
          ],
        );
    }
  }

  Widget _noticeBox(BuildContext context, String text) {
    final PpTheme(:colors, :type) = PpTheme.of(context);
    return Positioned(
      left: Sp.xxl,
      right: Sp.xxl,
      bottom: 56,
      child: Center(
        child: Container(
          constraints: const BoxConstraints(maxWidth: 560),
          padding: const EdgeInsets.all(Sp.m),
          decoration: BoxDecoration(
            color: colors.backgroundTertiary,
            borderRadius: BorderRadius.circular(8),
            border: Border.all(color: colors.accentDefault),
          ),
          child: Text(text, style: type.bodySmall),
        ),
      ),
    );
  }

  List<Widget> _controls(BuildContext context) {
    final theme = PpTheme.of(context);
    final colors = theme.colors;
    Widget pager(String icon, String label, int by) => Center(
      child: DecoratedBox(
        decoration: BoxDecoration(
          color: colors.backgroundPrimary,
          border: Border.all(color: colors.backgroundTertiary),
          borderRadius: BorderRadius.circular(8),
        ),
        child: SizedBox(
          height: 64,
          child: PpIconButton(
            icon: icon,
            label: label,
            onTap: () => _player.step(by),
          ),
        ),
      ),
    );
    final count = _player.boards.length;
    return [
      if (_player.index > 0)
        Positioned(
          left: Sp.s,
          top: 0,
          bottom: 0,
          child: pager('arrow-left', tr('Previous'), -1),
        ),
      if (_player.index < count - 1)
        Positioned(
          right: Sp.s + _listWidth,
          top: 0,
          bottom: 0,
          child: pager('arrow-right', tr('Next'), 1),
        ),
      Positioned(
        left: Sp.s,
        bottom: Sp.s,
        child: DecoratedBox(
          decoration: BoxDecoration(
            color: colors.backgroundPrimary,
            border: Border.all(color: colors.backgroundTertiary),
            borderRadius: BorderRadius.circular(8),
          ),
          child: PpIconButton(
            icon: 'reload',
            width: 28,
            label: tr('Go to the first board'),
            onTap: _player.restart,
          ),
        ),
      ),
      Positioned(
        left: 0,
        right: 0,
        bottom: Sp.s,
        child: Center(
          child: Container(
            width: 64,
            height: 32,
            alignment: Alignment.center,
            decoration: BoxDecoration(
              color: colors.backgroundPrimary,
              borderRadius: BorderRadius.circular(8),
            ),
            child: Text(
              '${_player.index + 1} / $count',
              style: theme.type.bodySmallMuted,
            ),
          ),
        ),
      ),
    ];
  }

  Widget _header(BuildContext context, {required bool wide}) {
    final colors = PpTheme.of(context).colors;
    final flows = flowsOf(_page);
    final boards = _player.boards;
    final board = boards.isEmpty ? null : _player.board;
    final flow = flows.where((flow) => flow.board == board?.id).firstOrNull;
    final options = [
      if (_isCommenting)
        _MenuButton(
          icon: wide ? null : 'comments',
          label: wide ? tr('Comments') : '',
          title: tr('Filter comments'),
          entries: () => [
            ...commentFilters(
              widget.comments!.desk,
              onHidesResolved: widget.comments!.onHidesResolved,
            ),
            MenuEntry(
              tr('Show comments list'),
              () => setState(() => _listsComments = !_listsComments),
              checked: _listsComments,
              gap: true,
            ),
          ],
        ),
      if (flows.isNotEmpty && _section == ViewSection.interactions)
        _MenuButton(
          icon: 'play',
          label: wide ? flow?.name ?? tr('Flows') : '',
          title: tr('Flow'),
          entries: () => [
            for (final entry in flows)
              MenuEntry(
                entry.name,
                () => _player.goTo(entry.board),
                checked: entry.id == flow?.id,
              ),
          ],
        ),
      if (_section == ViewSection.interactions)
        _MenuButton(
          icon: wide ? null : 'interaction',
          label: wide ? tr('Interactions') : '',
          title: tr('Interactions'),
          entries: () => [
            for (final hints in _Hints.values)
              MenuEntry(
                hints.label,
                () => setState(() => _hints = hints),
                checked: hints == _hints,
              ),
          ],
        ),
      _ZoomButton(
        zoom: _zoomFor(_window),
        entries: () => [
          MenuEntry.bar(
            tr('Zoom'),
            (context) => ZoomBar(
              listenable: _zoomTurn,
              zoom: () => _zoomFor(_window),
              onZoom: _zoomBy,
              onReset: () => _zoomTo(1),
            ),
          ),
          MenuEntry(
            tr('Fit - Scale down to fit'),
            () => _fit(fills: false),
            keys: 'F',
          ),
          MenuEntry(
            tr('Fill - Scale to fill'),
            () => _fit(fills: true),
            keys: 'F',
          ),
          MenuEntry(
            tr('Full screen'),
            () => _fill(on: !_isFull),
            keys: '⇧F',
          ),
        ],
      ),
      PpIconButton(icon: 'curve', label: tr('Edit'), onTap: widget.onClose),
      if (wide)
        PpIconButton(
          icon: 'expand',
          label: tr('Full Screen'),
          active: _isFull,
          onTap: () => _fill(on: !_isFull),
        ),
      if (widget.onShare case final onShare?)
        PpButton(label: tr('Share'), primary: true, onTap: onShare),
    ];
    return Container(
      height: _headerHeight,
      padding: const EdgeInsets.symmetric(horizontal: Sp.m),
      child: Row(
        spacing: Sp.s,
        children: [
          Expanded(
            child: Row(
              spacing: Sp.m,
              children: [
                PpIconButton(
                  icon: 'app',
                  label: tr('Go to dashboard'),
                  width: 28,
                  color: colors.foregroundPrimary,
                  onTap: widget.onHome,
                ),
                Expanded(child: _sitemap(context, board, wide: wide)),
              ],
            ),
          ),
          Row(
            mainAxisSize: MainAxisSize.min,
            spacing: Sp.xs,
            children: [
              for (final section in ViewSection.values)
                if (_offers(section))
                  PpIconButton(
                    icon: section.icon,
                    label: section.label,
                    active: section == _section,
                    onTap: () => _show(section),
                  ),
            ],
          ),
          // Sides of equal width, then the switch stays in the middle.
          if (_outer.width >= 1000)
            Expanded(
              child: Row(
                mainAxisAlignment: MainAxisAlignment.end,
                spacing: Sp.s,
                children: options,
              ),
            )
          else
            ...options,
        ],
      ),
    );
  }

  /// Where one is, `header-sitemap` in Penpot: the project, below it the page
  /// and the board.
  Widget _sitemap(BuildContext context, Shape? board, {required bool wide}) {
    final type = PpTheme.of(context).type;
    return Column(
      mainAxisAlignment: MainAxisAlignment.center,
      crossAxisAlignment: CrossAxisAlignment.start,
      spacing: Sp.xs,
      children: [
        if (widget.origin case final origin? when origin.isNotEmpty)
          PpHeadline(origin),
        Row(
          spacing: Sp.xs,
          children: [
            if (wide) ...[
              _Crumb(
                label: '${_controller.document!.name} / ${_page.name}',
                title: tr('Page'),
                maxWidth: _outer.width * 0.12,
                onTap: (anchor) => openMenuBelow(anchor, [
                  for (final page in _pages)
                    MenuEntry(
                      page.name,
                      () => _openPage(page),
                      checked: page.id == _page.id,
                    ),
                ]),
              ),
              Text('/', style: type.bodySmallMuted),
            ],
            if (board != null)
              _Crumb(
                label: board.name,
                title: tr('Show boards'),
                maxWidth: _outer.width * 0.17,
                isStrong: true,
                onTap: (_) => _showsBoards
                    ? _hideBoards()
                    : setState(() => _showsBoards = true),
              ),
          ],
        ),
      ],
    );
  }
}

/// Text with a small arrow in the header that opens something.
class _Crumb extends StatelessWidget {
  const _Crumb({
    required this.label,
    required this.title,
    required this.maxWidth,
    required this.onTap,
    this.isStrong = false,
  });

  final String label;

  /// For screen readers.
  final String title;
  final double maxWidth;
  final bool isStrong;
  final ValueChanged<BuildContext> onTap;

  @override
  Widget build(BuildContext context) {
    final PpTheme(:colors, :type) = PpTheme.of(context);
    return Semantics(
      button: true,
      label: title,
      child: Hover(
        builder: (context, _) => GestureDetector(
          behavior: HitTestBehavior.opaque,
          onTap: () => onTap(context),
          child: Row(
            mainAxisSize: MainAxisSize.min,
            spacing: Sp.xs,
            children: [
              ConstrainedBox(
                constraints: BoxConstraints(maxWidth: maxWidth),
                child: Text(
                  label,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: isStrong ? type.bodySmall : type.bodySmallMuted,
                ),
              ),
              PpIcon.small(
                'arrow-down',
                color: isStrong ? colors.foregroundPrimary : null,
              ),
            ],
          ),
        ),
      ),
    );
  }
}

/// The zoom as a number, with its menu.
class _ZoomButton extends StatelessWidget {
  const _ZoomButton({required this.zoom, required this.entries});

  final double zoom;
  final List<MenuEntry> Function() entries;

  @override
  Widget build(BuildContext context) => PpTooltip(
    message: tr('Zoom'),
    child: Semantics(
      button: true,
      label: tr('Zoom'),
      child: Hover(
        builder: (context, hovered) {
          final type = PpTheme.of(context).type;
          return GestureDetector(
            behavior: HitTestBehavior.opaque,
            onTap: () => openMenuBelow(context, entries()),
            child: SizedBox(
              width: 64,
              height: 28,
              child: Center(
                child: Text(
                  '${(zoom * 100).round()}%',
                  maxLines: 1,
                  style: hovered ? type.bodySmall : type.bodySmallMuted,
                ),
              ),
            ),
          );
        },
      ),
    ),
  );
}

/// CSS curves, as used by Penpot's web animations.
Curve _curve(String easing) => switch (easing) {
  'ease' => Curves.ease,
  'ease-in' => Curves.easeIn,
  'ease-out' => Curves.easeOut,
  'ease-in-out' => Curves.easeInOut,
  _ => Curves.linear,
};

/// Button in the header that opens a menu.
class _MenuButton extends StatelessWidget {
  const _MenuButton({
    required this.label,
    required this.title,
    required this.entries,
    this.icon,
  });

  final String label;

  /// For screen readers.
  final String title;
  final String? icon;
  final List<MenuEntry> Function() entries;

  @override
  Widget build(BuildContext context) => Semantics(
    button: true,
    label: title,
    child: Hover(
      builder: (context, hovered) {
        final theme = PpTheme.of(context);
        return GestureDetector(
          behavior: HitTestBehavior.opaque,
          onTap: () => openMenuBelow(context, entries()),
          child: Container(
            height: kControlHeight,
            padding: const EdgeInsets.symmetric(horizontal: Sp.s),
            decoration: BoxDecoration(
              color: hovered
                  ? theme.colors.backgroundQuaternary
                  : theme.colors.backgroundTertiary,
              borderRadius: BorderRadius.circular(8),
            ),
            child: Row(
              mainAxisSize: MainAxisSize.min,
              spacing: Sp.xs,
              children: [
                if (icon case final icon?) PpIcon.small(icon),
                if (label.isNotEmpty)
                  Flexible(
                    child: Text(
                      label,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: theme.type.bodySmall,
                    ),
                  ),
                const PpIcon.small('arrow-down'),
              ],
            ),
          ),
        );
      },
    ),
  );
}

/// Areas that listen to the pointer.
class _HintPainter extends CustomPainter {
  const _HintPainter({
    required this.spots,
    required this.origin,
    required this.zoom,
    required this.color,
  });

  final List<Shape> spots;
  final Offset origin;
  final double zoom;
  final Color color;

  @override
  void paint(Canvas canvas, Size size) {
    canvas
      ..scale(zoom)
      ..translate(-origin.dx, -origin.dy);
    for (final shape in spots) {
      final path = Path()
        ..addPolygon(
          Shape.cornersOf(shape.selrect.inflate(1), shape.matrix),
          true,
        );
      canvas
        ..drawPath(path, Paint()..color = color.withValues(alpha: 0.2))
        ..drawPath(
          path,
          Paint()
            ..style = PaintingStyle.stroke
            ..color = color,
        );
    }
  }

  @override
  bool shouldRepaint(_HintPainter oldDelegate) => true;
}

/// Passes on the pointer above a board to the prototype.
class _LiveBoard extends StatefulWidget {
  const _LiveBoard({
    super.key,
    required this.player,
    required this.board,
    required this.zoom,
    required this.fixed,
    required this.scrolled,
    required this.onMiss,
    required this.child,
  });

  final PrototypePlayer player;
  final Shape board;
  final double zoom;

  /// Position that stays in place when scrolling.
  final PenpotPage? fixed;
  final Offset Function() scrolled;

  /// A click that nothing listens to.
  final VoidCallback onMiss;
  final Widget child;

  @override
  State<_LiveBoard> createState() => _LiveBoardState();
}

class _LiveBoardState extends State<_LiveBoard> {
  bool _isActionable = false;

  /// Finger that maybe only wants to scroll.
  Offset? _touch;

  Offset _toPage(Offset local) {
    final corner = widget.board.selrect.topLeft;
    if (widget.fixed case final fixed?) {
      final at = corner + (local - widget.scrolled()) / widget.zoom;
      final chain = PageHitTester(
        fixed,
        tolerance: 0,
        ignoresLocks: true,
      ).chainIn(fixed[widget.board.id]!, at);
      if (chain.length > 1) return at;
    }
    return corner + local / widget.zoom;
  }

  void _press(Offset local) {
    if (!widget.player.press(widget.board, _toPage(local))) widget.onMiss();
  }

  void _hover(Offset local) {
    final at = _toPage(local);
    widget.player.hover(widget.board, at);
    final actionable = widget.player.isActionable(widget.board, at);
    if (mounted && actionable != _isActionable) {
      setState(() => _isActionable = actionable);
    }
  }

  @override
  Widget build(BuildContext context) => MouseRegion(
    cursor: _isActionable ? SystemMouseCursors.click : MouseCursor.defer,
    onEnter: (event) => _hover(event.localPosition),
    onHover: (event) => _hover(event.localPosition),
    onExit: (_) => widget.player.hover(widget.board, null),
    child: Listener(
      behavior: HitTestBehavior.opaque,
      onPointerDown: (event) {
        if (event.kind == PointerDeviceKind.touch) {
          _touch = event.localPosition;
        } else if (event.buttons & kPrimaryButton != 0) {
          _press(event.localPosition);
        }
      },
      onPointerMove: (event) {
        if (_touch case final touch?
            when (event.localPosition - touch).distance > kTouchSlop) {
          _touch = null;
        }
      },
      onPointerUp: (event) {
        if (_touch case final touch?) {
          _touch = null;
          _press(touch);
        }
        widget.player.release();
      },
      onPointerCancel: (_) {
        _touch = null;
        widget.player.release();
      },
      child: widget.child,
    ),
  );
}

/// Overlay with its movement when opening and closing.
class _Overlay extends StatefulWidget {
  const _Overlay({
    super.key,
    required this.overlay,
    required this.at,
    required this.size,
    required this.stage,
    required this.scroll,
    required this.scrolled,
    required this.onClosed,
    required this.child,
  });

  final PlayedOverlay overlay;
  final Offset at;
  final Size size;
  final Size stage;

  /// Reports scrolling if the overlay stays in place during it.
  final Listenable? scroll;
  final Offset Function() scrolled;
  final VoidCallback onClosed;
  final Widget child;

  @override
  State<_Overlay> createState() => _OverlayState();
}

class _OverlayState extends State<_Overlay>
    with SingleTickerProviderStateMixin {
  late final AnimationController _motion = AnimationController(vsync: this)
    ..addStatusListener((status) {
      if (status == AnimationStatus.completed && _closes) widget.onClosed();
    });
  bool _closes = false;

  @override
  void initState() {
    super.initState();
    if (widget.overlay.animation case final animation?) {
      _motion
        ..duration = animation.duration
        ..forward();
    } else {
      _motion.value = 1;
    }
  }

  @override
  void didUpdateWidget(_Overlay oldWidget) {
    super.didUpdateWidget(oldWidget);
    final closing = widget.overlay.closing;
    if (closing == null || _closes) return;
    _closes = true;
    _motion
      ..duration = closing.duration
      ..forward(from: 0);
  }

  @override
  void dispose() {
    _motion.dispose();
    super.dispose();
  }

  /// Position beside the stage, seen from [side].
  Offset _beside(Offset side) => Offset(
    side.dx < 0
        ? -widget.size.width
        : side.dx > 0
        ? widget.stage.width
        : widget.at.dx,
    side.dy < 0
        ? -widget.size.height
        : side.dy > 0
        ? widget.stage.height
        : widget.at.dy,
  );

  @override
  Widget build(BuildContext context) => AnimatedBuilder(
    animation: Listenable.merge([_motion, ?widget.scroll]),
    builder: (context, child) {
      final animation = _closes
          ? widget.overlay.closing
          : widget.overlay.animation;
      var at = widget.at;
      var opacity = 1.0;
      if (animation != null) {
        final t = _curve(animation.easing).transform(_motion.value);
        if (animation.type == 'dissolve') {
          opacity = _closes ? 1 - t : t;
        } else {
          at = _closes
              ? Offset.lerp(at, _beside(animation.vector), t)!
              : Offset.lerp(_beside(-animation.vector), at, t)!;
        }
      }
      if (widget.scroll != null) at += widget.scrolled();
      return Positioned(
        left: at.dx,
        top: at.dy,
        width: widget.size.width,
        height: widget.size.height,
        child: Opacity(opacity: opacity.clamp(0, 1), child: child),
      );
    },
    child: widget.child,
  );
}
