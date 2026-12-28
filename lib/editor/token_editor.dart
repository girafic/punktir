import '../format/json_utils.dart';
import '../format/token_files.dart';
import '../format/token_store.dart';
import '../l10n/l10n.dart';
import '../model/document.dart';
import '../model/shape.dart';
import '../model/token_tree.dart';
import '../model/tokens.dart';
import 'editor_controller.dart';
import 'fonts.dart';
import 'library_update.dart';
import 'shape_colors.dart';
import 'token_apply.dart';
import 'token_usage.dart';
import 'token_values.dart';

/// Design tokens of the open file: change them, attach them to the selection
/// and detach them.
///
/// A changed token takes effect at once on all shapes of all pages, in one step
/// in the history.
class TokenEditor {
  TokenEditor(this._editor);

  final EditorController _editor;

  TokenLibrary get library => _editor.library.tokens;

  /// Where the tokens of the open file come from.
  TokenStore get store => _editor.library.tokenStore;

  /// Why tokens, sets and themes cannot be changed here. The file still
  /// determines itself which ones are active.
  String? get lock => store.isOwn
      ? null
      : store.isMissing
      ? tr('These tokens belong to a library that is not part of the document.')
      : tr(
          'These tokens belong to the library “{0}” and can only be changed '
          'there.',
          [store.document.fileName(store.sourceId)],
        );

  TokenLibrary? _resolvedOf;
  Map<String, ResolvedToken> _resolved = const {};
  final Map<TokenType, List<ResolvedToken>> _ofType = {};

  /// What currently applies, by name.
  Map<String, ResolvedToken> get resolved {
    final now = library;
    if (!identical(now, _resolvedOf)) {
      _resolvedOf = now;
      _resolved = resolveTokens(now.active);
      _ofType.clear();
    }
    return _resolved;
  }

  // --- On the selection -----------------------------------------------------

  /// Selected shapes. A group stands for its content.
  List<Shape> get shapes {
    final page = _editor.page;
    if (page == null) return const [];
    final result = <String, Shape>{};
    void visit(Shape shape) {
      if (shape.type != ShapeType.group) {
        result[shape.id] = shape;
        return;
      }
      for (final id in shape.children) {
        if (page[id] case final child?) visit(child);
      }
    }

    _editor.selectedShapes.forEach(visit);
    return result.values.toList();
  }

  Set<String> _attrsFor(Shape shape, DesignToken token, TokenTarget? target) {
    final possible = tokenAttrsOf(_editor.page!, shape);
    if (target != null) return target.attrs.intersection(possible);
    final targets = targetsOf(token.type!);
    // In a layout, a distance applies between the children, on a child around
    // it.
    if (targets.first == TokenTarget.gap && !shape.hasLayout) {
      return TokenTarget.margin.attrs.intersection(possible);
    }
    return targets.first.attrs.intersection(possible);
  }

  /// Targets that [token] is suitable for with this selection.
  List<TokenTarget> targetsFor(DesignToken token) {
    final type = token.type;
    final page = _editor.page;
    if (type == null || page == null) return const [];
    final possible = {for (final s in shapes) ...tokenAttrsOf(page, s)};
    return [
      for (final target in targetsOf(type))
        if (target.attrs.any(possible.contains)) target,
    ];
  }

  /// What is attached to the selection.
  TokenUsage get usage => TokenUsage(_editor.page, shapes);

  /// Whether [name] is attached to one of the selected shapes.
  bool isApplied(String name) =>
      shapes.any((shape) => appliedTokens(shape).containsValue(name));

  /// Whether [name] applies to [target] on all that are eligible.
  bool isAppliedTo(String name, TokenTarget target) {
    final page = _editor.page!;
    var found = false;
    for (final shape in shapes) {
      final attrs = target.attrs.intersection(tokenAttrsOf(page, shape));
      if (attrs.isEmpty) continue;
      final applied = appliedTokens(shape);
      if (attrs.any((attr) => applied[attr] != name)) return false;
      found = true;
    }
    return found;
  }

  /// Token on [attrs] of the selected shapes themselves or of the shapes [of],
  /// for a field that sets them. If only some have it or they have different
  /// ones, that is mixed.
  ({String? name, bool isMixed}) attachedTo(
    Set<String> attrs, {
    Iterable<Shape>? of,
  }) {
    final keys = [
      for (final attr in attrs)
        if (attr == 'strokeWidth') ...strokeSides else attr,
    ];
    String? name;
    var isFirst = true;
    for (final shape in of ?? _editor.selectedShapes) {
      // It does not matter where the shape lies.
      final tokens = asJson(shape.form.json['appliedTokens']);
      for (final key in keys) {
        final own =
            tokens?[key] ??
            (strokeSides.contains(key) ? (tokens?['strokeWidth']) : null);
        if (isFirst) {
          name = own is String ? own : null;
          isFirst = false;
        } else if (own != name) {
          return (name: null, isMixed: true);
        }
      }
    }
    return (name: name, isMixed: false);
  }

  /// Active tokens for a number field that sets [attrs], by kind and sorted by
  /// name.
  List<(TokenType, List<ResolvedToken>)> usableFor(Set<String> attrs) {
    final tokens = resolved;
    List<ResolvedToken> ofType(TokenType type) =>
        _ofType[type] ??= [
          for (final token in tokens.values)
            if (token.token.type == type) token,
        ]..sort((a, b) => a.token.name.compareTo(b.token.name));
    return [
      for (final type in tokenTypesFor(attrs))
        if (ofType(type) case final found when found.isNotEmpty) (type, found),
    ];
  }

  /// Why [name] has no effect here, `null` if it does.
  String? troubleWith(String name) => switch (resolved[name]) {
    null =>
      library.sets.any((set) => set.tokens.containsKey(name))
          ? tr(
              '{{0}} token is not in any active set or has an invalid value.',
              [name],
            )
          : tr('{{0}} token does not exist or has been deleted.', [name]),
    ResolvedToken(value: null) => tr(
      'Reference in {{0}} is not valid or is not in any active set.',
      [name],
    ),
    _ => null,
  };

  /// Attaches [token] to exactly [attrs] of the selection and detaches what is
  /// on [instead] in the same step.
  String? attachTo(
    DesignToken token,
    Set<String> attrs, {
    Set<String> instead = const {},
  }) => _attach(token, {
    for (final shape in shapes) shape: attrs.intersection(_allAttrs(shape)),
  }, instead: instead);

  /// Detaches [name] from [attrs] of the selection, the values stay.
  void detachFrom(String name, Set<String> attrs) => _detach(name, {
    for (final shape in shapes) shape: attrs,
  });

  /// Attaches [token] to the selection, or detaches it if it is attached
  /// already. Returns the reason if nothing happens.
  String? toggle(DesignToken token, [TokenTarget? target]) {
    final on = target == null
        ? isApplied(token.name)
        : isAppliedTo(token.name, target);
    if (!on) return apply(token, target);
    release(token.name, target);
    return null;
  }

  String? apply(DesignToken token, [TokenTarget? target]) {
    if (_editor.page == null || shapes.isEmpty) return tr(
      'First select something.',
    );
    return _attach(token, {
      for (final shape in shapes) shape: _attrsFor(shape, token, target),
    });
  }

  /// Attaches [token] to the colors at [places], see [UsedColor.places].
  String? applyAt(DesignToken token, Map<String, Set<int>> places) =>
      _attach(token, _colorsAt(places));

  /// Token attached to all colors at [places].
  String? appliedAt(Map<String, Set<int>> places) {
    final names = <String?>{};
    for (final MapEntry(key: id, value: indexes) in places.entries) {
      final shape = _editor.page?[id];
      if (shape == null) continue;
      for (final index in indexes) {
        // It does not matter where the shape lies.
        if (colorAttrAt(shape, index) case final attr?) {
          names.add(appliedTokens(shape.form)[attr]);
        }
      }
      if (names.length > 1) return null;
    }
    return names.length == 1 ? names.single : null;
  }

  /// Detaches [name] from the colors at [places].
  void releaseAt(String name, Map<String, Set<int>> places) =>
      _detach(name, _colorsAt(places));

  Map<Shape, Set<String>> _colorsAt(Map<String, Set<int>> places) {
    final result = <Shape, Set<String>>{};
    for (final MapEntry(key: id, value: indexes) in places.entries) {
      final shape = _editor.page?[id];
      if (shape == null) continue;
      result[shape] = {for (final index in indexes) ?colorAttrAt(shape, index)};
    }
    return result;
  }

  /// Attaches [token] to the attributes [wanted] of any shapes of the open
  /// page, for plugins. [values] are the values it is resolved with, even if
  /// its set is currently off. Locked shapes count too.
  String? attach(
    DesignToken token,
    Map<Shape, Set<String>> wanted,
    Map<String, ResolvedToken> values,
  ) => _attach(token, {
    for (final MapEntry(key: shape, value: attrs) in wanted.entries)
      shape: attrs.intersection(_allAttrs(shape)),
  }, values: values, evenBlocked: true);

  Set<String> _allAttrs(Shape shape) {
    final possible = tokenAttrsOf(_editor.page!, shape);
    return possible.contains('strokeWidth')
        ? {...possible, ...strokeSides}
        : possible;
  }

  /// Detaches [name] from the attributes [from] of any shapes.
  void detach(String name, Map<Shape, Set<String>> from) =>
      _detach(name, from, evenBlocked: true);

  /// Attributes that [token] applies to on [shape] if nobody names any.
  Set<String> usualAttrs(Shape shape, DesignToken token) =>
      _attrsFor(shape, token, null);

  String? _attach(
    DesignToken token,
    Map<Shape, Set<String>> wanted, {
    Map<String, ResolvedToken>? values,
    Set<String> instead = const {},
    bool evenBlocked = false,
  }) {
    final page = _editor.page;
    if (page == null) return null;
    final resolved = values ?? this.resolved;
    if (token.type == null) {
      return tr(
        'Tokens of the type “{0}” cannot be applied.',
        [token.typeName],
      );
    }
    final value = resolved[token.name];
    if (value == null) {
      return tr('The set “{0}” is turned off.', [token.set]);
    }
    if (value.error case final error?) return error;
    final targets = <String, Set<String>>{};
    final changed = <String, Shape>{};
    String? notice;
    for (final MapEntry(key: shape, value: attrs) in wanted.entries) {
      if (attrs.isEmpty) continue;
      if (shape.blocked && !evenBlocked) {
        notice = tr('“{0}” is locked.', [shape.name]);
        continue;
      }
      final keys = {
        for (final attr in attrs)
          if (attr == 'strokeWidth')
            ...strokeKeys(_editor.document!, page.fileId)
          else
            attr,
      };
      targets[shape.id] = keys;
      changed[shape.id] = withToken(
        withoutTokens(shape, instead),
        keys,
        token.name,
      );
    }
    if (changed.isEmpty) {
      return notice ??
          tr('Nothing in this selection can use “{0}”.', [token.name]);
    }
    final next = settleTokens(
      page,
      setTokenValues(
        page.withShapes(changed),
        targets,
        resolved,
        fonts: _fontsFor([value]),
      ),
    );
    _editor.replaceDocument(
      tr('Apply token'),
      (document) => document.withPage(next),
    );
    return notice;
  }

  /// Detaches [name] from the selection, the values stay.
  void release(String name, [TokenTarget? target]) => _detach(name, {
    for (final shape in shapes)
      shape: {
        for (final key in appliedTokens(shape).keys)
          if (target == null || target.covers(key)) key,
      },
  });

  void _detach(
    String name,
    Map<Shape, Set<String>> from, {
    bool evenBlocked = false,
  }) {
    final page = _editor.page;
    if (page == null) return;
    final changed = <String, Shape>{};
    for (final MapEntry(key: shape, value: keys) in from.entries) {
      if (shape.blocked && !evenBlocked) continue;
      // One key stands for all sides of the stroke in older files.
      final wanted = {
        ...keys,
        if (keys.contains('strokeWidth')) ...strokeSides,
        if (keys.any(strokeSides.contains)) 'strokeWidth',
      };
      final attrs = {
        for (final MapEntry(:key, :value)
            in (asJson(shape.json['appliedTokens']) ?? const {}).entries)
          if (value == name && wanted.contains(key)) key,
      };
      final next = withoutTokens(shape, attrs);
      if (!identical(next, shape)) changed[shape.id] = next;
    }
    if (changed.isEmpty) return;
    _editor.replaceDocument(
      tr('Detach token'),
      (document) => document.withPage(page.withShapes(changed)),
    );
  }

  // --- Library --------------------------------------------------------------

  /// Replaces the tokens of the file and passes new values on to all shapes.
  /// [renames] are renamed tokens, old name → new one. Returns the reason if
  /// that is not possible.
  String? edit(
    String label,
    TokenLibrary Function(TokenLibrary library) update, {
    Map<String, String> renames = const {},
  }) {
    if (_editor.page == null) return null;
    final now = library;
    final next = update(now);
    final onlyStatus = next.hasSameTokens(now);
    if (!onlyStatus) {
      if (lock case final reason?) return reason;
    }
    final fileId = store.fileId;
    _editor.replaceDocument(label, (old) {
      final store = TokenStore(old, fileId);
      var document = _passOn(
        store.write(next),
        fileId,
        resolved,
        next,
        renames: renames,
      );
      if (onlyStatus) return document;
      for (final id in store.users) {
        final mine = TokenStore(old, id).library;
        final theirs = mine.followed(now, next);
        document = _passOn(
          TokenStore(document, id).write(theirs),
          id,
          resolveTokens(mine.active),
          theirs,
          renames: renames,
        );
      }
      return document;
    });
    return null;
  }

  PenpotDocument _passOn(
    PenpotDocument document,
    String fileId,
    Map<String, ResolvedToken> before,
    TokenLibrary now, {
    Map<String, String> renames = const {},
  }) {
    final after = resolveTokens(now.active);
    return propagateTokens(
      document,
      fileId,
      before,
      after,
      renames: renames,
      fonts: _fontsFor(after.values),
    );
  }

  /// Uses the tokens of the file [source] in the same package, or its own
  /// again. Shapes keep their references and get the new values.
  String? takeFrom(String source) {
    if (store.sourceBlocker(source) case final reason?) return reason;
    final fileId = store.fileId;
    final before = resolved;
    _editor.replaceDocument(
      source == fileId ? tr('Own tokens') : tr('Tokens from library'),
      (document) {
        final next = TokenStore(document, fileId).withSource(source);
        final library = TokenStore(next, fileId).library;
        return _passOn(next, fileId, before, library);
      },
    );
    return null;
  }

  /// Passes on what has changed in the tokens of a library since [before], if
  /// this file uses them. If others have already done so, everything stays as
  /// it is.
  void follow(PenpotDocument before) {
    final document = _editor.document;
    if (document == null || store.isOwn || store.isMissing) return;
    final fileId = store.fileId;
    final path = 'files/${store.sourceId}/tokens.json';
    if (sameJson(before.jsonOf(path), document.jsonOf(path))) return;
    final next = _passOn(
      document,
      fileId,
      resolveTokens(TokenStore(before, fileId).library.active),
      library,
    );
    if (!looksDifferent(document, next, fileId)) return;
    _editor.replaceDocument(tr('Tokens from library'), (_) => next);
  }

  // --- Page background ------------------------------------------------------

  /// Token that the color of the open page is attached to.
  String? get pageToken => _editor.page?.meta['backgroundToken'] as String?;

  /// Attaches the background color of the page to [token] or detaches it.
  String? togglePage(DesignToken token) {
    final page = _editor.page;
    if (page == null) return null;
    final value = resolved[token.name];
    final on = pageToken == token.name;
    if (!on && value == null) {
      return tr('The set “{0}” is turned off.', [token.set]);
    }
    if (!on && value!.error != null) return value.error;
    _editor.replaceDocument(
      on ? tr('Detach token') : tr('Apply token'),
      (document) => document.withPage(
        on
            ? page.withChanges(meta: {...page.meta}..remove('backgroundToken'))
            : withPageToken(page, token.name, value),
      ),
    );
    return null;
  }

  /// Detaches the token from the background of the page, the color stays.
  void releasePage() {
    final page = _editor.page;
    if (page == null || pageToken == null) return;
    _editor.replaceDocument(
      tr('Detach token'),
      (document) => document.withPage(
        page.withChanges(meta: {...page.meta}..remove('backgroundToken')),
      ),
    );
  }

  /// Replaces all tokens, sets and themes with those from [import]. Shapes keep
  /// their references and get the new values.
  String? replaceWith(TokenImport import) =>
      edit(tr('Import tokens'), (_) => import.library);

  /// Whether shapes, page backgrounds or other tokens refer to one of [names].
  bool isUsed(Set<String> names) {
    bool refers(Object? value) => switch (value) {
      final String text => tokenReference
          .allMatches(text)
          .any((match) => names.contains(match[1]!.trim())),
      final List<Object?> list => list.any(refers),
      final Map<Object?, Object?> map => map.values.any(refers),
      _ => false,
    };
    for (final set in library.sets) {
      if (set.tokens.values.any((token) => refers(token.value))) return true;
    }
    final files = {store.fileId, ...store.users};
    return _editor.document?.pages.any(
          (page) =>
              files.contains(page.fileId) &&
              (names.contains(page.meta['backgroundToken']) ||
                  page.objects.values.any(
                    (shape) => appliedTokens(shape).values.any(names.contains),
                  )),
        ) ??
        false;
  }

  /// Names of the tokens of [set] that are of the kind [type] and in the group
  /// [path], or are called like it.
  Set<String> namesIn(String set, TokenType type, String path) => {
    for (final token in library[set]?.tokens.values ?? const <DesignToken>[])
      if (token.type == type && TokenNode.contains(path, token.name))
        token.name,
  };

  Map<String, String> _renames(
    String set,
    TokenType type,
    String path,
    String name,
  ) => {
    for (final old in namesIn(set, type, path))
      old: TokenNode.renamed(path, name, old),
  };

  /// Why the group [path] cannot be called [name], or with [copy] duplicated
  /// under this name.
  String? groupBlocker(
    String set,
    TokenType type,
    String path,
    String name, {
    bool copy = false,
  }) =>
      library.renameBlocker(set, _renames(set, type, path, name), copies: copy);

  /// Changes the last part of the name of the group [path] for all its tokens
  /// of the kind [type]. Without [remap], shapes and other tokens keep
  /// referring to the old names.
  String? renameGroup(
    String set,
    TokenType type,
    String path,
    String name, {
    bool remap = true,
  }) {
    final names = _renames(set, type, path, name);
    return library.renameBlocker(set, names, everywhere: remap) ??
        edit(
          tr('Rename Tokens Group'),
          (library) =>
              library.withRenamedTokens(set, names, everywhere: remap),
          renames: remap ? names : const {},
        );
  }

  /// Copies the tokens of the kind [type] in the group [path] into the group
  /// [name] beside it.
  String? copyGroup(String set, TokenType type, String path, String name) {
    final names = _renames(set, type, path, name);
    return library.renameBlocker(set, names, copies: true) ??
        edit(
          tr('Duplicate Tokens Group'),
          (library) => library.withCopiedTokens(set, names),
        );
  }

  /// Removes the tokens of the kind [type] in the group [path].
  String? removeGroup(String set, TokenType type, String path) => edit(
    tr('Delete token group'),
    (library) => namesIn(
      set,
      type,
      path,
    ).fold(library, (library, name) => library.withoutToken(set, name)),
  );

  /// Creates a token or changes [old]. Returns the reason if that is not
  /// possible. Without [remap], a new name does not reach what refers to the
  /// old one.
  String? save(
    String set, {
    required String name,
    required TokenType type,
    required Object value,
    String description = '',
    DesignToken? old,
    bool remap = true,
  }) {
    final blocker = library.tokenNameBlocker(set, name, old: old?.name);
    if (blocker != null) return blocker;
    return edit(
      old == null ? tr('Create token') : tr('Edit token'),
      (library) =>
          (library[set] == null ? library.withSet(set) : library).withToken(
            set,
            name: name,
            type: type,
            value: value,
            description: description,
            old: old?.name,
            everywhere: remap,
          ),
      renames: {if (remap && old != null && old.name != name) old.name: name},
    );
  }

  /// Copies [token] in its set under a name that is still free.
  String? copy(DesignToken token) {
    final name = TokenLibrary.copyName(token.name, {
      ...?library[token.set]?.tokens.keys,
    });
    return edit(
      tr('Duplicate token'),
      (library) => library.withCopiedTokens(token.set, {token.name: name}),
    );
  }

  /// Removes a token. Shapes keep their values and, as in Penpot, also the
  /// reference, in case it still occurs in another set or comes back.
  String? remove(DesignToken token) => edit(
    tr('Delete token'),
    (library) => library.withoutToken(token.set, token.name),
  );

  /// Searching the document for fonts takes time, so only when needed.
  List<FontFamily> _fontsFor(Iterable<ResolvedToken> tokens) =>
      tokens.any(
        (t) => const {
          TokenType.typography,
          TokenType.fontFamily,
          TokenType.fontWeight,
        }.contains(t.token.type),
      )
      ? [..._editor.fonts.fonts, ..._editor.fonts.usedIn(_editor.document!)]
      : const [];
}
