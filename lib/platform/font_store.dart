import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:path_provider/path_provider.dart';

import '../editor/fonts.dart';
import '../format/font_file.dart';
import '../format/json_utils.dart';
import '../format/penpot_package.dart' show PenpotFormatException;
import '../l10n/l10n.dart';
import '../model/document.dart';
import '../model/shape.dart';
import '../online/team_fonts.dart';
import '../render/font_check.dart';
import '../render/font_requests.dart';
import '../render/loaded_fonts.dart';
import '../spec/web_fonts.dart';
import 'font_sources.dart';
import 'system_fonts.dart';

/// Where a font is currently coming from.
enum FontState {
  bundled('Included in the app'),
  own('From your font files'),
  team('From the Penpot team'),
  downloaded('Downloaded'),
  device('Installed on this device'),
  loading('Loading…'),
  offline('Missing, the source of fonts cannot be reached'),
  unlisted('Missing, the source of fonts does not have it'),
  switchedOff('Missing, downloading fonts is off'),
  unreachable('Missing, the Penpot server does not provide it right now'),
  missing('Missing, the canvas shows a substitute font');

  const FontState(this._label);

  final String _label;
  String get label => tr(_label);

  bool get isMissing => index >= offline.index;
}

/// A font file. Without [part] it stands for the family.
typedef _Loaded = ({String? part, FontFile file});

/// The server is there, but it does not have the file.
class FontNotFound extends HttpException {
  const FontNotFound(super.message, {super.uri});
}

/// Gets the fonts that a file needs: own files, otherwise those of the Penpot
/// team or Google Fonts from the chosen [source]. Everything stays in the data folder of the app
/// and works offline afterwards.
class FontStore extends ChangeNotifier {
  FontStore({
    Future<Directory> Function()? folder,
    Future<Uint8List> Function(Uri uri)? fetch,
    Future<List<FontFile>> Function(String family) device = SystemFonts.of,
    Future<List<InstalledFont>> Function() list = SystemFonts.all,
    Future<Set<String>> Function(Set<String> families)? ask,
  }) : _folder = folder ?? _standard,
       _fetch = fetch ?? _get,
       _device = device,
       _list = list,
       _ask = ask ?? (SystemFonts.mustAsk ? SystemFonts.ask : null);

  final Future<Directory> Function() _folder;
  final Future<Uint8List> Function(Uri uri) _fetch;
  final Future<List<FontFile>> Function(String family) _device;
  final Future<List<InstalledFont>> Function() _list;
  final Future<Set<String>> Function(Set<String> families)? _ask;

  late final FontCatalog _catalog;
  late final Future<void> _ready;
  FontSource _source = FontSource.server;

  /// Someone was faster than the index.
  bool _isChosen = false;
  Future<GoogleFontFiles>? _places;

  /// Own files per family, in the folder `own`.
  final Map<String, List<String>> _own = {};
  final Set<String> _ownLoaded = {};

  /// Fonts of Penpot teams by their `fontId`.
  final Map<String, TeamFont> _team = {};

  /// Downloads a font file from the Penpot server. Without it, there is only
  /// what is on the device already.
  Future<Uint8List> Function(String fileId)? fetchTeam;

  /// Penpot servers that the app is signed in to.
  Iterable<Uri> Function()? servers;

  /// What is settled, with or without a font.
  final Set<FontCut> _settled = {};
  final Set<FontCut> _waiting = {};
  final Set<String> _unreachable = {};
  final Set<String> _unlisted = {};

  /// Everything that is installed on this device, sorted by name. Empty until
  /// someone could choose a font.
  List<FontFamily> get device => _onDevice;
  List<FontFamily> _onDevice = const [];
  bool _isListed = false;

  Future<void> _listDevice() async {
    if (_isListed) return;
    _isListed = true;
    try {
      final fonts = [
        for (final (:family, :cuts) in await _list())
          // The system hides these too.
          if (!family.startsWith('.') && cuts.isNotEmpty)
            FontFamily.installed(family, cuts),
      ]..sort((a, b) => a.name.toLowerCase().compareTo(b.name.toLowerCase()));
      if (_isDisposed) return;
      _onDevice = List.unmodifiable(fonts);
      notifyListeners();
    } on Exception catch (error) {
      debugPrint('Installed fonts: $error');
    }
  }

  /// Families whose files come from the system.
  final Set<String> _installed = {};

  /// Those that the iPad only gives after asking. It forgets that with every
  /// start of the app.
  final Set<String> _found = {};
  Future<void>? _work;
  Object? _collecting;
  bool _isDisposed = false;

  static Future<Directory> _standard() async {
    final path = (await getApplicationSupportDirectory()).path;
    final folder = Directory('$path/fonts');
    // The name before 0.41.
    final old = Directory('$path/schriften');
    if (old.existsSync() && !folder.existsSync()) old.renameSync(folder.path);
    return folder;
  }

  FontSource get source => _source;
  set source(FontSource value) {
    _isChosen = true;
    if (value == _source) return;
    _source = value;
    retry();
    unawaited(_saveIndex());
    notifyListeners();
  }

  /// From now on, every text that is drawn reports here what it needs.
  void start(Future<FontCatalog> catalog) {
    // Every tab starts it, the first one is enough.
    if (_isStarted) return;
    _isStarted = true;
    _ready = () async {
      _catalog = await catalog;
      await _readIndex();
    }();
    FontRequests.handler = _want;
    FontRequests.lister = _listDevice;
  }

  bool _isStarted = false;

  /// Makes the fonts of a team known. Only what is needed gets loaded.
  Future<void> addTeam(Iterable<TeamFont> fonts) async {
    if (fonts.isEmpty) return;
    await _ready;
    if (_isDisposed) return;
    for (final font in fonts) {
      _team[font.fontId] = font;
      _settled.removeWhere((cut) => cut.fontId == font.fontId);
    }
    await _saveIndex();
    if (!_isDisposed) notifyListeners();
  }

  bool _want(FontCut cut) {
    if (_settled.contains(cut)) return false;
    if (_waiting.add(cut)) _work ??= _run();
    return true;
  }

  /// Requests what [document] uses, even on pages that nobody has seen yet.
  /// Otherwise it would be missing later without a connection.
  Future<void> collect(PenpotDocument document) async {
    retry();
    final turn = _collecting = Object();
    var count = 0;
    for (final page in document.pages) {
      for (final shape in page.objects.values) {
        if (shape.type != ShapeType.text) continue;
        FontRequests.cutsIn(shape.json['content']).forEach(_want);
        if (++count % 500 > 0) continue;
        await Future<void>.delayed(Duration.zero);
        if (_isDisposed || !identical(turn, _collecting)) return;
      }
    }
  }

  /// Waits until the fonts of [shapes] are there or it is certain that they are
  /// missing, but not forever.
  Future<void> ready(Iterable<Shape> shapes) async {
    for (final shape in shapes) {
      if (shape.type == ShapeType.text) {
        FontRequests.cutsIn(shape.json['content']).forEach(_want);
      }
    }
    await _work?.timeout(const Duration(seconds: 30), onTimeout: () {});
  }

  /// Tries again at the next drawing what could not be reached.
  void retry() {
    final missing = {..._unreachable, ..._unlisted};
    _settled.removeWhere((cut) => missing.contains(cut.family));
    _unreachable.clear();
    _unlisted.clear();
  }

  FontState stateOf(String fontId, String family) {
    if (_own.containsKey(family)) return FontState.own;
    if (_installed.contains(family)) return FontState.device;
    if (_team.containsKey(fontId)) {
      if (LoadedFonts.cutsOf(family).isNotEmpty) return FontState.team;
      if (FontRequests.loading.contains(family)) return FontState.loading;
      if (_unreachable.contains(family)) return FontState.unreachable;
    }
    if (_isGoogle(fontId) && LoadedFonts.cutsOf(family).isNotEmpty) {
      return FontState.downloaded;
    }
    if (bundledFonts.containsKey(family)) return FontState.bundled;
    if (FontRequests.loading.contains(family)) return FontState.loading;
    if (fontIsAvailable(family)) return FontState.device;
    if (!_isGoogle(fontId)) return FontState.missing;
    if (_source == FontSource.none) return FontState.switchedOff;
    return _unreachable.contains(family)
        ? FontState.offline
        : _unlisted.contains(family)
        ? FontState.unlisted
        : FontState.missing;
  }

  static bool _isGoogle(String fontId) => fontId.startsWith('gfont-');

  /// Whether installed fonts of other apps only come with [findInstalled].
  bool get mustAsk => _ask != null;

  /// Looks for [families] among the installed fonts, and returns those that are
  /// there. From then on, they come by themselves.
  Future<Set<String>> findInstalled(Iterable<String> families) async {
    await _ready;
    final found = <String>{};
    for (final family in await _ask?.call(families.toSet()) ?? <String>{}) {
      if (await _loadInstalled(family)) found.add(family);
    }
    if (found.isEmpty || _isDisposed) return found;
    _found.addAll(found);
    _unreachable.removeAll(found);
    notifyListeners();
    await _saveIndex();
    return found;
  }

  // --- Loading --------------------------------------------------------------

  Future<void> _run() async {
    await _ready;
    while (_waiting.isNotEmpty && !_isDisposed) {
      final cuts = _waiting.toList();
      final families = <String, List<FontCut>>{};
      for (final cut in cuts) {
        (families[cut.family] ??= []).add(cut);
      }
      await Future.wait([
        for (final MapEntry(:key, :value) in families.entries)
          _serve(key, value),
      ]);
      _settled.addAll(cuts);
      _waiting.removeAll(cuts);
    }
    _work = null;
    if (!_isDisposed) notifyListeners();
  }

  Future<void> _serve(String family, List<FontCut> cuts) async {
    await _find(family, cuts);
    if (LoadedFonts.cutsOf(family).isNotEmpty ||
        bundledFonts.containsKey(family)) {
      return;
    }
    if (_ask != null && _found.contains(family)) {
      if ((await _ask({family})).isEmpty) {
        // Not installed any more.
        _found.remove(family);
        await _saveIndex();
      } else if (await _loadInstalled(family)) {
        return;
      }
    }
    // The canvas has the font already. But only its file knows the outlines, which
    // paths and PDFs need. Windows knows some under another name.
    if (fontIsAvailable(family) ||
        cuts.any((cut) => FontFamily.isInstalled(cut.fontId))) {
      await _loadInstalled(family);
    }
  }

  /// `false` if there is nothing to load.
  Future<bool> _loadInstalled(String family) async {
    try {
      final files = await _device(family);
      // Those only have the outlines of their default state. The canvas gets
      // along better with what it has.
      if (files.any((file) => file.isVariable) && fontIsAvailable(family)) {
        return false;
      }
      for (final file in files) {
        await LoadedFonts.add(family, file);
      }
      if (files.isNotEmpty) _installed.add(family);
      return files.isNotEmpty;
    } on Exception catch (error) {
      debugPrint('Font $family: $error');
      return false;
    }
  }

  Future<void> _find(String family, List<FontCut> cuts) async {
    try {
      if (_own[family] case final files?) return await _loadOwn(family, files);
      final team = cuts.where((cut) => _team.containsKey(cut.fontId));
      if (team.isNotEmpty) await _loadTeam(family, team);
      final google = cuts.where((cut) => _isGoogle(cut.fontId));
      if (google.isEmpty) return;
      final known = [
        for (final variant
            in _catalog[google.first.fontId]?.variants ?? const <FontVariant>[])
          (weight: variant.weight, italic: variant.italic),
      ];
      final wanted = {
        for (final cut in google)
          known.isEmpty
              ? (weight: cut.weight, italic: cut.italic)
              : closestCut(known, cut.weight, italic: cut.italic),
      };
      final bundled = bundledFonts[family] ?? const <CutStyle, String>{};
      wanted
        ..removeAll(bundled.keys)
        ..removeAll(LoadedFonts.cutsOf(family));
      if (wanted.isEmpty) return;
      final files = await _downloaded(family, wanted);
      if (files.isEmpty) return;
      // Styles loaded later replace the bundled ones of the same family.
      if (LoadedFonts.cutsOf(family).isEmpty) {
        for (final name in bundled.values) {
          final data = await rootBundle.load('assets/fonts/$name.ttf');
          await LoadedFonts.add(
            family,
            FontFile.parse(Uint8List.sublistView(data)),
          );
        }
      }
      for (final (:part, :file) in files) {
        await (part == null
            ? LoadedFonts.add(family, file)
            : LoadedFonts.addPart(family, part, file));
      }
    } on Exception catch (error) {
      debugPrint('Font $family: $error');
    }
  }

  Future<void> _loadTeam(String family, Iterable<FontCut> cuts) async {
    final files = {
      for (final cut in _team[cuts.first.fontId]!.cuts) cut.style: ?cut.fileId,
    };
    if (files.isEmpty) return;
    final wanted = {
      for (final cut in cuts)
        closestCut(files.keys, cut.weight, italic: cut.italic),
    }..removeAll(LoadedFonts.cutsOf(family));
    if (wanted.isEmpty) return;
    final folder = await _subfolder('team');
    FontRequests.loading = {...FontRequests.loading, family};
    if (!_isDisposed) notifyListeners();
    try {
      for (final style in wanted) {
        final id = files[style]!;
        final stored = File('${folder?.path}/$id');
        final isStored = folder != null && stored.existsSync();
        final bytes = isStored
            ? await stored.readAsBytes()
            : await fetchTeam?.call(id);
        if (bytes == null) {
          _unreachable.add(family);
          continue;
        }
        final file = FontFile.parse(bytes);
        if (folder != null && !isStored) await stored.writeAsBytes(bytes);
        await LoadedFonts.add(
          family,
          file.asCut(style.weight, italic: style.italic),
        );
      }
    } on Exception catch (error) {
      debugPrint('Team font $family: $error');
      _unreachable.add(family);
    } finally {
      FontRequests.loading = {...FontRequests.loading}..remove(family);
    }
  }

  /// Gets [wanted], and first what is there from an earlier time, wherever it
  /// came from.
  Future<List<_Loaded>> _downloaded(String family, Set<CutStyle> wanted) async {
    final found = <_Loaded>[];
    final missing = <CutStyle>{};
    for (final cut in wanted) {
      final files = await _stored(family, cut);
      found.addAll(files);
      if (files.isEmpty) missing.add(cut);
    }
    if (missing.isEmpty || _source == FontSource.none) return found;
    FontRequests.loading = {...FontRequests.loading, family};
    if (!_isDisposed) notifyListeners();
    try {
      found.addAll(await _download(family, missing));
    } on FontNotFound catch (error) {
      debugPrint('Font $family: $error');
      _unlisted.add(family);
    } on IOException catch (error) {
      debugPrint('Font $family: $error');
      _unreachable.add(family);
    } finally {
      FontRequests.loading = {...FontRequests.loading}..remove(family);
    }
    return found;
  }

  Future<List<_Loaded>> _download(String family, Set<CutStyle> cuts) async {
    if (_source == FontSource.google) {
      return _fetchAll(family, await _askGoogle(family, cuts));
    }
    if (_source == FontSource.server) {
      for (final server in {...?servers?.call()}) {
        try {
          final places = await (_places ??= _readPlaces());
          final pieces = places.on(server, family, cuts);
          if (pieces.isNotEmpty) return await _fetchAll(family, pieces);
        } on Exception catch (error) {
          // The next one, and in the end Bunny Fonts.
          debugPrint('Font $family: $error');
        }
      }
    }
    final css = await _fetch(BunnyFonts.addressOf(family, cuts));
    final pieces = [
      for (final piece in BunnyFonts.piecesIn(utf8.decode(css), family))
        if (cuts.contains(piece.cut)) piece,
    ];
    if (pieces.isEmpty) throw FontNotFound(tr('Response {0}', ['–']));
    return _fetchAll(family, pieces);
  }

  static Future<GoogleFontFiles> _readPlaces() async => GoogleFontFiles.parse(
    await rootBundle.loadString('assets/gfont-files.txt', cache: false),
  );

  Future<List<FontPiece>> _askGoogle(String family, Set<CutStyle> cuts) async {
    final css = await _fetch(
      Uri.parse(
        googleFontsCss({
          family: {for (final cut in cuts) (cut.italic ? 1 : 0, cut.weight)},
        }),
      ),
    );
    return [
      for (final MapEntry(key: cut, value: uri) in facesIn(
        utf8.decode(css),
      ).entries)
        if (cuts.contains(cut)) (cut: cut, part: null, uri: uri),
    ];
  }

  /// At most so many files at once. Chinese has more than a hundred parts.
  static const int _atOnce = 8;

  Future<List<_Loaded>> _fetchAll(String family, List<FontPiece> pieces) async {
    final files = <FontPiece, Uint8List>{};
    final left = pieces.reversed.toList();
    await Future.wait([
      for (var i = 0; i < _atOnce; i++)
        () async {
          while (left.isNotEmpty) {
            final piece = left.removeLast();
            files[piece] = await _fetch(piece.uri);
          }
        }(),
    ]);
    final result = <_Loaded>[];
    for (final cut in {for (final piece in pieces) piece.cut}) {
      final own = {
        for (final piece in pieces)
          if (piece.cut == cut) piece.part: files[piece]!,
      };
      result.addAll(_read(own, cut));
      await _store(family, cut, own);
    }
    return result;
  }

  /// Latin is what most texts start with, so that part stands for the family.
  static List<_Loaded> _read(Map<String?, Uint8List> parts, CutStyle cut) {
    final main = parts.containsKey(_mainPart) ? _mainPart : parts.keys.first;
    return [
      for (final MapEntry(key: part, value: bytes) in parts.entries)
        (
          part: part == main ? null : part,
          file: FontFile.parse(bytes).asCut(cut.weight, italic: cut.italic),
        ),
    ];
  }

  static const String _mainPart = 'latin';

  static String _nameOf(String family, CutStyle cut) =>
      '${FontCatalog.slug(family)}-${cut.weight}${cut.italic ? 'i' : ''}';

  /// Whole files are in the folder `google`, even if a Penpot server has passed
  /// them on. Every style in parts has a folder of its own in `parts`.
  Future<List<_Loaded>> _stored(String family, CutStyle cut) async {
    final name = _nameOf(family, cut);
    try {
      final whole = File('${(await _subfolder('google'))?.path}/$name.ttf');
      if (whole.existsSync()) {
        return _read({null: await whole.readAsBytes()}, cut);
      }
      final parts = Directory('${(await _subfolder('parts'))?.path}/$name');
      if (!parts.existsSync()) return const [];
      return _read({
        for (final file in parts.listSync().whereType<File>())
          file.uri.pathSegments.last: await file.readAsBytes(),
      }, cut);
    } on Exception catch (error) {
      // Damaged, then it is loaded again.
      debugPrint('Font $family: $error');
      return const [];
    }
  }

  Future<void> _store(
    String family,
    CutStyle cut,
    Map<String?, Uint8List> parts,
  ) async {
    final name = _nameOf(family, cut);
    try {
      if (parts[null] case final whole?) {
        final folder = await _subfolder('google');
        if (folder == null) return;
        await File('${folder.path}/$name.ttf').writeAsBytes(whole);
        return;
      }
      final all = await _subfolder('parts');
      if (all == null) return;
      // It only gets its name when it is complete.
      final fresh = Directory('${all.path}/$name.new');
      if (fresh.existsSync()) await fresh.delete(recursive: true);
      await fresh.create();
      for (final MapEntry(key: part, value: bytes) in parts.entries) {
        await File('${fresh.path}/$part').writeAsBytes(bytes);
      }
      final folder = Directory('${all.path}/$name');
      if (folder.existsSync()) await folder.delete(recursive: true);
      await fresh.rename(folder.path);
    } on FileSystemException catch (error) {
      debugPrint('Font $family: $error');
    }
  }

  /// Styles and files in the answer from Google. Addresses other than its file
  /// server do not count.
  @visibleForTesting
  static Map<CutStyle, Uri> facesIn(String css) {
    final faces = <CutStyle, Uri>{};
    for (final match in RegExp(r'@font-face\s*\{([^}]*)\}').allMatches(css)) {
      final body = match[1]!;
      String? value(String pattern) => RegExp(pattern).firstMatch(body)?[1];
      final weight = int.tryParse(value(r'font-weight:\s*(\d+)') ?? '');
      final uri = Uri.tryParse(value(r'url\(([^)]+)\)') ?? '');
      if (weight == null ||
          uri == null ||
          uri.scheme != 'https' ||
          uri.host != 'fonts.gstatic.com') {
        continue;
      }
      faces[(
            weight: weight,
            italic: value(r'font-style:\s*(\w+)') == 'italic',
          )] =
          uri;
    }
    return faces;
  }

  /// Asks without the identifier of a browser. Then Google sends whole TTF
  /// files instead of split WOFF2, which Flutter cannot read.
  static Future<Uint8List> _get(Uri uri) async {
    final client = HttpClient()
      ..connectionTimeout = const Duration(seconds: 15);
    try {
      final response = await (await client.getUrl(uri)).close();
      final bytes = BytesBuilder(copy: false);
      await response
          .forEach(bytes.add)
          .timeout(
            const Duration(minutes: 2),
            onTimeout: () => throw HttpException(tr('Too slow'), uri: uri),
          );
      if (response.statusCode != HttpStatus.ok) {
        final problem = tr('Response {0}', [response.statusCode]);
        throw const {
              HttpStatus.badRequest,
              HttpStatus.notFound,
            }.contains(response.statusCode)
            ? FontNotFound(problem, uri: uri)
            : HttpException(problem, uri: uri);
      }
      return bytes.takeBytes();
    } finally {
      client.close();
    }
  }

  // --- Own files ------------------------------------------------------------

  /// Takes in [files], without [family] under the name inside. Returns the
  /// families.
  Future<Set<String>> addOwn(List<Uint8List> files, {String? family}) async {
    await _ready;
    final parsed = files.map(FontFile.parse).toList();
    final folder = await _subfolder('own', before: 'eigene');
    if (folder == null) {
      throw PenpotFormatException(tr('The font cannot be saved.'));
    }
    final names = <String>{};
    for (final file in parsed) {
      final name = family ?? file.family;
      names.add(name);
      final stored =
          '${DateTime.now().microsecondsSinceEpoch}-'
          '${file.weight}${file.italic ? 'i' : ''}.ttf';
      await File('${folder.path}/$stored').writeAsBytes(file.bytes);
      (_own[name] ??= []).add(stored);
      if (_ownLoaded.contains(name)) await LoadedFonts.add(name, file);
    }
    await _saveIndex();
    for (final name in names) {
      _unreachable.remove(name);
      _settled.removeWhere((cut) => cut.family == name);
      await _loadOwn(name, _own[name]!);
    }
    if (!_isDisposed) notifyListeners();
    return names;
  }

  /// Forgets the own files of [family]. The engine keeps them until the app
  /// restarts.
  Future<void> removeOwn(String family) async {
    final files = _own.remove(family);
    if (files == null) return;
    await _saveIndex();
    final folder = await _subfolder('own', before: 'eigene');
    for (final name in files) {
      try {
        await File('${folder?.path}/$name').delete();
      } on FileSystemException {
        // Then it was gone already.
      }
    }
    if (!_isDisposed) notifyListeners();
  }

  Future<void> _loadOwn(String family, List<String> files) async {
    if (!_ownLoaded.add(family)) return;
    final folder = await _subfolder('own', before: 'eigene');
    for (final name in files.toList()) {
      final bytes = await File('${folder?.path}/$name').readAsBytes();
      await LoadedFonts.add(family, FontFile.parse(bytes));
    }
  }

  // --- Storage --------------------------------------------------------------

  /// `null` if nothing can be created there. Then everything only applies until
  /// quitting.
  /// [before] is its name in older versions.
  Future<Directory?> _subfolder(String name, {String? before}) async {
    try {
      final path = (await _folder()).path;
      final folder = Directory('$path/$name');
      final old = Directory('$path/$before');
      if (before != null && old.existsSync() && !folder.existsSync()) {
        old.renameSync(folder.path);
      }
      return await folder.create(recursive: true);
    } on Exception catch (error) {
      debugPrint('Folder for fonts: $error');
      return null;
    }
  }

  Future<File> _index() async => File('${(await _folder()).path}/index.json');

  Future<void> _readIndex() async {
    try {
      final file = await _index();
      if (!file.existsSync()) return;
      final json = asJson(jsonDecode(await file.readAsString()));
      if (!_isChosen) {
        _source =
            FontSource.values.asNameMap()['${json?['source']}'] ??
            // Before 0.51 there was only Google, or nothing.
            (json?['google'] == false ? FontSource.none : FontSource.server);
      }
      for (final MapEntry(:key, :value)
          in (asJson(json?['own']) ?? const {}).entries) {
        _own[key] = asStringList(value).toList();
      }
      _found.addAll(asStringList(json?['installed']));
      for (final font in TeamFont.of(asJsonList(json?['team']))) {
        _team[font.fontId] = font;
      }
    } on Exception catch (error) {
      debugPrint('Fonts: $error');
    }
  }

  Future<void> _saveIndex() async {
    try {
      final file = await _index();
      await file.create(recursive: true);
      await file.writeAsString(
        jsonEncode({
          'source': _source.name,
          'own': _own,
          if (_found.isNotEmpty) 'installed': _found.toList(),
          'team': [
            for (final font in _team.values)
              for (final cut in font.cuts)
                {
                  'id': cut.id,
                  'fontId': font.id,
                  'fontFamily': font.family,
                  'fontWeight': cut.weight,
                  'fontStyle': cut.italic ? 'italic' : 'normal',
                  'ttfFileId': ?cut.fileId,
                },
          ],
        }),
        flush: true,
      );
    } on Exception catch (error) {
      debugPrint('Fonts: $error');
    }
  }

  @override
  void dispose() {
    _isDisposed = true;
    if (FontRequests.handler == _want) FontRequests.handler = null;
    if (FontRequests.lister == _listDevice) FontRequests.lister = null;
    super.dispose();
  }
}
