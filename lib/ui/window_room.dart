import 'dart:math' as math;

import 'package:flutter/widgets.dart';

import '../platform/desktop_window.dart';
import '../platform/documents.dart';

/// What the interface and the window of the iPad have to know of each other.
///
/// iPadOS lays buttons over the upper left corner of a window that does not
/// fill the screen, everything stays below them. In return, it learns where a
/// finger was last, for the dialogs that open there and to know which of
/// several windows is in use.
class WindowRoom extends StatelessWidget {
  const WindowRoom({super.key, required this.child});

  final Widget child;

  @override
  Widget build(BuildContext context) => ValueListenableBuilder(
    valueListenable: Documents.buttonsAbove,
    builder: (context, height, child) {
      final media = MediaQuery.of(context);
      return MediaQuery(
        data: media.copyWith(
          padding: _below(media.padding, height),
          viewPadding: _below(media.viewPadding, height),
        ),
        child: child!,
      );
    },
    child: Listener(
      behavior: HitTestBehavior.translucent,
      onPointerDown: (event) {
        Documents.touched = event.position;
        DesktopWindow.comeFront();
      },
      child: child,
    ),
  );

  static EdgeInsets _below(EdgeInsets insets, double height) =>
      insets.copyWith(top: math.max(insets.top, height));
}
