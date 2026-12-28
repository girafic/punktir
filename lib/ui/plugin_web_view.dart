import 'dart:async';
import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';

import '../l10n/l10n.dart';
import '../platform/links.dart';
import '../plugins/plugin_session.dart';
import 'theme.dart';

/// Web page in the window of a plugin, counterpart of
/// `macos/Runner/PluginWebView.swift`.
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
  static Future<String>? _shell;

  String? _html;
  MethodChannel? _channel;
  StreamSubscription<Object?>? _messages;

  /// What the plugin sends before its page is there.
  final List<Object?> _early = [];
  bool _isLoaded = false;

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
  }

  Future<void> _prepare() async {
    final shell = await (_shell ??= rootBundle.loadString(
      'assets/plugins/window.html',
    ));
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
        }
      });
  }

  void _receive(String text) {
    final message = jsonDecode(text) as Map<String, dynamic>;
    if (message['t'] != 'load') return widget.session.receive(message['v']);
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

  void _send(Object? message) => _run('receive', message);

  void _run(String function, Object? value) =>
      unawaited(_channel?.invokeMethod<void>(function, jsonEncode(value)));

  @override
  Widget build(BuildContext context) {
    final html = _html;
    if (html == null || defaultTargetPlatform != TargetPlatform.macOS) {
      return const SizedBox.expand();
    }
    return AppKitView(
      viewType: _kind,
      creationParams: {
        'html': html,
        // With its own address, the page keeps what it remembers.
        'base': '${widget.url.origin}/',
        'downloads': widget.session.manifest.may('allow:downloads'),
        // For the questions that the page asks.
        'cancel': tr('Cancel'),
      },
      creationParamsCodec: const StandardMessageCodec(),
      onPlatformViewCreated: _onCreated,
    );
  }
}
