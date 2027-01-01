import 'dart:async';
import 'dart:convert';
import 'dart:math' as math;

import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_svg/flutter_svg.dart';

import '../l10n/l10n.dart';
import '../platform/links.dart';
import '../plugins/plugin_desk.dart';
import '../plugins/plugin_manifest.dart';
import '../plugins/plugin_session.dart';
import 'above_keyboard.dart';
import 'canvas_menu.dart';
import 'controls.dart';
import 'dialogs.dart';
import 'plugin_web_view.dart';
import 'theme.dart';

const Color _shade = Color(0x99000000);

/// Shortcut for the manager, the same as in Penpot.
String get pluginKeys => MenuEntry.command('P', alt: true);

/// Manager of the plugins, `plugin-management-dialog` in Penpot.
Future<void> showPlugins(BuildContext context, PluginDesk desk) =>
    showPpPopover<void>(
      context,
      barrier: _shade,
      builder: (context) => _Dialog(
        title: tr('Plugins'),
        width: 472,
        child: SizedBox(height: 380, child: PluginManager(desk: desk)),
      ),
    );

/// Shows what [plugin] may do and asks for consent. [isUpdate] if it has
/// changed since the last time.
Future<bool> askToAllow(
  BuildContext context,
  PluginManifest plugin, {
  bool isUpdate = false,
}) async =>
    await showPpPopover<bool>(
      context,
      barrier: _shade,
      builder: (context) {
        final PpTheme(:colors, :type) = PpTheme.of(context);
        void close(bool agreed) => Navigator.of(context).pop(agreed);
        return CallbackShortcuts(
          bindings: {
            const SingleActivator(LogicalKeyboardKey.enter): () => close(true),
          },
          child: Focus(
            autofocus: true,
            child: _Dialog(
              title: isUpdate
                  ? tr('UPDATE THIS PLUGIN')
                  : tr('“{0}” wants access to', [plugin.name]),
              width: 412,
              child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  if (isUpdate) ...[
                    Text(
                      tr(
                        '“{0}” has changed since you last opened it. It can '
                        'now:',
                        [plugin.name],
                      ),
                      style: type.bodySmall,
                    ),
                    const SizedBox(height: Sp.xl),
                  ],
                  Flexible(
                    child: SingleChildScrollView(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.stretch,
                        spacing: Sp.xl,
                        children: [
                          for (final (icon, text) in _wishesOf(plugin))
                            Row(
                              spacing: Sp.l,
                              children: [
                                SvgPicture.asset(
                                  'assets/icons/$icon.svg',
                                  width: 24,
                                  height: 24,
                                  colorFilter: ColorFilter.mode(
                                    colors.accentPrimary,
                                    BlendMode.srcIn,
                                  ),
                                ),
                                Expanded(
                                  child: Text(text, style: type.bodySmallMuted),
                                ),
                              ],
                            ),
                        ],
                      ),
                    ),
                  ),
                  const SizedBox(height: Sp.xl),
                  Container(
                    padding: const EdgeInsets.all(Sp.l),
                    decoration: BoxDecoration(
                      color: colors.backgroundQuaternary,
                      borderRadius: BorderRadius.circular(4),
                    ),
                    child: Text(
                      tr(
                        'The plugin comes from {0} and not from Penpot or '
                        'this editor.',
                        [plugin.host.host],
                      ),
                      style: type.bodySmall,
                    ),
                  ),
                  const SizedBox(height: Sp.xxl),
                  Row(
                    spacing: Sp.m,
                    children: [
                      Expanded(
                        child: PpButton(
                          label: tr('Cancel'),
                          onTap: () => close(false),
                        ),
                      ),
                      Expanded(
                        child: PpButton(
                          label: tr('Allow'),
                          primary: true,
                          onTap: () => close(true),
                        ),
                      ),
                    ],
                  ),
                ],
              ),
            ),
          ),
        );
      },
    ) ??
    false;

/// What a plugin wants, in Penpot's order. Whoever may write also reads, then
/// only that one is there.
List<(String icon, String text)> _wishesOf(PluginManifest plugin) => [
  if (plugin.may('content:write'))
    ('oauth-1', tr('Read and modify the content of the open file.'))
  else if (plugin.may('content:read'))
    ('oauth-1', tr('Read the content of the open file.')),
  if (plugin.may('user:read'))
    ('oauth-2', tr('Read your name and the names of the others in the file.')),
  if (plugin.may('library:write'))
    ('oauth-3', tr('Read and modify your libraries and assets.'))
  else if (plugin.may('library:read'))
    ('oauth-3', tr('Read your libraries and assets.')),
  if (plugin.may('comment:write'))
    ('oauth-1', tr('Read and modify your comments and reply on your behalf.'))
  else if (plugin.may('comment:read'))
    ('oauth-1', tr('Read your comments and replies.')),
  if (plugin.may('allow:downloads'))
    ('oauth-1', tr('Offer files for download.')),
  if (plugin.may('allow:localstorage'))
    ('oauth-1', tr('Store its own data on this device.')),
  if (plugin.may('clipboard:write'))
    ('oauth-1', tr('Read and modify your clipboard.'))
  else if (plugin.may('clipboard:read'))
    ('oauth-1', tr('Read your clipboard.')),
];

/// Dialog with a cross at the top right.
class _Dialog extends StatelessWidget {
  const _Dialog({
    required this.title,
    required this.width,
    required this.child,
  });

  final String title;
  final double width;
  final Widget child;

  @override
  Widget build(BuildContext context) {
    final PpTheme(:colors, :type) = PpTheme.of(context);
    return SafeArea(
      child: Center(
        child: Container(
          width: width,
          margin: const EdgeInsets.all(Sp.xl),
          padding: const EdgeInsets.all(Sp.xxl),
          decoration: BoxDecoration(
            color: colors.backgroundPrimary,
            borderRadius: BorderRadius.circular(8),
            border: Border.all(color: colors.backgroundQuaternary, width: 2),
          ),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Row(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Expanded(
                    child: Text(
                      title.toUpperCase(),
                      semanticsLabel: title,
                      maxLines: 3,
                      overflow: TextOverflow.ellipsis,
                      style: type.bodyLarge,
                    ),
                  ),
                  PpIconButton(
                    icon: 'close',
                    label: tr('Close'),
                    onTap: () => Navigator.of(context).pop(),
                  ),
                ],
              ),
              const SizedBox(height: Sp.xl),
              Flexible(child: child),
            ],
          ),
        ),
      ),
    );
  }
}

class PluginManager extends StatefulWidget {
  const PluginManager({super.key, required this.desk});

  final PluginDesk desk;

  @override
  State<PluginManager> createState() => _PluginManagerState();
}

class _PluginManagerState extends State<PluginManager> {
  String _address = '';
  String? _error;
  bool _isBusy = false;

  PluginDesk get _desk => widget.desk;

  Future<void> _install() async {
    if (_isBusy || _address.trim().isEmpty) return;
    setState(() {
      _isBusy = true;
      _error = null;
    });
    try {
      final plugin = await _desk.find(_address);
      if (!mounted) return;
      setState(() => _isBusy = false);
      if (!await askToAllow(context, plugin)) return;
      _desk.install(plugin);
      if (mounted) setState(() => _address = '');
    } on PluginProblem catch (problem) {
      if (!mounted) return;
      setState(() {
        _isBusy = false;
        _error = problem.message;
      });
    }
  }

  Future<void> _remove(PluginManifest plugin) async {
    final name = plugin.name.length > 60
        ? '${plugin.name.substring(0, 60)}…'
        : plugin.name;
    final agreed = await askToDelete(
      context,
      title: tr('Remove plugin'),
      text: tr('Do you really want to remove “{0}”?', [name]),
    );
    if (agreed) _desk.remove(plugin);
  }

  void _open(PluginManifest plugin) {
    Navigator.of(context).pop();
    unawaited(_desk.open(plugin));
  }

  @override
  Widget build(BuildContext context) {
    final PpTheme(:colors, :type) = PpTheme.of(context);
    return ListenableBuilder(
      listenable: _desk,
      builder: (context, _) {
        final plugins = _desk.installed;
        return Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Row(
              spacing: Sp.s,
              children: [
                Expanded(
                  child: PpTextField(
                    value: _address,
                    hint: tr('Write a plugin URL'),
                    leading: const Padding(
                      padding: EdgeInsets.only(right: Sp.xs),
                      child: PpIcon.small('search'),
                    ),
                    autofocus: true,
                    onChanged: (text) => setState(() {
                      _address = text;
                      _error = null;
                    }),
                    onSubmitted: (text) => _address = text,
                    onEnter: () => unawaited(_install()),
                  ),
                ),
                PpButton(
                  label: tr('Install'),
                  primary: true,
                  onTap: _isBusy ? null : () => unawaited(_install()),
                ),
              ],
            ),
            if (_error case final error?)
              Padding(
                padding: const EdgeInsets.only(top: Sp.xs),
                child: Text(
                  error,
                  style: type.bodySmall.copyWith(color: colors.accentError),
                ),
              ),
            if (plugins.isNotEmpty)
              Padding(
                padding: const EdgeInsets.only(top: Sp.xl),
                child: _discover(context),
              ),
            Container(
              height: 1,
              margin: const EdgeInsets.symmetric(vertical: Sp.m),
              color: colors.backgroundTertiary,
            ),
            Expanded(
              child: plugins.isEmpty
                  ? _empty(context)
                  : Column(
                      crossAxisAlignment: CrossAxisAlignment.stretch,
                      children: [
                        PpHeadline(tr('Installed plugins')),
                        const SizedBox(height: Sp.l),
                        Expanded(
                          child: ListView.separated(
                            itemCount: plugins.length,
                            separatorBuilder: (_, _) =>
                                const SizedBox(height: Sp.m),
                            itemBuilder: (context, index) =>
                                _row(context, plugins[index]),
                          ),
                        ),
                      ],
                    ),
            ),
          ],
        );
      },
    );
  }

  Widget _catalogLink(BuildContext context, String label) {
    final PpTheme(:colors, :type) = PpTheme.of(context);
    return Hover(
      builder: (context, hovered) => GestureDetector(
        onTap: () => unawaited(openLink(PluginDesk.catalog)),
        child: Text(
          label,
          style: type.bodySmall.copyWith(
            color: colors.accentPrimary,
            decoration: hovered ? TextDecoration.underline : null,
            decorationColor: colors.accentPrimary,
          ),
        ),
      ),
    );
  }

  /// “Discover more plugins”. The brackets show what the link covers, its place
  /// depends on the language.
  Widget _discover(BuildContext context) {
    final muted = PpTheme.of(context).type.bodySmallMuted;
    final text = tr('Discover [more plugins]({0})', ['']);
    final parts = RegExp(r'^(.*)\[(.*?)\]\(\)(.*)$').firstMatch(text);
    if (parts == null) return _catalogLink(context, text);
    return Wrap(
      children: [
        Text(parts[1]!, style: muted),
        _catalogLink(context, parts[2]!),
        Text(parts[3]!, style: muted),
      ],
    );
  }

  Widget _empty(BuildContext context) {
    final PpTheme(:colors, :type) = PpTheme.of(context);
    return Column(
      mainAxisAlignment: MainAxisAlignment.center,
      spacing: Sp.l,
      children: [
        Container(
          width: 44,
          height: 44,
          alignment: Alignment.center,
          decoration: BoxDecoration(
            shape: BoxShape.circle,
            color: colors.backgroundTertiary,
          ),
          child: const PpIcon('puzzle'),
        ),
        Text(tr('No plugins installed yet'), style: type.bodySmall),
        Row(
          mainAxisAlignment: MainAxisAlignment.center,
          spacing: Sp.xs,
          children: [
            _catalogLink(context, tr('Plugins List')),
            PpIcon.small('external-link', color: colors.accentPrimary),
          ],
        ),
      ],
    );
  }

  Widget _row(BuildContext context, PluginManifest plugin) {
    final PpTheme(:type) = PpTheme.of(context);
    final isAllowed = !plugin.edits || _desk.mayEdit();
    return Row(
      crossAxisAlignment: CrossAxisAlignment.start,
      spacing: Sp.m,
      children: [
        PluginIcon(desk: _desk, plugin: plugin),
        Expanded(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            spacing: Sp.xs,
            children: [
              Text(
                plugin.name,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: type.titleSmall,
              ),
              if (plugin.description.isNotEmpty)
                Text(
                  plugin.description,
                  maxLines: 2,
                  overflow: TextOverflow.ellipsis,
                  style: type.bodySmallMuted,
                ),
            ],
          ),
        ),
        PpButton(
          label: tr('Open'),
          onTap: isAllowed ? () => _open(plugin) : null,
        ),
        PpIconButton(
          icon: 'delete',
          label: tr('Remove plugin'),
          onTap: () => unawaited(_remove(plugin)),
        ),
      ],
    );
  }
}

/// Icon of a plugin, without one its initials.
class PluginIcon extends StatelessWidget {
  const PluginIcon({super.key, required this.desk, required this.plugin});

  final PluginDesk desk;
  final PluginManifest plugin;

  @override
  Widget build(BuildContext context) {
    final PpTheme(:colors, :type) = PpTheme.of(context);
    final initials = plugin.name
        .trim()
        .split(RegExp(r'\s+'))
        .take(2)
        .map((word) => word.characters.firstOrNull ?? '')
        .join()
        .toUpperCase();
    final letters = Center(child: Text(initials, style: type.bodySmall));
    return Container(
      width: 32,
      height: 32,
      padding: const EdgeInsets.all(2),
      decoration: BoxDecoration(
        color: colors.backgroundTertiary,
        borderRadius: BorderRadius.circular(4),
      ),
      child: FutureBuilder(
        future: desk.iconOf(plugin),
        builder: (context, snapshot) => switch (snapshot.data) {
          null => letters,
          final bytes when _isSvg(bytes) => SvgPicture.memory(
            bytes,
            errorBuilder: (_, _, _) => letters,
          ),
          final bytes => Image.memory(
            bytes,
            fit: BoxFit.contain,
            errorBuilder: (_, _, _) => letters,
          ),
        },
      ),
    );
  }

  static bool _isSvg(Uint8List bytes) => utf8
      .decode(
        bytes.sublist(0, math.min(bytes.length, 1024)),
        allowMalformed: true,
      )
      .contains('<svg');
}

/// Window of the running plugin above the whole editor. It can be moved by its
/// header and enlarged at the bottom right corner, as in Penpot.
class PluginWindowLayer extends StatefulWidget {
  PluginWindowLayer({required this.session}) : super(key: ObjectKey(session));

  final PluginSession session;

  @override
  State<PluginWindowLayer> createState() => _PluginWindowLayerState();
}

class _PluginWindowLayerState extends State<PluginWindowLayer> {
  /// Distance to the right edge at the beginning, the right sidebar is there.
  static const double _right = 290;
  static const double _top = 40;
  static const double _edge = 40;

  /// A finger needs more room than in Penpot.
  static double get _header => isTouchDevice ? 44 : 34;
  static double get _corner => isTouchDevice ? 28 : 16;

  Offset? _at;
  Size? _size;
  PluginWindow? _window;

  Size _fitting(Size wanted, Size room) {
    double side(double value, double most) => value.clamp(
      math.min(PluginWindow.smallest, math.max(1, most - _edge)),
      math.max(1, most - _edge),
    );
    return Size(
      side(wanted.width, room.width),
      side(wanted.height, room.height),
    );
  }

  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: widget.session,
    builder: (context, _) {
      final window = widget.session.window;
      if (window == null) return const SizedBox.shrink();
      if (!identical(window, _window)) {
        // Newly opened, or the plugin wants a different size.
        if (_window?.url != window.url) _at = null;
        _size = null;
        _window = window;
      }
      final page = PluginWebView(
        key: ValueKey(window.url),
        session: widget.session,
        url: window.url,
      );
      return LayoutBuilder(
        builder: (context, constraints) {
          final room = constraints.biggest;
          if (window.isHidden) {
            // There is nothing to see, but the page still has to run.
            return Stack(
              children: [
                Positioned(
                  left: 0,
                  top: 0,
                  width: 1,
                  height: 1,
                  child: IgnorePointer(child: page),
                ),
              ],
            );
          }
          final size = _fitting(
            _size ?? window.size,
            // As long as someone types in the page, it stays above the keyboard.
            Size(room.width, room.height - _covered(context)),
          );
          widget.session.shownSize = size;
          final at = _at ??= Offset(
            math.max(0, room.width - size.width - _right),
            math.min(_top, math.max(0, room.height - size.height)),
          );
          final lowest = _covered(context) == 0
              ? room.height - _edge
              : room.height - _covered(context) - size.height;
          return Stack(
            children: [
              Positioned(
                left: at.dx.clamp(
                  -size.width + 60,
                  math.max(0, room.width - 60),
                ),
                top: at.dy.clamp(0, math.max(0, lowest)),
                width: size.width,
                height: size.height,
                child: _frame(context, window, size, room, page),
              ),
            ],
          );
        },
      );
    },
  );

  /// How much the on-screen keyboard covers, unless it belongs to a field of
  /// the app.
  static double _covered(BuildContext context) {
    final field = FocusManager.instance.primaryFocus?.context
        ?.findAncestorStateOfType<EditableTextState>();
    return field == null ? AboveKeyboard.coveredOf(context) : 0;
  }

  Widget _frame(
    BuildContext context,
    PluginWindow window,
    Size size,
    Size room,
    Widget page,
  ) {
    final PpTheme(:colors, :type) = PpTheme.of(context);
    return Stack(
      fit: StackFit.expand,
      children: [
        Container(
          padding: const EdgeInsets.all(10),
          decoration: BoxDecoration(
            color: colors.backgroundPrimary,
            borderRadius: BorderRadius.circular(15),
            border: Border.all(color: colors.backgroundQuaternary, width: 2),
            boxShadow: const [
              BoxShadow(color: Color(0x4D000000), blurRadius: 10),
            ],
          ),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              GestureDetector(
                behavior: HitTestBehavior.opaque,
                onPanUpdate: (details) =>
                    setState(() => _at = _at! + details.delta),
                child: MouseRegion(
                  cursor: SystemMouseCursors.grab,
                  child: Container(
                    height: _header,
                    decoration: BoxDecoration(
                      border: Border(
                        bottom: BorderSide(
                          color: colors.backgroundQuaternary,
                          width: 2,
                        ),
                      ),
                    ),
                    child: Row(
                      spacing: Sp.s,
                      children: [
                        Expanded(
                          child: Text(
                            window.title,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: type.bodySmall.copyWith(
                              fontWeight: FontWeight.w500,
                            ),
                          ),
                        ),
                        PpIconButton(
                          icon: 'close',
                          label: tr('Close'),
                          width: isTouchDevice ? _header : 24,
                          onTap: widget.session.close,
                        ),
                      ],
                    ),
                  ),
                ),
              ),
              Expanded(child: page),
            ],
          ),
        ),
        Positioned(
          right: 0,
          bottom: 0,
          width: _corner,
          height: _corner,
          child: MouseRegion(
            cursor: SystemMouseCursors.resizeDownRight,
            child: GestureDetector(
              behavior: HitTestBehavior.opaque,
              onPanUpdate: (details) => setState(() {
                final now = _size ?? size;
                _size = _fitting(
                  Size(
                    now.width + details.delta.dx,
                    now.height + details.delta.dy,
                  ),
                  room,
                );
              }),
            ),
          ),
        ),
      ],
    );
  }
}
