import 'dart:typed_data';

import '../format/json_utils.dart';
import '../model/document.dart';
import '../model/shape.dart';

/// All pages at one point in time and the one that was visible. Plus the
/// entries in the package if the step changed something there, `null` means
/// deleted.
typedef HistoryStand = ({
  List<PenpotPage> pages,
  PenpotPage page,
  Map<String, Uint8List?> entries,
});

/// A step in the history. Pages are immutable, so only references are stored.
class HistoryEntry {
  HistoryEntry(this.label, this._before, this._after, {this.mergeKey});

  /// Several consecutive steps as one.
  factory HistoryEntry.merged(String label, List<HistoryEntry> steps) {
    HistoryStand over(HistoryStand stand, Iterable<HistoryStand> entries) => (
      pages: stand.pages,
      page: stand.page,
      entries: {for (final stand in entries) ...stand.entries},
    );
    return HistoryEntry(
      label,
      over(steps.first.before, steps.reversed.map((step) => step.before)),
      over(steps.last.after, steps.map((step) => step.after)),
    );
  }

  final String label;
  final String? mergeKey;

  HistoryStand get before => _before;
  HistoryStand _before;

  HistoryStand get after => _after;
  HistoryStand _after;

  /// The step continues, for example while typing.
  set after(HistoryStand value) {
    _after = value;
    _time = DateTime.now();
    _subject = null;
  }

  /// Puts both states on a new basis, for example because someone else changed
  /// something. The step itself stays the same.
  void rebase(HistoryStand Function(HistoryStand stand) carry) {
    _before = carry(_before);
    _after = carry(_after);
    _subject = null;
  }

  /// When something was last added.
  DateTime get time => _time;
  DateTime _time = DateTime.now();

  /// What it was about. Only calculated when the entry is visible.
  HistorySubject get subject => _subject ??= HistorySubject.of(before, after);
  HistorySubject? _subject;
}

/// What a step was about, for the history list.
class HistorySubject {
  const HistorySubject._({
    this.shapes = const [],
    this.pages = const [],
    this.entries = const [],
  });

  /// Only compares what is not the same object. All states share unchanged
  /// shapes.
  factory HistorySubject.of(HistoryStand before, HistoryStand after) {
    final old = {for (final page in before.pages) page.id: page};
    final now = {for (final page in after.pages) page.id: page};
    final shapes = [
      for (final page in after.pages)
        if (old[page.id] case final from? when !identical(from, page))
          ..._changed(from, page),
    ];
    if (shapes.isNotEmpty) return HistorySubject._(shapes: shapes);
    final pages = [
      for (final page in after.pages)
        if (old[page.id] == null) page,
      for (final page in before.pages)
        if (now[page.id] == null) page,
    ];
    return HistorySubject._(
      pages: pages.isNotEmpty
          ? pages
          : [
              for (final page in after.pages)
                if (_hasNewSettings(old[page.id]!, page)) page,
            ],
      entries: [...after.entries.keys],
    );
  }

  /// Elements it was about, without everything that only moved along.
  final List<Shape> shapes;

  /// Pages, if no elements have changed.
  final List<PenpotPage> pages;

  /// Changed files in the package, for example a color of the library.
  final List<String> entries;

  List<String> get names => [
    for (final shape in shapes) shape.name,
    for (final page in pages) page.name,
  ];

  /// The order of the pages does not count, it changes for all of them.
  static bool _hasNewSettings(PenpotPage from, PenpotPage to) =>
      !identical(from, to) &&
      _changedKeys(from.meta, to.meta).any((key) => key != 'index');

  /// Already changes when only the container moves or a layout arranges things.
  static const Set<String> _placing = {
    'x',
    'y',
    'width',
    'height',
    'selrect',
    'points',
    'transform',
    'transformInverse',
    'rotation',
    'flipX',
    'flipY',
    'proportion',
    'positionData',
    'parentId',
    'frameId',
    'touched',
  };

  static const Set<String> _nesting = {'shapes', 'layoutGridCells'};

  static List<Shape> _changed(PenpotPage from, PenpotPage to) {
    final added = [
      for (final shape in to.changedSince(from))
        if (!from.objects.containsKey(shape.id)) shape,
    ];
    if (added.isNotEmpty) return _topmost(to, added);
    final removed = to.goneSince(from).toList();
    if (removed.isNotEmpty) return _topmost(from, removed);

    final edited = <Shape>[];
    final placed = <Shape>[];
    final reordered = <Shape>[];
    for (final shape in to.changedSince(from)) {
      final old = from.objects[shape.id]!;
      if (shape.isRoot) continue;
      final keys = _changedKeys(old.json, shape.json);
      // The form of a path is in `content` and moves with it.
      if (shape.type != ShapeType.text && keys.remove('content')) {
        keys.add('points');
      }
      if (keys.isEmpty) continue;
      if (!keys.every((k) => _placing.contains(k) || _nesting.contains(k))) {
        edited.add(shape);
      } else if (keys.every(_nesting.contains)) {
        reordered.add(shape);
      } else {
        placed.add(shape);
      }
    }
    if (edited.isNotEmpty) return edited;
    return placed.isNotEmpty ? _topmost(to, placed) : reordered;
  }

  static Set<String> _changedKeys(Json a, Json b) => {
    for (final key in {...a.keys, ...b.keys})
      if (a[key] != b[key]) key,
  };

  /// Without everything that lies within another element of [shapes].
  static List<Shape> _topmost(PenpotPage page, List<Shape> shapes) {
    final ids = {for (final shape in shapes) shape.id};
    return [
      for (final shape in shapes)
        if (!page.ancestorsOf(shape.id).any((a) => ids.contains(a.id))) shape,
    ];
  }
}
