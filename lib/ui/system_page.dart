import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter/gestures.dart';
import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';

/// A web page that the system draws. On Windows and Linux, Flutter has no way
/// to fit one in. So it lies above the view of Flutter as a window of its own
/// and follows the place of this widget.
///
/// Nothing of the app can be drawn above it. While a menu or a dialog is open,
/// a picture of the page takes its place.
///
/// The counterparts are `windows/runner/plugin_page.cpp` and
/// `linux/runner/plugin_page.cc`.
class SystemPage extends StatefulWidget {
  const SystemPage({
    super.key,
    required this.options,
    required this.onCreated,
    required this.problem,
  });

  static const MethodChannel channel = MethodChannel('punktir/plugin_pages');

  static int _last = 0;

  /// What the counterpart has to know about the page.
  final Map<String, Object?> options;

  /// Gets the number of the page, it belongs to the name of its own channel.
  final ValueChanged<int> onCreated;

  /// Shown instead if the system has nothing to show web pages with.
  final WidgetBuilder problem;

  @override
  State<SystemPage> createState() => _SystemPageState();
}

class _SystemPageState extends State<SystemPage> {
  final int _id = ++SystemPage._last;
  bool _isThere = false;
  bool _isMissing = false;

  /// Its tab is in front.
  bool _isShown = true;

  /// Something of the app is open above it.
  bool _isCovered = false;

  /// The picture that takes the place of the page.
  MemoryImage? _still;

  ({Rect rect, bool isVisible})? _place;

  @override
  void initState() {
    super.initState();
    GestureBinding.instance.pointerRouter.addGlobalRoute(_onPointer);
    WidgetsBinding.instance.addPostFrameCallback(_follow);
    unawaited(_create());
  }

  Future<void> _create() async {
    // Before the page, so that none of its messages gets lost.
    widget.onCreated(_id);
    try {
      await SystemPage.channel.invokeMethod<void>('create', {
        'id': _id,
        ...widget.options,
      });
    } on Exception catch (error) {
      debugPrint('Page: $error');
      if (mounted) setState(() => _isMissing = true);
      return;
    }
    if (!mounted) return;
    _isThere = true;
    _update();
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _isShown = TickerMode.valuesOf(context).enabled;
    final isCovered = !(ModalRoute.isCurrentOf(context) ?? true);
    if (isCovered == _isCovered) return;
    _isCovered = isCovered;
    if (isCovered) {
      unawaited(_cover());
    } else {
      // The page comes back first, otherwise there would be a gap.
      _update();
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted && !_isCovered) setState(() => _still = null);
      });
    }
  }

  /// The page only goes once its picture is there.
  Future<void> _cover() async {
    if (!_isThere) return;
    final bytes = await _call<Uint8List>('picture', _id);
    if (!mounted || !_isCovered) return;
    if (bytes != null) {
      final image = MemoryImage(bytes);
      await precacheImage(image, context);
      if (!mounted || !_isCovered) return;
      setState(() => _still = image);
      await WidgetsBinding.instance.endOfFrame;
      if (!mounted || !_isCovered) return;
    }
    _place = (rect: _place?.rect ?? Rect.zero, isVisible: false);
    _send();
  }

  /// Its place can change without this widget being built again, for example
  /// while someone drags the window around it.
  void _follow(Duration _) {
    if (!mounted) return;
    WidgetsBinding.instance.addPostFrameCallback(_follow);
    _update();
  }

  void _update() {
    final box = context.findRenderObject();
    if (!_isThere || box is! RenderBox || !box.attached || !box.hasSize) return;
    final place = (
      rect: box.localToGlobal(Offset.zero) & box.size,
      // While it is covered, `_cover` decides when it goes.
      isVisible: _isShown && (!_isCovered || (_place?.isVisible ?? false)),
    );
    if (place == _place) return;
    _place = place;
    _send();
  }

  void _send() {
    final (:rect, :isVisible) = _place!;
    unawaited(
      _call<void>('place', {
        'id': _id,
        'x': rect.left,
        'y': rect.top,
        'width': rect.width,
        'height': rect.height,
        'visible': isVisible,
      }),
    );
  }

  /// A click in the app takes the keyboard back from the page.
  void _onPointer(PointerEvent event) {
    if (event is PointerDownEvent && _isThere) {
      unawaited(_call<void>('keyboard'));
    }
  }

  static Future<T?> _call<T>(String method, [Object? values]) async {
    try {
      return await SystemPage.channel.invokeMethod<T>(method, values);
    } on Exception catch (error) {
      debugPrint('Page: $error');
      return null;
    }
  }

  @override
  void dispose() {
    GestureBinding.instance.pointerRouter.removeGlobalRoute(_onPointer);
    unawaited(_call<void>('close', _id));
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => SizedBox.expand(
    child: _isMissing
        ? widget.problem(context)
        : _still == null
        ? null
        : Image(image: _still!, fit: BoxFit.fill, gaplessPlayback: true),
  );
}
