import 'dart:math' as math;
import 'dart:typed_data';

import 'package:flutter/widgets.dart';

import '../editor/editor_controller.dart';
import '../l10n/l10n.dart';
import '../model/path_data.dart';
import '../online/comment_desk.dart';
import '../online/live_room.dart';
import 'canvas_menu.dart';
import 'theme.dart';
import 'tooltip.dart';
import 'workspace_header.dart';

String _nameOf(CommentDesk desk, LivePerson person) =>
    desk.personWith(person.profileId)?.name ?? tr('Unknown');

/// Cursors of the others with their names, `viewport/presence.cljs` in Penpot.
class LiveCursors extends StatelessWidget {
  const LiveCursors({
    super.key,
    required this.controller,
    required this.room,
    required this.desk,
  });

  final EditorController controller;
  final LiveRoom room;
  final CommentDesk desk;

  @override
  Widget build(BuildContext context) => IgnorePointer(
    child: ListenableBuilder(
      listenable: Listenable.merge([
        controller,
        controller.camera,
        room,
        room.pointers,
        desk,
      ]),
      builder: (context, _) {
        final page = controller.page;
        if (page == null) return const SizedBox.shrink();
        final camera = controller.camera.value;
        return ClipRect(
          child: Stack(
            fit: StackFit.expand,
            clipBehavior: Clip.none,
            children: [
              for (final person in room.pointersOn(page.id))
                _cursor(context, person, camera.toScreen(person.point!)),
            ],
          ),
        );
      },
    ),
  );

  Widget _cursor(BuildContext context, LivePerson person, Offset at) {
    final PpTheme(:colors, :type) = PpTheme.of(context);
    final name = _nameOf(desk, person);
    return Positioned(
      key: ValueKey(person.session),
      left: at.dx,
      top: at.dy,
      child: Semantics(
        label: tr('Cursor of {0}', [name]),
        child: ExcludeSemantics(
          child: CustomPaint(
            painter: _CursorPainter(person.color),
            child: Transform.translate(
              offset: const Offset(16.7, -22.5),
              child: Container(
                height: 20,
                padding: const EdgeInsets.symmetric(horizontal: Sp.m),
                alignment: Alignment.center,
                decoration: BoxDecoration(
                  color: person.color,
                  borderRadius: BorderRadius.circular(4),
                ),
                child: Text(
                  name.characters.length > 16
                      ? '${name.characters.take(12)}...'
                      : name,
                  maxLines: 1,
                  style: type.bodySmall.copyWith(color: colors.staticWhite),
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}

class _CursorPainter extends CustomPainter {
  const _CursorPainter(this.color);

  final Color color;

  /// The pen from Penpot.
  static final Path _pen = PathData.parse(
    'M11.58,-0.47L11.47,-0.35L0.34,10.77L0.30,10.96L-0.46,'
    '15.52L4.29,14.72L15.53,3.47L11.58,-0.47ZL11.58,'
    '-0.47ZL11.58,-0.47ZM11.58,1.3C12.31,2.05,13.02,'
    '2.742,13.76,3.47L4.0053,13.23C3.27,12.50,2.55,'
    '11.78,1.82,11.05L11.58,1.30ZL11.58,1.30ZM1.37,12.15L2.90,'
    '13.68L1.67,13.89L1.165,13.39L1.37,12.15ZL1.37,12.15Z',
  ).toPath();

  @override
  void paint(Canvas canvas, Size size) =>
      canvas.drawPath(_pen, Paint()..color = color);

  @override
  bool shouldRepaint(_CursorPainter old) => old.color != color;
}

/// Who currently has the file open, `active-sessions*` in Penpot. A click tells
/// the names.
class LivePeople extends StatelessWidget {
  const LivePeople({super.key, required this.room, required this.desk});

  final LiveRoom room;
  final CommentDesk desk;

  static const double _size = 24;
  static const double _step = _size - Sp.xs;

  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: Listenable.merge([room, desk]),
    builder: (context, _) {
      if (!room.isConnected) return const SizedBox.shrink();
      final people = room.people;
      return LayoutBuilder(
        builder: (context, constraints) {
          final fits = ((constraints.maxWidth - _size) / _step).floor() + 1;
          final slots = math.max(1, math.min(3, fits));
          final shown = people.length <= slots
              ? people
              : people.take(slots - 1).toList();
          final rest = people.length - shown.length;
          final icons = [
            for (final person in shown) _face(context, person),
            if (rest > 0) _circle(context, Text('+$rest')),
          ];
          return PpTooltip(
            message: people.length == 1
                ? tr('Only you have the file open')
                : tr('{0} have the file open', [people.length]),
            child: Semantics(
              button: true,
              label: people.length == 1
                  ? tr('Only you have the file open')
                  : tr('{0} have the file open', [people.length]),
              child: GestureDetector(
                behavior: HitTestBehavior.opaque,
                onTap: () => openMenuBelow(context, [
                  for (final person in people)
                    MenuEntry(
                      person.profileId == null
                          ? tr('{0} (you)', [_nameOf(desk, person)])
                          : _nameOf(desk, person),
                      () {},
                    ),
                ]),
                child: ExcludeSemantics(
                  child: SizedBox(
                    width: _size + _step * (icons.length - 1),
                    height: _size,
                    child: Stack(
                      children: [
                        // The one in front is on the left.
                        for (final (index, icon)
                            in icons.indexed.toList().reversed)
                          Positioned(left: index * _step, child: icon),
                      ],
                    ),
                  ),
                ),
              ),
            ),
          );
        },
      );
    },
  );

  Widget _face(BuildContext context, LivePerson person) {
    final account = desk.personWith(person.profileId);
    final letters = Text(account?.initials ?? '');
    return _circle(
      context,
      account?.photoId == null
          ? letters
          : FutureBuilder<Uint8List?>(
              future: desk.photoOf(account!),
              builder: (context, photo) => switch (photo.data) {
                final bytes? => ClipOval(
                  child: Image.memory(
                    bytes,
                    width: _size,
                    height: _size,
                    fit: BoxFit.cover,
                    errorBuilder: (_, _, _) => letters,
                  ),
                ),
                null => letters,
              },
            ),
      color: person.color,
    );
  }

  Widget _circle(BuildContext context, Widget child, {Color? color}) {
    final PpTheme(:colors, :type) = PpTheme.of(context);
    return Container(
      width: _size,
      height: _size,
      alignment: Alignment.center,
      decoration: BoxDecoration(
        shape: BoxShape.circle,
        color: color ?? colors.accentPrimary,
      ),
      foregroundDecoration: BoxDecoration(
        shape: BoxShape.circle,
        border: Border.all(color: colors.backgroundSecondary, width: 2),
      ),
      child: DefaultTextStyle(
        style: type.bodySmall.copyWith(
          fontSize: 10,
          height: 1,
          color: color == null
              ? colors.backgroundSecondary
              : const Color(0xFF2E3434),
        ),
        child: child,
      ),
    );
  }
}
