import 'dart:async';
import 'dart:convert';
import 'dart:ui';

import '../../editor/editor_controller.dart';
import '../../format/json_utils.dart';
import '../../model/document.dart';
import '../../model/shape.dart';
import '../../online/comments.dart';
import '../../online/remote_file.dart';
import '../../online/versions.dart';
import 'context_api.dart';
import 'file_api.dart';
import 'layout_api.dart';
import 'library_api.dart';
import 'page_api.dart';
import 'shape_api.dart';
import 'text_api.dart';
import 'token_api.dart';
import 'wire.dart';

/// What the interface needs from the app besides the document.
abstract interface class PluginHost {
  /// Comes before every start, to fetch what the document is still missing.
  Future<void> prepare();

  /// Appearance of the interface, `dark` or `light`.
  String get theme;

  /// Size of the canvas on the screen.
  Size get canvasSize;

  /// The open file on the server, `null` if it is not there.
  RemoteDocument? get remote;

  /// Creates a comment at the position [at] of the open page.
  Future<CommentThread> addComment(Offset at, String content);
  Future<void> refreshComments();

  /// Who is logged in, `null` without a server.
  PluginUser? get user;

  /// Who else has the file open.
  List<PluginUser> get others;

  /// Address of the server with a slash at the end, and that of the open file.
  ({String base, String? team, String file}) get location;

  /// Loads an image from [url].
  Future<List<int>> download(String url);

  /// Image [bytes] of a file in the package, for `ImageData.data`.
  Future<List<int>> export(PenpotPage page, Shape shape, Json spec);

  /// Saves the file and reports whether it worked.
  Future<bool> save();

  /// Waits until everything is saved, at most [limit].
  Future<void> waitForSave(Duration limit);

  /// Who [id] is, as an object for the plugin.
  Json? person(String? id);

  Future<void> restore(FileVersion version);

  /// Shared libraries of the team.
  Future<List<Json>> sharedLibraries();
  Future<void> connectLibrary(String id);

  void openViewer();
}

/// The plugin that the interface is there for.
abstract interface class PluginSelf {
  /// Small values that it keeps between two calls.
  Map<String, String> get storage;
  void storeAll(Map<String, String> values);

  /// Writes something to its console.
  void report(String message);
  void close();
}

typedef PluginUser = ({
  String id,
  String name,
  String? avatar,
  String color,
  String sessionId,
  Offset? pointer,
  Set<String> selection,
});

/// The side of the app that a plugin talks to. The name `get`, `set` or `call`
/// says what it wants, the parts below know how it is done.
class PluginApi {
  PluginApi({
    required this.editor,
    required this.host,
    required this.self,
    required this.id,
    required this.name,
    required this.permissions,
    required this.settle,
  });

  final EditorController editor;
  final PluginHost host;
  final PluginSelf self;

  /// Identifier of the plugin, its data is under it in the file.
  final String id;
  final String name;
  final Set<String> permissions;

  /// Reports the result of a promise to the plugin.
  final void Function(Json message) settle;

  bool naturalChildOrdering = false;
  bool throwValidationErrors = false;

  late final ShapeApi shapes = ShapeApi(this);
  late final TextApi texts = TextApi(this);
  late final LayoutApi layouts = LayoutApi(this);
  late final PageApi pages = PageApi(this);
  late final FileApi files = FileApi(this);
  late final LibraryApi libraries = LibraryApi(this);
  late final TokenApi tokens = TokenApi(this);
  late final ContextApi context = ContextApi(this);

  late final Map<String, ApiPart> _parts = {
    'context': context,
    'viewport': context,
    'history': context,
    'storage': context,
    'location': context,
    'shape': shapes,
    'interaction': shapes,
    'textRange': texts,
    'font': texts,
    'fontVariant': texts,
    'fontsContext': texts,
    'flex': layouts,
    'grid': layouts,
    'track': layouts,
    'layoutChild': layouts,
    'layoutCell': layouts,
    'page': pages,
    'flow': pages,
    'rulerGuide': pages,
    'commentThread': pages,
    'comment': pages,
    'file': files,
    'fileVersion': files,
    'image': files,
    'library': libraries,
    'libraryContext': libraries,
    'libraryColor': libraries,
    'libraryTypography': libraries,
    'libraryComponent': libraries,
    'variants': libraries,
    'tokenCatalog': tokens,
    'tokenSet': tokens,
    'tokenTheme': tokens,
    'token': tokens,
  };

  // --- Calls --------------------------------------------------------------

  int _lastPromise = 0;

  /// Answers a call. The answer is JSON with `v` for the result, `e` for an
  /// error or `code` for a rejected value.
  String answer(String name, List<Object?> arguments) {
    try {
      final value = _run(name, arguments);
      return identical(value, undefined)
          ? '{}'
          : jsonEncode({'v': toWire(value, _promise)});
    } on Object catch (error) {
      return jsonEncode(_failure(error));
    }
  }

  Object? _run(String name, List<Object?> arguments) {
    final ref = fromWire({r'$': arguments[0]})! as PluginRef;
    final part = _parts[ref.kind]!;
    final member = '${arguments[1]}';
    switch (name) {
      case 'get':
        return part.read(ref, member);
      case 'set':
        part.write(ref, member, fromWire(arguments[2]));
        return undefined;
      default:
        return part.call(ref, member, [
          for (final item in arguments[2]! as List<Object?>) fromWire(item),
        ]);
    }
  }

  /// Gives [future] a number, the plugin turns it into a promise.
  Json promise(Future<Object?> future) => {r'$p': _promise(future)};

  static Json _failure(Object error) => switch (error) {
    NotValid(:final code, :final value) => {
      'code': code,
      if (value != null) 'e': describeValue(value),
      'v': null,
    },
    PluginError(:final message) => {'e': message},
    _ => {'e': '[PENPOT PLUGIN] $error'},
  };

  int _promise(Future<Object?> future) {
    final number = ++_lastPromise;
    unawaited(
      future.then(
        (value) => settle({
          't': 'settle',
          'id': number,
          'v': identical(value, undefined)
              ? const {r'$u': 1}
              : toWire(value, _promise),
        }),
        onError: (Object error) =>
            settle({'t': 'settle', 'id': number, ..._failure(error)}),
      ),
    );
    return number;
  }

  // --- Document -----------------------------------------------------------

  PenpotDocument get document =>
      editor.document ?? (throw const PluginError('No file is open'));

  PenpotPage get openPage => editor.page!;

  bool isOpen(PluginRef ref) =>
      ref.page == openPage.id && ref.file == openPage.fileId;

  PenpotPage? pageOf(PluginRef ref) {
    for (final page in document.pages) {
      if (page.id == ref.page && page.fileId == ref.file) return page;
    }
    return null;
  }

  Shape? shapeOf(PluginRef ref) => pageOf(ref)?[ref.id];

  /// Like [shapeOf], for everything that changes something. The plugin should
  /// notice that nothing happens because the layer is gone.
  Shape needShape(PluginRef ref) =>
      shapeOf(ref) ??
      (throw PluginError('[PENPOT PLUGIN] Shape not found: ${ref.id}'));

  PluginRef refTo(PenpotPage page, Shape shape) => PluginRef.shape(
    file: page.fileId,
    page: page.id,
    id: shape.id,
    type: switch (shape.type) {
      ShapeType.frame => 'board',
      ShapeType.group => 'group',
      ShapeType.boolean => 'boolean',
      ShapeType.rect => 'rectangle',
      ShapeType.path => 'path',
      ShapeType.text => 'text',
      ShapeType.circle => 'ellipse',
      ShapeType.svgRaw => 'svg-raw',
      ShapeType.image => 'image',
    },
  );

  /// Layer [id] of the open page.
  PluginRef? refOf(String? id, [PenpotPage? page]) {
    final on = page ?? openPage;
    return switch (on[id ?? '']) {
      final shape? => refTo(on, shape),
      null => null,
    };
  }

  /// The layers from [value], a list from the plugin.
  List<PluginRef> needShapes(String code, Object? value, [Object? message]) {
    if (value is! List ||
        value.any((item) => item is! PluginRef || !item.isShape)) {
      throw NotValid(code, message ?? value);
    }
    return value.cast<PluginRef>();
  }

  // --- Changing -----------------------------------------------------------

  bool may(String permission) => permissions.contains(permission);

  /// Checks whether the plugin may change something. [on] is a layer whose page
  /// has to be open for it.
  void needWrite(
    String code, {
    String permission = 'content:write',
    PluginRef? on,
  }) {
    needOpenFile();
    if (!may(permission)) {
      throw NotValid(code, "Plugin doesn't have '$permission' permission");
    }
    if (on != null && !isOpen(on)) {
      throw NotValid(
        code,
        'Cannot modify a page that is not currently active',
      );
    }
  }

  void needOpenFile() {
    if (!editor.mayEdit) {
      throw const PluginError(
        '[PENPOT PLUGIN] The workspace is in read-only mode',
      );
    }
  }

  String get label => 'Plugin: $name';

  T change<T>(T Function() action) => editor.batch(label, action);

  /// Changes a layer, even on a page that is not open right now.
  void update(PluginRef ref, Shape Function(Shape shape) edit) {
    final page = pageOf(ref)!;
    final next = edit(needShape(ref));
    updatePage(page, (page) => page.withShapes({next.id: next}));
  }

  void updatePage(PenpotPage page, PenpotPage Function(PenpotPage page) edit) {
    change(() {
      if (page.id == openPage.id && page.fileId == openPage.fileId) {
        editor.replacePage(label, edit);
      } else {
        editor.replaceDocument(
          label,
          (document) => document.withPage(edit(document.latest(page))),
        );
      }
    });
  }

  // --- Plugin data --------------------------------------------------------

  static const Set<String> _dataCalls = {
    'getPluginData',
    'setPluginData',
    'getPluginDataKeys',
    'getSharedPluginData',
    'setSharedPluginData',
    'getSharedPluginDataKeys',
  };

  static bool isDataCall(String name) => _dataCalls.contains(name);

  /// Reads and writes values that plugins store on [source]. [store] gets the
  /// new content of `pluginData`, [check] checks before writing.
  Object? pluginData(
    String name,
    List<Object?> arguments, {
    required Json? source,
    required void Function(String code) check,
    required void Function(Json data) store,
  }) {
    final shared = name.contains('Shared');
    final all = asJson(source?['pluginData']) ?? const {};
    if (shared && arguments.firstOrNull is! String) {
      throw NotValid('$name-namespace', arguments.firstOrNull);
    }
    final space = shared ? 'shared/${arguments.first}' : 'plugin/$id';
    final own = asJson(all[space]) ?? const {};
    final rest = arguments.skip(shared ? 1 : 0).toList();
    if (name.endsWith('Keys')) return [...own.keys];
    final key = rest.firstOrNull;
    if (key is! String) throw NotValid('$name-key', key);
    if (name.startsWith('get')) return own[key];
    final value = rest.elementAtOrNull(1);
    if (value != null && value is! String) throw NotValid('$name-value', value);
    check(name);
    final next = {...own, key: ?value};
    if (value == null) next.remove(key);
    store({...all, space: next}..removeWhere((_, value) => value == null));
    return undefined;
  }
}

/// A part of the interface, responsible for a few kinds of objects.
abstract class ApiPart {
  ApiPart(this.api);

  final PluginApi api;
  EditorController get editor => api.editor;

  Object? read(PluginRef ref, String name);

  void write(PluginRef ref, String name, Object? value) =>
      throw PluginError('Cannot set property $name');

  Object? call(PluginRef ref, String name, List<Object?> arguments);

  static Never unknown(PluginRef ref, String name) =>
      throw PluginError('${ref.kind}.$name is not supported');
}
