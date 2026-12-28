import 'dart:async';
import 'dart:typed_data';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';

import '../editor/editor_controller.dart';
import '../editor/shape_factory.dart';
import '../l10n/l10n.dart';
import 'api/plugin_api.dart';
import 'plugin_manifest.dart';
import 'plugin_network.dart';
import 'plugin_session.dart';
import 'plugin_shelf.dart';

/// Installed plugins and the one that is currently running in a file, after
/// `plugins.cljs` in Penpot.
class PluginDesk extends ChangeNotifier {
  PluginDesk({
    required this.editor,
    required this.host,
    required this.onNotice,
    required this.mayUpdate,
    required this.mayEdit,
    required this.shelf,
    this.send = sendToWeb,
    Future<String> Function()? prelude,
  }) : _prelude =
           prelude ??
           (() => rootBundle.loadString('assets/plugins/penpot.js')) {
    shelf.addListener(_onShelf);
  }

  final EditorController editor;
  final PluginHost host;
  final ValueChanged<String> onNotice;

  /// Asks whether a plugin that has changed may continue.
  final Future<bool> Function(PluginManifest plugin) mayUpdate;

  /// Whether the open file can be changed.
  final bool Function() mayEdit;
  final PluginShelf shelf;
  final WebSend send;
  final Future<String> Function() _prelude;

  /// The part that runs JavaScript and the window for it only belong to the app
  /// for the Mac so far.
  static bool get isSupported => defaultTargetPlatform == TargetPlatform.macOS;

  /// Here Penpot presents plugins.
  static const String catalog = 'https://penpot.app/penpothub/plugins';

  /// A server may take this long for a manifest or the code.
  static const Duration _patience = Duration(seconds: 15);

  List<PluginManifest> get installed => shelf.installed;

  /// Another tab can remove a plugin that is running here.
  void _onShelf() {
    final running = _session?.manifest.id;
    if (running != null && !installed.any((plugin) => plugin.id == running)) {
      close();
    }
    notifyListeners();
  }

  PluginSession? _session;
  PluginSession? get session => _session;

  bool _isDisposed = false;

  /// Goes up with every opening. This way a slow one does not win against a
  /// later one.
  int _turn = 0;

  // --- List -----------------------------------------------------------------

  Future<void> load() => shelf.load();

  /// Reads what is at the address [text]. Throws a [PluginProblem] if there is
  /// no plugin there.
  Future<PluginManifest> find(String text) {
    final url = PluginManifest.addressOf(text);
    return url == null
        ? Future.error(PluginProblem.url)
        : _fetch(url, onError: PluginProblem.url);
  }

  Future<PluginManifest> _fetch(
    Uri url, {
    required PluginProblem onError,
  }) async {
    final String source;
    try {
      source = await PluginNetwork(
        url,
        send: send,
      ).loadText(url).timeout(_patience);
    } on Object catch (error) {
      debugPrint('Plugin $url: $error');
      throw onError;
    }
    return PluginManifest.parse(
      url,
      source,
      newId: newId,
      known: installed,
    );
  }

  void install(PluginManifest plugin) {
    if (_isDisposed) return;
    _icons.remove(plugin.id);
    shelf.put(plugin);
  }

  void remove(PluginManifest plugin) {
    if (_session?.manifest.id == plugin.id) close();
    _icons.remove(plugin.id);
    shelf.remove(plugin);
  }

  final Map<String, Future<Uint8List?>> _icons = {};

  /// Content of the icon. `null` if there is none.
  Future<Uint8List?> iconOf(PluginManifest plugin) =>
      _icons.putIfAbsent(plugin.id, () async {
        final url = plugin.iconUrl;
        if (url == null || !url.scheme.startsWith('http')) return null;
        try {
          return await PluginNetwork(
            plugin.host,
            send: send,
          ).load(url).timeout(_patience);
        } on Object catch (error) {
          debugPrint('Icon $url: $error');
          return null;
        }
      });

  // --- Running --------------------------------------------------------------

  /// Opens [plugin]. Like Penpot, the editor first checks whether it is still
  /// the one that someone has agreed to.
  Future<void> open(PluginManifest plugin) async {
    final turn = ++_turn;
    bool isStale() => _isDisposed || turn != _turn || editor.document == null;
    try {
      final now = await _fetch(plugin.url, onError: PluginProblem.unreachable);
      if (isStale()) return;
      if (now.edits && !mayEdit()) {
        return onNotice(
          tr('You need to be an editor to use this plugin'),
        );
      }
      final current = PluginManifest.fromJson({
        ...now.toJson(),
        'id': plugin.id,
      })!;
      if (!current.isSame(plugin)) {
        if (!await mayUpdate(current) || isStale()) return;
        install(current);
      }
      final prelude = await _prelude();
      final String code;
      try {
        code = await PluginNetwork(
          current.host,
          send: send,
        ).loadText(current.codeUrl).timeout(_patience);
      } on Object catch (error) {
        debugPrint('Plugin ${current.codeUrl}: $error');
        throw PluginProblem.unreachable;
      }
      try {
        await host.prepare();
      } on Object catch (error) {
        // It works without it too, the plugin is just missing its memory then.
        debugPrint('Plugin data: $error');
      }
      if (isStale()) return;
      _start(current, prelude, code);
    } on PluginProblem catch (problem) {
      if (!_isDisposed) onNotice(problem.message);
    }
  }

  void _start(PluginManifest plugin, String prelude, String code) {
    close();
    late final PluginSession session;
    session = PluginSession(
      manifest: plugin,
      editor: editor,
      host: host,
      prelude: prelude,
      send: send,
      storage: shelf.stored(plugin),
      onStore: (values) => shelf.store(plugin, values),
      onClosed: () {
        // It can close itself in the middle of a call.
        scheduleMicrotask(session.dispose);
        if (!identical(_session, session)) return;
        _session = null;
        if (!_isDisposed) notifyListeners();
      },
    );
    _session = session;
    final error = session.start(code);
    if (error != null) {
      onNotice(
        tr('“{0}” has crashed: {1}', [
          plugin.name,
          error.split('\n').first,
        ]),
      );
    }
    notifyListeners();
  }

  void close() {
    _turn++;
    _session?.close();
  }

  @override
  void dispose() {
    _isDisposed = true;
    shelf.removeListener(_onShelf);
    _session?.close();
    super.dispose();
  }
}
