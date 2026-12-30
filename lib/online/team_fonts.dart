import 'dart:typed_data';

import '../editor/fonts.dart';
import '../editor/shape_factory.dart' show newId;
import '../format/font_file.dart';
import '../format/json_utils.dart';
import '../format/penpot_package.dart' show PenpotFormatException;
import '../l10n/l10n.dart';
import 'penpot_client.dart';

/// Style of a team font.
class TeamFontCut {
  const TeamFontCut({
    required this.id,
    required this.weight,
    required this.italic,
    this.name = '',
    this.fileId,
  });

  final String id;
  final int weight;
  final bool italic;

  /// Name of the style in the uploaded file. Empty for older ones.
  final String name;

  /// File on the server that the editor can read.
  final String? fileId;

  CutStyle get style => (weight: weight, italic: italic);

  /// Like `font-display-variant` in Penpot.
  String get label => name.isNotEmpty
      ? name
      : '${_names[weight] ?? weight}${italic ? ' Italic' : ''}';

  static const Map<int, String> _names = {
    100: 'Hairline',
    200: 'Extra Light',
    300: 'Light',
    400: 'Regular',
    500: 'Medium',
    600: 'Semi Bold',
    700: 'Bold',
    800: 'Extra Bold',
    900: 'Black',
    950: 'Extra Black',
  };
}

/// Font that someone has uploaded for the team.
class TeamFont {
  const TeamFont({required this.id, required this.family, required this.cuts});

  final String id;
  final String family;

  /// Light ones first, upright before italic.
  final List<TeamFontCut> cuts;

  /// `fontId` in the file.
  String get fontId => 'custom-$id';

  FontFamily get asFamily => FontFamily(
    id: fontId,
    family: family,
    variants: [
      for (final cut in cuts)
        FontVariant(
          '${cut.italic ? 'italic' : 'normal'}-${cut.weight}',
          cut.weight,
          italic: cut.italic,
        ),
    ],
  );

  /// What [of] makes [fonts] from.
  static List<Json> rowsOf(Iterable<TeamFont> fonts) => [
    for (final font in fonts)
      for (final cut in font.cuts)
        {
          'id': cut.id,
          'fontId': font.id,
          'fontFamily': font.family,
          'fontWeight': cut.weight,
          'fontStyle': cut.italic ? 'italic' : 'normal',
          'variantName': cut.name,
          'ttfFileId': ?cut.fileId,
        },
  ];

  /// Summarizes what the server names per style.
  static List<TeamFont> of(Iterable<Json> rows) {
    final cuts = <String, List<TeamFontCut>>{};
    final families = <String, String>{};
    for (final row in rows) {
      final id = '${row['fontId']}';
      families[id] = '${row['fontFamily'] ?? ''}';
      (cuts[id] ??= []).add(
        TeamFontCut(
          id: '${row['id']}',
          weight: doubleOr(row['fontWeight'], 400).round(),
          italic: row['fontStyle'] == 'italic',
          name: '${row['variantName'] ?? ''}'.trim(),
          fileId:
              (row['ttfFileId'] ?? row['otfFileId'] ?? row['woff1FileId'])
                  as String?,
        ),
      );
    }
    int rank(TeamFontCut cut) => cut.weight * 2 + (cut.italic ? 1 : 0);
    return [
      for (final MapEntry(key: id, value: family) in families.entries)
        TeamFont(
          id: id,
          family: family,
          cuts: cuts[id]!..sort((a, b) => rank(a).compareTo(rank(b))),
        ),
    ]..sort((a, b) => a.family.toLowerCase().compareTo(b.family.toLowerCase()));
  }
}

/// Commands for the fonts of a team.
extension FontCommands on PenpotClient {
  Future<List<TeamFont>> teamFonts(String teamId) async => TeamFont.of(
    asJsonList(await ask('get-font-variants', {'teamId': teamId})),
  );

  /// Uploads [font]. The server makes the missing formats from it.
  Future<void> addTeamFont(String teamId, FontUpload font) async {
    final sessions = {
      for (final MapEntry(:key, :value) in font.files.entries)
        key: await uploadInChunks(value),
    };
    await ask('create-font-variant', {
      'teamId': teamId,
      'fontId': font.fontId,
      'fontFamily': font.family,
      'fontWeight': font.weight,
      'fontStyle': font.italic ? 'italic' : 'normal',
      if (font.name.isNotEmpty) 'variantName': font.name,
      'uploads': sessions,
    });
  }

  /// The font file, or an archive with all of them if there are several styles.
  Future<({String name, Uint8List bytes})> teamFontFile(TeamFont font) async {
    final isSingle = font.cuts.length == 1;
    final json = asJson(
      isSingle
          ? await ask('download-font', {'id': font.cuts.single.id})
          : await ask('download-font-family', {'fontId': font.id}),
    );
    return (
      name: '${json?['name'] ?? font.family}',
      bytes: await asset('${json?['id']}'),
    );
  }

  Future<void> renameTeamFont(String teamId, String fontId, String name) =>
      ask('update-font', {'teamId': teamId, 'id': fontId, 'name': name});

  Future<void> deleteTeamFont(String teamId, String fontId) =>
      ask('delete-font', {'teamId': teamId, 'id': fontId});

  Future<void> deleteTeamFontCut(String teamId, String cutId) =>
      ask('delete-font-variant', {'teamId': teamId, 'id': cutId});
}

/// Style that is still to be uploaded.
class FontUpload {
  FontUpload._({
    required this.family,
    required this.name,
    required this.weight,
    required this.italic,
    required String type,
    required String fileName,
    required Uint8List bytes,
  }) : files = {type: bytes},
       fileNames = [fileName];

  /// Throws a [PenpotFormatException] if Penpot cannot do anything with it.
  factory FontUpload.parse(String fileName, Uint8List bytes) {
    final type = bytes.length < 4
        ? null
        : switch (bytes) {
            [0x4F, 0x54, 0x54, 0x4F, ...] => 'font/otf',
            [0, 1, 0, 0, ...] => 'font/ttf',
            [0x77, 0x4F, 0x46, 0x46, ...] => 'font/woff',
            [0x77, 0x4F, 0x46, 0x32, ...] => 'font/woff2',
            _ => null,
          };
    if (type == null) {
      throw PenpotFormatException(
        tr('“{0}” is not a TTF, OTF or WOFF file.', [fileName]),
      );
    }
    FontFile? file;
    try {
      file = FontFile.parse(bytes);
    } on PenpotFormatException {
      // Penpot goes by the file name for WOFF2 and unpacks it itself.
      if (type != 'font/woff2') rethrow;
    }
    final title = fileName.replaceFirst(RegExp(r'\.[^.]+$'), '');
    final style = file?.style ?? '';
    final source = style.isEmpty ? title : style;
    return FontUpload._(
      family: file == null || file.family == FontFile.unnamed
          ? FontNames.familyOf(title)
          : file.family,
      name: style,
      weight: FontNames.weightOf(source),
      italic: FontNames.isItalic(source),
      type: type,
      fileName: fileName,
      bytes: bytes,
    );
  }

  /// Font on the server that the style belongs to. If the family exists
  /// already, it is its identifier.
  String fontId = newId();
  String family;
  final String name;
  final int weight;
  final bool italic;

  /// One file per format.
  final Map<String, Uint8List> files;
  final List<String> fileNames;
  bool isUploading = false;

  String get label =>
      TeamFontCut(id: '', weight: weight, italic: italic, name: name).label;

  /// Adds the same style in another format.
  bool absorb(FontUpload other) {
    if (isUploading ||
        family != other.family ||
        weight != other.weight ||
        italic != other.italic) {
      return false;
    }
    for (final MapEntry(:key, :value) in other.files.entries) {
      files[key] = value;
    }
    fileNames.addAll(other.fileNames);
    return true;
  }
}

/// Reads family, weight and slant from the name of a style or a file, like
/// `common/media.cljc` in Penpot. What the font itself says as a number does
/// not count there.
abstract final class FontNames {
  static const String _start = r'(?:^|[-_\s])';
  static const String _end = r'(?=[-_\s]|$|italic\b|oblique\b)';

  static final RegExp _glued = RegExp(
    '(black|bold|heavy|solid|medium|light|thin|hairline|regular|normal)'
    r'(italic|oblique)(?=[-_\s]|$)',
    caseSensitive: false,
  );
  static final RegExp _suffix = RegExp(
    r'[-_\s]+(?:vf|v[0-9]+)$',
    caseSensitive: false,
  );
  static final RegExp _tokens = RegExp(
    r'(^|[-_\s])((?:extra|ultra)\s*black|(?:extra|ultra|semi|demi)\s*bold'
    r'|(?:extra|ultra)\s*light|hairline|thin|light|normal|regular|medium|bold'
    r'|black|heavy|solid|italic|oblique)(?=[-_\s]|$)',
    caseSensitive: false,
  );

  static final List<(RegExp, int)> _weights = [
    for (final (names, weight) in const [
      ('hairline|thin', 100),
      (r'(?:extra|ultra)\s*light', 200),
      ('light', 300),
      ('normal|regular', 400),
      ('medium', 500),
      (r'(?:semi|demi)\s*bold', 600),
      (r'(?:extra|ultra)\s*bold', 800),
      ('bold', 700),
      (r'(?:extra|ultra)\s*black', 950),
      ('black|heavy|solid', 900),
    ])
      (RegExp('$_start(?:$names)$_end', caseSensitive: false), weight),
  ];
  static final RegExp _italic = RegExp(
    '$_start(?:italic|oblique)(?:[-_\\s]|\$)|(?:italic|oblique)\$',
    caseSensitive: false,
  );

  static String _normal(String name) => name
      .replaceAllMapped(_glued, (match) => '${match[1]} ${match[2]}')
      .replaceAll(_suffix, '');

  static int weightOf(String name) {
    final text = _normal(name);
    for (final (pattern, weight) in _weights) {
      if (pattern.hasMatch(text)) return weight;
    }
    return 400;
  }

  static bool isItalic(String name) => _italic.hasMatch(_normal(name));

  /// From a file name without its extension.
  static String familyOf(String name) {
    final text = _normal(name)
        .replaceAllMapped(_tokens, (match) => match[1]!)
        .replaceAll(RegExp(r'[-_\s]+'), ' ')
        .trim();
    return text.isEmpty ? name : text;
  }

  /// Whether Penpot accepts [family] as a name.
  static bool isValid(String family) =>
      family.trim().isNotEmpty &&
      family.length <= 250 &&
      RegExp(r'^[\p{L}\d _.-]+$', unicode: true).hasMatch(family);
}
