import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/foundation.dart';
import 'package:flutter/gestures.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';

import '../editor/editor_controller.dart';
import '../editor/expression.dart';
import '../editor/gradient_editor.dart';
import '../editor/grid_editor.dart';
import '../editor/hit_test.dart';
import '../editor/image_crop.dart';
import '../editor/node_tools.dart';
import '../editor/path_editor.dart';
import '../editor/resize.dart';
import '../editor/shape_factory.dart';
import '../format/json_utils.dart';
import '../l10n/l10n.dart';
import '../model/guide.dart';
import '../model/shape.dart';
import '../platform/held_keys.dart';
import '../render/camera.dart';
import '../render/canvas_renderer.dart';
import '../render/dart_ui_renderer.dart' show pageColor;
import 'controls.dart';
import 'crop_overlay.dart';
import 'grid_overlay.dart';
import 'guide_overlay.dart';
import 'measures.dart';
import 'overlay_painter.dart';
import 'path_gesture.dart';
import 'pipette.dart';
import 'pixel_grid.dart';
import 'prototype_overlay.dart';
import 'tabs.dart';
import 'text_editor.dart';
import 'theme.dart';

enum _Mode {
  none,
  pan,
  pressed,
  move,
  marquee,
  handle,
  gradient,
  rotate,
  draw,

  /// Paths: with the pen, by hand, on points and handles, rectangle around
  /// points.
  pen,
  sketch,
  nodes,
  nodeMarquee,

  /// Prototype: end of a link and overlay with a fixed position.
  link,
  overlay,

  /// Guide from the ruler.
  guide,

  /// Crop an image.
  crop,

  /// Edit the grid of a board.
  grid,

  /// Comment.
  comment,
}

/// Drawing surface with navigation and selection.
///
/// - Mouse and pen: select, move, resize, drag a selection rectangle
/// - Drag while holding Alt: move a copy
/// - Point while holding Alt: measure distances
/// - Click while holding Z: zoom in, with Alt zoom out
/// - Drag just outside a corner: rotate
/// - Right click or long press: menu
/// - Double click on a text: edit it directly on the canvas
/// - Double click on a path: edit its points
/// - Double click on an image: crop it
/// - Double click on an empty place in a grid: edit the grid
/// - Drag a guide, double click on it: enter its position
/// - With a drawing tool: drag, or click for the default size
/// - With the pen: set points, with handles when dragging
/// - Middle mouse button or space: move the visible part
/// - Mouse wheel and trackpad: pan, with Cmd/Ctrl or pinch zoom
/// - Touch: two fingers for pan and zoom. Tapped, they undo, and three of them
///   redo. One finger selects until a pen is used for the first time. After
///   that, fingers only navigate, and the palm no longer moves anything.
class EditorViewport extends StatefulWidget {
  const EditorViewport({
    super.key,
    required this.controller,
    required this.renderer,
    required this.focusNode,
    required this.onMenu,
    required this.onNotice,
    required this.onPlay,
    required this.onPress,
    required this.onComment,
    this.onUndo,
    this.onRedo,
    this.onPen,
    this.onPointer,
    this.fingersPan = false,
    this.inspecting = false,
  });

  final EditorController controller;
  final CanvasRenderer renderer;
  final FocusNode focusNode;

  /// The inspect tab is open, distances are always there then.
  final bool inspecting;

  /// Opens the menu at this position of the canvas, for the selection or for
  /// the guide there.
  final void Function(Offset at, {Guide? guide, GridHit? grid}) onMenu;

  /// Gets the reason if something was not possible.
  final ValueChanged<String> onNotice;

  /// Plays the prototype from this board on.
  final ValueChanged<String> onPlay;

  /// Someone continues to work on the canvas.
  final VoidCallback onPress;

  /// A click while commenting, in coordinates of the page.
  final ValueChanged<Offset> onComment;

  /// Two fingers have tapped the canvas, or three.
  final VoidCallback? onUndo;
  final VoidCallback? onRedo;

  /// Someone uses a pen.
  final VoidCallback? onPen;

  /// Position on the page where the mouse currently is.
  final ValueChanged<Offset>? onPointer;

  /// One finger only moves the visible part, the pen draws and selects.
  final bool fingersPan;

  @override
  State<EditorViewport> createState() => EditorViewportState();
}

class EditorViewportState extends State<EditorViewport> {
  static const Duration _doubleTap = Duration(milliseconds: 350);
  static const Duration _longPressAfter = Duration(milliseconds: 500);

  final ViewportUiState _ui = ViewportUiState();
  final GridUiState _gridUi = GridUiState();
  final Map<int, Offset> _touches = {};

  /// Fingers that have come down since none was there, `null` as soon as they
  /// do more than tap.
  ({Duration since, Set<int> fingers, Map<int, Offset> at})? _tap;
  static const Duration _tapTime = Duration(milliseconds: 300);

  /// Selection before the first finger. If there is a second one, the first has
  /// not meant what it hit.
  Set<String> _selectedBefore = const {};

  _Mode _mode = _Mode.none;
  Offset _down = Offset.zero;
  Offset _last = Offset.zero;
  Shape? _pressedOn;

  /// Selected on release unless the pointer has been dragged.
  Shape? _clicked;
  ResizeHandle? _handle;
  GradientGrip? _gradientGrip;
  Guide? _guide;
  CropHit? _cropHit;

  /// Bounds of what a copy is being dragged of.
  Rect? _copiedFrom;
  GridHit? _gridHit;
  PathGesture? _pathGesture;

  /// Second click of a double click. Without dragging, it ends the editing.
  bool _leavesPath = false;

  /// Selection before dragging a rectangle that adds to it or reduces it.
  PathSelection? _pathBase;
  bool _dragged = false;
  bool _collapseOnRelease = false;

  /// With Shift, a click on something selected takes it out of the selection.
  /// Dragging moves all of it.
  bool _dropsOnRelease = false;

  /// What a dragged rectangle adds to with Shift, or takes away from with Cmd
  /// or Ctrl on top of that.
  ({Set<String> base, bool removes}) _marquee = (
    base: const {},
    removes: false,
  );
  bool _copying = false;
  Duration _lastTapTime = Duration.zero;
  Offset _lastTapPosition = const Offset(-1000, -1000);
  double _trackpadScale = 1;
  Size _size = Size.zero;

  /// What the visible part was last chosen for.
  (int openings, String pageId)? _fitted;

  /// Last position of the pointer above the canvas, pasting happens there.
  Offset? _pointer;

  /// Center and starting angle when rotating, in screen coordinates.
  Offset _pivot = Offset.zero;
  double _startAngle = 0;
  Timer? _longPress;

  /// Pointer that went down in an input field on the canvas. Only the field
  /// handles it.
  int? _textPointer;

  EditorController get _controller => widget.controller;
  Camera get _camera => _controller.camera.value;
  set _camera(Camera value) => _controller.camera.value = value;

  PageHitTester get _pageHitTester => PageHitTester(
    _controller.shownPage!,
    tolerance: 4 / _camera.zoom,
    seesThrough: true,
  );

  /// Around the picture of the page, for the eyedropper.
  final GlobalKey _sheet = GlobalKey();

  @override
  void initState() {
    super.initState();
    HardwareKeyboard.instance.addHandler(_onAnyKey);
    HeldKeys.instance.addListener(_measureIfShown);
    _controller.gradients.isOver = _isOverGradient;
  }

  /// Whether the tab is in front.
  bool _isShown = true;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _isShown = TabScope.isActiveOf(context);
    if (_isShown && !_controller.isReadOnly) Pipette.source = _capture;
  }

  @override
  void didUpdateWidget(EditorViewport oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (!identical(widget.controller, oldWidget.controller)) {
      oldWidget.controller.gradients.isOver = null;
      _controller.gradients.isOver = _isOverGradient;
    }
    if (widget.inspecting == oldWidget.inspecting) return;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) _measure();
    });
  }

  /// Alt shows distances without the pointer moving.
  bool _onAnyKey(KeyEvent event) {
    if (event is! KeyRepeatEvent) _measureIfShown();
    return false;
  }

  void _measureIfShown() {
    if (_isShown) _measure();
  }

  Future<CanvasPixels?> _capture() async =>
      switch (_sheet.currentContext?.findRenderObject()) {
        final RenderRepaintBoundary boundary => CanvasPixels.of(
          boundary,
          View.of(context).devicePixelRatio,
        ),
        _ => null,
      };

  @override
  void dispose() {
    if (Pipette.source == _capture) Pipette.source = null;
    HardwareKeyboard.instance.removeHandler(_onAnyKey);
    HeldKeys.instance.removeListener(_measureIfShown);
    if (_controller.gradients.isOver == _isOverGradient) {
      _controller.gradients.isOver = null;
    }
    _longPress?.cancel();
    _ui.dispose();
    _gridUi.dispose();
    super.dispose();
  }

  // --- Inserting ----------------------------------------------------------

  /// Position under the pointer in page coordinates, if it is above the canvas.
  Offset? get pastePoint =>
      _pointer == null ? null : _camera.toWorld(_pointer!);

  Rect get visibleRect => _camera.rectToWorld(Offset.zero & _size);

  Offset toWorld(Offset position) => _camera.toWorld(position);

  /// Outlines a layer as if the mouse were on it, `null` nothing.
  void highlight(String? id) => _ui.hoverId = id;

  /// Everything that lies on top of each other at [position], topmost first.
  List<Shape> layersAt(Offset position) => _controller.shownPage == null
      ? const []
      : _pageHitTester.allAt(_camera.toWorld(position));

  // --- Zoom from outside --------------------------------------------------

  double get zoom => _camera.zoom;

  void zoomToFit() => _camera = Camera.fit(_controller.contentBounds, _size);

  void zoomToSelection() {
    final bounds = _controller.selectionBounds;
    if (!bounds.isEmpty) _camera = Camera.fit(bounds, _size);
  }

  /// Moves the selection into view if it is not completely visible already.
  void showSelection() {
    final bounds = _controller.selectionBounds;
    if (bounds.isEmpty || visibleRect.expandToInclude(bounds) == visibleRect) {
      return;
    }
    if (bounds.width > visibleRect.width ||
        bounds.height > visibleRect.height) {
      return zoomToSelection();
    }
    _camera = Camera(
      zoom: _camera.zoom,
      pan: _size.center(Offset.zero) - bounds.center * _camera.zoom,
    );
  }

  /// Brings [point] into view, with room for a thread to the right and below.
  void showComment(Offset point) => _camera = Camera(
    zoom: _camera.zoom,
    pan:
        _size.center(Offset.zero) -
        const Offset(160, 160) -
        point * _camera.zoom,
  );

  void zoomTo(double zoom) => _camera = _camera.zoomedAt(
    _size.center(Offset.zero),
    zoom / _camera.zoom,
  );

  void zoomBy(double factor) =>
      _camera = _camera.zoomedAt(_size.center(Offset.zero), factor);

  /// New file or page: show everything once.
  void _fitIfNeeded(Size size) {
    final shown = (_controller.openings, _controller.page!.id);
    _size = size;
    _controller.snapping.viewSize = size;
    if (size.isEmpty || shown == _fitted) return;
    _fitted = shown;
    _isFitting = true;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      setState(() => _isFitting = false);
      zoomToFit();
    });
  }

  /// Until the page is where it should be, it is not drawn. A large one would
  /// stay in the wrong place for as long as drawing all of it takes.
  bool _isFitting = false;

  // --- Pointer ------------------------------------------------------------

  void _onPointerDown(PointerDownEvent event) {
    if (event.pointer == _textPointer) return;
    PpTextField.commitActive();
    final position = event.localPosition;
    _countFinger(event);
    // The color picker is still open and keeps the focus.
    if (_gradientGripAt(position) case final grip?
        when event.buttons & kPrimaryButton != 0) {
      _begin(_Mode.gradient, position);
      _gradientGrip = grip;
      _controller.gradients.press(grip);
      return;
    }
    _controller.stopTextEditing();
    widget.focusNode.requestFocus();
    _longPress?.cancel();
    // Fingers only touch briefly, a later paste does not refer to that.
    _pointer = event.kind == PointerDeviceKind.touch ? null : position;

    if (event.kind == PointerDeviceKind.touch) {
      _controller.guides.hovered.value = null;
      _touches[event.pointer] = position;
      if (_touches.length == 2) {
        // A tap becomes a gesture: take back what was started.
        _controller.cancelInteraction();
        _controller.paths.cancelSketch();
        _controller.prototype.cancel();
        if (!setEquals(_selectedBefore, _controller.selection)) {
          _controller.select(_selectedBefore);
        }
        _ui.marquee = null;
        _mode = _Mode.pan;
        return;
      }
      if (_touches.length > 2) return;
      if (!_isOnPath) {
        _longPress = Timer(_longPressAfter, () => _openMenu(position));
      }
      if (widget.fingersPan) {
        _begin(_Mode.pan, position);
        return;
      }
    } else if (event.kind == PointerDeviceKind.stylus ||
        event.kind == PointerDeviceKind.invertedStylus) {
      widget.onPen?.call();
    }

    final space = HardwareKeyboard.instance.isLogicalKeyPressed(
      LogicalKeyboardKey.space,
    );
    if (event.buttons & kMiddleMouseButton != 0 || space) {
      _begin(_Mode.pan, position);
      return;
    }
    if (event.buttons & kSecondaryButton != 0) {
      // While drawing, a right click lets go of the line at the pointer.
      _isOnPath ? _controller.paths.leave() : _openMenu(position);
      return;
    }
    if (event.buttons & kPrimaryButton == 0) return;
    if (_controller.tool == EditorTool.comment) {
      _begin(_Mode.comment, position);
      return;
    }
    widget.onPress();
    if (_controller.isReadOnly) return _press(event);
    if (_controller.tool == EditorTool.select &&
        !_isOnPath &&
        widget.focusNode.hasPrimaryFocus &&
        HardwareKeyboard.instance.isLogicalKeyPressed(
          LogicalKeyboardKey.keyZ,
        )) {
      _begin(_Mode.none, position);
      _camera = _camera.zoomedAt(
        position,
        HeldKeys.instance.isAltPressed ? 1 / 1.3 : 1.3,
      );
      return;
    }
    if (_controller.tool == EditorTool.path) {
      if (_interruptPen(event)) return;
      _begin(_Mode.pen, position);
      _controller.paths.penDown(
        _camera.toWorld(position),
        reach: _reach(event.kind),
        fixedAngle: HeldKeys.instance.isShiftPressed,
      );
      return;
    }
    if (_controller.tool == EditorTool.curve) {
      _begin(_Mode.sketch, position);
      _controller.paths.beginSketch(_camera.toWorld(position));
      return;
    }
    if (_controller.tool != EditorTool.select) {
      _begin(_Mode.draw, position);
      _controller.beginDrawing(_camera.toWorld(position));
      return;
    }
    if (_controller.paths.isActive) {
      _pressPath(event);
      return;
    }
    if (_controller.crop.isActive) {
      _cropHit = _cropHitAt(position, event.kind);
      if (_cropHit != null) {
        _begin(_Mode.crop, position);
        return;
      }
      // A click beside it ends cropping and selects as usual.
      _controller.crop.stop();
    }
    if (_controller.grids.isActive && _pressGrid(event)) return;
    if (_prototypeHitAt(position, event.kind) case final hit?) {
      _pressPrototype(hit, position);
      return;
    }
    final handle = _handleAt(position, event.kind);
    if (handle != null) {
      _begin(_Mode.handle, position);
      _handle = handle;
      _controller.beginInteraction();
      return;
    }
    final corner = _rotationCornerAt(position, event.kind);
    if (corner != null) {
      final frame = _controller.selectionFrame!;
      _begin(_Mode.rotate, position);
      _pivot = _camera.toScreen(frame.matrix.apply(frame.rect.center));
      _startAngle = (position - _pivot).direction;
      _ui.rotationCorner = corner;
      _controller.beginInteraction();
      return;
    }
    final guide = _guideAt(position, reach: _isPrecise(event.kind) ? 5 : 14);
    if (guide != null) {
      if (_isDoubleTap(event)) {
        _begin(_Mode.none, position);
        _controller.guides.editing = guide.id;
      } else {
        _begin(_Mode.guide, position);
        _guide = guide;
      }
      return;
    }
    _press(event);
  }

  /// Follows the fingers as long as they could still be tapping.
  void _countFinger(PointerDownEvent event) {
    if (event.kind != PointerDeviceKind.touch) return _tap = null;
    if (_touches.isEmpty) {
      _selectedBefore = {..._controller.selection};
      _tap = (since: event.timeStamp, fingers: {}, at: {});
    }
    _tap?.fingers.add(event.pointer);
    _tap?.at[event.pointer] = event.localPosition;
  }

  /// All fingers are gone. Two that have only tapped undo, three redo.
  void _endTap(PointerUpEvent event) {
    final tap = _tap;
    _tap = null;
    if (tap == null || event.timeStamp - tap.since > _tapTime) return;
    switch (tap.fingers.length) {
      case 2:
        widget.onUndo?.call();
      case 3:
        widget.onRedo?.call();
    }
  }

  /// Guide at this position, if it can be grabbed right now.
  Guide? _guideAt(Offset position, {required double reach}) {
    final guides = _controller.guides;
    final keyboard = HeldKeys.instance;
    if (!guides.canEdit ||
        _controller.tool != EditorTool.select ||
        _controller.paths.isActive ||
        // With Cmd or Ctrl, it is about what lies below.
        keyboard.isCommandPressed) {
      return null;
    }
    return GuideLayer.hitAt(guides.visible, _camera, position, reach: reach);
  }

  CropHit? _cropHitAt(Offset position, PointerDeviceKind kind) =>
      CropOverlay.hitAt(
        _controller,
        position,
        reach: _isPrecise(kind) ? 8 : 18,
      );

  GridHit? _gridHitAt(Offset position, PointerDeviceKind kind) =>
      GridFrame.of(_controller)?.hitAt(
        position,
        selected: _controller.grids.selection,
        precise: _isPrecise(kind),
      );

  /// Whether only the board itself whose grid is open lies at [position].
  bool _isOnGrid(Offset position) =>
      _targetAt(position, deep: true)?.id == _controller.grids.board?.id;

  /// Pressing down while a grid is being edited. `false` ends that, then it
  /// continues as usual.
  bool _pressGrid(PointerDownEvent event) {
    final grids = _controller.grids;
    final position = event.localPosition;
    final hit = _gridHitAt(position, event.kind);
    if (hit == null && !_isOnGrid(position)) {
      grids.stop();
      return false;
    }
    _begin(_Mode.grid, position);
    _gridHit = hit;
    if (hit case CellHit(:final cell)) {
      final keyboard = HeldKeys.instance;
      grids.pick(
        cell.id,
        toggle: keyboard.isCommandPressed,
        range: keyboard.isShiftPressed,
      );
    }
    return true;
  }

  void _beginGridDrag() {
    final grids = _controller.grids;
    final notice = switch (_gridHit) {
      CellSideHit() => grids.beginDrag(moves: true),
      TrackEdgeHit() => grids.beginDrag(moves: false),
      _ => null,
    };
    if (notice == null) return;
    widget.onNotice(notice);
    _mode = _Mode.none;
  }

  void _dragGrid(Offset position) {
    final frame = GridFrame.of(_controller);
    if (frame == null) return;
    final grids = _controller.grids;
    switch (_gridHit) {
      case CellSideHit(:final cell, :final side):
        grids.dragCell(cell, side, frame.toBoard(position));
      case TrackEdgeHit(:final track):
        final way = frame.wayInBoard(position - _down);
        grids.dragEdge(track, track.column ? way.dx : way.dy);
      case TrackHeadHit(:final track):
        _gridUi.drop = (
          index: frame.slotAt(position, column: track.column),
          column: track.column,
        );
      default:
        break;
    }
  }

  void _releaseGrid() {
    final grids = _controller.grids;
    final keyboard = HeldKeys.instance;
    final notice = switch (_gridHit) {
      AddTrackHit(:final column) when !_dragged => grids.addTrack(
        column: column,
      ),
      // With Cmd or Ctrl, the content stays where it is.
      TrackHeadHit(:final track) when _gridUi.drop != null => grids.moveTrack(
        track,
        _gridUi.drop!.index,
        withContent: !keyboard.isCommandPressed,
      ),
      _ => null,
    };
    if (notice != null) widget.onNotice(notice);
    switch (_gridHit) {
      case CellSideHit() when _dragged:
        grids.commitDrag(tr('Edit cell'));
      case TrackEdgeHit(:final track) when _dragged:
        grids.commitDrag(
          tr('Size of {0}', [GridEditor.nameOf(column: track.column)]),
        );
      case TrackHeadHit(:final track, :final onMenu) when !_dragged:
        onMenu ? widget.onMenu(_down, grid: _gridHit) : grids.editing = track;
      default:
        break;
    }
  }

  PrototypeHit? _prototypeHitAt(Offset position, PointerDeviceKind kind) {
    final prototype = _controller.prototype;
    if (!prototype.isActive) return null;
    final overlay = PrototypeOverlay(
      page: _controller.shownPage!,
      selection: _controller.selection,
      editor: prototype,
      camera: _camera,
    );
    final hit = overlay.hitAt(position, reach: _isPrecise(kind) ? 4 : 14);
    overlay.dispose();
    return hit;
  }

  void _pressPrototype(PrototypeHit hit, Offset position) {
    final prototype = _controller.prototype;
    switch (hit) {
      case FlowHit(:final boardId):
        _begin(_Mode.none, position);
        widget.onPlay(boardId);
      case LinkHit(:final shapeId, :final index):
        _controller.select([shapeId]);
        _begin(_Mode.link, position);
        prototype.beginLink(shapeId, index, _camera.toWorld(position));
      case OverlayHit(:final shapeId, :final index):
        _begin(_Mode.overlay, position);
        prototype.beginOverlay(shapeId, index);
    }
  }

  bool get _isOnPath =>
      _controller.paths.isActive || _controller.tool == EditorTool.path;

  /// Radius for catching points and handles, in page coordinates.
  double _reach(PointerDeviceKind kind) =>
      (_isPrecise(kind) ? 8 : 20) / _camera.zoom;

  /// What the mouse currently hits and where a click inserts a point.
  PathHover? _pathHoverAt(PointerHoverEvent event) {
    final paths = _controller.paths;
    final at = _camera.toWorld(event.localPosition);
    final hit = paths.shape == null
        ? null
        : paths.hitAt(at, _reach(event.kind));
    if (hit == null) return null;
    final keyboard = HeldKeys.instance;
    final modified = keyboard.isCommandPressed;
    return (
      hit: hit,
      insertion: switch (hit) {
        SegmentHit(:final ref)
            when _controller.tool == EditorTool.select && !modified =>
          switch (keyboard.isAltPressed
              ? ref
              : keyboard.isShiftPressed
              ? null
              : PathGesture.insertion(paths, ref.from, at, _camera.zoom)) {
            (:final from, :final t) => paths.path.segment(from).at(t),
            null => null,
          },
        _ => null,
      },
    );
  }

  PathGesture _gestureAt(PathHit hit, Offset position, {bool draws = false}) {
    final keyboard = HeldKeys.instance;
    return PathGesture(
      _controller.paths,
      hit,
      _camera.toWorld(position),
      zoom: _camera.zoom,
      adds: keyboard.isShiftPressed,
      alt: keyboard.isAltPressed,
      mod: keyboard.isCommandPressed,
      draws: draws,
    );
  }

  /// With the pen too, handles can be dragged and, with Alt, Cmd or Ctrl,
  /// points and lines changed.
  bool _interruptPen(PointerDownEvent event) {
    final paths = _controller.paths;
    final keyboard = HeldKeys.instance;
    final hit = paths.shape == null
        ? null
        : paths.hitAt(_camera.toWorld(event.localPosition), _reach(event.kind));
    if (hit == null ||
        !PathGesture.interruptsPen(
          hit,
          modified: keyboard.isAltPressed || keyboard.isCommandPressed,
        )) {
      return false;
    }
    _begin(_Mode.nodes, event.localPosition);
    _pathGesture = _gestureAt(hit, event.localPosition, draws: true);
    return true;
  }

  /// Pressing down while the points of a path are being edited.
  void _pressPath(PointerDownEvent event) {
    final paths = _controller.paths;
    final position = event.localPosition;
    final keyboard = HeldKeys.instance;
    final hit = paths.hitAt(_camera.toWorld(position), _reach(event.kind));
    _leavesPath = _isDoubleTap(event);
    // Without a keyboard there is no Alt and Cmd, a double tap makes the change
    // there.
    if (_leavesPath && event.kind != PointerDeviceKind.mouse) {
      switch (hit) {
        case NodeHit(:final ref):
          paths.toggleCurve(ref);
        case SegmentHit(:final ref):
          paths.insertAt(ref);
        case _:
          paths.stop();
      }
      return _begin(_Mode.none, position);
    }
    if (hit != null) {
      _begin(_Mode.nodes, position);
      _pathGesture = _gestureAt(hit, position);
      return;
    }
    _begin(_Mode.nodeMarquee, position);
    final changes = keyboard.isShiftPressed || keyboard.isAltPressed;
    _pathBase = changes ? paths.selection : null;
    if (!changes) paths.select(const {});
  }

  bool _isDoubleTap(PointerDownEvent event) {
    final position = event.localPosition;
    final result =
        event.timeStamp - _lastTapTime < _doubleTap &&
        (position - _lastTapPosition).distance <
            (_isPrecise(event.kind) ? 8 : 24);
    _lastTapTime = event.timeStamp;
    _lastTapPosition = position;
    return result;
  }

  int? _rotationCornerAt(Offset position, PointerDeviceKind kind) {
    final frame = _controller.selectionFrame;
    if (frame == null ||
        !_controller.canRotateSelection ||
        // Scaling with content measures at the bounds, rotation would distort
        // that.
        _controller.scalesContent) {
      return null;
    }
    return OverlayPainter.rotationCornerAt(
      frame,
      _camera,
      position,
      _isPrecise(kind) ? 22 : 32,
    );
  }

  static bool _isPrecise(PointerDeviceKind kind) =>
      kind == PointerDeviceKind.mouse || kind == PointerDeviceKind.trackpad;

  /// The menu applies to the selection. If the pointer is beside it, it changes
  /// first.
  void _openMenu(Offset position) {
    _longPress?.cancel();
    if (!mounted || _controller.page == null) return;
    _controller.cancelInteraction();
    _reset();
    if (_controller.isReadOnly) return widget.onMenu(position);
    if (_controller.tool != EditorTool.select) {
      _controller.tool = EditorTool.select;
    }
    final grids = _controller.grids;
    if (grids.isActive) {
      final hit = _gridHitAt(position, PointerDeviceKind.mouse);
      switch (hit) {
        case CellHit(:final cell) || CellSideHit(:final cell):
          if (!grids.selection.contains(cell.id)) grids.pick(cell.id);
          widget.onMenu(position, grid: hit);
          return;
        case TrackHeadHit():
          widget.onMenu(position, grid: hit);
          return;
        case null when !_isOnGrid(position):
          grids.stop();
        default:
          return;
      }
    }
    if (_guideAt(position, reach: 8) case final guide?) {
      widget.onMenu(position, guide: guide);
      return;
    }
    if (!_isInSelection(position)) {
      final target = _targetAt(position);
      _controller.select([?target?.id]);
    }
    widget.onMenu(position);
  }

  GradientGrip? _gradientGripAt(Offset position) =>
      switch (_controller.gradients.handles) {
        final handles? => OverlayPainter.gradientGripAt(
          handles,
          _camera,
          position,
        ),
        _ => null,
      };

  bool _isOverGradient(Offset global) {
    final box = context.findRenderObject();
    if (box is! RenderBox || !box.hasSize) return false;
    final position = box.globalToLocal(global);
    return box.size.contains(position) && _gradientGripAt(position) != null;
  }

  /// Whether [position] is within the frame around the selection. That of a
  /// line is wide enough to grab it.
  bool _isInSelection(Offset position) {
    final frame = _controller.selectionFrame;
    if (frame == null) return false;
    final least = 10 / _camera.zoom;
    return Rect.fromCenter(
      center: frame.rect.center,
      width: math.max(frame.rect.width, least),
      height: math.max(frame.rect.height, least),
    ).contains(frame.matrix.inverted().apply(_camera.toWorld(position)));
  }

  ResizeHandle? _handleAt(Offset position, PointerDeviceKind kind) {
    final frame = _controller.selectionFrame;
    if (frame == null || !_controller.canResizeSelection) return null;
    return OverlayPainter.handleAt(
      frame,
      _camera,
      position,
      _isPrecise(kind) ? 8 : 18,
    );
  }

  void _begin(_Mode mode, Offset position) {
    _mode = mode;
    _dragged = false;
    _down = position;
    _last = position;
  }

  void _press(PointerDownEvent event) {
    final position = event.localPosition;
    final keyboard = HeldKeys.instance;
    final additive = keyboard.isShiftPressed;
    final deep = keyboard.isCommandPressed;
    final doubleTap = _isDoubleTap(event);

    _begin(_Mode.pressed, position);
    final target = _targetAt(position, descend: doubleTap, deep: deep);
    if (doubleTap &&
        target != null &&
        _isOnlySelected(target) &&
        !_controller.isReadOnly &&
        _edit(target)) {
      _mode = _Mode.none;
      return;
    }
    _pressedOn = target;
    _collapseOnRelease = false;
    final selected = _controller.selectedShapes;
    if (!(doubleTap && target != null) &&
        !additive &&
        !deep &&
        !_controller.selection.contains(target?.id) &&
        !selected.every((shape) => shape.blocked) &&
        _isInSelection(position)) {
      // Within its frame, dragging moves the selection, whatever is in front
      // of it. Only a click without dragging is about what is there.
      _pressedOn = selected.first;
      _clicked = target;
      return;
    }
    if (target == null) {
      if (!additive) _controller.select(const []);
      return;
    }
    if (additive) {
      _dropsOnRelease = _controller.selection.contains(target.id);
      if (!_dropsOnRelease) _controller.select([target.id], toggle: true);
    } else if (_controller.selection.contains(target.id)) {
      // Only reduce a multiple selection when releasing, otherwise it could not
      // be moved together.
      _collapseOnRelease = _controller.selection.length > 1;
    } else {
      _controller.select([target.id]);
    }
  }

  void _tapOn(Shape? target) {
    final adds = HeldKeys.instance.isShiftPressed;
    if (adds && target == null) return;
    _controller.select([?target?.id], toggle: adds);
  }

  /// Starts what a double click on [target] opens. `false` if there is nothing.
  bool _edit(Shape target) {
    if (target.type == ShapeType.text) {
      _controller.startTextEditing(target.id);
    } else if (PathEditor.blocker(target) == null) {
      _controller.paths.start(target.id);
    } else if (target.children.isEmpty && ImageCropper.canCrop(target)) {
      _controller.crop.start(target.id);
    } else if (_gridAround(target) case final grid?) {
      _controller.grids.start(grid.id);
    } else {
      return false;
    }
    return true;
  }

  /// Grid that a double click on [target] is about. What can be edited itself
  /// does not count.
  Shape? _gridAround(Shape target) {
    if (!target.isContainer) return null;
    final grid = [
      target,
      ...?_controller.page?.ancestorsOf(target.id),
    ].where((shape) => shape.isGrid).firstOrNull;
    return grid == null || grid.blocked ? null : grid;
  }

  bool _isOnlySelected(Shape shape) =>
      _controller.selection.length == 1 &&
      _controller.selection.contains(shape.id);

  Shape? _targetAt(Offset position, {bool descend = false, bool deep = false}) {
    final page = _controller.shownPage;
    if (page == null) return null;
    for (final id
        in _controller.shows(ViewFlag.boardNames)
            ? page.root.children.reversed
            : const <String>[]) {
      final board = page[id];
      if (board == null || board.hidden || board.type != ShapeType.frame) {
        continue;
      }
      if (OverlayPainter.titleRect(
            board,
            _camera,
            lifted: id == _controller.grids.board?.id,
          )?.contains(position) ??
          false) {
        return board;
      }
    }
    final tester = _pageHitTester;
    return tester.target(
      tester.chainAt(_camera.toWorld(position)),
      selection: _controller.selection,
      descend: descend,
      deep: deep,
    );
  }

  void _onPointerMove(PointerMoveEvent event) {
    final position = event.localPosition;
    if (_tap?.at[event.pointer] case final from?
        when (position - from).distance > 8) {
      _tap = null;
    }
    if (event.kind == PointerDeviceKind.touch && _touches.length >= 2) {
      _pinch(event.pointer, position);
      return;
    }
    if (_touches.containsKey(event.pointer)) _touches[event.pointer] = position;
    if (_pointer != null) _pointer = position;
    if ((position - _down).distance > 8) _longPress?.cancel();

    if (_mode == _Mode.pressed) {
      // Pen and finger shake more than a mouse.
      final slop = event.kind == PointerDeviceKind.mouse ? 3 : 8;
      if ((position - _down).distance < slop) return;
      if (_pressedOn != null &&
          _controller.selection.contains(_pressedOn!.id)) {
        if (_controller.isReadOnly) {
          _mode = _Mode.none;
          return;
        }
        _mode = _Mode.move;
        if (HeldKeys.instance.isAltPressed) {
          _copiedFrom = _controller.selectionBounds;
          final notice = _controller.beginDuplicateDrag();
          if (notice != null) widget.onNotice(notice);
          if (!_controller.isInteracting) {
            // None of it can be copied, so do not move anything either.
            _mode = _Mode.none;
            return;
          }
          _pressedOn = _controller.selectedShapes.firstOrNull ?? _pressedOn;
          _copying = true;
        }
        _controller.beginInteraction();
      } else {
        final keyboard = HeldKeys.instance;
        _mode = _Mode.marquee;
        _marquee = (
          base: {if (keyboard.isShiftPressed) ..._controller.selection},
          removes: keyboard.isShiftPressed && keyboard.isCommandPressed,
        );
      }
      _ui.hoverId = null;
    }

    if (_mode == _Mode.draw ||
        _mode == _Mode.handle ||
        _mode == _Mode.rotate ||
        _mode == _Mode.gradient ||
        _mode == _Mode.pen ||
        _mode == _Mode.link ||
        _mode == _Mode.overlay ||
        _mode == _Mode.guide ||
        _mode == _Mode.crop ||
        _mode == _Mode.grid ||
        _mode == _Mode.nodes) {
      final slop = event.kind == PointerDeviceKind.mouse ? 3 : 8;
      if (!_dragged && (position - _down).distance < slop) return;
      if (_mode == _Mode.guide && !_dragged) {
        _controller.guides.grab(_guide!, _camera.toWorld(_down));
      }
      if (_mode == _Mode.crop && !_dragged) _controller.crop.begin();
      if (_mode == _Mode.grid && !_dragged) _beginGridDrag();
      if (_mode == _Mode.nodes && !_dragged) _pathGesture?.start();
      _dragged = true;
      _ui.hoverId = null;
    }

    switch (_mode) {
      case _Mode.draw:
        final keyboard = HeldKeys.instance;
        _controller.drawTo(
          _camera.toWorld(position),
          square: keyboard.isShiftPressed,
          fromCenter: keyboard.isAltPressed,
          snap: true,
        );
      case _Mode.handle:
        // Escape has ended the dragging, the button is still pressed.
        if (!_controller.isInteracting) break;
        final keyboard = HeldKeys.instance;
        final snapping = _controller.snapping;
        _controller.dragHandleBy(
          _handle!,
          snapping.handleBy(_handle!, (position - _down) / _camera.zoom),
          keepRatio: keyboard.isShiftPressed,
          fromCenter: keyboard.isAltPressed,
        );
        snapping.markAround(_controller.selectionFrame?.rect);
      case _Mode.gradient:
        _controller.gradients.dragTo(_gradientGrip!, _camera.toWorld(position));
      case _Mode.rotate:
        if (!_controller.isInteracting) break;
        final degrees = _rotationAngle(position);
        _controller.dragRotationBy(degrees);
        final shapes = _controller.selectedShapes;
        final shown = shapes.length == 1
            ? shapes.single.rotation
            : (degrees % 360).abs();
        _ui.badge = (at: position, text: '${formatNumber(shown)}°');
      case _Mode.pan:
        _camera = _camera.panned(position - _last);
      case _Mode.move:
        if (!_controller.isInteracting) break;
        _controller.dragSelectionBy(
          _controller.snapping.moveBy(
            (position - _down) / _camera.zoom,
            straight: HeldKeys.instance.isShiftPressed,
          ),
          pointer: _camera.toWorld(position),
        );
        _measure();
        // Highlight the new board as soon as the selection has moved there.
        final parentId = _controller.page?[_pressedOn!.id]?.parentId;
        _ui.hoverId = parentId == _pressedOn!.parentId || parentId == kRootId
            ? null
            : parentId;
      case _Mode.marquee:
        final rect = Rect.fromPoints(_down, position);
        _ui.marquee = rect;
        final hits = _pageHitTester.within(_camera.rectToWorld(rect));
        final (:base, :removes) = _marquee;
        _controller.select(
          removes ? base.difference(hits) : {...base, ...hits},
        );
      case _Mode.pen:
        final keyboard = HeldKeys.instance;
        _controller.paths.penDrag(
          _camera.toWorld(position),
          fixedAngle: keyboard.isShiftPressed,
          alone: keyboard.isAltPressed,
        );
      case _Mode.sketch:
        _controller.paths.sketchTo(_camera.toWorld(position));
      case _Mode.nodes:
        _dragPath(position);
      case _Mode.nodeMarquee:
        final rect = Rect.fromPoints(_down, position);
        _ui.marquee = rect;
        _controller.paths.selectWithin(
          _camera.rectToWorld(rect),
          base: _pathBase,
          removes: HeldKeys.instance.isAltPressed,
        );
      case _Mode.link:
        _controller.prototype.moveLink(_camera.toWorld(position));
      case _Mode.overlay:
        _controller.prototype.moveOverlay((position - _last) / _camera.zoom);
      case _Mode.crop:
        _dragCrop((position - _down) / _camera.zoom);
      case _Mode.grid:
        _dragGrid(position);
      case _Mode.guide:
        _controller.guides.dragTo(_camera.toWorld(position));
      case _Mode.none:
      case _Mode.comment:
      case _Mode.pressed:
        break;
    }
    _last = position;
  }

  void _dragCrop(Offset delta) {
    if (!_controller.isInteracting) return;
    final crop = _controller.crop;
    switch (_cropHit) {
      case CropFrameHit(:final handle):
        crop.dragFrame(
          handle,
          delta,
          keepRatio: HeldKeys.instance.isShiftPressed,
        );
      case CropCornerHit(:final handle):
        crop.scale(handle, delta);
      case CropImageHit():
        crop.pan(delta);
      case null:
        break;
    }
  }

  void _dragPath(Offset position) {
    final keyboard = HeldKeys.instance;
    _controller.beginInteraction();
    _pathGesture?.drag(
      _camera.toWorld(position),
      alt: keyboard.isAltPressed,
      mod: keyboard.isCommandPressed,
      fixed: keyboard.isShiftPressed,
    );
  }

  void _releasePath() {
    if (_leavesPath && !_dragged) return _controller.paths.stop();
    final gesture = _pathGesture;
    if (gesture == null) return;
    if (!_dragged) {
      final notice = gesture.tap();
      if (notice != null) widget.onNotice(notice);
      return;
    }
    gesture.drop();
    _controller.commitInteraction(
      gesture.label,
      mergeKey: gesture.mergeKey,
      continues: true,
    );
  }

  /// Angle since pressing down in whole degrees. With Shift in steps of 15,
  /// with Cmd/Ctrl of 45, as in Penpot.
  double _rotationAngle(Offset position) {
    final keyboard = HeldKeys.instance;
    final degrees =
        ((position - _pivot).direction - _startAngle) * 180 / math.pi;
    final step = keyboard.isCommandPressed
        ? 45
        : keyboard.isShiftPressed
        ? 15
        : 1;
    return (degrees / step).roundToDouble() * step;
  }

  void _pinch(int pointer, Offset position) {
    if (!_touches.containsKey(pointer)) return;
    final ids = _touches.keys.take(2).toList();
    final a0 = _touches[ids[0]]!;
    final b0 = _touches[ids[1]]!;
    _touches[pointer] = position;
    final a1 = _touches[ids[0]]!;
    final b1 = _touches[ids[1]]!;
    final from = (a0 + b0) / 2;
    final to = (a1 + b1) / 2;
    final d0 = (a0 - b0).distance;
    final d1 = (a1 - b1).distance;
    _camera = _camera.panned(to - from).zoomedAt(to, d0 < 1 ? 1 : d1 / d0);
  }

  void _onPointerUp(PointerUpEvent event) {
    _longPress?.cancel();
    final touch = _touches.remove(event.pointer) != null;
    if (_touches.isEmpty) _endTap(event);
    if (touch && _touches.isNotEmpty) {
      // The remaining finger continues to move the visible part, without a
      // jump.
      _begin(_Mode.pan, _touches.values.first);
      return;
    }
    if (touch &&
        !_dragged &&
        (_mode == _Mode.rotate || _mode == _Mode.handle)) {
      // A finger needs so much room to grab them that they lie above what is
      // beside a small selection. A tap is about that.
      _controller.cancelInteraction();
      _tapOn(_targetAt(event.localPosition));
    } else if (_mode == _Mode.move) {
      _controller.commitInteraction(_copying ? tr('Duplicate') : tr('Move'));
      _ui.hoverId = null;
    } else if (_mode == _Mode.rotate) {
      _controller.commitInteraction(tr('Rotate'));
    } else if (_mode == _Mode.handle) {
      _controller.commitInteraction(tr('Scale'));
    } else if (_mode == _Mode.gradient) {
      _controller.gradients.release(_gradientGrip!);
    } else if (_mode == _Mode.draw) {
      _controller.finishDrawing(dragged: _dragged);
    } else if (_mode == _Mode.pen) {
      _controller.paths.penUp();
    } else if (_mode == _Mode.sketch) {
      _controller.paths.finishSketch(tolerance: 1.5 / _camera.zoom);
    } else if (_mode == _Mode.nodes || _mode == _Mode.nodeMarquee) {
      _releasePath();
    } else if (_mode == _Mode.link) {
      _controller.prototype.finishLink(moved: _dragged);
    } else if (_mode == _Mode.overlay) {
      _controller.prototype.finishOverlay(moved: _dragged);
    } else if (_mode == _Mode.crop) {
      if (_dragged) _controller.crop.commit();
    } else if (_mode == _Mode.comment) {
      if (!_dragged) widget.onComment(_camera.toWorld(_down));
    } else if (_mode == _Mode.grid) {
      _releaseGrid();
    } else if (_mode == _Mode.guide) {
      final guides = _controller.guides;
      final draft = guides.draft;
      // Without a mouse above it, the touch bar needs to know which one it is
      // about.
      if (touch && !_dragged) guides.hovered.value = _guide?.id;
      guides.drop(
        keep: draft != null && GuideLayer.isInside(draft, _camera, _size),
      );
    } else if (_mode == _Mode.pressed && _dropsOnRelease) {
      _controller.select([_pressedOn!.id], toggle: true);
    } else if (_mode == _Mode.pressed) {
      final chosen = _clicked ?? (_collapseOnRelease ? _pressedOn : null);
      if (chosen != null) _controller.select([chosen.id]);
    }
    _reset();
  }

  void _onPointerCancel(PointerCancelEvent event) {
    _longPress?.cancel();
    _touches.remove(event.pointer);
    _controller.cancelInteraction();
    _controller.paths.cancelSketch();
    _controller.prototype.cancel();
    _reset();
  }

  void _reset() {
    _mode = _Mode.none;
    _handle = null;
    _pathGesture = null;
    _pathBase = null;
    _leavesPath = false;
    _guide = null;
    _cropHit = null;
    _gridHit = null;
    _gridUi.drop = null;
    _pressedOn = null;
    _clicked = null;
    _collapseOnRelease = false;
    _dropsOnRelease = false;
    _copying = false;
    _copiedFrom = null;
    _measure();
    _ui
      ..marquee = null
      ..rotationCorner = null
      ..badge = null;
  }

  /// Decides whether and to where distances are currently visible.
  void _measure() {
    final pointer = _pointer;
    final keyboard = HeldKeys.instance;
    // A finger leaves no pointer behind, then it is about the board around the
    // selection.
    final alt =
        keyboard.isAltPressed &&
        (pointer != null || keyboard.isHeld(HeldKey.alt));
    final free =
        _controller.tool == EditorTool.select &&
        _controller.selection.isNotEmpty &&
        _controller.editingTextId == null &&
        !_isOnPath &&
        !_controller.crop.isActive &&
        !_controller.grids.isActive;
    final idle = _mode == _Mode.none || _mode == _Mode.pressed;
    _ui.measure(
      on:
          free &&
          (idle ? alt || widget.inspecting : _mode == _Mode.move && alt),
      target: free && idle && pointer != null ? _measuredAt(pointer) : null,
      copiedFrom: _mode == _Mode.move ? _copiedFrom : null,
    );
  }

  /// The lowest element of the hierarchy at [position] that neither belongs to
  /// the selection nor contains it.
  String? _measuredAt(Offset position) {
    final page = _controller.shownPage;
    if (page == null) return null;
    final own = {
      for (final id in _controller.selection) ...[
        id,
        for (final above in page.ancestorsOf(id)) above.id,
      ],
    };
    return _pageHitTester
        .chainAt(_camera.toWorld(position))
        .where((shape) => !own.contains(shape.id))
        .lastOrNull
        ?.id;
  }

  void _reportPointer(PointerEvent event) =>
      widget.onPointer?.call(_camera.toWorld(event.localPosition));

  void _onHover(PointerHoverEvent event) {
    _pointer = event.localPosition;
    if (_controller.page == null) return;
    _measure();
    _controller.guides.hovered.value = null;
    final grip = _gradientGripAt(event.localPosition);
    _ui.gradientGrip = grip;
    if (grip != null) {
      _ui
        ..hoverId = null
        ..rotationCorner = null
        ..cursor = switch (grip.part) {
          GradientPart.stop || GradientPart.line => SystemMouseCursors.click,
          _ => SystemMouseCursors.grab,
        };
      return;
    }
    if (_controller.isReadOnly) {
      _ui.hoverId = _targetAt(event.localPosition)?.id;
      return;
    }
    if (_controller.tool != EditorTool.select) {
      _ui
        ..hoverId = null
        ..rotationCorner = null
        ..pathHover = _pathHoverAt(event)
        ..cursor = _ui.pathHover?.hit is HandleHit
            ? SystemMouseCursors.move
            : SystemMouseCursors.precise;
      _controller.paths.hoverAt(
        _camera.toWorld(event.localPosition),
        fixedAngle: HeldKeys.instance.isShiftPressed,
      );
      return;
    }
    if (_controller.paths.isActive) {
      final hover = _pathHoverAt(event);
      _ui
        ..hoverId = null
        ..rotationCorner = null
        ..pathHover = hover
        ..cursor = switch (hover) {
          null => SystemMouseCursors.basic,
          (hit: _, insertion: Offset()) => SystemMouseCursors.precise,
          (hit: HandleHit(), insertion: _) => SystemMouseCursors.move,
          (:final hit, insertion: _) when _controller.paths.isPicked(hit) =>
            SystemMouseCursors.move,
          _ => SystemMouseCursors.click,
        };
      return;
    }
    if (_controller.crop.isActive) {
      final frame = _controller.selectionFrame;
      _ui
        ..hoverId = null
        ..rotationCorner = null
        ..cursor = switch (_cropHitAt(event.localPosition, event.kind)) {
          CropFrameHit(:final handle) || CropCornerHit(:final handle)
              when frame != null =>
            OverlayPainter.cursorFor(handle, frame),
          CropImageHit() => SystemMouseCursors.move,
          _ => SystemMouseCursors.basic,
        };
      return;
    }
    if (_controller.grids.isActive) {
      final hit = _gridHitAt(event.localPosition, event.kind);
      _gridUi.hover = hit;
      if (hit != null || _isOnGrid(event.localPosition)) {
        _ui
          ..hoverId = null
          ..rotationCorner = null
          ..cursor = _gridCursor(hit);
        return;
      }
    }
    if (_prototypeHitAt(event.localPosition, event.kind) case final hit?) {
      _ui
        ..hoverId = hit is FlowHit ? hit.boardId : null
        ..rotationCorner = null
        ..cursor = hit is OverlayHit
            ? SystemMouseCursors.move
            : SystemMouseCursors.click;
      return;
    }
    final handle = _handleAt(event.localPosition, event.kind);
    if (handle != null) {
      _ui
        ..hoverId = null
        ..rotationCorner = null
        ..cursor = OverlayPainter.cursorFor(
          handle,
          _controller.selectionFrame!,
        );
      return;
    }
    final corner = _rotationCornerAt(event.localPosition, event.kind);
    if (corner != null) {
      _ui
        ..hoverId = null
        ..rotationCorner = corner
        ..cursor = SystemMouseCursors.grab;
      return;
    }
    if (_guideAt(event.localPosition, reach: 5) case final guide?) {
      _controller.guides.hovered.value = guide.id;
      _ui
        ..hoverId = null
        ..rotationCorner = null
        ..cursor = guide.isVertical
            ? SystemMouseCursors.resizeLeftRight
            : SystemMouseCursors.resizeUpDown;
      return;
    }
    _ui
      ..rotationCorner = null
      ..hoverId = _targetAt(event.localPosition)?.id
      ..cursor = SystemMouseCursors.basic;
  }

  MouseCursor _gridCursor(GridHit? hit) {
    final board = _controller.grids.board!;
    MouseCursor resize(ResizeHandle handle) => OverlayPainter.cursorFor(
      handle,
      SelectionFrame(board.selrect, board.matrix),
    );
    return switch (hit) {
      CellSideHit(side: CellSide.left || CellSide.right) => resize(
        ResizeHandle.right,
      ),
      CellSideHit() => resize(ResizeHandle.bottom),
      TrackEdgeHit(:final track) => resize(
        track.column ? ResizeHandle.right : ResizeHandle.bottom,
      ),
      TrackHeadHit(onMenu: false) => SystemMouseCursors.grab,
      TrackHeadHit() || AddTrackHit() => SystemMouseCursors.click,
      _ => SystemMouseCursors.basic,
    };
  }

  // --- Mouse wheel and trackpad ------------------------------------------

  void _onSignal(PointerSignalEvent event) {
    final position = event.localPosition;
    if (event is PointerScaleEvent) {
      // Pinch on the trackpad in the browser.
      _camera = _camera.zoomedAt(position, event.scale);
    } else if (event is PointerScrollEvent) {
      final keyboard = HeldKeys.instance;
      final delta = event.scrollDelta;
      if (keyboard.isCommandPressed) {
        _camera = _camera.zoomedAt(position, delta.dy > 0 ? 1 / 1.15 : 1.15);
      } else if (keyboard.isShiftPressed && delta.dx == 0) {
        _camera = _camera.panned(Offset(-delta.dy, 0));
      } else {
        _camera = _camera.panned(-delta);
      }
    }
  }

  void _onPanZoomStart(PointerPanZoomStartEvent event) => _trackpadScale = 1;

  void _onPanZoomUpdate(PointerPanZoomUpdateEvent event) {
    final factor = event.scale / _trackpadScale;
    _trackpadScale = event.scale;
    _camera = _camera
        .panned(event.localPanDelta)
        .zoomedAt(event.localPosition, factor);
  }

  @override
  Widget build(BuildContext context) {
    final page = _controller.shownPage;
    if (page == null) return const SizedBox.expand();
    final editing = _controller.editingTextId;
    final paths = _controller.paths;
    final onPath = paths.isActive || paths.sketch != null;
    return LayoutBuilder(
      builder: (context, constraints) {
        _fitIfNeeded(constraints.biggest);
        return Listener(
          behavior: HitTestBehavior.opaque,
          onPointerDown: _onPointerDown,
          onPointerMove: (event) {
            _reportPointer(event);
            _onPointerMove(event);
          },
          onPointerUp: _onPointerUp,
          onPointerCancel: _onPointerCancel,
          onPointerHover: (event) {
            _reportPointer(event);
            _onHover(event);
          },
          onPointerSignal: _onSignal,
          onPointerPanZoomStart: _onPanZoomStart,
          onPointerPanZoomUpdate: _onPanZoomUpdate,
          child: ListenableBuilder(
            listenable: _ui,
            builder: (context, child) => MouseRegion(
              cursor: _ui.cursor,
              onExit: (_) {
                _pointer = null;
                _measure();
                _controller.paths.hoverAt(null);
                _controller.guides.hovered.value = null;
                _gridUi.hover = null;
                _ui
                  ..hoverId = null
                  ..pathHover = null
                  ..gradientGrip = null
                  ..rotationCorner = null;
              },
              child: child,
            ),
            child: ColoredBox(
              color: pageColor(page),
              child: Visibility.maintain(
                visible: !_isFitting,
                child: Stack(
                  fit: StackFit.expand,
                  children: [
                    KeyedSubtree(
                      key: _sheet,
                      child: widget.renderer.buildView(
                        page: page,
                        camera: _controller.camera,
                        skipId: editing,
                      ),
                    ),
                    if (_controller.shows(ViewFlag.pixelGrid))
                      CustomPaint(
                        painter: PixelGridPainter(
                          camera: _controller.camera,
                          color: PixelGridPainter.colorOf(
                            page,
                            PpTheme.of(context).colors,
                          ),
                        ),
                      ),
                    if (_controller.shows(ViewFlag.guides))
                      CustomPaint(
                        painter: BoardGridPainter(
                          page: page,
                          camera: _controller.camera,
                        ),
                      ),
                    CustomPaint(
                      painter: OverlayPainter(
                        page: page,
                        selection: _controller.selection,
                        camera: _controller.camera,
                        ui: _ui,
                        theme: PpTheme.of(context),
                        frame: _controller.selectionFrame,
                        gradient: _controller.gradients.handles,
                        pathOverlay: onPath ? PathOverlay.of(paths) : null,
                        gridId: _controller.grids.board?.id,
                        showHandles:
                            editing == null &&
                            !onPath &&
                            !_controller.crop.isActive &&
                            !_controller.grids.isActive &&
                            _controller.canResizeSelection,
                        showNames: _controller.shows(ViewFlag.boardNames),
                        // Under “Inspect” the sizes are already there.
                        showSize:
                            editing == null &&
                            !widget.inspecting &&
                            !onPath &&
                            !_controller.grids.isActive,
                      ),
                    ),
                    CustomPaint(
                      painter: MeasurePainter(
                        page: page,
                        selection: _controller.selection,
                        camera: _controller.camera,
                        state: _ui,
                        theme: PpTheme.of(context),
                      ),
                    ),
                    if (!_controller.snapping.marks.isEmpty)
                      CustomPaint(
                        painter: SnapPainter(
                          marks: _controller.snapping.marks,
                          camera: _controller.camera,
                          theme: PpTheme.of(context),
                        ),
                      ),
                    if (_controller.prototype.isActive && !onPath)
                      CustomPaint(
                        painter: PrototypePainter(
                          page: page,
                          selection: _controller.selection,
                          editor: _controller.prototype,
                          camera: _controller.camera,
                          theme: PpTheme.of(context),
                        ),
                      ),
                    if (_controller.crop.isActive)
                      CropOverlay(controller: _controller),
                    if (_controller.grids.isActive)
                      GridOverlay(
                        controller: _controller,
                        ui: _gridUi,
                        onPointer: (pointer) => _textPointer = pointer,
                      ),
                    if (editing != null)
                      Positioned(
                        left: 0,
                        top: 0,
                        child: CanvasTextEditor(
                          key: ValueKey(editing),
                          controller: _controller,
                          shapeId: editing,
                          viewportSize: constraints.biggest,
                          onPointer: (pointer) => _textPointer = pointer,
                          onLeave: widget.focusNode.requestFocus,
                        ),
                      ),
                  ],
                ),
              ),
            ),
          ),
        );
      },
    );
  }
}
