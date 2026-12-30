// Shows which fonts of the device the editor gets hold of:
//
//   flutter run -t tool/check_fonts.dart
//
// It prints everything that is installed and some families with their styles,
// with `--dart-define=OUT=…` also into that file, and opens the demo with a text in a font of the system and another one
// in a font that does not exist. File > Fonts has to say so.

import 'dart:io';

import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';
import 'package:punktir/editor/editor_controller.dart';
import 'package:punktir/format/glyph_outlines.dart';
import 'package:punktir/format/penpot_package.dart';
import 'package:punktir/main.dart';
import 'package:punktir/model/shape.dart';
import 'package:punktir/pdf/true_type.dart';
import 'package:punktir/platform/font_store.dart';
import 'package:punktir/platform/system_fonts.dart';

const List<String> _families = [
  'Georgia',
  'Helvetica Neue',
  'Avenir Next',
  'Futura',
  'Hiragino Sans',
  'PingFang SC',
  'Apple Color Emoji',
  'No such font',
];

const String _out = String.fromEnvironment('OUT');

final StringBuffer _told = StringBuffer();

void _tell(String line) {
  _told.writeln(line);
  // ignore: avoid_print
  print('FONT $line');
}

Future<void> main() async {
  WidgetsFlutterBinding.ensureInitialized();
  final listing = Stopwatch()..start();
  final all = await SystemFonts.all();
  _tell('${all.length} families, ${listing.elapsedMilliseconds} ms');
  for (final (:family, :cuts) in all) {
    _tell(
      '  $family: ${[for (final cut in cuts) '${cut.weight}${cut.italic ? 'i' : ''}'].join(' ')}',
    );
  }
  for (final family in _families) {
    final watch = Stopwatch()..start();
    final files = await SystemFonts.of(family);
    _tell('$family: ${files.length} styles, ${watch.elapsedMilliseconds} ms');
    for (final file in files) {
      _tell(
        '  ${file.family} ${file.style} ${file.weight}'
        '${file.italic ? ' italic' : ''}${file.isVariable ? ' variable' : ''}, '
        '${file.bytes.length ~/ 1024} KB',
      );
      try {
        final font = TrueTypeFont(file.bytes);
        final outlines = GlyphOutlines(font);
        final segments = [
          for (final char in 'Ag8'.runes)
            outlines[font.glyphOf(char) ?? 0].length,
        ];
        _tell('    ${font.glyphCount} glyphs, A g 8 have $segments segments');
      } on Object catch (error) {
        _tell('    $error');
      }
    }
  }
  if (_out.isNotEmpty) File(_out).writeAsStringSync('$_told');
  final controller = EditorController()
    ..open(
      PenpotPackage.decode(
        (await rootBundle.load('assets/demo.penpot')).buffer.asUint8List(),
      ),
    );
  final texts = [
    for (final shape in controller.page!.objects.values)
      if (shape.type == ShapeType.text) shape.id,
  ];
  for (final (index, family) in ['No such font', 'Georgia'].indexed) {
    controller
      ..select([texts[index]])
      ..formatText('Font', {
        'fontId': index == 1 ? 'device-georgia' : 'custom-$index',
        'fontFamily': family,
        'fontVariantId': 'regular',
        'fontWeight': '400',
        'fontStyle': 'normal',
      });
  }
  runApp(EditorApp(controller: controller, fonts: FontStore()));
}
