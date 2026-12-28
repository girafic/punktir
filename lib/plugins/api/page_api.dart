import 'dart:async';
import 'dart:ui';

import '../../editor/shape_factory.dart';
import '../../format/json_utils.dart';
import '../../model/document.dart';
import '../../model/guide.dart';
import '../../model/interaction.dart';
import '../../model/shape.dart';
import '../../online/comments.dart';
import '../../online/remote_file.dart';
import 'checks.dart';
import 'plugin_api.dart';
import 'shape_api.dart';
import 'wire.dart';

/// Pages with their flows, guides and comments.
class PageApi extends ApiPart {
  PageApi(super.api);

  static PluginRef refTo(PenpotPage page) =>
      PluginRef('page', {'i': page.id, 'p': page.id, 'f': page.fileId});

  static PluginRef _on(PenpotPage page, String kind, String id) =>
      PluginRef(kind, {'i': id, 'p': page.id, 'f': page.fileId});

  // --- Reading ------------------------------------------------------------

  @override
  Object? read(PluginRef ref, String name) {
    if (ref.kind == 'commentThread') return _readThread(ref, name);
    if (ref.kind == 'comment') return _readComment(ref, name);
    final page = api.pageOf(ref);
    if (page == null) return null;
    switch (ref.kind) {
      case 'flow':
        if (name == 'page') return refTo(page);
        final flow = _flowOf(page, ref.id);
        if (flow == null) return null;
        return name == 'name'
            ? flow['name']
            : api.refOf('${flow['startingFrame']}', page);
      case 'rulerGuide':
        final guide = _guideOf(page, ref.id);
        if (guide == null) return null;
        return switch (name) {
          'orientation' => guide.isVertical ? 'vertical' : 'horizontal',
          'position' => guide.offset,
          'color' => guide.color,
          _ => guide.board == null ? null : api.refTo(page, guide.board!),
        };
    }
    return switch (name) {
      'id' => page.id,
      'name' => page.name,
      'background' => page.background ?? '#E8E9EA',
      'root' => api.refTo(page, page.root),
      'flows' => [
        for (final flow in flowsOf(page)) _on(page, 'flow', flow.id),
      ],
      'rulerGuides' => guidesOn(page),
      _ => ApiPart.unknown(ref, name),
    };
  }

  static Json? _flowOf(PenpotPage page, String id) =>
      asJson(asJson(page.meta['flows'])?[id]);

  static Guide? _guideOf(PenpotPage page, String id) =>
      guidesOf(page).where((guide) => guide.id == id).firstOrNull;

  /// Guides of the page or those of a board.
  List<PluginRef> guidesOn(PenpotPage page, {String? board}) => [
    for (final guide in guidesOf(page))
      if (guide.board?.id == board) _on(page, 'rulerGuide', guide.id),
  ];

  // --- Writing ------------------------------------------------------------

  @override
  void write(PluginRef ref, String name, Object? value) {
    if (ref.kind == 'commentThread') return _writeThread(ref, name, value);
    if (ref.kind == 'comment') return _writeComment(ref, name, value);
    final page = api.pageOf(ref);
    if (page == null) throw NotValid(name, 'Page not found');
    switch (ref.kind) {
      case 'flow':
        final patch = name == 'name'
            ? {'name': _needName(name, value)}
            : {'startingFrame': _needStart(name, page, value, ref.id)};
        api.needWrite(name);
        _editEntry(page, 'flows', ref.id, (flow) => {...?flow, ...patch});
      case 'rulerGuide':
        _writeGuide(ref, page, name, value);
      default:
        switch (name) {
          case 'name':
            final clean = _needName(name, value is String ? value.trim() : '');
            api.needWrite(name);
            api.change(
              () => editor.renamePage(api.document.pages.indexOf(page), clean),
            );
          case 'background':
            if (value is! String || parseHexColor(value) == null) {
              throw NotValid(name, value);
            }
            api.needWrite(name, on: ref);
            api.change(() => editor.setPageBackground(value));
          default:
            super.write(ref, name, value);
        }
    }
  }

  static String _needName(String code, Object? value) =>
      value is String && value.isNotEmpty ? value : throw NotValid(code, value);

  /// A board at which no other flow starts yet.
  String _needStart(String code, PenpotPage page, Object? value, String? own) {
    if (value is! PluginRef ||
        !value.isShape ||
        value.page != page.id ||
        value.file != page.fileId ||
        page[value.id]?.type != ShapeType.frame ||
        flowsOf(page).any((f) => f.board == value.id && f.id != own)) {
      throw NotValid(code, value);
    }
    return value.id;
  }

  /// Changes an entry in `flows` or `guides`, `null` removes it.
  void _editEntry(
    PenpotPage page,
    String key,
    String id,
    Json? Function(Json? entry) edit,
  ) => api.updatePage(page, (page) {
    final all = {...?asJson(page.meta[key])};
    final next = edit(asJson(all[id]));
    if (next == null) {
      all.remove(id);
    } else {
      all[id] = next;
    }
    return page.withChanges(meta: {...page.meta, key: all});
  });

  void _writeGuide(
    PluginRef ref,
    PenpotPage page,
    String name,
    Object? value,
  ) {
    final guide = _guideOf(page, ref.id);
    if (guide == null) throw NotValid(name, 'Guide not found');
    final Json patch;
    switch (name) {
      case 'board':
        if (value is! PluginRef || !value.isShape) {
          throw const NotValid('board', 'The board is not a shape proxy');
        }
        if (page[value.id]?.type != ShapeType.frame) {
          throw const NotValid('board', 'The shape is not a board');
        }
        patch = {'frameId': value.id};
      case 'position':
        if (!isSafeNumber(value)) {
          throw const NotValid('position', 'Not valid position');
        }
        final from = guide.position - guide.offset;
        patch = {'position': from + (value! as num)};
      case 'color':
        if (value is! String || parseHexColor(value) == null) {
          throw NotValid(name, value);
        }
        patch = {'color': value};
      default:
        return super.write(ref, name, value);
    }
    api.needWrite(name, on: ref);
    _editEntry(page, 'guides', ref.id, (entry) => {...?entry, ...patch});
  }

  // --- Guides -------------------------------------------------------------

  String needOrientation(String code, Object? value) =>
      value == 'vertical' || value == 'horizontal'
      ? '$value'
      : throw NotValid(
          code,
          "Orientation should be either 'vertical' or 'horizontal'",
        );

  PluginRef addGuide(
    PenpotPage page, {
    required bool vertical,
    required double position,
    String? board,
  }) {
    final id = newId();
    _editEntry(
      page,
      'guides',
      id,
      (_) => {
        'id': id,
        'axis': vertical ? 'x' : 'y',
        'position': plainNumber(position),
        'frameId': ?board,
      },
    );
    return _on(page, 'rulerGuide', id);
  }

  void removeGuide(
    PenpotPage page,
    Object? guide,
    String code, {
    required PluginRef on,
  }) {
    if (guide is! PluginRef || guide.kind != 'rulerGuide') {
      throw NotValid(code, 'Guide not provided');
    }
    api.needWrite(code, on: on);
    _editEntry(page, 'guides', guide.id, (_) => null);
  }

  // --- Methods ------------------------------------------------------------

  @override
  Object? call(PluginRef ref, String name, List<Object?> arguments) {
    Object? arg(int index) => arguments.elementAtOrNull(index);
    if (ref.kind == 'commentThread') return _callThread(ref, name, arg(0));
    if (ref.kind == 'comment') return _removeComment(ref);
    final page = api.pageOf(ref);
    if (page == null) throw NotValid(name, 'Page not found');
    if (PluginApi.isDataCall(name)) {
      return api.pluginData(
        name,
        arguments,
        source: page.meta,
        check: api.needWrite,
        store: (data) => api.updatePage(
          page,
          (page) =>
              page.withChanges(meta: {...page.meta, 'pluginData': data}),
        ),
      );
    }
    switch (ref.kind) {
      case 'flow':
        api.needWrite(name);
        _editEntry(page, 'flows', ref.id, (_) => null);
        return undefined;
      case 'rulerGuide':
        api.needWrite(name, on: ref);
        _editEntry(page, 'guides', ref.id, (_) => null);
        return undefined;
    }
    switch (name) {
      case 'remove':
        api.needWrite(name);
        final own = api.document.pages.where((p) => p.fileId == page.fileId);
        if (own.length <= 1) {
          throw NotValid(name, 'Cannot remove the last page of the file');
        }
        api.change(() => editor.deletePages({page}));
      case 'getShapeById':
        final id = needText(name, arg(0));
        return api.refOf(id.toLowerCase(), page);
      case 'findShapes':
        return _find(page, asJson(arg(0)) ?? const {});
      case 'openPage':
        return api.context.openPage(ref);
      case 'createFlow':
        final title = _needName('createFlow-name', arg(0));
        final board = _needStart('createFlow-frame', page, arg(1), null);
        api.needWrite(name);
        final id = newId();
        _editEntry(
          page,
          'flows',
          id,
          (_) => {'id': id, 'name': title, 'startingFrame': board},
        );
        return _on(page, 'flow', id);
      case 'removeFlow':
        final flow = arg(0);
        if (flow is! PluginRef || flow.kind != 'flow') {
          throw NotValid('removeFlow-flow', flow);
        }
        api.needWrite(name);
        _editEntry(page, 'flows', flow.id, (_) => null);
      case 'addRulerGuide':
        if (!isSafeNumber(arg(1))) {
          throw NotValid(name, 'Value not a safe number');
        }
        final orientation = needOrientation(name, arg(0));
        final board = arg(2);
        if (board != null &&
            (board is! PluginRef ||
                board.page != page.id ||
                page[board.id]?.type != ShapeType.frame)) {
          throw NotValid(name, 'The shape is not a board');
        }
        api.needWrite(name, on: ref);
        return addGuide(
          page,
          vertical: orientation == 'vertical',
          position: (arg(1)! as num).toDouble(),
          board: (board as PluginRef?)?.id,
        );
      case 'removeRulerGuide':
        removeGuide(page, arg(0), name, on: ref);
      case 'addCommentThread':
        return _addThread(ref, arg(0), arg(1));
      case 'removeCommentThread':
        final thread = arg(0);
        if (thread is! PluginRef || thread.kind != 'commentThread') {
          throw NotValid(name, 'Comment thread not valid');
        }
        _needComments(name, write: true);
        return _removeThread(thread);
      case 'findCommentThreads':
        return _findThreads(ref, asJson(arg(0)) ?? const {});
      default:
        ApiPart.unknown(ref, name);
    }
    return undefined;
  }

  List<PluginRef> _find(PenpotPage page, Json criteria) {
    final name = criteria['name'];
    final like = criteria['nameLike'];
    final type = criteria['type'];
    bool given(Object? value) => value is String && value.isNotEmpty;
    final wanted = '$name'.toLowerCase();
    final part = '$like'.toLowerCase();
    return [
      for (final shape in page.objects.values)
        if ((!given(name) || shape.name.toLowerCase() == wanted) &&
            (!given(like) || shape.name.toLowerCase().contains(part)))
          if (api.refTo(page, shape) case final ref
              when type == null || ref.data['t'] == type)
            ref,
    ];
  }

  // --- Comments -----------------------------------------------------------

  /// Comments are only on the server. What came from there is remembered.
  final Map<String, CommentThread> _threads = {};
  final Map<String, Comment> _comments = {};

  RemoteDocument _remote(String code) =>
      api.host.remote ??
      (throw NotValid(code, 'The file is not stored on a Penpot server'));

  void _needComments(String code, {bool write = false}) {
    final permission = write ? 'comment:write' : 'comment:read';
    if (!api.may(permission)) {
      throw NotValid(code, "Plugin doesn't have '$permission' permission");
    }
  }

  static bool _isContent(Object? value) =>
      value is String && value.trim().isNotEmpty && value.trim() != '\u200b';

  PluginRef _threadRef(CommentThread thread) {
    _threads[thread.id] = thread;
    return PluginRef('commentThread', {
      'i': thread.id,
      'p': thread.pageId,
      'f': api.openPage.fileId,
    });
  }

  PluginRef _commentRef(PluginRef thread, Comment comment) {
    _comments[comment.id] = comment;
    return thread.part('comment', {'i': comment.id, 'h': thread.id});
  }

  Object? _readThread(PluginRef ref, String name) {
    final thread = _threads[ref.id]!;
    return switch (name) {
      'seqNumber' => thread.number,
      'board' => api.refOf(thread.boardId, api.pageOf(ref)),
      'owner' => _person(thread.owner),
      'position' => ShapeApi.pointJson(thread.position),
      'resolved' => thread.isResolved,
      _ => ApiPart.unknown(ref, name),
    };
  }

  Object? _readComment(PluginRef ref, String name) {
    final comment = _comments[ref.id]!;
    return switch (name) {
      'user' || 'owner' => _person(comment.owner),
      'date' => comment.created,
      'content' => comment.content,
      _ => ApiPart.unknown(ref, name),
    };
  }

  Json? _person(CommentPerson person) => api.may('user:read')
      ? api.host.person(person.id) ??
            {'id': person.id, 'name': person.name, 'avatarUrl': ''}
      : null;

  /// Sends a change without the plugin waiting for it.
  void _send(Future<void> Function() action) => unawaited(
    action().then(
      (_) => api.host.refreshComments(),
      onError: (Object error) => api.self.report('$error'),
    ),
  );

  void _writeThread(PluginRef ref, String name, Object? value) {
    final thread = _threads[ref.id]!;
    switch (name) {
      case 'position':
        final at = asJson(value);
        if (!isSafeNumber(at?['x']) || !isSafeNumber(at?['y'])) {
          throw NotValid(name, 'Not valid point');
        }
        _needComments(name, write: true);
        final client = _remote(name).client;
        final to = Offset(
          (at!['x'] as num).toDouble(),
          (at['y'] as num).toDouble(),
        );
        _threads[ref.id] = thread.copyWith(position: to);
        _send(
          () => client.moveThread(
            ref.id,
            position: to,
            boardId: thread.boardId,
          ),
        );
      case 'resolved':
        if (value is! bool) throw NotValid(name, 'Not a boolean type');
        _needComments(name, write: true);
        final client = _remote(name).client;
        _threads[ref.id] = thread.copyWith(isResolved: value);
        _send(() => client.resolveThread(ref.id, isResolved: value));
      default:
        super.write(ref, name, value);
    }
  }

  void _writeComment(PluginRef ref, String name, Object? value) {
    if (name != 'content') return super.write(ref, name, value);
    final comment = _comments[ref.id]!;
    if (!_isContent(value)) throw NotValid(name, 'Not valid');
    if (comment.owner.id != api.host.user?.id) {
      throw NotValid(
        name,
        "Cannot change content from another user's comments",
      );
    }
    _needComments(name, write: true);
    final client = _remote(name).client;
    _comments[ref.id] = Comment(
      id: comment.id,
      owner: comment.owner,
      content: '$value',
      created: comment.created,
      modified: DateTime.now(),
    );
    _send(() => client.editComment(ref.id, '$value'));
  }

  Object? _callThread(PluginRef ref, String name, Object? content) {
    switch (name) {
      case 'findComments':
        return _comment(name, write: false, (remote) async {
          final comments = await remote.client.comments(ref.id);
          return [for (final comment in comments) _commentRef(ref, comment)];
        });
      case 'reply':
        if (!_isContent(content)) throw NotValid(name, 'Not valid');
        return _comment(name, write: true, (remote) async {
          await remote.client.addComment(ref.id, '$content');
          final comments = await remote.client.comments(ref.id);
          return _commentRef(ref, comments.last);
        });
      default:
        if (_threads[ref.id]!.owner.id != api.host.user?.id) {
          throw NotValid(
            name,
            "Cannot change content from another user's comments",
          );
        }
        return _removeThread(ref);
    }
  }

  Future<Object?> _comment(
    String code,
    Future<Object?> Function(RemoteDocument remote) action, {
    required bool write,
  }) async {
    _needComments(code, write: write);
    final result = await action(_remote(code));
    if (write) await api.host.refreshComments();
    return result;
  }

  Future<Object?> _removeThread(PluginRef ref) =>
      _comment('remove', write: true, (remote) async {
        await remote.client.deleteThread(ref.id);
        return undefined;
      });

  Future<Object?> _removeComment(PluginRef ref) =>
      _comment('remove', write: true, (remote) async {
        await remote.client.deleteComment(ref.id);
        return undefined;
      });

  Object? _addThread(PluginRef ref, Object? content, Object? position) {
    const code = 'addCommentThread';
    if (!_isContent(content)) throw const NotValid(code, 'Content not valid');
    final at = asJson(position);
    if (!isSafeNumber(at?['x']) || !isSafeNumber(at?['y'])) {
      throw const NotValid(code, 'Position not valid');
    }
    _needComments(code, write: true);
    if (!api.isOpen(ref)) {
      throw const NotValid(
        code,
        'Cannot modify a page that is not currently active',
      );
    }
    _remote(code);
    return api.host
        .addComment(
          Offset((at!['x'] as num).toDouble(), (at['y'] as num).toDouble()),
          '$content',
        )
        .then(_threadRef);
  }

  Future<Object?> _findThreads(PluginRef ref, Json criteria) =>
      _comment('findCommentThreads', write: false, (remote) async {
        final threads = await remote.client.commentThreads(remote.file.id);
        final me = api.host.user?.id;
        return [
          for (final thread in threads)
            if ((criteria['showResolved'] != false || !thread.isResolved) &&
                (criteria['onlyYours'] != true ||
                    thread.participants.contains(me)))
              _threadRef(thread),
        ];
      });
}
