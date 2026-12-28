// Compares what heavy pages look like from tiles with the same drawn directly,
// also while editing. Starts as an app of its own:
//
//   flutter run -d macos -t tool/check_tiles.dart
//
// It takes the folder that `check_files.dart` was given once, with the
// `.penpot` files under `files`. The result is beside it in `tiles.txt`, and
// the written files are in `written`, so that other programs can read them.
// `--dart-define=TESTS=Carbon,iOS` only takes files with this in the name.
import 'dart:convert';
import 'dart:io';
import 'dart:math' as math;
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:flutter/widgets.dart';
import 'package:path_provider/path_provider.dart';
import 'package:punktir/format/json_utils.dart';
import 'package:punktir/format/penpot_package.dart';
import 'package:punktir/model/document.dart';
import 'package:punktir/model/shape.dart';
import 'package:punktir/platform/desktop_window.dart';
import 'package:punktir/render/camera.dart';
import 'package:punktir/render/dart_ui_renderer.dart';
import 'package:punktir/render/png_export.dart';

const _wanted = String.fromEnvironment('TESTS');
const _size = Size(1600, 1000);

Future<void> main() async {
  WidgetsFlutterBinding.ensureInitialized();
  runApp(const ColoredBox(color: Color(0xFF18181A)));
  final memo = File(
    '${(await getApplicationSupportDirectory()).path}/check.json',
  );
  final permit = asJson(jsonDecode(memo.readAsStringSync()))!['permit']!;
  final folder = await DesktopWindow.usePermit(base64Decode(permit as String));
  final log = File('$folder/tiles.txt')..writeAsStringSync('');
  void say(String line) {
    debugPrint('TILES $line');
    log.writeAsStringSync('$line\n', mode: FileMode.append);
  }

  Directory('$folder/written').createSync();
  for (final file
      in Directory('$folder/files').listSync().whereType<File>().toList()
        ..sort((a, b) => a.lengthSync().compareTo(b.lengthSync()))) {
    final name = file.uri.pathSegments.last;
    if (!name.endsWith('.penpot') ||
        _wanted.isNotEmpty && !_wanted.split(',').any(name.contains)) {
      continue;
    }
    say('FILE $name');
    try {
      final document = await PenpotPackage.read(await file.readAsBytes());
      final pages = [...document.pages]
        ..sort((a, b) => b.objects.length.compareTo(a.objects.length));
      var edited = document;
      for (final page in pages.take(3)) {
        edited = edited.withPage(await _TileCheck(document, page, say).run());
      }
      File('$folder/written/$name').writeAsBytesSync(
        await PenpotPackage.write(edited),
      );
    } on Object catch (error, stack) {
      say('  ABORTED $error\n$stack');
    }
  }
  say('DONE');
}

class _TileCheck {
  _TileCheck(this.document, this.page, this.say)
    : renderer = DartUiRenderer(alwaysTiles: true)..attach(document);

  final PenpotDocument document;
  final void Function(String line) say;
  final DartUiRenderer renderer;
  PenpotPage page;

  /// The state after a few edits.
  Future<PenpotPage> run() async {
    say('  PAGE “${page.name}”, ${page.objects.length} shapes');
    Rect? all;
    Shape? largest;
    var most = 0;
    for (final id in page.root.children) {
      final shape = page[id]!;
      all = all?.expandToInclude(shape.bounds) ?? shape.bounds;
      final count = page.subtreeOf(id).length;
      if (count > most && !shape.hidden) (most, largest) = (count, shape);
    }
    if (all == null || largest == null) return page;
    // Tiles lie on whole pixels.
    Camera even(Camera camera) => Camera(
      pan: Offset(
        camera.pan.dx.roundToDouble(),
        camera.pan.dy.roundToDouble(),
      ),
      zoom: camera.zoom,
    );
    final whole = even(Camera.fit(all, _size));
    final near = even(
      Camera(pan: _size.center(Offset.zero) - largest.bounds.center),
    );
    // Images arrive one after the other.
    for (final camera in [whole, near]) {
      await _drawn(renderer, camera);
      await _settle();
    }

    Shape? inside;
    var depth = 0;
    for (final shape in page.subtreeOf(largest.id)) {
      final above = page.ancestorsOf(shape.id).toList();
      if (above.length > depth && ![shape, ...above].any((s) => s.hidden)) {
        (depth, inside) = (above.length, shape);
      }
    }
    for (final (name, camera) in [('all', whole), ('100 %', near)]) {
      await _compare('$name, first', camera);
      await _settle();
      await _compare('$name, finished', camera);
      if (inside != null) {
        _move(inside.id, const Offset(30, 20));
        await _compare('$name, one moved', camera);
      }
      for (var i = 0; i < 3; i++) {
        _move(largest.id, const Offset(40, 25));
        await _drawn(renderer, camera);
      }
      await _compare('$name, board moved', camera);
      if (inside != null) {
        _move(inside.id, const Offset(-10, 5));
        await _compare('$name, one moved after that', camera);
      }
      await _settle();
      await _compare('$name, finished again', camera);
    }
    renderer.dispose();
    return page;
  }

  void _move(String id, Offset way) => page = page.withShapes({
    for (final shape in page.subtreeOf(id))
      shape.id: shape.translated(way.dx, way.dy),
  });

  Future<Pixels> _drawn(DartUiRenderer renderer, Camera camera) async {
    final recorder = ui.PictureRecorder();
    // ignore: invalid_use_of_visible_for_testing_member
    renderer.paint(Canvas(recorder), _size, page, camera);
    final picture = recorder.endRecording();
    final image = await picture.toImage(
      _size.width.round(),
      _size.height.round(),
    );
    picture.dispose();
    final pixels = await Pixels.of(image);
    image.dispose();
    return pixels;
  }

  /// Until no more tiles are made.
  Future<void> _settle() async {
    var (made, quiet) = (-1, 0);
    while (quiet < 12) {
      await Future<void>.delayed(const Duration(milliseconds: 100));
      quiet = renderer.tiles.made == made ? quiet + 1 : 0;
      made = renderer.tiles.made;
    }
  }

  /// With a new renderer that knows nothing of what was before.
  Future<void> _compare(String name, Camera camera) async {
    final actual = await _drawn(renderer, camera);
    final other = DartUiRenderer()..attach(document);
    await _drawn(other, camera);
    await Future<void>.delayed(const Duration(milliseconds: 700));
    final expected = await _drawn(other, camera);
    other.dispose();
    final (Uint8List a, Uint8List b) = (actual.rgba, expected.rgba);
    var (sum, visible, most) = (0, 0, 0);
    for (var i = 0; i < a.length; i += 4) {
      var step = 0;
      for (var c = i; c < i + 3; c++) {
        step = math.max(step, (a[c] - b[c]).abs());
      }
      sum += step;
      if (step > 24) visible++;
      if (step > most) most = step;
    }
    final count = a.length ~/ 4;
    say(
      '    $name: ${(sum / count).toStringAsFixed(3)} on average, '
      '${(visible * 100 / count).toStringAsFixed(3)} % visibly different, '
      'at most $most',
    );
  }
}
