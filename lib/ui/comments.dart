import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter/gestures.dart';
import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';

import '../editor/editor_controller.dart';
import '../editor/shape_factory.dart';
import '../format/json_utils.dart';
import '../l10n/l10n.dart';
import '../model/document.dart';
import '../model/shape.dart';
import '../online/comment_desk.dart';
import '../online/comments.dart';
import '../platform/links.dart';
import '../render/camera.dart';
import 'canvas_menu.dart';
import 'controls.dart';
import 'dialogs.dart';
import 'theme.dart';
import 'workspace_header.dart';

/// Width of the thread on the canvas.
const double _cardWidth = 284;

/// Diameter of a bubble.
const double _bubble = 32;

enum _Mood { read, unread, resolved }

_Mood _moodOf(CommentThread thread) => thread.isResolved
    ? _Mood.resolved
    : thread.unread > 0
    ? _Mood.unread
    : _Mood.read;

/// Round picture of a person, without one their initials. [label] is there
/// instead for several.
class _Avatar extends StatelessWidget {
  const _Avatar({
    required this.desk,
    this.person,
    this.label,
    this.size = 24,
    this.mood = _Mood.read,
    this.isGhost = false,
  });

  final PersonPhotos desk;
  final CommentPerson? person;
  final String? label;
  final double size;
  final _Mood mood;

  /// Placeholder while the bubbles of a group are fanned out.
  final bool isGhost;

  @override
  Widget build(BuildContext context) {
    final PpTheme(:colors, :type) = PpTheme.of(context);
    final person = this.person;
    // Who it is stands beside it or in the label of the bubble.
    final letters = ExcludeSemantics(
      child: Center(
        child: Text(
          label ?? person?.initials ?? '',
          style: type.bodySmall.copyWith(
            fontSize: label == null ? size * 0.4 : 12,
            height: 1,
            color: label == null ? colors.staticWhite : null,
          ),
        ),
      ),
    );
    return Container(
      width: size,
      height: size,
      decoration: BoxDecoration(
        shape: BoxShape.circle,
        color: isGhost
            ? colors.backgroundPrimary
            : label == null
            ? colors.staticBlack
            : colors.backgroundQuaternary,
      ),
      foregroundDecoration: BoxDecoration(
        shape: BoxShape.circle,
        color: mood == _Mood.resolved ? const Color(0x80000000) : null,
        border: Border.all(
          color: mood == _Mood.unread
              ? colors.accentPrimary
              : colors.backgroundTertiary,
          width: 2,
        ),
      ),
      child: person?.photoId == null
          ? letters
          : FutureBuilder<Uint8List?>(
              future: desk.photoOf(person!),
              builder: (context, photo) => switch (photo.data) {
                final bytes? => ClipOval(
                  child: Image.memory(
                    bytes,
                    fit: BoxFit.cover,
                    gaplessPlayback: true,
                    errorBuilder: (_, _, _) => letters,
                  ),
                ),
                null => letters,
              },
            ),
    );
  }
}

/// Text of a comment with mentions and links.
class _Body extends StatefulWidget {
  const _Body(this.content);

  final String content;

  @override
  State<_Body> createState() => _BodyState();
}

class _BodyState extends State<_Body> {
  final List<TapGestureRecognizer> _links = [];

  void _forget() {
    for (final link in _links) {
      link.dispose();
    }
    _links.clear();
  }

  @override
  void dispose() {
    _forget();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    _forget();
    final PpTheme(:colors, :type) = PpTheme.of(context);
    TapGestureRecognizer link(String url) {
      final link = TapGestureRecognizer()
        ..onTap = () => unawaited(openLink(url));
      _links.add(link);
      return link;
    }

    return Text.rich(
      TextSpan(
        children: [
          for (final (:text, :kind) in CommentText.partsOf(widget.content))
            switch (kind) {
              null => TextSpan(text: text),
              CommentPartKind.mention => TextSpan(
                text: text,
                style: TextStyle(color: colors.accentPrimary),
              ),
              CommentPartKind.link => TextSpan(
                text: text,
                mouseCursor: SystemMouseCursors.click,
                recognizer: link(text),
                style: TextStyle(
                  color: colors.accentPrimary,
                  decoration: TextDecoration.underline,
                  decorationColor: colors.accentPrimary,
                ),
              ),
            },
        ],
      ),
      style: type.bodySmall,
    );
  }
}

/// Round picture of [person] in lists.
class PersonAvatar extends StatelessWidget {
  const PersonAvatar({super.key, required this.desk, required this.person});

  final CommentDesk desk;
  final CommentPerson? person;

  @override
  Widget build(BuildContext context) => _Avatar(desk: desk, person: person);
}

/// Name and time beside the picture.
class _Author extends StatelessWidget {
  const _Author({
    required this.desk,
    required this.person,
    required this.time,
    this.size = 24,
    this.mood = _Mood.read,
    this.trailing,
  });

  final PersonPhotos desk;
  final CommentPerson person;
  final DateTime time;
  final double size;
  final _Mood mood;
  final Widget? trailing;

  @override
  Widget build(BuildContext context) {
    final type = PpTheme.of(context).type;
    return Row(
      spacing: Sp.s,
      children: [
        _Avatar(desk: desk, person: person, size: size, mood: mood),
        Expanded(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                person.name,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: type.bodySmall,
              ),
              Text(
                L10n.ago(time),
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: type.bodySmallMuted,
              ),
            ],
          ),
        ),
        ?trailing,
      ],
    );
  }
}

/// A thread at a glance, `comment-info*` in Penpot.
class _Summary extends StatelessWidget {
  const _Summary({required this.desk, required this.thread});

  final PersonPhotos desk;
  final CommentThread thread;

  @override
  Widget build(BuildContext context) {
    final PpTheme(:colors, :type) = PpTheme.of(context);
    final replies = thread.count - 1;
    final unread = thread.unreadReplies;
    return Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      spacing: Sp.s,
      children: [
        _Author(
          desk: desk,
          person: thread.owner,
          time: thread.modified,
          size: _bubble,
          mood: _moodOf(thread),
        ),
        _Body(thread.content),
        if (replies > 0)
          Row(
            spacing: Sp.s,
            children: [
              Text(
                replies == 1 ? tr('1 reply') : tr('{0} replies', [replies]),
                style: type.bodySmallMuted,
              ),
              if (unread > 0)
                Text(
                  unread == 1
                      ? tr('1 new reply')
                      : tr('{0} new replies', [unread]),
                  style: type.bodySmall.copyWith(color: colors.accentPrimary),
                ),
            ],
          ),
      ],
    );
  }
}

/// The same outside a file.
class ThreadSummary extends StatelessWidget {
  const ThreadSummary({super.key, required this.photos, required this.thread});

  final PersonPhotos photos;
  final CommentThread thread;

  @override
  Widget build(BuildContext context) => _Summary(desk: photos, thread: thread);
}

// --- Writing ----------------------------------------------------------------

/// Highlights those mentioned in the text.
class _MentionController extends TextEditingController {
  _MentionController(String content) : super(text: '') {
    final (text, people) = CommentText.editable(content);
    this.text = text;
    this.people.addAll(people);
  }

  /// Names → identifiers.
  final Map<String, String> people = {};
  Color accent = const Color(0xFF7EFFF5);

  String get content => CommentText.encoded(text, people);

  @override
  TextSpan buildTextSpan({
    required BuildContext context,
    TextStyle? style,
    required bool withComposing,
  }) {
    if (people.isEmpty) {
      return super.buildTextSpan(
        context: context,
        style: style,
        withComposing: withComposing,
      );
    }
    final spans = <TextSpan>[];
    var at = 0;
    for (final match in CommentText.mentionsOf(people.keys).allMatches(text)) {
      spans
        ..add(TextSpan(text: text.substring(at, match.start)))
        ..add(TextSpan(text: match[0], style: TextStyle(color: accent)));
      at = match.end;
    }
    spans.add(TextSpan(text: text.substring(at)));
    return TextSpan(style: style, children: spans);
  }
}

/// Field for a comment, the buttons below it. After an `@`, it offers whom one
/// can mention.
class _Form extends StatefulWidget {
  const _Form({
    super.key,
    required this.desk,
    required this.onSubmit,
    required this.onEscape,
    this.onCancel,
    this.content = '',
    this.hint = '',
  });

  final CommentDesk desk;

  /// The field only becomes empty after `true`.
  final Future<bool> Function(String content) onSubmit;
  final VoidCallback onEscape;

  /// Without it there is no button for canceling.
  final VoidCallback? onCancel;
  final String content;
  final String hint;

  @override
  State<_Form> createState() => _FormState();
}

class _FormState extends State<_Form> {
  late final _MentionController _text = _MentionController(widget.content)
    ..addListener(_onText);
  final FocusNode _focus = FocusNode(debugLabel: 'Comment');
  bool _isSending = false;

  /// What comes after the `@` that is being written.
  String? _search;
  int _picked = 0;

  static final RegExp _open = RegExp(
    r'(?<![\p{L}\p{N}_])@([\p{L}\p{N}_]*)$',
    unicode: true,
  );

  @override
  void initState() {
    super.initState();
    _focus.addListener(_onText);
  }

  @override
  void dispose() {
    _text.dispose();
    _focus.dispose();
    super.dispose();
  }

  void _onText() {
    final cursor = _text.selection;
    final match = cursor.isValid && cursor.isCollapsed
        ? _open.firstMatch(_text.text.substring(0, cursor.start))
        : null;
    setState(() {
      if (match?[1] != _search) _picked = 0;
      _search = match?[1];
    });
  }

  List<CommentPerson> get _found {
    final search = _search?.toLowerCase();
    if (search == null) return const [];
    return [
      for (final person in widget.desk.members)
        if (person.name.toLowerCase().contains(search) ||
            person.email.toLowerCase().contains(search))
          person,
    ].take(4).toList();
  }

  /// Puts [person] in the place of the unfinished name.
  void _mention(CommentPerson person) {
    final cursor = _text.selection.start;
    final start = cursor - _search!.length - 1;
    // Square and round brackets delimit the mention in the text.
    final name = person.name.replaceAll(RegExp(r'[\[\]()]'), '');
    _text.people[name] = person.id;
    final before = '${_text.text.substring(0, start)}@$name ';
    _text.value = TextEditingValue(
      text: before + _text.text.substring(cursor),
      selection: TextSelection.collapsed(offset: before.length),
    );
    _focus.requestFocus();
  }

  /// The button starts a mention or cancels it.
  void _insertAt() {
    final text = _text.text;
    if (_search != null) {
      final cursor = _text.selection.start;
      final start = cursor - _search!.length - 1;
      _text.value = TextEditingValue(
        text: text.replaceRange(start, cursor, ''),
        selection: TextSelection.collapsed(offset: start),
      );
      return;
    }
    final at = _text.selection.isValid ? _text.selection.end : text.length;
    final before = text.substring(0, at);
    final sign = before.isEmpty || before.endsWith(' ') || before.endsWith('\n')
        ? '@'
        : ' @';
    _text.value = TextEditingValue(
      text: before + sign + text.substring(at),
      selection: TextSelection.collapsed(offset: at + sign.length),
    );
    _focus.requestFocus();
  }

  bool get _isTooLong => _text.content.length > CommentText.maxLength;

  bool get _isReady =>
      !_isSending && _text.text.trim().isNotEmpty && !_isTooLong;

  Future<void> _submit() async {
    if (!_isReady) return;
    setState(() => _isSending = true);
    final done = await widget.onSubmit(_text.content);
    if (!mounted) return;
    setState(() => _isSending = false);
    if (done) _text.clear();
  }

  @override
  Widget build(BuildContext context) {
    final PpTheme(:colors, :type) = PpTheme.of(context);
    _text.accent = colors.accentPrimary;
    final found = _found;
    final picked = found.isEmpty ? 0 : _picked.clamp(0, found.length - 1);
    void pick(int step) => setState(
      () => _picked = (picked + step).clamp(0, found.length - 1),
    );
    return Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      spacing: Sp.s,
      children: [
        Container(
          decoration: BoxDecoration(
            color: colors.backgroundTertiary,
            borderRadius: BorderRadius.circular(8),
            border: Border.all(
              color: _focus.hasFocus
                  ? colors.accentPrimary
                  : colors.backgroundTertiary,
            ),
          ),
          child: PpTextArea(
            controller: _text,
            focusNode: _focus,
            maxLength: CommentText.maxLength,
            minHeight: 34,
            maxHeight: 132,
            padding: const EdgeInsets.all(Sp.s),
            hint: widget.hint,
            commits: false,
            onDone: () => unawaited(_submit()),
            onCancel: _search == null
                ? widget.onEscape
                : () => setState(() => _search = null),
            bindings: {
              if (found.isNotEmpty) ...{
                const SingleActivator(LogicalKeyboardKey.enter): () =>
                    _mention(found[picked]),
                const SingleActivator(LogicalKeyboardKey.arrowDown): () =>
                    pick(1),
                const SingleActivator(LogicalKeyboardKey.arrowUp): () =>
                    pick(-1),
              },
            },
          ),
        ),
        if (_isTooLong)
          Text(
            tr('Character limit exceeded'),
            style: type.bodySmall.copyWith(color: colors.foregroundError),
          ),
        Row(
          spacing: Sp.s,
          children: [
            PpIconButton(
              icon: 'at',
              label: tr('Mention'),
              active: _search != null,
              onTap: _insertAt,
            ),
            const Spacer(),
            if (widget.onCancel case final onCancel?)
              PpButton(label: tr('Cancel'), onTap: onCancel),
            PpButton(
              label: tr('Post'),
              primary: true,
              onTap: _isReady ? _submit : null,
            ),
          ],
        ),
        if (_search != null)
          Container(
            padding: const EdgeInsets.symmetric(vertical: Sp.xxs),
            decoration: BoxDecoration(
              color: colors.backgroundTertiary,
              borderRadius: BorderRadius.circular(8),
            ),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                if (found.isEmpty)
                  Padding(
                    padding: const EdgeInsets.all(Sp.s),
                    child: Text(
                      tr('No people found for @{0}', [_search]),
                      style: type.bodySmallMuted,
                    ),
                  ),
                for (final (index, person) in found.indexed)
                  _person(person, isPicked: index == picked),
              ],
            ),
          ),
      ],
    );
  }

  Widget _person(CommentPerson person, {required bool isPicked}) {
    final PpTheme(:colors, :type) = PpTheme.of(context);
    return Hover(
      cursor: SystemMouseCursors.click,
      builder: (context, hovered) => GestureDetector(
        behavior: HitTestBehavior.opaque,
        onTap: () => _mention(person),
        child: Container(
          margin: const EdgeInsets.symmetric(horizontal: Sp.s, vertical: 2),
          padding: const EdgeInsets.all(Sp.xs),
          decoration: BoxDecoration(
            color: hovered || isPicked ? colors.backgroundQuaternary : null,
            borderRadius: BorderRadius.circular(8),
            border: Border.all(
              color: isPicked
                  ? colors.accentPrimaryMuted
                  : const Color(0x00000000),
            ),
          ),
          child: Row(
            spacing: Sp.s,
            children: [
              _Avatar(desk: widget.desk, person: person, size: 28),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      person.name,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: type.bodySmall,
                    ),
                    Text(
                      person.email,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: type.bodySmallMuted,
                    ),
                  ],
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

// --- On the canvas ----------------------------------------------------------

/// Bubbles and the open thread above the canvas, `comments-layer*` in Penpot.
class CommentLayer extends StatefulWidget {
  const CommentLayer({
    super.key,
    required this.controller,
    required this.desk,
    required this.onDone,
    this.origin = Offset.zero,
    this.camera,
    this.board,
  });

  final EditorController controller;
  final CommentDesk desk;

  /// Visible part, if it is not that of the canvas.
  final ValueListenable<Camera>? camera;

  /// Only shows what is on this board, and leaves it there. This is how it is
  /// in the prototype viewer.
  final Shape? board;

  /// Corner of this area on the canvas, the rulers are beside it.
  final Offset origin;

  /// Nothing is open any more, the keys belong to the canvas again.
  final VoidCallback onDone;

  @override
  State<CommentLayer> createState() => _CommentLayerState();
}

class _CommentLayerState extends State<CommentLayer> {
  String? _hovered;

  /// Bubble that is being dragged, and how far.
  String? _dragged;
  Offset _drag = Offset.zero;

  CommentDesk get _desk => widget.desk;

  ValueListenable<Camera> get _camera =>
      widget.camera ?? widget.controller.camera;
  Camera? _lastCamera;

  @override
  void initState() {
    super.initState();
    _lastCamera = _camera.value;
    _camera.addListener(_onCamera);
  }

  @override
  void dispose() {
    _camera.removeListener(_onCamera);
    super.dispose();
  }

  /// Every movement closes a fanned-out group again.
  void _onCamera() {
    if (identical(_lastCamera, _camera.value)) return;
    _lastCamera = _camera.value;
    if (_desk.expanded.isNotEmpty) _desk.collapse();
  }

  void _close() {
    _desk.close();
    widget.onDone();
  }

  @override
  Widget build(BuildContext context) => LayoutBuilder(
    builder: (context, constraints) => ListenableBuilder(
      listenable: Listenable.merge([_camera, _desk]),
      builder: (context, _) {
        final page = widget.controller.page;
        if (page == null) return const SizedBox.shrink();
        return ClipRect(
          child: Stack(
            fit: StackFit.expand,
            children: _children(page, constraints.biggest),
          ),
        );
      },
    ),
  );

  List<Widget> _children(PenpotPage page, Size size) {
    final shown = _camera.value;
    final camera = Camera(
      pan: shown.pan - widget.origin,
      zoom: shown.zoom,
    );
    Offset placeOf(CommentThread thread) => _desk.placeOn(page, thread);
    final bubbles = <Widget>[];
    CommentThread? hovered;
    Offset hoveredAt = Offset.zero;
    void bubble(CommentThread thread, Offset at) {
      final isDragged = thread.id == _dragged;
      final place = isDragged ? at + _drag : at;
      if (thread.id == _hovered && !isDragged) {
        hovered = thread;
        hoveredAt = place;
        return;
      }
      bubbles.add(_threadBubble(thread, place));
    }

    final board = widget.board;
    for (final group in CommentDesk.grouped(
      board == null
          ? _desk.onPage
          : _desk.onPage.where((thread) => _desk.isOn(board, page, thread)),
      camera.zoom,
      placeOf,
    )) {
      final center =
          group.map(placeOf).reduce((a, b) => a + b) / group.length.toDouble();
      final at = camera.toScreen(center);
      if (group.length == 1) {
        bubble(group.single, at);
      } else if (group.every((t) => _desk.expanded.contains(t.id))) {
        bubbles.add(
          _positioned(
            at,
            Opacity(
              opacity: 0.6,
              child: _Avatar(
                desk: _desk,
                label: '${group.length}',
                size: _bubble,
                isGhost: true,
              ),
            ),
          ),
        );
        final sorted = [...group]..sort((a, b) => a.number - b.number);
        for (final (index, thread) in sorted.indexed) {
          bubble(thread, at + CommentDesk.ringOffset(index));
        }
      } else {
        bubbles.add(_groupBubble(group, at));
      }
    }
    final open = _desk.open;
    return [
      ...bubbles,
      if (hovered case final thread?) ...[
        if (thread.id != open?.id) _preview(thread, hoveredAt),
        _threadBubble(thread, hoveredAt),
      ],
      if (open != null &&
          open.pageId == page.id &&
          (board == null || _desk.isOn(board, page, open)) &&
          _desk.commentsOf(open).isNotEmpty)
        _card(
          size,
          camera.toScreen(placeOf(open)),
          _Conversation(
            key: ValueKey(open.id),
            desk: _desk,
            thread: open,
            onClose: _close,
          ),
        ),
      if (_desk.draft case final draft?) ...[
        _positioned(
          camera.toScreen(draft),
          _Avatar(desk: _desk, person: _desk.me, size: _bubble),
        ),
        _card(
          size,
          camera.toScreen(draft),
          _Form(
            // A click elsewhere takes the text along.
            key: ValueKey(tr('Draft')),
            desk: _desk,
            hint: tr('Write new comment'),
            onSubmit: _desk.submitDraft,
            onEscape: _close,
            onCancel: _close,
          ),
        ),
      ],
    ];
  }

  Widget _positioned(Offset at, Widget child, {Key? key}) => Positioned(
    key: key,
    left: (at.dx - _bubble / 2).floorToDouble(),
    top: (at.dy - _bubble / 2).floorToDouble(),
    child: child,
  );

  Widget _groupBubble(List<CommentThread> group, Offset at) => _positioned(
    at,
    Semantics(
      container: true,
      button: true,
      label: tr('{0} comments', [group.length]),
      child: MouseRegion(
        cursor: SystemMouseCursors.click,
        child: GestureDetector(
          onTap: () => _desk.expand(group),
          child: _Avatar(
            desk: _desk,
            label: '${group.length}',
            size: _bubble,
            mood: group.any((thread) => thread.unread > 0)
                ? _Mood.unread
                : _Mood.read,
          ),
        ),
      ),
    ),
  );

  Widget _threadBubble(CommentThread thread, Offset at) {
    void hover(String? id) => setState(() => _hovered = id);
    // More than one movement arrives between two frames.
    final drawn = _dragged == thread.id ? _drag : Offset.zero;
    return _positioned(
      at,
      // When dragging and pointing it changes the layer and still stays the
      // same.
      key: ValueKey(thread.id),
      Semantics(
        container: true,
        button: true,
        label: tr('Comment {0}', [thread.number]),
        child: MouseRegion(
          cursor: _dragged == null
              ? SystemMouseCursors.click
              : SystemMouseCursors.grabbing,
          onEnter: (_) => hover(thread.id),
          onExit: (_) {
            if (_hovered == thread.id) hover(null);
          },
          child: GestureDetector(
            behavior: HitTestBehavior.opaque,
            dragStartBehavior: DragStartBehavior.down,
            onTap: () {
              hover(null);
              if (_desk.open?.id == thread.id) {
                _close();
              } else {
                unawaited(_desk.show(thread));
              }
            },
            onPanStart: widget.board != null
                ? null
                : (_) => setState(() {
                    _dragged = thread.id;
                    _drag = Offset.zero;
                    if (_desk.open != null) _desk.close();
                  }),
            onPanUpdate: (details) => setState(() => _drag += details.delta),
            onPanCancel: () => setState(() => _dragged = null),
            onPanEnd: (_) {
              if (_dragged == null) return;
              final to = _camera.value.toWorld(
                at + _drag - drawn + widget.origin,
              );
              setState(() => _dragged = null);
              unawaited(_desk.move(thread, to));
            },
            child: _Avatar(
              desk: _desk,
              person: thread.owner,
              size: _bubble,
              mood: _moodOf(thread),
            ),
          ),
        ),
      ),
    );
  }

  /// Appears under the pointer, its picture lies exactly on that of the bubble.
  Widget _preview(CommentThread thread, Offset at) => Positioned(
    left: (at.dx - _bubble / 2).floorToDouble() - Sp.m - 2,
    top: (at.dy - _bubble / 2).floorToDouble() - Sp.s - 2,
    width: _cardWidth,
    child: IgnorePointer(
      child: _box(_Summary(desk: _desk, thread: thread)),
    ),
  );

  Widget _box(Widget child) {
    final colors = PpTheme.of(context).colors;
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: Sp.m, vertical: Sp.s),
      decoration: BoxDecoration(
        color: colors.backgroundPrimary,
        borderRadius: BorderRadius.circular(8),
        border: Border.all(color: colors.backgroundQuaternary, width: 2),
      ),
      child: child,
    );
  }

  /// Box next to the position [at], on the side where there is room.
  Widget _card(Size size, Offset at, Widget child) {
    const margin = 24.0;
    final isLeft = at.dx + _cardWidth + margin >= size.width;
    final isAbove = at.dy >= size.height / 2;
    return Positioned(
      left: isLeft ? null : at.dx + margin,
      right: isLeft ? size.width - at.dx + margin : null,
      top: isAbove ? null : at.dy - margin,
      bottom: isAbove ? size.height - at.dy - margin : null,
      width: _cardWidth,
      child: ConstrainedBox(
        constraints: BoxConstraints(maxHeight: size.height / 2),
        child: MouseRegion(
          cursor: SystemMouseCursors.basic,
          child: GestureDetector(
            behavior: HitTestBehavior.opaque,
            onTap: () {},
            child: _box(child),
          ),
        ),
      ),
    );
  }
}

/// Open thread, `comment-floating-thread*` in Penpot.
class _Conversation extends StatefulWidget {
  const _Conversation({
    super.key,
    required this.desk,
    required this.thread,
    required this.onClose,
  });

  final CommentDesk desk;
  final CommentThread thread;
  final VoidCallback onClose;

  @override
  State<_Conversation> createState() => _ConversationState();
}

class _ConversationState extends State<_Conversation> {
  /// Comment that is being edited.
  String? _edited;

  CommentDesk get _desk => widget.desk;
  CommentThread get _thread => widget.thread;

  bool _isMine(CommentPerson person) => person.id == _desk.me?.id;

  Future<void> _deleteThread() async {
    final agreed = await askToDelete(
      context,
      title: tr('Delete conversation'),
      text:
          tr(
            'Are you sure you want to delete this conversation? All comments '
            'in this thread will be deleted.',
          ),
    );
    if (!agreed) return;
    await _desk.removeThread(_thread);
    widget.onClose();
  }

  @override
  Widget build(BuildContext context) {
    final type = PpTheme.of(context).type;
    final comments = _desk.commentsOf(_thread);
    return Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        SizedBox(
          height: kControlHeight,
          child: Row(
            children: [
              Text(tr('Comment '), style: type.bodySmall),
              Text('#${_thread.number}', style: type.bodySmallMuted),
              const Spacer(),
              Semantics(
                container: true,
                checked: _thread.isResolved,
                label: tr('Resolved'),
                child: MouseRegion(
                  cursor: SystemMouseCursors.click,
                  child: GestureDetector(
                    behavior: HitTestBehavior.opaque,
                    onTap: () => _desk.resolve(
                      _thread,
                      isResolved: !_thread.isResolved,
                    ),
                    child: Padding(
                      padding: const EdgeInsets.all(Sp.s),
                      child: PpTick(value: _thread.isResolved),
                    ),
                  ),
                ),
              ),
              if (_isMine(_thread.owner))
                _options([MenuEntry(tr('Delete thread'), _deleteThread)]),
            ],
          ),
        ),
        const SizedBox(height: Sp.m),
        Flexible(
          child: SingleChildScrollView(
            padding: const EdgeInsets.only(bottom: Sp.l),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              spacing: Sp.l,
              children: [
                for (final (index, comment) in comments.indexed)
                  _comment(comment, isFirst: index == 0),
              ],
            ),
          ),
        ),
        _Form(
          desk: _desk,
          hint: tr('reply'),
          onSubmit: (content) => _desk.reply(_thread, content),
          onEscape: widget.onClose,
          onCancel: widget.onClose,
        ),
      ],
    );
  }

  Widget _options(List<MenuEntry> entries) => Builder(
    builder: (anchor) => PpIconButton(
      icon: 'menu',
      label: tr('Options'),
      onTap: () => openMenuBelow(anchor, entries),
    ),
  );

  Widget _comment(Comment comment, {required bool isFirst}) => Column(
    crossAxisAlignment: CrossAxisAlignment.stretch,
    spacing: Sp.s,
    children: [
      _Author(
        desk: _desk,
        person: comment.owner,
        time: comment.modified,
        trailing: _isMine(comment.owner)
            ? _options([
                MenuEntry(
                  tr('Edit'),
                  () => setState(() => _edited = comment.id),
                ),
                if (!isFirst)
                  MenuEntry(
                    tr('Delete comment'),
                    () => _desk.remove(_thread, comment),
                  ),
              ])
            : null,
      ),
      if (_edited == comment.id)
        _Form(
          key: ValueKey(comment.id),
          desk: _desk,
          content: comment.content,
          onSubmit: (content) async {
            final done = await _desk.edit(comment, content);
            if (done && mounted) setState(() => _edited = null);
            return done;
          },
          onEscape: () => setState(() => _edited = null),
          onCancel: () => setState(() => _edited = null),
        )
      else
        _Body(comment.content),
    ],
  );
}

// --- Bar --------------------------------------------------------------------

/// Which threads are visible.
List<MenuEntry> commentFilters(
  CommentDesk desk, {
  required ValueChanged<bool> onHidesResolved,
}) => [
  for (final scope in CommentScope.values)
    MenuEntry(
      scope.label,
      () => desk.scope = scope,
      checked: desk.scope == scope,
    ),
  MenuEntry(
    tr('Hide resolved comments'),
    () => onHidesResolved(!desk.hidesResolved),
    checked: desk.hidesResolved,
    gap: true,
  ),
];

/// All threads of the file in the right sidebar, `comments-sidebar*` in Penpot.
class CommentPanel extends StatelessWidget {
  const CommentPanel({
    super.key,
    required this.controller,
    required this.desk,
    required this.onOpen,
    required this.onHidesResolved,
    this.where,
  });

  final EditorController controller;
  final CommentDesk desk;
  final ValueChanged<CommentThread> onOpen;
  final ValueChanged<bool> onHidesResolved;

  /// Narrows down the list.
  final bool Function(CommentThread thread)? where;

  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: desk,
    builder: (context, _) {
      final threads = switch (where) {
        null => desk.visible,
        final test => desk.visible.where(test).toList(),
      };
      return Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          _filter(context),
          Expanded(
            child: threads.isEmpty
                ? _empty(context)
                : ListView(
                    padding: EdgeInsets.zero,
                    children: [
                      for (final thread in threads) _item(context, thread),
                    ],
                  ),
          ),
        ],
      );
    },
  );

  Widget _filter(BuildContext context) {
    final PpTheme(:colors, :type) = PpTheme.of(context);
    return Center(
      child: Builder(
        builder: (anchor) => Semantics(
          button: true,
          child: Hover(
            cursor: SystemMouseCursors.click,
            builder: (context, hovered) => GestureDetector(
              onTap: () => openMenuBelow(
                anchor,
                commentFilters(desk, onHidesResolved: onHidesResolved),
              ),
              child: Container(
                width: 256,
                height: kControlHeight,
                margin: const EdgeInsets.only(top: Sp.l, bottom: Sp.s),
                padding: const EdgeInsets.symmetric(horizontal: Sp.s),
                decoration: BoxDecoration(
                  color: hovered
                      ? colors.backgroundQuaternary
                      : colors.backgroundTertiary,
                  borderRadius: BorderRadius.circular(8),
                ),
                child: Row(
                  children: [
                    Expanded(
                      child: Text(
                        desk.scope.label,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: type.bodySmall,
                      ),
                    ),
                    const PpIcon.small('arrow-down'),
                  ],
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }

  Widget _item(BuildContext context, CommentThread thread) {
    final PpTheme(:colors, :type) = PpTheme.of(context);
    final page = controller.document?.pages
        .where((page) => page.id == thread.pageId)
        .firstOrNull;
    final board = thread.boardId == kRootId ? null : page?[thread.boardId];
    return Semantics(
      button: true,
      child: MouseRegion(
        cursor: SystemMouseCursors.click,
        child: GestureDetector(
          behavior: HitTestBehavior.opaque,
          onTap: () => onOpen(thread),
          child: Container(
            padding: const EdgeInsets.all(Sp.xl),
            decoration: BoxDecoration(
              border: Border(
                bottom: BorderSide(color: colors.backgroundQuaternary),
              ),
            ),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              spacing: Sp.s,
              children: [
                Text(
                  [
                    '#${thread.number}',
                    page?.name ?? thread.pageName,
                    ?board?.name,
                  ].join(' - '),
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: type.bodySmallMuted,
                ),
                _Summary(desk: desk, thread: thread),
              ],
            ),
          ),
        ),
      ),
    );
  }

  Widget _empty(BuildContext context) => Align(
    alignment: Alignment.topCenter,
    child: Padding(
      padding: const EdgeInsets.only(top: 32),
      child: SizedBox(
        width: 200,
        child: Column(
          mainAxisSize: MainAxisSize.min,
          spacing: Sp.m,
          children: [
            const PpIcon('comments'),
            Text(
              tr(
                "You're all caught up! New comment notifications will appear "
                'here.',
              ),
              textAlign: TextAlign.center,
              style: PpTheme.of(context).type.bodySmallMuted,
            ),
          ],
        ),
      ),
    ),
  );
}

/// Button at the top right, a dot stands for unread ones.
class CommentButton extends StatelessWidget {
  const CommentButton({
    super.key,
    required this.controller,
    required this.desk,
    required this.onTap,
  });

  final EditorController controller;
  final CommentDesk desk;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final colors = PpTheme.of(context).colors;
    return ListenableBuilder(
      listenable: desk,
      builder: (context, button) => Stack(
        children: [
          button!,
          if (desk.hasUnread)
            Positioned(
              top: Sp.xs,
              right: 0,
              child: IgnorePointer(
                child: Container(
                  width: Sp.s,
                  height: Sp.s,
                  decoration: BoxDecoration(
                    shape: BoxShape.circle,
                    color: colors.foregroundError,
                    border: Border.all(
                      color: colors.backgroundTertiary,
                      width: 2,
                    ),
                  ),
                ),
              ),
            ),
        ],
      ),
      child: PpIconButton(
        icon: 'comments',
        label: tr('Comments (C)'),
        width: Sp.xxl,
        active: controller.tool == EditorTool.comment,
        onTap: onTap,
      ),
    );
  }
}
