// Tells where the time goes when a very large selection is used. Starts as an
// app of its own in profile mode, see .github/workflows/profile.yml:
//
//   flutter build linux --profile -t tool/profile.dart
//   PROFILE_FILE=punktir-stress-test.penpot build/linux/x64/profile/bundle/punktir
//
// For every step it says how long the thread of the interface works on it, and
// on which functions. The drawing itself is only good for comparisons, these
// machines have no graphics card for it.
import 'dart:developer' as developer;
import 'dart:io';
import 'dart:isolate';
import 'dart:ui' show FrameTiming;

import 'package:flutter/gestures.dart';
import 'package:flutter/widgets.dart';
import 'package:punktir/editor/editor_controller.dart';
import 'package:punktir/format/penpot_package.dart';
import 'package:punktir/main.dart';
import 'package:punktir/platform/settings.dart';
import 'package:punktir/ui/viewport.dart';
import 'package:vm_service/vm_service.dart' as vm;
import 'package:vm_service/vm_service_io.dart';

late final IOSink _log;
void say(String line) {
  stdout.writeln(line);
  _log.writeln(line);
}

Future<void> main() async {
  final binding = WidgetsFlutterBinding.ensureInitialized();
  _log = File(Platform.environment['PROFILE_LOG'] ?? 'profile.txt').openWrite();
  try {
    await _Profile(binding).run(File(Platform.environment['PROFILE_FILE']!));
  } on Object catch (error, stack) {
    say('ABORTED $error\n$stack');
  }
  say('DONE');
  await _log.flush();
  exit(0);
}

class _Profile {
  _Profile(this.binding);

  final WidgetsBinding binding;
  final EditorController controller = EditorController();
  final List<FrameTiming> _frames = [];
  vm.VmService? _service;
  late final String _isolate;

  Future<void> run(File file) async {
    final info = await developer.Service.controlWebServer(enable: true);
    if (info.serverUri case final uri?) {
      _isolate = developer.Service.getIsolateId(Isolate.current)!;
      final path = [...uri.pathSegments.where((part) => part.isNotEmpty), 'ws'];
      _service = await vmServiceConnectUri(
        '${uri.replace(scheme: 'ws', pathSegments: path)}',
      );
    } else {
      say('no samples in this mode');
    }
    runApp(EditorApp(controller: controller, settings: AppSettings()));
    await binding.endOfFrame;
    await Future<void>.delayed(const Duration(seconds: 2));
    final document = await PenpotPackage.read(await file.readAsBytes());
    binding.addTimingsCallback(_frames.addAll);
    controller.open(document);
    // Drawing everything for the first time takes long here.
    await Future<void>.delayed(const Duration(seconds: 15));
    await _settle();
    final page = controller.page!;
    say(
      'FILE ${file.uri.pathSegments.last}: ${page.objects.length} shapes on '
      'the page, ${page.root.children.length} directly on it',
    );

    await _step('select all', controller.selectAll);
    say('  selected: ${controller.selection.length}');
    await Future<void>.delayed(const Duration(seconds: 3));
    await _shoot('1-selected');
    await _step('select one', () => controller.select([page.root.children[9]]));
    await _step('select all again', controller.selectAll);

    final box = _viewport;
    final board = page[page.root.children[9]]!;
    final from = box.localToGlobal(
      controller.camera.value.toScreen(board.selrect.center),
    );
    await _step('press', () => _pointer(PointerDownEvent.new, from));
    await _step('first move', () => _move(from + const Offset(6, 2)));
    await _steps('drag', 30, (i) => _move(from + Offset(8 + 4.0 * i, 2.0 * i)));
    await _shoot('2-dragging');
    await _step('let go', () => _pointer(PointerUpEvent.new, _at));
    await _shoot('3-let-go');
    await _step('undo', controller.undo);
    await _step('redo', controller.redo);
    await _step('undo again', controller.undo);
    await _steps('arrow key', 10, (_) {
      controller.nudgeSelection(const Offset(1, 0));
    });
    await _shoot('4-arrow-keys');
    await _step('undo that', controller.undo);
    await _step('clear', () => controller.select(const []));

    await _shoot('5-back');
    final area = box.localToGlobal(Offset.zero) & box.size;
    final corner = area.topLeft + const Offset(40, 40);
    await _step('press beside it', () {
      _pointer(PointerDownEvent.new, corner);
    });
    await _steps('draw a frame around all', 30, (i) {
      _move(
        Offset.lerp(
          corner,
          area.bottomRight - const Offset(8, 8),
          (i + 1) / 30,
        )!,
      );
    });
    await _step('let go of it', () => _pointer(PointerUpEvent.new, _at));
    say('  selected: ${controller.selection.length}');
    await _step('duplicate all', () => controller.duplicateSelection());
    await _step('undo it', controller.undo);
    await _step('delete all', controller.deleteSelection);
    await _step('undo the deletion', controller.undo);
  }

  /// A picture of the screen, if the machine can make one.
  Future<void> _shoot(String name) async {
    final folder = Platform.environment['PROFILE_SHOTS'];
    if (folder == null) return;
    await _settle();
    await Process.run('import', ['-window', 'root', '$folder/$name.png']);
  }

  // --- Input ---------------------------------------------------------------

  RenderBox get _viewport {
    RenderBox? found;
    void visit(Element element) {
      if (element.widget is EditorViewport) {
        found = element.renderObject as RenderBox?;
      } else {
        element.visitChildren(visit);
      }
    }

    binding.rootElement!.visitChildren(visit);
    return found!;
  }

  Offset _at = Offset.zero;

  void _pointer(Function event, Offset at) {
    _at = at;
    GestureBinding.instance.handlePointerEvent(
      Function.apply(event, const [], {
            #position: at,
            #kind: PointerDeviceKind.mouse,
            #pointer: 7,
            #viewId: binding.platformDispatcher.views.first.viewId,
            if (event == PointerDownEvent.new) #buttons: kPrimaryButton,
          })
          as PointerEvent,
    );
  }

  void _move(Offset to) {
    final delta = to - _at;
    _at = to;
    GestureBinding.instance.handlePointerEvent(
      PointerMoveEvent(
        position: to,
        delta: delta,
        kind: PointerDeviceKind.mouse,
        pointer: 7,
        buttons: kPrimaryButton,
        viewId: binding.platformDispatcher.views.first.viewId,
      ),
    );
  }

  // --- Measuring -----------------------------------------------------------

  Future<void> _step(String name, VoidCallback step) =>
      _steps(name, 1, (_) => step());

  Future<void> _steps(String name, int count, void Function(int i) step) async {
    await _settle();
    _frames.clear();
    await _service?.clearCpuSamples(_isolate);
    final own = Stopwatch();
    final watch = Stopwatch()..start();
    for (var i = 0; i < count; i++) {
      own.start();
      step(i);
      own.stop();
      binding.scheduleFrame();
      await binding.endOfFrame;
    }
    final total = watch.elapsedMicroseconds / 1000 / count;
    final samples = await _service?.getCpuSamples(_isolate, 0, 1 << 62);
    await _service?.clearCpuSamples(_isolate);
    final during = _frames.length;
    await _settle();
    final later = await _service?.getCpuSamples(_isolate, 0, 1 << 62);
    final builds = [
      for (final frame in _frames) frame.buildDuration.inMicroseconds / 1000,
    ]..sort();
    final drawn = [
      for (final frame in _frames) frame.rasterDuration.inMilliseconds,
    ]..sort();
    final before = own.elapsedMicroseconds / 1000 / count;
    final middle = builds.isEmpty ? 0.0 : builds[builds.length ~/ 2];
    final longest = builds.isEmpty ? 0.0 : builds.last;
    final frame = count == 1 ? longest : middle;
    say(
      '\n## $name: ${(before + frame).round()} ms, ${before.round()} before the '
      'frame and ${frame.round()} for it'
      '${count == 1 ? '' : ' (at most ${longest.round()})'}, '
      '${total.round()} until it is on the screen, drawing '
      '${drawn.isEmpty ? '-' : drawn[drawn.length ~/ 2]}',
    );
    if (samples != null) _tell(name, samples, total * count);
    // The interface may still have something to do afterwards.
    final slow = [
      for (final frame in _frames.skip(during))
        if (frame.buildDuration.inMilliseconds > 34)
          frame.buildDuration.inMilliseconds,
    ];
    if (later != null && slow.isNotEmpty) {
      say('  AFTERWARDS, frames of ${slow.take(8).join(', ')} ms');
      _tell('$name, later', later, 1000);
    }
  }

  void _tell(String step, vm.CpuSamples samples, double time) {
    final functions = samples.functions ?? const [];
    String nameOf(int index) {
      final function = functions[index].function;
      final (name, owner) = switch (function) {
        vm.FuncRef(:final name, :final owner) => (
          name,
          switch (owner) {
            vm.ClassRef(:final name) => name,
            vm.FuncRef(:final name) => name,
            _ => null,
          },
        ),
        vm.NativeFunction(:final name) => (name, 'native'),
        _ => ('$function', null),
      };
      final file = functions[index].resolvedUrl?.split('/').last ?? '';
      // The hash tables of Dart have endless names.
      final short = owner?.split('&').last;
      return '${short == null ? '' : '$short.'}$name ($file)';
    }

    final self = <int, int>{}, whole = <int, int>{};
    final all = samples.samples ?? const <vm.CpuSample>[];
    for (final sample in all) {
      final stack = sample.stack ?? const [];
      if (stack.isEmpty) continue;
      self.update(stack.first, (n) => n + 1, ifAbsent: () => 1);
      for (final index in stack.toSet()) {
        whole.update(index, (n) => n + 1, ifAbsent: () => 1);
      }
    }
    final each = (samples.samplePeriod ?? 1000) / 1000;
    void list(String title, Map<int, int> counts, int most, bool ours) {
      final sorted = counts.entries.toList()
        ..sort((a, b) => b.value.compareTo(a.value));
      final lines = [
        for (final MapEntry(:key, :value) in sorted)
          if (!ours ||
              (functions[key].resolvedUrl ?? '').contains('punktir/lib/') ||
              (functions[key].resolvedUrl ?? '').startsWith('package:punktir'))
            '    ${(value * each).round().toString().padLeft(6)} ms  ${nameOf(key)}',
      ];
      say('  $title');
      lines.take(most).forEach(say);
    }

    // Every stack from the outside in with the number of times it was seen, as
    // tools for flame graphs like it.
    final folded = <String, int>{};
    for (final sample in all) {
      final stack = sample.stack ?? const [];
      folded.update(
        stack.reversed.map(nameOf).join(';'),
        (n) => n + 1,
        ifAbsent: () => 1,
      );
    }
    final folder = Platform.environment['PROFILE_STACKS'];
    if (folder != null) {
      File('$folder/${step.replaceAll(' ', '-')}.folded').writeAsStringSync(
        [
          for (final MapEntry(:key, :value) in folded.entries) '$key $value\n',
        ].join(),
      );
    }

    say('  ${all.length} samples');
    if (time < 20 && all.length < 20) return;
    list('with everything it calls', whole, 32, true);
    list('itself', self, 14, false);
  }

  Future<void> _settle() async {
    var quiet = 0;
    var seen = _frames.length;
    for (var i = 0; i < 30 && quiet < 2; i++) {
      await Future<void>.delayed(const Duration(milliseconds: 600));
      quiet = _frames.length == seen ? quiet + 1 : 0;
      seen = _frames.length;
    }
  }
}
