import 'dart:async';

import 'package:flutter/foundation.dart';

import 'penpot_client.dart';

/// A login the way the device keeps it. `token` is the access token or, for a
/// session, its cookie.
///
/// Logins from versions that only knew one account have no `id`, `name` and
/// `email` until the server names them.
typedef ServerLogin = ({
  String server,
  String token,
  bool isSession,
  String id,
  String name,
  String email,
});

/// Remembers logins across a restart.
abstract interface class LoginStore {
  /// The one used last comes first. `null` if it cannot be read, for example
  /// because another window is writing right now.
  Future<List<ServerLogin>?> read();
  Future<void> write(List<ServerLogin> logins);
}

/// An account on a Penpot server that is logged in.
class PenpotAccount {
  PenpotAccount({
    required this.client,
    this.id = '',
    this.name = '',
    this.email = '',
    this.isKept = false,
  });

  final PenpotClient client;

  /// Names the server and the profile on it.
  String id;
  String name;
  String email;

  /// Whether the device remembers it. Otherwise it is gone with the window.
  bool isKept;

  /// The server has confirmed it since the start.
  bool isChecked = false;

  /// Where it is, to tell accounts apart.
  String get host {
    final server = client.server;
    return server.hasPort ? '${server.host}:${server.port}' : server.host;
  }

  ServerLogin get _login => (
    server: '${client.server}',
    token: client.token,
    isSession: client.isSession,
    id: id,
    name: name,
    email: email,
  );
}

/// All accounts of the app. Every tab works with one of them, see
/// `PenpotConnection`.
class PenpotAccounts extends ChangeNotifier {
  PenpotAccounts({required this.send, required this.store, this.open});

  final HttpSend send;

  /// Without it, nothing comes from the server by itself.
  final LiveOpen? open;

  /// Someone has logged out of an account here.
  void Function(PenpotAccount account)? onRemoved;
  final LoginStore store;

  /// The one used last comes first.
  List<PenpotAccount> get all => List.unmodifiable(_all);
  final List<PenpotAccount> _all = [];

  /// What [account] is called in a list. Whoever has several with the same name
  /// on a server sees the addresses.
  String labelOf(PenpotAccount account) {
    final isClear = _all.every(
      (other) =>
          identical(other, account) ||
          other.name != account.name ||
          other.host != account.host,
    );
    final who = isClear || account.email.isEmpty ? account.name : account.email;
    return [if (who.isNotEmpty) who, account.host].join(' · ');
  }

  PenpotAccount? byId(String? id) => id == null || id.isEmpty
      ? null
      : _all.where((account) => account.id == id).firstOrNull;

  bool _isDisposed = false;

  @override
  void dispose() {
    _isDisposed = true;
    for (final account in _all) {
      account.client.onRenewed = null;
    }
    super.dispose();
  }

  @override
  void notifyListeners() {
    if (!_isDisposed) super.notifyListeners();
  }

  /// Reads what the device has kept, only once.
  Future<void> load() => _loading ??= _read();
  Future<void>? _loading;

  /// Another window has added an account, used a different one or logged one
  /// out.
  Future<void> follow() async {
    await load();
    // What is being written right now is newer.
    await _writing;
    await _read();
  }

  Future<void> _read() async {
    final logins = await store.read();
    if (_isDisposed || logins == null) return;
    final before = [..._all];
    final next = <PenpotAccount>[
      for (final login in logins) ?_kept(login),
      // Only this window knows the others.
      for (final account in before)
        if (!account.isKept) account,
    ];
    for (final account in before) {
      if (!next.contains(account)) account.client.onRenewed = null;
    }
    _all
      ..clear()
      ..addAll({...next});
    if (!listEquals(before, _all)) notifyListeners();
  }

  /// The account of [login], the known one if possible. Its session can have
  /// been extended by another window.
  PenpotAccount? _kept(ServerLogin login) {
    final known = _all
        .where(
          (account) =>
              account.client.isSession == login.isSession &&
              '${account.client.server}' == login.server &&
              (login.id.isEmpty
                  ? account.client.token == login.token
                  : account.id == login.id),
        )
        .firstOrNull;
    if (known != null) {
      known
        ..isKept = true
        ..client.takeToken(login.token);
      return known;
    }
    try {
      return _watched(
        PenpotAccount(
          client: PenpotClient(
            server: PenpotClient.parseServer(login.server),
            token: login.token,
            send: send,
            isSession: login.isSession,
            open: open,
          ),
          id: login.id,
          name: login.name,
          email: login.email,
          isKept: true,
        ),
      );
    } on PenpotServerException {
      // Nobody can use an address like that.
      return null;
    }
  }

  /// The server extends sessions, the new one has to be kept then.
  PenpotAccount _watched(PenpotAccount account) =>
      account
        ..client.onRenewed = (_) {
          if (account.isKept) unawaited(_put(account));
        };

  /// Takes over a new login as soon as the server has confirmed it. The same
  /// account again replaces the one from before.
  Future<PenpotAccount> add(PenpotClient client, {required bool keep}) async {
    final account = PenpotAccount(client: client, isKept: keep);
    await _ask(account);
    await load();
    _replace(account);
    _all.insert(0, _watched(account));
    notifyListeners();
    await _put(account, first: true);
    return account;
  }

  /// Fails if the server does not accept [account] any more.
  Future<void> check(PenpotAccount account) async {
    if (account.isChecked) return;
    final before = account._login;
    await _ask(account);
    if (account._login == before || !_all.contains(account)) return;
    _replace(account);
    notifyListeners();
    await _put(account);
  }

  Future<void> _ask(PenpotAccount account) async {
    final (:id, :name, :email) = await account.client.whoAmI();
    account
      ..id = '${account.client.server}#$id'
      ..name = name
      ..email = email
      ..isChecked = true;
  }

  /// Removes others with the same identifier.
  void _replace(PenpotAccount account) => _all.removeWhere((other) {
    if (identical(other, account) || other.id != account.id) return false;
    other.client.onRenewed = null;
    return true;
  });

  /// The next window begins with [account].
  Future<void> prefer(PenpotAccount account) async {
    if (identical(_all.firstOrNull, account) || !_all.remove(account)) return;
    _all.insert(0, account);
    notifyListeners();
    await _put(account, first: true);
  }

  /// [account] has a different name now.
  Future<void> rename(PenpotAccount account, String name) async {
    if (name.isEmpty || name == account.name) return;
    account.name = name;
    notifyListeners();
    await _put(account);
  }

  /// Logs [account] out and forgets it.
  Future<void> remove(PenpotAccount account) async {
    if (!_all.remove(account)) return;
    account.client.onRenewed = null;
    notifyListeners();
    onRemoved?.call(account);
    account.isKept = false;
    await _put(account);
    try {
      await account.client.logout();
    } on PenpotServerException {
      // Then the session expires there by itself.
    }
  }

  Future<void> _writing = Future.value();

  /// Brings what the device keeps of [account] up to date, and moves it to the
  /// top if it is the [first]. Other windows write there too, so the rest stays
  /// as it is now.
  Future<void> _put(PenpotAccount account, {bool first = false}) {
    final done = _writing.then((_) async {
      final kept =
          await store.read() ??
          [
            for (final other in _all)
              if (other.isKept) other._login,
          ];
      final login = account._login;
      bool isIt(ServerLogin other) => other.id.isEmpty
          // There was only one then.
          ? other.server == login.server && other.isSession == login.isSession
          : other.id == login.id;
      final at = kept.indexWhere(isIt);
      final next = [
        for (final other in kept)
          if (!isIt(other)) other,
      ];
      if (account.isKept) next.insert(first || at < 0 ? 0 : at, login);
      if (!listEquals(kept, next)) await store.write(next);
    });
    // The next one is written even if this one fails.
    _writing = done.catchError((Object error) => debugPrint('Login: $error'));
    return done;
  }
}
