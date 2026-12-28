import 'dart:convert';
import 'dart:io';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:punktir/online/accounts.dart';
import 'package:punktir/online/connection.dart';
import 'package:punktir/online/penpot_client.dart';
import 'package:punktir/platform/server_access.dart';

/// The file that all windows share.
class _Store implements LoginStore {
  List<ServerLogin>? logins = const [];

  @override
  Future<List<ServerLogin>?> read() async => logins;

  @override
  Future<void> write(List<ServerLogin> logins) async => this.logins = logins;

  List<String> get names => [for (final login in logins!) login.name];
}

/// Two servers. The token is the name of the account there.
class _Servers {
  final Set<String> expired = {};

  /// Session that the next answer hands out.
  String? renewed;

  Future<HttpAnswer> send(HttpAsk ask) async {
    final token =
        ask.headers['authorization']?.split(' ').last ??
        ask.headers['cookie']!.split('=').last.split('-').first;
    if (expired.contains(token)) {
      return HttpAnswer(200, utf8.encode('{}'));
    }
    final cookie = renewed;
    renewed = null;
    return HttpAnswer(
      200,
      utf8.encode(
        jsonEncode({
          'id': 'id-$token',
          'fullname': token,
          'email': '$token@${ask.uri.host}',
        }),
      ),
      cookies: [?cookie],
    );
  }
}

void main() {
  late _Servers servers;
  late _Store store;

  setUp(() {
    servers = _Servers();
    store = _Store();
  });

  /// A window, or a tab in the window of [accounts].
  PenpotConnection open([PenpotAccounts? accounts]) => PenpotConnection(
    accounts ?? PenpotAccounts(send: servers.send, store: store),
  );

  Future<PenpotConnection> withTwo() async {
    final tab = open();
    await tab.connect('penpot.example', 'Anna', remember: true);
    await tab.connect('docker.example', 'Ben', remember: true);
    return tab;
  }

  List<String> namesOf(PenpotConnection tab) => [
    for (final account in tab.accounts.all) account.name,
  ];

  test('the file is readable for versions with only one account', () {
    const ServerLogin first = (
      server: 'https://penpot.example/',
      token: 'auth-token=1',
      isSession: true,
      id: 'https://penpot.example/#1',
      name: 'Anna',
      email: 'anna@b.example',
    );
    const ServerLogin second = (
      server: 'https://docker.example/',
      token: 'key',
      isSession: false,
      id: 'https://docker.example/#2',
      name: 'Ben',
      email: '',
    );
    final json = jsonOfLogins(const [first, second]);
    expect(json['server'], first.server);
    expect(json['token'], first.token);
    expect(json['session'], isTrue);
    expect(loginsFrom(jsonDecode(jsonEncode(json))), const [first, second]);
    expect(loginsFrom({'server': 'https://x.example/', 'token': 'key'}), const [
      (
        server: 'https://x.example/',
        token: 'key',
        isSession: false,
        id: '',
        name: '',
        email: '',
      ),
    ]);
    expect(loginsFrom('nothing'), isEmpty);
  });

  test('a login from an earlier version gets its name', () async {
    store.logins = loginsFrom({
      'server': 'https://penpot.example/',
      'token': 'Anna',
    });
    final tab = open();
    await tab.restore();
    expect(tab.account, 'Anna');
    expect(store.logins!.single.id, 'https://penpot.example/#id-Anna');
    expect(store.logins!.single.email, 'Anna@penpot.example');
  });

  test('every tab has its account, the last one comes first', () async {
    final tab = await withTwo();
    expect(tab.account, 'Ben');
    expect(store.names, ['Ben', 'Anna']);
    final other = open(tab.accounts);
    await other.restore();
    expect(other.account, 'Ben');
    await other.switchTo(tab.accounts.all.last);
    expect(other.account, 'Anna');
    expect(tab.account, 'Ben');
    expect(store.names, ['Anna', 'Ben']);

    // A new window begins with it.
    final window = open();
    await window.restore();
    expect(window.account, 'Anna');
  });

  test('a tab gets the account that its file needs', () async {
    final tab = await withTwo();
    final [ben, anna] = tab.accounts.all;
    expect(PenpotConnection(tab.accounts, wanted: anna.id).current, anna);
    // Another window has to ask the server first.
    final window = PenpotConnection(
      PenpotAccounts(send: servers.send, store: store),
      wanted: anna.id,
    );
    expect(window.current, isNull);
    await window.restore();
    expect(window.account, 'Anna');
    final missing = PenpotConnection(tab.accounts, wanted: 'someone');
    await missing.restore();
    expect(missing.current, isNull);
    expect(tab.current, ben);
  });

  test('after logging out it goes on with the other one', () async {
    final tab = await withTwo();
    final other = open(tab.accounts);
    await other.restore();
    await tab.disconnect();
    await pumpEventQueue();
    expect(tab.account, 'Anna');
    expect(other.account, 'Anna');
    expect(store.names, ['Anna']);
    await tab.disconnect();
    await pumpEventQueue();
    expect(tab.client, isNull);
    expect(other.client, isNull);
    expect(store.logins, isEmpty);
  });

  test('the same account again replaces the one before', () async {
    final tab = await withTwo();
    final other = open(tab.accounts);
    await other.restore();
    final before = other.client;
    await tab.connect('docker.example', 'Ben', remember: true);
    expect(namesOf(tab), ['Ben', 'Anna']);
    expect(other.account, 'Ben');
    expect(other.client, isNot(same(before)));
    // Not remembering it any more leaves the rest alone.
    await tab.connect('docker.example', 'Ben', remember: false);
    expect(namesOf(tab), ['Ben', 'Anna']);
    expect(store.names, ['Anna']);
  });

  test('an expired login does not switch', () async {
    final tab = await withTwo();
    servers.expired.add('Anna');
    final window = open();
    await window.restore();
    await expectLater(
      window.switchTo(window.accounts.all.last),
      throwsA(isA<PenpotServerException>()),
    );
    expect(window.account, 'Ben');
    expect(store.names, ['Ben', 'Anna']);
    expect(tab.account, 'Ben');
  });

  test('windows agree on what is remembered', () async {
    final tab = await withTwo();
    final window = open();
    await window.restore();
    await tab.connect('penpot.example', 'Cleo', remember: true);
    await window.accounts.follow();
    expect(namesOf(window), ['Cleo', 'Ben', 'Anna']);
    expect(window.account, 'Ben');

    // Someone else is writing the file right now.
    final logins = store.logins;
    store.logins = null;
    await window.accounts.follow();
    expect(namesOf(window), hasLength(3));
    store.logins = logins;

    await tab.switchTo(tab.accounts.all[1]);
    await tab.disconnect();
    await window.accounts.follow();
    await pumpEventQueue();
    expect(namesOf(window), ['Cleo', 'Anna']);
    expect(window.account, 'Cleo');
  });

  test('an extended session only changes its own entry', () async {
    store.logins = const [
      (
        server: 'https://penpot.example/',
        token: 'auth-token=Anna-1',
        isSession: true,
        id: 'https://penpot.example/#id-Anna',
        name: 'Anna',
        email: 'Anna@penpot.example',
      ),
    ];
    final window = open();
    await window.restore();
    final tab = open();
    await tab.connect('docker.example', 'Ben', remember: true);
    expect(store.names, ['Ben', 'Anna']);

    // The first window does not know the new account yet.
    servers.renewed = 'auth-token=Anna-2';
    await window.client!.whoAmI();
    await pumpEventQueue();
    expect(store.names, ['Ben', 'Anna']);
    expect(store.logins!.last.token, 'auth-token=Anna-2');
    await tab.accounts.follow();
    expect(tab.accounts.all.last.client.token, 'auth-token=Anna-2');
  });

  test('the keychain of the iPad keeps them for this installation', () async {
    TestWidgetsFlutterBinding.ensureInitialized();
    final messenger =
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    const channel = KeychainLoginStore.channel;
    String? kept;
    var isLocked = false;
    messenger.setMockMethodCallHandler(channel, (call) async {
      if (isLocked) throw PlatformException(code: 'keychain');
      if (call.method == 'write') kept = call.arguments as String?;
      return call.method == 'read' ? kept : null;
    });
    addTearDown(() => messenger.setMockMethodCallHandler(channel, null));
    final folder = Directory.systemTemp.createTempSync('pp-keychain-');
    addTearDown(() => folder.deleteSync(recursive: true));
    final mark = File('${folder.path}/penpot-server.json');
    final store = KeychainLoginStore(mark: () async => mark);
    const login = (
      server: 'https://penpot.example',
      token: 'secret',
      isSession: false,
      id: 'a',
      name: 'Anna',
      email: '',
    );

    expect(await store.read(), isEmpty);
    await store.write([login]);
    expect(await store.read(), [login]);
    expect(kept, contains('secret'));
    expect(mark.readAsStringSync(), isEmpty, reason: 'nothing in the folder');

    isLocked = true;
    expect(await store.read(), isNull);
    isLocked = false;

    // The app was deleted and installed again, the keychain stays.
    mark.deleteSync();
    expect(await store.read(), isEmpty);
    await store.write([login]);
    await store.write(const []);
    expect((kept, mark.existsSync()), (null, false));
  });

  test('two accounts with the same name show their address', () async {
    final tab = await withTwo();
    final [ben, anna] = tab.accounts.all;
    expect(tab.accounts.labelOf(ben), 'Ben · docker.example');
    await tab.connect('penpot.example', 'Cleo', remember: false);
    await tab.accounts.rename(tab.current!, 'Anna');
    expect(tab.accounts.labelOf(anna), 'Anna@penpot.example · penpot.example');
    expect(
      tab.accounts.labelOf(tab.current!),
      'Cleo@penpot.example · penpot.example',
    );
  });
}
