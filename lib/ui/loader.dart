import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';

import '../l10n/l10n.dart';
import 'controls.dart';
import 'theme.dart';

/// The writing pencil that shows that something is on its way, like `loader*`
/// in Penpot.
class PpLoader extends StatefulWidget {
  const PpLoader({super.key, this.width = 100});

  final double width;

  @override
  State<PpLoader> createState() => _PpLoaderState();
}

class _PpLoaderState extends State<PpLoader>
    with SingleTickerProviderStateMixin {
  late final AnimationController _motion = AnimationController(
    vsync: this,
    duration: const Duration(milliseconds: 800),
  );

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    if (MediaQuery.disableAnimationsOf(context)) {
      _motion.stop();
    } else if (!_motion.isAnimating) {
      unawaited(_motion.repeat());
    }
  }

  @override
  void dispose() {
    _motion.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => Semantics(
    label: tr('Loading…'),
    child: CustomPaint(
      size: Size(widget.width, (widget.width * 0.27).ceilToDouble()),
      painter: _PencilPainter(
        _motion,
        PpTheme.of(context).colors.foregroundSecondary,
      ),
    ),
  );
}

class _PencilPainter extends CustomPainter {
  _PencilPainter(this.motion, this.color) : super(repaint: motion);

  final Animation<double> motion;
  final Color color;

  static const Size _box = Size(677.348, 182.154);
  static final Path _pencil = Path()
    ..fillType = PathFillType.evenOdd
    ..addPolygon(const [
      Offset(128.273, 0),
      Offset(0, 91.078),
      Offset(128.273, 182.154),
      Offset(677.348, 182.148),
      Offset(677.348, 0.008),
    ], true)
    ..addRect(const Rect.fromLTRB(149.125, 30, 647.348, 152.157))
    ..addPolygon(const [
      Offset(124.125, 39.74),
      Offset(124.125, 142.418),
      Offset(75.092, 107.605),
      Offset(74.514, 74.965),
    ], true);
  static const Rect _line = Rect.fromLTRB(134.482, 157.147, 653.054, 182.155);

  @override
  void paint(Canvas canvas, Size size) {
    final paint = Paint()..color = color;
    final scale = math.min(size.width / _box.width, size.height / _box.height);
    canvas
      ..translate(
        (size.width - _box.width * scale) / 2,
        (size.height - _box.height * scale) / 2,
      )
      ..scale(scale)
      ..clipRect(Offset.zero & _box)
      ..drawPath(_pencil, paint)
      ..drawRect(_line.translate(0, -150 * motion.value), paint);
  }

  @override
  bool shouldRepaint(_PencilPainter old) => old.color != color;
}

/// Covers everything while a file is opened, like the loader of the workspace
/// in Penpot. In a browser one can go back meanwhile, here with [onCancel].
class LoadingScreen extends StatefulWidget {
  const LoadingScreen({super.key, required this.name, required this.onCancel});

  /// Name of the file.
  final String name;
  final VoidCallback onCancel;

  @override
  State<LoadingScreen> createState() => _LoadingScreenState();
}

class _LoadingScreenState extends State<LoadingScreen> {
  final FocusNode _focus = FocusNode(debugLabel: 'Loading');
  final math.Random _random = math.Random();
  late Timer _timer;
  int? _tip;

  /// Those from Penpot that are true here too.
  static List<(String title, String message)> get _tips => [
    (
      tr('Reusable Components'),
      tr('Keep your designs consistent and easy to update across projects.'),
    ),
    (
      tr('Real-time Collaboration'),
      tr('Work with your team live, share feedback instantly.'),
    ),
    (
      tr('Layouts like CSS'),
      tr('Design flexibly with familiar CSS-like layout controls.'),
    ),
    (
      tr('Export to Code'),
      tr('Get CSS and SVG code directly from your designs.'),
    ),
    (
      tr('Design Libraries'),
      tr('Share assets and styles to maintain consistency.'),
    ),
    (
      tr('Interactive Prototypes'),
      tr('Bring your ideas to life with animations and transitions.'),
    ),
    (
      tr('Keyboard Shortcuts'),
      tr(
        'Speed up your workflow with handy shortcuts like Shift + A for Auto '
        'Layout.',
      ),
    ),
    (tr('Dark & Light Mode'), tr('Choose the theme that suits your style.')),
  ];

  @override
  void initState() {
    super.initState();
    _timer = Timer(const Duration(seconds: 1), _showTip);
    _focus.requestFocus();
  }

  @override
  void dispose() {
    _timer.cancel();
    _focus.dispose();
    super.dispose();
  }

  /// Keeps the keys away from what is behind.
  KeyEventResult _onKey(FocusNode node, KeyEvent event) {
    if (event is KeyDownEvent &&
        event.logicalKey == LogicalKeyboardKey.escape) {
      widget.onCancel();
    }
    return KeyEventResult.handled;
  }

  void _showTip() {
    setState(() => _tip = _random.nextInt(_tips.length));
    _timer = Timer(const Duration(seconds: 4), _showTip);
  }

  @override
  Widget build(BuildContext context) {
    final PpTheme(:colors, :type) = PpTheme.of(context);
    final style = type.titleSmall.copyWith(height: 1.4);
    final muted = style.copyWith(color: colors.foregroundSecondary);
    final (title, message) = _tip == null ? ('', '') : _tips[_tip!];
    return Focus(
      focusNode: _focus,
      onKeyEvent: _onKey,
      child: ColoredBox(
        color: colors.backgroundPrimary,
        child: Center(
          child: SingleChildScrollView(
            padding: const EdgeInsets.all(Sp.xxl),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                const PpLoader(),
                const SizedBox(height: Sp.xl),
                Text(
                  tr('Loading “{0}”…', [widget.name]),
                  textAlign: TextAlign.center,
                  maxLines: 2,
                  overflow: TextOverflow.ellipsis,
                  style: muted,
                ),
                const SizedBox(height: Sp.xl),
                // The place is kept free, otherwise the pencil would jump.
                Visibility(
                  visible: _tip != null,
                  maintainSize: true,
                  maintainAnimation: true,
                  maintainState: true,
                  child: Container(
                    width: 600,
                    constraints: const BoxConstraints(minHeight: 100),
                    padding: const EdgeInsets.symmetric(
                      horizontal: 32,
                      vertical: Sp.xxl,
                    ),
                    decoration: BoxDecoration(
                      border: Border.all(color: colors.backgroundTertiary),
                      borderRadius: BorderRadius.circular(Sp.l),
                    ),
                    child: Column(
                      mainAxisSize: MainAxisSize.min,
                      spacing: Sp.s,
                      children: [
                        Text(
                          title,
                          textAlign: TextAlign.center,
                          style: style.copyWith(fontWeight: FontWeight.w500),
                        ),
                        Text(
                          message,
                          textAlign: TextAlign.center,
                          style: muted,
                        ),
                      ],
                    ),
                  ),
                ),
                const SizedBox(height: Sp.xl),
                PpButton(label: tr('Cancel'), onTap: widget.onCancel),
              ],
            ),
          ),
        ),
      ),
    );
  }
}
