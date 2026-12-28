import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:archive/archive.dart';
import 'package:flutter/foundation.dart' show listEquals, setEquals;
import 'package:flutter_test/flutter_test.dart';
import 'package:punktir/format/json_reader.dart';
import 'package:punktir/format/json_utils.dart';
import 'package:punktir/format/penpot_package.dart';
import 'package:punktir/format/zip_file.dart';
import 'package:punktir/model/document.dart';
import 'package:punktir/model/shape.dart';
import 'package:punktir/render/text_layout.dart';

void main() {
  late Uint8List bytes;

  setUpAll(() => bytes = File('assets/demo.penpot').readAsBytesSync());

  test('reads pages in their order and all shapes', () {
    final document = PenpotPackage.decode(bytes);
    expect(document.name, 'Demo');
    expect(document.pages.map((p) => p.name), ['Shapes', 'Second page']);
    expect(document.pages.first.root.children, hasLength(4));
    expect(document.mediaToObject, isNotEmpty);
  });

  test('without a change every entry stays the same byte for byte', () async {
    final before = PenpotPackage.decode(bytes);
    final after = PenpotPackage.decode(await PenpotPackage.write(before));
    expect(after.entries.keys.toSet(), before.entries.keys.toSet());
    final (was, now) = (
      PenpotPackage.collectEntries(before),
      PenpotPackage.collectEntries(after),
    );
    expect(was, hasLength(greaterThan(before.entries.length)));
    for (final path in was.keys) {
      expect(now[path], was[path], reason: path);
    }
  });

  test('a change only affects its shape, foreign attributes stay', () {
    final document = PenpotPackage.decode(bytes);
    final page = document.pages.first;
    final shape = page.objects.values.firstWhere(
      (s) => s.name == 'Corner radii',
    );
    final exotic = Shape({
      ...shape.json,
      'pluginData': {'x': 1},
    });
    final edited = document.withPage(
      page.withShapes({shape.id: exotic.translated(10, 0)}),
    );

    final entries = PenpotPackage.collectEntries(edited);
    final before = PenpotPackage.collectEntries(document);
    final changed = [
      for (final path in entries.keys)
        if (!listEquals(entries[path], before[path])) path,
    ];
    expect(changed.single, endsWith('/${shape.id}.json'));
    final saved = edited.pages.first[shape.id]!;
    expect(saved.json['pluginData'], {'x': 1});
    expect(saved.selrect.left, shape.selrect.left + 10);
  });

  test('thumbnails of changed boards are dropped, others stay', () {
    final source = PenpotPackage.decode(bytes);
    final page = source.pages.first;
    Shape named(String name) =>
        page.objects.values.firstWhere((s) => s.name == name);
    String thumbnail(Shape board) =>
        'files/${page.fileId}/thumbnails/frame/${page.id}/${board.id}.json';
    final edited = named('Corner radii');
    final document = PenpotDocument(
      name: source.name,
      pages: [
        page.withShapes({edited.id: edited.translated(1, 0)}),
      ],
      mediaToObject: source.mediaToObject,
      entries: {
        ...source.entries,
        thumbnail(named('Fills')): Uint8List(1),
        thumbnail(named('Strokes')): Uint8List(1),
      },
    );
    final entries = PenpotPackage.collectEntries(document);
    expect(entries, isNot(contains(thumbnail(named('Fills')))));
    expect(entries, contains(thumbnail(named('Strokes'))));
  });

  test('half emojis can be read and drawn', () async {
    // A converter has cut off the texts in the middle of a character.
    Object? name(String json) =>
        (decodeJson(utf8.encode('{"name": $json}'))! as Map)['name'];
    expect(name(r'"ab\ud83d"'), 'ab\uFFFD');
    expect(name(r'"\uDE00ab"'), '\uFFFDab');
    expect(name(r'"\ud83d\ud83d\ude00!"'), '\uFFFD😀!');
    expect(name(r'"😀 \ud83d\ude00"'), '😀 😀');

    final source = PenpotPackage.decode(bytes);
    final page = source.pages.first;
    final title = page.objects.values.firstWhere((s) => s.name == 'Title');
    final path = 'files/${page.fileId}/pages/${page.id}/${title.id}.json';
    final entries = PenpotPackage.collectEntries(source);
    final entry = utf8.encode(
      utf8
          .decode(entries[path]!)
          .replaceAll('Fills and gradients', r'Fl\ud83d'),
    );
    final archive = Archive();
    for (final MapEntry(:key, :value) in entries.entries) {
      final content = key == path ? entry : value;
      archive.addFile(ArchiveFile(key, content.length, content));
    }
    final broken = PenpotPackage.decode(
      Uint8List.fromList(ZipEncoder().encode(archive)),
    );
    final text = broken.pages.first[title.id]!;
    expect(text.text.paragraphs.single.text, 'Fl\uFFFD');
    expect(() => TextLayout.build(text), returnsNormally);
    // Untouched, the entry stays as it was.
    expect(PenpotPackage.collectEntries(broken)[path], entry);
  });

  test('old and broken files give a clear message', () {
    expect(
      () => PenpotPackage.decode(Uint8List.fromList(List.filled(16, 1))),
      throwsA(isA<PenpotFormatException>()),
    );
  });

  test('a large file is read in parts and stays the same', () async {
    final document = PenpotPackage.decode(bytes);
    final page = document.pages.first;
    final shape = page.objects.values.firstWhere((s) => s.name == 'Title');
    final ids = [
      for (var i = 0; i < 7000; i++)
        '00000000-0000-4000-8000-${i.toRadixString(16).padLeft(12, '0')}',
    ];
    final large = document.withPage(
      page.withShapes({
        for (final (i, id) in ids.indexed)
          id: Shape({
            ...shape.json,
            'id': id,
            'name': 'Größe $i 😀',
            'x': i / 7,
          }),
        kRootId: page.root.patched({
          'shapes': [...page.root.children, ...ids],
        }),
      }),
    );
    final file = await PenpotPackage.write(large);
    final read = await PenpotPackage.read(file);
    final alone = PenpotPackage.decode(file);
    expect(read.pages.first.objects, hasLength(greaterThan(7000)));
    expect(read.entries.keys, unorderedEquals(document.entries.keys));
    for (final (i, page) in read.pages.indexed) {
      for (final shape in page.objects.values) {
        final json = shape.json;
        expect(shape.isOriginal, isTrue);
        expect(sameJson(json, alone.pages[i][shape.id]!.json), isTrue);
        expect(
          sameJson(json, jsonDecode(utf8.decode(shape.entry!.read()))),
          isTrue,
          reason: shape.name,
        );
      }
    }
    // Nothing has changed, so everything is copied.
    final again = Zip.read(await PenpotPackage.write(read));
    final first = Zip.read(file);
    expect(setEquals(again.keys.toSet(), first.keys.toSet()), isTrue);
    for (final path in first.keys) {
      expect(again[path]!.stored, first[path]!.stored, reason: path);
    }
  });

  group('a ZIP file', () {
    test('can have more entries than fit in the small fields', () {
      final items = {
        for (var i = 0; i < 70000; i++)
          'some/entry-$i.json': ZipItem.of(
            utf8.encode('$i'),
            compress: i.isEven,
          ),
      };
      final file = Zip.write(items);
      final own = Zip.read(file);
      expect(own, hasLength(70000));
      expect(utf8.decode(own['some/entry-69999.json']!.read()), '69999');
      expect(utf8.decode(own['some/entry-1234.json']!.read()), '1234');
      final other = ZipDecoder().decodeBytes(file);
      expect(other.files, hasLength(70000));
      expect(
        utf8.decode(other.findFile('some/entry-65540.json')!.readBytes()!),
        '65540',
      );
    });

    test('of another program is read the same', () {
      final long = Uint8List.fromList(List.generate(9000, (i) => i % 251));
      final archive = Archive()
        ..add(ArchiveFile.bytes('packed.bin', long))
        ..add(ArchiveFile.noCompress('plain.bin', long.length, long))
        ..add(ArchiveFile.bytes('empty', Uint8List(0)));
      final items = Zip.read(ZipEncoder().encodeBytes(archive));
      expect(items.keys, unorderedEquals(['packed.bin', 'plain.bin', 'empty']));
      expect(items['packed.bin']!.read(), long);
      expect(items['plain.bin']!.read(), long);
      expect(items['empty']!.read(), isEmpty);
    });

    test('that is cut off is refused', () {
      final file = Zip.write({'a': ZipItem.of(Uint8List(100))});
      expect(
        () => Zip.read(Uint8List.sublistView(file, 0, file.length - 30)),
        throwsFormatException,
      );
    });
  });

  group('shapes are read', () {
    Object? read(String json) => JsonReader().read(utf8.encode(json));

    test('like any other JSON', () {
      for (final json in [
        '{}',
        '[]',
        ' [ 1 , -2,3.5 ,-0.25, 0, 0.0, 1e3, 2.5E-2, 1E+2 ] \n',
        '[123456789012345678, 1234567890123456789012, 0.1234567890123456789]',
        '[900719925474099.1, 9007199254740993, 1.7976931348623157e308]',
        '[0.1, 0.2, 0.3, 1.1, 123.456, 98765.4321, 0.000001, 4.35, 1.005]',
        '[true, false, null, "", "a", {"b": {"c": [[]]}}]',
        r'["\"\\\/\b\f\n\r\t", "\u00e4\u20AC", "\ud83d\ude00", "x\ny"]',
        '["äöü ß", "日本語", "😀 x", "a😀"]',
        '{"a": 1, "a": 2, "ä": 3}',
        '"${'long ' * 40}"',
      ]) {
        final (actual, expected) = (read(json), jsonDecode(json));
        expect(actual, expected, reason: json);
        expect('$actual', '$expected', reason: json);
      }
    });

    test('with numbers of any length', () {
      for (var i = 1; i < 3000; i++) {
        final value = i * i / (i % 97 + 0.37);
        for (final text in [
          '$value',
          value.toStringAsFixed(i % 20),
          value.toStringAsExponential(i % 20),
        ]) {
          expect(read(text), double.parse(text), reason: text);
        }
      }
    });

    test('but nothing broken', () {
      for (final json in [
        '', '{', '[1,]', '{"a"}', '{"a":}', '{a:1}', '[1 2]', '"abc', '01', //
        '1.', '-', '.5', '1e', 'tru', 'nul', '[1]]', '"\\x"', '"\\u12"',
        '"a\nb"',
      ]) {
        expect(() => read(json), throwsFormatException, reason: json);
      }
    });

    test('with the same text only once', () {
      final reader = JsonReader();
      Json next(String id) => asJson(
        reader.read(
          utf8.encode(
            '{"id":"$id","type":"frame","transform":'
            '{"a":1.0,"b":0.0,"c":0.0,"d":1.0,"e":0.0,"f":0.0}}',
          ),
        ),
      )!;
      final first = next('x');
      // More than fit into the table at first.
      for (var i = 0; i < 9000; i++) {
        next('id-$i');
      }
      final second = next('y');
      expect(second['id'], 'y');
      for (final (i, key) in first.keys.indexed) {
        expect(identical(key, second.keys.elementAt(i)), isTrue);
      }
      expect(identical(first['type'], second['type']), isTrue);
      expect(identical(first['transform'], second['transform']), isTrue);
    });
  });
}
