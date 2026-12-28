import 'dart:async';

import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';

import '../l10n/l10n.dart';
import '../online/accounts.dart';
import '../online/connection.dart';
import '../online/penpot_client.dart';
import 'controls.dart';
import 'dialogs.dart';
import 'theme.dart';

/// Logs in to a Penpot server. `false` when canceled.
Future<bool> logIn(BuildContext context, PenpotConnection connection) async {
  if (connection.client != null) return true;
  await showPpPopover<void>(
    context,
    barrier: const Color(0x99000000),
    builder: (_) => ServerDialog(connection: connection),
  );
  return connection.client != null;
}

/// Logs in to one more account and goes on with it. If the login of an account
/// is over, [again] fills in what is known about it, and [reason] says why.
Future<void> addAccount(
  BuildContext context,
  PenpotConnection connection, {
  PenpotAccount? again,
  String? reason,
}) => showPpPopover<void>(
  context,
  barrier: const Color(0x99000000),
  builder: (_) => ServerDialog(
    connection: connection,
    adds: true,
    again: again,
    reason: reason,
  ),
);

/// Lets the user choose a project where “[name]” should end up as a new file.
/// [libraries] counts the libraries that come along.
Future<RemoteProject?> pickRemoteProject(
  BuildContext context,
  PenpotConnection connection, {
  required String name,
  required int libraries,
}) async {
  final before = connection.current;
  final project = await showPpPopover<RemoteProject>(
    context,
    barrier: const Color(0x99000000),
    builder: (_) => ServerDialog(
      connection: connection,
      saving: name,
      libraries: libraries,
    ),
  );
  // Whoever only looked around in another account stays in the own one.
  if (project == null &&
      before != null &&
      connection.accounts.all.contains(before)) {
    await connection.switchTo(before);
  }
  return project;
}

/// Login. If something should be saved, the choice of the project comes
/// afterwards, with which the dialog then closes.
class ServerDialog extends StatefulWidget {
  const ServerDialog({
    super.key,
    required this.connection,
    this.saving,
    this.libraries = 0,
    this.adds = false,
    this.again,
    this.reason,
  });

  final PenpotConnection connection;

  /// Name of the file that should be saved. Without it, this is only about the
  /// login.
  final String? saving;
  final int libraries;

  /// Whether it is about one more account. Being logged in is not enough then.
  final bool adds;

  /// See [addAccount].
  final PenpotAccount? again;
  final String? reason;

  @override
  State<ServerDialog> createState() => _ServerDialogState();
}

class _ServerDialogState extends State<ServerDialog> {
  late String _server = switch (widget.again?.client.server) {
    final server? => '$server',
    null => 'https://design.penpot.app',
  };
  String _token = '';
  late String _email = widget.again?.email ?? '';
  String _password = '';
  late bool _remember = widget.again?.isKept ?? false;

  /// With an access token instead of email and password.
  late bool _usesToken = !(widget.again?.client.isSession ?? true);

  bool _busy = false;
  late String? _error = widget.reason;

  List<RemoteProject> _projects = const [];
  RemoteProject? _project;

  PenpotClient? get _client => widget.connection.client;
  bool get _isSignedIn => _client != null && !widget.adds;
  bool get _isSaving => widget.saving != null;

  @override
  void initState() {
    super.initState();
    if (widget.adds) return;
    unawaited(
      _run(() async {
        await widget.connection.restore();
        await _loadProjects();
      }),
    );
  }

  Future<void> _run(Future<void> Function() action) async {
    if (_busy) return;
    setState(() {
      _busy = true;
      _error = null;
    });
    try {
      await action();
    } on PenpotServerException catch (error) {
      _error = error.message;
    } on Object catch (error) {
      _error = tr('This did not work: {0}', [error]);
    } finally {
      _busy = false;
      if (mounted) setState(() {});
    }
  }

  Future<void> _loadProjects() async {
    if (!_isSaving) {
      if (_client != null && mounted) _close();
      return;
    }
    final projects = await _client?.projects() ?? const <RemoteProject>[];
    // Otherwise the teams are in no order.
    _projects = [
      for (final team in {for (final project in projects) project.team})
        ...projects.where((p) => p.team == team),
    ];
  }

  Future<void> _connect() async {
    PpTextField.commitActive();
    await _run(() async {
      final connection = widget.connection;
      if (_usesToken) {
        await connection.connect(_server, _token, remember: _remember);
      } else {
        await connection.login(
          _server,
          _email,
          _password,
          remember: _remember,
        );
      }
      _token = _password = '';
      await _loadProjects();
    });
  }

  Future<void> _disconnect() => _run(() async {
    _projects = const [];
    _project = null;
    await widget.connection.disconnect();
    // If there is another account, it goes on with that.
    await widget.connection.restore();
    await _loadProjects();
  });

  Future<void> _switchTo(PenpotAccount account) => _run(() async {
    _projects = const [];
    _project = null;
    await widget.connection.switchTo(account);
    await _loadProjects();
  });

  Future<void> _pasteToken() async {
    final text = (await Clipboard.getData(Clipboard.kTextPlain))?.text;
    if (mounted && text != null) setState(() => _token = text.trim());
  }

  void _close([Object? result]) => Navigator.of(context).pop(result);

  @override
  Widget build(BuildContext context) {
    final project = _project;
    final signedIn = _isSignedIn;
    return PpDialog(
      title: _isSaving
          ? tr('Save to Penpot server')
          : widget.adds && widget.again == null
          ? tr('Add account')
          : tr('Sign in to Penpot'),
      text: signedIn
          ? tr(
              'Signed in as {0} on {1}',
              [widget.connection.account, _client!.server.host],
            )
          : _usesToken
          ? tr(
              'You create an access token in Penpot in your account under '
              '“Integrations”. With a token there are no live cursors and '
              'changes of others, Penpot only allows that with email and '
              'password.',
            )
          : tr(
              'Sign in with your Penpot account. The password only goes to '
              'this server and is not saved.',
            ),
      width: 440,
      actions: [
        if (signedIn)
          PpButton(label: tr('Logout'), onTap: _busy ? null : _disconnect),
        PpButton(label: tr('Cancel'), onTap: _close),
        if (!signedIn)
          PpButton(
            label: tr('Connect'),
            primary: true,
            onTap: _busy ? null : _connect,
          )
        else
          PpButton(
            label: tr('Save here'),
            primary: true,
            onTap: _busy || project == null ? null : () => _close(project),
          ),
      ],
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          if (!signedIn)
            ..._login(context)
          else ...[
            if (widget.connection.accounts.all.length > 1) ...[
              _accountChoice(),
              const SizedBox(height: Sp.m),
            ],
            Flexible(child: _browser(context)),
          ],
          if (signedIn) ...[
            const SizedBox(height: Sp.m),
            Text(_savingHint, style: PpTheme.of(context).type.bodySmallMuted),
          ],
          if (_busy || _error != null) ...[
            const SizedBox(height: Sp.m),
            Text(
              _busy ? tr('One moment…') : _error!,
              style: PpTheme.of(context).type.bodySmall.copyWith(
                color: _busy
                    ? null
                    : PpTheme.of(context).colors.foregroundError,
              ),
            ),
          ],
        ],
      ),
    );
  }

  String get _savingHint {
    final libraries = switch (widget.libraries) {
      0 => '',
      1 => tr(' The included library is created as well.'),
      final n =>
        tr(' The {0} included libraries are created as well.', [n]),
    };
    return tr(
      '“{0}” is created as a new file. It does not overwrite an existing '
      'file.{1}',
      [widget.saving, libraries],
    );
  }

  List<Widget> _login(BuildContext context) {
    final theme = PpTheme.of(context);
    Widget label(String text) => Padding(
      padding: const EdgeInsets.only(bottom: Sp.xs),
      child: Text(text, style: theme.type.bodySmallMuted),
    );
    return [
      PpTabs<bool>(
        tabs: [(false, tr('Email and password')), (true, tr('Access token'))],
        value: _usesToken,
        onChanged: (value) {
          PpTextField.commitActive();
          setState(() => _usesToken = value);
        },
      ),
      const SizedBox(height: Sp.m),
      label(tr('Server')),
      PpTextField(
        value: _server,
        onChanged: (text) => setState(() => _server = text),
        onSubmitted: (text) => setState(() => _server = text),
      ),
      const SizedBox(height: Sp.m),
      if (_usesToken) ...[
        label(tr('Access token')),
        Row(
          children: [
            Expanded(
              child: PpTextField(
                key: ValueKey(tr('Access token')),
                value: _token,
                secret: true,
                onChanged: (text) => setState(() => _token = text),
                onSubmitted: (text) => setState(() => _token = text),
              ),
            ),
            const SizedBox(width: Sp.xs),
            PpButton(label: tr('Paste'), onTap: _pasteToken),
          ],
        ),
      ] else ...[
        label(tr('Email')),
        PpTextField(
          key: const ValueKey('Email'),
          value: _email,
          onChanged: (text) => setState(() => _email = text),
          onSubmitted: (text) => setState(() => _email = text),
        ),
        const SizedBox(height: Sp.m),
        label(tr('Password')),
        PpTextField(
          key: ValueKey(tr('Password')),
          value: _password,
          secret: true,
          onChanged: (text) => setState(() => _password = text),
          onSubmitted: (text) => setState(() => _password = text),
          onEnter: _connect,
        ),
      ],
      const SizedBox(height: Sp.m),
      PpCheck(
        label: _usesToken
            ? tr(
                'Stay signed in on this device (the token is stored as a file '
                'in the app folder)',
              )
            : tr(
                'Stay signed in on this device (the session is stored, not '
                'the password)',
              ),
        value: _remember,
        onChanged: (value) => setState(() => _remember = value),
      ),
    ];
  }

  Widget _accountChoice() {
    final accounts = widget.connection.accounts;
    final current = widget.connection.current!;
    return PpSelect(
      label: tr('Account'),
      value: accounts.labelOf(current),
      selected: current.id,
      enabled: !_busy,
      options: () => [
        for (final account in accounts.all)
          PpOption(account.id, accounts.labelOf(account)),
      ],
      onSelected: (option) {
        if (accounts.byId(option.id) case final account?) {
          unawaited(_switchTo(account));
        }
      },
    );
  }

  Widget _browser(BuildContext context) => ConstrainedBox(
    constraints: const BoxConstraints(maxHeight: 360),
    child: ListView(
      shrinkWrap: true,
      children: [
        for (final (index, project) in _projects.indexed) ...[
          if (index == 0 || _projects[index - 1].team != project.team)
            _heading(context, project.team),
          _row(context, project),
        ],
      ],
    ),
  );

  Widget _heading(BuildContext context, String text) => Padding(
    padding: const EdgeInsets.symmetric(vertical: Sp.s),
    child: PpHeadline(text),
  );

  Widget _row(BuildContext context, RemoteProject project) {
    final theme = PpTheme.of(context);
    final color = project.id == _project?.id
        ? theme.colors.accentPrimary
        : null;
    return Hover(
      builder: (context, hovered) => GestureDetector(
        behavior: HitTestBehavior.opaque,
        onTap: _busy ? null : () => setState(() => _project = project),
        child: Container(
          height: kControlHeight,
          padding: const EdgeInsets.symmetric(horizontal: Sp.s),
          decoration: BoxDecoration(
            color: color != null || hovered
                ? theme.colors.backgroundQuaternary
                : null,
            borderRadius: BorderRadius.circular(6),
          ),
          child: Row(
            children: [
              PpIcon('layers', color: color),
              const SizedBox(width: Sp.s),
              Expanded(
                child: Text(
                  project.name,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: theme.type.bodySmall.copyWith(color: color),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}
