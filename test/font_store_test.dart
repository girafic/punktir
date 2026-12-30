import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:archive/archive.dart' show ZLibEncoder;
import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:punktir/editor/editor_controller.dart';
import 'package:punktir/editor/fonts.dart';
import 'package:punktir/editor/shape_factory.dart';
import 'package:punktir/editor/text_edit.dart';
import 'package:punktir/format/font_file.dart';
import 'package:punktir/format/glyph_outlines.dart';
import 'package:punktir/format/penpot_package.dart';
import 'package:punktir/model/text_content.dart';
import 'package:punktir/online/penpot_client.dart';
import 'package:punktir/online/team_fonts.dart';
import 'package:punktir/pdf/true_type.dart';
import 'package:punktir/platform/font_sources.dart';
import 'package:punktir/platform/font_store.dart';
import 'package:punktir/platform/system_fonts.dart';
import 'package:punktir/render/font_check.dart';
import 'package:punktir/render/font_files.dart';
import 'package:punktir/render/font_requests.dart';
import 'package:punktir/render/loaded_fonts.dart';

import 'fonts.dart';

FontCut cut(String family, {int weight = 400, bool italic = false}) => (
  fontId: 'gfont-${family.toLowerCase().replaceAll(' ', '-')}',
  family: family,
  weight: weight,
  italic: italic,
);

Map<String, Object?> asJsonOf(String text) =>
    jsonDecode(text) as Map<String, Object?>;

Uint8List asset(String name) =>
    File('assets/fonts/$name.ttf').readAsBytesSync();

/// What is in a font, by the names of the tables.
Map<String, Uint8List> tablesOf(Uint8List bytes) {
  final data = ByteData.sublistView(bytes);
  final tables = <String, Uint8List>{};
  for (var i = 0; i < data.getUint16(4); i++) {
    final entry = 12 + i * 16;
    final from = data.getUint32(entry + 8);
    tables[String.fromCharCodes(bytes, entry, entry + 4)] = bytes.sublist(
      from,
      from + data.getUint32(entry + 12),
    );
  }
  return tables;
}

/// Packs a font as WOFF.
Uint8List woffOf(Uint8List ttf) {
  final data = ByteData.sublistView(ttf);
  final count = data.getUint16(4);
  final head = ByteData(44 + count * 20)
    ..setUint32(0, 0x774F4646)
    ..setUint32(4, data.getUint32(0))
    ..setUint16(12, count)
    ..setUint32(16, ttf.length);
  final body = BytesBuilder();
  for (var i = 0; i < count; i++) {
    final from = 12 + i * 16;
    final length = data.getUint32(from + 12);
    final start = data.getUint32(from + 8);
    final raw = Uint8List.sublistView(ttf, start, start + length);
    final packed = const ZLibEncoder().encodeBytes(raw);
    final best = packed.length < length ? packed : raw;
    final to = 44 + i * 20;
    head
      ..setUint32(to, data.getUint32(from))
      ..setUint32(to + 4, head.lengthInBytes + body.length)
      ..setUint32(to + 8, best.length)
      ..setUint32(to + 12, length)
      ..setUint32(to + 16, data.getUint32(from + 4));
    body.add(best);
    while (body.length % 4 != 0) {
      body.addByte(0);
    }
  }
  return Uint8List.fromList([
    ...head.buffer.asUint8List(),
    ...body.takeBytes(),
  ]);
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  setUpAll(loadFonts);

  final catalog = FontCatalog.parse(
    File('assets/gfonts.txt').readAsStringSync(),
  );
  late Directory folder;
  late List<Uri> asked;

  /// Answers like Google: one block per style, with a TTF file behind it. The
  /// characters come from Roboto Mono, that shows in the width.
  Future<Uint8List> google(Uri uri) async {
    asked.add(uri);
    if (uri.host == 'fonts.gstatic.com') {
      return asset(
        uri.path.contains('700') ? 'WorkSans-700' : 'RobotoMono-400',
      );
    }
    final family = uri.queryParameters['family']!;
    final cuts = family.split('@').last.split(';').map((c) => c.split(','));
    return utf8.encode(
      [
        for (final cut in cuts)
          '''
/* latin */
@font-face {
  font-family: '${family.split(':').first}';
  font-style: ${cut.length > 1 && cut.first == '1' ? 'italic' : 'normal'};
  font-weight: ${cut.last};
  font-display: swap;
  src: url(https://fonts.gstatic.com/s/x/${cut.join('-')}.ttf) format('truetype');
}''',
      ].join('\n'),
    );
  }

  FontStore storeWith(
    Future<Uint8List> Function(Uri uri) fetch, {
    FontSource source = FontSource.google,
  }) {
    final index = File('${folder.path}/index.json');
    if (!index.existsSync()) {
      index.writeAsStringSync(jsonEncode({'source': source.name}));
    }
    final store = FontStore(
      folder: () async => folder,
      fetch: fetch,
      device: (_) async => const [],
      list: () async => const [],
    )..start(Future.value(catalog));
    addTearDown(store.dispose);
    return store;
  }

  Future<void> settled(FontStore store) => store.ready(const []);

  setUp(() {
    folder = Directory.systemTemp.createTempSync('fonts');
    asked = [];
  });
  tearDown(() {
    FontRequests.provisional.clear();
    folder.deleteSync(recursive: true);
  });

  test('downloads missing styles from Google and keeps them', () async {
    final store = storeWith(google);
    expect(fontIsAvailable('Lato'), isFalse);
    expect(FontRequests.want(cut('Lato')), isTrue);
    expect(FontRequests.want(cut('Lato', weight: 700)), isTrue);
    await settled(store);
    expect(asked.first.host, 'fonts.googleapis.com');
    expect(asked.first.queryParameters['family'], 'Lato:wght@400;700');
    expect(asked, hasLength(3));
    expect(fontIsAvailable('Lato'), isTrue);
    expect(FontRequests.want(cut('Lato')), isFalse);
    expect(store.stateOf('gfont-lato', 'Lato'), FontState.downloaded);

    // Lato has no style with 600, a browser would take 700.
    expect(FontRequests.want(cut('Lato', weight: 600)), isTrue);
    await settled(store);
    expect(asked, hasLength(3));

    // At the next start everything is on the device. Here only the engine still
    // knows what is loaded, so the folder counts.
    expect(
      [
        for (final file in Directory('${folder.path}/google').listSync())
          file.uri.pathSegments.last,
      ]..sort(),
      ['lato-400.ttf', 'lato-700.ttf'],
    );
  });

  test('takes stored ones without asking', () async {
    Directory('${folder.path}/google').createSync();
    File(
      '${folder.path}/google/oswald-400.ttf',
    ).writeAsBytesSync(asset('RobotoMono-400'));
    final store = storeWith((uri) => throw const SocketException('off'));
    FontRequests.want(cut('Oswald'));
    await settled(store);
    expect(fontIsAvailable('Oswald'), isTrue);
  });

  test('only downloads what the app is missing for “Work Sans”', () async {
    final store = storeWith(google);
    FontRequests.want(cut('Work Sans'));
    FontRequests.want(cut('Work Sans', weight: 600));
    await settled(store);
    expect(asked, isEmpty);
    expect(store.stateOf('gfont-work-sans', 'Work Sans'), FontState.bundled);
    FontRequests.want(cut('Work Sans', italic: true));
    await settled(store);
    expect(asked.first.queryParameters['family'], 'Work Sans:ital,wght@1,400');
    // The interface uses the same font and still needs its styles.
    expect(fontIsAvailable('Work Sans'), isTrue);
  });

  test('without a connection it stays with the fallback font', () async {
    var isOnline = false;
    final store = storeWith((uri) {
      if (!isOnline) throw const SocketException('off');
      return google(uri);
    });
    FontRequests.want(cut('Raleway'));
    await settled(store);
    expect(store.stateOf('gfont-raleway', 'Raleway'), FontState.offline);
    // Do not try again with every drawing.
    expect(FontRequests.want(cut('Raleway')), isFalse);
    isOnline = true;
    store.retry();
    expect(FontRequests.want(cut('Raleway')), isTrue);
    await settled(store);
    expect(store.stateOf('gfont-raleway', 'Raleway'), FontState.downloaded);
  });

  test('asks nobody when it is turned off', () async {
    final store = storeWith(google);
    await settled(store);
    store.source = FontSource.none;
    FontRequests.want(cut('Nunito'));
    await settled(store);
    expect(asked, isEmpty);
    expect(store.stateOf('gfont-nunito', 'Nunito'), FontState.switchedOff);
    await pumpEventQueue();

    // This stays across the restart.
    final again = storeWith(google);
    FontRequests.want(cut('Nunito'));
    await settled(again);
    expect(again.source, FontSource.none);
    expect(asked, isEmpty);
  });

  group('Without Google', () {
    /// Answers like Bunny Fonts, with a file per script.
    Future<Uint8List> bunny(Uri uri) async {
      asked.add(uri);
      if (uri.host != 'fonts.bunny.net') throw const SocketException('off');
      if (uri.path == '/css') {
        final [slug, cuts] = uri.queryParameters['family']!.split(':');
        return utf8.encode(
          [
            for (final cut in cuts.split(','))
              for (final part in ['cyrillic', 'latin-ext', 'latin'])
                for (final weight in [cut.replaceAll('i', '')])
                  for (final style in [cut.endsWith('i') ? 'italic' : 'normal'])
                    '''
/* $part */
@font-face {
  font-family: 'Any';
  font-style: $style;
  font-weight: $weight;
  font-stretch: 100%;
  src: url(https://fonts.bunny.net/$slug/files/$slug-$part-$weight-$style.woff2) format('woff2'), url(https://fonts.bunny.net/$slug/files/$slug-$part-$weight-$style.woff) format('woff');
  unicode-range: U+0301,U+0400-045F;
}''',
          ].join('\n'),
        );
      }
      return woffOf(
        asset(
          uri.path.contains('cyrillic')
              ? 'RobotoMono-400'
              : uri.path.contains('latin-ext')
              ? 'WorkSans-400'
              : 'sourcesanspro-regular',
        ),
      );
    }

    test('the Penpot server hands out the files', () async {
      final store = storeWith(
        (uri) async {
          asked.add(uri);
          return asset('RobotoMono-400');
        },
        source: FontSource.server,
      )..servers = () => [Uri.parse('https://penpot.example/team')];
      FontRequests.want(cut('Karla', weight: 700, italic: true));
      await settled(store);
      expect(asked.single.host, 'penpot.example');
      expect(
        asked.single.path,
        matches(r'^/team/internal/gfonts/font/karla/v\d+/[\w-]+\.ttf$'),
      );
      expect(store.stateOf('gfont-karla', 'Karla'), FontState.downloaded);
      expect(LoadedFonts.cutsOf('Karla'), {(weight: 700, italic: true)});
      expect(File('${folder.path}/google/karla-700i.ttf').existsSync(), isTrue);
    });

    test('Bunny Fonts steps in, one file per script', () async {
      final store = storeWith(
        (uri) async => uri.host == 'penpot.example'
            // An older server shows its start page.
            ? utf8.encode('<!DOCTYPE html><html></html>')
            : await bunny(uri),
        source: FontSource.server,
      )..servers = () => [Uri.parse('https://penpot.example')];
      FontRequests.want(cut('Lora'));
      FontRequests.want(cut('Lora', weight: 700));
      await settled(store);
      expect(
        asked.first.toString(),
        'https://fonts.bunny.net/css?family=lora%3A400%2C700',
      );
      expect(asked, hasLength(7));
      expect(asked.skip(1).every((uri) => uri.path.endsWith('.woff')), isTrue);
      expect(fontIsAvailable('Lora'), isTrue);
      expect(LoadedFonts.cutsOf('Lora'), hasLength(2));
      expect(LoadedFonts.partsFor('Lora', 'Ж'), ['Lora/cyrillic']);
      expect(LoadedFonts.partsFor('Lora', '漢'), isEmpty);
      expect(LoadedFonts.partsFor('Karla', 'Ж'), isEmpty);
      expect(
        [
          for (final file in Directory(
            '${folder.path}/parts/lora-700',
          ).listSync())
            file.uri.pathSegments.last,
        ]..sort(),
        ['cyrillic', 'latin', 'latin-ext'],
      );

      final span = TextContent.parse(
        formatContent(editContent(emptyTextContent, 'Ж'), {
          'fontId': 'gfont-lora',
          'fontFamily': 'Lora',
        }),
      ).paragraphs.single.spans.single;
      expect(FontFiles.fallbackFor(span).first, 'Lora/cyrillic');
    });

    test('parts from the last time are enough offline', () async {
      final parts = Directory('${folder.path}/parts/spectral-400')
        ..createSync(recursive: true);
      for (final (name, file) in [
        ('latin', 'sourcesanspro-regular'),
        ('cyrillic', 'RobotoMono-400'),
      ]) {
        File('${parts.path}/$name').writeAsBytesSync(asset(file));
      }
      final store = storeWith(
        (uri) => throw const SocketException('off'),
        source: FontSource.bunny,
      );
      FontRequests.want(cut('Spectral'));
      await settled(store);
      expect(fontIsAvailable('Spectral'), isTrue);
      expect(LoadedFonts.partsFor('Spectral', 'Ж'), ['Spectral/cyrillic']);
    });

    test('says if a font is not there', () async {
      final store = storeWith(
        (uri) => throw FontNotFound('404', uri: uri),
        source: FontSource.bunny,
      );
      FontRequests.want(cut('Bitter'));
      await settled(store);
      expect(store.stateOf('gfont-bitter', 'Bitter'), FontState.unlisted);
      // Another source may have it.
      store.source = FontSource.google;
      expect(FontRequests.want(cut('Bitter')), isTrue);
      await settled(store);
    });

    test('who had turned Google off keeps it that way', () async {
      for (final (old, source) in [
        (false, FontSource.none),
        (true, FontSource.server),
      ]) {
        File(
          '${folder.path}/index.json',
        ).writeAsStringSync(jsonEncode({'google': old}));
        final store = storeWith(google);
        FontRequests.want(cut('Work Sans'));
        await settled(store);
        expect(store.source, source);
      }
    });

    test('only addresses of Bunny Fonts count', () {
      String face(String url) =>
          '@font-face { font-style: normal; font-weight: 400; src: url($url); }';
      List<String?> read(String css) => [
        for (final piece in BunnyFonts.piecesIn(css, 'Noto Sans JP'))
          piece.part,
      ];
      const files = 'https://fonts.bunny.net/noto-sans-jp/files';
      expect(read(face('$files/noto-sans-jp-latin-ext-400-normal.woff')), [
        'latin-ext',
      ]);
      expect(read(face('$files/noto-sans-jp-[12]-400-normal.woff2')), ['12']);
      expect(
        read(face('https://example.com/a-latin-400-normal.woff')),
        isEmpty,
      );
      expect(read(face('http://fonts.bunny.net/a.woff')), isEmpty);
    });
  });

  test("only counts addresses of Google's file server", () {
    String face(String url) =>
        '@font-face { font-style: normal; font-weight: 400; src: url($url); }';
    // ignore: invalid_use_of_visible_for_testing_member
    const read = FontStore.facesIn;
    expect(read(face('https://fonts.gstatic.com/a.ttf')), hasLength(1));
    expect(read(face('http://fonts.gstatic.com/a.ttf')), isEmpty);
    expect(read(face('https://example.com/a.ttf')), isEmpty);
    expect(read('<html>Error</html>'), isEmpty);
  });

  test('takes own files for a team font', () async {
    final store = storeWith(google);
    const own = (
      fontId: 'custom-1',
      family: 'House font',
      weight: 400,
      italic: false,
    );
    FontRequests.want(own);
    await settled(store);
    expect(store.stateOf('custom-1', 'House font'), FontState.missing);
    expect(
      await store.addOwn([asset('RobotoMono-400')], family: 'House font'),
      {'House font'},
    );
    expect(store.stateOf('custom-1', 'House font'), FontState.own);
    expect(fontIsAvailable('House font'), isTrue);

    final again = storeWith(google);
    FontRequests.want(own);
    await settled(again);
    expect(again.stateOf('custom-1', 'House font'), FontState.own);
    await again.removeOwn('House font');
    expect(Directory('${folder.path}/own').listSync(), isEmpty);
    expect(asked, isEmpty);
  });

  group('on the iPad', () {
    /// What iPadOS knows, but only hands out after it was asked.
    late Map<String, List<Uint8List>> installed;
    late Set<String> given;
    late List<List<Object?>> questions;

    setUp(() {
      debugDefaultTargetPlatformOverride = TargetPlatform.iOS;
      installed = {};
      given = {};
      questions = [];
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(SystemFonts.channel, (call) async {
            switch (call.method) {
              case 'ask':
                final names = call.arguments as List<Object?>;
                questions.add(names);
                given.addAll(names.cast<String>().where(installed.containsKey));
                return [
                  for (final name in names)
                    if (!installed.containsKey(name)) name,
                ];
              default:
                return [
                  if (given.contains(call.arguments))
                    for (final file in installed[call.arguments]!)
                      tablesOf(file),
                ];
            }
          });
    });
    tearDown(() {
      debugDefaultTargetPlatformOverride = null;
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(SystemFonts.channel, null);
    });

    FontStore onPad() {
      final store = FontStore(folder: () async => folder, fetch: google)
        ..start(Future.value(catalog));
      addTearDown(store.dispose);
      return store;
    }

    FontCut custom(String family) =>
        (fontId: 'custom-9', family: family, weight: 400, italic: false);

    test('puts a font together from its tables', () {
      for (final name in ['sans.ttf', 'inter.otf']) {
        final bytes = File('test/fonts/$name').readAsBytesSync();
        final before = tablesOf(bytes);
        final font = FontFile.parse(FontFile.assemble(before));
        expect(font.family, FontFile.parse(bytes).family);
        expect(tablesOf(font.bytes), before);
        expect(font.bytes.sublist(0, 4), bytes.sublist(0, 4));
      }
    });

    test(
      'finds installed fonts when asked, and again at the next start',
      () async {
        installed['Pad font'] = [asset('RobotoMono-400')];
        final store = onPad();
        expect(store.mustAsk, isTrue);
        FontRequests.want(custom('Pad font'));
        await settled(store);
        expect(store.stateOf('custom-9', 'Pad font'), FontState.missing);
        // iPadOS would show a dialog for what it does not know.
        expect(questions, isEmpty);

        expect(await store.findInstalled({'Pad font', 'No such font'}), {
          'Pad font',
        });
        expect(store.stateOf('custom-9', 'Pad font'), FontState.device);
        expect(fontIsAvailable('Pad font'), isTrue);
        expect(LoadedFonts.cutsOf('Pad font'), hasLength(1));
        final index = File('${folder.path}/index.json').readAsStringSync();
        expect(asJsonOf(index)['installed'], ['Pad font']);
        expect(
          folder.listSync(recursive: true).whereType<File>(),
          hasLength(1),
          reason: 'the font itself is not copied',
        );
      },
    );

    test('asks on its own only for what it has found before', () async {
      File('${folder.path}/index.json').writeAsStringSync(
        jsonEncode({
          'installed': ['Pad font two', 'Pad font three'],
        }),
      );
      installed['Pad font two'] = [asset('RobotoMono-400')];
      final store = onPad();
      FontRequests.want(custom('Pad font two'));
      FontRequests.want(custom('Pad font three'));
      FontRequests.want(custom('Pad font four'));
      await settled(store);
      expect(questions, [
        ['Pad font two'],
        ['Pad font three'],
      ]);
      expect(store.stateOf('custom-9', 'Pad font two'), FontState.device);
      expect(store.stateOf('custom-9', 'Pad font three'), FontState.missing);
      // Somebody has removed it.
      final index = File('${folder.path}/index.json').readAsStringSync();
      expect(asJsonOf(index)['installed'], ['Pad font two']);
    });
  });

  test('reads name, weight and slant from a font file', () {
    final bold = FontFile.parse(asset('sourcesanspro-semibolditalic'));
    expect(bold.family, 'Source Sans Pro');
    expect((bold.weight, bold.italic), (600, true));
    final plain = FontFile.parse(asset('WorkSans-500'));
    expect(plain.family, 'Work Sans');
    expect((plain.weight, plain.italic), (500, false));

    Uint8List altered(String signature) =>
        asset('WorkSans-500')..setAll(0, latin1.encode(signature));
    for (final (bytes, message) in [
      (altered('wOFF'), 'damaged'),
      (altered('wOF2'), 'damaged'),
      (altered('ttcf'), 'TTC'),
      (altered('PK\x03\x04'), 'not a TTF'),
      (Uint8List(4), 'damaged'),
      (Uint8List.sublistView(asset('WorkSans-500'), 0, 200), 'damaged'),
    ]) {
      expect(
        () => FontFile.parse(bytes),
        throwsA(
          isA<PenpotFormatException>().having(
            (e) => e.message,
            'message',
            contains(message),
          ),
        ),
      );
    }
  });

  test('unpacks WOFF', () {
    final ttf = asset('sourcesanspro-semibolditalic');
    final font = FontFile.parse(woffOf(ttf));
    expect(font.family, 'Source Sans Pro');
    expect(font.style, 'Semibold Italic');
    expect((font.weight, font.italic), (600, true));
    // Every table is again where the directory says.
    expect(FontFile.parse(font.bytes).family, 'Source Sans Pro');
    expect(font.bytes, hasLength(greaterThan(ttf.length - 512)));
    expect(
      () => FontFile.parse(Uint8List.sublistView(woffOf(ttf), 0, 4000)),
      throwsA(isA<PenpotFormatException>()),
    );
  });

  group('unpacks WOFF2', () {
    Uint8List sample(String name) => File('test/fonts/$name').readAsBytesSync();
    Uint8List table(FontFile font, String tag) {
      final at = TrueTypeFont(font.bytes).table(tag)!;
      return Uint8List.sublistView(
        font.bytes,
        at.offset,
        at.offset + at.length,
      );
    }

    // Outlines, their places and the widths are in a form of their own.
    test('with TrueType outlines', () {
      final before = FontFile.parse(sample('sans.ttf'));
      final after = FontFile.parse(sample('sans.woff2'));
      expect(after.family, before.family);
      expect(after.weight, before.weight);
      for (final tag in ['cmap', 'hmtx', 'GPOS', 'GSUB', 'name']) {
        expect(table(after, tag), table(before, tag), reason: tag);
      }
      final old = GlyphOutlines(TrueTypeFont(before.bytes));
      final now = GlyphOutlines(TrueTypeFont(after.bytes));
      expect(now.font.glyphCount, old.font.glyphCount);
      var points = 0;
      for (var glyph = 0; glyph < old.font.glyphCount; glyph++) {
        expect('${now[glyph]}', '${old[glyph]}', reason: '$glyph');
        points += old[glyph].length;
      }
      expect(points, greaterThan(100));
    });

    test('with PostScript outlines', () {
      final before = FontFile.parse(sample('inter.otf'));
      final after = FontFile.parse(sample('inter.woff2'));
      expect(after.family, before.family);
      for (final tag in ['CFF ', 'cmap', 'hmtx', 'GPOS']) {
        expect(table(after, tag), table(before, tag), reason: tag);
      }
    });

    test('the checksum of the file is right', () {
      final bytes = FontFile.parse(sample('sans.woff2')).bytes;
      final data = ByteData.sublistView(bytes);
      var sum = 0;
      for (var at = 0; at < bytes.length; at += 4) {
        sum = (sum + data.getUint32(at)) & 0xFFFFFFFF;
      }
      expect(sum, 0xB1B0AFBA);
    });

    test('damaged files give a reason', () {
      final bytes = sample('sans.woff2');
      for (final broken in [
        Uint8List.sublistView(bytes, 0, 900),
        Uint8List.fromList(bytes)..fillRange(300, 400, 0x5A),
      ]) {
        expect(
          () => FontFile.parse(broken),
          throwsA(isA<PenpotFormatException>()),
        );
      }
    });

    test('goes to a team under the name in the file', () {
      final upload = FontUpload.parse('x-700.woff2', sample('sans.woff2'));
      expect(upload.files.keys, ['font/woff2']);
      expect(upload.family, FontFile.parse(sample('sans.ttf')).family);
      // Penpot itself goes by the file name.
      final odd = FontUpload.parse(
        'House-Bold.woff2',
        Uint8List.fromList(latin1.encode('wOF2 and nothing else')),
      );
      expect((odd.family, odd.weight), ('House', 700));
    });
  });

  test('reads the English name of several', () {
    final bytes = File('test/fonts/sans.ttf').readAsBytesSync();
    final data = ByteData.sublistView(bytes);
    Uint8List nameTable(List<(int, int, String)> names) {
      final texts = BytesBuilder();
      final records = <int>[];
      for (final (platform, language, name) in names) {
        final raw = platform == 1
            ? latin1.encode(name)
            : [
                for (final unit in name.codeUnits) ...[unit >> 8, unit & 0xFF],
              ];
        final encoding = platform == 3 ? 1 : 0;
        records.addAll([platform, encoding, language, 1, raw.length]);
        records.add(texts.length);
        texts.add(raw);
      }
      final table = ByteData(6 + names.length * 12)
        ..setUint16(2, names.length)
        ..setUint16(4, 6 + names.length * 12);
      for (final (index, value) in records.indexed) {
        table.setUint16(6 + index * 2, value);
      }
      return Uint8List.fromList([
        ...Uint8List.sublistView(table),
        ...texts.takeBytes(),
      ]);
    }

    String familyOf(List<(int, int, String)> names) => FontFile.parse(
      FontFile.assemble({
        for (var i = 0; i < data.getUint16(4); i++)
          if (String.fromCharCodes(bytes, 12 + i * 16, 16 + i * 16)
              case final tag)
            tag: tag == 'name'
                ? nameTable(names)
                : Uint8List.sublistView(
                    bytes,
                    data.getUint32(20 + i * 16),
                    data.getUint32(20 + i * 16) + data.getUint32(24 + i * 16),
                  ),
      }),
    ).family;

    expect(
      familyOf([(1, 0, 'Old'), (3, 0x409, 'English'), (3, 0x411, 'Japanese')]),
      'English',
    );
    expect(familyOf([(1, 5, 'Spanish'), (1, 0, 'Old')]), 'Old');
    expect(familyOf([(3, 0x411, 'Japanese')]), 'Japanese');
  });

  test('passes off a file as another style', () {
    final font = FontFile.parse(asset('WorkSans-400'));
    final bold = font.asCut(700, italic: true);
    expect((bold.weight, bold.italic), (700, true));
    final again = FontFile.parse(bold.bytes);
    expect((again.weight, again.italic), (700, true));
    expect(again.family, 'Work Sans');
    expect(font.weight, 400);
    expect(identical(font.asCut(400, italic: false), font), isTrue);
  });

  group('Installed fonts', () {
    CutStyle style(int weight, {bool italic = false}) =>
        (weight: weight, italic: italic);

    test('have the styles that are in their files', () {
      List<InstalledFont> found(String name) =>
          SystemFonts.fontsIn(File('test/fonts/$name'));
      for (final name in ['sans.ttf', 'inter.otf', 'arabic.ttf']) {
        final font = FontFile.parse(File('test/fonts/$name').readAsBytesSync());
        final (:family, :cuts) = found(name).single;
        expect(family, font.family, reason: name);
        expect(cuts, {
          (weight: font.weight, italic: font.italic),
        }, reason: name);
      }
      // Not a font.
      expect(found('OFL.md'), isEmpty);
      expect(found('nothing.ttf'), isEmpty);
    });

    test('of a variable font are its range of weights', () {
      final plain = File('test/fonts/sans.ttf').readAsBytesSync();
      final axes = ByteData(56)
        ..setUint32(0, 0x00010000)
        ..setUint16(4, 16)
        ..setUint16(6, 2)
        ..setUint16(8, 2)
        ..setUint16(10, 20);
      void axis(int at, String tag, double from, double to) {
        for (final (index, code) in tag.codeUnits.indexed) {
          axes.setUint8(at + index, code);
        }
        axes
          ..setInt32(at + 4, (from * 65536).round())
          ..setInt32(at + 8, (from * 65536).round())
          ..setInt32(at + 12, (to * 65536).round());
      }

      axis(16, 'wdth', 75, 100);
      axis(36, 'wght', 200, 650);
      final file = File('${folder.path}/variable.ttf')
        ..writeAsBytesSync(
          FontFile.assemble({
            ...tablesOf(plain),
            'fvar': axes.buffer.asUint8List(),
          }),
        );
      expect(
        SystemFonts.fontsIn(file).single.cuts,
        {200, 300, 400, 500, 600}.map(style).toSet(),
      );
    });

    test('become fonts with styles like the others', () {
      final font = FontFamily.installed('Helvetica Neue', {
        style(700, italic: true),
        style(400),
        style(700),
        style(400, italic: true),
      });
      expect(font.id, 'device-helvetica-neue');
      expect(
        [for (final variant in font.variants) variant.id],
        ['regular', 'italic', '700', '700italic'],
      );
      expect(font.attrsFor(font.regular), {
        'fontId': 'device-helvetica-neue',
        'fontFamily': 'Helvetica Neue',
        'fontVariantId': 'regular',
        'fontWeight': '400',
        'fontStyle': 'normal',
      });
      // Names in other scripts stay apart.
      expect(
        FontFamily.installed('ヒラギノ', {style(400)}).id,
        isNot(FontFamily.installed('游明朝', {style(400)}).id),
      );
    });

    test('are only offered if Penpot does not have them', () {
      final mine = [
        FontFamily.installed('Futura', {style(500)}),
        FontFamily.installed('lato', {style(400)}),
      ];
      final fonts = catalog.withDevice(mine);
      expect([for (final font in fonts.device) font.family], ['Futura']);
      expect(fonts['device-futura'], mine.first);
      expect(catalog['device-futura'], isNull);
      expect(fonts.fonts, isNot(contains(mine.first)));
      expect(fonts.withTeam('x', const []).device, fonts.device);
    });

    test('are looked for once, when someone could choose one', () async {
      var count = 0;
      final store = FontStore(
        folder: () async => folder,
        fetch: google,
        device: (_) async => const [],
        list: () async {
          count++;
          return [
            (family: 'Zapfino', cuts: {style(400)}),
            (family: '.SF NS', cuts: {style(400)}),
            (family: 'avenir', cuts: {style(400)}),
          ];
        },
      )..start(Future.value(catalog));
      addTearDown(store.dispose);
      await settled(store);
      expect(count, 0);
      var told = 0;
      store.addListener(() => told++);
      FontRequests.lister!();
      FontRequests.lister!();
      await pumpEventQueue();
      expect((count, told), (1, 1));
      expect(
        [for (final font in store.device) font.family],
        ['avenir', 'Zapfino'],
      );
    });

    test('come from their file if the system hides the name', () async {
      final bytes = File('test/fonts/sans.ttf').readAsBytesSync();
      final store = FontStore(
        folder: () async => folder,
        fetch: google,
        device: (family) async =>
            family == 'Punktir Black' ? [FontFile.parse(bytes)] : const [],
        list: () async => const [],
      )..start(Future.value(catalog));
      addTearDown(store.dispose);
      const family = 'Punktir Black';
      expect(fontIsAvailable(family), isFalse);
      FontRequests.want((
        fontId: 'device-punktir-black',
        family: family,
        weight: 400,
        italic: false,
      ));
      await settled(store);
      expect(fontIsAvailable(family), isTrue);
      expect(
        store.stateOf('device-punktir-black', family),
        FontState.device,
      );
      expect(asked, isEmpty);
    });

    test('of the Mac and the iPad come from the system', () async {
      final messenger = TestDefaultBinaryMessengerBinding
          .instance
          .defaultBinaryMessenger;
      messenger.setMockMethodCallHandler(
        SystemFonts.channel,
        (call) async => call.method == 'families'
            ? {
                'Futura': [
                  [500, 0],
                  [500, 1],
                ],
              }
            : null,
      );
      addTearDown(() {
        debugDefaultTargetPlatformOverride = null;
        messenger.setMockMethodCallHandler(SystemFonts.channel, null);
      });
      for (final platform in [TargetPlatform.macOS, TargetPlatform.iOS]) {
        debugDefaultTargetPlatformOverride = platform;
        final (:family, :cuts) = (await SystemFonts.all()).single;
        expect(family, 'Futura');
        expect(cuts, {style(500), style(500, italic: true)});
      }
      debugDefaultTargetPlatformOverride = null;
    });
  });

  group('Team fonts', () {
    TeamFont team(String family) => TeamFont(
      id: family.toLowerCase(),
      family: family,
      cuts: [
        for (final weight in [400, 700])
          TeamFontCut(
            id: '$family-$weight',
            weight: weight,
            italic: false,
            fileId: '$family-$weight',
          ),
      ],
    );
    FontCut cutOf(TeamFont font, [int weight = 400]) => (
      fontId: font.fontId,
      family: font.family,
      weight: weight,
      italic: false,
    );

    test('come from the server and stay on the device', () async {
      final font = team('Teamfont One');
      final files = <String>[];
      final store = storeWith(google)
        ..fetchTeam = (id) async {
          files.add(id);
          return asset('RobotoMono-400');
        };
      // At first nobody knows it.
      FontRequests.want(cutOf(font));
      await settled(store);
      expect(store.stateOf(font.fontId, font.family), FontState.missing);

      await store.addTeam([font]);
      expect(FontRequests.want(cutOf(font)), isTrue);
      expect(FontRequests.want(cutOf(font, 600)), isTrue);
      await settled(store);
      // There is no 600, a browser would take 700.
      expect(files, ['Teamfont One-400', 'Teamfont One-700']);
      expect(LoadedFonts.cutsOf(font.family), {
        (weight: 400, italic: false),
        (weight: 700, italic: false),
      });
      expect(store.stateOf(font.fontId, font.family), FontState.team);
      expect(Directory('${folder.path}/team').listSync(), hasLength(2));
      expect(asked, isEmpty);

      // At the next start the editor still knows it.
      final index = File('${folder.path}/index.json').readAsStringSync();
      expect(index, contains('Teamfont One-700'));
      final again = storeWith(google);
      await settled(again);
      await again.addTeam([team('Teamfont Other')]);
      expect(again.stateOf(font.fontId, font.family), FontState.team);
    });

    test('are missing if the server does not hand them out', () async {
      final font = team('Teamfont Two');
      var isOffline = true;
      final store = storeWith(google)
        ..fetchTeam = (id) async =>
            isOffline ? throw ServerUnreachable() : asset('WorkSans-400');
      await store.addTeam([font]);
      FontRequests.want(cutOf(font));
      await settled(store);
      expect(store.stateOf(font.fontId, font.family), FontState.unreachable);
      expect(FontRequests.want(cutOf(font)), isFalse);
      isOffline = false;
      store.retry();
      expect(FontRequests.want(cutOf(font)), isTrue);
      await settled(store);
      expect(store.stateOf(font.fontId, font.family), FontState.team);
    });
  });

  test('measures text again as soon as its font is there', () async {
    final answer = Completer<void>();
    final store = storeWith((uri) async {
      await answer.future;
      return google(uri);
    });
    final editor = EditorController()..fonts = catalog;
    addTearDown(editor.dispose);
    editor
      ..open(
        await PenpotPackage.read(File('assets/demo.penpot').readAsBytesSync()),
      )
      ..pasteText(
        'Milli Willi',
        at: const Offset(5000, 5000),
        visible: Rect.zero,
      );
    final id = editor.selection.single;
    double width() => editor.page![id]!.selrect.width;
    final before = width();
    final steps = [before];
    final font = catalog['gfont-quicksand']!;
    editor.formatText('Font', font.attrsFor(font.regular));
    final provisional = width();
    editor.refitTexts();
    expect(width(), provisional);
    answer.complete();
    await settled(store);
    editor.refitTexts();
    expect(width(), isNot(closeTo(provisional, 1)));
    steps.add(width());

    // It stays a single step.
    editor.undo();
    expect(width(), steps.first);
    expect(
      editor.page![id]!.text.paragraphs.first.spans.first.fontFamily,
      'sourcesanspro',
    );
    editor.redo();
    expect(width(), steps.last);
  });

  test('Google answers the way the editor expects', () async {
    HttpOverrides.global = null;
    final store = FontStore(
      folder: () async => folder,
      device: (_) async => const [],
      list: () async => const [],
    )..start(Future.value(catalog));
    addTearDown(store.dispose);
    FontRequests.want(cut('Inter'));
    FontRequests.want(cut('Inter', weight: 700, italic: true));
    FontRequests.want(cut('Noto Sans JP', weight: 500));
    await settled(store);
    for (final (family, weight, italic, name) in [
      ('Inter', 400, false, 'inter-400'),
      ('Inter', 700, true, 'inter-700i'),
      ('Noto Sans JP', 500, false, 'noto-sans-jp-500'),
    ]) {
      final file = File('${folder.path}/google/$name.ttf');
      expect(file.existsSync(), isTrue, reason: name);
      final font = FontFile.parse(file.readAsBytesSync());
      // ignore: avoid_print
      print('$name ${font.family} ${font.weight} ${file.lengthSync()} Byte');
      expect(font.family, startsWith(family));
      expect((font.weight, font.italic), (weight, italic));
    }
  }, skip: Platform.environment['GOOGLE_FONTS'] != '1');
}
