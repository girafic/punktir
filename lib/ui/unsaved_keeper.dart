import 'dart:async';

import 'package:flutter/foundation.dart';

import 'kept_tabs.dart';
import 'tab_pack.dart';
import 'tabs.dart';

/// Writes unsaved work aside while someone works, for the desktop. Tablets do it
/// when the app leaves the screen, but nobody announces a crash.
class UnsavedKeeper {
  UnsavedKeeper(this._kept, this._tabs);

  final KeptTabs _kept;
  final List<EditorTab> Function() _tabs;

  static const Duration step = Duration(seconds: 2);

  /// It waits for a pause, but not longer than this.
  static const Duration _longest = Duration(seconds: 20);

  /// Files on a server save themselves within a moment. Only if that does not
  /// work there is something to lose.
  static const Duration _patience = Duration(seconds: 10);

  /// After an error.
  static const Duration _pause = Duration(minutes: 1);

  /// Writing should not take up more than a tenth of the time.
  static const int _share = 10;

  final Map<EditorTab, _Place> _places = {};

  /// Rescued tabs that were closed before they were open. Nobody has seen them,
  /// so they are there again next time.
  final Set<String> _unseen = {};
  final Stopwatch _clock = Stopwatch()..start();
  Timer? _timer;
  int _count = 0;
  bool _isBusy = false;

  void start() => _timer ??= Timer.periodic(step, (_) => unawaited(look()));

  void dispose() => _timer?.cancel();

  /// Tabs from last time. Each one goes to [adopt] or [forget].
  Future<List<RescuedTab>> rescue() => _kept.rescue();

  /// [tab] goes on with the rescued tab from [key].
  void adopt(EditorTab tab, String key) =>
      _places[tab] = _Place(key)..isKept = true;

  Future<void> forget(String key) => _kept.drop(key);

  /// The window closes, and everything in it has been saved or given up. If it
  /// stays after all, the next change is kept again. The next start opens
  /// [places].
  Future<void> leave({List<TabPack> places = const []}) async {
    for (final tab in _tabs()) {
      final document = tab.view?.unsaved;
      if (document == null) continue;
      _placeOf(tab)
        ..isKept = false
        ..written = document;
    }
    final unseen = {
      ..._unseen,
      for (final place in _places.values)
        if (place.isUnseen) place.key,
    };
    for (final key in unseen) {
      await _kept.opened(key);
    }
    for (final (index, place) in places.indexed) {
      final key = 'place-${'$index'.padLeft(3, '0')}';
      await _kept.put(key, place);
      unseen.add(key);
    }
    await _kept.clear(except: unseen);
  }

  _Place _placeOf(EditorTab tab) => _places[tab] ??= _Place('tab-${_count++}');

  /// Looks at every tab and writes what has changed.
  @visibleForTesting
  Future<void> look() async {
    if (_isBusy) return;
    _isBusy = true;
    try {
      final tabs = _tabs();
      for (final tab in [..._places.keys]) {
        if (!tabs.contains(tab)) await _release(_places.remove(tab)!);
      }
      for (final tab in tabs) {
        await _follow(tab);
      }
    } finally {
      _isBusy = false;
    }
  }

  Future<void> _release(_Place place) async {
    if (!place.isKept) return;
    if (place.isUnseen) {
      _unseen.add(place.key);
      return;
    }
    place.isKept = false;
    await _kept.drop(place.key);
  }

  Future<void> _follow(EditorTab tab) async {
    final view = tab.view;
    if (view == null) return;
    final document = view.unsaved;
    if (document == null) {
      final place = _places[tab];
      // A rescued tab may still be opening.
      if (place == null || place.written == null) return;
      await _release(place);
      place
        ..written = null
        ..since = null;
      return;
    }
    final place = _placeOf(tab);
    if (place.isUnseen) {
      place.written = document;
      return _kept.opened(place.key);
    }
    if (identical(document, place.written)) return;
    final isCalm = identical(document, place.seen);
    place.seen = document;
    final now = _clock.elapsed;
    final waited = now - (place.since ??= now);
    if (now < place.next ||
        !isCalm && waited < _longest ||
        view.savesItself && waited < _patience) {
      return;
    }
    try {
      final pack = await view.packUnsaved();
      if (pack == null) return;
      await _kept.put(place.key, pack);
    } on Object catch (error) {
      debugPrint('Unsaved work: $error');
      place.next = now + _pause;
      return;
    }
    final end = _clock.elapsed;
    place
      ..isKept = true
      ..written = document
      ..since = null
      ..next = end + (end - now) * _share;
  }
}

/// What is known about a tab.
class _Place {
  _Place(this.key);

  final String key;

  /// The state that has been written, or that nobody wants back.
  Object? written;

  /// The state when it was looked at last.
  Object? seen;

  /// When it was changed for the first time after that.
  Duration? since;

  /// Not before this.
  Duration next = Duration.zero;

  /// Whether there is something of it on the disk.
  bool isKept = false;

  /// Rescued, but not open yet.
  bool get isUnseen => isKept && written == null;
}
