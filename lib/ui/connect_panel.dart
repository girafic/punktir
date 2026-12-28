import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';

import '../l10n/l10n.dart';
import '../mcp/mcp_server.dart';
import 'controls.dart';
import 'theme.dart';

/// Switches the connection for AI tools and shows how to set it up.
class ConnectPanel extends StatefulWidget {
  const ConnectPanel({
    super.key,
    required this.server,
    required this.onNotice,
    required this.onClose,
  });

  final McpServer server;
  final ValueChanged<String> onNotice;
  final VoidCallback onClose;

  @override
  State<ConnectPanel> createState() => _ConnectPanelState();
}

class _ConnectPanelState extends State<ConnectPanel> {
  bool _busy = false;

  Future<void> _run(Future<void> Function() action) async {
    if (_busy) return;
    setState(() => _busy = true);
    try {
      await action();
    } on Object catch (error) {
      widget.onNotice(tr('The server does not start: {0}', [error]));
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _copy(String text, String notice) async {
    await Clipboard.setData(ClipboardData(text: text));
    widget.onNotice(notice);
  }

  @override
  Widget build(BuildContext context) {
    final theme = PpTheme.of(context);
    final colors = theme.colors;
    return Container(
      width: 340,
      padding: const EdgeInsets.all(Sp.m),
      decoration: BoxDecoration(
        color: colors.backgroundPrimary,
        borderRadius: BorderRadius.circular(8),
        border: Border.all(color: colors.backgroundQuaternary),
        boxShadow: [
          BoxShadow(
            color: colors.shadowLight,
            blurRadius: 12,
            offset: const Offset(0, 4),
          ),
        ],
      ),
      child: ListenableBuilder(
        listenable: widget.server,
        builder: (context, _) {
          final server = widget.server;
          final running = server.isRunning;
          return Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Row(
                children: [
                  Expanded(child: PpHeadline(tr('MCP server'))),
                  PpIconButton(
                    icon: 'close',
                    label: tr('Close'),
                    onTap: widget.onClose,
                  ),
                ],
              ),
              const SizedBox(height: Sp.s),
              Text(
                running
                    ? tr(
                        'Running. Connected programs can read and change the '
                        'open document. Every step can be undone.',
                      )
                    : tr(
                        'Off. When it is on, programs on this computer can '
                        'read and change the open document, for example '
                        'Claude Code.',
                      ),
                style: theme.type.bodySmallMuted,
              ),
              const SizedBox(height: Sp.m),
              PpButton(
                label: running ? tr('Turn off') : tr('Turn on'),
                primary: !running,
                onTap: _busy
                    ? null
                    : () => _run(running ? server.stop : server.start),
              ),
              if (running) ...[
                const SizedBox(height: Sp.m),
                Text(server.url, style: theme.type.bodySmall),
                const SizedBox(height: Sp.s),
                PpButton(
                  label: tr('Copy command for Claude Code'),
                  onTap: () => _copy(
                    server.command,
                    tr(
                      'Copied. The command contains the key, so do not share '
                      'it.',
                    ),
                  ),
                ),
                const SizedBox(height: Sp.xs),
                PpButton(
                  label: tr('Renew key'),
                  onTap: _busy
                      ? null
                      : () => _run(() async {
                          await server.renewToken();
                          widget.onNotice(
                            tr('New key. Set up existing connections again.'),
                          );
                        }),
                ),
              ],
            ],
          );
        },
      ),
    );
  }
}
