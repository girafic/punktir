import 'package:flutter/widgets.dart';

import 'tokens.g.dart';

export 'tokens.g.dart';

extension PpBrightness on PpColors {
  bool get isDark => identical(this, PpColors.dark);
  Brightness get brightness => isDark ? Brightness.dark : Brightness.light;
}

/// Name of the app, it is the same in every language. It is also in the
/// launchers under `android/`, `ios/`, `linux/`, `macos/` and `windows/`.
const String kAppName = 'Punktir';

/// Has to match the `version` in pubspec.yaml.
const String kAppVersion = '0.55.0';

/// Spacing from `ds/spacing.scss`.
abstract final class Sp {
  static const double xxs = 2;
  static const double xs = 4;
  static const double s = 8;
  static const double m = 12;
  static const double l = 16;
  static const double xl = 20;
  static const double xxl = 24;
  static const double xxxl = 32;
}

const double kControlHeight = 32;

/// Width of the sidebars and how far they can be dragged open, from
/// `main/constants.cljs`.
const double kPanelWidth = 318;
const double kLeftPanelMax = 500;
const double kRightPanelMax = 768;

/// Height of the headers above the sidebars.
const double kHeaderHeight = 52;

/// Fonts from `ds/typography.scss`.
class PpType {
  const PpType(this.colors);

  final PpColors colors;

  TextStyle get bodySmall => TextStyle(
    fontFamily: 'Work Sans',
    fontSize: 12,
    height: 1.3,
    fontWeight: FontWeight.w400,
    color: colors.foregroundPrimary,
    decoration: TextDecoration.none,
  );

  TextStyle get bodySmallMuted =>
      bodySmall.copyWith(color: colors.foregroundSecondary);

  TextStyle get bodyMedium => bodySmall.copyWith(fontSize: 14, height: 1.4);

  TextStyle get bodyLarge => bodySmall.copyWith(fontSize: 16, height: 1.4);

  TextStyle get titleLarge => bodySmall.copyWith(fontSize: 24, height: 1.4);

  TextStyle get titleMedium => bodySmall.copyWith(fontSize: 20, height: 1.4);

  TextStyle get titleSmall => bodySmall.copyWith(fontSize: 14, height: 1.2);

  /// Headings, tabs and buttons. Penpot writes them in capitals, [PpHeadline]
  /// does that.
  TextStyle get headlineSmall => bodySmall.copyWith(
    height: 1.2,
    fontWeight: FontWeight.w500,
    color: colors.foregroundSecondary,
  );

  /// Code and names of tokens.
  TextStyle get code =>
      bodySmall.copyWith(fontFamily: 'Roboto Mono', height: 1.5);

  /// Values in number fields. In Penpot, the browser shows them slightly
  /// larger.
  TextStyle get number => bodySmall.copyWith(fontSize: 13.3, height: 1.2);
}

class PpTheme extends InheritedWidget {
  PpTheme({super.key, required this.colors, required super.child})
    : type = PpType(colors);

  final PpColors colors;
  final PpType type;

  static PpTheme of(BuildContext context) =>
      context.dependOnInheritedWidgetOfExactType<PpTheme>()!;

  @override
  bool updateShouldNotify(PpTheme oldWidget) =>
      !identical(colors, oldWidget.colors);
}

/// Text in capital letters. Screen readers get the normal spelling.
class PpHeadline extends StatelessWidget {
  const PpHeadline(this.text, {super.key, this.color});

  final String text;
  final Color? color;

  @override
  Widget build(BuildContext context) => Text(
    text.toUpperCase(),
    semanticsLabel: text,
    maxLines: 1,
    softWrap: false,
    overflow: TextOverflow.ellipsis,
    style: PpTheme.of(context).type.headlineSmall.copyWith(color: color),
  );
}
