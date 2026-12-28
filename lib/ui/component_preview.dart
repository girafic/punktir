import 'dart:math' as math;
import 'dart:typed_data';

import 'package:flutter/widgets.dart';

import '../editor/editor_controller.dart';
import '../model/document.dart';
import '../model/library.dart';
import '../render/canvas_renderer.dart';
import '../render/font_requests.dart';
import '../render/shape_painter.dart';
import 'controls.dart';
import 'theme.dart';

/// Thumbnails for a list of components, valid for a particular version of the
/// main component.
class ComponentPreviews {
  ComponentPreviews(this.controller, this.renderer);

  final EditorController controller;
  final CanvasRenderer renderer;

  final Map<String, ((int, int), Future<Uint8List>)> _images = {};

  /// `null` if the main component is missing.
  Future<Uint8List>? of(LibraryItem item) {
    final main = controller.mainOf(item);
    if (main == null) return null;
    final (:page, :shape) = main;
    final revision = (
      page.revisionOf(PenpotPage.rootChildOf(shape.id, page.objects)),
      FontRequests.revision,
    );
    final known = _images[item.id];
    if (known != null && known.$1 == revision) return known.$2;
    final area = ShapePainter.boundsForExport(page, shape);
    final longest = math.max(area.width, area.height);
    final image = renderer.renderPng(
      page,
      area,
      shapeId: shape.id,
      // Twice as fine as in the grid view, but do not blow up small icons.
      scale: math.min(2, 200 / math.max(longest, 1)),
    );
    _images[item.id] = (revision, image);
    return image;
  }
}

class ComponentPreview extends StatelessWidget {
  const ComponentPreview(
    this.item, {
    super.key,
    required this.previews,
    required this.size,
    this.radius = 4,
  });

  final LibraryItem item;
  final ComponentPreviews previews;
  final double size;
  final double radius;

  @override
  Widget build(BuildContext context) => Container(
    width: size,
    height: size,
    padding: const EdgeInsets.all(2),
    decoration: BoxDecoration(
      color: PpTheme.of(context).colors.canvas,
      borderRadius: BorderRadius.circular(radius),
    ),
    child: FutureBuilder<Uint8List>(
      future: previews.of(item),
      builder: (context, snapshot) => switch (snapshot.data) {
        final data? => Image.memory(
          data,
          gaplessPlayback: true,
          filterQuality: FilterQuality.medium,
        ),
        null => const Center(child: PpIcon('component')),
      },
    ),
  );
}
