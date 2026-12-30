import 'dart:async';

import 'package:flutter/foundation.dart';

import '../l10n/l10n.dart';
import 'accounts.dart';
import 'penpot_client.dart';

/// The account that a tab works with, one of [accounts].
///
/// Files keep the account that they were opened with. That is why every tab has
/// a connection of its own: whoever switches the account in the dashboard does
/// not take it away from an open file.
class PenpotConnection extends ChangeNotifier {
  /// Begins with [current], or with the account that has the identifier
  /// [wanted]. Without both, [restore] takes the one used last.
  PenpotConnection(this.accounts, {String? wanted, PenpotAccount? current})
    : _wanted = wanted,
      _current = current {
    if (accounts.byId(wanted) case final account? when account.isChecked) {
      _current ??= account;
    }
    if (_current != null) _wanted = null;
    accounts.addListener(_onAccounts);
  }

  final PenpotAccounts accounts;
  String? _wanted;

  PenpotAccount? get current => _current;
  PenpotAccount? _current;

  PenpotClient? get client => _current?.client;

  /// Name of the account that is logged in.
  String get account => _current?.name ?? '';

  /// The account has a different name now.
  set account(String name) {
    if (_current case final current?) unawaited(accounts.rename(current, name));
  }

  bool _isDisposed = false;

  @override
  void dispose() {
    _isDisposed = true;
    accounts.removeListener(_onAccounts);
    super.dispose();
  }

  @override
  void notifyListeners() {
    if (!_isDisposed) super.notifyListeners();
  }

  /// Logs in as soon as the server has confirmed the access token.
  Future<void> connect(
    String server,
    String token, {
    required bool remember,
  }) async {
    final key = token.trim();
    if (key.isEmpty) {
      throw PenpotServerException(tr('Please enter an access token.'));
    }
    _use(
      await accounts.add(
        PenpotClient(
          server: PenpotClient.parseServer(server),
          token: key,
          send: accounts.send,
        ),
        keep: remember,
      ),
    );
  }

  /// Logs in as in the browser. The password is not kept anywhere.
  Future<void> login(
    String server,
    String email,
    String password, {
    required bool remember,
  }) async {
    if (email.trim().isEmpty || password.isEmpty) {
      throw PenpotServerException(tr('Please enter email and password.'));
    }
    _use(
      await accounts.add(
        await PenpotClient.login(
          server: PenpotClient.parseServer(server),
          email: email.trim(),
          password: password,
          send: accounts.send,
          open: accounts.open,
        ),
        keep: remember,
      ),
    );
  }

  void _use(PenpotAccount account) {
    _wanted = null;
    _current = account;
    notifyListeners();
  }

  /// Goes on with another account.
  Future<void> switchTo(PenpotAccount account) async {
    if (identical(account, _current)) return;
    await accounts.check(account);
    _use(account);
    await accounts.prefer(account);
  }

  /// Logs in with remembered data, if there is any.
  Future<void> restore() async {
    if (_current != null) return;
    await accounts.load();
    final account = _wanted == null
        ? accounts.all.firstOrNull
        : accounts.byId(_wanted);
    if (account == null) return;
    await accounts.check(account);
    if (_current == null) _use(account);
  }

  /// Works with the account [id] although its server cannot confirm it right
  /// now. Then there is only what this device has kept.
  Future<void> goOn(String? id) async {
    await accounts.load();
    final account = accounts.byId(id);
    if (_current == null && account != null) _use(account);
  }

  /// Logs out. If there are other accounts, it goes on with one of them.
  Future<void> disconnect() async {
    if (_current case final current?) await accounts.remove(current);
  }

  void _onAccounts() {
    final current = _current;
    if (current == null || accounts.all.contains(current)) return;
    // Someone has logged in to the same account anew, or logged it out.
    _current = accounts.byId(current.id);
    notifyListeners();
    if (_current == null) unawaited(_next());
  }

  Future<void> _next() async {
    try {
      await restore();
    } on PenpotServerException catch (error) {
      debugPrint('Login: ${error.message}');
    }
  }
}
