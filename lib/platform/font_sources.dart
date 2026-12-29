import '../editor/fonts.dart';
import '../l10n/l10n.dart';

/// Where fonts come from that are neither part of the app nor on the device.
enum FontSource {
  server(
    'Penpot server',
    'As in the browser, the Penpot server you are signed in to gets them. '
        'Without one, or if it does not answer, they come from Bunny Fonts.',
  ),
  bunny(
    'Bunny Fonts',
    'A service from the EU with the same fonts as Google. It says that it '
        'does not log anything. A few fonts are missing there.',
  ),
  google(
    'Google Fonts',
    'Google learns your IP address and which fonts your files use.',
  ),
  none(
    'Do not download',
    'Nothing is downloaded. Installed fonts and your own font files still '
        'work.',
  );

  const FontSource(this._label, this._hint);

  final String _label;
  final String _hint;
  String get label => tr(_label);

  /// What choosing it means.
  String get hint => tr(_hint);
}

/// The file of one style. Bunny Fonts splits them by script, [part] is the name
/// of the script then.
typedef FontPiece = ({CutStyle cut, String? part, Uri uri});

/// Places of the font files at Google by family and style, which a Penpot server
/// passes on. Penpot has the same list.
class GoogleFontFiles {
  /// Reads `assets/gfont-files.txt`, see `tool/gen_font_files.py`.
  factory GoogleFontFiles.parse(String index) => GoogleFontFiles._({
    for (final line in index.split('\n'))
      if (line.split(';') case [final family, final folder, final files])
        family: (folder, files),
  });

  GoogleFontFiles._(this._lines);

  final Map<String, (String folder, String files)> _lines;

  /// The files for [cuts] of [family] on [server].
  List<FontPiece> on(Uri server, String family, Set<CutStyle> cuts) {
    final (folder, files) = _lines[family] ?? ('', '');
    final base = server.path.endsWith('/') ? server.path : '${server.path}/';
    return [
      for (final file in files.split(','))
        if (file.split('=') case [final style, final name])
          if (cuts.contains(_cutOf(style)))
            (
              cut: _cutOf(style),
              part: null,
              uri: server.replace(
                path:
                    '${base}internal/gfonts/font/$folder/'
                    '${name.contains('.') ? name : '$name.ttf'}',
              ),
            ),
    ];
  }

  static CutStyle _cutOf(String style) => (
    weight: int.parse(style.replaceAll('i', '')),
    italic: style.endsWith('i'),
  );
}

/// Bunny Fonts has the interface that Google had first.
abstract final class BunnyFonts {
  static const String _host = 'fonts.bunny.net';

  static Uri addressOf(String family, Set<CutStyle> cuts) => Uri.https(
    _host,
    'css',
    {
      'family':
          '${FontCatalog.slug(family)}:'
          '${[for (final cut in cuts) '${cut.weight}${cut.italic ? 'i' : ''}'].join(',')}',
    },
  );

  static final RegExp _face = RegExp(r'@font-face\s*\{([^}]*)\}');

  /// The files in its answer. Addresses other than its own do not count.
  static List<FontPiece> piecesIn(String css, String family) {
    // The script is only in the name: `roboto-latin-ext-400-normal.woff`.
    final name = RegExp(
      '^${FontCatalog.slug(family)}-(.+)-\\d+-(?:normal|italic)\\.woff2?\$',
    );
    final pieces = <FontPiece>[];
    for (final match in _face.allMatches(css)) {
      final body = match[1]!;
      String? value(String pattern) => RegExp(pattern).firstMatch(body)?[1];
      final weight = int.tryParse(value(r'font-weight:\s*(\d+)') ?? '');
      // WOFF is unpacked faster than WOFF2.
      final uri = Uri.tryParse(
        value(r'''url\(["']?([^)"']+\.woff)["']?\)''') ??
            value(r'''url\(["']?([^)"']+\.woff2)["']?\)''') ??
            '',
      );
      if (weight == null ||
          uri == null ||
          uri.scheme != 'https' ||
          uri.host != _host) {
        continue;
      }
      final file = uri.pathSegments.last;
      pieces.add((
        cut: (
          weight: weight,
          italic: value(r'font-style:\s*(\w+)') == 'italic',
        ),
        part: (name.firstMatch(file)?[1] ?? file).replaceAll(
          RegExp('[^a-z0-9-]'),
          '',
        ),
        uri: uri,
      ));
    }
    return pieces;
  }
}
