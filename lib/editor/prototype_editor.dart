import 'dart:ui';

import '../format/json_utils.dart';
import '../l10n/l10n.dart';
import '../model/document.dart';
import '../model/interaction.dart';
import '../model/shape.dart';
import '../model/shape_map.dart';
import 'editor_controller.dart';
import 'shape_factory.dart';

/// Line that is being dragged from a shape to a board.
class LinkDraft {
  const LinkDraft({
    required this.shapeId,
    required this.index,
    required this.to,
    required this.boardId,
  });

  final String shapeId;

  /// Link whose end is being dragged, `null` for a new one.
  final int? index;
  final Offset to;

  /// Board under the pointer that can be the target.
  final String? boardId;
}

/// Overlay that is being moved by hand.
typedef OverlayDraft = ({String shapeId, int index, Offset at});

/// Prototype of the page: flows and links.
class PrototypeEditor {
  PrototypeEditor(this._editor);

  final EditorController _editor;

  /// Whether the “Prototype” tab is open. The links are shown on the canvas
  /// then.
  bool get isActive => _active;
  bool _active = false;
  set isActive(bool value) {
    if (value == _active) return;
    _active = value;
    draft = null;
    overlayDraft = null;
    _editor.refresh();
  }

  LinkDraft? draft;
  OverlayDraft? overlayDraft;

  PenpotPage? get _page => _editor.page;

  // --- Flows ----------------------------------------------------------------

  List<PrototypeFlow> get flows {
    final page = _page;
    return page == null ? const [] : flowsOf(page);
  }

  PrototypeFlow? flowFrom(String boardId) =>
      flows.where((flow) => flow.board == boardId).firstOrNull;

  void addFlow(String boardId, {String? name}) => _editor.replacePage(
    tr('Create flow'),
    (page) => withFlow(page, boardId, name: name),
  );

  void renameFlow(String id, String name) {
    if (name.trim().isEmpty) return;
    _editor.replacePage(
      tr('Rename flow'),
      (page) => _withFlows(page, (flows) {
        final flow = asJson(flows[id]);
        return flow == null
            ? flows
            : {
                ...flows,
                id: {...flow, 'name': name.trim()},
              };
      }),
    );
  }

  void removeFlow(String id) => _editor.replacePage(
    tr('Remove flow'),
    (page) => _withFlows(page, (flows) => {...flows}..remove(id)),
  );

  static PenpotPage _withFlows(
    PenpotPage page,
    Json Function(Json flows) edit,
  ) {
    final flows = asJson(page.meta['flows']) ?? const {};
    final next = edit(flows);
    return identical(next, flows)
        ? page
        : page.withChanges(meta: {...page.meta, 'flows': next});
  }

  /// New flow at [boardId]. There is at most one per board.
  static PenpotPage withFlow(PenpotPage page, String boardId, {String? name}) =>
      _withFlows(page, (flows) {
        final known = flows.values.map(asJson).nonNulls;
        if (known.any((flow) => flow['startingFrame'] == boardId)) return flows;
        final names = {for (final flow in known) flow['name']};
        var number = 1;
        while (names.contains('Flow-$number')) {
          number++;
        }
        final id = newId();
        return {
          ...flows,
          id: {
            'id': id,
            'name': name ?? 'Flow-$number',
            'startingFrame': boardId,
          },
        };
      });

  // --- Links ----------------------------------------------------------------

  /// Only boards and what lies in one can be linked.
  static bool canLink(Shape shape) =>
      shape.type == ShapeType.frame || shape.json['frameId'] != kRootId;

  /// Boards that [shape] can lead to: all except itself and the one around it.
  List<Shape> targetsFor(Shape shape) => [
    for (final board in boardsOf(_page!, hidden: true))
      if (board.id != shape.id && board.id != shape.json['frameId']) board,
  ];

  void add(String shapeId, {String? destination}) => _editor.replacePage(
    tr('Add interaction'),
    (page) => withLink(
      page,
      shapeId,
      Interaction.initial(shapeId, destination: destination),
    ),
  );

  /// Sets all links of [shapeId] anew.
  void replace(String shapeId, List<Interaction> links) => _editor.replacePage(
    tr('Interactions'),
    (page) => links.fold(
      _edited(page, shapeId, (_) => const []),
      (page, link) => withLink(page, shapeId, link),
    ),
  );

  /// Appends [link]. If no flow starts there yet and none leads there either, a
  /// flow is created, as in Penpot.
  static PenpotPage withLink(
    PenpotPage page,
    String shapeId,
    Interaction link,
  ) {
    final shape = page[shapeId];
    if (shape == null) return page;
    final next = page.withShapes({
      shapeId: shape.patched({
        'interactions': [...asJsonList(shape.json['interactions']), link.json],
      }),
    });
    final start = _outerBoard(page, shape);
    return start == null || _isConnected(page, start)
        ? next
        : withFlow(next, start.id);
  }

  static Shape? _outerBoard(PenpotPage page, Shape shape) {
    Shape? board;
    for (final above in [shape, ...page.ancestorsOf(shape.id)]) {
      if (above.type == ShapeType.frame && !above.isRoot) board = above;
    }
    return board;
  }

  /// Whether a link already leads from or to [board].
  static bool _isConnected(PenpotPage page, Shape board) {
    bool leads(Shape shape) =>
        Interaction.of(shape).any((link) => link.target != null) ||
        shape.children.any((id) => page[id] != null && leads(page[id]!));
    return leads(board) ||
        page.objects
            .having(ShapeTrait.interactions)
            .any(
              (shape) =>
                  Interaction.of(shape).any((link) => link.target == board.id),
            );
  }

  void remove(String shapeId, int index) => _editor.replacePage(
    tr('Remove interaction'),
    (page) => _edited(page, shapeId, (links) => links..removeAt(index)),
  );

  void update(
    String shapeId,
    int index,
    Interaction Function(Interaction link) edit, {
    String? mergeKey,
  }) {
    _editor.replacePage(
      tr('Interaction'),
      (page) => _edited(
        page,
        shapeId,
        (links) => links..[index] = edit(links[index]),
      ),
      mergeKey: mergeKey == null ? null : 'link-$shapeId-$index-$mergeKey',
    );
  }

  static PenpotPage _edited(
    PenpotPage page,
    String shapeId,
    List<Interaction> Function(List<Interaction> links) edit,
  ) {
    final shape = page[shapeId];
    if (shape == null) return page;
    return page.withShapes({
      shapeId: shape.patched({
        'interactions': [
          for (final link in edit(Interaction.of(shape))) link.json,
        ],
      }),
    });
  }

  // --- On the canvas --------------------------------------------------------

  void beginLink(String shapeId, int? index, Offset at) =>
      draft = LinkDraft(shapeId: shapeId, index: index, to: at, boardId: null);

  void moveLink(Offset to) {
    final old = draft;
    if (old == null) return;
    draft = LinkDraft(
      shapeId: old.shapeId,
      index: old.index,
      to: to,
      boardId: _boardAt(old.shapeId, to),
    );
    _editor.refresh();
  }

  /// Topmost board at this position that [shapeId] can lead to.
  String? _boardAt(String shapeId, Offset at) {
    final page = _page!;
    final from = page[shapeId];
    if (from == null) return null;
    String? found;
    void visit(Iterable<String> ids) {
      for (final id in ids) {
        final shape = page[id];
        if (shape == null || shape.hidden) continue;
        final isBoard = shape.type == ShapeType.frame;
        final inside =
            isBoard && shape.selrect.contains(shape.inverseMatrix.apply(at));
        if (inside) found = id;
        if (isBoard && shape.clipsContent && !inside) continue;
        visit(page.paintOrderOf(shape));
      }
    }

    visit(page.root.children);
    final own = from.type == ShapeType.frame ? from.id : from.json['frameId'];
    return found == own ? null : found;
  }

  /// Finishes the dragging. An existing end on empty space removes the link, as
  /// in Penpot.
  void finishLink({required bool moved}) {
    final link = draft;
    draft = null;
    _editor.refresh();
    if (link == null || !moved) return;
    final board = link.boardId;
    final index = link.index;
    if (board == null) {
      if (index != null) remove(link.shapeId, index);
      return;
    }
    _editor.replacePage(
      index == null ? tr('Add interaction') : tr('Interaction'),
      (page) {
        // The prototype could not lead to a hidden board.
        final target = page[board]!;
        final shown = target.json['hideInViewer'] == true
            ? page.withShapes({
                board: target.patched(const {}, remove: const ['hideInViewer']),
              })
            : page;
        return index == null
            ? withLink(
                shown,
                link.shapeId,
                Interaction.initial(link.shapeId, destination: board),
              )
            : _edited(shown, link.shapeId, (links) {
                final old = links[index];
                return links
                  ..[index] =
                      (old.hasDestination ? old : old.withAction('navigate'))
                          .withDestination(board);
              });
      },
    );
  }

  void beginOverlay(String shapeId, int index) => overlayDraft = (
    shapeId: shapeId,
    index: index,
    at: Interaction.of(_page![shapeId]!)[index].overlayPosition,
  );

  void moveOverlay(Offset delta) {
    final old = overlayDraft;
    if (old == null) return;
    overlayDraft = (shapeId: old.shapeId, index: old.index, at: old.at + delta);
    _editor.refresh();
  }

  void finishOverlay({required bool moved}) {
    final old = overlayDraft;
    overlayDraft = null;
    _editor.refresh();
    if (old == null || !moved) return;
    update(
      old.shapeId,
      old.index,
      (link) => link.withOverlayPosition(
        Offset(old.at.dx.roundToDouble(), old.at.dy.roundToDouble()),
      ),
    );
  }

  void cancel() {
    if (draft == null && overlayDraft == null) return;
    draft = null;
    overlayDraft = null;
    _editor.refresh();
  }
}
