import 'dart:async';
import 'dart:ui';

import '../../editor/components.dart';
import '../../editor/duplicate.dart';
import '../../editor/library_editor.dart';
import '../../editor/structure.dart';
import '../../editor/variants.dart';
import '../../format/json_utils.dart';
import '../../format/token_store.dart';
import '../../model/document.dart';
import '../../model/library.dart';
import '../../model/shape.dart';
import 'checks.dart';
import 'plugin_api.dart';
import 'wire.dart';

/// Libraries with colors, typographies, components and variants, after
/// `library.cljs` from Penpot.
class LibraryApi extends ApiPart {
  LibraryApi(super.api);

  String get _ownFile => api.openPage.fileId;

  static PluginRef libraryRef(String fileId) =>
      PluginRef('library', {'i': fileId, 'f': fileId});

  static PluginRef _ref(String kind, String fileId, String id) =>
      PluginRef(kind, {'i': id, 'f': fileId});

  static AssetKind? _kindOf(PluginRef ref) => switch (ref.kind) {
    'libraryColor' => AssetKind.colors,
    'libraryTypography' => AssetKind.typographies,
    'libraryComponent' => AssetKind.components,
    _ => null,
  };

  /// Entry for [ref]. Deleted components count too, they can still be restored.
  LibraryItem? itemOf(Object? ref, [String? kind]) {
    if (ref is! PluginRef || kind != null && ref.kind != kind) return null;
    final folder = _kindOf(ref)?.folder;
    final json = folder == null
        ? null
        : api.document.jsonOf('files/${ref.file}/$folder/${ref.id}.json');
    return json == null ? null : LibraryItem(json);
  }

  PluginRef? componentRef(String fileId, String id) =>
      libraryComponent(api.document, fileId, id) == null
      ? null
      : _ref('libraryComponent', fileId, id);

  /// Main component for [ref], as long as it exists.
  ({PenpotPage page, Shape shape})? mainOf(PluginRef ref) {
    final item = itemOf(ref);
    return item == null || item.json['deleted'] == true
        ? null
        : editor.mainOf(item);
  }

  // --- Reading ------------------------------------------------------------

  @override
  Object? read(PluginRef ref, String name) {
    switch (ref.kind) {
      case 'libraryContext':
        return switch (name) {
          'local' => libraryRef(_ownFile),
          'connected' => [
            for (final id in {
              _ownFile,
              for (final page in api.document.pages) page.fileId,
              for (final path in api.document.entries.keys)
                ?_file.firstMatch(path)?[1],
            })
              libraryRef(id),
          ],
          'tokensSource' => libraryRef(TokenStore(
            api.document,
            _ownFile,
          ).sourceId),
          _ => ApiPart.unknown(ref, name),
        };
      case 'library':
        return _readLibrary(ref, name);
      case 'variants':
        return switch (name) {
          'id' => ref.id,
          'libraryId' => ref.file,
          _ => [...?_setOf(ref)?.names],
        };
    }
    final item = itemOf(ref);
    if (name == 'id') return ref.id;
    if (name == 'libraryId' || name == 'fileId') return ref.file;
    if (item == null) return null;
    return switch (name) {
      'name' => item.name,
      'path' => item.path,
      'annotation' => item.json['annotation'],
      'variants' => _variantsOf(ref, item),
      'variantProps' =>
        item.json['variantId'] == null
            ? null
            : {
                for (final property in asJsonList(
                  item.json['variantProperties'],
                ))
                  '${property['name']}': property['value'],
              },
      'variantError' =>
        item.json['variantId'] == null
            ? null
            : mainOf(ref)?.shape.json['variantError'],
      'image' => imageRef(item.json[name]),
      _ => item.json[name],
    };
  }

  static final RegExp _file = RegExp(r'^files/([^/]+)\.json$');

  Object? _readLibrary(PluginRef ref, String name) {
    final library = editor.libraryOf(ref.file);
    List<PluginRef> all(String kind, Iterable<LibraryItem> items) => [
      for (final item in items) _ref(kind, ref.file, item.id),
    ];
    return switch (name) {
      'id' => ref.file,
      'name' => api.document.fileName(ref.file),
      'colors' => all('libraryColor', library.colors),
      'typographies' => all('libraryTypography', library.typographies),
      'components' => all('libraryComponent', [
        for (final entry in editor.variants.componentsIn(ref.file)) entry.item,
      ]),
      'deletedComponents' => all('libraryComponent', [
        for (final path in api.document.entries.keys)
          if (path.startsWith('files/${ref.file}/components/'))
            if (api.document.jsonOf(path) case final json?
                when json['deleted'] == true)
              LibraryItem(json),
      ]),
      'tokens' => PluginRef('tokenCatalog', {'f': ref.file}),
      _ => ApiPart.unknown(ref, name),
    };
  }

  // --- Writing ------------------------------------------------------------

  /// Checks whether the plugin may change this library.
  void _needWrite(String code, PluginRef ref) {
    api.needWrite(code, permission: 'library:write');
    if (ref.file != _ownFile) {
      throw NotValid(code, 'Can only modify the library of the current file');
    }
  }

  @override
  void write(PluginRef ref, String name, Object? value) {
    if (ref.kind == 'libraryContext' && name == 'tokensSource') {
      return _setTokensSource(value);
    }
    final kind = _kindOf(ref);
    final item = itemOf(ref);
    if (kind == null) return super.write(ref, name, value);
    if (item == null) throw NotValid(name, 'Element does not exist');
    void run(void Function() action) {
      _needWrite(name, ref);
      api.change(action);
    }

    switch (name) {
      case 'name':
        final text = needText(name, value);
        run(
          () => editor.assets.rename(
            kind,
            item,
            item.path.isEmpty ? text : '${item.path} / $text',
          ),
        );
      case 'path':
        final text = needText(name, value);
        run(() => editor.assets.moveTo(kind, [item], text));
      case 'annotation' when kind == AssetKind.components:
        if (item.json['deleted'] == true) {
          throw NotValid(name, 'Cannot edit a deleted component');
        }
        if (value != null && (value is! String || value.length > 300)) {
          throw NotValid(
            name,
            'Expected null or a string of at most 300 characters',
          );
        }
        run(() => editor.assets.patch(kind, item, {'annotation': value}));
      default:
        switch (kind) {
          case AssetKind.colors:
            final paint = _paint(name, value, item);
            run(() => editor.assets.updateColor(item, paint));
          case AssetKind.typographies:
            if (value is! String) throw NotValid(name, value);
            final attrs = api.texts.attrsFor(
              name,
              name,
              value,
              now: (key) => item.json[key],
            );
            run(() => editor.assets.updateTypography(item, attrs));
          case AssetKind.components:
            super.write(ref, name, value);
        }
    }
  }

  static Json _paint(String name, Object? value, LibraryItem item) {
    final opacity = item.json['opacity'] ?? 1;
    switch (name) {
      case 'color':
        if (value is! String || parseHexColor(value) == null) {
          throw NotValid(name, value);
        }
        return {'color': value.toLowerCase(), 'opacity': opacity};
      case 'opacity':
        return {
          for (final key in const ['color', 'gradient', 'image'])
            key: ?item.json[key],
          'opacity': plainNumber(needNumber(name, value, min: 0, max: 1)),
        };
      case 'gradient':
        return {'gradient': parseGradient(name, value), 'opacity': opacity};
      case 'image':
        return {'image': parseImage(name, value), 'opacity': opacity};
      default:
        throw NotValid(name, value);
    }
  }

  void _setTokensSource(Object? value) {
    const code = 'tokensSource';
    if (value is! PluginRef || value.kind != 'library') {
      throw NotValid(code, value);
    }
    api.needWrite(code, permission: 'library:write');
    final store = TokenStore(api.document, _ownFile);
    if (value.file == store.sourceId) return;
    if (value.file != _ownFile && !store.candidates.contains(value.file)) {
      throw const NotValid(code, 'Library must have its own tokens');
    }
    final reason = api.change(() => editor.tokens.takeFrom(value.file));
    if (reason != null) throw NotValid(code, reason);
  }

  // --- Methods ------------------------------------------------------------

  @override
  Object? call(PluginRef ref, String name, List<Object?> arguments) {
    Object? arg(int index) => arguments.elementAtOrNull(index);
    if (PluginApi.isDataCall(name)) return _data(ref, name, arguments);
    switch (ref.kind) {
      case 'libraryContext':
        return _callContext(ref, name, arg(0));
      case 'library':
        return _callLibrary(ref, name, arg(0));
      case 'variants':
        return _callVariants(ref, name, arg(0), arg(1));
      case 'libraryComponent':
        return _callComponent(ref, name, arg(0), arg(1));
    }
    final kind = _kindOf(ref)!;
    final item = itemOf(ref);
    if (item == null) {
      if (name == 'remove') return undefined;
      throw NotValid(name, 'Element does not exist');
    }
    switch (name) {
      case 'remove':
        _needWrite(name, ref);
        api.change(() => editor.assets.delete(kind, [item]));
      case 'asFill':
        return {
          ..._asPaint(item, 'fill'),
          'fillColorRefFile': ref.file,
          'fillColorRefId': ref.id,
        };
      case 'asStroke':
        return {
          ..._asPaint(item, 'stroke'),
          'strokeColorRefFile': ref.file,
          'strokeColorRefId': ref.id,
          'strokeStyle': 'solid',
          'strokeAlignment': 'inner',
        };
      case 'applyToText' || 'applyToTextRange':
        final target = arg(0);
        final wanted = name == 'applyToText' ? 'shape' : 'textRange';
        if (target is! PluginRef ||
            target.kind != wanted ||
            api.shapeOf(target)?.type != ShapeType.text) {
          throw NotValid('applyToText', target);
        }
        api.needWrite(name, on: target);
        api.texts.applyTypography(target, ref);
      case 'setFont':
        final font = arg(0);
        final variant = arg(1);
        final family = font is PluginRef && font.kind == 'font'
            ? editor.fonts[font.id]
            : null;
        if (family == null) throw NotValid(name, font);
        if (variant != null &&
            (variant is! PluginRef ||
                variant.kind != 'fontVariant' ||
                variant.data['o'] != family.id)) {
          throw NotValid(name, variant);
        }
        final cut = variant is PluginRef
            ? family.variants.firstWhere((v) => v.id == variant.id)
            : family.regular;
        _needWrite(name, ref);
        api.change(
          () => editor.assets.updateTypography(item, family.attrsFor(cut)),
        );
      default:
        ApiPart.unknown(ref, name);
    }
    return undefined;
  }

  static Json _asPaint(LibraryItem item, String prefix) => {
    '${prefix}Color': item.json['color'],
    '${prefix}Opacity': item.json['opacity'] ?? 1,
    '${prefix}ColorGradient': item.json['gradient'],
    '${prefix}Image': item.json['image'],
  };

  Object? _data(PluginRef ref, String name, List<Object?> arguments) {
    if (ref.kind == 'library') {
      return api.files.data(
        ref.file,
        name,
        arguments,
        permission: 'library:write',
      );
    }
    final item = itemOf(ref);
    return api.pluginData(
      name,
      arguments,
      source: item?.json,
      check: (code) => _needWrite(code, ref),
      store: (data) => api.change(
        () => editor.assets.patch(_kindOf(ref)!, item!, {'pluginData': data}),
      ),
    );
  }

  Object? _callContext(PluginRef ref, String name, Object? id) {
    switch (name) {
      case 'availableLibraries':
        return api.host.sharedLibraries().then(
          (all) => [
            for (final library in all)
              if (!api.document.entries.containsKey(
                'files/${library['id']}.json',
              ))
                library,
          ],
        );
      case 'connectLibrary':
        return _connect(id);
      default:
        ApiPart.unknown(ref, name);
    }
  }

  Future<Object?> _connect(Object? id) async {
    const code = 'connectLibrary';
    api.needWrite(code, permission: 'library:write');
    if (!isUuid(id)) throw NotValid(code, id);
    final shared = await api.host.sharedLibraries();
    if (id == _ownFile || !shared.any((library) => library['id'] == id)) {
      throw NotValid(code, '$id is not a published library');
    }
    await api.host.connectLibrary('$id');
    return libraryRef('$id');
  }

  Object? _callLibrary(PluginRef ref, String name, Object? shapes) {
    _needWrite(name, ref);
    switch (name) {
      case 'createColor':
        final item = api.change(
          () => editor.assets.addColor(const {
            'color': '#000000',
            'opacity': 1,
          }, name: 'Color'),
        );
        return _ref('libraryColor', ref.file, item.id);
      case 'createTypography':
        final item = api.change(
          () => editor.assets.addTypography(name: 'Typography', attrs: {}),
        );
        return _ref('libraryTypography', ref.file, item.id);
      case 'createComponent':
        const problem = 'Cannot create a component from the given shapes';
        final refs = api.needShapes(name, shapes, problem);
        if (refs.isEmpty || !refs.every(api.isOpen)) {
          throw NotValid(name, problem);
        }
        String? made;
        api.change(
          () => editor.withSelection([for (final ref in refs) ref.id], () {
            if (editor.createComponentFromSelection() == null) {
              made = editor.selection.singleOrNull;
            }
          }),
        );
        final main = api.openPage[made ?? ''];
        if (main == null) throw NotValid(name, problem);
        return componentRef(ref.file, '${main.json['componentId']}');
      default:
        ApiPart.unknown(ref, name);
    }
  }

  // --- Components ---------------------------------------------------------

  Object? _callComponent(
    PluginRef ref,
    String name,
    Object? first,
    Object? second,
  ) {
    final item = itemOf(ref);
    final deleted = item?.json['deleted'] == true;
    final main = mainOf(ref);
    void needOwn(String verb) {
      api.needWrite(name, permission: 'library:write');
      if (ref.file != _ownFile) {
        throw NotValid(name, "Can only $verb the current file's library");
      }
      if (item == null) throw NotValid(name, 'Component does not exist');
    }

    switch (name) {
      case 'isVariant':
        return item?.json['variantId'] != null;
      case 'mainInstance':
        return main == null ? null : api.refTo(main.page, main.shape);
      case 'instance':
        api.needWrite(name);
        if (main == null) throw NotValid(name, 'Component does not exist');
        return _instance(main);
      case 'remove':
        needOwn('remove components from');
        if (!deleted && main != null) _remove(main);
      case 'duplicate':
        needOwn('duplicate components in');
        if (deleted || main == null) {
          throw NotValid(name, 'Cannot duplicate a deleted component');
        }
        return _duplicate(ref, main);
      case 'restore':
        needOwn('restore components from');
        if (deleted) {
          api.change(
            () => editor.changeDocument(
              api.label,
              (document, _) =>
                  restoreComponent(document, ref.file, ref.id)?.document ??
                  document,
            ),
          );
        }
      case 'transformInVariant':
        needOwn('change components of');
        if (main == null || item!.json['variantId'] != null) return undefined;
        _onMain(name, main, editor.variants.create);
      case 'addVariant':
        needOwn('change components of');
        if (main == null || item!.json['variantId'] == null) return undefined;
        _onMain(name, main, editor.variants.add);
      case 'setVariantProperty':
        needOwn('change components of');
        final count = asJsonList(item!.json['variantProperties']).length;
        if (!isSafeInt(first, min: 0) || (first! as num) >= count) {
          throw NotValid('pos', first);
        }
        final value = second is String ? second.trim() : null;
        if (value == null || value.length > 60) {
          throw NotValid('value', second);
        }
        api.change(
          () => editor.changeDocument(api.label, (document, _) {
            final set = VariantSet.around(document, main!.page, main.shape);
            return set == null
                ? document
                : setVariantValue(
                    document,
                    set,
                    main.shape.id,
                    (first as num).toInt(),
                    value,
                  );
          }),
        );
      default:
        ApiPart.unknown(ref, name);
    }
    return undefined;
  }

  /// Runs something on the main component that needs its page to be open.
  void _onMain(
    String code,
    ({PenpotPage page, Shape shape}) main,
    void Function() action,
  ) {
    if (!identical(main.page, api.openPage)) {
      throw NotValid(
        code,
        'Cannot modify a page that is not currently active',
      );
    }
    api.change(() => editor.withSelection([main.shape.id], action));
  }

  PluginRef? _instance(({PenpotPage page, Shape shape}) main) {
    late String id;
    api.change(
      () => editor.replacePage(api.label, (page) {
        final copy = cloneShapes(
          page,
          source: main.page,
          originals: [main.shape],
          delta: -main.shape.bounds.topLeft,
          into: page.root,
        );
        id = copy.ids.single;
        return copy.page;
      }),
    );
    return api.refOf(id);
  }

  void _remove(({PenpotPage page, Shape shape}) main) {
    if (identical(main.page, api.openPage)) {
      return api.shapes.remove([main.shape.id]);
    }
    api.change(
      () => editor.replaceDocument(api.label, (document) {
        final doomed = {
          for (final shape in main.page.subtreeOf(main.shape.id)) shape.id,
        };
        doomed.addAll(emptiedGroups(main.page, {...doomed}));
        return withDeletedComponents(document, main.page, [
          for (final id in doomed)
            if (main.page[id]! case final shape when shape.isMainComponent)
              shape,
        ]).withPage(removeShapes(main.page, doomed));
      }),
    );
  }

  PluginRef? _duplicate(
    PluginRef ref,
    ({PenpotPage page, Shape shape}) main,
  ) {
    final copy = cloneShapes(
      main.page,
      source: main.page,
      originals: [main.shape],
      delta: Offset(main.shape.selrect.width + 50, 0),
      asMains: true,
    );
    final id = '${copy.page[copy.ids.single]!.json['componentId']}';
    api.change(() {
      if (identical(main.page, api.openPage)) {
        editor.replacePage(
          api.label,
          (_) => copy.page,
          components: copy.components,
        );
      } else {
        editor.replaceDocument(
          api.label,
          (document) => withClonedComponents(
            document.withPage(copy.page),
            copy.components,
          ),
        );
      }
    });
    return componentRef(ref.file, id);
  }

  // --- Variants -----------------------------------------------------------

  Object? _variantsOf(PluginRef ref, LibraryItem item) {
    final id = item.json['variantId'];
    return id == null
        ? null
        : PluginRef('variants', {
            'i': id,
            'f': ref.file,
            'p': item.json['mainInstancePage'],
          });
  }

  VariantSet? _setOf(PluginRef ref) {
    final page = api.pageOf(ref);
    return page == null ? null : VariantSet.of(api.document, page, ref.id);
  }

  Object? _callVariants(
    PluginRef ref,
    String name,
    Object? first,
    Object? second,
  ) {
    final set = _setOf(ref);
    void edit(
      PenpotDocument Function(PenpotDocument document, VariantSet set) edit,
    ) => api.change(
      () => editor.changeDocument(
        api.label,
        (document, _) =>
            edit(document, VariantSet.of(document, set!.page, ref.id)!),
      ),
    );
    int position() {
      if (!isSafeInt(first, min: 0) ||
          (first! as num) >= (set?.names.length ?? 0)) {
        throw NotValid('pos', first);
      }
      return (first as num).toInt();
    }

    switch (name) {
      case 'currentValues':
        return <String>{
          for (final variant in set?.variants ?? const <Variant>[])
            for (final property in variant.properties)
              if (property.name == first) property.value,
        };
      case 'variantComponents':
        return [
          for (final variant in set?.variants ?? const <Variant>[])
            ?componentRef(ref.file, '${variant.main.json['componentId']}'),
        ];
    }
    _needWrite(name, ref);
    if (set == null) throw NotValid(name, 'Variant does not exist');
    switch (name) {
      case 'addVariant':
        _onMain(name, (
          page: set.page,
          shape: set.container,
        ), editor.variants.add);
      case 'addProperty':
        edit((document, set) => addVariantProperty(document, set, fill: true));
      case 'removeProperty':
        final at = position();
        if (set.names.length < 2) {
          throw NotValid(name, 'A variant must keep at least one property');
        }
        edit((document, set) => removeVariantProperty(document, set, at));
      case 'renameProperty':
        final at = position();
        final title = second is String ? second.trim() : '';
        if (title.isEmpty || title.length > 60) throw NotValid('name', second);
        edit((document, set) => renameVariantProperty(document, set, at, title));
      default:
        ApiPart.unknown(ref, name);
    }
    return undefined;
  }

  /// Combines main components of the open page into a set.
  PluginRef? combine(String code, List<String> ids) {
    const problem =
        'One of the components is not on the same page or is already a variant';
    final page = api.openPage;
    final shapes = [for (final id in ids) page[id]];
    if (shapes.length < 2 ||
        shapes.any(
          (shape) =>
              shape == null ||
              !shape.isMainComponent ||
              shape.json['variantId'] != null ||
              page.ancestorsOf(shape.id).any((a) => a.isVariantContainer),
        )) {
      throw NotValid(code, problem);
    }
    late String set;
    api.change(
      () => editor.changeDocument(api.label, (document, page) {
        final result = combineAsVariants(document, page, ids);
        set = result.setId;
        return result.document;
      }),
    );
    return api.refOf(set);
  }
}
