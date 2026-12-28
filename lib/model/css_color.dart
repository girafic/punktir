import 'dart:math' as math;
import 'dart:ui';

import '../format/json_utils.dart';
import 'color_space.dart';

/// Color of a token, separated into color and opacity as in Penpot.
typedef CssColor = ({String hex, double opacity});

/// Reads a color in CSS notation: `#rrggbb`, `rgb()`, `hsl()`, `hwb()`,
/// `lab()`, `lch()`, `oklab()`, `oklch()`, `color()` and names. Unreadable ones
/// become `null`.
///
/// `rgba(#ff0000, 0.5)` is not CSS, but occurs often in tokens.
CssColor? parseCssColor(String text) {
  final color = readCssColor(text);
  return color == null ? null : cssColorOf(color.r, color.g, color.b, color.a);
}

/// From values between 0 and 1.
CssColor cssColorOf(double red, double green, double blue, double alpha) => (
  hex: hexOf(Color.from(alpha: 1, red: red, green: green, blue: blue)),
  opacity: (alpha * 1000).round() / 1000,
);

/// Like [parseCssColor], but without rounding to whole color levels.
Color? readCssColor(String text) {
  final value = text.trim().toLowerCase();
  if (value == 'transparent') return const Color(0x00000000);
  if (value.startsWith('#')) return _hex(value);
  if (_named[value] case final hex?) return _hex('#$hex');
  final call = _function.firstMatch(value);
  if (call == null) return null;
  final parts = [
    for (final part in call[2]!.split(_separator))
      if (part.isNotEmpty) part,
  ];
  if (call[1] == 'rgb' && parts.length == 2 && parts.first.startsWith('#')) {
    final base = _hex(parts.first);
    final alpha = _alpha(parts.last);
    return alpha == null ? null : base?.withValues(alpha: alpha);
  }
  final space = call[1] == 'color' && parts.isNotEmpty
      ? parts.removeAt(0)
      : call[1]!;
  if (parts.length != 3 && parts.length != 4) return null;
  final alpha = parts.length == 4 ? _alpha(parts[3]) : 1.0;
  if (alpha == null) return null;
  final color = space == 'rgb' ? _rgb(parts) : _inSpace(space, parts);
  return color?.withValues(alpha: alpha);
}

/// What 100 % is in the first three values of a color space. A hue is an angle
/// and has no percentages.
const Map<String, (double?, double?, double?)> _full = {
  'hsl': (null, 100, 100),
  'hwb': (null, 100, 100),
  'lab': (100, 125, 125),
  'lch': (100, 150, null),
  'oklab': (1, 0.4, 0.4),
  'oklch': (1, 0.4, null),
};

Color? _inSpace(String space, List<String> parts) {
  final (a, b, c) = _full[space] ?? (1.0, 1.0, 1.0);
  double? read(String text, double? full) {
    if (text == 'none') return 0;
    if (full != null) return _part(text, full);
    return double.tryParse(text.replaceFirst('deg', ''));
  }

  final (x, y, z) = (read(parts[0], a), read(parts[1], b), read(parts[2], c));
  if (x == null || y == null || z == null) return null;
  // The saturation used to be written as a number between 0 and 1 as well.
  if (space == 'hsl' && !parts[1].endsWith('%') && y <= 1 && z <= 1) {
    return colorIn(space, x, y * 100, z * 100);
  }
  return colorIn(space, x, math.max(y, space.endsWith('ch') ? 0 : y), z);
}

/// `#rrggbb`, translucent ones as `rgba()`.
String cssColorText(String hex, double opacity) {
  if (opacity >= 1) return hex;
  final color = parseHexColor(hex);
  if (color == null) return hex;
  int part(double channel) => (channel * 255).round();
  final alpha = opacity.toStringAsFixed(3).replaceFirst(RegExp(r'\.?0+$'), '');
  return 'rgba(${part(color.r)}, ${part(color.g)}, ${part(color.b)}, $alpha)';
}

final RegExp _function = RegExp(
  r'^(rgb|hsl|hwb|lab|lch|oklab|oklch|color)a?\(([^()]*)\)$',
);
final RegExp _separator = RegExp(r'[\s,/]+');

Color? _hex(String text) {
  var digits = text.substring(1);
  if (digits.length == 3 || digits.length == 4) {
    digits = digits.split('').map((c) => '$c$c').join();
  }
  if (digits.length != 6 && digits.length != 8) return null;
  final number = int.tryParse(digits, radix: 16);
  if (number == null) return null;
  // In CSS the opacity comes last, in [Color] first.
  return Color(
    digits.length == 8 ? number >> 8 | (number & 0xFF) << 24 : number | _opaque,
  );
}

const int _opaque = 0xFF000000;

double? _part(String text, double full) {
  final percent = text.endsWith('%');
  final number = double.tryParse(
    percent ? text.substring(0, text.length - 1) : text,
  );
  if (number == null || !number.isFinite) return null;
  return percent ? number / 100 * full : number;
}

double? _alpha(String text) {
  final value = _part(text, 1);
  return value?.clamp(0.0, 1.0);
}

Color? _rgb(List<String> parts) {
  final channels = <int>[];
  for (final part in parts.take(3)) {
    final value = _part(part, 255);
    if (value == null) return null;
    channels.add(value.round().clamp(0, 255));
  }
  return Color.fromARGB(255, channels[0], channels[1], channels[2]);
}

/// Color names from CSS with their value.
final Map<String, String> _named = {
  for (final entry in _names.split(','))
    if (entry.split(' ') case [final String name, final String hex]) name: hex,
};

const String _names =
    'aliceblue f0f8ff,antiquewhite faebd7,aqua 00ffff,aquamarine 7fffd4,'
    'azure f0ffff,beige f5f5dc,bisque ffe4c4,black 000000,'
    'blanchedalmond ffebcd,blue 0000ff,blueviolet 8a2be2,brown a52a2a,'
    'burlywood deb887,cadetblue 5f9ea0,chartreuse 7fff00,chocolate d2691e,'
    'coral ff7f50,cornflowerblue 6495ed,cornsilk fff8dc,crimson dc143c,'
    'cyan 00ffff,darkblue 00008b,darkcyan 008b8b,darkgoldenrod b8860b,'
    'darkgray a9a9a9,darkgreen 006400,darkgrey a9a9a9,darkkhaki bdb76b,'
    'darkmagenta 8b008b,darkolivegreen 556b2f,darkorange ff8c00,'
    'darkorchid 9932cc,darkred 8b0000,darksalmon e9967a,'
    'darkseagreen 8fbc8f,darkslateblue 483d8b,darkslategray 2f4f4f,'
    'darkslategrey 2f4f4f,darkturquoise 00ced1,darkviolet 9400d3,'
    'deeppink ff1493,deepskyblue 00bfff,dimgray 696969,dimgrey 696969,'
    'dodgerblue 1e90ff,firebrick b22222,floralwhite fffaf0,'
    'forestgreen 228b22,fuchsia ff00ff,gainsboro dcdcdc,ghostwhite f8f8ff,'
    'gold ffd700,goldenrod daa520,gray 808080,green 008000,'
    'greenyellow adff2f,grey 808080,honeydew f0fff0,hotpink ff69b4,'
    'indianred cd5c5c,indigo 4b0082,ivory fffff0,khaki f0e68c,'
    'lavender e6e6fa,lavenderblush fff0f5,lawngreen 7cfc00,'
    'lemonchiffon fffacd,lightblue add8e6,lightcoral f08080,'
    'lightcyan e0ffff,lightgoldenrodyellow fafad2,lightgray d3d3d3,'
    'lightgreen 90ee90,lightgrey d3d3d3,lightpink ffb6c1,'
    'lightsalmon ffa07a,lightseagreen 20b2aa,lightskyblue 87cefa,'
    'lightslategray 778899,lightslategrey 778899,lightsteelblue b0c4de,'
    'lightyellow ffffe0,lime 00ff00,limegreen 32cd32,linen faf0e6,'
    'magenta ff00ff,maroon 800000,mediumaquamarine 66cdaa,'
    'mediumblue 0000cd,mediumorchid ba55d3,mediumpurple 9370db,'
    'mediumseagreen 3cb371,mediumslateblue 7b68ee,mediumspringgreen 00fa9a,'
    'mediumturquoise 48d1cc,mediumvioletred c71585,midnightblue 191970,'
    'mintcream f5fffa,mistyrose ffe4e1,moccasin ffe4b5,navajowhite ffdead,'
    'navy 000080,oldlace fdf5e6,olive 808000,olivedrab 6b8e23,'
    'orange ffa500,orangered ff4500,orchid da70d6,palegoldenrod eee8aa,'
    'palegreen 98fb98,paleturquoise afeeee,palevioletred db7093,'
    'papayawhip ffefd5,peachpuff ffdab9,peru cd853f,pink ffc0cb,'
    'plum dda0dd,powderblue b0e0e6,purple 800080,rebeccapurple 663399,'
    'red ff0000,rosybrown bc8f8f,royalblue 4169e1,saddlebrown 8b4513,'
    'salmon fa8072,sandybrown f4a460,seagreen 2e8b57,seashell fff5ee,'
    'sienna a0522d,silver c0c0c0,skyblue 87ceeb,slateblue 6a5acd,'
    'slategray 708090,slategrey 708090,snow fffafa,springgreen 00ff7f,'
    'steelblue 4682b4,tan d2b48c,teal 008080,thistle d8bfd8,tomato ff6347,'
    'turquoise 40e0d0,violet ee82ee,wheat f5deb3,white ffffff,'
    'whitesmoke f5f5f5,yellow ffff00,yellowgreen 9acd32,';
