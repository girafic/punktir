// Measures how fast the editor is with large files. Starts as an app of its
// own, only a release build tells something:
//
//   flutter run -d macos --release -t tool/check_speed.dart
//
// It takes the folder that `check_files.dart` was given once, with the
// `.penpot` files under `files`. The result is beside it in `speed.txt`.
// `--dart-define=TESTS=Carbon,iOS` only takes files with this in the name.
//
// Every number is in milliseconds. At 60 frames per second there are 16.7 for
// one, half of that at 120.
import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math' as math;
import 'dart:ui' show FrameTiming;

import 'package:flutter/foundation.dart';
import 'package:flutter/widgets.dart';
import 'package:path_provider/path_provider.dart';
import 'package:punktir/editor/editor_controller.dart';
import 'package:punktir/format/json_utils.dart';
import 'package:punktir/format/penpot_package.dart';
import 'package:punktir/main.dart';
import 'package:punktir/model/document.dart';
import 'package:punktir/model/shape.dart';
import 'package:punktir/platform/desktop_window.dart';
import 'package:punktir/platform/settings.dart';
import 'package:punktir/render/camera.dart';
import 'package:punktir/render/dart_ui_renderer.dart';
import 'package:punktir/render/tile_cache.dart';
import 'package:punktir/ui/viewport.dart';

const _wanted = String.fromEnvironment('TESTS');

Future<void> main() async {
  final binding = WidgetsFlutterBinding.ensureInitialized();
  final memo = File(
    '${(await getApplicationSupportDirectory()).path}/check.json',
  );
  final permit = asJson(jsonDecode(memo.readAsStringSync()))!['permit']!;
  final folder = await DesktopWindow.usePermit(base64Decode(permit as String));
  final log = File('$folder/speed.txt')..writeAsStringSync('');
  void say(String line) {
    debugPrint('SPEED $line');
    log.writeAsStringSync('$line\n', mode: FileMode.append);
  }

  final controller = EditorController();
  runApp(EditorApp(controller: controller, settings: AppSettings()));
  await binding.endOfFrame;
  await Future<void>.delayed(const Duration(seconds: 2));
  say(
    kReleaseMode
        ? 'release'
        : kProfileMode
        ? 'profile'
        : 'debug, much slower than the real app',
  );
  final files = [
    for (final file in Directory('$folder/files').listSync().whereType<File>())
      if (file.path.endsWith('.penpot') &&
          (_wanted.isEmpty || _wanted.split(',').any(file.path.contains)))
        file,
  ]..sort((a, b) => a.lengthSync().compareTo(b.lengthSync()));
  for (final file in files) {
    try {
      await _SpeedCheck(binding, controller, say).run(file);
    } on Object catch (error, stack) {
      say('  ABORTED $error\n$stack');
    }
    controller.close();
    await binding.endOfFrame;
  }
  say('DONE');
}

class _SpeedCheck {
  _SpeedCheck(this.binding, this.controller, this.say);

  final WidgetsBinding binding;
  final EditorController controller;
  final void Function(String line) say;
  final List<FrameTiming> _frames = [];

  /// Of the page on the screen.
  TileCache? get _tiles {
    TileCache? found;
    void visit(Element element) {
      if (element.widget case EditorViewport(:final renderer)) {
        if (renderer is DartUiRenderer) found = renderer.tiles;
      } else {
        element.visitChildren(visit);
      }
    }

    binding.rootElement?.visitChildren(visit);
    return found;
  }

  static String get _memory =>
      '${(ProcessInfo.currentRss / 1024 / 1024).round()} MB';

  Future<void> run(File file) async {
    final bytes = await file.readAsBytes();
    say(
      'FILE ${file.uri.pathSegments.last}, '
      '${(bytes.length / 1024 / 1024).round()} MB',
    );
    final watch = Stopwatch()..start();
    final document = await PenpotPackage.read(bytes);
    final shapes = document.pages.fold(
      0,
      (sum, page) => sum + page.objects.length,
    );
    say(
      '  read: ${watch.elapsedMilliseconds}, ${document.pages.length} pages, '
      '$shapes shapes, $_memory',
    );
    binding.addTimingsCallback(_frames.addAll);
    try {
      await _first('open', () => controller.open(document));
      final pages = [for (final (i, page) in document.pages.indexed) (i, page)]
        ..sort((a, b) => b.$2.objects.length.compareTo(a.$2.objects.length));
      for (final (index, page) in pages.take(2)) {
        say('  PAGE “${page.name}”, ${page.objects.length} shapes');
        if (controller.page?.id != page.id) {
          await _first('  switch', () => controller.selectPage(index));
        }
        await _use(page);
      }
      say('  in the end: $_memory');
      watch.reset();
      final written = await PenpotPackage.write(controller.document!);
      say(
        '  write: ${watch.elapsedMilliseconds}, '
        '${(written.length / 1024 / 1024).round()} MB',
      );
    } finally {
      binding.removeTimingsCallback(_frames.addAll);
    }
  }

  Future<void> _use(PenpotPage page) async {
    final all = controller.camera.value;
    for (final name in ['  pan, all in view', '  the same again']) {
      await _phase(name, (i) {
        controller.camera.value = all.panned(Offset(4.0 * (i % 40), 0));
      });
    }

    // To the board with the most in it.
    var most = 0;
    Shape? board;
    for (final id in page.root.children) {
      final count = page.subtreeOf(id).length;
      if (count <= most) continue;
      most = count;
      board = page[id];
    }
    if (board == null) return;
    final middle = board.selrect.center;
    Camera at(double zoom) => Camera(
      zoom: zoom,
      pan: const Offset(700, 400) - middle * zoom,
    );
    final near = math.max(1.0, all.zoom);
    await _phase('  zoom in', (i) {
      final part = i / 59;
      controller.camera.value = at(
        all.zoom * math.pow(near / all.zoom, part),
      );
    });
    await _phase('  pan at 100 %', (i) {
      controller.camera.value = at(near).panned(Offset(0, -6.0 * i));
    });

    // As deep inside as possible, but not where a layout holds it.
    Shape? inside;
    var depth = 0;
    for (final shape in page.subtreeOf(board.id)) {
      final ancestors = page.ancestorsOf(shape.id).toList();
      if (ancestors.length <= depth ||
          ancestors.first.hasLayout ||
          [shape, ...ancestors].any((s) => s.hidden) ||
          controller.moveBlocker(shape) != null) {
        continue;
      }
      inside = shape;
      depth = ancestors.length;
    }
    if (inside != null) await _move('a shape', inside);
    controller.camera.value = all;
    if (inside != null) await _move('it, all in view', inside);
    await _move('the board, all in view', board);

    // Into the other board with the most in it.
    controller.select([board.id]);
    var others = 0;
    Shape? other;
    for (final id in page.root.children) {
      final count = page.subtreeOf(id).length;
      if (id == board.id || count <= others) continue;
      if (page[id]!.type != ShapeType.frame || !controller.canRelocateTo(id)) {
        continue;
      }
      others = count;
      other = page[id];
    }
    if (other == null) return say('    no other board');
    say('    the other board has $others shapes');
    await _move('the board into the other one', board, into: other);
  }

  Future<void> _move(String name, Shape shape, {Shape? into}) async {
    await _first('  select $name', () => controller.select([shape.id]));
    final steps = Stopwatch();
    var count = 0;
    final grip = shape.bounds.center;
    final start = into == null
        ? Offset.zero
        : into.bounds.center - const Offset(30, 0) - grip;
    controller.beginInteraction();
    if (into != null) {
      await _first('  get there', () {
        controller.dragSelectionBy(start, pointer: grip + start);
      });
    }
    await _phase('  drag $name', (i) {
      steps.start();
      final way = start + Offset(i + 1, 0);
      controller.dragSelectionBy(way, pointer: grip + way);
      steps.stop();
      count++;
    });
    await _first('  let go', () => controller.commitInteraction('Move'));
    final now = controller.page![shape.id]!;
    say(
      now.selrect.left == shape.selrect.left
          ? '      IT DID NOT MOVE'
          : '      of that ${(steps.elapsedMicroseconds / 1000 / count).toStringAsFixed(1)} per step for the change itself',
    );
    await _first('  undo', controller.undo);
  }

  /// One step that is not repeated: until its frame is done.
  Future<void> _first(String name, VoidCallback step) async {
    await _settle();
    _frames.clear();
    final watch = Stopwatch()..start();
    step();
    final own = watch.elapsedMilliseconds;
    binding.scheduleFrame();
    await binding.endOfFrame;
    final built = watch.elapsedMilliseconds;
    await _settle();
    if (_frames.isEmpty) return say('  $name: no frame');
    final frame = _frames.first;
    final slow = _frames.skip(1).where((f) => _ms(f.totalSpan) > 34);
    say(
      '  $name: $built until built ($own of it before), raster '
      '${_ms(frame.rasterDuration).round()}'
      '${slow.isEmpty ? '' : ', then ${slow.length} slow frames: ${slow.take(8).map((f) => _ms(f.totalSpan).round()).join(' ')}'}',
    );
  }

  /// Up to 60 steps, one per frame.
  Future<void> _phase(String name, void Function(int i) step) async {
    await _settle();
    _frames.clear();
    final watch = Stopwatch()..start();
    var count = 0;
    while (count < 60 && watch.elapsed < const Duration(seconds: 12)) {
      step(count++);
      binding.scheduleFrame();
      await binding.endOfFrame;
    }
    final total = watch.elapsedMicroseconds / 1000;
    final sharp = await _untilSharp();
    await _settle();
    String spread(Duration Function(FrameTiming frame) of) {
      final all = [for (final frame in _frames) _ms(of(frame))]..sort();
      if (all.isEmpty) return '-';
      final middle = all[all.length ~/ 2];
      return '${middle.toStringAsFixed(1)} (worst ${all.last.round()})';
    }

    say(
      '  $name: ${(1000 * count / total).round()} frames/s, build '
      '${spread((f) => f.buildDuration)}, raster '
      '${spread((f) => f.rasterDuration)}$sharp',
    );
  }

  /// How long tiles are still being made.
  Future<String> _untilSharp() async {
    final tiles = _tiles;
    if (tiles == null || tiles.isEmpty) return '';
    final watch = Stopwatch()..start();
    var (made, last) = (tiles.made, 0);
    while (watch.elapsedMilliseconds < last + 600) {
      await Future<void>.delayed(const Duration(milliseconds: 10));
      if (tiles.made == made) continue;
      made = tiles.made;
      last = watch.elapsedMilliseconds;
    }
    return ', sharp after $last, tiles of ${tiles.cost.toStringAsFixed(1)} '
        'each, ${(tiles.bytes / 1024 / 1024).round()} MB of them';
  }

  static double _ms(Duration time) => time.inMicroseconds / 1000;

  /// Until nothing is drawn any more. The timings come once per second.
  Future<void> _settle() async {
    var quiet = 0;
    var seen = _frames.length;
    for (var i = 0; i < 20 && quiet < 2; i++) {
      await Future<void>.delayed(const Duration(milliseconds: 700));
      quiet = _frames.length == seen ? quiet + 1 : 0;
      seen = _frames.length;
    }
  }
}
