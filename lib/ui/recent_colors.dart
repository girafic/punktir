import 'package:flutter/foundation.dart';

/// Recently chosen colors as `#rrggbb`, the latest first. As in Penpot, they
/// are remembered on the device, see `AppSettings.recentColors`.
class RecentColors extends ValueNotifier<List<String>> {
  RecentColors() : super(const []);

  static final RecentColors instance = RecentColors();
  static const int _most = 24;

  void add(String hex) {
    final color = hex.toLowerCase();
    if (value.firstOrNull == color) return;
    value = [
      color,
      ...value.where((known) => known != color),
    ].take(_most).toList();
  }
}
