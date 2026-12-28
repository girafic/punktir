import 'package:flutter/widgets.dart';

import '../editor/editor_controller.dart';
import '../format/json_utils.dart';
import '../l10n/l10n.dart';
import '../model/shape.dart';
import 'controls.dart';
import 'theme.dart';

/// Section “Imported SVG attributes”, `svg_attrs.cljs` in Penpot: what is left
/// of an SVG and has no setting of its own.
class SvgAttrsSection extends StatelessWidget {
  const SvgAttrsSection({
    super.key,
    required this.controller,
    required this.shape,
  });

  final EditorController controller;
  final Shape shape;

  static bool appliesTo(List<Shape> shapes) =>
      shapes.length == 1 && (_attrsOf(shapes.single)?.isNotEmpty ?? false);

  static Json? _attrsOf(Shape shape) => asJson(shape.json['svgAttrs']);

  /// These really have this name in SVG. All others have a hyphen there, even
  /// if the file writes them as one word.
  static const Set<String> _camel = {
    'attributeName',
    'baseFrequency',
    'clipPathUnits',
    'diffuseConstant',
    'edgeMode',
    'filterUnits',
    'gradientTransform',
    'gradientUnits',
    'kernelMatrix',
    'lengthAdjust',
    'markerHeight',
    'markerUnits',
    'markerWidth',
    'maskContentUnits',
    'maskUnits',
    'numOctaves',
    'pathLength',
    'patternContentUnits',
    'patternTransform',
    'patternUnits',
    'preserveAspectRatio',
    'primitiveUnits',
    'refX',
    'refY',
    'specularConstant',
    'specularExponent',
    'spreadMethod',
    'startOffset',
    'stdDeviation',
    'stitchTiles',
    'surfaceScale',
    'tableValues',
    'textLength',
    'viewBox',
    'xChannelSelector',
    'yChannelSelector',
  };

  /// Notation in SVG.
  static String nameOf(String key) {
    if (key == 'className' || key == 'class-name') return 'class';
    if (_camel.contains(key)) return key;
    return key.replaceAllMapped(
      RegExp('[A-Z]'),
      (match) => '-${match[0]!.toLowerCase()}',
    );
  }

  void _put(List<String> path, String? value) => controller.updateSelected(
    value == null ? tr('Remove SVG attribute') : tr('SVG attribute'),
    (shape) {
      final next = _patched(_attrsOf(shape) ?? const {}, path, value);
      return next.isEmpty
          ? shape.patched(const {}, remove: const ['svgAttrs'])
          : shape.patched({'svgAttrs': next});
    },
  );

  /// An empty `style` is dropped with its last entry.
  static Json _patched(Json attrs, List<String> path, String? value) {
    final key = path.first;
    if (path.length > 1) {
      final inner = _patched(
        asJson(attrs[key]) ?? const {},
        path.sublist(1),
        value,
      );
      return inner.isEmpty ? ({...attrs}..remove(key)) : {...attrs, key: inner};
    }
    return value == null ? ({...attrs}..remove(key)) : {...attrs, key: value};
  }

  @override
  Widget build(BuildContext context) => PpSection(
    title: tr('Imported SVG Attributes'),
    children: _rows(context, _attrsOf(shape) ?? const {}, const []),
  );

  List<Widget> _rows(BuildContext context, Json attrs, List<String> above) {
    final type = PpTheme.of(context).type;
    return [
      for (final MapEntry(:key, :value) in attrs.entries)
        if (asJson(value) case final inner?) ...[
          Text(nameOf(key), style: type.bodySmallMuted),
          ..._rows(context, inner, [...above, key]),
        ] else
          Row(
            children: [
              SizedBox(
                width: 84,
                child: Text(
                  nameOf(key),
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: type.bodySmallMuted,
                ),
              ),
              const SizedBox(width: Sp.xs),
              Expanded(
                child: PpTextField(
                  key: ValueKey('${shape.id}/${above.join('/')}/$key'),
                  value: '$value',
                  onSubmitted: (text) => _put([...above, key], text),
                ),
              ),
              PpIconButton(
                icon: 'remove',
                label: tr('Remove attribute {0}', [nameOf(key)]),
                onTap: () => _put([...above, key], null),
              ),
            ],
          ),
    ];
  }
}
