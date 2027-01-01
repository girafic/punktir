import 'dart:async';
import 'dart:io';

import 'package:flutter/foundation.dart';

import '../l10n/l10n.dart';
import 'settings.dart';
import 'updater.dart';

/// Looks whether there is a newer version of the app, once a day at most.
///
/// It only asks where the latest release on GitHub is. The app says nothing
/// about itself. What it finds is in the settings, so that every window knows
/// and nobody has to ask again. [updater] installs it, on its own only if
/// someone wants that.
class UpdateCheck extends ChangeNotifier {
  UpdateCheck(
    this.settings, {
    required this.current,
    this.updater,
    this.isManaged = false,
    Future<String?> Function(Uri latest)? ask,
    DateTime Function()? now,
  }) : _ask = ask ?? askGitHub,
       _now = now ?? DateTime.now {
    _shown = _state;
    settings.addListener(_onSettings);
    updater?.addListener(_onUpdater);
  }

  /// The iPad only has the version that someone has built with Xcode.
  static bool get isSupported => defaultTargetPlatform != TargetPlatform.iOS;

  static final Uri page = Uri.https(
    'github.com',
    '/girafic/punktir/releases/latest',
  );

  /// Everything that has changed.
  static final Uri releases = Uri.https(
    'github.com',
    '/girafic/punktir/releases',
  );

  static const Duration _pause = Duration(days: 1);

  final AppSettings settings;

  /// Version of this app.
  final String current;

  /// `null` where the app cannot replace itself.
  final Updater? updater;

  /// Whether the system brings new versions, see [isUpdatedBySystem].
  final bool isManaged;
  final Future<String?> Function(Uri latest) _ask;
  final DateTime Function() _now;
  Timer? _timer;
  Future<void>? _looking;
  late (String?, bool, bool, bool) _shown;

  (String?, bool, bool, bool) get _state =>
      (newer, isNews, settings.looksForUpdates, settings.installsUpdates);

  void _onSettings() {
    final state = _state;
    if (state == _shown) return;
    _shown = state;
    notifyListeners();
    // Someone may just have turned it on.
    if (_timer != null) unawaited(lookIfDue());
    _fetchIfWanted();
  }

  void _onUpdater() {
    notifyListeners();
    _fetchIfWanted();
  }

  /// Whether the app can install [newer]. Otherwise there is only the page.
  bool get canInstall => updater?.isAble ?? false;

  /// How far that is.
  UpdateState get progress => updater?.state ?? UpdateState.none;

  /// Loads [newer], whoever wants it can restart then.
  void install() {
    if (newer case final newer?) unawaited(updater?.fetch(newer));
  }

  /// Only once per version and start, whatever the reason was.
  String? _fetched;

  void _fetchIfWanted() {
    final newer = this.newer;
    if (_timer == null ||
        !settings.installsUpdates ||
        !canInstall ||
        !isNews ||
        newer == _fetched ||
        progress.step != UpdateStep.none) {
      return;
    }
    _fetched = newer;
    unawaited(updater!.fetch(newer!, isQuiet: true));
  }

  /// The latest version, `null` if this is the latest one as far as anyone
  /// knows.
  String? get newer => switch (settings.latestVersion) {
    final latest? when isNewerVersion(latest, current) => latest,
    _ => null,
  };

  /// Whether to point out [newer]. Who skips a version is not reminded of it
  /// again.
  bool get isNews => newer != null && newer != settings.skippedVersion;

  void skip() => settings.skippedVersion = newer;

  /// Looks now and then, as long as the app is open.
  void start() {
    _timer ??= Timer.periodic(
      const Duration(hours: 1),
      (_) => unawaited(lookIfDue()),
    );
    unawaited(updater?.start());
    unawaited(lookIfDue());
  }

  /// Like [look], but not if it is turned off or was done today, and without a
  /// complaint.
  Future<void> lookIfDue() async {
    if (!settings.looksForUpdates) return;
    final last = settings.lookedForUpdates;
    // A clock that was wrong must not stop it for years.
    if (last != null && _now().difference(last).abs() < _pause) return;
    try {
      await look();
    } on IOException catch (error) {
      debugPrint('Updates: $error');
    }
  }

  /// Asks GitHub right away.
  Future<void> look() => _looking ??= _look().whenComplete(() {
    _looking = null;
  });

  Future<void> _look() async {
    // Also when it fails, otherwise it would ask every hour while GitHub has
    // problems.
    settings.lookedForUpdates = _now();
    final latest = await _ask(page);
    if (latest == null) {
      throw HttpException(tr('GitHub gave no answer.'), uri: page);
    }
    settings.latestVersion = latest;
  }

  /// GitHub answers with the address of the release, that is all it takes.
  @visibleForTesting
  static Future<String?> askGitHub(Uri latest) async {
    final client = HttpClient()
      ..connectionTimeout = const Duration(seconds: 15)
      ..userAgent = 'Punktir';
    try {
      final request = await client.headUrl(latest)
        ..followRedirects = false;
      final response = await request.close().timeout(
        const Duration(seconds: 15),
        onTimeout: () => throw HttpException(tr('Too slow'), uri: latest),
      );
      await response.drain<void>();
      return versionIn(response.headers.value(HttpHeaders.locationHeader));
    } finally {
      client.close();
    }
  }

  static final RegExp _release = RegExp(r'/releases/tag/v(\d+(?:\.\d+)*)$');

  @visibleForTesting
  static String? versionIn(String? address) =>
      _release.firstMatch(address ?? '')?[1];

  @override
  void dispose() {
    _timer?.cancel();
    settings.removeListener(_onSettings);
    updater?.dispose();
    super.dispose();
  }
}

/// Whether the version [one] came after [other].
bool isNewerVersion(String one, String other) {
  List<int> parts(String version) => [
    for (final part in version.split('.')) int.tryParse(part) ?? 0,
  ];
  final (a, b) = (parts(one), parts(other));
  for (var i = 0; i < a.length || i < b.length; i++) {
    final difference = (i < a.length ? a[i] : 0) - (i < b.length ? b[i] : 0);
    if (difference != 0) return difference > 0;
  }
  return false;
}
