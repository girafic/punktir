import 'dart:async';
import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:flutter/gestures.dart';
import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';

import '../l10n/l10n.dart';
import '../platform/file_gateway.dart';
import '../platform/links.dart';
import '../plugins/plugin_network.dart';
import '../plugins/plugin_session.dart';
import 'controls.dart';
import 'system_page.dart';
import 'theme.dart';

/// Web page in the window of a plugin. On macOS and tablets, Flutter fits it in,
/// the counterparts are `macos/Runner/PluginWebView.swift`,
/// `ios/Runner/PluginPage.swift` and `PluginPages.kt` for Android. Elsewhere it
/// is a [SystemPage].
///
/// As in Penpot, the page is in a frame, the shell around it is in
/// `assets/plugins/window.html`.
class PluginWebView extends StatefulWidget {
  const PluginWebView({super.key, required this.session, required this.url});

  final PluginSession session;
  final Uri url;

  @override
  State<PluginWebView> createState() => _PluginWebViewState();
}

class _PluginWebViewState extends State<PluginWebView> {
  static const String _kind = 'punktir/plugin_page';

  /// Once read, the shell stays the same for all.
  static String? _shell;
  static Future<String> _loadShell() async => _shell ??= await rootBundle
      .loadString('assets/plugins/window.html', cache: false);

  String? _html;
  MethodChannel? _channel;
  StreamSubscription<Object?>? _messages;

  /// What the plugin sends before its page is there.
  final List<Object?> _early = [];
  bool _isLoaded = false;

  /// Android has nothing to show web pages with.
  bool _isMissing = false;

  @override
  void initState() {
    super.initState();
    _messages = widget.session.messages.listen((message) {
      if (_isLoaded) {
        _send(message);
      } else {
        _early.add(message);
      }
    });
    unawaited(_prepare());
    if (_hasOwnKeyboard) {
      GestureBinding.instance.pointerRouter.addGlobalRoute(_onPointer);
    }
  }

  final bool _hasOwnKeyboard = isTouchDevice;

  /// A tap beside the page takes the keyboard back from it.
  void _onPointer(PointerEvent event) {
    if (event is! PointerDownEvent) return;
    final box = context.findRenderObject();
    if (box is! RenderBox || !box.hasSize) return;
    if ((Offset.zero & box.size).contains(box.globalToLocal(event.position))) {
      return;
    }
    unawaited(_channel?.invokeMethod<void>('keyboard'));
  }

  Future<void> _prepare() async {
    final shell = await _loadShell();
    if (!mounted) return;
    final manifest = widget.session.manifest;
    final options = jsonEncode({
      'background': _background,
      'url': '${widget.url}',
      'sandbox': [
        'allow-scripts',
        'allow-forms',
        'allow-modals',
        'allow-popups',
        'allow-popups-to-escape-sandbox',
        'allow-storage-access-by-user-activation',
        'allow-same-origin',
        if (manifest.may('allow:downloads')) 'allow-downloads',
      ].join(' '),
      'allow': [
        if (manifest.may('clipboard:read')) 'clipboard-read',
        if (manifest.may('clipboard:write')) 'clipboard-write',
      ].join('; '),
    });
    setState(
      () => _html = shell.replaceFirst(
        '{{options}}',
        // Otherwise an address could end the script.
        options.replaceAll('<', r'\u003c'),
      ),
    );
  }

  /// Color of the window, many pages have none of their own.
  String get _background {
    final color = PpTheme.of(context).colors.backgroundPrimary.toARGB32();
    return '#${(color & 0xFFFFFF).toRadixString(16).padLeft(6, '0')}';
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _run('tint', _background);
  }

  @override
  void dispose() {
    if (_hasOwnKeyboard) {
      GestureBinding.instance.pointerRouter.removeGlobalRoute(_onPointer);
    }
    unawaited(_messages?.cancel());
    _channel?.setMethodCallHandler(null);
    super.dispose();
  }

  void _onCreated(int id) {
    _channel = MethodChannel('$_kind/$id')
      ..setMethodCallHandler((call) async {
        if (!mounted) return;
        switch (call.method) {
          case 'message':
            _receive('${call.arguments}');
          case 'open':
            await openLink('${call.arguments}');
          case 'download':
            await _download(call.arguments as Map);
          case 'missing':
            setState(() => _isMissing = true);
          case 'gone':
            widget.session.crash(tr('The system has ended its page.'));
        }
      });
  }

  void _receive(String text) {
    final message = jsonDecode(text) as Map<String, dynamic>;
    final value = message['v'];
    final manifest = widget.session.manifest;
    switch (message['t']) {
      case 'load':
        break;
      case 'download':
        return unawaited(
          _download({'name': message['name'], 'bytes': base64Decode('$value')}),
        );
      case 'copy':
        if (!manifest.may('clipboard:write')) return;
        return unawaited(Clipboard.setData(ClipboardData(text: '$value')));
      case 'paste':
        return unawaited(_paste(mayRead: manifest.may('clipboard:read')));
      default:
        return widget.session.receive(value);
    }
    if (_isLoaded) {
      // If the page has reloaded, the code starts from the beginning too.
      unawaited(
        widget.session.reload().catchError(
          (Object error) => widget.session.report('$error'),
        ),
      );
      return;
    }
    _isLoaded = true;
    _early
      ..forEach(_send)
      ..clear();
  }

  /// The page waits for an answer in any case.
  Future<void> _paste({required bool mayRead}) async {
    final data = mayRead ? await Clipboard.getData(Clipboard.kTextPlain) : null;
    _run('pasted', data?.text ?? '');
  }

  /// On tablets, the app asks where to put a download. Elsewhere the system does.
  Future<void> _download(Map<Object?, Object?> file) async {
    if (!widget.session.manifest.may('allow:downloads')) return;
    try {
      final bytes =
          file['bytes'] as Uint8List? ??
          (await sendToWeb((
            method: 'GET',
            uri: Uri.parse('${file['url']}'),
            headers: const {},
            body: null,
          ))).body;
      await FileGateway.saveAs('${file['name']}', bytes);
    } on Exception catch (error) {
      widget.session.report('$error');
    }
  }

  void _send(Object? message) => _run('receive', message);

  void _run(String function, Object? value) =>
      unawaited(_channel?.invokeMethod<void>(function, jsonEncode(value)));

  @override
  Widget build(BuildContext context) {
    final html = _html;
    if (html == null) return const SizedBox.expand();
    final manifest = widget.session.manifest;
    final options = {
      'html': html,
      // With its own address, the page keeps what it remembers.
      'base': '${widget.url.origin}/',
      'background': _background,
      'downloads': manifest.may('allow:downloads'),
      'clipboard': manifest.may('clipboard:read'),
      // For the questions that the page asks.
      'cancel': tr('Cancel'),
    };
    if (_isMissing) return _missing(context);
    return switch (defaultTargetPlatform) {
      TargetPlatform.macOS => AppKitView(
        viewType: _kind,
        creationParams: options,
        creationParamsCodec: const StandardMessageCodec(),
        onPlatformViewCreated: _onCreated,
      ),
      TargetPlatform.iOS => UiKitView(
        viewType: _kind,
        creationParams: options,
        creationParamsCodec: const StandardMessageCodec(),
        onPlatformViewCreated: _onCreated,
        gestureRecognizers: _touches,
      ),
      TargetPlatform.android => AndroidView(
        viewType: _kind,
        creationParams: options,
        creationParamsCodec: const StandardMessageCodec(),
        onPlatformViewCreated: _onCreated,
        gestureRecognizers: _touches,
      ),
      _ => SystemPage(
        options: options,
        onCreated: _onCreated,
        problem: _missing,
      ),
    };
  }

  /// Everything that happens on the page belongs to it.
  static final Set<Factory<OneSequenceGestureRecognizer>> _touches = {
    const Factory(EagerGestureRecognizer.new),
  };

  static final Uri _webView2 = Uri.https(
    'developer.microsoft.com',
    '/microsoft-edge/webview2/',
  );

  /// The system has nothing to show web pages with.
  Widget _missing(BuildContext context) {
    final isWindows = defaultTargetPlatform == TargetPlatform.windows;
    final isAndroid = defaultTargetPlatform == TargetPlatform.android;
    return Padding(
      padding: const EdgeInsets.all(Sp.l),
      child: Column(
        mainAxisAlignment: MainAxisAlignment.center,
        spacing: Sp.l,
        children: [
          Text(
            isWindows
                ? tr(
                    'The window of a plugin needs WebView2 from Microsoft, '
                    'which is missing on this computer.',
                  )
                : isAndroid
                ? tr(
                    'The window of a plugin needs the app “Android System '
                    'WebView”, which is missing or turned off on this device.',
                  )
                : tr(
                    'The window of a plugin needs WebKitGTK, which is missing '
                    'on this computer. The package is usually called {0}.',
                    ['libwebkit2gtk-4.1-0'],
                  ),
            textAlign: TextAlign.center,
            style: PpTheme.of(context).type.bodySmall,
          ),
          if (isWindows)
            PpButton(
              label: tr('Get WebView2'),
              onTap: () => unawaited(openLink('$_webView2')),
            ),
        ],
      ),
    );
  }
}
