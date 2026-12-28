import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/widgets.dart';

import 'theme.dart';

/// Keeps what is being typed above the on-screen keyboard, wherever it is: in a
/// sidebar, a dialog or a comment. If the keyboard would cover the cursor, the
/// whole interface moves up for as long.
class AboveKeyboard extends StatefulWidget {
  const AboveKeyboard({super.key, required this.child});

  final Widget child;

  /// How much of the lower edge the keyboard covers right now.
  static double coveredOf(BuildContext context) =>
      context.dependOnInheritedWidgetOfExactType<_Covered>()?.height ?? 0;

  @override
  State<AboveKeyboard> createState() => _AboveKeyboardState();
}

class _AboveKeyboardState extends State<AboveKeyboard> {
  /// The keyboard slides in, and lists scroll to the field themselves first.
  static const Duration _rest = Duration(milliseconds: 120);
  static const Duration _glide = Duration(milliseconds: 160);

  /// Below the transform, so that positions do not depend on it.
  final GlobalKey _page = GlobalKey();
  double _keyboard = 0;
  double _shift = 0;
  Timer? _timer;

  @override
  void initState() {
    super.initState();
    FocusManager.instance.addListener(_plan);
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final keyboard = MediaQuery.viewInsetsOf(context).bottom;
    if (keyboard == _keyboard) return;
    _keyboard = keyboard;
    _plan();
  }

  @override
  void dispose() {
    FocusManager.instance.removeListener(_plan);
    _timer?.cancel();
    super.dispose();
  }

  void _plan() {
    if (_keyboard == 0 && _shift == 0) return;
    _timer?.cancel();
    _timer = Timer(_rest, () {
      if (!mounted) return;
      final shift = _wanted();
      if (shift != _shift) setState(() => _shift = shift);
    });
  }

  double _wanted() {
    if (_keyboard == 0) return 0;
    final page = _page.currentContext?.findRenderObject();
    final field = FocusManager.instance.primaryFocus?.context
        ?.findAncestorStateOfType<EditableTextState>();
    if (page is! RenderBox || !page.hasSize || field == null) return 0;
    final text = field.renderEditable;
    if (!text.attached || !text.hasSize) return 0;
    final selection = field.textEditingValue.selection;
    final cursor = MatrixUtils.transformRect(
      text.getTransformTo(page),
      text.getLocalRectForCaret(
        selection.isValid ? selection.extent : const TextPosition(offset: 0),
      ),
    );
    final visible = page.size.height - _keyboard - Sp.xxl;
    // Never so far that the cursor leaves at the top.
    return math.min(
      math.max(0, cursor.bottom - visible),
      math.max(0, cursor.top - MediaQuery.viewPaddingOf(context).top - Sp.xxl),
    );
  }

  @override
  Widget build(BuildContext context) => _Covered(
    height: math.max(
      0,
      _keyboard - _shift - MediaQuery.viewPaddingOf(context).bottom,
    ),
    child: TweenAnimationBuilder<double>(
      tween: Tween(end: _shift),
      duration: _glide,
      curve: Curves.easeOut,
      builder: (context, shift, child) => Stack(
        fit: StackFit.passthrough,
        children: [
          Transform.translate(offset: Offset(0, -shift), child: child),
          // Nothing moves behind the clock and the battery.
          if (shift > 0)
            Positioned(
              top: 0,
              left: 0,
              right: 0,
              height: MediaQuery.viewPaddingOf(context).top,
              child: ColoredBox(
                color: PpTheme.of(context).colors.backgroundPrimary,
              ),
            ),
        ],
      ),
      child: KeyedSubtree(key: _page, child: widget.child),
    ),
  );
}

class _Covered extends InheritedWidget {
  const _Covered({required this.height, required super.child});

  final double height;

  @override
  bool updateShouldNotify(_Covered old) => height != old.height;
}
