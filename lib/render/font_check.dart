import 'dart:ui';

import 'package:flutter/foundation.dart';

import 'font_requests.dart';

Map<String, bool> _known = {};
int _revision = 0;

/// Whether a font exists on this device.
///
/// Flutter does not tell. But if it is missing, the engine always takes the
/// same fallback font, and then a sample text is exactly as wide as with a name
/// that certainly does not exist.
bool fontIsAvailable(String family) {
  if (_revision != FontRequests.revision) {
    _known = {};
    _revision = FontRequests.revision;
  }
  return _known.putIfAbsent(family, () => _probe(family));
}

bool _probe(String family) {
  // The fallback font itself would fail otherwise.
  if (family == 'Roboto' && defaultTargetPlatform == TargetPlatform.android) {
    return true;
  }
  return _width(family) != _width('punktir-missing');
}

double _width(String family) {
  final builder = ParagraphBuilder(
    ParagraphStyle(fontFamily: family, fontSize: 100),
  )..addText('mmWW iill @&§ 0123456789 Hamburgefonstiv');
  final paragraph = builder.build()
    ..layout(const ParagraphConstraints(width: double.infinity));
  final width = paragraph.maxIntrinsicWidth;
  paragraph.dispose();
  return width;
}
