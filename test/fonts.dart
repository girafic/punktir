import 'package:flutter/services.dart';
import 'package:punktir/editor/fonts.dart';

/// Loads the fonts of the app. Without them, `flutter test` draws small boxes.
Future<void> loadFonts() async {
  for (final (family, files) in [
    (
      'Work Sans',
      ['WorkSans-400', 'WorkSans-500', 'WorkSans-600', 'WorkSans-700'],
    ),
    ('Roboto Mono', ['RobotoMono-400']),
    ('sourcesanspro', bundledFonts['sourcesanspro']!.values),
  ]) {
    final loader = FontLoader(family);
    for (final file in files) {
      loader.addFont(rootBundle.load('assets/fonts/$file.ttf'));
    }
    await loader.load();
  }
}
