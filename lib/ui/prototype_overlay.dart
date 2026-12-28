import 'dart:math' as math;

import 'package:flutter/foundation.dart';
import 'package:flutter/widgets.dart';

import '../editor/prototype_editor.dart';
import '../model/document.dart';
import '../model/interaction.dart';
import '../model/shape.dart';
import '../model/shape_map.dart';
import '../render/camera.dart';
import 'theme.dart';

/// What is under the pointer on the canvas as long as the prototype tab is
/// open.
sealed class PrototypeHit {
  const PrototypeHit();
}

/// Link on [shapeId], without [index] the handle for a new one.
class LinkHit extends PrototypeHit {
  const LinkHit(this.shapeId, this.index);

  final String shapeId;
  final int? index;
}

/// Overlay with a fixed position that can be moved.
class OverlayHit extends PrototypeHit {
  const OverlayHit(this.shapeId, this.index);

  final String shapeId;
  final int index;
}

/// Tag of a flow, starts the viewer.
class FlowHit extends PrototypeHit {
  const FlowHit(this.boardId);

  final String boardId;
}

/// Line of a link in screen coordinates.
class _Link {
  const _Link({
    required this.shapeId,
    required this.index,
    required this.from,
    required this.to,
    required this.leavesRight,
    required this.entersLeft,
    required this.action,
    required this.boardId,
  });

  final String shapeId;
  final int? index;
  final Offset from;
  final Offset to;
  final bool leavesRight;
  final bool entersLeft;
  final String action;
  final String? boardId;

  Offset get _c1 => from + Offset(leavesRight ? 100 : -100, 0);
  Offset get _c2 => to + Offset(entersLeft ? -100 : 100, 0);

  Path get path => Path()
    ..moveTo(from.dx, from.dy)
    ..cubicTo(_c1.dx, _c1.dy, _c2.dx, _c2.dy, to.dx, to.dy);

  /// Distance from [point] to the line.
  double distanceTo(Offset point) {
    var nearest = double.infinity;
    for (var i = 0; i <= 48; i++) {
      final t = i / 48;
      final s = 1 - t;
      final at =
          from * (s * s * s) +
          _c1 * (3 * s * s * t) +
          _c2 * (3 * s * t * t) +
          to * (t * t * t);
      nearest = math.min(nearest, (at - point).distance);
    }
    return nearest;
  }
}

/// Links, flows and overlays set by hand, drawn after
/// `viewport/interactions.cljs` from Penpot.
class PrototypeOverlay {
  PrototypeOverlay({
    required this.page,
    required this.selection,
    required this.editor,
    required this.camera,
  });

  static const double _markerRadius = 11;

  final PenpotPage page;
  final Set<String> selection;
  final PrototypeEditor editor;
  final Camera camera;

  Rect _onScreen(Rect rect) => Rect.fromPoints(
    camera.toScreen(rect.topLeft),
    camera.toScreen(rect.bottomRight),
  );

  _Link _toBoard(
    Shape shape,
    Shape board, {
    required int? index,
    required String action,
  }) {
    final from = _onScreen(shape.selrect);
    final to = _onScreen(board.selrect);
    // If they lie on top of each other, the line goes back on the same side.
    final leavesRight =
        from.right <= to.left ||
        from.left < to.right && from.center.dx > to.center.dx;
    final entersLeft =
        from.right <= to.left ||
        from.left < to.right && from.center.dx <= to.center.dx;
    return _Link(
      shapeId: shape.id,
      index: index,
      from: leavesRight ? from.centerRight : from.centerLeft,
      to: entersLeft ? to.centerLeft : to.centerRight,
      leavesRight: leavesRight,
      entersLeft: entersLeft,
      action: action,
      boardId: board.id,
    );
  }

  _Link _toPoint(
    Shape shape,
    Offset to, {
    required int? index,
    required String action,
  }) {
    final from = _onScreen(shape.selrect);
    final leavesRight =
        from.right <= to.dx || from.left < to.dx && from.center.dx <= to.dx;
    final entersLeft =
        from.right <= to.dx || from.left < to.dx && from.center.dx > to.dx;
    return _Link(
      shapeId: shape.id,
      index: index,
      from: leavesRight ? from.centerRight : from.centerLeft,
      to: to,
      leavesRight: leavesRight,
      entersLeft: entersLeft,
      action: action,
      boardId: null,
    );
  }

  Iterable<_Link> _linksOf(Shape shape) sync* {
    var level = 0;
    for (final (index, link) in Interaction.of(shape).indexed) {
      final board = page[link.target ?? ''];
      // Without a target they are one below the other at the top right.
      final own = level;
      if (link.destination == null) level++;
      if (editor.draft case final draft?
          when draft.shapeId == shape.id && draft.index == index) {
        continue;
      }
      yield board == null
          ? _toPoint(
              shape,
              _onScreen(shape.selrect).topRight + Offset(100, own * 32 - 50),
              index: index,
              action: link.action,
            )
          : _toBoard(shape, board, index: index, action: link.action);
    }
  }

  late final List<_Link> _others = [
    for (final shape in page.objects.having(ShapeTrait.interactions))
      if (!shape.hidden && !selection.contains(shape.id)) ..._linksOf(shape),
  ];

  late final List<_Link> _selected = [
    for (final id in selection)
      if (page[id] case final shape?) ..._linksOf(shape),
  ];

  /// Handles on selected shapes without a link.
  late final List<({String shapeId, Offset at})> _handles = [
    if (editor.draft == null)
      for (final id in selection)
        if (page[id] case final shape?
            when PrototypeEditor.canLink(shape) &&
                Interaction.of(shape).isEmpty)
          (shapeId: id, at: _onScreen(shape.selrect).centerRight),
  ];

  late final List<({String shapeId, int index, Rect rect})> _overlays = [
    for (final id in selection)
      if (page[id] case final shape?)
        for (final (index, link) in Interaction.of(shape).indexed)
          if (link.isOverlay && link.isManual)
            if (page[link.destination ?? ''] case final board?)
              (
                shapeId: id,
                index: index,
                rect: _overlayRect(shape, index, link, board),
              ),
  ];

  Rect _overlayRect(Shape shape, int index, Interaction link, Shape board) {
    final draft = editor.overlayDraft;
    final at = draft?.shapeId == shape.id && draft?.index == index
        ? draft!.at
        : link.overlayPosition;
    final from = shape.type == ShapeType.frame
        ? shape
        : page[shape.json['frameId'] as String? ?? ''];
    final origin = from == null || from.isRoot
        ? Offset.zero
        : from.selrect.topLeft;
    return _onScreen((origin + at) & board.selrect.size);
  }

  late final List<({PrototypeFlow flow, Rect rect, TextPainter label})>
  _badges = [
    for (final flow in editor.flows)
      if (page[flow.board] case final board? when !board.hidden)
        _badge(flow, board),
  ];

  static const double _badgeHeight = 24;

  late TextStyle _style = const TextStyle(fontSize: 12);

  ({PrototypeFlow flow, Rect rect, TextPainter label}) _badge(
    PrototypeFlow flow,
    Shape board,
  ) {
    final label = TextPainter(
      text: TextSpan(text: flow.name, style: _style),
      textDirection: TextDirection.ltr,
      maxLines: 1,
      ellipsis: '…',
    )..layout(maxWidth: 200);
    // Above the name of the board.
    final corner = camera.toScreen(board.selrect.topLeft) - const Offset(0, 50);
    return (
      flow: flow,
      rect: corner & Size(label.width + 32, _badgeHeight),
      label: label,
    );
  }

  /// How large the hit areas are depends on [reach].
  PrototypeHit? hitAt(Offset point, {required double reach}) {
    for (final badge in _badges) {
      if (badge.rect.contains(point)) return FlowHit(badge.flow.board);
    }
    for (final handle in _handles) {
      if ((handle.at - point).distance <= _markerRadius + reach / 2) {
        return LinkHit(handle.shapeId, null);
      }
    }
    for (final link in [..._selected.reversed, ..._others.reversed]) {
      if ((link.to - point).distance <= _markerRadius &&
              (link.boardId == null || selection.contains(link.shapeId)) ||
          link.distanceTo(point) <= reach) {
        return LinkHit(link.shapeId, link.index);
      }
    }
    for (final overlay in _overlays.reversed) {
      if (overlay.rect.contains(point)) {
        return OverlayHit(overlay.shapeId, overlay.index);
      }
    }
    return null;
  }

  // --- Drawing --------------------------------------------------------------

  void paint(Canvas canvas, PpTheme theme) {
    final colors = theme.colors;
    _style = theme.type.bodySmall;
    for (final link in _others) {
      final color = selection.contains(link.boardId)
          ? colors.accentQuaternary
          : colors.foregroundSecondary;
      _line(canvas, link, color);
      if (link.boardId == null) _marker(canvas, link, color, colors);
    }
    for (final overlay in _overlays) {
      _overlay(canvas, overlay.rect, colors);
    }
    final accent = colors.accentTertiary;
    final draft = editor.draft;
    final from = page[draft?.shapeId ?? ''];
    for (final link in [
      ..._selected,
      if (draft != null && from != null)
        if (page[draft.boardId ?? ''] case final board?)
          _toBoard(from, board, index: null, action: 'navigate')
        else
          _toPoint(
            from,
            camera.toScreen(draft.to),
            index: null,
            action: 'navigate',
          ),
    ]) {
      _line(canvas, link, accent);
      if (page[link.boardId ?? ''] case final board?) {
        canvas.drawRect(
          _onScreen(board.selrect),
          Paint()
            ..style = PaintingStyle.stroke
            ..strokeWidth = 2
            ..color = accent,
        );
      }
      canvas.drawCircle(link.from, 4, Paint()..color = accent);
      _marker(canvas, link, accent, colors);
    }
    for (final handle in _handles) {
      _symbol(canvas, handle.at, accent, 'navigate', right: true, colors);
    }
    for (final badge in _badges) {
      _paintBadge(canvas, badge, colors);
    }
  }

  static void _line(Canvas canvas, _Link link, Color color) => canvas.drawPath(
    link.path,
    Paint()
      ..style = PaintingStyle.stroke
      ..strokeWidth = 2
      ..color = color,
  );

  static void _marker(
    Canvas canvas,
    _Link link,
    Color color,
    PpColors colors,
  ) => _symbol(
    canvas,
    link.to,
    color,
    link.action,
    right: link.entersLeft,
    colors,
  );

  /// Circle with the sign of the action.
  static void _symbol(
    Canvas canvas,
    Offset at,
    Color color,
    String action,
    PpColors colors, {
    required bool right,
  }) {
    canvas.drawCircle(at, _markerRadius, Paint()..color = color);
    final pen = Paint()
      ..style = PaintingStyle.stroke
      ..strokeWidth = 2
      ..color = colors.staticWhite;
    Path lines(List<List<double>> parts) {
      final path = Path();
      for (final part in parts) {
        path.moveTo(at.dx + part[0], at.dy + part[1]);
        for (var i = 2; i < part.length; i += 2) {
          path.lineTo(at.dx + part[i], at.dy + part[i + 1]);
        }
      }
      return path;
    }

    // Forwards or back, depending on where the line comes from.
    List<List<double>> arrow(double way) => [
      [-6.5 * way, 0, 5.5 * way, 0],
      [-0.5 * way, -6.5, 6 * way, 0, -0.5 * way, 6.5],
    ];
    canvas.drawPath(
      lines(switch (action) {
        'open-overlay' || 'toggle-overlay' => const [
          [-5, -5, 2, -5, 2, 2, -5, 2, -5, -5],
          [2, -2, 5.5, -2, 5.5, 5, -1.5, 5, -1.5, 2.5],
        ],
        'close-overlay' => const [
          [-5, -5, 5, 5],
          [-5, 5, 5, -5],
        ],
        'open-url' => const [
          [1, -5, 3, -7, 7, -3, 1, 3, -1, 1],
          [-1, 5, -3, 7, -7, 3, -1, -3, 1, -1],
        ],
        'prev-screen' => arrow(right ? -1 : 1),
        _ => arrow(right ? 1 : -1),
      }),
      pen,
    );
  }

  static void _overlay(Canvas canvas, Rect rect, PpColors colors) {
    canvas.drawRect(rect, Paint()..color = const Color(0x80000000));
    final pen = Paint()
      ..style = PaintingStyle.stroke
      ..color = colors.accentTertiary;
    canvas
      ..drawRect(rect, pen)
      ..drawLine(rect.topLeft, rect.bottomRight, pen)
      ..drawLine(rect.bottomLeft, rect.topRight, pen)
      ..drawCircle(rect.center, 8, Paint()..color = colors.accentTertiary);
  }

  void _paintBadge(
    Canvas canvas,
    ({PrototypeFlow flow, Rect rect, TextPainter label}) badge,
    PpColors colors,
  ) {
    final active = selection.contains(badge.flow.board);
    final rect = badge.rect;
    final color = active ? colors.accentPrimary : colors.foregroundSecondary;
    canvas.drawRRect(
      RRect.fromRectAndRadius(rect, const Radius.circular(6)),
      Paint()
        ..color = active
            ? colors.backgroundQuaternary
            : colors.backgroundTertiary,
    );
    final at = rect.centerLeft + const Offset(9, 0);
    canvas.drawPath(
      Path()
        ..moveTo(at.dx, at.dy - 4.5)
        ..lineTo(at.dx + 7, at.dy)
        ..lineTo(at.dx, at.dy + 4.5)
        ..close(),
      Paint()
        ..style = PaintingStyle.stroke
        ..strokeJoin = StrokeJoin.round
        ..color = color,
    );
    badge.label.text = TextSpan(
      text: badge.flow.name,
      style: _style.copyWith(color: color),
    );
    badge.label
      ..layout(maxWidth: 200)
      ..paint(
        canvas,
        Offset(rect.left + 24, rect.center.dy - badge.label.height / 2),
      );
  }

  void dispose() {
    for (final badge in _badges) {
      badge.label.dispose();
    }
  }
}

/// Draws [PrototypeOverlay] above the canvas.
class PrototypePainter extends CustomPainter {
  PrototypePainter({
    required this.page,
    required this.selection,
    required this.editor,
    required this.camera,
    required this.theme,
  }) : super(repaint: camera);

  final PenpotPage page;
  final Set<String> selection;
  final PrototypeEditor editor;
  final ValueListenable<Camera> camera;
  final PpTheme theme;

  @override
  void paint(Canvas canvas, Size size) {
    canvas.clipRect(Offset.zero & size);
    PrototypeOverlay(
        page: page,
        selection: selection,
        editor: editor,
        camera: camera.value,
      )
      ..paint(canvas, theme)
      ..dispose();
  }

  @override
  bool shouldRepaint(PrototypePainter oldDelegate) => true;
}
