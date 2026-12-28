import 'dart:async';

import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';

import '../editor/editor_controller.dart';
import '../editor/variants.dart';
import '../format/json_utils.dart';
import '../l10n/l10n.dart';
import '../model/document.dart';
import '../model/library.dart';
import '../model/paint_source.dart';
import '../model/shape.dart';
import '../platform/file_gateway.dart';
import '../platform/links.dart';
import '../render/paints.dart';
import '../spec/css.dart';
import '../spec/css_values.dart';
import '../spec/export_files.dart';
import '../spec/html.dart';
import '../spec/media_url.dart';
import '../spec/style_sections.dart';
import '../spec/svg_export.dart';
import 'code_view.dart';
import 'controls.dart';
import 'export_section.dart';
import 'history_panel.dart';
import 'layers_panel.dart';
import 'theme.dart';
import 'tooltip.dart';

enum _View {
  styles('Styles'),
  computed('Computed'),
  code('Code');

  const _View(this._label);

  final String _label;
  String get label => tr(_label);
}

/// Tab “Inspect”: sizes, styles and code of the selection for handing over to
/// development. Structure from `main/ui/inspect` of Penpot.
class InspectPanel extends StatefulWidget {
  const InspectPanel({
    super.key,
    required this.controller,
    required this.onExport,
    required this.onWiden,
  });

  final EditorController controller;
  final FutureOr<void> Function() onExport;

  /// Makes the sidebar wide enough for code, and narrow again.
  final VoidCallback onWiden;

  @override
  State<InspectPanel> createState() => _InspectPanelState();
}

class _InspectPanelState extends State<InspectPanel> {
  // Stays for the next selection and after switching the tab.
  static _View _view = _View.styles;
  static ColorFormat _colors = ColorFormat.hex;

  static const String _guide = 'https://help.penpot.app/user-guide/inspect/';

  EditorController get _controller => widget.controller;

  String _imageUrl(String id, {bool embed = false}) =>
      mediaUrl(_controller.document!, id, embed: embed) ?? '';

  @override
  Widget build(BuildContext context) {
    final page = _controller.page;
    final shapes = _controller.selectedShapes;
    if (page == null || shapes.isEmpty) {
      _view = _View.styles;
      return _empty();
    }
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        _header(context, page, shapes),
        Padding(
          padding: const EdgeInsets.symmetric(horizontal: Sp.m, vertical: Sp.s),
          child: Row(
            spacing: Sp.s,
            children: [
              Expanded(
                child: Text(
                  tr('Layer info'),
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: PpTheme.of(context).type.titleSmall,
                ),
              ),
              SizedBox(
                width: 72,
                child: PpSelect(
                  label: tr('Select color space'),
                  value: _colors.label,
                  selected: _colors.name,
                  options: () => [
                    for (final format in ColorFormat.values)
                      PpOption(format.name, format.label),
                  ],
                  onSelected: (option) => setState(
                    () => _colors = ColorFormat.values.byName(option.id),
                  ),
                ),
              ),
              SizedBox(
                width: 110,
                child: PpSelect(
                  label: tr('Switch inspect tab'),
                  value: _view.label,
                  selected: _view.name,
                  options: () => [
                    for (final view in _View.values)
                      PpOption(view.name, view.label),
                  ],
                  onSelected: (option) =>
                      setState(() => _view = _View.values.byName(option.id)),
                ),
              ),
            ],
          ),
        ),
        Expanded(
          child: _view == _View.code
              ? _Code(
                  // Anew with every change, otherwise there would be old code.
                  key: ValueKey(_colors),
                  document: _controller.document!,
                  page: page,
                  shapes: shapes,
                  colors: _colors,
                  onWiden: widget.onWiden,
                )
              : _styles(page, shapes),
        ),
      ],
    );
  }

  Widget _empty() => SingleChildScrollView(
    child: Column(
      children: [
        PanelHint(
          icon: 'code',
          text: tr(
            'Select a shape, board or group to inspect their properties '
            'and code',
          ),
        ),
        PanelHint(
          icon: 'help',
          text: tr(
            "If you want to know more about design inspect visit Penpot's help "
            'center',
          ),
        ),
        const SizedBox(height: 32),
        PpButton(
          label: tr('More info'),
          onTap: () => unawaited(openLink(_guide)),
        ),
      ],
    ),
  );

  Widget _header(BuildContext context, PenpotPage page, List<Shape> shapes) {
    final theme = PpTheme.of(context);
    final shape = shapes.first;
    final subtitle = shapes.length > 1
        ? null
        : shape.isVariantContainer || shape.isMainComponent
        ? shape.json['variantId'] == null
              ? tr('Main component')
              : tr('Variant')
        : shape.isComponentRoot
        ? trIn('component', 'Copy')
        : null;
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: Sp.m, vertical: Sp.m),
      child: Row(
        spacing: Sp.s,
        children: [
          PpIcon.small(shapes.length > 1 ? 'layers' : layerIcon(shape)),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  shapes.length > 1
                      ? tr('{0} selected', [shapes.length])
                      : shape.name,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: theme.type.titleSmall,
                ),
                if (subtitle != null)
                  Text(subtitle, style: theme.type.bodySmallMuted),
              ],
            ),
          ),
        ],
      ),
    );
  }

  /// Name of the token on an attribute, as long as it still applies.
  String? _tokenOf(Shape shape, String attribute) {
    final name = asJson(shape.json['appliedTokens'])?[attribute];
    final token = name is String ? _controller.tokens.resolved[name] : null;
    return token == null || token.error != null ? null : token.token.name;
  }

  String? _typographyOf(Json style) {
    final id = style['typographyRefId'];
    return id == null
        ? null
        : _controller.library.typographies
              .where((LibraryItem item) => item.id == id)
              .firstOrNull
              ?.name;
  }

  /// Name of the library color behind a fill or stroke.
  String? _colorOf(Json source, String prefix) {
    final id = source['${prefix}ColorRefId'];
    if (id == null) return null;
    final file = source['${prefix}ColorRefFile'];
    final library = file is String
        ? _controller.libraryOf(file)
        : _controller.library;
    return library.colors.where((item) => item.id == id).firstOrNull?.name;
  }

  /// Properties of a variant, also on its copies, or all values of a set.
  List<(String, String)> _variantOf(Shape shape) {
    if (shape.isVariantContainer) {
      final set = VariantSet.of(
        _controller.document!,
        _controller.page!,
        shape.id,
      );
      return [
        for (final (index, name) in (set?.names ?? const <String>[]).indexed)
          (name, set!.valuesOf(index).join(', ')),
      ];
    }
    final entry = _controller.library.components
        .where((item) => item.id == shape.json['componentId'])
        .firstOrNull
        ?.json;
    if (entry?['variantId'] == null) return const [];
    return [
      for (final property in asJsonList(entry!['variantProperties']))
        ('${property['name'] ?? ''}', '${property['value'] ?? ''}'),
    ];
  }

  String _tipOf(String token) =>
      '${tr('Resolved value:')} '
      '${_controller.tokens.resolved[token]?.label ?? ''}';

  Widget _image(String id) {
    final document = _controller.document!;
    final path = document.mediaToObject[id];
    final bytes = document.entries[path];
    if (path == null || bytes == null) return const SizedBox.shrink();
    final ending = path.split('.').last.toLowerCase();
    final kind = FileKind.values
        .where((kind) => kind.extension == (ending == 'jpeg' ? 'jpg' : ending))
        .firstOrNull;
    return Padding(
      padding: const EdgeInsets.all(Sp.m),
      child: Column(
        spacing: Sp.m,
        children: [
          Container(
            constraints: const BoxConstraints(maxHeight: 160),
            width: double.infinity,
            color: PpTheme.of(context).colors.backgroundSecondary,
            child: Image.memory(
              bytes,
              fit: BoxFit.contain,
              gaplessPlayback: true,
              semanticLabel: tr("Preview of the shape's fill image"),
              errorBuilder: (_, _, _) => const SizedBox.shrink(),
            ),
          ),
          if (kind != null)
            PpButton(
              label: tr('Download source image'),
              onTap: () => unawaited(
                FileGateway.save(
                  id.substring(id.length - 12),
                  bytes,
                  kind: kind,
                ),
              ),
            ),
        ],
      ),
    );
  }

  Widget _styles(PenpotPage page, List<Shape> shapes) {
    final named = _view == _View.styles;
    final sections = styleSections(
      page,
      shapes,
      colors: _colors,
      imageUrl: _imageUrl,
      tokenOf: named ? _tokenOf : null,
      typographyOf: _typographyOf,
      colorOf: named ? _colorOf : null,
      variantOf: named ? _variantOf : null,
    );
    final tokens = _controller.library.tokens;
    final themes = [
      for (final theme in tokens.themes)
        if (tokens.isThemeActive(theme)) theme.path,
    ];
    final sets = tokens.activeSets;
    return ListView(
      children: [
        if (named && (themes.isNotEmpty || sets.isNotEmpty))
          _StyleBox(
            section: SpecSection(tr('Token Sets & Themes'), [
              if (themes.isNotEmpty)
                SpecRow(
                  tr('Active themes'),
                  themes.join(', '),
                  themes.join(', '),
                ),
              if (sets.isNotEmpty)
                SpecRow(tr('Active sets'), sets.join(', '), sets.join(', ')),
            ]),
          ),
        for (final section in sections)
          _StyleBox(
            key: ValueKey(section.title),
            section: section,
            tipOf: _tipOf,
            image: _image,
          ),
        if (shapes.length == 1)
          if (_controller.annotations.of(shapes.single) case final text?)
            _Annotation(text),
        const SizedBox(height: Sp.s),
        ExportSection(controller: _controller, onExport: widget.onExport),
      ],
    );
  }
}

/// Collapsible box of a section, `style-box` in Penpot.
class _StyleBox extends StatefulWidget {
  const _StyleBox({
    super.key,
    required this.section,
    this.tipOf,
    this.image,
  });

  final SpecSection section;

  /// What the token with this name amounts to.
  final String Function(String token)? tipOf;

  /// Picture of an image from the file.
  final Widget Function(String id)? image;

  @override
  State<_StyleBox> createState() => _StyleBoxState();
}

class _StyleBoxState extends State<_StyleBox> {
  bool _open = true;

  @override
  Widget build(BuildContext context) {
    final theme = PpTheme.of(context);
    final section = widget.section;
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: Sp.m, vertical: Sp.s),
      decoration: BoxDecoration(
        color: Color.lerp(
          theme.colors.backgroundPrimary,
          theme.colors.backgroundSecondary,
          0.4,
        ),
        border: Border(
          bottom: BorderSide(color: theme.colors.backgroundPrimary, width: 2),
        ),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          PpSectionTitle(
            title: section.title,
            open: _open,
            onToggle: () => setState(() => _open = !_open),
            trailing: section.shorthand == null
                ? null
                : _CopyButton(
                    label: tr('Copy CSS shorthand to clipboard'),
                    text: () => section.shorthand!,
                  ),
          ),
          if (_open)
            for (final (index, row) in section.rows.indexed) ...[
              _SpecRowView(
                key: ValueKey((index, row.term)),
                row: row,
                tip: row.token == null ? null : widget.tipOf?.call(row.token!),
              ),
              if (row.image case final id?) ?widget.image?.call(id),
            ],
        ],
      ),
    );
  }
}

/// Annotation of the selected component.
class _Annotation extends StatelessWidget {
  const _Annotation(this.text);

  final String text;

  @override
  Widget build(BuildContext context) => Padding(
    padding: const EdgeInsets.symmetric(horizontal: Sp.m, vertical: Sp.s),
    child: Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        PpSectionTitle(
          title: tr('Annotation'),
          trailing: _CopyButton(label: tr('Copy annotation'), text: () => text),
        ),
        Text(text, style: PpTheme.of(context).type.bodySmall),
      ],
    ),
  );
}

/// Button that briefly shows a check mark after copying.
class _CopyButton extends StatefulWidget {
  const _CopyButton({required this.label, required this.text});

  final String label;
  final String Function() text;

  @override
  State<_CopyButton> createState() => _CopyButtonState();
}

/// Remembers for a second that something was copied.
mixin _Copies<T extends StatefulWidget> on State<T> {
  bool copied = false;
  Timer? _timer;

  void copy(String text) {
    unawaited(Clipboard.setData(ClipboardData(text: text)));
    _timer?.cancel();
    setState(() => copied = true);
    _timer = Timer(const Duration(seconds: 1), () {
      if (mounted) setState(() => copied = false);
    });
  }

  @override
  void dispose() {
    _timer?.cancel();
    super.dispose();
  }
}

class _CopyButtonState extends State<_CopyButton> with _Copies {
  @override
  Widget build(BuildContext context) => PpIconButton(
    icon: copied ? 'tick' : 'clipboard',
    label: widget.label,
    onTap: () => copy(widget.text()),
  );
}

class _SpecRowView extends StatefulWidget {
  const _SpecRowView({super.key, required this.row, this.tip});

  final SpecRow row;
  final String? tip;

  @override
  State<_SpecRowView> createState() => _SpecRowViewState();
}

class _SpecRowViewState extends State<_SpecRowView> with _Copies {
  @override
  Widget build(BuildContext context) {
    final theme = PpTheme.of(context);
    final colors = theme.colors;
    final row = widget.row;
    final value = PpTooltip(
      message: widget.tip ?? tr('Copy to clipboard'),
      child: Semantics(
        button: true,
        label: tr('Copy {0}', [row.term]),
        child: Hover(
          builder: (context, hovered) => GestureDetector(
            behavior: HitTestBehavior.opaque,
            onTap: () => copy(row.copy),
            child: Container(
              constraints: const BoxConstraints(minHeight: 36),
              padding: const EdgeInsets.all(Sp.s),
              decoration: BoxDecoration(
                color: hovered ? colors.backgroundTertiary : null,
                borderRadius: BorderRadius.circular(4),
                border: Border.all(
                  color: copied
                      ? colors.accentTertiary
                      : colors.accentTertiary.withValues(alpha: 0),
                ),
              ),
              child: Row(
                spacing: Sp.s,
                children: [
                  if (row.swatch case final swatch?) SpecSwatch(swatch),
                  Expanded(
                    child: Text(
                      row.token ?? row.detail,
                      maxLines: row.isText ? 8 : 1,
                      overflow: TextOverflow.ellipsis,
                      style: row.token != null
                          ? theme.type.code.copyWith(
                              color: colors.tokenForeground,
                            )
                          : theme.type.bodySmall,
                    ),
                  ),
                  // The token takes precedence, its value comes after it.
                  if (row.token != null && row.token != row.detail)
                    Flexible(
                      child: Text(
                        row.detail,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: theme.type.bodySmallMuted,
                      ),
                    ),
                  if (hovered || copied)
                    PpIcon.small(copied ? 'tick' : 'clipboard'),
                ],
              ),
            ),
          ),
        ),
      ),
    );
    if (row.isText) return value;
    return Row(
      children: [
        Expanded(
          flex: 3,
          child: Text(row.term, style: theme.type.bodySmallMuted),
        ),
        Expanded(flex: 6, child: value),
      ],
    );
  }
}

Gradient _gradient(GradientSpec g) {
  final (colors, offsets) = fineStops(g.colors, g.offsets);
  return g.radial
      ? RadialGradient(colors: colors, stops: offsets)
      : LinearGradient(
          begin: Alignment(g.start.dx * 2 - 1, g.start.dy * 2 - 1),
          end: Alignment(g.end.dx * 2 - 1, g.end.dy * 2 - 1),
          colors: colors,
          stops: offsets,
        );
}

/// Color or gradient as a small field.
class SpecSwatch extends StatelessWidget {
  const SpecSwatch(this.source, {super.key, this.size = 16});

  final PaintSource source;
  final double size;

  @override
  Widget build(BuildContext context) => Container(
    width: size,
    height: size,
    decoration: BoxDecoration(
      color: source.color,
      gradient: switch (source.gradient) {
        null => null,
        final g => _gradient(g),
      },
      borderRadius: BorderRadius.circular(4),
      border: Border.all(color: PpTheme.of(context).colors.accentDefault),
    ),
  );
}

/// CSS and HTML or SVG of the selection.
class _Code extends StatefulWidget {
  const _Code({
    super.key,
    required this.document,
    required this.page,
    required this.shapes,
    required this.colors,
    required this.onWiden,
  });

  final PenpotDocument document;
  final PenpotPage page;
  final List<Shape> shapes;
  final ColorFormat colors;
  final VoidCallback onWiden;

  @override
  State<_Code> createState() => _CodeState();
}

class _CodeState extends State<_Code> {
  static bool _asSvg = false;

  bool _showCss = true;
  bool _showMarkup = true;
  late String _css;
  late String _markup;

  @override
  void initState() {
    super.initState();
    _write();
  }

  @override
  void didUpdateWidget(_Code oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (!identical(oldWidget.page, widget.page) ||
        oldWidget.shapes.length != widget.shapes.length ||
        oldWidget.shapes.indexed.any(
          (entry) => entry.$2.id != widget.shapes[entry.$1].id,
        )) {
      _write();
    }
  }

  /// Page without anything hidden on the selection itself.
  PenpotPage get _page => widget.shapes.fold(widget.page, pageForExport);
  List<Shape> get _roots => [
    for (final shape in widget.shapes) _page[shape.id]!,
  ];

  String _url(String id, {required bool embed}) =>
      mediaUrl(widget.document, id, embed: embed) ?? '';

  /// For reading there are only names instead of the images, when copying they
  /// are included completely.
  String _cssText({required bool embed}) => CssWriter.sheet(
    _page,
    _roots,
    imageUrl: (id) => _url(id, embed: embed),
    colors: widget.colors,
  );

  String _markupText({required bool embed}) => _asSvg
      ? SvgExport(_page, imageUrl: (id) => _url(id, embed: embed)).write(_roots)
      : htmlOf(_page, _roots, imageUrl: (id) => _url(id, embed: embed));

  void _write() {
    _css = _cssText(embed: false);
    _markup = _markupText(embed: false);
  }

  @override
  Widget build(BuildContext context) => Padding(
    padding: const EdgeInsets.fromLTRB(Sp.m, 0, Sp.m, Sp.m),
    child: Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      spacing: Sp.s,
      children: [
        _CopyAll(
          text: () => htmlPage(
            _page,
            _roots,
            imageUrl: (id) => _url(id, embed: true),
            colors: widget.colors,
          ),
        ),
        ..._block(
          title: const Align(
            alignment: Alignment.centerLeft,
            child: PpHeadline('CSS'),
          ),
          open: _showCss,
          onToggle: () => setState(() => _showCss = !_showCss),
          copyLabel: tr('Copy CSS'),
          copy: () => _cssText(embed: true),
          view: CodeView(code: _css, language: CodeLanguage.css),
        ),
        ..._block(
          title: PpTextChoice<bool>(
            options: const [(false, 'HTML'), (true, 'SVG')],
            value: _asSvg,
            onChanged: (value) => setState(() {
              _asSvg = value;
              _markup = _markupText(embed: false);
            }),
          ),
          open: _showMarkup,
          onToggle: () => setState(() => _showMarkup = !_showMarkup),
          copyLabel: _asSvg ? tr('Copy SVG') : tr('Copy HTML'),
          copy: () => _markupText(embed: true),
          view: CodeView(code: _markup, language: CodeLanguage.markup),
        ),
        if (!_showCss && !_showMarkup) const Spacer(),
      ],
    ),
  );

  List<Widget> _block({
    required Widget title,
    required bool open,
    required VoidCallback onToggle,
    required String copyLabel,
    required String Function() copy,
    required Widget view,
  }) => [
    SizedBox(
      height: kControlHeight,
      child: Row(
        children: [
          PpIconButton(
            icon: open ? 'arrow-down' : 'arrow-right',
            label: open ? tr('Collapse code') : tr('Expand code'),
            width: Sp.xxl,
            small: true,
            onTap: onToggle,
          ),
          Expanded(child: title),
          PpIconButton(
            icon: 'code',
            label: tr('Widen panel'),
            onTap: widget.onWiden,
          ),
          _CopyButton(label: copyLabel, text: copy),
        ],
      ),
    ),
    if (open)
      Expanded(
        child: DecoratedBox(
          decoration: BoxDecoration(
            color: PpTheme.of(context).colors.backgroundTertiary,
            borderRadius: BorderRadius.circular(8),
          ),
          child: ClipRRect(borderRadius: BorderRadius.circular(8), child: view),
        ),
      ),
  ];
}

class _CopyAll extends StatefulWidget {
  const _CopyAll({required this.text});

  final String Function() text;

  @override
  State<_CopyAll> createState() => _CopyAllState();
}

class _CopyAllState extends State<_CopyAll> with _Copies {
  @override
  Widget build(BuildContext context) => PpButton(
    label: copied ? tr('Copied') : tr('Copy all code'),
    onTap: () => copy(widget.text()),
  );
}
