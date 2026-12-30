import 'package:flutter/widgets.dart';

import '../editor/editor_controller.dart';
import '../editor/paint_edit.dart';
import '../editor/palette.dart';
import '../editor/shape_colors.dart';
import '../format/json_utils.dart';
import '../l10n/l10n.dart';
import '../model/document.dart';
import '../model/shape.dart';
import 'color_row.dart';
import 'color_tokens.dart';
import 'controls.dart';

/// Section “Selected colors”: all colors in a board, a group or several
/// elements. A change applies wherever the color occurs.
class SelectionColorsSection extends StatefulWidget {
  const SelectionColorsSection({
    super.key,
    required this.controller,
    required this.colors,
    required this.onNotice,
  });

  final EditorController controller;
  final List<UsedColor> colors;

  /// Gets the reason if something was not possible.
  final ValueChanged<String> onNotice;

  /// For a single text only if its parts have different colors.
  static bool appliesTo(List<Shape> shapes) =>
      shapes.length > 1 ||
      shapes.any(
        (shape) => shape.children.isNotEmpty || isMixed(shape, PaintKind.fill),
      );

  @override
  State<SelectionColorsSection> createState() => _SelectionColorsSectionState();
}

/// Colors of the libraries, plain ones and those with a token stay among
/// themselves.
enum _Origin { library, plain, token }

class _SelectionColorsSectionState extends State<SelectionColorsSection> {
  static const int _few = 3;

  /// From here on, the token is the one from when the color was found.
  static const int _many = 1000;

  /// Groups that show everything.
  final Set<_Origin> _whole = {};
  Set<String> _selection = const {};

  EditorController get _controller => widget.controller;

  final Map<UsedColor, String?> _tokens = {};
  PenpotPage? _tokensOn;

  /// Token attached to [color]. That means looking at every shape with it, so
  /// not again when they have only moved.
  String? _tokenOf(UsedColor color) {
    // Nearly as good, and nobody waits for it.
    if (color.places.length > _many) return color.token;
    final (page, before) = (_controller.page, _tokensOn);
    if (page == null) return null;
    if (!identical(page, before) &&
        (before == null || page.glideSince(before) == null)) {
      _tokens.clear();
    }
    _tokensOn = page;
    return _tokens.putIfAbsent(
      color,
      () => _controller.tokens.appliedAt(color.places),
    );
  }

  @override
  Widget build(BuildContext context) {
    if (!identical(_selection, _controller.selection)) {
      _selection = _controller.selection;
      _whole.clear();
    }
    final colors = widget.colors;
    if (colors.isEmpty) return const SizedBox.shrink();
    final groups = <_Origin, List<(int, UsedColor)>>{
      for (final origin in _Origin.values) origin: [],
    };
    for (final (index, color) in colors.indexed) {
      groups[color.token != null
              ? _Origin.token
              : color.isLinked
              ? _Origin.library
              : _Origin.plain]!
          .add((index, color));
    }
    return PpSection(
      title: tr('Selected colors'),
      children: [
        for (final MapEntry(key: origin, value: found) in groups.entries) ...[
          for (final (index, color)
              in _whole.contains(origin) ? found : found.take(_few))
            _row(index, color),
          if (!_whole.contains(origin) && found.length > _few)
            PpButton(
              label: switch (origin) {
                _Origin.library => tr('More library colors'),
                _Origin.plain => tr('More colors'),
                _Origin.token => tr('More color tokens'),
              },
              onTap: () => setState(() => _whole.add(origin)),
            ),
        ],
      ],
    );
  }

  Widget _row(int index, UsedColor color) {
    final gradient = color.gradient;
    // Linked colors are there with their name.
    final name = color.isLinked
        ? _controller
              .libraryOf('${color.paint['fillColorRefFile']}')
              .colors
              .where((item) => item.id == color.paint['fillColorRefId'])
              .firstOrNull
              ?.name
        : null;
    return Row(
      children: [
        Expanded(
          child: PpColorRow(
            color: parseHexColor(color.hex),
            hex: gradient == null ? color.hex : null,
            gradient: gradientSwatch(gradient),
            placeholder: gradient?['type'] == 'radial'
                ? tr('Radial gradient')
                : tr('Linear gradient'),
            link: name == null
                ? null
                : LinkedColor(
                    name: name,
                    onDetach: () => _controller.recolor(
                      color,
                      (paint) => {...paint}
                        ..remove('fillColorRefId')
                        ..remove('fillColorRefFile'),
                    ),
                  ),
            opacity: (color.opacity * 100).roundToDouble(),
            palette: () => _controller.palette,
            onColor: (hex, {gesture}) => _controller.recolor(
              color,
              (paint) => withColor(paint, 'fill', color: hex),
              mergeKey: gesture,
            ),
            onOpacity: (value, {required continuous}) => _controller.recolor(
              color,
              (paint) => withColor(paint, 'fill', opacity: value / 100),
              mergeKey: continuous ? 'selection-opacity/$index' : null,
            ),
            onLibrary: (item, fileId) => _controller.recolor(
              color,
              (paint) => withLibraryColor(paint, 'fill', item, fileId),
            ),
            tokens: ColorTokens(
              controller: _controller,
              applied: () => _tokenOf(color),
              onPicked: (token) {
                final notice = _controller.tokens.applyAt(token, color.places);
                if (notice != null) widget.onNotice(notice);
              },
              onDetached: (name) =>
                  _controller.tokens.releaseAt(name, color.places),
            ),
          ),
        ),
        PpIconButton(
          icon: 'move',
          label: tr('Select items using this style'),
          onTap: () => _controller.select(color.places.keys),
        ),
      ],
    );
  }
}
