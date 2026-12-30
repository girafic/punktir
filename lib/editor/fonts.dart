import '../format/json_utils.dart';
import '../l10n/l10n.dart';
import '../model/document.dart';
import '../model/shape.dart';

/// Style of a font as Penpot stores it.
class FontVariant {
  const FontVariant(this.id, this.weight, {this.italic = false});

  final String id;
  final int weight;
  final bool italic;

  String get label => italic ? tr('{0} italic', [weight]) : '$weight';
}

class FontFamily {
  const FontFamily({
    required this.id,
    required this.family,
    required this.variants,
    String? name,
  }) : name = name ?? family;

  /// One that is installed on this device, with its styles [cuts].
  factory FontFamily.installed(String family, Iterable<CutStyle> cuts) =>
      FontFamily(
        id:
            '$_device'
            '${family.toLowerCase().replaceAll(_noLetters, '-')}',
        family: family,
        variants: [
          for (final (:weight, :italic)
              in cuts.toList()..sort(
                (a, b) => a.weight != b.weight
                    ? a.weight - b.weight
                    : (a.italic ? 1 : 0) - (b.italic ? 1 : 0),
              ))
            FontVariant(
              weight != 400
                  ? '$weight${italic ? 'italic' : ''}'
                  : italic
                  ? 'italic'
                  : 'regular',
              weight,
              italic: italic,
            ),
        ],
      );

  static const String _device = 'device-';
  static final RegExp _noLetters = RegExp(r'[^\p{L}\p{N}]+', unicode: true);

  /// Whether [fontId] stands for an installed font. Penpot does not know those
  /// and shows a substitute, as for a deleted one of the team.
  static bool isInstalled(String fontId) => fontId.startsWith(_device);

  /// `fontId` in the file, for example `gfont-work-sans`.
  final String id;

  /// `fontFamily` in the file.
  final String family;
  final String name;
  final List<FontVariant> variants;

  /// The regular style, otherwise the first, like `get-default-variant` in
  /// Penpot.
  FontVariant get regular {
    for (final variant in variants) {
      if (variant.id == 'regular') return variant;
    }
    return variants.first;
  }

  /// Attributes for [variant] on the text spans.
  Json attrsFor(FontVariant variant) => {
    'fontId': id,
    'fontFamily': family,
    'fontVariantId': variant.id,
    'fontWeight': '${variant.weight}',
    'fontStyle': variant.italic ? 'italic' : 'normal',
  };
}

/// Attributes for the font [name] from [fonts] with the style closest to
/// [weight] and [italic]. `null` if the font does not exist.
Json? nearestFont(
  Iterable<FontFamily> fonts,
  String name, {
  required double weight,
  required bool italic,
}) {
  final wanted = name.toLowerCase();
  for (final font in fonts) {
    if (font.name.toLowerCase() != wanted &&
        font.family.toLowerCase() != wanted) {
      continue;
    }
    double distance(FontVariant v) =>
        (v.weight - weight).abs() + (v.italic == italic ? 0 : 2000);
    return font.attrsFor(
      font.variants.reduce((a, b) => distance(b) < distance(a) ? b : a),
    );
  }
  return null;
}

/// Weight and slant of a style.
typedef CutStyle = ({int weight, bool italic});

/// The style from [cuts] that a browser picks for [weight] and [italic].
CutStyle closestCut(
  Iterable<CutStyle> cuts,
  int weight, {
  required bool italic,
}) {
  final same = cuts.where((cut) => cut.italic == italic);
  return (same.isEmpty ? cuts : same).reduce(
    (a, b) => _score(b.weight, weight) > _score(a.weight, weight) ? b : a,
  );
}

/// How well [has] matches [wanted], Skia calculates the same way
/// (`matchStyleCSS3`).
int _score(int has, int wanted) {
  if (has == wanted) return 1000;
  if (wanted < 400) return has < wanted ? 1000 - wanted + has : 1000 - has;
  if (wanted > 500) return has > wanted ? 1000 + wanted - has : has;
  if (has > wanted && has <= 500) return 1000 + wanted - has;
  return has < wanted ? 500 + has : 1000 - has;
}

/// What the app brings along: per family the styles and their files under
/// `assets/fonts/`.
const Map<String, Map<CutStyle, String>> bundledFonts = {
  'Work Sans': {
    (weight: 400, italic: false): 'WorkSans-400',
    (weight: 500, italic: false): 'WorkSans-500',
    (weight: 600, italic: false): 'WorkSans-600',
    (weight: 700, italic: false): 'WorkSans-700',
  },
  'Roboto Mono': {(weight: 400, italic: false): 'RobotoMono-400'},
  'sourcesanspro': {
    (weight: 200, italic: false): 'sourcesanspro-extralight',
    (weight: 200, italic: true): 'sourcesanspro-extralightitalic',
    (weight: 300, italic: false): 'sourcesanspro-light',
    (weight: 300, italic: true): 'sourcesanspro-lightitalic',
    (weight: 400, italic: false): 'sourcesanspro-regular',
    (weight: 400, italic: true): 'sourcesanspro-italic',
    (weight: 600, italic: false): 'sourcesanspro-semibold',
    (weight: 600, italic: true): 'sourcesanspro-semibolditalic',
    (weight: 700, italic: false): 'sourcesanspro-bold',
    (weight: 700, italic: true): 'sourcesanspro-bolditalic',
    (weight: 900, italic: false): 'sourcesanspro-black',
    (weight: 900, italic: true): 'sourcesanspro-blackitalic',
  },
};

/// Penpot's own font, it is included here.
const FontFamily sourceSans = FontFamily(
  id: 'sourcesanspro',
  family: 'sourcesanspro',
  name: 'Source Sans Pro',
  variants: [
    FontVariant('200', 200),
    FontVariant('200italic', 200, italic: true),
    FontVariant('300', 300),
    FontVariant('300italic', 300, italic: true),
    FontVariant('regular', 400),
    FontVariant('italic', 400, italic: true),
    FontVariant('600', 600),
    FontVariant('600italic', 600, italic: true),
    FontVariant('bold', 700),
    FontVariant('bolditalic', 700, italic: true),
    FontVariant('black', 900),
    FontVariant('blackitalic', 900, italic: true),
  ],
);

/// All fonts that Penpot offers out of the box.
class FontCatalog {
  const FontCatalog([
    this.fonts = const [sourceSans],
    this.team = const [],
    this.teamId,
    this.device = const [],
  ]);

  /// Reads `assets/gfonts.txt`: per line the name and the styles as a bit mask,
  /// the lower nine bits for 100 to 900, the upper ones for the italics.
  factory FontCatalog.parse(String index) => FontCatalog([
    sourceSans,
    for (final line in index.split('\n'))
      if (line.split(';') case [final String family, final String bits])
        _google(family, bits),
  ]);

  final List<FontFamily> fonts;

  /// Custom fonts of the team that owns the open file. They are in [fonts] as
  /// well.
  final List<FontFamily> team;

  /// That team. A file on this device has none.
  final String? teamId;

  /// Fonts that are installed here and that Penpot does not offer. They are not
  /// in [fonts], because nobody else has to have them.
  final List<FontFamily> device;

  FontCatalog withTeam(String? id, List<FontFamily> team) => FontCatalog(
    [
      for (final font in fonts)
        if (!this.team.contains(font)) font,
      ...team,
    ],
    team,
    id,
    device,
  );

  /// [device] without what Penpot has as well.
  FontCatalog withDevice(List<FontFamily> device) {
    final known = {for (final font in fonts) font.name.toLowerCase()};
    return FontCatalog(fonts, team, teamId, [
      for (final font in device)
        if (!known.contains(font.name.toLowerCase())) font,
    ]);
  }

  static FontFamily _google(String family, String bits) {
    final mask = int.parse(bits, radix: 16);
    return FontFamily(
      id: 'gfont-${slug(family)}',
      family: family,
      variants: [
        for (var i = 0; i < 9; i++) ...[
          if ((mask >> i) & 1 == 1)
            FontVariant(i == 3 ? 'regular' : '${i + 1}00', (i + 1) * 100),
          if ((mask >> (i + 9)) & 1 == 1)
            FontVariant(
              i == 3 ? 'italic' : '${i + 1}00italic',
              (i + 1) * 100,
              italic: true,
            ),
        ],
      ],
    );
  }

  /// Part of `fontId` for a Google font.
  static String slug(String family) =>
      family.toLowerCase().replaceAll(RegExp('[^a-z0-9]+'), '-');

  FontFamily? operator [](String id) {
    for (final font in FontFamily.isInstalled(id) ? device : fonts) {
      if (font.id == id) return font;
    }
    return null;
  }

  /// Fonts that already occur in [document], sorted by name.
  ///
  /// Custom fonts of a team are not in the file, their styles are only known as
  /// far as they are used.
  List<FontFamily> usedIn(PenpotDocument document) {
    final custom = <String, FontFamily>{};
    final known = <String, FontFamily>{};
    void visit(Json node) {
      final id = node['fontId'];
      final family = node['fontFamily'];
      if (id is String &&
          id.isNotEmpty &&
          family is String &&
          family.isNotEmpty) {
        final font = known[id] ?? (custom.containsKey(id) ? null : this[id]);
        if (font != null) {
          known[id] = font;
        } else {
          final variant = node['fontVariantId'];
          final so = custom[id]?.variants ?? const [];
          if (variant is String &&
              variant.isNotEmpty &&
              !so.any((v) => v.id == variant)) {
            custom[id] = FontFamily(
              id: id,
              family: family,
              // A team font can have the same name as one from Google.
              name: FontFamily.isInstalled(id)
                  ? family
                  : tr('{0} (team)', [family]),
              variants: [
                ...so,
                FontVariant(
                  variant,
                  doubleOr(node['fontWeight'], 400).round(),
                  italic: node['fontStyle'] == 'italic',
                ),
              ]..sort((a, b) => a.weight.compareTo(b.weight)),
            );
          }
        }
      }
      asJsonList(node['children']).forEach(visit);
    }

    for (final page in document.pages) {
      for (final shape in page.objects.values) {
        if (shape.type != ShapeType.text) continue;
        if (asJson(shape.json['content']) case final content?) visit(content);
      }
    }
    return [...known.values, ...custom.values]
      ..sort((a, b) => a.name.toLowerCase().compareTo(b.name.toLowerCase()));
  }
}
