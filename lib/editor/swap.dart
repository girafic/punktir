import 'dart:math' as math;
import 'dart:ui';

import '../format/json_utils.dart';
import '../model/document.dart';
import '../model/shape.dart';
import 'duplicate.dart';
import 'resize.dart';
import 'rotate.dart';
import 'shape_factory.dart';
import 'structure.dart';
import 'sync.dart';
import 'text_edit.dart';

/// Puts a copy of the main component [target] in the place of the copy [id].
///
/// Its ID, its place and its position stay. What was changed by hand on the old
/// copy still applies if both templates are alike there: an own color stays,
/// unless the new variant brings a different one right there. Without
/// [keepsChanges], when swapping for a completely different component, the new
/// copy starts from scratch.
///
/// Corresponds to `component-swap` and `generate-keep-touched` in Penpot. The
/// caller arranges layouts afterwards.
PenpotPage swapCopy(
  PenpotDocument document,
  PenpotPage page,
  String id,
  ({PenpotPage page, Shape shape}) target, {
  bool keepsChanges = true,
}) => _Swap(document, page, page[id]!, target).run(keepsChanges: keepsChanges);

/// Whether [main] on [source] contains a component in which [copy] on [page]
/// lies. After swapping, it would contain itself.
bool swapLoops(PenpotPage page, Shape copy, PenpotPage source, Shape main) {
  final around = {
    for (final above in page.ancestorsOf(copy.id)) ?above.json['componentId'],
  };
  return around.isNotEmpty &&
      source
          .subtreeOf(main.id)
          .any((s) => around.contains(s.json['componentId']));
}

class _Swap {
  _Swap(this.document, this.page, this.head, this.target);

  final PenpotDocument document;
  final PenpotPage page;

  /// Top layer of the old copy.
  final Shape head;
  final ({PenpotPage page, Shape shape}) target;

  /// Shapes of the new copy and swapped parts that stay from the old one.
  late final Map<String, Shape> _created;
  final Set<String> _kept = {};

  /// Attributes that belong to the place and not to the component.
  static const List<String> _placeKeys = [
    ...layoutItemAttrs,
    'constraintsH',
    'constraintsV',
    'interactions',
  ];

  static Set<String> _touchedOf(Shape shape) =>
      asStringList(shape.json['touched']).toSet();

  PenpotPage run({required bool keepsChanges}) {
    final parent = page[head.parentId]!;
    _created = instanceOf(
      page,
      source: target.page,
      main: target.shape,
      id: head.id,
      parent: parent,
      delta: head.selrect.topLeft - target.shape.selrect.topLeft,
    );
    _created[head.id] = _inPlace(_created[head.id]!, parent);
    if (keepsChanges) _carryOver();

    final next = page.withChanges(
      changed: _created,
      removed: {
        for (final shape in page.subtreeOf(head.id))
          if (shape.id != head.id && !_kept.contains(shape.id)) shape.id,
      },
    );
    final fitted = <String, Shape>{};
    for (final shape in _created.values) {
      if (shape.type != ShapeType.group) {
        refitGroupsFrom(next, shape.parentId, fitted);
      }
    }
    return next.withShapes(fitted);
  }

  Shape _inPlace(Shape shape, Shape parent) {
    final mine = _touchedOf(head);
    final inComponent =
        !parent.isRoot &&
        [
          parent,
          ...page.ancestorsOf(parent.id),
        ].any((s) => s.isComponentRoot || s.isCopy);
    final slot = inComponent ? slotOf(document, head) : null;
    final touched = {
      for (final key in _placeKeys)
        if (layoutGroups[key] ?? syncGroups[key] case final group?
            when mine.contains(group))
          group,
      if (slot != null) 'swap-slot-$slot',
    };
    return shape.patched({
      for (final key in _placeKeys)
        if (head.json[key] != null) key: head.json[key],
      if (touched.isNotEmpty) 'touched': touched.toList(),
    });
  }

  // --- Own changes ----------------------------------------------------------

  void _carryOver() {
    final from = findMain(document, '${head.json['componentId']}');
    if (from == null) return;
    final old = {for (final s in from.page.subtreeOf(from.shape.id)) s.id: s};
    final paths = _paths(from.page, from.shape);
    final places = {
      for (final MapEntry(key: id, value: path) in _paths(
        target.page,
        target.shape,
      ).entries)
        path: id,
    };
    final copies = {
      for (final shape in _created.values) shape.json['shapeRef']: shape.id,
    };

    void visit(Shape shape) {
      final slot = shape.id == head.id ? null : swapSlotOf(shape);
      if (_touchedOf(shape).isNotEmpty) {
        final origin = slot == null
            ? _originOf(shape, old)
            : _slotIn(old, slot);
        final now = copies[places[paths[origin?.id]]];
        if (origin != null && now != null && _created.containsKey(now)) {
          if (slot == null) {
            _transfer(shape, origin, now);
          } else {
            _keep(shape, now);
          }
        }
      }
      // A swapped part moves as a whole.
      if (slot != null) return;
      for (final id in shape.children) {
        if (page[id] case final child?) visit(child);
      }
    }

    visit(head);
  }

  /// Path to every shape: names and kinds of the layers above it. If one occurs
  /// several times, a number counts from the top. This is how the matching
  /// parts of two variants find each other.
  static Map<String, String> _paths(PenpotPage page, Shape root) {
    final counts = <String, int>{};
    final result = <String, String>{};
    void visit(Shape shape, String above) {
      final kind = switch (shape.type) {
        ShapeType.frame || ShapeType.group => 'container',
        ShapeType.text => 'text',
        ShapeType.image => 'image',
        ShapeType.svgRaw => 'svg',
        _ => 'shape',
      };
      final path = shape.id == root.id
          ? ''
          : '$above/${_escaped(shape.name)} $kind';
      final number = counts[path] = (counts[path] ?? 0) + 1;
      result[shape.id] = '$path#$number';
      for (final id in shape.children.reversed) {
        if (page[id] case final child?) visit(child, path);
      }
    }

    visit(root, '');
    return result;
  }

  static String _escaped(String name) => name.replaceAll('/', r'\/');

  /// Shape of the old main component that [shape] refers to in the end.
  Shape? _originOf(Shape shape, Map<String, Shape> old) {
    Shape? now = shape;
    for (var i = 0; i < 9 && now != null; i++) {
      final reference = now.json['shapeRef'];
      if (old[reference] case final found?) return found;
      now = reference is String ? findShape(document, reference)?.shape : null;
    }
    return null;
  }

  Shape? _slotIn(Map<String, Shape> old, String slot) =>
      old[slot] ??
      old.values.where((s) => slotOf(document, s) == slot).firstOrNull;

  /// Takes over what was changed by hand on [old] and where [origin] and the
  /// new counterpart [id] are alike.
  void _transfer(Shape old, Shape origin, String id) {
    final touched = _touchedOf(old);
    final fresh = _created[id]!;
    var next = fresh;
    final carried = <String>{};
    bool blank(Object? v) =>
        v == null || v == false || (v is List && v.isEmpty);
    bool same(Object? a, Object? b) => sameJson(a, b) || (blank(a) && blank(b));

    for (final MapEntry(:key, value: group) in {
      ...syncGroups,
      ...layoutGroups,
    }.entries) {
      final mine = old.json[key];
      if (!touched.contains(group) ||
          (id == head.id && _placeKeys.contains(key)) ||
          (layoutGroups.containsKey(key) &&
              !layoutItemAttrs.contains(key) &&
              fresh.type != ShapeType.frame) ||
          (key == 'growType' && fresh.type != ShapeType.text) ||
          !same(origin.json[key], fresh.json[key]) ||
          same(mine, fresh.json[key])) {
        continue;
      }
      next = next.patched(
        {key: ?mine},
        remove: [if (mine == null) key],
        touch: group,
      );
      carried.add(group);
    }

    if (touched.contains(contentGroup) &&
        old.type == ShapeType.text &&
        origin.type == ShapeType.text &&
        fresh.type == ShapeType.text) {
      final theirs = asJson(fresh.json['content']) ?? emptyTextContent;
      final text = switchedText(
        asJson(old.json['content']) ?? emptyTextContent,
        theirs,
        asJson(origin.json['content']) ?? emptyTextContent,
        touched,
      );
      if (!sameJson(text, theirs)) {
        next = withContent(next, text);
        carried.add(contentGroup);
      }
    }
    _created[id] = _withTokens(old, next, carried);

    if (touched.contains(geometryGroup)) _reshape(old, origin, id);
    _created[id] = fitText(_created[id]!);
  }

  /// Tokens belong to their values and move along.
  static Shape _withTokens(Shape old, Shape next, Set<String> groups) {
    final mine = asJson(old.json['appliedTokens']) ?? const {};
    final theirs = asJson(next.json['appliedTokens']) ?? const {};
    final tokens = {...theirs};
    for (final group in groups) {
      for (final name in groupTokens[group] ?? const <String>[]) {
        if (mine[name] case final token?) {
          tokens[name] = token;
        } else {
          tokens.remove(name);
        }
      }
    }
    return sameJson(tokens, theirs)
        ? next
        : next.patched({'appliedTokens': tokens});
  }

  /// Own size and rotation. The new variant gives the position.
  void _reshape(Shape old, Shape origin, String id) {
    final fresh = _created[id]!;
    bool close(double a, double b) => (a - b).abs() < 0.01;
    bool sameSize(Shape a, Shape b) =>
        close(a.selrect.width, b.selrect.width) &&
        close(a.selrect.height, b.selrect.height);

    if (sameSize(origin, fresh) && !sameSize(old, fresh)) {
      final frame = SelectionFrame(fresh.selrect, fresh.matrix);
      final whole = constraintTransform(
        child: frame.corners,
        horizontal: AxisConstraint.scale,
        vertical: AxisConstraint.scale,
        before: frame.corners,
        after: frame.cornersFor(
          fresh.selrect.topLeft &
              Size(
                math.max(0.01, old.selrect.width),
                math.max(0.01, old.selrect.height),
              ),
        ),
      ).page;
      resizeTree((id) => _created[id], fresh, whole, _created, touched: true);
    }
    final turn = old.rotation - fresh.rotation;
    if (close(origin.rotation, fresh.rotation) && !close(turn, 0)) {
      final now = page.withChanges(changed: _created);
      _created.addAll(
        rotateShapes(now, [now[id]!], (_) => turn)
          ..removeWhere((id, _) => !_created.containsKey(id)),
      );
    }
  }

  /// Puts the swapped part [old] in the place of [id].
  void _keep(Shape old, String id) {
    final place = _created[id]!;
    final parent = _created[place.parentId]!;
    void drop(String id) {
      final shape = _created.remove(id);
      shape?.children.forEach(drop);
    }

    drop(id);
    // If nobody moved it, it goes exactly there.
    final shift = _touchedOf(old).contains(geometryGroup)
        ? Offset.zero
        : place.selrect.topLeft - old.selrect.topLeft;
    for (final shape in page.subtreeOf(old.id)) {
      _kept.add(shape.id);
      _created[shape.id] = shift == Offset.zero
          ? shape
          : shape.translated(shift.dx, shift.dy);
    }
    _created[old.id] = _created[old.id]!.patched({
      'parentId': parent.id,
      'frameId': place.json['frameId'],
      'touched': [
        for (final group in asStringList(old.json['touched']))
          if (!group.startsWith('swap-slot-')) group,
        'swap-slot-${place.json['shapeRef']}',
      ],
    });
    List<String> replaced(List<String> ids) => [
      for (final other in ids) other == id ? old.id : other,
    ];
    final cells = asJson(parent.json['layoutGridCells']);
    _created[parent.id] = parent.patched({
      'shapes': replaced(parent.children),
      if (cells != null)
        'layoutGridCells': {
          for (final MapEntry(:key, :value) in cells.entries)
            key: switch (asJson(value)) {
              final json? => {
                ...json,
                'shapes': replaced(asStringList(json['shapes'])),
              },
              null => value,
            },
        },
    });
  }
}
