import 'dart:async';
import 'dart:convert';
import 'dart:math' as math;
import 'dart:typed_data';
import 'dart:ui';

import '../../editor/arrange.dart';
import '../../editor/bools.dart';
import '../../editor/shape_colors.dart';
import '../../editor/shape_factory.dart';
import '../../editor/structure.dart';
import '../../editor/svg_import.dart';
import '../../editor/text_edit.dart';
import '../../format/json_utils.dart';
import '../../format/penpot_package.dart';
import '../../geometry/combine.dart';
import '../../model/document.dart';
import '../../model/path_data.dart';
import '../../model/shape.dart';
import '../../render/camera.dart';
import '../../render/image_store.dart';
import '../../spec/css.dart';
import '../../spec/html.dart';
import '../../spec/media_url.dart';
import '../../spec/svg_export.dart';
import '../../spec/web_fonts.dart';
import 'checks.dart';
import 'page_api.dart';
import 'plugin_api.dart';
import 'shape_api.dart';
import 'wire.dart';

/// The object `penpot` itself with viewport, history, storage and address,
/// after `api.cljs` from Penpot.
class ContextApi extends ApiPart {
  ContextApi(super.api);

  /// Version of the interface that is reproduced here.
  static const String version = '2.20.0';

  /// Permission that an access to `penpot` needs. The rest always works.
  static final Map<String, String> _permissions = {
    'root': 'content:read',
    'currentFile': 'content:read',
    'currentPage': 'content:read',
    'selection': 'content:read',
    'currentUser': 'user:read',
    'activeUsers': 'user:read',
    'library': 'library:read',
    'fonts': 'content:read',
    'location': 'content:read',
    'localStorage': 'allow:localstorage',
    'shapesColors': 'content:read',
    'generateMarkup': 'content:read',
    'generateStyle': 'content:read',
    'generateFontFaces': 'content:read',
    'openViewer': 'content:read',
    'openPage': 'content:read',
    'waitForLayoutUpdate': 'content:read',
    'waitForSave': 'content:read',
    'on': 'content:read',
    for (final name in _writing) name: 'content:write',
  };

  static const Set<String> _writing = {
    'replaceColor',
    'createBoard',
    'createRectangle',
    'createEllipse',
    'createText',
    'createPath',
    'createBoolean',
    'createShapeFromSvg',
    'createShapeFromSvgWithImages',
    'group',
    'ungroup',
    'uploadMediaUrl',
    'uploadMediaData',
    'createPage',
    'alignHorizontal',
    'alignVertical',
    'distributeHorizontal',
    'distributeVertical',
    'flatten',
    'createVariantFromComponents',
  };

  /// Throws an error if the plugin lacks the permission for [name].
  void needPermission(String name) {
    final permission = _permissions[name];
    if (permission != null && !api.may(permission)) {
      throw PluginError('Permission $permission is not granted');
    }
  }

  // --- Reading ------------------------------------------------------------

  @override
  Object? read(PluginRef ref, String name) {
    if (ref.kind == 'viewport') return _readViewport(name);
    if (ref.kind == 'location') return _location(name);
    needPermission(name);
    return switch (name) {
      'version' => version,
      'root' => api.refTo(api.openPage, api.openPage.root),
      'currentFile' => api.files.current,
      'currentPage' => PageApi.refTo(api.openPage),
      'currentUser' =>
        api.may('user:read') && api.host.user != null
            ? _person(api.host.user!)
            : null,
      'activeUsers' =>
        api.may('user:read')
            ? [for (final user in api.host.others) _person(user)]
            : const <Object>[],
      'theme' => api.host.theme,
      'selection' => [for (final id in editor.selection) ?api.refOf(id)],
      _ => ApiPart.unknown(ref, name),
    };
  }

  static Json _person(PluginUser user) => {
    'id': user.id,
    'name': user.name,
    'avatarUrl': user.avatar ?? '',
    'color': user.color,
    'sessionId': user.sessionId,
    if (user.pointer case final at?) 'position': ShapeApi.pointJson(at),
  };

  Object _location(String name) {
    final (:base, :team, :file) = api.host.location;
    final params = {
      'screen': 'workspace',
      'team-id': ?team,
      'file-id': file,
      'page-id': api.openPage.id,
    };
    return switch (name) {
      'baseUrl' => base,
      'params' => params,
      _ => '$base?${Uri(queryParameters: params).query}',
    };
  }

  // --- Viewport -----------------------------------------------------------

  Rect get _visible =>
      editor.camera.value.rectToWorld(Offset.zero & api.host.canvasSize);

  Object _readViewport(String name) => switch (name) {
    'center' => ShapeApi.pointJson(_visible.center),
    'zoom' => editor.camera.value.zoom,
    _ => ShapeApi.rectJson(_visible),
  };

  void _zoomTo(double zoom) {
    final camera = editor.camera.value;
    editor.camera.value = camera.zoomedAt(
      api.host.canvasSize.center(Offset.zero),
      zoom / camera.zoom,
    );
  }

  // --- Writing ------------------------------------------------------------

  @override
  void write(PluginRef ref, String name, Object? value) {
    switch (name) {
      case 'selection':
        needPermission(name);
        final shapes = api.needShapes(name, value);
        editor.select([
          for (final shape in shapes)
            if (api.isOpen(shape) && api.shapeOf(shape) != null)
              if (shape.id != kRootId) shape.id,
        ]);
      case 'center':
        final at = asJson(value);
        final x = needNumber('center-x', at?['x']);
        final y = needNumber('center-y', at?['y']);
        final camera = editor.camera.value;
        editor.camera.value = camera.panned(
          (_visible.center - Offset(x, y)) * camera.zoom,
        );
      case 'zoom':
        final zoom = needNumber(name, value);
        if (zoom <= 0) throw NotValid(name, value);
        _zoomTo(zoom);
      default:
        super.write(ref, name, value);
    }
  }

  // --- Methods ------------------------------------------------------------

  @override
  Object? call(PluginRef ref, String name, List<Object?> arguments) {
    Object? arg(int index) => arguments.elementAtOrNull(index);
    switch (ref.kind) {
      case 'viewport':
        return _callViewport(name, arg(0));
      case 'history':
        return _callHistory(name, arg(0));
      case 'storage':
        return _callStorage(name, arg(0), arg(1));
    }
    needPermission(name);
    return switch (name) {
      'shapesColors' => _colors(arg(0)),
      'replaceColor' => _replaceColor(arg(0), arg(1), arg(2)),
      'uploadMediaUrl' => _uploadUrl(arg(0), arg(1)),
      'uploadMediaData' => _uploadData(arg(0), arg(1)),
      'group' => _group(arg(0)),
      'ungroup' => _ungroup(arguments),
      'createRectangle' => _create(EditorTool.rect),
      'createBoard' => _create(EditorTool.board),
      'createEllipse' => _create(EditorTool.ellipse),
      'createPath' => _createPath(),
      'createText' => _createText(arg(0)),
      'createBoolean' => _createBoolean(arg(0), arg(1)),
      'createShapeFromSvg' => _createSvg(arg(0)),
      'createShapeFromSvgWithImages' => _createSvgWithImages(arg(0)),
      'generateMarkup' => _markup(arg(0), asJson(arg(1))),
      'generateStyle' => _style(arg(0), asJson(arg(1))),
      'generateFontFaces' => _fontFaces(arg(0)),
      'openViewer' => _done(api.host.openViewer),
      'createPage' => _createPage(),
      'openPage' => openPage(arg(0)),
      'alignHorizontal' => _align(name, arg(0), arg(1), const {
        'left': AlignEdge.left,
        'center': AlignEdge.center,
        'right': AlignEdge.right,
      }),
      'alignVertical' => _align(name, arg(0), arg(1), const {
        'top': AlignEdge.top,
        'center': AlignEdge.middle,
        'bottom': AlignEdge.bottom,
      }),
      'distributeHorizontal' => _distribute(name, arg(0), horizontal: true),
      'distributeVertical' => _distribute(name, arg(0), horizontal: false),
      'flatten' => _flatten(arg(0)),
      'createVariantFromComponents' => _variants(arg(0)),
      'waitForLayoutUpdate' => waitForLayout(arg(0)),
      'waitForSave' => _waitForSave(arg(0)),
      'closePlugin' => _done(api.self.close),
      _ => ApiPart.unknown(ref, name),
    };
  }

  static Object _done(void Function() action) {
    action();
    return undefined;
  }

  Object _callViewport(String name, Object? shapes) {
    final size = api.host.canvasSize;
    switch (name) {
      case 'zoomReset':
        _zoomTo(1);
      case 'zoomToFitAll':
        final bounds = editor.contentBounds;
        if (!bounds.isEmpty) editor.camera.value = Camera.fit(bounds, size);
      default:
        final refs = api.needShapes(
          name,
          shapes,
          'Argument should be valid shapes',
        );
        final boxes = [
          for (final ref in refs)
            if (api.isOpen(ref))
              if (api.shapeOf(ref) case final shape?) shape.bounds,
        ];
        if (boxes.isEmpty) break;
        final box = boxes.reduce((a, b) => a.expandToInclude(b));
        if (!box.isEmpty) editor.camera.value = Camera.fit(box, size);
    }
    return undefined;
  }

  // --- History ------------------------------------------------------------

  final Set<String> _blocks = {};

  Object _callHistory(String name, Object? block) {
    api.needWrite('resize');
    if (name == 'undoBlockBegin') {
      final id = newId();
      _blocks.add(id);
      editor.beginBlock(api.label);
      return id;
    }
    if (block == null || block == '') throw NotValid(name, block);
    if (_blocks.remove(block)) editor.endBlock();
    return undefined;
  }

  /// Closes blocks that the plugin has left open.
  void dispose() {
    for (final _ in _blocks) {
      editor.endBlock();
    }
    _blocks.clear();
  }

  // --- Storage ------------------------------------------------------------

  Object? _callStorage(String name, Object? key, Object? value) {
    if (!api.may('allow:localstorage')) {
      throw NotValid(
        name,
        "Plugin doesn't have 'allow:localstorage' permission",
      );
    }
    final now = api.self.storage;
    if (name == 'getKeys') return [...now.keys];
    if (key is! String) throw NotValid(name, 'The key must be a string');
    switch (name) {
      case 'getItem':
        return now[key];
      case 'setItem':
        api.self.storeAll({
          ...now,
          key: value is String ? value : describeValue(value),
        });
      default:
        api.self.storeAll({...now}..remove(key));
    }
    return undefined;
  }

  // --- Colors -------------------------------------------------------------

  List<Shape> _on(List<PluginRef> refs) => [
    for (final ref in refs)
      if (api.isOpen(ref)) ?api.shapeOf(ref),
  ];

  Object _colors(Object? value) {
    final shapes = _on(api.needShapes('shapesColors-shapes', value));
    final page = api.openPage;
    return [
      for (final color in colorsIn(page, shapes))
        {
          ...?showColor(_colorOf(color.paint)),
          'shapesInfo': [
            for (final MapEntry(key: id, value: indexes)
                in color.places.entries)
              for (final index in indexes) _placeOf(page[id]!, index),
          ],
        },
    ];
  }

  /// The form of a fill becomes that of a color.
  static Json _colorOf(Json paint) => {
    'color': paint['fillColor'],
    'opacity': paint['fillOpacity'],
    'gradient': paint['fillColorGradient'],
    'refId': paint['fillColorRefId'],
    'refFile': paint['fillColorRefFile'],
  };

  /// What the [index]th color of [shape] is attached to.
  static Json _placeOf(Shape shape, int index) {
    var rest = index;
    for (final (property, count) in [
      ('fill', shape.rawFills.length),
      ('stroke', shape.rawStrokes.length),
      ('shadow', shape.rawShadows.length),
    ]) {
      if (rest < count) {
        return {'property': property, 'index': rest, 'shapeId': shape.id};
      }
      rest -= count;
    }
    return {'property': 'content', 'index': rest, 'shapeId': shape.id};
  }

  Object? _replaceColor(Object? shapes, Object? from, Object? to) {
    final refs = api.needShapes('replaceColor-shapes', shapes);
    final old = parseColor('replaceColor-oldColor', from);
    final next = parseColor('replaceColor-newColor', to);
    api.needWrite('replaceColor');
    final page = api.openPage;
    final places = <String, Set<int>>{};
    for (final color in colorsIn(page, _on(refs))) {
      final now = _colorOf(color.paint);
      final same =
          '${now['color']}'.toLowerCase() == '${old['color']}' &&
          doubleOr(now['opacity'], 1) == doubleOr(old['opacity'], 1) &&
          sameJson(now['gradient'], old['gradient']) &&
          (old['refId'] == null || now['refId'] == old['refId']);
      if (!same) continue;
      for (final MapEntry(:key, :value) in color.places.entries) {
        places.putIfAbsent(key, () => {}).addAll(value);
      }
    }
    api.change(
      () => editor.apply(
        api.label,
        recolored(
          page,
          places,
          (paint) => {
            for (final MapEntry(:key, :value) in paint.entries)
              if (!_paintKeys.contains(key)) key: value,
            'fillColor': ?next['color'],
            'fillOpacity': next['opacity'] ?? 1,
            'fillColorGradient': ?next['gradient'],
            'fillColorRefId': ?next['refId'],
            'fillColorRefFile': ?next['refFile'],
          },
        ),
      ),
    );
    return undefined;
  }

  static const Set<String> _paintKeys = {
    'fillColor',
    'fillOpacity',
    'fillColorGradient',
    'fillColorRefId',
    'fillColorRefFile',
    'fillImage',
  };

  // --- Images -------------------------------------------------------------

  Future<Object?> _uploadUrl(Object? name, Object? url) async {
    final title = needText('uploadMedia-name', name);
    final address = needText('uploadMedia-url', url);
    api.needWrite('uploadMediaUrl');
    return _addImage(title, await api.host.download(address));
  }

  Future<Object?> _uploadData(Object? name, Object? data) async {
    api.needWrite('uploadMediaData');
    final values = switch (data) {
      final Uint8List bytes => bytes,
      final List<Object?> list => list,
      final Map<Object?, Object?> map => [...map.values],
      _ => const <Object?>[],
    };
    return _addImage('$name', [
      for (final value in values)
        if (value is num) value.toInt() & 0xFF,
    ]);
  }

  Future<Object?> _addImage(String name, List<int> bytes) async {
    final image = bytes.isEmpty
        ? null
        : await readImage(name, Uint8List.fromList(bytes));
    if (image == null) {
      throw const PluginError('[PENPOT PLUGIN] The image cannot be read');
    }
    api.needOpenFile();
    return imageRef({...editor.addImage(image), 'name': name});
  }

  // --- Creating -----------------------------------------------------------

  PluginRef? _insert(Shape? Function(String id, Shape root) build) {
    api.needWrite('create');
    final id = newId();
    api.change(() {
      final shape = build(id, api.openPage.root);
      if (shape != null) editor.insert(api.label, shape, kRootId);
    });
    return api.refOf(id);
  }

  PluginRef? _create(EditorTool tool) => _insert(
    (id, root) => createShape(
      id: id,
      tool: tool,
      rect: const Rect.fromLTWH(0, 0, 100, 100),
      parent: root,
    ),
  );

  PluginRef? _createPath() => _insert(
    (id, root) => shapeFromPath(
      id: id,
      path: PathData(const [
        PathSegment.move(0, 0),
        PathSegment.line(100, 100),
      ], asString: true),
      parent: root,
    ),
  );

  PluginRef? _createText(Object? value) {
    final text = needText('createText', value);
    if (text.isEmpty) return null;
    return _insert((id, root) {
      final shape = createShape(
        id: id,
        tool: EditorTool.text,
        rect: const Rect.fromLTWH(0, 0, 1, 17),
        parent: root,
        autoWidth: true,
      );
      final clean = text.replaceAll('\r\n', '\n').replaceAll('\r', '\n');
      return fitText(
        shape.patched({
          'name': layerNameOf(clean),
          'content': editContent(emptyTextContent, clean),
        }),
      );
    });
  }

  Object? _createBoolean(Object? type, Object? shapes) {
    final kind = BoolKind.values
        .where((kind) => kind.name == type)
        .firstOrNull;
    if (kind == null) throw NotValid('createBoolean-boolType', type);
    final refs = api.needShapes('createBoolean-shapes', shapes);
    if (refs.isEmpty) throw NotValid('createBoolean-shapes', shapes);
    for (final ref in refs) {
      api.needWrite('createBoolean', on: ref);
    }
    final ids = {for (final ref in refs) ref.id};
    final page = api.openPage;
    for (final id in ids) {
      final shape = page[id];
      final reason = shape == null
          ? 'Shape not found'
          : outlineBlocker(page, shape);
      if (reason != null) throw NotValid('createBoolean-shapes', reason);
    }
    final id = newId();
    api.updatePage(page, (page) => combineShapes(page, ids, kind, boolId: id));
    return api.refOf(id);
  }

  PluginRef _insertSvg(SvgFile file) {
    late String id;
    api.change(
      () => editor.withSelection(const [], () {
        // As in Penpot, the top left corner is at the origin of the page.
        editor.insertSvg(file, file.size.center(Offset.zero), into: kRootId);
        id = editor.selection.single;
      }),
    );
    return api.refOf(id)!;
  }

  Object _createSvg(Object? text) {
    const code = 'createShapeFromSvg';
    api.needWrite(code);
    if (text is! String) throw NotValid(code, text);
    try {
      return _insertSvg(SvgFile.plain(text, name: 'svg'));
    } on PenpotFormatException {
      throw NotValid(code, text);
    }
  }

  Future<Object?> _createSvgWithImages(Object? text) async {
    api.needWrite('createShapeFromSvg');
    if (text is! String) throw const PluginError('Svg not valid');
    try {
      final file = await SvgFile.read(
        text,
        name: 'svg',
        decode: readImage,
        load: (address) async {
          try {
            return Uint8List.fromList(await api.host.download('$address'));
          } on Exception {
            return null;
          }
        },
      );
      api.needOpenFile();
      return _insertSvg(file);
    } on PenpotFormatException {
      throw const PluginError('Svg not valid');
    }
  }

  // --- Ordering -----------------------------------------------------------

  void _needOutsideCopies(String code, List<PluginRef> refs) {
    for (final ref in refs) {
      api.needWrite(code, on: ref);
      if (ShapeApi.isInsideCopy(api.openPage, api.needShape(ref))) {
        throw NotValid(code, 'Cannot change the structure of a component copy');
      }
    }
  }

  Object? _group(Object? value) {
    final refs = api.needShapes('group-shapes', value);
    if (refs.isEmpty) return null;
    _needOutsideCopies('group', refs);
    final id = newId();
    api.updatePage(
      api.openPage,
      (page) =>
          groupShapes(page, {for (final ref in refs) ref.id}, groupId: id),
    );
    return api.refOf(id);
  }

  Object _ungroup(List<Object?> groups) {
    final refs = [
      for (final group in groups)
        ...api.needShapes('ungroup', [
          if (group is List) ...group else group,
        ], group),
    ];
    if (refs.isEmpty) throw const NotValid('ungroup');
    if (refs.any((ref) => ref.id == kRootId)) {
      throw const NotValid(
        'ungroup',
        'Cannot ungroup the root shape of a page',
      );
    }
    _needOutsideCopies('ungroup', refs);
    api.updatePage(api.openPage, (page) {
      var next = page;
      for (final ref in refs) {
        final shape = next[ref.id];
        if (shape == null || dissolveBlocker(next, shape) != null) continue;
        next = dissolveShape(next, ref.id);
      }
      return next;
    });
    return undefined;
  }

  Object _align(
    String name,
    Object? shapes,
    Object? direction,
    Map<String, AlignEdge> edges,
  ) {
    final edge = edges[direction];
    if (edge == null) {
      throw NotValid('$name-direction', 'Direction not valid');
    }
    final refs = api.needShapes('$name-shapes', shapes, 'Not valid shapes');
    api.needWrite(name);
    final page = api.openPage;
    final all = _on(refs);
    if (all.isNotEmpty) _moveEach(alignedBy(page, all, edge));
    return undefined;
  }

  Object _distribute(
    String name,
    Object? shapes, {
    required bool horizontal,
  }) {
    final refs = api.needShapes('$name-shapes', shapes, 'Not valid shapes');
    api.needWrite(name);
    final all = _on(refs);
    if (all.length > 2) _moveEach(distributedBy(all, horizontal: horizontal));
    return undefined;
  }

  void _moveEach(Map<String, Offset> ways) => api.change(() {
    for (final MapEntry(key: id, value: way) in ways.entries) {
      final page = api.openPage;
      editor.apply(api.label, moveShapes(page, [page[id]!], (_) => way));
    }
  });

  Object _flatten(Object? shapes) {
    final refs = api.needShapes('flatten-shapes', shapes, 'Not valid shapes');
    api.needWrite('flatten');
    api.updatePage(api.openPage, (page) {
      var next = page;
      for (final ref in refs) {
        next = flattenShape(next, ref.id) ?? next;
      }
      return next;
    });
    return [for (final ref in refs) ?api.refOf(ref.id)];
  }

  Object? _variants(Object? value) {
    const code = 'shapes';
    if (value is! List ||
        value.isEmpty ||
        value.any(
          (item) =>
              item is! PluginRef ||
              !item.isShape ||
              !(api.shapeOf(item)?.isMainComponent ?? false),
        )) {
      throw NotValid(code, value);
    }
    final refs = value.cast<PluginRef>();
    api.needWrite(code);
    if (!refs.every(api.isOpen)) {
      throw const NotValid(
        code,
        'One of the components is not on the same page or is already a variant',
      );
    }
    return api.libraries.combine(code, {for (final ref in refs) ref.id}.toList());
  }

  // --- Output -------------------------------------------------------------

  /// Selected layers per page, without those inside another one.
  Map<PenpotPage, List<Shape>> _roots(String code, Object? value) {
    final refs = api.needShapes(code, value);
    final result = <PenpotPage, List<Shape>>{};
    final ids = {for (final ref in refs) ref.id};
    for (final ref in refs) {
      final page = api.pageOf(ref);
      final shape = page?[ref.id];
      if (page == null || shape == null) continue;
      if (page.ancestorsOf(ref.id).any((a) => ids.contains(a.id))) continue;
      result.putIfAbsent(page, () => []).add(shape);
    }
    return result;
  }

  Object _markup(Object? shapes, Json? options) {
    final type = options?['type'] ?? 'html';
    final roots = _roots('generateMarkup-shapes', shapes);
    if (type != 'html' && type != 'svg') {
      throw NotValid('generateMarkup-type', type);
    }
    String? image(String id) => mediaUrl(api.document, id, embed: true);
    return [
      for (final MapEntry(key: page, value: list) in roots.entries)
        type == 'svg'
            ? SvgExport(page, imageUrl: image).write(list)
            : htmlOf(page, list, imageUrl: (id) => image(id) ?? ''),
    ].join('\n');
  }

  Object _style(Object? shapes, Json? options) {
    final type = options?['type'] ?? 'css';
    final children = options?['includeChildren'] ?? true;
    final prelude = options?['withPrelude'] ?? false;
    final roots = _roots('generateStyle-shapes', shapes);
    if (type != 'css') throw NotValid('generateStyle-type', type);
    if (prelude is! bool) throw NotValid('generateStyle-withPrelude', prelude);
    if (children is! bool) {
      throw NotValid('generateStyle-includeChildren', children);
    }
    return [
      for (final MapEntry(key: page, value: list) in roots.entries)
        CssWriter.sheet(
          page,
          list,
          imageUrl: (id) => mediaUrl(api.document, id, embed: false) ?? '',
          nested: children,
          prelude: prelude,
        ),
    ].join('\n\n');
  }

  Future<Object?> _fontFaces(Object? value) async {
    final refs = api.needShapes('generateFontFaces', value);
    final page = api.openPage;
    final url = googleFontsUrl(visibleIn(page, _on(refs)));
    return url == null ? '' : utf8.decode(await api.host.download(url));
  }

  // --- Pages --------------------------------------------------------------

  Object _createPage() {
    api.needWrite('createPage');
    late PluginRef made;
    api.change(() {
      final before = editor.pageIndex;
      editor.addPage();
      made = PageApi.refTo(api.openPage);
      editor.selectPage(before);
    });
    return made;
  }

  Future<Object?> openPage(Object? target) {
    final id = target is PluginRef && target.kind == 'page'
        ? target.id
        : isUuid(target)
        ? '$target'
        : throw const NotValid(
            'openPage',
            'Expected a Page object or a page UUID string',
          );
    final index = api.document.pages.indexWhere(
      (page) => page.id == id && page.fileId == api.openPage.fileId,
    );
    if (index < 0) throw const NotValid('openPage', 'Page not found');
    editor.selectPage(index);
    return Future.value(undefined);
  }

  // --- Waiting ------------------------------------------------------------

  static Duration _timeout(String code, Object? value, int usual) {
    if (value == null) return Duration(milliseconds: usual);
    if (!isSafeNumber(value) || (value as num) <= 0) {
      throw NotValid(code, value);
    }
    return Duration(milliseconds: math.max(1, value.round()));
  }

  /// Layouts are arranged at once here, so there is nothing to wait for.
  Future<Object?> waitForLayout(Object? timeout) async {
    _timeout('waitForLayoutUpdate', timeout, 30000);
    return undefined;
  }

  Future<Object?> _waitForSave(Object? timeout) async {
    await api.host.waitForSave(_timeout('waitForSave', timeout, 60000));
    return undefined;
  }

  // --- Helpers ------------------------------------------------------------

  /// Center of several layers, `utils.geometry.center`.
  Object? centerOf(Object? value) {
    final shapes = [
      for (final ref in api.needShapes('center', value)) ?api.shapeOf(ref),
    ];
    return shapes.isEmpty
        ? null
        : ShapeApi.pointJson(
            Shape.boundsOf([
              for (final shape in shapes) ...shape.points,
            ]).center,
          );
  }
}
