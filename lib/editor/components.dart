import 'dart:convert';
import 'dart:typed_data';

import '../format/json_utils.dart';
import '../l10n/l10n.dart';
import '../model/document.dart';
import '../model/shape.dart';
import '../model/shape_map.dart';
import 'bools.dart';
import 'layout_edit.dart';
import 'reflow.dart';
import 'shape_factory.dart';
import 'structure.dart';
import 'sync.dart';
import 'variants.dart';

/// Create, rename and delete components, and detach copies from them.
///
/// A component has two parts: the main component on a page and its library
/// entry under `files/<id>/components/`.

/// Attributes that tie a shape to a component.
const List<String> componentLinkKeys = [
  'componentId',
  'componentFile',
  'componentRoot',
  'mainInstance',
  'remoteSynced',
  'shapeRef',
  'touched',
];

/// Why [shape] cannot become a component, otherwise `null`.
String? componentBlocker(PenpotPage page, Shape shape) {
  if (shape.blocked) return tr('locked');
  if (page
      .subtreeOf(shape.id)
      .any((s) => s.isMainComponent || s.isVariantContainer)) {
    return tr('contains a main component');
  }
  for (final above in page.ancestorsOf(shape.id)) {
    if (above.isCopy) return tr('part of a component copy');
    if (above.isMainComponent) return tr('already inside a component');
    if (above.isVariantContainer) {
      return tr('belongs to a component with variants');
    }
    if (above.type == ShapeType.boolean) return tr('part of a boolean shape');
  }
  return null;
}

/// Splits “Folder / Name”. The name of the main component always has to match
/// folder and name in the library, otherwise Penpot considers the file broken.
({String path, String name}) splitComponentName(String text) {
  final parts = [
    for (final part in text.split('/'))
      if (part.trim().isNotEmpty) part.trim(),
  ];
  if (parts.isEmpty) return (path: '', name: tr('Component'));
  return (path: parts.take(parts.length - 1).join(' / '), name: parts.last);
}

String joinComponentName(({String path, String name}) name) =>
    name.path.isEmpty ? name.name : '${name.path} / ${name.name}';

/// Turns [ids] on [page] into a component. A single board becomes the main
/// component directly, everything else goes into a new one first. `mainId` is
/// the main component. Corresponds to `generate-add-component` in Penpot.
({PenpotDocument document, String mainId}) createComponent(
  PenpotDocument document,
  PenpotPage page,
  Set<String> ids,
) {
  var next = page;
  var main = page[ids.first]!;
  if (ids.length > 1 || main.type != ShapeType.frame || main.isComponentRoot) {
    final id = newId();
    next = wrapInBoard(
      page,
      ids,
      boardId: id,
      name: ids.length == 1
          ? main.name
          : tr('Component {0}', [_count(document, page.fileId) + 1]),
    );
    main = next[id]!;
  }
  final name = splitComponentName(main.name);
  final componentId = newId();
  final changed = {
    main.id: main.patched({
      'name': joinComponentName(name),
      'componentId': componentId,
      'componentFile': page.fileId,
      'componentRoot': true,
      'mainInstance': true,
    }),
    // Components inside are no longer top-level ones.
    for (final shape in next.subtreeOf(main.id))
      if (shape.id != main.id && shape.json['componentRoot'] != null)
        shape.id: shape.patched(const {}, remove: const ['componentRoot']),
  };
  return (
    document: document
        .withPage(next.withShapes(changed))
        .copyWith(
          entries: {
            ...document.entries,
            componentPath(page.fileId, componentId): encodeComponent({
              'id': componentId,
              'name': name.name,
              'path': name.path,
              'modifiedAt': _now(),
              'mainInstanceId': main.id,
              'mainInstancePage': page.id,
            }),
          },
        ),
    mainId: main.id,
  );
}

/// Updates library entries when a main component got a new name between
/// [before] and [after].
PenpotDocument renameComponents(PenpotDocument before, PenpotDocument after) {
  if (identical(before, after)) return after;
  var next = after;
  final old = {for (final page in before.pages) page.id: page};
  for (final page in after.pages) {
    final previous = old[page.id];
    if (previous == null || identical(previous, page)) continue;
    for (final shape in page.changedSince(previous)) {
      final was = previous[shape.id];
      if (!shape.isMainComponent || was == null || !was.isMainComponent) {
        continue;
      }
      // Variants are named after their set, `settleVariants` takes care of
      // that.
      if (was.name == shape.name || shape.json['variantId'] != null) continue;
      final path = componentPath(page.fileId, '${shape.json['componentId']}');
      final entry = _decode(next, path);
      if (entry == null) continue;
      final name = splitComponentName(shape.name);
      final current = next.latest(page);
      next = next
          .withPage(
            current.withShapes({
              shape.id: shape.patched({'name': joinComponentName(name)}),
            }),
          )
          .copyWith(
            entries: {
              ...next.entries,
              path: encodeComponent({
                ...entry,
                'name': name.name,
                'path': name.path,
                'modifiedAt': _now(),
              }),
            },
          );
    }
  }
  return next;
}

/// Marks the components of [mains] as deleted. Their content stays in the
/// entry, so that their copies in Penpot can still refer to them.
PenpotDocument withDeletedComponents(
  PenpotDocument document,
  PenpotPage page,
  Iterable<Shape> mains,
) {
  final entries = {...document.entries};
  for (final main in mains) {
    final path = componentPath(page.fileId, '${main.json['componentId']}');
    final entry = _decode(document, path);
    if (entry == null) continue;
    entries[path] = encodeComponent({
      ...entry,
      'deleted': true,
      'modifiedAt': _now(),
      'objects': {
        for (final shape in page.subtreeOf(main.id))
          shape.id: {...shape.json}..remove('pageId'),
      },
    });
  }
  return document.copyWith(entries: entries);
}

/// Brings back the deleted component [componentId] of the file [fileId], to
/// where it was last. `null` if the entry does not hold its content.
/// Corresponds to `prepare-restore-component` in Penpot.
///
/// If its variant set still exists, it goes back in, otherwise it becomes a
/// component of its own. `settleVariants` takes care of that afterwards.
({PenpotDocument document, String mainId})? restoreComponent(
  PenpotDocument document,
  String fileId,
  String componentId,
) {
  final path = componentPath(fileId, componentId);
  final entry = _decode(document, path);
  final objects = asJson(entry?['objects']) ?? const {};
  final mainId = '${entry?['mainInstanceId']}';
  final pages = document.pages.where((p) => p.fileId == fileId);
  if (entry == null ||
      entry['deleted'] != true ||
      asJson(objects[mainId]) == null ||
      pages.isEmpty) {
    return null;
  }
  final page =
      pages.where((p) => p.id == entry['mainInstancePage']).firstOrNull ??
      pages.last;

  final restored = <String, Shape>{};
  void add(String id) {
    final json = asJson(objects[id]);
    if (json == null || restored.containsKey(id)) return;
    final shape = Shape({...json, 'id': id});
    restored[id] = shape.json['shapes'] == null
        ? shape
        : shape.patched({
            'shapes': [
              for (final child in shape.children)
                if (objects[child] != null) child,
            ],
          });
    shape.children.forEach(add);
  }

  add(mainId);
  final home = page[restored[mainId]!.parentId];
  // It has no place inside copies, components and boolean shapes.
  final parent =
      home != null &&
          home.type != ShapeType.boolean &&
          ![
            home,
            ...page.ancestorsOf(home.id),
          ].any((s) => s.isCopy || s.isMainComponent)
      ? home
      : page.root;
  final main = restored[mainId]!;
  final set = parent.isVariantContainer
      ? VariantSet.of(document, page, parent.id)
      : null;
  final fits =
      main.json['variantId'] == parent.id &&
      sameJson(set?.names, [
        for (final property in asJsonList(entry['variantProperties']))
          property['name'],
      ]);
  restored[mainId] = main.patched(
    {
      'parentId': parent.id,
      'frameId': frameIdUnder(parent),
      'componentId': componentId,
      'componentFile': fileId,
      'componentRoot': true,
      'mainInstance': true,
    },
    // Without the reference, the set takes it in like a new one.
    remove: [if (set != null && !fits) 'variantId'],
  );
  final at = parent.isFlex ? flowEnd(parent) : parent.children.length;
  final changed = {
    ...restored,
    parent.id: parent.patched({
      'shapes': [...parent.children]..insert(at, mainId),
    }),
  };
  refitGroupsFrom(page, parent.id, changed);
  final next = page.withShapes(changed);
  return (
    document: document
        .withPage(reflow(page, refreshBools(page, next)))
        .copyWith(
          entries: {
            ...document.entries,
            path: encodeComponent(
              {...entry, 'mainInstancePage': page.id, 'modifiedAt': _now()}
                ..remove('deleted')
                ..remove('objects'),
            ),
          },
        ),
    mainId: mainId,
  );
}

/// Creates entries for copied main components. [components] names the template
/// for every new ID. If it comes from another file, its entry is in [foreign],
/// under the new ID as well.
PenpotDocument withClonedComponents(
  PenpotDocument document,
  Map<String, String> components, [
  Map<String, Json> foreign = const {},
]) {
  final entries = <String, Uint8List>{};
  for (final page
      in components.isEmpty ? const <PenpotPage>[] : document.pages) {
    for (final shape in page.objects.having(ShapeTrait.mainComponent)) {
      final id = shape.json['componentId'];
      final source = components[id];
      if (source == null) continue;
      final path = componentPath(page.fileId, '$id');
      if (document.entries.containsKey(path)) continue;
      final original =
          foreign[id] ?? _decode(document, componentPath(page.fileId, source));
      entries[path] = encodeComponent(
        {
            ...?original,
            'id': id,
            if (original == null) ...{
              'name': splitComponentName(shape.name).name,
              'path': splitComponentName(shape.name).path,
            },
            'modifiedAt': _now(),
            'mainInstanceId': shape.id,
            'mainInstancePage': page.id,
            if (shape.json['variantId'] != null)
              'variantId': shape.json['variantId'],
          }
          ..remove('deleted')
          ..remove('objects'),
      );
    }
  }
  return entries.isEmpty
      ? document
      : document.copyWith(entries: {...document.entries, ...entries});
}

/// Detaches the copy [id] from its main component. Components inside stay
/// linked and then refer directly to their own. Corresponds to
/// `generate-detach-instance` in Penpot.
PenpotPage detachCopy(PenpotDocument document, PenpotPage page, String id) {
  final head = page[id]!;
  final wasRoot = head.json['componentRoot'] == true;
  final changed = <String, Shape>{};
  void detach(Shape shape) =>
      changed[shape.id] = shape.patched(const {}, remove: componentLinkKeys);

  /// Makes [shape] and everything below it refer to one component further up
  /// the chain.
  void advance(Shape shape, {required bool first}) {
    if (!first && shape.isComponentRoot && swapSlotOf(shape) != null) return;
    final reference = findShape(document, '${shape.json['shapeRef']}')?.shape;
    if (reference == null) {
      page.subtreeOf(shape.id).forEach(detach);
      return;
    }
    final mine = asStringList(shape.json['touched']);
    final theirs = asStringList(reference.json['touched']);
    final touched = {
      ...mine,
      for (final group in theirs)
        if (!group.startsWith('swap-slot-')) group,
      if (!first && swapSlotOf(shape) == null)
        for (final group in theirs)
          if (group.startsWith('swap-slot-')) group,
    };
    changed[shape.id] = shape.patched({
      'shapeRef': ?reference.json['shapeRef'],
      if (touched.length != mine.length) 'touched': touched.toList(),
    });
    for (final child in shape.children) {
      if (page[child] case final next?) advance(next, first: false);
    }
  }

  void visit(Shape shape) {
    if (shape.isComponentRoot && shape.id != id) {
      final slot = swapSlotOf(shape);
      if (slot == null) advance(shape, first: true);
      final next = changed[shape.id] ?? shape;
      // Without a template it is now an ordinary shape.
      if (!next.isComponentRoot) return;
      changed[shape.id] = next.patched({
        if (wasRoot) 'componentRoot': true,
        if (slot != null)
          'touched': [
            for (final group in asStringList(shape.json['touched']))
              if (!group.startsWith('swap-slot-')) group,
          ],
      });
      return;
    }
    detach(shape);
    for (final child in shape.children) {
      if (page[child] case final next?) visit(next);
    }
  }

  visit(head);
  return page.withShapes(changed);
}

int _count(PenpotDocument document, String fileId) => document.entries.keys
    .where((k) => k.startsWith('files/$fileId/components/'))
    .length;

String componentPath(String fileId, String componentId) =>
    'files/$fileId/components/$componentId.json';

/// Library entry of the component [id].
Json? libraryComponent(PenpotDocument document, String fileId, String id) =>
    _decode(document, componentPath(fileId, id));

Json? _decode(PenpotDocument document, String path) {
  final entry = document.entries[path];
  return entry == null ? null : asJson(decodeJson(entry));
}

Uint8List encodeComponent(Json json) =>
    utf8.encode(const JsonEncoder.withIndent('  ').convert(json));

String _now() => DateTime.now().toUtc().toIso8601String();
