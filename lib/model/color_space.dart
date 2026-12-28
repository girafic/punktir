import 'dart:math' as math;
import 'dart:ui';

/// Color from another color space. The names and ranges are those from CSS
/// Color 4, design tokens use the same ones. `null` for unknown ones.
///
/// What a screen with sRGB cannot show is limited to the nearest value of every
/// channel.
Color? colorIn(String space, double a, double b, double c) => switch (space) {
  'srgb' => _color((a, b, c)),
  'srgb-linear' => _fromLinear((a, b, c)),
  'hsl' => _color(_hsl(a, b / 100, c / 100)),
  'hwb' => _color(_hwb(a, b / 100, c / 100)),
  'lab' => _fromXyz50(_lab(a, b, c)),
  'lch' => _fromXyz50(_lab(a, b * _cos(c), b * _sin(c))),
  'oklab' => _color(rgbOfOklab((a, b, c))),
  'oklch' => _color(rgbOfOklab(oklabOfOklch((a, b, c)))),
  'display-p3' => _fromXyz65(_times(_p3, (_flat(a), _flat(b), _flat(c)))),
  'xyz' || 'xyz-d65' => _fromXyz65((a, b, c)),
  'xyz-d50' => _fromXyz50((a, b, c)),
  _ => null,
};

/// Three values of a color space, for sRGB red, green and blue from 0 to 1.
typedef ColorTriple = (double, double, double);

double _cos(double degrees) => math.cos(degrees * (math.pi / 180));
double _sin(double degrees) => math.sin(degrees * (math.pi / 180));

Color _color(ColorTriple c) {
  double fit(double value) => value.isFinite ? value.clamp(0.0, 1.0) : 0;
  return Color.from(
    alpha: 1,
    red: fit(c.$1),
    green: fit(c.$2),
    blue: fit(c.$3),
  );
}

/// From the stored brightness to the amount of light and back.
double _flat(double value) => value.abs() <= 0.04045
    ? value / 12.92
    : value.sign * math.pow((value.abs() + 0.055) / 1.055, 2.4);

double _curved(double value) => value.abs() <= 0.0031308
    ? value * 12.92
    : value.sign * (1.055 * math.pow(value.abs(), 1 / 2.4) - 0.055);

Color _fromLinear(ColorTriple c) =>
    _color((_curved(c.$1), _curved(c.$2), _curved(c.$3)));

Color _fromXyz65(ColorTriple c) => _fromLinear(_times(_toSrgb, c));
Color _fromXyz50(ColorTriple c) => _fromXyz65(_times(_d50ToD65, c));

ColorTriple _times(List<double> m, ColorTriple v) => (
  m[0] * v.$1 + m[1] * v.$2 + m[2] * v.$3,
  m[3] * v.$1 + m[4] * v.$2 + m[5] * v.$3,
  m[6] * v.$1 + m[7] * v.$2 + m[8] * v.$3,
);

ColorTriple _hsl(double hue, double s, double l) {
  double channel(double n) {
    final k = (n + hue / 30) % 12;
    return l -
        s *
            math.min(l, 1 - l) *
            math.max(-1, math.min(math.min(k - 3, 9 - k), 1));
  }

  return (channel(0), channel(8), channel(4));
}

ColorTriple _hwb(double hue, double white, double black) {
  if (white + black >= 1) {
    final gray = white / (white + black);
    return (gray, gray, gray);
  }
  final (r, g, b) = _hsl(hue, 1, 0.5);
  double mixed(double value) => value * (1 - white - black) + white;
  return (mixed(r), mixed(g), mixed(b));
}

ColorTriple _lab(double l, double a, double b) {
  const kappa = 24389 / 27;
  const epsilon = 216 / 24389;
  final fy = (l + 16) / 116;
  double part(double f) {
    final cube = f * f * f;
    return cube > epsilon ? cube : (116 * f - 16) / kappa;
  }

  return (
    part(fy + a / 500) * 0.3457 / 0.3585,
    l > kappa * epsilon ? fy * fy * fy : l / kappa,
    part(fy - b / 200) * (1 - 0.3457 - 0.3585) / 0.3585,
  );
}

// --- OKLab -------------------------------------------------------------------
//
// Matrices from CSS Color 4. Order and intermediate steps are those from
// Tokenscript: for gray, the last decimals determine the hue.

ColorTriple oklabOf(ColorTriple rgb) {
  double root(double value) =>
      value.sign * math.pow(value.abs(), 0.3333333333333333);
  final linear = (_flat(rgb.$1), _flat(rgb.$2), _flat(rgb.$3));
  final (long, medium, short) = _times(_toLms, _times(_fromSrgb, linear));
  return _times(_toOklab, (root(long), root(medium), root(short)));
}

/// The result can lie outside of 0 to 1 if sRGB does not know the color.
ColorTriple rgbOfOklab(ColorTriple lab) {
  double cube(double value) => value * value * value;
  final (long, medium, short) = _times(_fromOklab, lab);
  final xyz = _times(_fromLms, (cube(long), cube(medium), cube(short)));
  final (r, g, b) = _times(_toSrgb, xyz);
  return (_curved(r), _curved(g), _curved(b));
}

ColorTriple oklchOf(ColorTriple oklab) {
  final (l, a, b) = oklab;
  final hue = math.atan2(b, a) * (180 / math.pi);
  return (l, math.sqrt(a * a + b * b), hue < 0 ? hue + 360 : hue);
}

ColorTriple oklabOfOklch(ColorTriple oklch) {
  final (l, c, h) = oklch;
  return (l, c * _cos(h), c * _sin(h));
}

const List<double> _fromSrgb = [
  0.41239079926595934, 0.357584339383878, 0.1804807884018343, //
  0.21263900587151027, 0.715168678767756, 0.07219231536073371,
  0.01933081871559182, 0.11919477979462598, 0.9505321522496607,
];

const List<double> _toLms = [
  0.8190224379967030, 0.3619062600528904, -0.1288737815209879, //
  0.0329836539323885, 0.9292868615863434, 0.0361446663506424,
  0.0481771893596242, 0.2642395317527308, 0.6335478284694309,
];

const List<double> _toOklab = [
  0.2104542683093140, 0.7936177747023054, -0.0040720430116193, //
  1.9779985324311684, -2.4285922420485799, 0.4505937096174110,
  0.0259040424655478, 0.7827717124575296, -0.8086757549230774,
];

const List<double> _fromOklab = [
  1, 0.3963377773761749, 0.2158037573099136, //
  1, -0.1055613458156586, -0.0638541728258133,
  1, -0.0894841775298119, -1.2914855480194092,
];

const List<double> _fromLms = [
  1.2268798758459243, -0.5578149944602171, 0.2813910456659647, //
  -0.0405757452148008, 1.1122868032803170, -0.0717110580655164,
  -0.0763729366746601, -0.4214933324022432, 1.5869240198367816,
];

const List<double> _p3 = [
  0.4865709486482162, 0.26566769316909306, 0.1982172852343625, //
  0.2289745640697488, 0.6917385218365064, 0.079286914093745,
  0, 0.04511338185890264, 1.043944368900976,
];

const List<double> _toSrgb = [
  3.2409699419045226, -1.537383177570094, -0.4986107602930034, //
  -0.9692436362808796, 1.8759675015077202, 0.04155505740717559,
  0.05563007969699366, -0.20397695888897652, 1.0569715142428786,
];

const List<double> _d50ToD65 = [
  0.9554734527042182, -0.023098536874261423, 0.0632593086610217, //
  -0.028369706963208136, 1.0099954580058226, 0.021041398966943008,
  0.012314001688319899, -0.020507696433477912, 1.3303659366080753,
];
