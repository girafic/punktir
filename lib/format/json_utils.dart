/// Small helpers around the raw JSON maps from the binfile-v3 format.
library;

import 'dart:convert';
import 'dart:ui';

typedef Json = Map<String, dynamic>;

const String kRootId = '00000000-0000-0000-0000-000000000000';

/// Reads an entry of the package.
///
/// Half characters, as they arise when cutting in the middle of an emoji,
/// become “\uFFFD”. Flutter would stop drawing otherwise.
Object? decodeJson(List<int> bytes) {
  final text = utf8.decode(bytes);
  final suspicious = text.contains(r'\ud') || text.contains(r'\uD');
  return jsonDecode(
    text,
    reviver: suspicious
        ? (_, value) => value is String ? wellFormed(value) : value
        : null,
  );
}

/// Without halves of characters.
String wellFormed(String text) {
  final units = text.codeUnits;
  List<int>? fixed;
  for (var i = 0; i < units.length; i++) {
    if (units[i] & 0xF800 != 0xD800) continue;
    final paired =
        units[i] < 0xDC00 &&
        i + 1 < units.length &&
        units[i + 1] & 0xFC00 == 0xDC00;
    if (paired) {
      i++;
    } else {
      (fixed ??= [...units])[i] = 0xFFFD;
    }
  }
  return fixed == null ? text : String.fromCharCodes(fixed);
}

/// Depending on the attribute, Penpot writes numbers as a number or as a
/// string.
double? asDouble(Object? value) => switch (value) {
  final num n => n.toDouble(),
  final String s => double.tryParse(s),
  _ => null,
};

/// Number as text without needless zeros.
String numberText(double value, {int digits = 3}) {
  var text = value.toStringAsFixed(digits);
  if (text.contains('.')) text = text.replaceFirst(RegExp(r'\.?0+$'), '');
  return text == '-0' ? '0' : text;
}

double doubleOr(Object? value, double fallback) => asDouble(value) ?? fallback;

Json? asJson(Object? value) => switch (value) {
  final Json json => json,
  final Map<dynamic, dynamic> map => map.cast<String, dynamic>(),
  _ => null,
};

List<Json> asJsonList(Object? value) => value is List
    ? [
        for (final item in value) ?asJson(item),
      ]
    : const [];

List<String> asStringList(Object? value) =>
    value is List ? [for (final item in value) item.toString()] : const [];

/// Compares lists and maps by content. Numbers may differ by up to [within].
bool sameJson(Object? a, Object? b, {double within = 0}) {
  if (identical(a, b) || a == b) return true;
  if (a is num && b is num) return (a - b).abs() <= within;
  if (a is List && b is List) {
    return a.length == b.length &&
        a.indexed.every(
          (entry) => sameJson(entry.$2, b[entry.$1], within: within),
        );
  }
  if (a is Map && b is Map) {
    return a.length == b.length &&
        a.entries.every(
          (entry) =>
              b.containsKey(entry.key) &&
              sameJson(entry.value, b[entry.key], within: within),
        );
  }
  return false;
}

/// `#rgb`, `#rrggbb` or `#rrggbbaa`; unreadable values become `null`.
Color? parseHexColor(Object? value, [double opacity = 1]) {
  if (value is! String) return null;
  var hex = value.trim().replaceFirst('#', '');
  if (hex.length == 3) hex = hex.split('').map((c) => '$c$c').join();
  var alpha = opacity;
  if (hex.length == 8) {
    final a = int.tryParse(hex.substring(6), radix: 16);
    if (a == null) return null;
    alpha *= a / 255;
    hex = hex.substring(0, 6);
  }
  if (hex.length != 6) return null;
  final rgb = int.tryParse(hex, radix: 16);
  if (rgb == null) return null;
  return Color(0xFF000000 | rgb).withValues(alpha: alpha.clamp(0.0, 1.0));
}

/// `#rrggbb`, without opacity.
String hexOf(Color color) =>
    '#${(color.toARGB32() & 0xFFFFFF).toRadixString(16).padLeft(6, '0')}';
