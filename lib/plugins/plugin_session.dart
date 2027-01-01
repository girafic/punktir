import 'dart:async';
import 'dart:convert';
import 'dart:math' as math;
import 'dart:ui' show Size;

import 'package:flutter/foundation.dart';

import '../editor/editor_controller.dart';
import '../format/json_utils.dart';
import '../model/document.dart';
import 'api/file_api.dart';
import 'api/page_api.dart';
import 'api/plugin_api.dart';
import 'api/wire.dart';
import 'js_engine.dart';
import 'plugin_manifest.dart';
import 'plugin_network.dart';

/// Window that a plugin has opened.
class PluginWindow {
  const PluginWindow({
    required this.title,
    required this.url,
    required this.size,
    required this.isHidden,
  });

  static const Size standard = Size(335, 590);
  static const double smallest = 200;

  final String title;
  final Uri url;

  /// Requested size. It cannot be more than the window of the app.
  final Size size;
  final bool isHidden;

  PluginWindow resized(Size size) =>
      PluginWindow(title: title, url: url, size: size, isHidden: isHidden);
}

/// A line on the console of a plugin.
typedef PluginLine = ({String level, String text, DateTime time});

/// A running plugin: its code, its window and what it hears from the app.
class PluginSession extends ChangeNotifier implements PluginSelf {
  PluginSession({
    required this.manifest,
    required this.editor,
    required this.host,
    required this.prelude,
    required this.onClosed,
    this.send = sendToWeb,
    Map<String, String> storage = const {},
    this.onStore,
  }) : _storage = storage,
       network = PluginNetwork(manifest.host, send: send);

  final PluginManifest manifest;
  final EditorController editor;
  final PluginHost host;

  /// Content of `assets/plugins/penpot.js`.
  final String prelude;
  final VoidCallback onClosed;
  final WebSend send;
  final PluginNetwork network;
  final ValueChanged<Map<String, String>>? onStore;

  late final PluginApi api = PluginApi(
    editor: editor,
    host: host,
    self: this,
    id: manifest.id,
    name: manifest.name,
    permissions: manifest.permissions,
    settle: _send,
  );

  JsEngine? _engine;
  int _depth = 0;
  bool _isClosed = false;
  bool get isClosed => _isClosed;

  /// Lines for the console, the latest last.
  final List<PluginLine> log = [];
  static const int _mostLines = 500;

  // --- Lifetime -------------------------------------------------------------

  /// Runs [code]. Returns the error if one ends the plugin.
  String? start(String code) {
    try {
      _engine = JsEngine(prelude: prelude, host: _answer);
    } on Object catch (error) {
      close();
      return '$error';
    }
    // From version 2 on, plugins get invalid values as errors.
    api.throwValidationErrors = manifest.version >= 2;
    _send({
      't': 'flags',
      'v': {
        'throwValidationErrors': api.throwValidationErrors,
        'naturalChildOrdering': api.naturalChildOrdering,
      },
    });
    _page = editor.page;
    _document = editor.document;
    _selection = editor.selection;
    editor.addListener(_look);
    final error = _enter(() => _engine!.run(code, file: manifest.code));
    if (error != null) {
      report(error, level: 'error');
      close();
    }
    return error;
  }

  /// Starts the code once more, Penpot does this when the window reloads.
  Future<void> reload() async {
    final code = await network.loadText(manifest.codeUrl);
    if (_isClosed) return;
    _dropAll();
    final error = _enter(() => _engine!.run(code, file: manifest.code));
    if (error != null) report(error, level: 'error');
  }

  void _dropAll() {
    for (final timer in _timers.values) {
      timer.cancel();
    }
    _timers.clear();
    _listeners.clear();
    _send(const {'t': 'reset'});
  }

  @override
  void close() {
    if (_isClosed) return;
    _isClosed = true;
    editor.removeListener(_look);
    for (final timer in [..._timers.values, ..._waiting.values]) {
      timer.cancel();
    }
    _timers.clear();
    _waiting.clear();
    _listeners.clear();
    _window = null;
    api.context.dispose();
    // It is still running, called from inside the plugin.
    if (_depth == 0) _end();
    onClosed();
    notifyListeners();
  }

  void _end() {
    _engine?.close();
    _engine = null;
  }

  /// Calls JavaScript. Everything that happens to the document meanwhile
  /// becomes one step in the history.
  String? _enter(String? Function() action) {
    if (_engine == null) return null;
    final outer = _depth++ == 0;
    if (outer) editor.beginBlock(api.label);
    try {
      return action();
    } finally {
      if (outer) editor.endBlock();
      _depth--;
      if (outer && _isClosed) _end();
    }
  }

  void _send(Json message) {
    if (_isClosed || _engine == null) return;
    final error = _enter(() => _engine!.send(message));
    if (error != null) report(error, level: 'error');
  }

  /// Why it had to end, `null` as long as it did not.
  String? get failure => _failure;
  String? _failure;

  /// Ends it because something that it needs is gone.
  void crash(String reason) {
    if (_isClosed) return;
    report(reason);
    _failure = reason;
    close();
  }

  @override
  void report(String message, {String level = 'error'}) {
    log.add((level: level, text: message, time: DateTime.now()));
    if (log.length > _mostLines) log.removeRange(0, log.length - _mostLines);
    debugPrint('[${manifest.name}] $level: $message');
  }

  // --- Calls ----------------------------------------------------------------

  String _answer(String name, String arguments) {
    // If the plugin closes itself, the rest comes to nothing.
    if (_isClosed && name != 'log') return '{"e":"The plugin is closed"}';
    final args = name == 'rejected'
        ? <Object?>[arguments]
        : jsonDecode(arguments) as List<Object?>;
    if (name == 'get' || name == 'set' || name == 'call') {
      return api.answer(name, args);
    }
    try {
      final value = _own(name, args);
      return identical(value, undefined)
          ? '{}'
          : jsonEncode({
              'v': value is Future<Object?> ? api.promise(value) : value,
            });
    } on PluginError catch (error) {
      return jsonEncode({'e': error.message});
    } on NotValid catch (error) {
      return jsonEncode({
        'code': error.code,
        'e': describeValue(error.value ?? ''),
        'v': null,
      });
    } on Object catch (error) {
      return jsonEncode({'e': '$error'});
    }
  }

  Object? _own(String name, List<Object?> args) {
    switch (name) {
      case 'log':
        report('${args[1]}', level: '${args[0]}');
      case 'crashed' || 'rejected':
        report('${args[0]}');
      case 'part':
        api.context.needPermission('${args[0]}');
      case 'flag':
        final value = args[1] == true;
        if (args[0] == 'naturalChildOrdering') {
          api.naturalChildOrdering = value;
        } else {
          api.throwValidationErrors = value;
        }
      case 'center':
        return api.context.centerOf(fromWire(args[0]));
      case 'timer':
        _startTimer(args[0]! as int, args[1]! as num, repeat: args[2] == true);
      case 'untimer':
        _timers.remove(args[0])?.cancel();
      case 'fetch':
        return _fetch('${args[0]}', asJson(args[1])!);
      case 'listen':
        _listen(args[0], args[1]! as int, asJson(fromWire(args[2])));
      case 'unlisten':
        _listeners.remove(args[0]);
      case 'ui':
        return _ui('${args[0]}', args.skip(1).toList());
      default:
        throw PluginError('$name is not supported');
    }
    return undefined;
  }

  Future<Object?> _fetch(String url, Json options) async {
    final body = fromWire(options['body']);
    final answer = await network.fetch(
      url,
      method: '${options['method']}',
      headers: {
        for (final MapEntry(:key, :value)
            in (asJson(options['headers']) ?? const {}).entries)
          key: '$value',
      },
      body: switch (body) {
        null => null,
        final List<int> bytes => bytes,
        _ => utf8.encode('$body'),
      },
    );
    return {
      'ok': answer.status >= 200 && answer.status < 300,
      'status': answer.status,
      'statusText': answer.reason,
      'url': '${answer.uri}',
      'body': utf8.decode(answer.body, allowMalformed: true),
    };
  }

  // --- Time -----------------------------------------------------------------

  final Map<int, Timer> _timers = {};

  void _startTimer(int id, num delay, {required bool repeat}) {
    final wait = Duration(milliseconds: math.max(0, delay.round()));
    void fire() {
      if (!repeat) _timers.remove(id);
      _send({'t': 'timer', 'id': id});
    }

    // As in the browser, a repetition does not run more often than every 4 ms.
    _timers[id] = repeat
        ? Timer.periodic(
            wait < const Duration(milliseconds: 4)
                ? const Duration(milliseconds: 4)
                : wait,
            (_) => fire(),
          )
        : Timer(wait, fire);
  }

  // --- Storage --------------------------------------------------------------

  Map<String, String> _storage;

  @override
  Map<String, String> get storage => _storage;

  @override
  void storeAll(Map<String, String> values) {
    _storage = values;
    onStore?.call(values);
  }

  // --- Window ---------------------------------------------------------------

  PluginWindow? _window;
  PluginWindow? get window => _window;

  /// Size that the window really has.
  Size? shownSize;

  final StreamController<Object?> _toWindow = StreamController.broadcast(
    sync: true,
  );

  /// Messages to the page in the window, as JSON with short forms.
  Stream<Object?> get messages => _toWindow.stream;

  /// Accepts a message from the window.
  void receive(Object? message) => _send({'t': 'ui', 'v': message});

  Object? _ui(String name, List<Object?> args) {
    switch (name) {
      case 'open':
        final title = fromWire(args[0]);
        final address = fromWire(args[1]);
        final options = asJson(fromWire(args[2]));
        if (title is! String || address is! String) {
          throw const PluginError('ui.open expects a name and a url');
        }
        final url = manifest.windowUrl(address, theme: host.theme);
        final server = Uri.tryParse(host.location.base);
        if (server != null &&
            server.hasAuthority &&
            url.origin == server.origin &&
            manifest.host.origin != server.origin) {
          throw PluginError(
            "Plugin UI URL must not point to Penpot's own domain: $url",
          );
        }
        if (_window?.url == url) return undefined;
        _window = PluginWindow(
          title: title,
          url: url,
          size: options == null
              ? PluginWindow.standard
              : _sizeOf(options['width'], options['height']),
          isHidden: options?['hidden'] == true,
        );
        notifyListeners();
      case 'size':
        final size = shownSize ?? _window?.size;
        return _window == null
            ? null
            : {'width': size!.width, 'height': size.height};
      case 'resize':
        final size = _sizeOf(fromWire(args[0]), fromWire(args[1]));
        _window = _window?.resized(size);
        notifyListeners();
      case 'send':
        _toWindow.add(args[0]);
    }
    return undefined;
  }

  static Size _sizeOf(Object? width, Object? height) {
    if (width is! num || height is! num || width <= 0 || height <= 0) {
      throw const PluginError('Width and height must be positive numbers');
    }
    return Size(width.toDouble(), height.toDouble());
  }

  // --- Events ---------------------------------------------------------------

  static const Set<String> _events = {
    'finish',
    'logout',
    'workspacechange',
    'pagechange',
    'filechange',
    'selectionchange',
    'themechange',
    'shapechange',
    'contentsave',
    'contentrollback',
  };

  final Map<int, ({String type, String? shape})> _listeners = {};

  /// Events that are about to be sent. Penpot combines what happens within ten
  /// milliseconds.
  final Map<int, Timer> _waiting = {};

  PenpotPage? _page;
  PenpotDocument? _document;
  Set<String> _selection = const {};

  void _listen(Object? type, int id, Json? props) {
    if (!_events.contains(type)) {
      throw PluginError('Invalid event type: ${describeValue(type)}');
    }
    api.context.needPermission('on');
    final shape = props?['shapeId'];
    if (shape != null && shape is! String) {
      throw PluginError('Invalid shapeId: ${describeValue(shape)}');
    }
    final wanted = shape is String && shape.trim().isNotEmpty ? shape : null;
    if (wanted != null && !_uuid.hasMatch(wanted)) {
      throw PluginError('Invalid shapeId: $wanted');
    }
    _listeners[id] = (type: '$type', shape: wanted);
  }

  static final RegExp _uuid = RegExp(
    r'^[0-9a-f]{8}(-[0-9a-f]{4}){3}-[0-9a-f]{12}$',
    caseSensitive: false,
  );

  /// Compares the editor with what the listeners have last heard.
  void _look() {
    final page = editor.page;
    final document = editor.document;
    final before = _page;
    if (!setEquals(_selection, editor.selection)) {
      _selection = editor.selection;
      emit('selectionchange', () => [..._selection]);
    }
    if (page != null && document != null) {
      if (before != null && before.fileId != page.fileId) {
        emit('filechange', () => FileApi.refTo(page.fileId));
      }
      if (before != null && before.id != page.id) {
        emit('pagechange', () => PageApi.refTo(page));
      }
      if (!identical(_document, document)) _watchShapes(before, page);
    }
    _page = page;
    _document = document;
  }

  void _watchShapes(PenpotPage? before, PenpotPage page) {
    for (final MapEntry(key: id, value: listener) in _listeners.entries) {
      final shape = listener.shape;
      if (listener.type != 'shapechange' || shape == null) continue;
      final now = page[shape];
      if (identical(before?[shape], now)) continue;
      _later(
        id,
        () => now == null
            ? PluginRef('shape', {
                'i': shape,
                'p': page.id,
                'f': page.fileId,
                't': 'rectangle',
              })
            : api.refTo(page, now),
      );
    }
  }

  /// Reports [type] to everyone waiting for it. [value] is missing if there is
  /// nothing to say.
  void emit(String type, [Object? Function()? value]) {
    for (final MapEntry(key: id, value: listener) in _listeners.entries) {
      if (listener.type == type) _later(id, value);
    }
  }

  void _later(int id, Object? Function()? value) {
    _waiting.remove(id)?.cancel();
    _waiting[id] = Timer(const Duration(milliseconds: 10), () {
      _waiting.remove(id);
      if (!_listeners.containsKey(id)) return;
      _send({
        't': 'event',
        'id': id,
        if (value != null) 'v': toWire(value(), (_) => 0),
      });
    });
  }

  @override
  void dispose() {
    close();
    unawaited(_toWindow.close());
    super.dispose();
  }
}
