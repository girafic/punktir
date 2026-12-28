import 'dart:math' as math;
import 'dart:ui';

import '../../editor/arrange.dart';
import '../../editor/components.dart';
import '../../editor/duplicate.dart';
import '../../editor/layout_edit.dart';
import '../../editor/prototype_editor.dart';
import '../../editor/resize.dart';
import '../../editor/rotate.dart';
import '../../editor/structure.dart';
import '../../editor/swap.dart';
import '../../editor/sync.dart';
import '../../editor/text_edit.dart';
import '../../format/json_utils.dart';
import '../../model/document.dart';
import '../../model/interaction.dart';
import '../../model/path_data.dart';
import '../../model/shape.dart';
import '../../model/svg_path.dart';
import 'checks.dart';
import 'plugin_api.dart';
import 'wire.dart';

/// Layers and their interactions, after `shape.cljs` from Penpot.
class ShapeApi extends ApiPart {
  ShapeApi(super.api);

  static Json rectJson(Rect rect) => {
    'x': rect.left,
    'y': rect.top,
    'width': rect.width,
    'height': rect.height,
  };

  static Json pointJson(Offset point) => {'x': point.dx, 'y': point.dy};

  // --- Reading ------------------------------------------------------------

  @override
  Object? read(PluginRef ref, String name) {
    if (ref.kind == 'interaction') return _readLink(ref, name);
    final page = api.pageOf(ref);
    final shape = page?[ref.id];
    if (page == null || shape == null) return null;
    final json = shape.json;
    final parent = page[shape.parentId];
    switch (name) {
      case 'id':
        return shape.id;
      case 'type':
        return ref.data['t'];
      case 'name':
        return shape.name;
      case 'x':
        return shape.bounds.left;
      case 'y':
        return shape.bounds.top;
      case 'width':
        return shape.selrect.width;
      case 'height':
        return shape.selrect.height;
      case 'bounds':
        return rectJson(shape.bounds);
      case 'center':
        return pointJson(_centerOf(shape));
      case 'parent':
        return shape.isRoot || parent == null ? null : api.refTo(page, parent);
      case 'parentIndex':
        return shape.isRoot ? 0 : parent?.children.indexOf(shape.id);
      case 'parentX':
        return shape.bounds.left - (parent?.selrect.left ?? 0);
      case 'parentY':
        return shape.bounds.top - (parent?.selrect.top ?? 0);
      case 'boardX':
        return shape.bounds.left - (_boardOf(page, shape)?.selrect.left ?? 0);
      case 'boardY':
        return shape.bounds.top - (_boardOf(page, shape)?.selrect.top ?? 0);
      case 'blocked':
        return shape.blocked;
      case 'hidden':
        return shape.hidden;
      case 'visible':
        return !shape.hidden;
      case 'proportionLock':
        return shape.keepsRatio;
      case 'constraintsHorizontal':
        return json['constraintsH'];
      case 'constraintsVertical':
        return json['constraintsV'];
      case 'fixedWhenScrolling':
        return json['fixedScroll'] == true;
      case 'borderRadius' || 'borderRadiusTopLeft':
        return shape.radii[0];
      case 'borderRadiusTopRight':
        return shape.radii[1];
      case 'borderRadiusBottomRight':
        return shape.radii[2];
      case 'borderRadiusBottomLeft':
        return shape.radii[3];
      case 'opacity':
        return shape.opacity;
      case 'blendMode':
        return json['blendMode'] ?? 'normal';
      case 'rotation':
        return shape.rotation;
      case 'flipX' || 'flipY':
        return json[name] == true;
      case 'shadows':
        return [
          for (final shadow in shape.rawShadows)
            {...shadow, 'color': showColor(shadow['color'])},
        ];
      case 'blur':
        return _blur(json['blur']);
      case 'backgroundBlur':
        return _blur(json['backgroundBlur']);
      case 'exports':
        return asJsonList(json['exports']);
      case 'fills':
        final fills = shape.type == ShapeType.text
            ? commonTextFills(asJson(json['content']))
            : shape.rawFills;
        return fills == null
            ? 'mixed'
            : [for (final fill in fills) showPaint(fill)];
      case 'strokes':
        return [for (final stroke in shape.rawStrokes) showPaint(stroke)];
      case 'tokens':
        return api.tokens.appliedTo(shape);
      case 'layoutChild':
        return parent != null && parent.hasLayout && !shape.isRoot
            ? ref.part('layoutChild')
            : null;
      case 'layoutCell':
        return parent != null && parent.isGrid && !shape.isRoot
            ? ref.part('layoutCell')
            : null;
      case 'interactions':
        return [
          for (final (index, link) in asJsonList(json['interactions']).indexed)
            _linkRef(ref, link, index),
        ];
      case 'children':
        return [
          for (final id in _shown(shape))
            if (page[id] case final child?) api.refTo(page, child),
        ];
      case 'clipContent':
        return json['showContent'] != true;
      case 'showInViewMode':
        return json['hideInViewer'] != true;
      case 'flex':
        return shape.isFlex ? ref.part('flex') : null;
      case 'grid':
        return shape.isGrid ? ref.part('grid') : null;
      case 'horizontalSizing':
        return json['layoutItemHSizing'] ?? 'fix';
      case 'verticalSizing':
        return json['layoutItemVSizing'] ?? 'fix';
      case 'guides':
        return [
          for (final grid in asJsonList(json['grids']))
            {
              ...grid,
              'params': {
                ...?asJson(grid['params']),
                'color': showColor(asJson(grid['params'])?['color']),
              },
            },
        ];
      case 'rulerGuides':
        return api.pages.guidesOn(page, board: shape.id);
      case 'variants':
        return shape.isVariantContainer ? ref.part('variants') : null;
      case 'd' || 'content' when shape.isPathLike:
        return pathText(shape.pathData!);
      case 'commands':
        return [
          for (final segment in shape.pathData!.segments) _command(segment),
        ];
      default:
        return api.texts.read(ref, name);
    }
  }

  static Offset _centerOf(Shape shape) =>
      shape.points.reduce((a, b) => a + b) / shape.points.length.toDouble();

  static Shape? _boardOf(PenpotPage page, Shape shape) =>
      page[shape.json['frameId'] as String? ?? kRootId];

  static Json? _blur(Object? value) {
    final blur = asJson(value);
    return blur == null
        ? null
        : {'id': blur['id'], 'value': blur['value'], 'hidden': blur['hidden']};
  }

  /// Children in the order in which the plugin sees them. In a flex layout they
  /// are the other way round in the file.
  Iterable<String> _shown(Shape parent) =>
      api.naturalChildOrdering && parent.isFlex
      ? parent.children.reversed
      : parent.children;

  static String pathText(PathData path) =>
      PathData(path.segments, asString: true).toJson() as String;

  static Json _command(PathSegment segment) => switch (segment.type) {
    SegmentType.move => {
      'command': 'move-to',
      'params': {'x': segment.x, 'y': segment.y},
    },
    SegmentType.line => {
      'command': 'line-to',
      'params': {'x': segment.x, 'y': segment.y},
    },
    SegmentType.curve => {
      'command': 'curve-to',
      'params': {
        'x': segment.x,
        'y': segment.y,
        'c1x': segment.c1x,
        'c1y': segment.c1y,
        'c2x': segment.c2x,
        'c2y': segment.c2y,
      },
    },
    SegmentType.close => {'command': 'close-path'},
  };

  // --- Writing ------------------------------------------------------------

  static const Set<String> _horizontal = {
    'left',
    'right',
    'leftright',
    'center',
    'scale',
  };
  static const Set<String> _vertical = {
    'top',
    'bottom',
    'topbottom',
    'center',
    'scale',
  };
  static const Set<String> _blendModes = {
    'normal',
    'darken',
    'multiply',
    'color-burn',
    'lighten',
    'screen',
    'color-dodge',
    'overlay',
    'soft-light',
    'hard-light',
    'difference',
    'exclusion',
    'hue',
    'saturation',
    'color',
    'luminosity',
  };

  static const Map<String, String> _corners = {
    'borderRadiusTopLeft': 'r1',
    'borderRadiusTopRight': 'r2',
    'borderRadiusBottomRight': 'r3',
    'borderRadiusBottomLeft': 'r4',
  };

  @override
  void write(PluginRef ref, String name, Object? value) {
    if (ref.kind == 'interaction') return _writeLink(ref, name, value);
    final shape = api.needShape(ref);
    // Penpot still reports the old names here.
    final code = switch (name) {
      'boardX' => 'frameX',
      'boardY' => 'frameY',
      'backgroundBlur' => 'background-blur',
      _ => name,
    };
    void set(Json Function() patch) {
      final checked = patch();
      api.needWrite(code, on: ref);
      _patch(ref, checked);
    }

    switch (name) {
      case 'name':
        final clean = cleanPathName(value);
        if (clean == null) throw NotValid(code, value);
        api.needWrite(code, on: ref);
        api.change(() => editor.rename(shape, clean));
      case 'blocked':
        set(() => {'blocked': needBool(code, value)});
      case 'hidden' || 'visible':
        final hidden = needBool(code, value) == (name == 'hidden');
        api.needWrite(code, on: ref);
        api.change(() => editor.setHidden(shape, hidden));
      case 'proportionLock':
        set(() => {'proportionLock': needBool(code, value)});
      case 'constraintsHorizontal':
        set(() => {'constraintsH': needOneOf(code, value, _horizontal)});
      case 'constraintsVertical':
        set(() => {'constraintsV': needOneOf(code, value, _vertical)});
      case 'fixedWhenScrolling':
        final fixed = needBool(code, value);
        api.needWrite(code);
        _patch(ref, {'fixedScroll': fixed});
      case 'borderRadius':
        final radius = plainNumber(needNumber(code, value, min: 0));
        api.needWrite(code, on: ref);
        _patch(
          ref,
          {for (final key in _corners.values) key: radius},
          remove: const ['rx', 'ry'],
        );
      case 'borderRadiusTopLeft' ||
          'borderRadiusTopRight' ||
          'borderRadiusBottomRight' ||
          'borderRadiusBottomLeft':
        final radius = plainNumber(needNumber(code, value, min: 0));
        api.needWrite(code, on: ref);
        _patch(
          ref,
          {
            for (final (index, key) in _corners.values.indexed)
              key: plainNumber(shape.radii[index]),
            _corners[name]!: radius,
          },
          remove: const ['rx', 'ry'],
        );
      case 'opacity':
        set(
          () => {
            'opacity': plainNumber(needNumber(code, value, min: 0, max: 1)),
          },
        );
      case 'blendMode':
        set(() => {'blendMode': needOneOf(code, value, _blendModes)});
      case 'shadows':
        set(() => {'shadow': parseShadows(code, value)});
      case 'blur' when value == null:
        api.needWrite(code, on: ref);
        _patch(ref, const {}, remove: const ['blur']);
      case 'blur':
        set(() => {'blur': parseBlur(code, value, type: 'layer-blur')});
      case 'backgroundBlur' when value == null:
        api.needWrite(code, on: ref);
        _patch(ref, const {}, remove: const ['backgroundBlur']);
      case 'backgroundBlur':
        set(
          () => {
            'backgroundBlur': parseBlur(code, value, type: 'background-blur'),
          },
        );
      case 'exports':
        set(() {
          if (value is! List) throw NotValid(code, value);
          return {
            'exports': [for (final item in value) parseExport(code, item)],
          };
        });
      case 'fills':
        final fills = parseFills(code, value);
        api.needWrite(code, on: ref);
        if (shape.type == ShapeType.text) {
          api.texts.format(ref, {'fills': fills});
        } else {
          _patch(ref, {'fills': fills});
        }
      case 'strokes':
        set(
          () => {
            'strokes': parseStrokes(
              code,
              value,
              allowsSides: shape.hasStrokeSides,
            ),
          },
        );
      case 'x' || 'parentX' || 'boardX':
        _moveTo(ref, code, value, name, horizontal: true);
      case 'y' || 'parentY' || 'boardY':
        _moveTo(ref, code, value, name, horizontal: false);
      case 'rotation':
        final angle = needNumber(code, value);
        api.needWrite(code, on: ref);
        _rotate(shape, angle - shape.rotation);
      case 'flipX' || 'flipY':
        final flipped = needBool(code, value);
        api.needWrite(code, on: ref);
        if (flipped == (shape.json[name] == true)) return;
        api.change(
          () => editor.apply(
            api.label,
            flipShapes(api.openPage, [shape], horizontal: name == 'flipX'),
          ),
        );
      case 'children':
        _reorder(ref, shape, value);
      case 'clipContent':
        set(() => {'showContent': !needBool(code, value)});
      case 'showInViewMode':
        set(() => {'hideInViewer': !needBool(code, value)});
      case 'guides':
        set(() => {'grids': parseBoardGuides(code, value)});
      case 'horizontalSizing' || 'verticalSizing':
        final sizing = needOneOf(code, value, const {'fix', 'auto'});
        api.needWrite(code, on: ref);
        api.layouts.apply(ref, {
          name == 'horizontalSizing'
                  ? 'layoutItemHSizing'
                  : 'layoutItemVSizing':
              sizing,
        });
      case 'd' || 'content' when shape.isPathLike:
        final path = value is String
            ? parseSvgPath(value)
            : _pathOf('content', value);
        _setPath(ref, shape, path, value);
      case 'commands':
        _setPath(ref, shape, _pathOf('content', value), value);
      default:
        api.texts.write(ref, name, value);
    }
  }

  void _patch(PluginRef ref, Json patch, {List<String> remove = const []}) =>
      api.update(ref, (shape) {
        final touch = {
          for (final key in patch.keys.followedBy(remove)) ?syncGroups[key],
        };
        var next = shape.patched(patch, remove: remove);
        for (final group in touch) {
          next = next.patched(const {}, touch: group);
        }
        return next;
      });

  void _moveTo(
    PluginRef ref,
    String code,
    Object? value,
    String name, {
    required bool horizontal,
  }) {
    final target = needNumber(code, value);
    api.needWrite(code, on: ref);
    final page = api.openPage;
    final shape = page[ref.id]!;
    final origin = name.startsWith('parent')
        ? page[shape.parentId]
        : name.startsWith('board')
        ? _boardOf(page, shape)
        : null;
    final from = shape.bounds;
    final corner = origin?.selrect.topLeft ?? Offset.zero;
    _move(
      shape,
      horizontal
          ? Offset(corner.dx + target - from.left, 0)
          : Offset(0, corner.dy + target - from.top),
    );
  }

  void _move(Shape shape, Offset delta) => api.change(
    () => editor.apply(
      api.label,
      moveShapes(api.openPage, [shape], (_) => delta),
    ),
  );

  void _rotate(Shape shape, double degrees, [Offset? center]) => api.change(
    () => editor.apply(
      api.label,
      rotateShapes(api.openPage, [shape], (_) => degrees, center: center),
    ),
  );

  void _resize(PluginRef ref, Object? width, Object? height) {
    bool valid(Object? value) => isSafeNumber(value) && (value! as num) > 0;
    if (!valid(width)) throw NotValid('resize', width);
    if (!valid(height)) throw NotValid('resize', height);
    api.needWrite('resize', on: ref);
    api.change(() {
      final page = api.openPage;
      final shape = page[ref.id]!;
      final inLayout = page[shape.parentId]?.hasLayout ?? false;
      if (shape.hasLayout || inLayout && !shape.isRoot) {
        api.layouts.apply(ref, {
          for (final key in const ['layoutItemHSizing', 'layoutItemVSizing'])
            if ((shape.json[key] ?? 'fix') != 'fix') key: 'fix',
        });
      }
      final now = api.openPage[ref.id]!;
      final h = math.max(0.01, (height! as num).toDouble());
      final w = shape.keepsRatio && shape.selrect.height > 0
          ? h * shape.selrect.width / shape.selrect.height
          : math.max(0.01, (width! as num).toDouble());
      final frame = SelectionFrame(now.selrect, now.matrix);
      editor.apply(
        api.label,
        finishResize(
          api.openPage,
          resizeShapes(
            api.openPage,
            [now],
            before: frame.corners,
            after: frame.cornersFor(frame.rect.topLeft & Size(w, h)),
          ),
          [now],
        ),
      );
    });
  }

  static PathData _pathOf(String code, Object? value) {
    if (value is! List || value.isEmpty) throw NotValid(code, value);
    final segments = <PathSegment>[];
    for (final item in value) {
      final source = asJson(item);
      final params = asJson(source?['params']) ?? const {};
      double at(String key) => needNumber(code, params[key]);
      segments.add(switch (source?['command']) {
        'move-to' => PathSegment.move(at('x'), at('y')),
        'line-to' => PathSegment.line(at('x'), at('y')),
        'curve-to' => PathSegment.curve(
          at('c1x'),
          at('c1y'),
          at('c2x'),
          at('c2y'),
          at('x'),
          at('y'),
        ),
        'close-path' => const PathSegment.close(),
        _ => throw NotValid(code, value),
      });
    }
    return PathData(segments, asString: true);
  }

  void _setPath(PluginRef ref, Shape shape, PathData path, Object? value) {
    api.needWrite('content', on: ref);
    if (shape.type != ShapeType.path) throw const NotValid('content-type');
    if (path.isEmpty) throw NotValid('content', value);
    api.update(
      ref,
      (shape) => shape.withPath(
        PathData(path.segments, asString: true),
        touch: geometryGroup,
      ),
    );
  }

  // --- Structure ----------------------------------------------------------

  static const String _inCopy =
      'Cannot change the structure of a component copy';

  /// Whether [shape] is inside a copy, the copy as a whole does not count.
  static bool isInsideCopy(PenpotPage page, Shape shape) =>
      page.ancestorsOf(shape.id).any((a) => a.isCopy);

  void _reorder(PluginRef ref, Shape shape, Object? value) {
    const code = 'children';
    api.needWrite(code, on: ref);
    final children = api.needShapes(
      code,
      value,
      'Every children needs to be shape proxies',
    );
    if (shape.isCopy) throw const NotValid(code, _inCopy);
    final ids = [for (final child in children) child.id];
    final order = api.naturalChildOrdering && shape.isFlex
        ? ids.reversed.toList()
        : ids;
    if (order.length != shape.children.length ||
        !order.toSet().containsAll(shape.children)) {
      throw const NotValid(code, 'Not all children are present in the input');
    }
    _patch(ref, {'shapes': order});
  }

  /// Checks a child that should go into [parent].
  Shape needChild(
    PluginRef parent,
    Object? child,
    String code, {
    String? childCode,
  }) {
    final page = api.pageOf(parent)!;
    final target = page[parent.id]!;
    if (!target.isContainer && target.type != ShapeType.svgRaw) {
      throw NotValid(code, parent.data['t']);
    }
    if (child is! PluginRef || !child.isShape) {
      throw NotValid(childCode ?? '$code-child', child);
    }
    api
      ..needWrite(code, on: parent)
      ..needWrite(code, on: child);
    final shape = api.needShape(child);
    if (target.isCopy || isInsideCopy(page, shape)) {
      throw NotValid(code, _inCopy);
    }
    if (target.isVariantContainer && !shape.isMainComponent) {
      throw NotValid(
        code,
        'Only main instances can be added to a variant container',
      );
    }
    return shape;
  }

  /// Puts [shape] into [parentId]. It cannot go into itself, nothing happens
  /// then.
  void relocate(
    Shape shape,
    String parentId,
    int index, {
    ({int row, int column})? cell,
  }) {
    final page = api.openPage;
    if (shape.isRoot ||
        shape.id == parentId ||
        page.ancestorsOf(parentId).any((a) => a.id == shape.id)) {
      return;
    }
    api.updatePage(
      page,
      (page) => relocateShapes(
        page,
        {shape.id},
        parentId,
        index: index.clamp(0, page[parentId]!.children.length),
        cell: cell,
      ),
    );
  }

  void _stack(PluginRef ref, StackOrder order) {
    api.needOpenFile();
    final page = api.openPage;
    final shape = page[ref.id];
    if (shape == null || !api.isOpen(ref) || shape.isRoot) return;
    final parent = page[shape.parentId]!;
    final wanted = api.naturalChildOrdering && parent.isFlex
        ? switch (order) {
            StackOrder.front => StackOrder.back,
            StackOrder.back => StackOrder.front,
            StackOrder.forward => StackOrder.backward,
            StackOrder.backward => StackOrder.forward,
          }
        : order;
    final next = reorderChildren(parent, {shape.id}, wanted);
    api.updatePage(
      page,
      (page) => page.withShapes({
        parent.id: parent.patched({'shapes': next}),
      }),
    );
  }

  // --- Methods ------------------------------------------------------------

  @override
  Object? call(PluginRef ref, String name, List<Object?> arguments) {
    Object? arg(int index) => arguments.elementAtOrNull(index);
    if (ref.kind == 'interaction') return _removeLink(ref);
    if (PluginApi.isDataCall(name)) {
      return api.pluginData(
        name,
        arguments,
        source: api.shapeOf(ref)?.json,
        check: (code) => api.needWrite(code, on: ref),
        store: (data) =>
            api.update(ref, (shape) => shape.patched({'pluginData': data})),
      );
    }
    // What is gone already does not have to be deleted.
    if (name == 'remove' && api.shapeOf(ref) == null) return undefined;
    final shape = api.needShape(ref);
    final page = api.pageOf(ref)!;
    switch (name) {
      case 'resize':
        _resize(ref, arg(0), arg(1));
      case 'rotate':
        final angle = needNumber('rotate-angle', arg(0));
        final center = asJson(arg(1));
        final at = center == null
            ? null
            : Offset(
                needNumber('rotate-center', center['x']),
                needNumber('rotate-center', center['y']),
              );
        api.needWrite(name, on: ref);
        _rotate(shape, angle, at);
      case 'clone':
        api.needWrite(name, on: ref);
        return _clone(shape);
      case 'remove':
        api.needWrite(name, on: ref);
        if (shape.isRoot) {
          throw NotValid(
            name,
            'Cannot remove the root shape of a page; to clear a page, remove '
            'the children of page.root',
          );
        }
        remove([shape.id]);
      case 'waitForLayoutUpdate':
        return api.context.waitForLayout(arg(0));
      case 'appendChild':
        final child = needChild(ref, arg(0), name);
        relocate(
          child,
          shape.id,
          !api.naturalChildOrdering || shape.isFlex ? 0 : shape.children.length,
        );
      case 'insertChild':
        final child = needChild(ref, arg(1), name);
        final index = needInt(name, arg(0));
        relocate(
          child,
          shape.id,
          !api.naturalChildOrdering || shape.isFlex
              ? shape.children.length - index
              : index,
        );
      case 'setParentIndex':
        final index = needInt(name, arg(0));
        api.needWrite(name, on: ref);
        if (isInsideCopy(page, shape)) throw NotValid(name, _inCopy);
        if (shape.isRoot) return undefined;
        final parent = page[shape.parentId]!;
        final rest = [
          for (final id in parent.children)
            if (id != shape.id) id,
        ];
        rest.insert(index.clamp(0, rest.length), shape.id);
        api.updatePage(
          page,
          (page) => page.withShapes({
            parent.id: parent.patched({'shapes': rest}),
          }),
        );
      case 'bringToFront':
        _stack(ref, StackOrder.front);
      case 'bringForward':
        _stack(ref, StackOrder.forward);
      case 'sendToBack':
        _stack(ref, StackOrder.back);
      case 'sendBackward':
        _stack(ref, StackOrder.backward);
      case 'addFlexLayout' || 'addGridLayout':
        final kind = name == 'addFlexLayout'
            ? LayoutKind.flex
            : LayoutKind.grid;
        if (shape.type != ShapeType.frame) {
          throw NotValid(name, ref.data['t']);
        }
        api.needWrite(name, on: ref);
        api.updatePage(
          page,
          (page) => addLayout(
            shape.hasLayout ? removeLayout(page, shape.id) : page,
            shape.id,
            kind,
            arrange: false,
          ),
        );
        return ref.part(kind.name);
      case 'makeMask' || 'removeMask':
        final masked = name == 'makeMask';
        if (shape.type != ShapeType.group || !masked && !shape.isMaskedGroup) {
          throw NotValid(name, ref.data['t']);
        }
        api.needWrite(name, on: ref);
        api.updatePage(
          page,
          (page) => withMask(page, shape.id, masked: masked),
        );
      case 'isMask':
        return shape.isMaskedGroup;
      case 'toD':
        return pathText(shape.pathData!);
      case 'export':
        final spec = parseExport(name, arg(0));
        if (!api.may('content:read')) {
          throw NotValid(name, "Plugin doesn't have 'content:read' permission");
        }
        return api.host.export(page, shape, spec);
      case 'addInteraction':
        return _addLink(ref, shape, arg(0), arg(1), arg(2));
      case 'removeInteraction':
        final link = arg(0);
        if (link is! PluginRef || link.kind != 'interaction') {
          throw NotValid(name, link);
        }
        api.needWrite(name);
        if (link.id != ref.id) {
          throw NotValid(name, "The interaction doesn't belong to this shape");
        }
        _removeLink(link);
      case 'addRulerGuide':
        if (!isSafeNumber(arg(1))) {
          throw NotValid(name, 'Value not a safe number');
        }
        final orientation = api.pages.needOrientation(name, arg(0));
        if (shape.type != ShapeType.frame) {
          throw NotValid(name, 'The shape is not a board');
        }
        api.needWrite(name, on: ref);
        return api.pages.addGuide(
          page,
          vertical: orientation == 'vertical',
          position:
              (arg(1)! as num).toDouble() +
              (orientation == 'vertical'
                  ? shape.selrect.left
                  : shape.selrect.top),
          board: shape.id,
        );
      case 'removeRulerGuide':
        api.pages.removeGuide(page, arg(0), name, on: ref);
      case 'applyToken':
        api.tokens.applyToShapes('applyToken', arg(0), [ref], arg(1));
      default:
        return _component(ref, page, shape, name, arguments);
    }
    return undefined;
  }

  PluginRef? _clone(Shape shape) {
    final page = api.openPage;
    late String id;
    api.change(() {
      final copy = cloneShapes(
        page,
        source: page,
        originals: [shape],
        // Boards end up next to it, as when duplicating by hand.
        delta: shape.type == ShapeType.frame && !shape.isComponentRoot
            ? Offset(shape.selrect.width + 50, 0)
            : Offset.zero,
      );
      id = copy.ids.first;
      editor.replacePage(
        api.label,
        (_) => copy.page,
        components: copy.components,
      );
    });
    return api.refOf(id);
  }

  /// Deletes layers, locked ones too. In copies they get hidden.
  void remove(List<String> ids) => api.change(() {
    final page = api.openPage;
    editor.apply(api.label, {
      for (final id in ids)
        if (page[id] case final shape? when shape.blocked)
          id: shape.patched(const {'blocked': false}),
    });
    editor.withSelection(ids, editor.deleteSelection);
  });

  // --- Components ---------------------------------------------------------

  static Iterable<Shape> _upFrom(PenpotPage page, Shape shape) => [
    shape,
    ...page.ancestorsOf(shape.id),
  ];

  Object? _component(
    PluginRef ref,
    PenpotPage page,
    Shape shape,
    String name,
    List<Object?> arguments,
  ) {
    Object? arg(int index) => arguments.elementAtOrNull(index);
    bool inMain() => _upFrom(page, shape).any((s) => s.isMainComponent);
    Shape? head() =>
        _upFrom(page, shape).where((s) => s.isComponentRoot).firstOrNull;
    Json? entry() => libraryComponent(
      api.document,
      '${shape.json['componentFile']}',
      '${shape.json['componentId']}',
    );
    switch (name) {
      case 'isComponentInstance':
        return shape.isCopy || inMain();
      case 'isComponentMainInstance':
        return inMain();
      case 'isComponentCopyInstance':
        return shape.isCopy;
      case 'isComponentRoot':
        return shape.json['componentRoot'] == true;
      case 'isComponentHead':
        return shape.isComponentRoot;
      case 'componentRefShape':
        final id = shape.json['shapeRef'];
        for (final page in api.document.pages) {
          if (page['$id'] case final main?) return api.refTo(page, main);
        }
        return null;
      case 'componentRoot':
        final root = _upFrom(
          page,
          shape,
        ).where((s) => s.json['componentRoot'] == true).firstOrNull;
        return root == null ? null : api.refTo(page, root);
      case 'componentHead':
        return switch (head()) {
          final found? when shape.isCopy || inMain() => api.refTo(page, found),
          _ => null,
        };
      case 'component':
        final json = head()?.json;
        return json == null || !(shape.isCopy || inMain())
            ? null
            : api.libraries.componentRef(
                '${json['componentFile']}',
                '${json['componentId']}',
              );
      case 'isVariantHead':
        return shape.isComponentRoot && entry()?['variantId'] != null;
      case 'isVariantContainer':
        return shape.isVariantContainer;
      case 'detach':
        api.needWrite(name, on: ref);
        if (shape.isCopy && shape.isComponentRoot) {
          api.updatePage(
            page,
            (page) => detachCopy(api.document, page, shape.id),
          );
        }
      case 'swapComponent':
        api.needWrite(name, on: ref);
        final target = arg(0);
        if (target is! PluginRef || target.kind != 'libraryComponent') {
          throw const NotValid('swapComponent', 'Component not valid');
        }
        if (!shape.isCopy) {
          throw const NotValid(
            'swapComponent',
            'The shape is not a component copy instance',
          );
        }
        final main = api.libraries.mainOf(target);
        if (main == null) {
          throw const NotValid('swapComponent', 'Component not valid');
        }
        if (swapLoops(page, shape, main.page, main.shape)) {
          throw const NotValid(
            'swapComponent',
            'The swap would create a component nesting loop',
          );
        }
        api.updatePage(
          page,
          (page) =>
              swapCopy(api.document, page, shape.id, main, keepsChanges: false),
        );
      case 'updateMain':
        api
          ..needWrite(name)
          ..needWrite(name, permission: 'library:write', on: ref);
        _needCopyHead(name, shape, entry(), 'copy head');
        if (isInsideCopy(page, shape)) {
          throw NotValid(
            name,
            'Cannot update the main from a shape inside another component copy',
          );
        }
        api.change(
          () => editor.withSelection([shape.id], editor.updateMainComponent),
        );
      case 'resetOverrides':
        api.needWrite(name, on: ref);
        if (!shape.isCopy) {
          throw NotValid(name, 'The shape is not a component copy instance');
        }
        _needCopyHead(name, shape, entry(), 'copy head');
        api.updatePage(
          page,
          (page) => resetCopy(api.document, page, shape.id) ?? page,
        );
      case 'switchVariant':
        api.needWrite(name, on: ref);
        final position = needInt('pos', arg(0), min: 0);
        final value = needText('value', arg(1));
        final set = editor.variants.setOf(shape);
        if (set == null ||
            position >= set.names.length ||
            !set.valuesOf(position).contains(value)) {
          throw NotValid(name, 'Shape, property, or value is not valid');
        }
        api.change(
          () => editor.withSelection([
            shape.id,
          ], () => editor.variants.switchTo(position, value)),
        );
      case 'combineAsVariants':
        final ids = arg(0);
        if (ids is! List || ids.isEmpty || !ids.every(isUuid)) {
          throw NotValid('ids', ids);
        }
        api.needWrite(name);
        return api.libraries.combine(
          'ids',
          {shape.id, ...ids.cast<String>()}.toList(),
        );
      default:
        return api.texts.call(ref, name, arguments);
    }
    return undefined;
  }

  void _needCopyHead(String code, Shape shape, Json? entry, String what) {
    if (!shape.isCopy || !shape.isComponentRoot) {
      throw NotValid(code, 'The shape is not a component $what');
    }
    if (entry == null || entry['deleted'] == true) {
      throw NotValid(code, 'The main component does not exist or is deleted');
    }
  }

  // --- Interactions -------------------------------------------------------

  /// Interactions have no identifier. So what is remembered is how one last
  /// looked and where it was, this way it is found again when others are
  /// removed.
  final List<({Json link, int index})> _links = [];

  PluginRef _linkRef(PluginRef shape, Json link, int index) {
    _links.add((link: link, index: index));
    return shape.part('interaction', {'n': _links.length - 1});
  }

  List<Json> _linksOf(PluginRef ref) =>
      asJsonList(api.shapeOf(ref)?.json['interactions']);

  int? _indexOf(PluginRef ref) {
    final (:link, :index) = _links[ref.data['n'] as int];
    final links = _linksOf(ref);
    final at = links.indexWhere((other) => sameJson(other, link));
    if (at >= 0) return at;
    return index < links.length ? index : null;
  }

  Object? _readLink(PluginRef ref, String name) {
    if (name == 'shape') {
      final page = api.pageOf(ref);
      return page == null ? null : api.refOf(ref.id, page);
    }
    final index = _indexOf(ref);
    if (index == null) return null;
    final link = Interaction(_linksOf(ref)[index]);
    return switch (name) {
      'trigger' => link.event,
      'delay' => link.json['delay'],
      'action' => _showAction(ref, link),
      _ => ApiPart.unknown(ref, name),
    };
  }

  Json _showAction(PluginRef ref, Interaction link) {
    final page = api.pageOf(ref);
    final target = api.refOf(link.destination, page);
    final json = link.json;
    return switch (link.action) {
      'navigate' => {
        'type': 'navigate-to',
        'destination': target,
        'preserveScrollPosition': link.preserveScroll,
        'animation': _showAnimation(json['animation']),
      },
      'open-overlay' || 'toggle-overlay' => {
        'type': link.action,
        'destination': target,
        'relativeTo': api.refOf(link.relativeTo, page),
        'position': json['overlayPosType'],
        'manualPositionLocation': json['overlayPosition'],
        'closeWhenClickOutside': json['closeClickOutside'],
        'addBackgroundOverlay': json['backgroundOverlay'],
        'animation': _showAnimation(json['animation']),
      },
      'close-overlay' => {
        'type': 'close-overlay',
        'destination': target,
        'animation': _showAnimation(json['animation']),
      },
      'prev-screen' => {'type': 'previous-screen'},
      _ => {'type': 'open-url', 'url': link.url},
    };
  }

  static Json? _showAnimation(Object? value) {
    final json = asJson(value);
    return json == null
        ? null
        : ({...json, 'type': json['animationType']}..remove('animationType'));
  }

  void _writeLink(PluginRef ref, String name, Object? value) {
    final shape = api.needShape(ref);
    final index = _indexOf(ref);
    final link = index == null ? null : Interaction(_linksOf(ref)[index]);
    void store(Interaction Function(Interaction link) edit) {
      api.needWrite(name);
      if (index == null) {
        throw NotValid(
          name,
          'The interaction is not part of the shape anymore',
        );
      }
      final next = edit(link!);
      _links[ref.data['n'] as int] = (link: next.json, index: index);
      final links = [..._linksOf(ref)]..[index] = next.json;
      _storeLinks(ref, links);
    }

    switch (name) {
      case 'trigger':
        _needTrigger(name, value, shape);
        store((link) => link.withEvent('$value'));
      case 'delay':
        final delay = needInt(name, value, min: 0);
        store((link) => link.withDelay(delay.toDouble()));
      case 'action':
        final patch = _parseAction(name, value, ref, shape);
        store((link) => Interaction({...link.json, ...patch}));
      default:
        ApiPart.unknown(ref, name);
    }
  }

  void _storeLinks(PluginRef ref, List<Json> links) =>
      api.update(ref, (shape) => shape.patched({'interactions': links}));

  static void _needTrigger(String code, Object? value, Shape shape) {
    if (!Interaction.events.containsKey(value) ||
        value == 'after-delay' && shape.type != ShapeType.frame) {
      throw NotValid(code, value);
    }
  }

  Object? _addLink(
    PluginRef ref,
    Shape shape,
    Object? trigger,
    Object? action,
    Object? delay,
  ) {
    const code = 'addInteraction';
    _needTrigger(code, trigger, shape);
    final patch = _parseAction(code, action, ref, shape);
    final wait = delay == null ? null : needInt(code, delay, min: 0);
    api.needWrite(code);
    final base = Interaction({
      'eventType': 'click',
      'actionType': 'navigate',
      'preserveScroll': false,
      ...patch,
    }).withEvent('$trigger');
    final link = wait == null ? base : base.withDelay(wait.toDouble());
    final page = api.pageOf(ref)!;
    final index = _linksOf(ref).length;
    // If it leads to a board, a flow is created the first time.
    api.updatePage(
      page,
      (page) => PrototypeEditor.withLink(page, shape.id, link),
    );
    return _linkRef(ref, _linksOf(ref)[index], index);
  }

  Object? _removeLink(PluginRef ref) {
    api.needWrite('remove');
    final index = _indexOf(ref);
    if (index != null) {
      _storeLinks(ref, [..._linksOf(ref)]..removeAt(index));
    }
    return undefined;
  }

  Json _parseAction(String code, Object? value, PluginRef ref, Shape shape) {
    final source = asJson(value);
    if (source == null) throw NotValid(code, value);
    String? boardIn(String key, {bool anyShape = false}) {
      final target = source[key];
      if (target == null) return null;
      if (target is! PluginRef ||
          !target.isShape ||
          target.page != ref.page ||
          target.file != ref.file) {
        throw NotValid(code, value);
      }
      if (anyShape) return target.id;
      final board = api.shapeOf(target);
      if (board == null ||
          board.type != ShapeType.frame ||
          board.id == shape.id ||
          board.id == (shape.json['frameId'] ?? kRootId)) {
        throw NotValid(code, value);
      }
      return board.id;
    }

    bool? flag(String key) => switch (source[key]) {
      null => null,
      final bool value => value,
      _ => throw NotValid(code, value),
    };

    switch (source['type']) {
      case 'navigate-to':
        return {
          'actionType': 'navigate',
          'destination': ?boardIn('destination'),
          'preserveScroll': ?flag('preserveScrollPosition'),
          'animation': ?_parseAnimation(code, source['animation'], push: true),
        };
      case 'open-overlay' || 'toggle-overlay':
        final position = needOneOf(
          code,
          source['position'] ?? 'center',
          Interaction.positions.keys.toSet(),
        );
        final at = asJson(source['manualPositionLocation']);
        return {
          'actionType': source['type'],
          'destination': ?boardIn('destination'),
          'positionRelativeTo': ?boardIn('relativeTo', anyShape: true),
          'overlayPosType': position,
          if (at != null)
            'overlayPosition': {
              'x': needNumber(code, at['x']),
              'y': needNumber(code, at['y']),
            },
          'closeClickOutside': ?flag('closeWhenClickOutside'),
          'backgroundOverlay': ?flag('addBackgroundOverlay'),
          'animation': ?_parseAnimation(code, source['animation']),
        };
      case 'close-overlay':
        return {
          'actionType': 'close-overlay',
          'destination': ?boardIn('destination'),
          'animation': ?_parseAnimation(code, source['animation']),
        };
      case 'previous-screen':
        return {'actionType': 'prev-screen'};
      case 'open-url':
        final url = source['url'];
        final whole = url is String ? Interaction.normalizeUrl(url) : null;
        if (whole == null) throw NotValid(code, value);
        return {'actionType': 'open-url', 'url': whole};
      default:
        throw NotValid(code, value);
    }
  }

  static Json? _parseAnimation(
    String code,
    Object? value, {
    bool push = false,
  }) {
    if (value == null) return null;
    final source = asJson(value);
    final type = source?['type'];
    if (source == null ||
        !Interaction.animations.containsKey(type) ||
        type == 'push' && !push) {
      throw NotValid(code, value);
    }
    const directions = {'right', 'left', 'up', 'down'};
    return {
      'animationType': type,
      'duration': needInt(code, source['duration']),
      'easing': needOneOf(
        code,
        source['easing'] ?? 'linear',
        Interaction.easings.keys.toSet(),
      ),
      if (type == 'slide') ...{
        'way': needOneOf(code, source['way'], const {'in', 'out'}),
        'offsetEffect': source['offsetEffect'] == true,
      },
      if (type != 'dissolve')
        'direction': needOneOf(code, source['direction'], directions),
    };
  }
}
