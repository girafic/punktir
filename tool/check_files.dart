// Checks the editor with real files and writes down what deviates. Starts as an
// app of its own:
//
//   flutter run -d macos --release -t tool/check_files.dart
//
// It asks for a folder. The `.penpot` files are in it under `files`, the
// results go to `results`: one JSON per file and pictures of the pages and of
// the greatest deviations from Penpot's thumbnails.
import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math' as math;
import 'dart:ui' as ui;

import 'package:archive/archive.dart';
import 'package:file_selector/file_selector.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';
import 'package:path_provider/path_provider.dart';
import 'package:punktir/editor/editor_controller.dart';
import 'package:punktir/editor/flex_layout.dart';
import 'package:punktir/editor/fonts.dart';
import 'package:punktir/editor/grid_layout.dart';
import 'package:punktir/editor/reflow.dart';
import 'package:punktir/format/json_utils.dart';
import 'package:punktir/format/penpot_package.dart';
import 'package:punktir/model/document.dart';
import 'package:punktir/model/shape.dart';
import 'package:punktir/platform/desktop_window.dart';
import 'package:punktir/platform/font_store.dart';
import 'package:punktir/render/image_store.dart';
import 'package:punktir/render/png_export.dart';
import 'package:punktir/render/shape_painter.dart';
import 'package:punktir/render/text_layout.dart';

/// Errors that nobody catches are noted with the file whose turn it was.
final List<String> _stray = [];

void main() {
  WidgetsFlutterBinding.ensureInitialized();
  FlutterError.onError = (details) =>
      _stray.add(_brief(details.exception, details.stack));
  PlatformDispatcher.instance.onError = (error, stack) {
    _stray.add(_brief(error, stack));
    return true;
  };
  runApp(const _CheckApp());
}

String _brief(Object error, StackTrace? stack) => [
  '$error'.split('\n').take(4).join(' '),
  ...?stack?.toString().split('\n').take(8),
].join('\n');

class _CheckApp extends StatefulWidget {
  const _CheckApp();

  @override
  State<_CheckApp> createState() => _CheckAppState();
}

class _CheckAppState extends State<_CheckApp> {
  final List<String> _log = [];

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((_) => _start());
  }

  void _say(String line) {
    debugPrint('CHECK $line');
    if (mounted) setState(() => _log.add(line));
  }

  Future<void> _start() async {
    final folder = await _folder();
    if (folder == null) return _say('No folder chosen.');
    try {
      await _FileCheck(folder, _say).run();
    } on Object catch (error, stack) {
      _say(_brief(error, stack));
    }
  }

  /// The folder from the last time, otherwise the system asks for it.
  Future<String?> _folder() async {
    final memo = File(
      '${(await getApplicationSupportDirectory()).path}/check.json',
    );
    if (memo.existsSync()) {
      final permit = asJson(jsonDecode(memo.readAsStringSync()))?['permit'];
      final path = permit is String && permit.isNotEmpty
          ? await DesktopWindow.usePermit(base64Decode(permit))
          : null;
      if (path != null && _isReadable(path)) return path;
    }
    // `--dart-define=FOLDER=…` shows it right away, then “Open” is enough.
    const start = String.fromEnvironment('FOLDER');
    final path = await getDirectoryPath(
      initialDirectory: start.isEmpty ? null : start,
    );
    if (path == null) return null;
    final permit = await DesktopWindow.permitFor(path);
    memo.writeAsStringSync(
      jsonEncode({'permit': permit == null ? '' : base64Encode(permit)}),
    );
    return path;
  }

  static bool _isReadable(String path) {
    try {
      return Directory('$path/files').listSync().isNotEmpty;
    } on FileSystemException {
      return false;
    }
  }

  @override
  Widget build(BuildContext context) => Directionality(
    textDirection: TextDirection.ltr,
    child: ColoredBox(
      color: const Color(0xFF18181A),
      child: Padding(
        padding: const EdgeInsets.fromLTRB(24, 48, 24, 24),
        child: ListView(
          reverse: true,
          children: [
            for (final line in _log.reversed)
              Text(
                line,
                style: const TextStyle(
                  fontFamily: 'Work Sans',
                  fontSize: 13,
                  color: Color(0xFFFFFFFF),
                ),
              ),
          ],
        ),
      ),
    ),
  );
}

Map<String, Uint8List> _entriesOf(Uint8List bytes) => {
  for (final file in ZipDecoder().decodeBytes(bytes))
    if (file.isFile) file.name: file.readBytes() ?? Uint8List(0),
};

double _round(double value) => (value * 100).roundToDouble() / 100;

/// What only Penpot Motion knows. Penpot's own thumbnails show it, the editor
/// does not.
const Set<String> _motionKeys = {
  'rotateX',
  'rotateY',
  'translateZ',
  'perspective',
  'perspectiveY',
  'glass',
  'light',
  'maskMode',
  'offsetLines',
  'depthBlur',
  'depthFade',
  'orthographic',
};

class _FileCheck {
  _FileCheck(this.folder, this.say);

  final String folder;
  final void Function(String line) say;

  /// With styles under `fonts/<family>/` it works without Google. The app
  /// remembers nothing of it then, everything stays in this folder.
  Future<FontStore> _fonts(FontCatalog catalog) async {
    final own = Directory('$folder/fonts');
    if (!own.existsSync()) return FontStore()..start(Future.value(catalog));
    final store = FontStore(
      folder: () async => Directory('$folder/font-cache'),
    )..start(Future.value(catalog));
    for (final family in own.listSync().whereType<Directory>()) {
      await store.addOwn([
        for (final cut in family.listSync().whereType<File>())
          if (cut.path.endsWith('.ttf')) cut.readAsBytesSync(),
      ], family: family.uri.pathSegments.lastWhere((s) => s.isNotEmpty));
    }
    return store;
  }

  Future<void> run() async {
    final catalog = FontCatalog.parse(
      await rootBundle.loadString('assets/gfonts.txt'),
    );
    final fonts = await _fonts(catalog);
    final output = Directory('$folder/results/pictures')
      ..createSync(recursive: true);
    final files = [
      for (final entry in Directory('$folder/files').listSync())
        if (entry is File && entry.path.endsWith('.penpot')) entry,
    ]..sort((a, b) => a.lengthSync().compareTo(b.lengthSync()));
    for (final (index, file) in files.indexed) {
      final name = file.uri.pathSegments.last.replaceAll('.penpot', '');
      final result = File('$folder/results/$name.json');
      if (result.existsSync()) continue;
      say('${index + 1}/${files.length} $name');
      // If the app crashes, what caused it is here.
      File('$folder/results/current.txt').writeAsStringSync(name);
      _stray.clear();
      final report = <String, dynamic>{'name': name};
      final check = _OneFile(file, name, output.path, catalog, fonts, report);
      try {
        await check.run();
      } on Object catch (error, stack) {
        report['error'] = _brief(error, stack);
      }
      if (_stray.isNotEmpty) report['stray'] = _stray.take(10).toList();
      result.writeAsStringSync(
        const JsonEncoder.withIndent(' ').convert(report),
      );
      say(
        '   ${report['error'] ?? ''} read ${report['readMs']} ms, write ${report['writeMs']} ms',
      );
    }
    File('$folder/results/current.txt').writeAsStringSync('done');
    say('Done.');
  }
}

class _OneFile {
  _OneFile(
    this.file,
    this.name,
    this.output,
    this.catalog,
    this.store,
    this.report,
  );

  final File file;
  final String name;
  final String output;
  final FontCatalog catalog;
  final FontStore store;
  final Map<String, dynamic> report;
  final ImageStore images = ImageStore(onLoaded: (_) {});

  Future<void> run() async {
    final bytes = await file.readAsBytes();
    report['megabytes'] = _round(bytes.length / 1e6);
    var watch = Stopwatch()..start();
    final document = await PenpotPackage.read(bytes);
    report['readMs'] = watch.elapsedMilliseconds;
    report['pages'] = document.pages.length;
    report['shapes'] = document.pages.fold<int>(
      0,
      (sum, page) => sum + page.objects.length,
    );
    images.attach(document.entries, document.mediaToObject);

    await _part('roundTrip', () async {
      watch = Stopwatch()..start();
      final written = await PenpotPackage.write(document);
      report['writeMs'] = watch.elapsedMilliseconds;
      final before = await compute(_entriesOf, bytes);
      final after = await compute(_entriesOf, written);
      return {
        'missing': before.keys.where((k) => !after.containsKey(k)).toList(),
        'added': after.keys.where((k) => !before.containsKey(k)).toList(),
        'changed': [
          for (final MapEntry(:key, :value) in before.entries)
            if (after[key] case final other? when !listEquals(value, other))
              key,
        ],
      };
    });
    await _part('fonts', () async {
      final watch = Stopwatch()..start();
      await store.collect(document);
      await store.ready(const []);
      return {'ms': watch.elapsedMilliseconds, ..._fonts(document)};
    });
    await _part('layouts', () async => _layouts(document));
    await _part('texts', () async => _texts(document));
    await _part('editing', () => _editing(document));
    await _part('thumbnails', () => _thumbnails(document));
    await _part('drawing', () => _drawing(document));
    images.dispose();
  }

  Future<void> _part(String key, Future<Object?> Function() work) async {
    try {
      report[key] = await work();
    } on Object catch (error, stack) {
      report[key] = {'error': _brief(error, stack)};
    }
    // So that the window stays alive in between.
    await Future<void>.delayed(const Duration(milliseconds: 1));
  }

  Map<String, Object> _fonts(PenpotDocument document) => {
    for (final font in catalog.usedIn(document))
      font.name: store.stateOf(font.id, font.family).name,
  };

  // --- Layouts ------------------------------------------------------------

  /// Calculates every layout and compares with what is in the file.
  Object _layouts(PenpotDocument document) {
    var boards = 0;
    var items = 0;
    final wrong = <(double, Json)>[];
    final failed = <String>[];
    for (final page in document.pages) {
      Shape? at(String id) => page[id];
      for (final board in page.objects.values.where((s) => s.hasLayout)) {
        final flow = itemsOf(board, at);
        if (flow.isEmpty) continue;
        boards++;
        items += flow.length;
        try {
          final size = board.selrect.size;
          final rects = board.isGrid
              ? arrangeGrid(GridSpec(board), size, flow).rects
              : arrangeFlex(FlexSpec(board), size, flow).rects;
          final toLocal = boardAxes(board).inverted();
          var worst = 0.0;
          var detail = <String, dynamic>{};
          for (final item in flow) {
            final child = page[item.id];
            final target = rects[item.id];
            if (child == null || target == null) continue;
            final now = Shape.boundsOf(child.points.map(toLocal.apply));
            final off = [
              target.left - now.left,
              target.top - now.top,
              target.width - now.width,
              target.height - now.height,
            ];
            final most = off.map((v) => v.abs()).reduce(math.max);
            if (most > worst) {
              worst = most;
              detail = {
                'child': child.name,
                'childId': child.id,
                'off': [for (final v in off) _round(v)],
              };
            }
          }
          if (worst > 0.5) {
            wrong.add((
              worst,
              {
                'page': page.name,
                'board': board.name,
                'id': board.id,
                'size': [_round(size.width), _round(size.height)],
                'grid': board.isGrid,
                ...detail,
              },
            ));
          }
        } on Object catch (error, stack) {
          failed.add('${board.id} ${_brief(error, stack)}');
        }
      }
    }
    wrong.sort((a, b) => b.$1.compareTo(a.$1));
    return {
      'boards': boards,
      'items': items,
      'wrong': wrong.length,
      'examples': [for (final (_, json) in wrong.take(25)) json],
      'failed': failed.take(5).toList(),
    };
  }

  // --- Text ---------------------------------------------------------------

  static String _plain(String text) =>
      text.toLowerCase().replaceAll(RegExp(r'\s+'), ' ').trim();

  /// Wraps every text and compares with the lines that Penpot has measured and
  /// written to the file.
  Object _texts(PenpotDocument document) {
    var measured = 0;
    var total = 0;
    var otherBreaks = 0;
    final byFont = <String, List<double>>{};
    final breaks = <Json>[];
    final offsets = <String, List<double>>{};
    final failed = <String>[];
    for (final page in document.pages) {
      for (final shape in page.objects.values) {
        if (shape.type != ShapeType.text) continue;
        total++;
        try {
          final pieces = asJsonList(shape.json['positionData']);
          final layout = TextLayout.build(shape);
          final fragments = layout.fragments.toList();
          if (pieces.isEmpty || fragments.isEmpty) continue;
          measured++;
          final theirs = <double, List<Json>>{};
          for (final piece in pieces) {
            final y = doubleOr(piece['y'], 0);
            final line = theirs.keys.firstWhere(
              (key) => (key - y).abs() < doubleOr(piece['height'], 10) / 2,
              orElse: () => y,
            );
            theirs.putIfAbsent(line, () => []).add(piece);
          }
          final ours = <double, List<TextFragment>>{};
          for (final fragment in fragments) {
            final line = ours.keys.firstWhere(
              (key) =>
                  (key - fragment.baseline).abs() < fragment.span.fontSize / 2,
              orElse: () => fragment.baseline,
            );
            ours.putIfAbsent(line, () => []).add(fragment);
          }
          final wanted = [
            for (final key in theirs.keys.toList()..sort())
              _plain(theirs[key]!.map((p) => '${p['text']}').join()),
          ].where((line) => line.isNotEmpty).toList();
          final got = [
            for (final key in ours.keys.toList()..sort())
              _plain(ours[key]!.map((f) => f.text).join()),
          ].where((line) => line.isNotEmpty).toList();
          final font = fragments.first.span.fontFamily;
          if (!listEquals(wanted, got)) {
            otherBreaks++;
            if (breaks.length < 40) {
              breaks.add({
                'page': page.name,
                'id': shape.id,
                'font': font,
                'grow': shape.json['growType'],
                'width': _round(shape.selrect.width),
                'penpot': wanted,
                'editor': got,
              });
            }
            continue;
          }
          double left(Json p) => doubleOr(p['x'], 0);
          double right(Json p) => left(p) + doubleOr(p['width'], 0);
          final theirWidth =
              pieces.map(right).reduce(math.max) -
              pieces.map(left).reduce(math.min);
          final ourWidth =
              fragments.map((f) => f.right).reduce(math.max) -
              fragments.map((f) => f.left).reduce(math.min);
          if (theirWidth > 4) {
            byFont.putIfAbsent(font, () => []).add(ourWidth / theirWidth);
          }
          if ((shape.json['rotation'] ?? 0) == 0) {
            final first = pieces.first;
            offsets.putIfAbsent(font, () => []).addAll([
              fragments.first.left + shape.selrect.left - left(first),
              // Penpot names the bottom edge of the line.
              fragments.first.baseline +
                  shape.selrect.top -
                  doubleOr(first['y'], 0),
            ]);
          }
        } on Object catch (error, stack) {
          failed.add('${shape.id} ${_brief(error, stack)}');
        }
      }
    }
    List<double> spread(List<double> values) {
      values.sort();
      return [
        for (final at in const [0.0, 0.05, 0.5, 0.95, 1.0])
          (values[((values.length - 1) * at).round()] * 1000).round() / 1000,
      ];
    }

    return {
      'texts': total,
      'measured': measured,
      'otherBreaks': otherBreaks,
      'widthRatio': {
        for (final MapEntry(:key, :value) in byFont.entries)
          key: [value.length, ...spread(value)],
      },
      'offsetX': {
        for (final MapEntry(:key, :value) in offsets.entries)
          key: spread([for (var i = 0; i < value.length; i += 2) value[i]]),
      },
      'offsetY': {
        for (final MapEntry(:key, :value) in offsets.entries)
          key: spread([for (var i = 1; i < value.length; i += 2) value[i]]),
      },
      'examples': breaks,
      'failed': failed.take(5).toList(),
    };
  }

  // --- Editing ------------------------------------------------------------

  /// Moves, duplicates and takes everything back. Afterwards the page has to be
  /// the same again.
  Future<Object> _editing(PenpotDocument document) async {
    final controller = EditorController()..fonts = catalog;
    var watch = Stopwatch()..start();
    controller.open(document);
    final openMs = watch.elapsedMicroseconds / 1000;
    final steps = <Json>[];
    // The pages with the most layers are most likely to show what is slow.
    final order = [for (var i = 0; i < document.pages.length; i++) i]
      ..sort(
        (a, b) => document.pages[b].objects.length.compareTo(
          document.pages[a].objects.length,
        ),
      );
    for (final index in order.take(4)) {
      controller.selectPage(index);
      final page = controller.page!;
      final deep = [
        for (final shape in page.objects.values)
          if (!shape.isRoot && !shape.blocked && !shape.hidden) shape,
      ];
      if (deep.isEmpty) continue;
      final targets = {
        for (final at in const [0.0, 0.3, 0.6, 0.95])
          deep[((deep.length - 1) * at).round()],
        ?deep.where((s) => s.json['mainInstance'] == true).firstOrNull,
        ?deep.where((s) => s.json['shapeRef'] != null).firstOrNull,
        ?deep.where((s) => s.hasLayout).firstOrNull,
      };
      for (final shape in targets) {
        final before = controller.page!;
        controller.select([shape.id]);
        void timed(String action, void Function() run) {
          String? error;
          watch = Stopwatch()..start();
          try {
            run();
          } on Object catch (e, stack) {
            error = _brief(e, stack);
          }
          final ms = watch.elapsedMicroseconds / 1000;
          final after = controller.page!;
          final changed = [
            for (final s in after.objects.values)
              if (!identical(before[s.id], s)) s.id,
          ];
          while (controller.canUndo) {
            controller.undo();
          }
          final restored = controller.page!;
          final same =
              restored.objects.length == before.objects.length &&
              before.objects.values.every(
                (s) =>
                    identical(restored[s.id], s) ||
                    sameJson(restored[s.id]?.json, s.json),
              );
          if (ms > 30 || !same || error != null) {
            steps.add({
              'page': page.name,
              'pageShapes': page.objects.length,
              'shape': shape.name,
              'id': shape.id,
              'type': shape.type.name,
              'action': action,
              'ms': _round(ms),
              'changed': changed.length,
              'restored': same,
              'error': ?error,
            });
          }
          controller.select([shape.id]);
        }

        timed('move', () => controller.moveSelectionBy(const Offset(7, 3)));
        timed('drag ten times', () {
          controller.beginInteraction();
          for (var i = 1; i <= 10; i++) {
            controller.dragSelectionBy(
              Offset(i * 3, i * 2),
              pointer: shape.bounds.center + Offset(i * 3, i * 2),
            );
          }
          controller.cancelInteraction();
        });
        timed('duplicate', controller.duplicateSelection);
        timed('delete', controller.deleteSelection);
      }
      await Future<void>.delayed(const Duration(milliseconds: 1));
    }
    controller.dispose();
    return {'openMs': _round(openMs), 'steps': steps};
  }

  // --- Thumbnails ---------------------------------------------------------

  Future<Object> _thumbnails(PenpotDocument document) async {
    final pages = {for (final page in document.pages) page.id: page};
    final diffs = <(double, Json, Uint8List, Uint8List)>[];
    var compared = 0;
    var otherCrop = 0;
    var gone = 0;
    for (final path in document.entries.keys) {
      if (!path.contains('/thumbnails/')) continue;
      final json = document.jsonOf(path);
      final page = pages[json?['pageId']];
      final shape = page?['${json?['frameId']}'];
      final target = document.mediaToObject['${json?['mediaId']}'];
      final bytes = document.entries[target];
      if (page == null || shape == null || bytes == null) {
        gone++;
        continue;
      }
      final theirs = await Pixels.decode(bytes);
      if (theirs == null) {
        gone++;
        continue;
      }
      final wanted = theirs.width / theirs.height;
      final areas = {
        shape.bounds,
        ShapePainter.boundsForExport(page, shape),
        ShapePainter(page, images).visualBounds(shape),
      }.where((r) => (r.width / r.height / wanted - 1).abs() < 0.03);
      if (areas.isEmpty) {
        otherCrop++;
        continue;
      }
      // Several areas can have the same ratio, the one that fits counts.
      var off = double.infinity;
      var png = Uint8List(0);
      for (final area in areas) {
        final tried = await renderPng(
          page,
          area,
          images,
          shapeId: shape.id,
          scale: theirs.width / area.width,
        );
        final distance = _difference(theirs, (await Pixels.decode(tried))!);
        if (distance < off) {
          off = distance;
          png = tried;
        }
      }
      compared++;
      diffs.add((
        off,
        {
          'kind': json?['tag'],
          'page': page.name,
          'name': shape.name,
          'id': shape.id,
          'off': (off * 10000).round() / 10000,
          'motion': [
            ...{
              for (final s in page.subtreeOf(shape.id))
                ..._motionKeys.where(
                  (key) => switch (s.json[key]) {
                    null || 0 || false => false,
                    _ => true,
                  },
                ),
            },
          ],
        },
        bytes,
        png,
      ));
    }
    diffs.sort((a, b) => b.$1.compareTo(a.$1));
    for (final (index, (_, json, theirs, ours)) in diffs.take(12).indexed) {
      final picture = await _sideBySide(theirs, ours);
      final to = '$output/$name preview ${index + 1}.png';
      File(to).writeAsBytesSync(picture);
      json['image'] = to.split('/').last;
    }
    return {
      'compared': compared,
      'otherCrop': otherCrop,
      'gone': gone,
      'over1percent': diffs.where((d) => d.$1 > 0.01).length,
      'worst': [for (final (_, json, _, _) in diffs.take(30)) json],
    };
  }

  /// Mean deviation per color channel on a white background, 0 to 1.
  static double _difference(Pixels a, Pixels b) {
    final width = math.min(a.width, b.width);
    final height = math.min(a.height, b.height);
    int mixed(Pixels p, int at, int channel) {
      final alpha = p.rgba[at + 3];
      return (p.rgba[at + channel] * alpha + 255 * (255 - alpha)) ~/ 255;
    }

    var sum = 0;
    for (var y = 0; y < height; y++) {
      for (var x = 0; x < width; x++) {
        final p = (y * a.width + x) * 4;
        final q = (y * b.width + x) * 4;
        for (var c = 0; c < 3; c++) {
          sum += (mixed(a, p, c) - mixed(b, q, c)).abs();
        }
      }
    }
    return sum / (width * height * 3 * 255);
  }

  /// Penpot on the left, the editor on the right.
  static Future<Uint8List> _sideBySide(Uint8List a, Uint8List b) async {
    Future<ui.Image> decoded(Uint8List bytes) async =>
        (await (await ui.instantiateImageCodec(bytes)).getNextFrame()).image;
    final left = await decoded(a);
    final right = await decoded(b);
    final recorder = ui.PictureRecorder();
    ui.Canvas(recorder)
      ..drawColor(const Color(0xFFFFFFFF), BlendMode.src)
      ..drawImage(left, Offset.zero, Paint())
      ..drawImage(right, Offset(left.width + 8, 0), Paint())
      ..drawRect(
        Rect.fromLTWH(left.width + 2, 0, 4, left.height.toDouble()),
        Paint()..color = const Color(0xFFFF00AA),
      );
    final image = await recorder.endRecording().toImage(
      left.width + right.width + 8,
      math.max(left.height, right.height),
    );
    final data = await image.toByteData(format: ui.ImageByteFormat.png);
    return data!.buffer.asUint8List();
  }

  // --- Drawing pages ------------------------------------------------------

  Future<Object> _drawing(PenpotDocument document) async {
    final result = <Json>[];
    for (final (index, page) in document.pages.indexed) {
      Rect? area;
      for (final id in page.root.children) {
        final shape = page[id];
        if (shape == null || shape.hidden) continue;
        area = area?.expandToInclude(shape.bounds) ?? shape.bounds;
      }
      if (area == null || !area.isFinite || area.isEmpty) {
        result.add({'page': page.name, 'area': '$area'});
        continue;
      }
      final view = area.inflate(area.longestSide * 0.02);
      final watch = Stopwatch()..start();
      try {
        final png = await renderPng(
          page,
          view,
          images,
          scale: 2000 / view.longestSide,
          background: const Color(0xFFE8E9EA),
        );
        final ms = watch.elapsedMilliseconds;
        final to = '$output/$name page ${index + 1}.png';
        File(to).writeAsBytesSync(png);
        result.add({
          'page': page.name,
          'shapes': page.objects.length,
          'ms': ms,
          'image': to.split('/').last,
        });
      } on Object catch (error, stack) {
        result.add({'page': page.name, 'error': _brief(error, stack)});
      }
    }
    return result;
  }
}
