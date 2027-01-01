import 'package:flutter/foundation.dart';

import 'android_updater.dart';
import 'mac_updater.dart';
import 'windows_updater.dart';

enum UpdateStep {
  none,

  /// It is on its way here, see [UpdateState.progress].
  loading,

  /// It has been checked and only waits for the app to end.
  ready,

  /// All windows close, and the new version starts.
  restarting,

  /// See [UpdateState.problem].
  failed,
}

@immutable
class UpdateState {
  const UpdateState(this.step, {this.version, this.progress, this.problem});

  static const UpdateState none = UpdateState(UpdateStep.none);

  final UpdateStep step;

  /// The version that it is about.
  final String? version;

  /// From 0 to 1, `null` if nobody knows.
  final double? progress;
  final String? problem;

  @override
  bool operator ==(Object other) =>
      other is UpdateState &&
      other.step == step &&
      other.version == version &&
      other.progress == progress &&
      other.problem == problem;

  @override
  int get hashCode => Object.hash(step, version, progress, problem);
}

/// Loads newer versions and installs them, after checking who has made them.
/// `UpdateCheck` finds out that there is one.
///
/// It never does so while someone works: the new version only replaces the old
/// one after that has ended, and that asks about unsaved changes as always.
abstract class Updater extends ChangeNotifier {
  Updater();

  /// `null` where the app cannot replace itself. On Linux the system does that,
  /// see `linux_packages.dart`.
  static Updater? forSystem({required String current}) =>
      switch (defaultTargetPlatform) {
        _ when kIsWeb => null,
        TargetPlatform.macOS => MacUpdater(),
        TargetPlatform.windows => WindowsUpdater(current: current),
        TargetPlatform.android => AndroidUpdater(current: current),
        _ => null,
      };

  UpdateState get state => _state;
  UpdateState _state = UpdateState.none;

  /// Whether it works for this copy of the app.
  bool get isAble => _isAble;
  bool _isAble = false;

  /// Whether it is enough to quit the app, or someone has to agree to the
  /// restart.
  bool get installsOnQuit;

  /// Whether the new version starts by itself after [restart].
  bool get comesBack => true;

  bool _isDisposed = false;

  @protected
  void show(UpdateState state) {
    if (state == _state || _isDisposed) return;
    _state = state;
    notifyListeners();
  }

  @protected
  void enable() {
    if (_isAble || _isDisposed) return;
    _isAble = true;
    notifyListeners();
  }

  /// Finds out whether it works here, and whether something is ready already.
  Future<void> start();

  /// Loads the latest version, supposedly [version]. If it [isQuiet], nobody
  /// learns about a problem.
  Future<void> fetch(String version, {bool isQuiet = false});

  /// Stops loading or restarting.
  void cancel();

  /// Closes all windows and comes back as the new version. Any of them can say
  /// no.
  Future<void> restart();

  /// This window has agreed to close.
  Future<void> leave() async {}

  /// The problem is known.
  void forget() {
    if (state.step == UpdateStep.failed) show(UpdateState.none);
  }

  @override
  void dispose() {
    _isDisposed = true;
    super.dispose();
  }
}
