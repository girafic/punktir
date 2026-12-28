import 'dart:ui';

import '../format/json_utils.dart';
import '../l10n/l10n.dart';
import '../model/document.dart';
import '../model/shape.dart';
import 'components.dart';
import 'grid_cells.dart';
import 'shape_factory.dart';
import 'structure.dart';

/// Why [shape] cannot be copied, otherwise `null`.
String? copyBlocker(PenpotDocument document, PenpotPage page, Shape shape) {
  for (final inner in page.subtreeOf(shape.id)) {
    // A main component becomes a copy that refers to it.
    if (inner.isMainComponent &&
        !document.hasComponent(page.fileId, '${inner.json['componentId']}')) {
      return tr('the component is missing in the library');
    }
  }
  return null;
}

/// [page] on which the parts of copies listed in [shapes] no longer depend on
/// their component. Components inside stay linked.
PenpotPage withLooseParts(
  PenpotDocument document,
  PenpotPage page,
  Iterable<Shape> shapes,
) {
  final copies = {
    for (final shape in shapes)
      ?page
          .ancestorsOf(shape.id)
          .where((s) => s.isComponentRoot && s.isCopy)
          .lastOrNull
          ?.id,
  };
  return copies.fold(page, (page, id) => detachCopy(document, page, id));
}

/// Like [copyBlocker], if the copy is meant to land next to the original.
String? duplicateBlocker(
  PenpotDocument document,
  PenpotPage page,
  Shape shape,
) {
  for (final ancestor in page.ancestorsOf(shape.id)) {
    if (ancestor.isCopy) return tr('part of a component copy');
  }
  final reason = copyBlocker(document, page, shape);
  if (reason != null) return reason;
  final home = page[shape.parentId];
  if (home == null) return tr('cannot be copied');
  return null;
}

/// Copies [originals] with their content from [source] to [page].
///
/// Without [into], every copy lands directly above its original. With [into],
/// all of them go to position [index] of these children, to the very top if it
/// is not given. In a grid they start at [cell] or the next free cell.
/// Corresponds to `generate-duplicate-changes` in Penpot. `ids` are the topmost
/// copies from back to front.
///
/// Main components become copies that refer to them. New ones are only created
/// in a variant set that is copied too, and with [asMains]. They still lack
/// their library entry, `components` names the template for every new ID, see
/// `withClonedComponents`.
///
/// If [source] comes from another file, [foreignMains] names the components
/// that are newly created here, see `transferShapes`.
({PenpotPage page, List<String> ids, Map<String, String> components})
cloneShapes(
  PenpotPage page, {
  required PenpotPage source,
  required Iterable<Shape> originals,
  required Offset delta,
  Shape? into,
  int? index,
  ({int row, int column})? cell,
  bool asMains = false,
  Set<String>? foreignMains,
}) {
  final roots = inPaintOrder(source, {for (final shape in originals) shape.id});
  final all = [for (final root in roots) ...source.subtreeOf(root.id)];
  final mains = {
    for (final shape in all)
      if (shape.isMainComponent)
        if (foreignMains?.contains('${shape.json['componentId']}') ??
            (asMains && roots.contains(shape) ||
                all.any((s) => s.id == shape.parentId && s.isVariantContainer)))
          '${shape.json['componentId']}': newId(),
  };
  final cloner = _Cloner(
    source,
    page,
    delta,
    {for (final shape in all) shape.id: newId()},
    mains,
    foreignMains != null,
  );

  // Per parent: new child → position it is inserted before.
  final inserts = <String, List<(int, String)>>{};
  for (final root in roots) {
    final parent = into ?? page[root.parentId]!;
    final at = into == null
        ? parent.children.indexOf(root.id) + 1
        : index ?? parent.children.length;
    cloner.cloneRoot(root, parent, settle: into != null);
    inserts.putIfAbsent(parent.id, () => []).add((at, cloner.ids[root.id]!));
  }

  final changed = cloner.created;
  for (final MapEntry(key: parentId, value: added) in inserts.entries) {
    final parent = page[parentId]!;
    // The mask of a mask group stays at the very bottom.
    final first = parent.isMaskedGroup ? 1 : 0;
    List<String> before(int i) => [
      for (final (at, id) in added)
        if ((at < first ? first : at) == i) id,
    ];
    final adopting = parent.patched({
      'shapes': [
        for (final (i, child) in parent.children.indexed) ...[
          ...before(i),
          child,
        ],
        ...before(parent.children.length),
      ],
    });
    changed[parentId] = cell == null
        ? adopting
        : editGrid(adopting, (plan) {
            plan.push(
              [for (final (_, id) in added.reversed) id],
              cell.row,
              cell.column,
            );
          });
    admitToLayout(
      {for (final (_, id) in added) id},
      parentId,
      (id) => changed[id] ?? page[id],
      changed,
    );
    refitGroupsFrom(page, parentId, changed);
  }
  for (final id in cloner.ids.values) {
    if (changed[id] case final copy?) changed[id] = copy.arranged;
  }
  final next = page.withChanges(changed: changed, meta: cloner.meta(roots));
  return (
    page: next,
    ids: [for (final root in roots) cloner.ids[root.id]!],
    components: {
      for (final MapEntry(key: old, value: id) in mains.entries) id: old,
    },
  );
}

/// Copy of the main component [main] below [parent], without attaching it
/// there. Its top layer gets the ID [id].
Map<String, Shape> instanceOf(
  PenpotPage page, {
  required PenpotPage source,
  required Shape main,
  required String id,
  required Shape parent,
  required Offset delta,
}) {
  final cloner = _Cloner(source, page, delta, {
    for (final shape in source.subtreeOf(main.id))
      shape.id: shape.id == main.id ? id : newId(),
  })..cloneRoot(main, parent, settle: false);
  return cloner.created;
}

class _Cloner {
  _Cloner(
    this.source,
    this.target,
    this.delta,
    this.ids, [
    this.mains = const {},
    this.isForeign = false,
  ]);

  final PenpotPage source;
  final PenpotPage target;
  final Offset delta;

  /// Original → copy, for everything in the subtree.
  final Map<String, String> ids;

  /// Components whose main component is copied as a new one → new ID.
  final Map<String, String> mains;

  /// [source] belongs to another file than [target].
  final bool isForeign;
  final Map<String, Shape> created = {};

  void cloneRoot(Shape original, Shape parent, {required bool settle}) {
    final inComponent =
        !parent.isRoot &&
        [
          parent,
          ...target.ancestorsOf(parent.id),
        ].any((s) => s.isComponentRoot || s.isCopy);
    _clone(
      original,
      parentId: parent.id,
      frameId: frameIdUnder(parent),
      inComponent: inComponent,
      linked: false,
      instance: false,
      dropSwapSlots: true,
    );
    if (!settle) return;
    final id = ids[original.id]!;
    created[id] = settled(created[id]!, parent, resetConstraints: false);
  }

  /// [linked]: belongs to a component that is copied too and keeps its
  /// references. [instance]: the original is a main component, the copy refers
  /// to it.
  void _clone(
    Shape original, {
    required String parentId,
    required String frameId,
    required bool inComponent,
    required bool linked,
    required bool instance,
    required bool dropSwapSlots,
  }) {
    final id = ids[original.id]!;
    final isHead = original.isComponentRoot;
    final newComponent = mains[original.json['componentId']];
    final mainId = original.isMainComponent ? newComponent : null;
    final asInstance = instance || (original.isMainComponent && mainId == null);
    final keepsLink = linked || isHead;
    final touched = asStringList(original.json['touched']);
    final swapped = touched.any((group) => group.startsWith('swap-slot-'));

    final copy = original.patched(
      {
        'id': id,
        'parentId': parentId,
        'frameId': frameId,
        if (original.json['shapes'] != null)
          'shapes': [for (final c in original.children) ?ids[c]],
        if (original.json['interactions'] != null)
          'interactions': _interactions(original),
        if (asJson(original.json['layoutGridCells']) case final cells?)
          'layoutGridCells': _gridCells(cells),
        // Copies next to their main component follow it into the new file.
        if (isForeign) ...{
          'shapeRef': ?ids[original.json['shapeRef']],
          if (newComponent != null) ...{
            'componentId': newComponent,
            'componentFile': target.fileId,
          },
        },
        if (asInstance) 'shapeRef': original.id,
        if (mainId != null) ...{
          'componentId': mainId,
          if (original.json['variantId'] case final String set)
            'variantId': ids[set] ?? set,
        },
        if (isHead && !inComponent) 'componentRoot': true,
        if (swapped &&
            dropSwapSlots &&
            isHead &&
            original.json['componentRoot'] != true)
          'touched': [
            for (final group in touched)
              if (!group.startsWith('swap-slot-')) group,
          ],
      },
      remove: [
        'useForThumbnail',
        if (isHead && inComponent) 'componentRoot',
        if (asInstance) ...const [
          'touched',
          'mainInstance',
          'variantId',
          'variantName',
        ] else if (!keepsLink)
          ...componentLinkKeys,
      ],
    );
    created[id] = delta == Offset.zero
        ? copy
        : copy.translated(delta.dx, delta.dy);

    for (final childId in original.children) {
      final child = source[childId];
      if (child == null) continue;
      _clone(
        child,
        parentId: id,
        frameId: original.type == ShapeType.frame ? id : frameId,
        inComponent: inComponent || isHead,
        linked: keepsLink,
        instance: asInstance,
        dropSwapSlots: dropSwapSlots && !isHead,
      );
    }
  }

  /// Links within the copy point to the copy. Links to nowhere are dropped.
  List<Json> _interactions(Shape original) {
    final result = <Json>[];
    for (final interaction in asJsonList(original.json['interactions'])) {
      final destination = interaction['destination'];
      final copy = ids[destination];
      if (copy != null) {
        result.add({...interaction, 'destination': copy});
      } else if (destination == null ||
          target.objects.containsKey(destination)) {
        result.add(interaction);
      }
    }
    return result;
  }

  Json _gridCells(Json cells) => {
    for (final MapEntry(key: id, value: cell) in cells.entries)
      id: asJson(cell) == null
          ? cell
          : {
              ...asJson(cell)!,
              'shapes': [
                for (final s in asStringList(asJson(cell)!['shapes']))
                  ids[s] ?? s,
              ],
            },
  };

  /// Copied boards get guides of their own and, if they start a flow, a new
  /// one. `null` if nothing changes.
  Json? meta(Iterable<Shape> roots) {
    final boards = {
      for (final shape in roots)
        if (shape.type == ShapeType.frame) shape.id,
    };
    final origin = isForeign ? source.meta : target.meta;
    final flows = asJson(target.meta['flows']) ?? const {};
    final guides = asJson(target.meta['guides']) ?? const {};
    final names = {for (final flow in flows.values) asJson(flow)?['name']};
    final newFlows = <String, dynamic>{};
    final newGuides = <String, dynamic>{};

    Iterable<Json> all(String key) =>
        (asJson(origin[key]) ?? const {}).values.map(asJson).nonNulls;
    for (final flow in all('flows')) {
      final board = flow['startingFrame'];
      if (!boards.contains(board)) continue;
      var number = 1;
      while (names.contains('Flow-$number')) {
        number++;
      }
      names.add('Flow-$number');
      final id = newId();
      newFlows[id] = {
        'id': id,
        'name': 'Flow-$number',
        'startingFrame': ids[board],
      };
    }
    for (final guide in all('guides')) {
      final board = guide['frameId'];
      if (!boards.contains(board)) continue;
      final id = newId();
      final shift = guide['axis'] == 'x' ? delta.dx : delta.dy;
      newGuides[id] = {
        ...guide,
        'id': id,
        'frameId': ids[board],
        'position': doubleOr(guide['position'], 0) + shift,
      };
    }
    if (newFlows.isEmpty && newGuides.isEmpty) return null;
    return {
      ...target.meta,
      if (newFlows.isNotEmpty) 'flows': {...flows, ...newFlows},
      if (newGuides.isNotEmpty) 'guides': {...guides, ...newGuides},
    };
  }
}
