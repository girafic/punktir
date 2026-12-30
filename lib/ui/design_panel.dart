import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter/widgets.dart';

import '../editor/editor_controller.dart';
import '../editor/paint_edit.dart';
import '../editor/token_apply.dart';
import '../format/json_utils.dart';
import '../l10n/l10n.dart';
import '../model/document.dart';
import '../model/shape.dart';
import '../render/canvas_renderer.dart';
import '../render/shape_painter.dart';
import 'arrange_bar.dart';
import 'board_presets.g.dart';
import 'color_row.dart';
import 'color_tokens.dart';
import 'component_section.dart';
import 'component_swap.dart';
import 'constraints_section.dart';
import 'controls.dart';
import 'export_section.dart';
import 'grid_section.dart';
import 'guides_section.dart';
import 'layout_section.dart';
import 'more_row.dart';
import 'paint_section.dart';
import 'pixel_grid.dart';
import 'selection_colors_section.dart';
import 'selection_kind.dart';
import 'selection_survey.dart';
import 'svg_attrs_section.dart';
import 'text_section.dart';
import 'theme.dart';

/// Right sidebar with the sections in Penpot's order. Without a selection it is
/// about the page.
class DesignPanel extends StatefulWidget {
  const DesignPanel({
    super.key,
    required this.controller,
    required this.onNotice,
    required this.onExport,
    required this.renderer,
  });

  final EditorController controller;

  /// Draws the preview when swapping components.
  final CanvasRenderer renderer;

  /// Gets the reason if something was not possible.
  final ValueChanged<String> onNotice;

  /// Exports the selection the way it is set up on it.
  final FutureOr<void> Function() onExport;

  @override
  State<DesignPanel> createState() => _DesignPanelState();
}

class _DesignPanelState extends State<DesignPanel> {
  /// One field per corner.
  bool _eachCorner = false;

  /// Kinds of blur whose value is shown.
  final Set<BlurKind> _openBlurs = {};

  /// Blend mode while others are only being tried out.
  String? _modeBefore;

  /// Selection that the corners belong to.
  Set<String> _selection = const {};

  /// Selection for which another component is currently being looked for.
  Set<String>? _swapping;

  late final SelectionSurvey _survey = SelectionSurvey(controller)
    ..addListener(_onSurvey);

  /// The sections above and below the measures, and what they were built for.
  /// While a very large selection is dragged, they rest.
  ({Set<String> selection, List<Widget> above, List<Widget> below})? _resting;

  EditorController get controller => widget.controller;
  ValueChanged<String> get onNotice => widget.onNotice;

  void _onSurvey() => setState(() {});

  @override
  void dispose() {
    _survey.dispose();
    super.dispose();
  }

  /// Common value of all shapes, otherwise `null`.
  static T? _common<T>(Iterable<Shape> shapes, T Function(Shape shape) read) {
    T? result;
    for (final shape in shapes) {
      final value = read(shape);
      if (result != null && value != result) return null;
      result = value;
    }
    return result;
  }

  NumberTokens _tokens(Set<String> attrs, {List<Shape>? of}) => NumberTokens(
    editor: controller.tokens,
    attrs: attrs,
    of: of == null ? null : () => of,
    onNotice: onNotice,
  );

  @override
  Widget build(BuildContext context) {
    // A different selection ends swapping.
    if (!setEquals(_swapping, controller.selection)) _swapping = null;
    if (!identical(_selection, controller.selection)) {
      _selection = controller.selection;
      _eachCorner = false;
    }
    final shapes = controller.selectedShapes;
    if (shapes.isEmpty) return _page(context);
    if (controller.grids.board case final grid?) return _grid(grid);
    if (controller.paths.shape case final path?) return _path(context, path);
    if (_swapping != null && controller.swaps.canSwap) {
      return ComponentSwapPanel(
        controller: controller,
        renderer: widget.renderer,
        onDone: () => setState(() => _swapping = null),
        onNotice: onNotice,
      );
    }
    _survey.look();
    var sections = _resting;
    if (sections == null ||
        !_survey.isLarge ||
        !controller.isInteracting ||
        !identical(sections.selection, controller.selection)) {
      final (:above, :below) = _sections(shapes);
      sections = (
        selection: controller.selection,
        above: above,
        below: below,
      );
      _resting = sections;
    }
    // A field in here does not end the editing of a text, otherwise the
    // selected part that the new value is meant for would be lost.
    return KeepsTextEditing(
      child: ListView(
        padding: const EdgeInsets.symmetric(vertical: Sp.s),
        children: [
          ...sections.above,
          _measures(context, shapes),
          ...sections.below,
        ],
      ),
    );
  }

  ({List<Widget> above, List<Widget> below}) _sections(List<Shape> shapes) {
    final text = switch (_survey.texts) {
      final texts? => TextSection(
        controller: controller,
        texts: texts,
        onNotice: onNotice,
      ),
      null => null,
    };
    // In a group, the texts are only part of it.
    final isGroup = SelectionKind.of(shapes) == SelectionKind.group;
    Widget paints(PaintKind kind) => PaintSection(
      controller: controller,
      shapes: shapes,
      kind: kind,
      onNotice: onNotice,
    );
    return (
      above: [
        ArrangeBar(controller: controller),
        CombineBar(controller: controller, onNotice: onNotice),
        _layer(shapes),
      ],
      below: [
        if (ComponentSection.appliesTo(controller))
          ComponentSection(
            controller: controller,
            onNotice: onNotice,
            onSwap: () => setState(() => _swapping = {...controller.selection}),
          ),
        LayoutSection(
          controller: controller,
          shapes: shapes,
          onNotice: onNotice,
        ),
        if (shapes.every(_hasConstraints))
          ConstraintsSection(controller: controller, shapes: shapes),
        if (!isGroup) ?text,
        for (final kind in const [PaintKind.fill, PaintKind.stroke])
          if (PaintSection.appliesTo(controller, kind)) paints(kind),
        if (SelectionColorsSection.appliesTo(shapes))
          SelectionColorsSection(
            controller: controller,
            colors: _survey.colors,
            onNotice: onNotice,
          ),
        if (PaintSection.appliesTo(controller, PaintKind.shadow))
          paints(PaintKind.shadow),
        _blur(shapes),
        if (isGroup) ?text,
        if (shapes.length == 1 && shapes.single.type == ShapeType.frame)
          GuidesSection(controller: controller, board: shapes.single),
        if (SvgAttrsSection.appliesTo(shapes))
          SvgAttrsSection(controller: controller, shape: shapes.single),
        ExportSection(controller: controller, onExport: widget.onExport),
      ],
    );
  }

  /// When editing a path, its points and its appearance count,
  /// `path-edition-options*` in Penpot.
  Widget _path(BuildContext context, Shape shape) {
    final paths = controller.paths;
    final board = controller.page?['${shape.json['frameId']}'];
    final origin = board == null || board.isRoot
        ? Offset.zero
        : board.selrect.topLeft;
    return ListView(
      padding: const EdgeInsets.symmetric(vertical: Sp.s),
      children: [
        ArrangeBar(controller: controller),
        if (paths.position case (:final x, :final y))
          Padding(
            padding: PpSection.padding.copyWith(bottom: Sp.l),
            child: _triple(
              PpNumberField(
                label: 'X',
                icon: 'character-x',
                value: x == null ? null : x - origin.dx,
                onChanged: (value, {required continuous}) => paths.moveTo(
                  x: value + origin.dx,
                  mergeKey: continuous ? 'nodes/x' : null,
                ),
              ),
              PpNumberField(
                label: 'Y',
                icon: 'character-y',
                value: y == null ? null : y - origin.dy,
                onChanged: (value, {required continuous}) => paths.moveTo(
                  y: value + origin.dy,
                  mergeKey: continuous ? 'nodes/y' : null,
                ),
              ),
            ),
          )
        else
          IgnorePointer(
            child: Opacity(opacity: 0.6, child: _measures(context, [shape])),
          ),
        for (final kind in PaintKind.values)
          if (kind.appliesTo(shape))
            PaintSection(
              controller: controller,
              shapes: [shape],
              kind: kind,
              onNotice: onNotice,
            ),
        _blur([shape]),
      ],
    );
  }

  /// When editing a grid it is only about that: the selected cells or the whole
  /// grid.
  Widget _grid(Shape grid) {
    final cells = controller.grids.cells;
    return ListView(
      padding: const EdgeInsets.symmetric(vertical: Sp.s),
      children: [
        ArrangeBar(controller: controller),
        if (cells.isEmpty)
          LayoutSection(
            controller: controller,
            shapes: [grid],
            onNotice: onNotice,
            editsGrid: true,
          )
        else
          PpSection(
            title: tr('Grid Cell'),
            children: [
              GridCellFields(
                controller: controller,
                grid: grid,
                cells: cells,
                onNotice: onNotice,
              ),
            ],
          ),
      ],
    );
  }

  Widget _page(BuildContext context) {
    final hex = controller.page?.background ?? '#E8E9EA';
    return ListView(
      padding: const EdgeInsets.symmetric(vertical: Sp.s),
      children: [
        PpSection(
          title: tr('Canvas background'),
          collapsible: false,
          children: [
            PpColorRow(
              color: parseHexColor(hex),
              hex: hex,
              opacity: null,
              palette: () => controller.palette,
              onColor: (value, {gesture}) =>
                  controller.setPageBackground(value, mergeKey: gesture),
              tokens: ColorTokens(
                controller: controller,
                applied: () => controller.tokens.pageToken,
                onPicked: (token) {
                  if (token.name == controller.tokens.pageToken) return;
                  final notice = controller.tokens.togglePage(token);
                  if (notice != null) onNotice(notice);
                },
                onDetached: (_) => controller.tokens.releasePage(),
              ),
            ),
          ],
        ),
        if (controller.page case final page?) _pixelGrid(page),
      ],
    );
  }

  Widget _pixelGrid(PenpotPage page) {
    final hex = PixelGridPainter.hexOf(page);
    final opacity = PixelGridPainter.opacityOf(page);
    return PpSection(
      title: tr('Pixel grid color'),
      collapsible: false,
      children: [
        PpColorRow(
          color: parseHexColor(hex),
          hex: hex,
          opacity: (opacity * 100).roundToDouble(),
          palette: () => controller.palette,
          onColor: (value, {gesture}) =>
              controller.setPixelGrid(value, opacity, mergeKey: gesture),
          onOpacity: (value, {required continuous}) => controller.setPixelGrid(
            hex,
            value / 100,
            mergeKey: continuous ? 'pixel-grid' : null,
          ),
        ),
      ],
    );
  }

  Widget _measures(BuildContext context, List<Shape> shapes) {
    final movable = shapes.every((s) => controller.positionBlocker(s) == null);
    final resizable = controller.canResizeSelection;
    // Penpot shows what at least one of several shapes has.
    final boards = [
      for (final shape in shapes)
        if (shape.type == ShapeType.frame) shape,
    ];
    final cornered = [
      for (final shape in shapes)
        if (shape.type == ShapeType.rect ||
            shape.type == ShapeType.frame ||
            shape.type == ShapeType.image)
          shape,
    ];
    final x = _common(shapes, (s) => controller.positionOf(s).dx);
    final y = _common(shapes, (s) => controller.positionOf(s).dy);
    final width = _common(shapes, (s) => s.selrect.width);
    final height = _common(shapes, (s) => s.selrect.height);
    bool isFree({required bool width}) =>
        resizable &&
        !shapes.any((s) => isSizedByLayout(controller.page!, s, width: width));
    final clips = boards.every((s) => s.clipsContent);
    final inViewer = boards.every((s) => s.json['hideInViewer'] != true);
    return Padding(
      padding: PpSection.padding.copyWith(bottom: Sp.l),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        spacing: Sp.xs,
        children: [
          if (boards.length == shapes.length && resizable)
            _boardSize(shapes, width, height),
          _triple(
            PpNumberField(
              label: tr('Width'),
              icon: 'character-w',
              value: width,
              min: 0.01,
              enabled: isFree(width: true),
              tokens: _tokens(const {'width'}),
              onChanged: (value, {required continuous}) =>
                  controller.resizeEach(
                    tr('Width'),
                    (s) => Size(
                      value,
                      s.keepsRatio ? value / _ratio(s) : s.selrect.height,
                    ),
                    mergeKey: continuous ? 'width' : null,
                  ),
            ),
            PpNumberField(
              label: tr('Height'),
              icon: 'character-h',
              value: height,
              min: 0.01,
              enabled: isFree(width: false),
              tokens: _tokens(const {'height'}),
              onChanged: (value, {required continuous}) =>
                  controller.resizeEach(
                    tr('Height'),
                    (s) => Size(
                      s.keepsRatio ? value * _ratio(s) : s.selrect.width,
                      value,
                    ),
                    mergeKey: continuous ? 'height' : null,
                  ),
            ),
            _lock(shapes),
          ),
          _triple(
            PpNumberField(
              label: 'X',
              icon: 'character-x',
              value: x,
              enabled: movable,
              tokens: _tokens(const {'x'}),
              onChanged: (value, {required continuous}) => controller
                  .moveEachTo(x: value, mergeKey: continuous ? 'x' : null),
            ),
            PpNumberField(
              label: 'Y',
              icon: 'character-y',
              value: y,
              enabled: movable,
              tokens: _tokens(const {'y'}),
              onChanged: (value, {required continuous}) => controller
                  .moveEachTo(y: value, mergeKey: continuous ? 'y' : null),
            ),
          ),
          _triple(
            PpNumberField(
              label: tr('Rotation'),
              icon: 'rotation',
              value: _common(shapes, (s) => s.rotation),
              min: -359,
              max: 359,
              enabled: controller.canRotateSelection,
              tokens: _tokens(const {'rotation'}),
              onChanged: (value, {required continuous}) => controller
                  .rotateEach(value, mergeKey: continuous ? 'rotation' : null),
            ),
            cornered.isEmpty ? const SizedBox.shrink() : _radius(cornered),
            cornered.isEmpty
                ? null
                : PpIconButton(
                    icon: 'corner-radius',
                    label: _eachCorner
                        ? tr('Collapse independent radius')
                        : tr('Show independent radius'),
                    active: _eachCorner,
                    onTap: () => setState(() => _eachCorner = !_eachCorner),
                  ),
          ),
          if (cornered.isNotEmpty && _eachCorner) ..._corners(cornered),
          if (boards.isNotEmpty)
            Row(
              spacing: Sp.xs,
              children: [
                PpIconButton(
                  icon: 'clip-content',
                  label: tr('Clip content'),
                  active: clips,
                  onTap: () => controller.updateSelected(
                    tr('Clip content'),
                    (s) => s.patched({
                      'showContent': clips,
                    }, touch: 'show-content'),
                    where: (s) => s.type == ShapeType.frame,
                  ),
                ),
                PpIconButton(
                  icon: 'play',
                  label: tr('Show in view mode'),
                  active: inViewer,
                  onTap: () => controller.showBoardsInViewer(!inViewer),
                ),
              ],
            ),
        ],
      ),
    );
  }

  /// Two fields and room for a button to their right.
  static Widget _triple(Widget left, Widget right, [Widget? button]) => Row(
    spacing: Sp.xs,
    children: [
      Expanded(child: left),
      Expanded(child: right),
      button ?? const SizedBox(width: kControlHeight),
    ],
  );

  /// Presets for the size, and portrait or landscape.
  Widget _boardSize(List<Shape> shapes, double? width, double? height) {
    void resize(Size Function(Shape shape) size) =>
        controller.resizeEach(tr('Size'), size);
    final matching = kBoardPresets.indexWhere(
      (p) => p.width == width && p.height == height,
    );
    final tall = width == null || height == null || width == height
        ? null
        : height > width;
    return Row(
      spacing: Sp.xs,
      children: [
        Expanded(
          child: PpSelect(
            label: tr('Size presets'),
            value: tr('Size presets'),
            selected: '$matching',
            listWidth: 252,
            searchable: true,
            hint: tr('Search size preset'),
            emptyNote: tr('No matching size preset'),
            options: () => [
              for (final (index, preset) in kBoardPresets.indexed)
                PpOption(
                  '$index',
                  preset.name,
                  detail: '${preset.width} x ${preset.height}',
                  group: preset.group,
                ),
            ],
            onSelected: (option) {
              final preset = kBoardPresets[int.parse(option.id)];
              resize(
                (_) => Size(preset.width.toDouble(), preset.height.toDouble()),
              );
            },
          ),
        ),
        PpIconChoice(
          value: tall == null ? null : (tall ? 'vert' : 'horiz'),
          options: [
            ('vert', 'size-vertical', tr('Portrait')),
            ('horiz', 'size-horizontal', tr('Landscape')),
          ],
          onChanged: (value) => resize((s) {
            final size = s.selrect.size;
            return (size.height > size.width) == (value == 'vert')
                ? size
                : size.flipped;
          }),
        ),
        PpIconButton(
          icon: 'fit-content',
          label: tr('Resize to fit content'),
          onTap: shapes.any((s) => s.children.isNotEmpty)
              ? () => controller.fitBoards(
                  (board, child) => ShapePainter.boundsForExport(
                    controller.page!,
                    // If shadows stick out of the board anyway, they do not
                    // count.
                    board.clipsContent
                        ? child
                        : child.patched({'shadow': const <Object>[]}),
                  ),
                )
              : null,
        ),
      ],
    );
  }

  Widget _lock(List<Shape> shapes) {
    final locked = shapes.every((shape) => shape.keepsRatio);
    return PpIconButton(
      icon: locked ? 'lock' : 'unlock',
      label: locked ? tr('Unlock ratio') : tr('Lock ratio'),
      active: locked,
      onTap: controller.toggleProportions,
    );
  }

  /// Radius that applies at the visible corner [corner] of a flipped shape.
  /// Corners count clockwise from the top left.
  static int _storedCorner(Shape shape, int corner) {
    var result = corner;
    if (shape.json['flipX'] == true) result = const [1, 0, 3, 2][result];
    if (shape.json['flipY'] == true) result = const [3, 2, 1, 0][result];
    return result;
  }

  static bool _hasMixedCorners(List<Shape> shapes) =>
      shapes.any((s) => s.radii.any((r) => r != s.radii.first));

  void _setRadius(
    List<int> corners,
    double value, {
    required bool continuous,
  }) => controller.updateSelected(
    tr('Radius'),
    (s) => s.patched({
      for (final corner in corners) 'r${_storedCorner(s, corner) + 1}': value,
    }, touch: 'radius-group'),
    where: (s) =>
        s.type == ShapeType.rect ||
        s.type == ShapeType.frame ||
        s.type == ShapeType.image,
    mergeKey: continuous ? 'radius-${corners.first}-${corners.length}' : null,
  );

  Widget _radius(List<Shape> shapes) => PpNumberField(
    label: tr('Radius'),
    icon: 'corner-radius',
    min: 0,
    value: _hasMixedCorners(shapes)
        ? null
        : _common(shapes, (s) => s.radii.first),
    tokens: _tokens(const {'r1', 'r2', 'r3', 'r4'}, of: shapes),
    onChanged: (value, {required continuous}) =>
        _setRadius(const [0, 1, 2, 3], value, continuous: continuous),
  );

  List<Widget> _corners(List<Shape> shapes) {
    Widget corner(String label, int index) => PpNumberField(
      label: label,
      bare: true,
      min: 0,
      value: _common(shapes, (s) => s.radii[_storedCorner(s, index)]),
      tokens: _tokens({
        'r${_storedCorner(shapes.first, index) + 1}',
      }, of: shapes),
      onChanged: (value, {required continuous}) =>
          _setRadius([index], value, continuous: continuous),
    );
    // They are below the field for all corners, as wide as that one.
    Widget pair(Widget left, Widget right) => _triple(
      const SizedBox.shrink(),
      Row(
        spacing: Sp.xs,
        children: [
          Expanded(child: left),
          Expanded(child: right),
        ],
      ),
    );
    return [
      pair(
        corner(trIn('corner', 'Top left'), 0),
        corner(trIn('corner', 'Top right'), 1),
      ),
      pair(
        corner(trIn('corner', 'Bottom left'), 3),
        corner(trIn('corner', 'Bottom right'), 2),
      ),
    ];
  }

  static double _ratio(Shape s) =>
      s.selrect.height == 0 ? 1 : s.selrect.width / s.selrect.height;

  // --- Constraints --------------------------------------------------------

  /// What lies in a board without a layout or is placed freely in it can have
  /// constraints.
  bool _hasConstraints(Shape shape) {
    final parent = controller.page?[shape.parentId];
    return parent != null &&
        !parent.isRoot &&
        parent.type == ShapeType.frame &&
        (!parent.hasLayout || shape.isAbsolute);
  }

  // --- Layer --------------------------------------------------------------

  static List<PpOption> get _blendModes => [
    PpOption('normal', tr('Normal')),
    PpOption('darken', tr('Darken')),
    PpOption('multiply', tr('Multiply')),
    PpOption('color-burn', tr('Color burn')),
    PpOption('lighten', tr('Lighten')),
    PpOption('screen', tr('Screen')),
    PpOption('color-dodge', tr('Color dodge')),
    PpOption('overlay', tr('Overlay')),
    PpOption('soft-light', tr('Soft light')),
    PpOption('hard-light', tr('Hard light')),
    PpOption('difference', tr('Difference')),
    PpOption('exclusion', tr('Exclusion')),
    PpOption('hue', tr('Hue')),
    PpOption('saturation', tr('Saturation')),
    PpOption('color', tr('Color')),
    PpOption('luminosity', tr('Luminosity')),
  ];

  Widget _layer(List<Shape> shapes) {
    final mode =
        _modeBefore ??
        _common(shapes, (s) => s.json['blendMode'] as String? ?? 'normal');
    final hidden = shapes.every((s) => s.hidden);
    final blocked = shapes.every((s) => s.blocked);
    Shape blended(Shape shape, String mode) =>
        shape.patched({'blendMode': mode}, touch: 'layer-effects-group');
    return Padding(
      padding: PpSection.padding.copyWith(top: Sp.s, bottom: Sp.l),
      child: Row(
        spacing: Sp.xs,
        children: [
          Expanded(
            flex: 7,
            child: PpSelect(
              label: tr('Blend mode'),
              value:
                  _blendModes.where((o) => o.id == mode).firstOrNull?.label ??
                  '--',
              enabled: !hidden,
              options: () => _blendModes,
              onPreview: (option) {
                if (option == null) {
                  _modeBefore = null;
                  return controller.stopTrying();
                }
                _modeBefore = mode ?? '';
                controller.trySelected((s) => blended(s, option.id));
              },
              onSelected: (option) => controller.updateSelected(
                tr('Blend mode'),
                (s) => blended(s, option.id),
              ),
            ),
          ),
          Expanded(
            flex: 5,
            child: PpNumberField(
              label: tr('Opacity'),
              icon: 'percentage',
              value: _common(shapes, (s) => (s.opacity * 100).roundToDouble()),
              min: 0,
              max: 100,
              enabled: !hidden,
              tokens: _tokens(const {'opacity'}),
              onChanged: (value, {required continuous}) =>
                  controller.updateSelected(
                    tr('Opacity'),
                    (s) => s.patched({
                      'opacity': value / 100,
                    }, touch: 'layer-effects-group'),
                    mergeKey: continuous ? 'opacity' : null,
                  ),
            ),
          ),
          PpIconButton(
            icon: hidden ? 'hide' : 'shown',
            label: tr('Toggle layer visibility'),
            onTap: () => controller.setAllHidden(shapes, !hidden),
          ),
          PpIconButton(
            icon: blocked ? 'lock' : 'unlock',
            label: blocked ? tr('Unlock') : tr('Lock'),
            onTap: () => controller.setAllBlocked(shapes, !blocked),
          ),
        ],
      ),
    );
  }

  // --- Blur ---------------------------------------------------------------

  Widget _blur(List<Shape> shapes) {
    final kinds = [
      for (final kind in BlurKind.values)
        if (shapes.any((shape) => kind.of(shape) != null)) kind,
    ];
    final mixed = kinds.any(
      (kind) => shapes.any((shape) => kind.of(shape) == null),
    );
    final free = BlurKind.values.where((kind) => !kinds.contains(kind));
    return PpSection(
      title: switch (SelectionKind.of(shapes)) {
        SelectionKind.single => tr('Blur effects'),
        SelectionKind.group => tr('Group blur effects'),
        SelectionKind.several => tr('Selection blur effects'),
      },
      trailing: mixed || free.isEmpty
          ? null
          : PpIconButton(
              icon: 'add',
              label: tr('Add blur'),
              onTap: () => controller.updateSelected(
                tr('Add blur'),
                (s) => withBlur(s, kind: free.first, value: 4),
              ),
            ),
      children: [
        if (mixed)
          MixedRow(
            label: tr('Remove blur'),
            onRemove: () => controller.updateSelected(
              tr('Remove blur'),
              (s) =>
                  BlurKind.values.fold(s, (s, kind) => withBlur(s, kind: kind)),
            ),
          )
        else
          for (final kind in kinds) ..._blurRows(kind, kinds, shapes),
      ],
    );
  }

  List<Widget> _blurRows(
    BlurKind kind,
    List<BlurKind> kinds,
    List<Shape> shapes,
  ) {
    final blurs = [for (final shape in shapes) ?kind.of(shape)];
    final hidden = blurs.every((blur) => blur['hidden'] == true);
    final values = {for (final blur in blurs) doubleOr(blur['value'], 0)};
    final isOpen = _openBlurs.contains(kind);
    return [
      Row(
        children: [
          Expanded(
            child: MoreRow(
              isOpen: isOpen,
              onToggle: hidden
                  ? null
                  : () => setState(
                      () => isOpen
                          ? _openBlurs.remove(kind)
                          : _openBlurs.add(kind),
                    ),
              label: tr('Blur type'),
              value: kind.label,
              options: [
                for (final other in BlurKind.values)
                  if (other == kind || !kinds.contains(other))
                    PpOption(other.name, other.label),
              ],
              onSelected: (option) {
                final next = BlurKind.values.byName(option.id);
                if (_openBlurs.remove(kind)) _openBlurs.add(next);
                controller.updateSelected(
                  tr('Blur type'),
                  (s) => withBlurKind(s, kind, next),
                );
              },
            ),
          ),
          const SizedBox(width: Sp.xs),
          PpIconButton(
            icon: hidden ? 'hide' : 'shown',
            label: tr('Toggle blur'),
            onTap: () => controller.updateSelected(
              hidden ? tr('Show blur') : tr('Hide blur'),
              (s) => withBlur(s, kind: kind, hidden: !hidden),
            ),
          ),
          PpIconButton(
            icon: 'remove',
            label: tr('Remove blur'),
            onTap: () => controller.updateSelected(
              tr('Remove blur'),
              (s) => withBlur(s, kind: kind),
            ),
          ),
        ],
      ),
      if (isOpen && !hidden)
        Align(
          alignment: Alignment.centerLeft,
          child: SizedBox(
            // Three columns of the sidebar.
            width: 104,
            child: PpNumberField(
              label: trIn('blur', 'Value'),
              min: 0,
              value: values.length == 1 ? values.single : null,
              onChanged: (value, {required continuous}) =>
                  controller.updateSelected(
                    tr('Blur effects'),
                    (s) => withBlur(s, kind: kind, value: value),
                    mergeKey: continuous ? kind.key : null,
                  ),
            ),
          ),
        ),
    ];
  }
}
