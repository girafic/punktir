// Only for the video, never on main: opens the large file in the real app,
// operates it with events like those of a mouse and a trackpad, shows how many
// frames really come and films the window meanwhile.
import 'dart:async';
import 'dart:convert';
import 'dart:developer' show Timeline;
import 'dart:io';
import 'dart:math' as math;
import 'dart:ui' show FrameTiming, FramePhase;

import 'package:flutter/foundation.dart';
import 'package:flutter/gestures.dart';
import 'package:flutter/scheduler.dart';
import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';
import 'package:punktir/editor/editor_controller.dart';
import 'package:punktir/l10n/l10n.dart';
import 'package:punktir/main.dart';
import 'package:punktir/model/shape.dart';
import 'package:punktir/platform/desktop_window.dart';
import 'package:punktir/platform/recent_files.dart';
import 'package:punktir/platform/settings.dart';
import 'package:punktir/render/camera.dart';
import 'package:punktir/render/font_files.dart';
import 'package:punktir/ui/viewport.dart';

const _folder = String.fromEnvironment('FOLDER');
const _films = bool.fromEnvironment('FILM', defaultValue: true);
const _device = 77;

/// Remembers nothing, the list of the real app stays as it is.
class _NoRecent extends RecentFiles {
  @override
  Future<void> load() async {}
  @override
  Future<void> follow() async {}
  @override
  Future<void> add(String path) async {}
}

void say(String line) {
  debugPrint('TOUR $line');
  File(
    '$_folder/tour.txt',
  ).writeAsStringSync('$line\n', mode: FileMode.append, flush: true);
}

Future<void> main() async {
  final binding = WidgetsFlutterBinding.ensureInitialized();
  File('$_folder/tour.txt').writeAsStringSync('');
  try {
    await L10n.use(AppLanguage.of('en')!);
    unawaited(FontFiles.load());
    final controller = EditorController();
    final hud = _Hud();
    final timings = <FrameTiming>[];
    binding.addTimingsCallback(timings.addAll);
    runApp(
      Directionality(
        textDirection: TextDirection.ltr,
        child: Stack(
          children: [
            EditorApp(
              controller: controller,
              recent: _NoRecent(),
              settings: AppSettings()..theme = ThemeChoice.dark,
            ),
            Positioned(right: 14, bottom: 14, child: _HudView(hud)),
            Positioned.fill(
              child: IgnorePointer(
                child: RepaintBoundary(
                  child: CustomPaint(painter: _HandPainter(hud.hand)),
                ),
              ),
            ),
          ],
        ),
      ),
    );
    await binding.endOfFrame;
    final screen = await DesktopWindow.channel.invokeMethod<String>('stage');
    say('screen $screen');
    say(kReleaseMode ? 'release' : 'NOT release');
    await Future<void>.delayed(const Duration(seconds: 2));
    await _Tour(controller, hud, timings).run();
  } on Object catch (error, stack) {
    say('ABORTED $error\n$stack');
  }
  say('DONE');
  await Future<void>.delayed(const Duration(milliseconds: 300));
  exit(0);
}

class _Tour {
  _Tour(this.controller, this.hud, this.timings);

  final EditorController controller;
  final _Hud hud;
  final List<FrameTiming> timings;
  final List<(String, int, int)> marks = [];
  late Offset origin;
  late Size size;
  double refresh = 60;

  Camera get camera => controller.camera.value;

  Offset get center => size.center(Offset.zero);

  static Rect cell(int column, int row) =>
      Rect.fromLTWH(column * 880.0, row * 880.0, 800, 800);

  Camera at(Offset world, double zoom) =>
      Camera(zoom: zoom, pan: center - world * zoom);

  Future<void> run() async {
    if (_films) {
      say(
        'film ${await DesktopWindow.channel.invokeMethod<String>('film', '$_folder/tour.mp4')}',
      );
      await _wait(0.8);
    }
    final began = Timeline.now;
    say('began $began');
    hud.startTimer();
    final file = '$_folder/stress.penpot';
    await _mark('open', () async {
      await ServicesBinding.instance.defaultBinaryMessenger
          .handlePlatformMessage(
            DesktopWindow.channel.name,
            DesktopWindow.channel.codec.encodeMethodCall(
              MethodCall('files', {
                'paths': [file],
              }),
            ),
            null,
          );
      while (controller.document == null) {
        await WidgetsBinding.instance.endOfFrame;
      }
      await WidgetsBinding.instance.endOfFrame;
      await WidgetsBinding.instance.endOfFrame;
      hud.stopTimer();
    });
    final page = controller.page!;
    hud
      ..layers = page.objects.length - 1
      ..boards = page.root.children.length
      ..camera = controller.camera;
    say('opened after ${hud.opened} s, ${hud.boards} boards, ${hud.layers}');
    _find();
    say('viewport $origin $size, zoom ${camera.zoom}');
    final all = camera;
    hud.hand.at = origin + center + const Offset(120, 40);
    await _wait(1.6);

    await _mark('pan, all in view', () async {
      await _trackpad(2.6, (t) {
        final a = t * math.pi * 2;
        return Camera(
          zoom: all.zoom * (1 + 0.25 * math.sin(t * math.pi)),
          pan:
              all.pan +
              Offset(-260 * math.sin(a) * 0.9, 120 * math.sin(a * 2) * 0.8) -
              center * 0.25 * math.sin(t * math.pi) +
              all.pan * 0,
        );
      });
    });
    await _wait(0.3);

    final first = cell(21, 15);
    await _mark('zoom in', () => _fly(2.4, at(first.center, 0.98)));
    await _wait(1.0);

    await _mark('fly over the boards', () async {
      final from = camera;
      final to = at(cell(33, 15).center, 0.98);
      await _fly(0.9, Camera(zoom: 0.5, pan: center - first.center * 0.5));
      await _fly(3.2, at(cell(38, 15).center, 0.5), curve: Curves.easeInOutSine);
      await _fly(1.5, at(cell(38, 6).center, 0.5), curve: Curves.easeInOutSine);
      await _fly(3.2, at(cell(9, 6).center, 0.5), curve: Curves.easeInOutSine);
      assert(from != to);
    });
    await _wait(0.4);

    await _mark('zoom deep in and out', () async {
      await _fly(1.7, at(cell(10, 4).topLeft + const Offset(140, 170), 6));
      await _wait(0.9);
      await _fly(1.7, at(cell(12, 5).center, 0.3));
    });
    await _wait(0.4);

    final moved = _boardAt(cell(12, 5));
    await _mark('drag a board', () async {
      final grip = camera.toScreen(moved.selrect.topLeft) + const Offset(14, -9);
      await _hover(0.5, grip);
      await _drag(3.0, grip, (t) {
        final a = t * math.pi * 2;
        return Offset(300 * math.sin(a), 150 * (1 - math.cos(a)) * 0.9 - 40 * t);
      });
    });
    say('moved ${controller.page![moved.id]!.selrect.topLeft - moved.selrect.topLeft}');
    controller.undo();
    await _wait(0.5);

    await _mark('select many', () async {
      final from = camera.toScreen(cell(9, 3).topLeft) - const Offset(9, 9);
      final to = camera.toScreen(cell(15, 7).bottomRight) + const Offset(6, 6);
      await _hover(0.5, from);
      await _drag(1.2, from, (t) => (to - from) * t, eased: true);
    });
    final some = controller.selection.length;
    say('selected $some');
    await _wait(0.4);
    await _mark('drag $some boards', () async {
      final grip =
          camera.toScreen(_boardAt(cell(12, 5)).selrect.topLeft) +
          const Offset(14, -9);
      await _hover(0.4, grip);
      await _drag(2.6, grip, (t) {
        final a = t * math.pi * 2;
        return Offset(220 * math.sin(a), 120 * math.sin(a * 2));
      });
    });
    controller
      ..undo()
      ..select([]);
    await _wait(0.4);

    await _mark('zoom out', () => _fly(1.8, all));
    await _wait(0.4);
    await _mark('select all', () async {
      final from = const Offset(16, 60);
      final to = Offset(size.width - 16, size.height - 40);
      await _hover(0.5, from);
      await _drag(1.4, from, (t) => (to - from) * t, eased: true);
    });
    say('selected ${controller.selection.length}');
    await _wait(0.4);
    await _mark('drag all', () async {
      final grip = camera.toScreen(cell(20, 14).center);
      await _hover(0.4, grip);
      await _drag(2.4, grip, (t) {
        final a = t * math.pi * 2;
        return Offset(150 * math.sin(a), 70 * math.sin(a * 2));
      });
    });
    controller
      ..undo()
      ..select([]);
    hud.hand.at = null;
    await _wait(2.2);
    say('ended ${Timeline.now}');
    if (_films) {
      say(
        'film ${await DesktopWindow.channel.invokeMethod<String>('filmEnd')}',
      );
    }
    await Future<void>.delayed(const Duration(milliseconds: 1500));
    _report(began);
  }

  Shape _boardAt(Rect place) => controller.page!.objects.values.firstWhere(
    (shape) =>
        shape.parentId == kRootId &&
        (shape.selrect.topLeft - place.topLeft).distance < 2,
  );

  void _find() {
    void visit(Element element) {
      if (element.widget is EditorViewport) {
        final box = element.renderObject! as RenderBox;
        origin = box.localToGlobal(Offset.zero);
        size = box.size;
        return;
      }
      element.visitChildren(visit);
    }

    WidgetsBinding.instance.rootElement!.visitChildren(visit);
  }

  Future<void> _mark(String name, Future<void> Function() run) async {
    final from = Timeline.now;
    await run();
    marks.add((name, from, Timeline.now));
  }

  /// One step per frame, [step] gets how much of the time is over.
  Future<void> _play(double seconds, void Function(double t) step) {
    final done = Completer<void>();
    Duration? began;
    void frame(Duration now) {
      final since = now - (began ??= now);
      final t = math.min(1.0, since.inMicroseconds / 1e6 / seconds);
      step(t);
      if (t < 1) {
        SchedulerBinding.instance.scheduleFrameCallback(frame);
      } else {
        done.complete();
      }
    }

    SchedulerBinding.instance.scheduleFrameCallback(frame);
    return done.future;
  }

  Future<void> _wait(double seconds) => _play(seconds, (_) {});

  void _send(PointerEvent event) =>
      GestureBinding.instance.handlePointerEvent(event);

  int _pointer = 900000;

  /// Two fingers on the trackpad, so that the page is where [path] says.
  Future<void> _trackpad(
    double seconds,
    Camera Function(double t) path, {
    Offset? focus,
  }) async {
    final pointer = _pointer++;
    final local = focus ?? (hud.hand.at! - origin);
    final position = origin + local;
    _send(
      PointerPanZoomStartEvent(
        device: _device,
        pointer: pointer,
        position: position,
      ),
    );
    var scale = 1.0;
    var pan = Offset.zero;
    await _play(seconds, (t) {
      final to = path(t);
      final factor = to.zoom / camera.zoom;
      final delta = local - (local - to.pan) / factor - camera.pan;
      scale *= factor;
      pan += delta;
      _send(
        PointerPanZoomUpdateEvent(
          device: _device,
          pointer: pointer,
          position: position,
          pan: pan,
          panDelta: delta,
          scale: scale,
        ),
      );
    });
    _send(
      PointerPanZoomEndEvent(
        device: _device,
        pointer: pointer,
        position: position,
      ),
    );
  }

  Future<void> _fly(double seconds, Camera to, {Curve? curve}) {
    final from = camera;
    final ratio = to.zoom / from.zoom;
    if ((math.log(ratio)).abs() < 0.01) {
      return _trackpad(seconds, (t) {
        final part = (curve ?? Curves.easeInOutCubic).transform(t);
        return Camera(zoom: to.zoom, pan: Offset.lerp(from.pan, to.pan, part)!);
      });
    }
    // The point that stays where it is.
    final still = (to.pan - from.pan) / (from.zoom - to.zoom);
    final on = from.toScreen(still);
    return _trackpad(seconds, (t) {
      final part = (curve ?? Curves.easeInOutCubic).transform(t);
      final zoom = from.zoom * math.pow(ratio, part);
      return Camera(zoom: zoom, pan: on - still * zoom);
    });
  }

  /// [to] counts from the viewport.
  Future<void> _hover(double seconds, Offset to) {
    final from = hud.hand.at ?? origin + center;
    return _play(seconds, (t) {
      final at = Offset.lerp(
        from,
        origin + to,
        Curves.easeInOutCubic.transform(t),
      )!;
      hud.hand.at = at;
      _send(PointerHoverEvent(device: _device, position: at));
    });
  }

  Future<void> _drag(
    double seconds,
    Offset from,
    Offset Function(double t) way, {
    bool eased = false,
  }) async {
    final pointer = _pointer++;
    final start = origin + from;
    var last = start;
    _send(
      PointerDownEvent(device: _device, pointer: pointer, position: start),
    );
    hud.hand.isDown = true;
    await _wait(0.15);
    await _play(seconds, (t) {
      final part = eased
          ? Curves.easeInOutCubic.transform(t)
          : Curves.easeInOutSine.transform(t);
      final at = start + way(part);
      _send(
        PointerMoveEvent(
          device: _device,
          pointer: pointer,
          position: at,
          delta: at - last,
        ),
      );
      last = hud.hand.at = at;
    });
    await _wait(0.15);
    _send(PointerUpEvent(device: _device, pointer: pointer, position: last));
    hud.hand.isDown = false;
  }

  void _report(int began) {
    String ms(num micros) => (micros / 1000).toStringAsFixed(1);
    int finish(FrameTiming frame) =>
        frame.timestampInMicroseconds(FramePhase.rasterFinish);
    say('${timings.length} frames');
    final json = <Object>[];
    for (final (name, from, to) in marks) {
      final inside = [
        for (final frame in timings)
          if (frame.timestampInMicroseconds(FramePhase.vsyncStart) >= from &&
              finish(frame) <= to)
            frame,
      ];
      json.add({
        'name': name,
        'from': (from - began) / 1e6,
        'to': (to - began) / 1e6,
      });
      if (inside.length < 2) {
        say('$name: ${inside.length} frames in ${ms(to - from)}');
        continue;
      }
      final gaps = [
        for (var i = 1; i < inside.length; i++)
          finish(inside[i]) - finish(inside[i - 1]),
      ]..sort();
      final build = [
        for (final frame in inside) frame.buildDuration.inMicroseconds,
      ]..sort();
      final raster = [
        for (final frame in inside) frame.rasterDuration.inMicroseconds,
      ]..sort();
      num part(List<int> list, double of) => list[(list.length * of).floor()];
      final fps =
          (inside.length - 1) * 1e6 / (finish(inside.last) - finish(inside.first));
      say(
        '$name: ${ms(to - from)} ms, ${fps.toStringAsFixed(1)} fps, gap '
        'p50 ${ms(part(gaps, .5))} p95 ${ms(part(gaps, .95))} '
        'p99 ${ms(part(gaps, .99))} max ${ms(gaps.last)}, over 25 ms '
        '${gaps.where((g) => g > 25000).length}, build p50 '
        '${ms(part(build, .5))} p95 ${ms(part(build, .95))} max '
        '${ms(build.last)}, raster p50 ${ms(part(raster, .5))} p95 '
        '${ms(part(raster, .95))} max ${ms(raster.last)}',
      );
    }
    File('$_folder/tour.json').writeAsStringSync(jsonEncode(json));
    say('memory ${ProcessInfo.currentRss ~/ 1048576} MB');
  }
}

class _Hand extends ChangeNotifier {
  Offset? get at => _at;
  Offset? _at;
  set at(Offset? value) {
    _at = value;
    notifyListeners();
  }

  bool get isDown => _isDown;
  bool _isDown = false;
  set isDown(bool value) {
    _isDown = value;
    notifyListeners();
  }
}

class _HandPainter extends CustomPainter {
  _HandPainter(this.hand) : super(repaint: hand);

  final _Hand hand;

  @override
  void paint(Canvas canvas, Size size) {
    final at = hand.at;
    if (at == null) return;
    final arrow = Path()
      ..moveTo(0, 0)
      ..lineTo(0, 17)
      ..lineTo(4, 13.4)
      ..lineTo(6.9, 19.8)
      ..lineTo(9.9, 18.5)
      ..lineTo(7.1, 12.3)
      ..lineTo(12.4, 12)
      ..close();
    canvas
      ..save()
      ..translate(at.dx, at.dy)
      ..scale(hand.isDown ? 1.4 : 1.6)
      ..drawShadow(arrow, const Color(0xFF000000), 2, true)
      ..drawPath(
        arrow,
        Paint()
          ..style = PaintingStyle.stroke
          ..strokeJoin = StrokeJoin.round
          ..strokeWidth = 2.4
          ..color = const Color(0xFFFFFFFF),
      )
      ..drawPath(arrow, Paint()..color = const Color(0xFF111114))
      ..restore();
  }

  @override
  bool shouldRepaint(_HandPainter old) => false;
}

/// Counts every frame that is begun. The next one only begins once the screen
/// has taken the one before the last, so slow drawing shows up here too.
class _Hud extends ChangeNotifier {
  _Hud() {
    SchedulerBinding.instance.addPersistentFrameCallback(_frame);
  }

  final _Hand hand = _Hand();
  ValueListenable<Camera>? camera;
  int boards = 0;
  int layers = 0;
  final Stopwatch _watch = Stopwatch();
  double? opened;
  bool get isOpening => _watch.isRunning;
  double get since => _watch.elapsedMilliseconds / 1000;

  void startTimer() => _watch.start();
  void stopTimer() {
    _watch.stop();
    opened = since;
  }

  final List<double> gaps = [];
  final List<int> _times = [];
  int _shownAt = 0;
  int fps = 0;

  void _frame(Duration _) {
    final now = Timeline.now;
    if (_times.isNotEmpty) {
      gaps.add((now - _times.last) / 1000);
      if (gaps.length > 90) gaps.removeAt(0);
    }
    _times.add(now);
    while (_times.length > 2 && now - _times.first > 600000) {
      _times.removeAt(0);
    }
    if (now - _shownAt > 250000 && _times.length > 2) {
      _shownAt = now;
      fps = ((_times.length - 1) * 1e6 / (now - _times.first)).round();
    }
    SchedulerBinding.instance.addPostFrameCallback((_) => notifyListeners());
    SchedulerBinding.instance.scheduleFrame();
  }
}

class _HudView extends StatelessWidget {
  const _HudView(this.hud);

  final _Hud hud;

  @override
  Widget build(BuildContext context) => IgnorePointer(
    child: RepaintBoundary(
      child: CustomPaint(size: const Size(292, 256), painter: _HudPainter(hud)),
    ),
  );
}

class _HudPainter extends CustomPainter {
  _HudPainter(this.hud) : super(repaint: hud);

  final _Hud hud;

  static void _text(
    Canvas canvas,
    String text,
    Offset at,
    double size, {
    int weight = 400,
    Color color = const Color(0xFFFBF6EC),
    double? right,
  }) {
    final painter = TextPainter(
      textDirection: TextDirection.ltr,
      text: TextSpan(
        text: text,
        style: TextStyle(
          fontFamily: 'Work Sans',
          fontSize: size,
          height: 1,
          color: color,
          fontWeight: FontWeight.values[weight ~/ 100 - 1],
          fontFeatures: const [FontFeature.tabularFigures()],
        ),
      ),
    )..layout();
    painter
      ..paint(canvas, right == null ? at : Offset(right - painter.width, at.dy))
      ..dispose();
  }

  static String _number(int value) =>
      '$value'.replaceAllMapped(RegExp(r'(\d)(?=(\d{3})+$)'), (m) => '${m[1]},');

  @override
  void paint(Canvas canvas, Size size) {
    const muted = Color(0xFFA9A6B4);
    canvas
      ..drawRRect(
        RRect.fromRectAndRadius(Offset.zero & size, const Radius.circular(16)),
        Paint()..color = const Color(0xFF22222A),
      )
      ..drawRRect(
        RRect.fromRectAndRadius(
          (Offset.zero & size).deflate(0.75),
          const Radius.circular(15.25),
        ),
        Paint()
          ..style = PaintingStyle.stroke
          ..strokeWidth = 1.5
          ..color = const Color(0xFF4A4A58),
      );
    if (hud.opened == null) {
      _text(canvas, 'Opening', const Offset(20, 24), 19, weight: 600, color: muted);
      _text(
        canvas,
        hud.isOpening ? hud.since.toStringAsFixed(1) : '0.0',
        const Offset(18, 60),
        88,
        weight: 700,
      );
      _text(canvas, 'seconds', const Offset(20, 160), 19, weight: 600, color: muted);
      return;
    }
    _text(canvas, '${hud.fps}', const Offset(18, 18), 80, weight: 700);
    _text(canvas, 'frames', const Offset(0, 44), 18, weight: 600, color: muted, right: 272);
    _text(canvas, 'per second', const Offset(0, 67), 18, weight: 600, color: muted, right: 272);

    // One bar per frame. The line is what 60 per second allow.
    const top = 106.0, height = 42.0;
    const left = 20.0, wide = 252.0;
    final paint = Paint();
    for (final (i, gap) in hud.gaps.indexed) {
      final x = left + (90 - hud.gaps.length + i) * wide / 90;
      final h = math.min(height, gap / 50 * height);
      paint.color = gap > 25 ? const Color(0xFFEB4A35) : const Color(0xFF7FD1A0);
      canvas.drawRect(Rect.fromLTWH(x, top + height - h, 2, h), paint);
    }
    void line(double y, String name, String value) {
      _text(canvas, name, Offset(20, y), 16, weight: 500, color: muted);
      _text(canvas, value, Offset(0, y), 16, weight: 700, right: 272);
    }

    line(166, 'Boards', _number(hud.boards));
    line(192, 'Layers', _number(hud.layers));
    final zoom = (hud.camera?.value.zoom ?? 1) * 100;
    line(
      218,
      'Zoom',
      zoom < 10 ? '${zoom.toStringAsFixed(1)} %' : '${zoom.round()} %',
    );
  }

  @override
  bool shouldRepaint(_HudPainter old) => false;
}
