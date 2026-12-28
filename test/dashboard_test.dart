import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';
import 'dart:ui' show Rect;

import 'package:flutter_test/flutter_test.dart';
import 'package:punktir/format/penpot_package.dart';
import 'package:punktir/online/account.dart';
import 'package:punktir/online/accounts.dart';
import 'package:punktir/online/connection.dart';
import 'package:punktir/online/dashboard.dart';
import 'package:punktir/online/dashboard_desk.dart';
import 'package:punktir/online/penpot_client.dart';
import 'package:punktir/online/team_fonts.dart';
import 'package:punktir/online/teams.dart';
import 'package:punktir/online/thumbnails.dart';
import 'package:punktir/online/webhooks.dart';

import 'dash_server.dart';
import 'live_server.dart';

class _Store implements LoginStore {
  _Store([this.logins = const []]);

  List<ServerLogin> logins;

  @override
  Future<List<ServerLogin>> read() async => logins;

  @override
  Future<void> write(List<ServerLogin> logins) async => this.logins = logins;
}

const ServerLogin _login = (
  server: 'https://penpot.example/',
  token: 'secret',
  isSession: false,
  id: '',
  name: '',
  email: '',
);

/// Lets everything finish that was just started.
Future<void> _settle() =>
    Future<void>.delayed(const Duration(milliseconds: 20));

void main() {
  late DashServer server;
  late PenpotConnection connection;
  late DashboardDesk desk;
  late List<String> notices;
  late List<ThumbnailSource> drawn;
  Completer<void>? brush;

  setUp(() {
    server = DashServer();
    connection = PenpotConnection(
      PenpotAccounts(send: server.send, store: _Store(const [_login])),
    );
    notices = [];
    drawn = [];
    brush = null;
    desk = DashboardDesk(
      connection,
      onNotice: notices.add,
      draw: (source) async {
        drawn.add(source);
        await brush?.future;
        return Uint8List(1);
      },
    );
  });
  tearDown(() {
    desk.dispose();
    connection.dispose();
  });

  Future<void> signIn() async {
    await desk.restore();
    await _settle();
  }

  List<String> commands() => [for (final (command, _) in server.asks) command];

  group('Login', () {
    test('shows the projects of the own team afterwards', () async {
      server
        ..addProject('shop', 'Shop')
        ..addProject('foreign', 'Foreign', team: DashServer.studio);
      expect(desk.section, DashSection.device);
      await signIn();
      expect(desk.section, DashSection.projects);
      expect(desk.account, 'Anna Sample');
      expect(
        [for (final team in desk.teams) team.title],
        ['Personal Projects', 'Studio'],
      );
      expect(desk.team?.isDefault, isTrue);
      // The latest first.
      expect(
        [for (final p in desk.visibleProjects) p.title],
        ['Shop', 'Drafts'],
      );
    });

    test('without a remembered one it stays with the device', () async {
      connection.dispose();
      connection = PenpotConnection(
        PenpotAccounts(send: server.send, store: _Store()),
      );
      desk.dispose();
      desk = DashboardDesk(connection, onNotice: notices.add);
      await signIn();
      expect(desk.section, DashSection.device);
      expect(desk.isConnected, isFalse);
      expect(server.asks, isEmpty);
    });

    test('logging out leads back to the device', () async {
      await signIn();
      await desk.logOut();
      expect(desk.section, DashSection.device);
      expect(desk.teams, isEmpty);
      expect(desk.visibleProjects, isEmpty);
    });

    testWidgets('keeps trying without a network', (tester) async {
      var isOffline = true;
      connection.dispose();
      connection = PenpotConnection(
        PenpotAccounts(
          store: _Store(const [_login]),
          send: (ask) async =>
              isOffline ? throw ServerUnreachable() : server.send(ask),
        ),
      );
      desk.dispose();
      desk = DashboardDesk(connection, onNotice: notices.add);
      await desk.restore();
      expect(desk.isConnected, isFalse);
      expect(desk.problem, contains('cannot be reached'));
      await tester.pump(DashboardDesk.retryDelay);
      expect(desk.isConnected, isFalse);
      isOffline = false;
      await tester.pump(DashboardDesk.retryDelay);
      await tester.pumpAndSettle();
      expect(desk.isConnected, isTrue);
      expect(desk.problem, isNull);
      expect(desk.section, DashSection.projects);
    });

    test('reports when the server does not answer', () async {
      server.failing = 'get-projects';
      await signIn();
      expect(desk.problem, isNotNull);
      await desk.refresh();
      expect(desk.problem, isNull);
      expect(desk.visibleProjects, hasLength(1));
    });
  });

  group('Projects', () {
    test('create, rename, pin and delete', () async {
      server.addProject('shop', 'New Project 1');
      await signIn();
      await desk.createProject();
      final project = desk.visibleProjects.firstWhere(
        (project) => project.id == desk.editing,
      );
      expect(project.name, 'New Project 2');

      await desk.renameProject(project, 'Fair');
      expect(desk.editing, isNull);
      expect(server.project(project.id)['name'], 'Fair');
      expect(desk.pinned, isEmpty);
      await desk.pin(desk.visibleProjects.firstWhere((p) => p.name == 'Fair'));
      expect([for (final p in desk.pinned) p.name], ['Fair']);

      await desk.deleteProject(desk.pinned.single);
      expect(desk.pinned, isEmpty);
      expect(
        [for (final p in desk.visibleProjects) p.title],
        ['New Project 1', 'Drafts'],
      );
      expect(notices.last, contains('deleted'));
    });

    test('an empty name changes nothing', () async {
      server.addProject('shop', 'Shop');
      await signIn();
      desk.editing = 'shop';
      await desk.renameProject(desk.visibleProjects.first, '');
      expect(desk.editing, isNull);
      expect(commands(), isNot(contains('rename-project')));
    });

    test('duplicating opens the copy', () async {
      server
        ..addProject('shop', 'Shop')
        ..addFile('Start', project: 'shop');
      await signIn();
      await desk.duplicateProject(desk.visibleProjects.first);
      expect(desk.section, DashSection.project);
      expect(desk.project?.name, 'Shop (copy)');
      expect(
        [for (final f in desk.filesIn(desk.project!.id)!) f.name],
        ['Start'],
      );
    });

    test('move to another team', () async {
      server.addProject('shop', 'Shop');
      await signIn();
      final studio = desk.teams.last;
      await desk.moveProject(desk.visibleProjects.first, studio);
      await _settle();
      expect(desk.team?.name, 'Studio');
      expect(desk.section, DashSection.projects);
      expect(
        [for (final p in desk.visibleProjects) p.title],
        ['Shop', 'Drafts'],
      );
    });
  });

  group('Files', () {
    test('create with a free name', () async {
      server.addFile('New File 1');
      await signIn();
      desk.go(DashSection.project, projectId: 'drafts');
      await _settle();
      expect(desk.isInDrafts, isTrue);
      final file = await desk.createFile(desk.project!);
      expect(file?.name, 'New File 2');
      expect(file?.teamId, DashServer.own);
      expect(server.namesIn('drafts'), ['New File 1', 'New File 2']);
    });

    test('duplicate, move, delete', () async {
      server
        ..addProject('shop', 'Shop')
        ..addFile('Start')
        ..addFile('Checkout');
      await signIn();
      desk.go(DashSection.project, projectId: 'drafts');
      await _settle();
      DashFile named(String name) =>
          desk.filesIn('drafts')!.firstWhere((file) => file.name == name);
      await desk.duplicateFiles([named('Start')]);
      await desk.duplicateFiles([named('Start')]);
      expect(server.namesIn('drafts'), [
        'Start',
        'Checkout',
        'Start (copy)',
        'Start (copy) 2',
      ]);

      desk
        ..select(named('Start'))
        ..select(named('Checkout'), toggle: true);
      expect(desk.withSelection(named('Checkout')), hasLength(2));
      expect(desk.withSelection(named('Start (copy)')), hasLength(1));
      final shop = desk.visibleProjects.firstWhere((p) => p.name == 'Shop');
      await desk.moveFiles(desk.selected, shop);
      expect(server.namesIn('shop'), ['Start', 'Checkout']);
      expect(desk.selection, isEmpty);
      // In the same team one stays where one is.
      expect(desk.isInDrafts, isTrue);

      await desk.deleteFiles(desk.filesIn('drafts')!);
      expect(server.namesIn('drafts'), isEmpty);
      expect(desk.filesIn('drafts'), isEmpty);
    });

    test('moving to another team leads there', () async {
      server.addFile('Start');
      await signIn();
      final target = desk.everywhere.firstWhere((p) => p.team == 'Studio');
      expect(target.title, 'Drafts');
      await desk.moveFiles(desk.filesIn('drafts')!, target);
      expect(server.namesIn('drafts-2'), ['Start']);
      expect(desk.team?.name, 'Studio');
      expect(desk.project?.id, 'drafts-2');
      expect(desk.filesIn('drafts-2'), hasLength(1));
    });

    test('a selection does not span projects', () async {
      server
        ..addProject('shop', 'Shop')
        ..addFile('Start')
        ..addFile('Store', project: 'shop');
      await signIn();
      desk
        ..select(desk.filesIn('drafts')!.single)
        ..select(desk.filesIn('shop')!.single, toggle: true);
      expect(desk.selected.single.name, 'Start');
      desk.select(desk.filesIn('shop')!.single);
      expect(desk.selected.single.name, 'Store');
    });

    test('libraries: publish, list, who uses them', () async {
      final file = server.addFile('Blocks');
      server.users['${file['id']}'] = ['Home page'];
      await signIn();
      await desk.share(desk.filesIn('drafts')!, isShared: true);
      desk.go(DashSection.libraries);
      await _settle();
      final library = desk.libraries!.single;
      expect(library.isShared, isTrue);
      expect(library.summary?.components, 3);
      expect(library.summary?.componentSamples, [
        (id: 'button', name: 'Button'),
        (id: 'field', name: 'Field'),
      ]);
      expect(library.summary?.colorSamples.single.name, 'Brand');
      expect(await desk.usersOf([library]), ['Home page']);
    });

    test('comments in the files of the team', () async {
      final file = server.addFile('Start');
      server
        ..addThread(file, 'First')
        ..addThread(file, 'Second', number: 2);
      await signIn();
      expect([
        for (final thread in desk.news) (thread.fileName, thread.number),
      ], unorderedEquals([('Start', 1), ('Start', 2)]));
      expect(desk.news.first.fileId, file['id']);
      await desk.readAll();
      expect(desk.news, isEmpty);
      expect(notices.last, 'Marked all notifications as read');
      final (_, body) = server.asks.lastWhere(
        (ask) => ask.$1 == 'mark-all-threads-as-read',
      );
      expect(body['threads'], hasLength(2));
    });

    test('a deleted project comes back with its files', () async {
      server
        ..addProject('fair', 'Fair')
        ..addFile('Stand', project: 'fair')
        ..addFile('Start');
      await signIn();
      final fair = desk.visibleProjects.firstWhere((p) => p.name == 'Fair');
      await desk.deleteProject(fair);
      desk.go(DashSection.deleted);
      await _settle();
      final gone = desk.projects!.firstWhere((p) => p.id == 'fair');
      expect(gone.isDeleted, isTrue);
      expect(desk.deletedIn(gone).single.name, 'Stand');
      await desk.restoreProject(gone);
      expect(desk.deletedIn(gone), isEmpty);
      desk.go(DashSection.projects);
      await _settle();
      expect(desk.filesIn('fair')!.single.name, 'Stand');
    });

    test('an error does not go unnoticed', () async {
      server.addFile('Start');
      await signIn();
      server.failing = 'delete-file';
      await desk.deleteFiles(desk.filesIn('drafts')!);
      expect(notices.last, isNot(contains('deleted')));
      expect(desk.filesIn('drafts'), hasLength(1));
    });
  });

  group('Trash', () {
    test('restore and delete for good', () async {
      server
        ..addProject('shop', 'Shop')
        ..addFile('Start')
        ..addFile('Store', project: 'shop');
      await signIn();
      await desk.deleteFiles(desk.filesIn('drafts')!);
      await desk.deleteProject(
        desk.visibleProjects.firstWhere((p) => p.name == 'Shop'),
      );
      desk.go(DashSection.deleted);
      await _settle();
      expect({for (final file in desk.deleted!) file.name}, {'Start', 'Store'});
      // For “Store” the deadline is only on the project.
      expect(
        desk.deleted!.map((file) => file.deletedFrom?.isAfter(DateTime.now())),
        everyElement(isTrue),
      );

      DashFile named(String name) =>
          desk.deleted!.firstWhere((file) => file.name == name);
      await desk.restoreFiles([named('Store')]);
      expect(server.namesIn('shop'), ['Store']);
      expect(server.project('shop')['deletedAt'], isNull);
      await desk.purgeFiles([named('Start')]);
      expect(desk.deleted, isEmpty);
      expect(server.files, hasLength(1));
    });
  });

  group('Team', () {
    Future<void> openStudio(DashSection section) async {
      await signIn();
      desk.chooseTeam(desk.teams.last);
      await _settle();
      desk.go(section);
      await _settle();
    }

    test('members, roles and handing over', () async {
      server
        ..addMember('zoe', 'Zoe', role: 'viewer')
        ..addMember('me', 'Anna Sample', role: 'owner')
        ..addMember('ben', 'Ben');
      await openStudio(DashSection.members);
      expect(desk.me, 'me');
      // The owner comes first, then by the date of joining.
      expect(
        [for (final member in desk.members!) member.id],
        ['me', 'zoe', 'ben'],
      );
      await desk.setRole(desk.members!.last, TeamRole.admin);
      expect(desk.members!.last.role, TeamRole.admin);
      await desk.removeMember(desk.members![1]);
      expect(desk.members, hasLength(2));
      expect(notices.last, 'Zoe is no longer in the team.');
      expect(desk.team!.isOwner, isTrue);
      await desk.setRole(desk.members!.last, TeamRole.owner);
      // Afterwards the new permissions apply.
      expect(desk.team!.isOwner, isFalse);
      expect(desk.team!.isAdmin, isTrue);
      expect(desk.members!.first.id, 'ben');
    });

    test('invite, change, send again and withdraw', () async {
      server
        ..addMember('me', 'Anna Sample', role: 'admin')
        ..addMember('ben', 'Ben');
      await openStudio(DashSection.members);
      desk.go(DashSection.invitations);
      await _settle();
      expect(desk.invitations, isEmpty);
      // Ben is already there.
      expect(
        await desk.invite({
          'ben@penpot.example',
          'cleo@example.com',
          'dan@example.com',
        }, TeamRole.viewer),
        isTrue,
      );
      expect(notices.last, '2 invitations have been sent.');
      expect(
        [for (final open in desk.invitations!) open.email],
        ['cleo@example.com', 'dan@example.com'],
      );
      expect(
        await desk.invite({'ben@penpot.example'}, TeamRole.admin),
        isFalse,
      );
      await desk.setInvitationRole(desk.invitations!.first, TeamRole.admin);
      expect(desk.invitations!.first.role, TeamRole.admin);
      expect(
        await desk.linkTo(desk.invitations!.first),
        'https://penpot.example/#/auth/verify-token?token='
        'a%2Bb%2Fcleo%40example.com',
      );
      desk
        ..choose(desk.invitations!.first)
        ..choose(desk.invitations!.last)
        ..choose(desk.invitations!.last);
      await desk.inviteAgain(desk.chosenInvitations);
      expect(desk.chosen, isEmpty);
      final (_, last) = server.asks.lastWhere(
        (ask) => ask.$1 == 'create-team-invitations',
      );
      expect(last['invitations'], [
        {'email': 'cleo@example.com', 'role': 'admin'},
      ]);
      await desk.withdraw(desk.invitations!.toList());
      expect(desk.invitations, isEmpty);
    });

    test('whoever may not invite does not ask for invitations', () async {
      server.addMember('me', 'Anna Sample');
      await openStudio(DashSection.invitations);
      expect(desk.invitations, isEmpty);
      expect(commands(), isNot(contains('get-team-invitations')));
      expect(desk.problem, isNull);
    });

    test('create, rename, numbers, leave and delete', () async {
      await signIn();
      await desk.createTeam(' Fair ');
      expect(desk.team!.name, 'Fair');
      expect(desk.section, DashSection.projects);
      expect(desk.visibleProjects.single.isDefault, isTrue);
      await desk.renameTeam(desk.team!, 'Fair 2027');
      expect(desk.team!.name, 'Fair 2027');
      desk.go(DashSection.settings);
      await _settle();
      expect(desk.stats, (projects: 0, files: 0));
      await desk.setTeamPhoto(desk.team!, Uint8List(3), 'image/png');
      expect(desk.team!.photoId, 'team-photo');
      await desk.deleteTeam(desk.team!);
      expect(desk.team!.isDefault, isTrue);
      expect(desk.section, DashSection.projects);
      desk.chooseTeam(desk.teams.last);
      await _settle();
      await desk.leaveTeam(desk.team!, heir: 'ben');
      expect(
        server.asks.map((ask) => ask.$2),
        contains(equals({'id': DashServer.studio, 'reassignTo': 'ben'})),
      );
      expect(desk.teams, hasLength(1));
    });

    test('webhooks', () async {
      await openStudio(DashSection.webhooks);
      expect(desk.webhooks, isEmpty);
      server
        ..failing = 'create-webhook'
        ..reason = 'webhook-validation'
        ..hint = 'unexpected-status:404';
      Future<String?> save([Webhook? old]) => desk.saveWebhook(
        old,
        address: 'https://example.com/hook',
        type: Webhook.types.last,
        isActive: old != null,
      );
      expect(await save(), 'Unexpected status 404');
      expect(await save(), isNull);
      await _settle();
      expect(desk.webhooks!.single.isActive, isFalse);
      expect(desk.webhooks!.single.type, 'application/transit+json');
      expect(await save(desk.webhooks!.single), isNull);
      await _settle();
      expect(desk.webhooks!.single.isActive, isTrue);
      server.webhooks.single['errorCode'] = 'ssl-validation-error';
      await desk.refresh();
      expect(desk.webhooks!.single.lastDelivery, contains('SSL'));
      await desk.deleteWebhook(desk.webhooks!.single);
      expect(desk.webhooks, isEmpty);
    });

    test("reports Penpot's reasons in our own words", () async {
      server.addMember('me', 'Anna Sample', role: 'admin');
      await openStudio(DashSection.members);
      server
        ..failing = 'create-team-invitations'
        ..reason = 'max-quote-reached';
      expect(await desk.invite({'x@example.com'}, TeamRole.editor), isFalse);
      expect(notices.last, 'A limit of the server has been reached.');
    });

    test('names and addresses', () {
      expect(DashboardDesk.problemWithName('Fair 2027'), isNull);
      for (final name in ['', '  ', 'a.b', 'a/b', 'a:b', 'x' * 251]) {
        expect(DashboardDesk.problemWithName(name), isNotNull, reason: name);
      }
      final (:emails, :rest) = parseEmails(
        'Cleo@Example.com, dan@example.com;cleo@example.com broken@ a@b',
      );
      expect(emails, {'cleo@example.com', 'dan@example.com'});
      expect(rest, ['broken@', 'a@b']);
    });
  });

  group('Account', () {
    Future<void> open(DashSection section) async {
      await signIn();
      desk.go(section);
      await _settle();
    }

    test('name, picture and address', () async {
      await open(DashSection.profile);
      expect(desk.section.isAboutAccount, isTrue);
      expect(desk.profile!.email, 'me@penpot.example');
      await desk.renameAccount(' Anna New ');
      expect(desk.profile!.name, 'Anna New');
      // This is what it says at the bottom left too.
      expect(desk.account, 'Anna New');
      await desk.renameAccount('  ');
      expect(desk.account, 'Anna New');
      await desk.setAccountPhoto(Uint8List(3), 'image/jpeg');
      expect(desk.profile!.photoId, 'account-photo');
      await desk.deleteAccountPhoto();
      expect(desk.profile!.photoId, isNull);
      await desk.changeEmail('new@penpot.example');
      expect(desk.profile!.email, 'new@penpot.example');
      expect(notices.last, contains('now new@penpot.example'));
    });

    test('is gone after deleting it', () async {
      await open(DashSection.profile);
      server
        ..failing = 'delete-profile'
        ..reason = 'owner-teams-with-people';
      await desk.deleteAccount();
      expect(notices.last, contains('Reassign your teams'));
      expect(desk.isConnected, isTrue);
      await desk.deleteAccount();
      expect(desk.isConnected, isFalse);
      expect(server.profile, isEmpty);
    });

    test('notifications, those from Penpot first', () async {
      await open(DashSection.notifications);
      expect(desk.profile!.notifications, (
        comments: NotifyAbout.all,
        mailedComments: NotifyAbout.partial,
        mailsInvitations: true,
      ));
      const wish = (
        comments: NotifyAbout.partial,
        mailedComments: NotifyAbout.none,
        mailsInvitations: false,
      );
      await desk.setNotifications(wish);
      expect(
        server.asks.map((ask) => ask.$2),
        contains(
          equals({
            'dashboardComments': 'partial',
            'emailComments': 'none',
            'emailInvites': 'none',
          }),
        ),
      );
      expect(desk.profile!.notifications, wish);
    });

    test('password: what the server does not like is shown', () async {
      await open(DashSection.password);
      expect(desk.hasSession, isFalse);
      server
        ..failing = 'update-profile-password'
        ..reason = 'old-password-not-match';
      expect(await desk.changePassword(old: 'x', password: 'y'), isFalse);
      expect(notices.last, 'Old password is incorrect');
      server
        ..failing = 'update-profile-password'
        ..reason = 'weak-password'
        ..details = [
          'errors.weak-password.insufficient-digits',
          'errors.weak-password.insufficient-special',
        ];
      expect(await desk.changePassword(old: 'x', password: 'y'), isFalse);
      expect(
        notices.last,
        'The new password is missing: a digit, a special character.',
      );
      expect(await desk.changePassword(old: 'x', password: 'n3w!'), isTrue);
      expect(server.password, 'n3w!');
      for (final notice in notices) {
        expect(notice, isNot(contains('n3w!')), reason: notice);
      }
    });

    test('create and delete access tokens', () async {
      await open(DashSection.accessKeys);
      // The key for Penpot's MCP server does not belong here.
      expect(desk.accessKeys, isEmpty);
      expect(await desk.createAccessKey('Script', days: 30), 'new-token');
      expect(await desk.createAccessKey('Forever'), 'new-token');
      final [first, second] = desk.accessKeys!;
      expect(first.expires!.difference(DateTime.now()).inDays, 29);
      expect(first.isExpired, isFalse);
      expect(second.expires, isNull);
      await desk.deleteAccessKey(first);
      expect(desk.accessKeys!.single.name, 'Forever');
    });
  });

  group('Fonts', () {
    Uint8List asset(String name) =>
        File('assets/fonts/$name.ttf').readAsBytesSync();

    test('are grouped by family', () async {
      server
        ..addFont('House', 700)
        ..addFont('House', 400, italic: true)
        ..addFont('House', 400, name: 'Book')
        ..addFont('Bureau', 950)
        ..addFont('Foreign', 400, team: DashServer.studio);
      await signIn();
      expect(
        [for (final font in desk.fonts!) font.family],
        ['Bureau', 'House'],
      );
      final house = desk.fonts!.last;
      expect(
        [for (final cut in house.cuts) cut.label],
        ['Book', 'Regular Italic', 'Bold'],
      );
      expect(house.asFamily.id, 'custom-house');
      final client = desk.client!;
      final file = await client.teamFontFile(house);
      expect(file.name, 'House.zip');
      expect(utf8.decode(file.bytes), 'download-font-family');
      final single = await client.teamFontFile(desk.fonts!.first);
      expect(utf8.decode(single.bytes), 'download-font');
      expect(
        [for (final v in house.asFamily.variants) v.id],
        ['normal-400', 'italic-400', 'normal-700'],
      );
    });

    test('upload, rename and delete', () async {
      await signIn();
      desk.go(DashSection.fonts);
      await _settle();
      desk.addFonts([
        ('sourcesanspro-bold.ttf', asset('sourcesanspro-bold')),
        ('sourcesanspro-italic.ttf', asset('sourcesanspro-italic')),
        ('Note.txt', utf8.encode('nothing')),
      ]);
      expect(notices.single, contains('Note.txt'));
      expect(
        [
          for (final upload in desk.uploads)
            (upload.family, upload.weight, upload.italic),
        ],
        [('Source Sans Pro', 700, false), ('Source Sans Pro', 400, true)],
      );
      desk.renameUpload(desk.uploads.first, 'House/Font');
      expect(desk.uploads.first.family, 'Source Sans Pro');
      await desk.uploadFonts(desk.uploads);
      expect(desk.uploads, isEmpty);
      // Both belong to the same font.
      final font = desk.fonts!.single;
      expect(font.cuts, hasLength(2));
      expect(server.assets[font.cuts.last.fileId], asset('sourcesanspro-bold'));

      await desk.renameFont(font, 'House font');
      expect(desk.fonts!.single.family, 'House font');
      await desk.deleteFontCut(desk.fonts!.single, font.cuts.first);
      expect(desk.fonts!.single.cuts, hasLength(1));
      await desk.deleteFont(desk.fonts!.single);
      expect(desk.fonts, isEmpty);
    });

    test('what the server rejects stays in the list', () async {
      await signIn();
      desk.addFonts([('House-Bold.ttf', asset('WorkSans-700'))]);
      server.failing = 'create-font-variant';
      await desk.uploadFonts(desk.uploads);
      expect(notices.single, contains('Work Sans'));
      expect(desk.uploads.single.isUploading, isFalse);
      expect(server.fonts, isEmpty);
    });

    test('weight, slant and family from names, as in Penpot', () {
      for (final (name, weight, italic) in const [
        ('', 400, false),
        ('Regular', 400, false),
        ('Bold Italic', 700, true),
        ('BoldItalic', 700, true),
        ('ExtraBoldItalic', 800, true),
        ('SemiBold', 600, false),
        ('Demi Bold', 600, false),
        ('Thin Oblique', 100, true),
        ('Ultra Light', 200, false),
        ('Medium', 500, false),
        ('Heavy', 900, false),
        ('Extra Black', 950, false),
        ('Blackout', 400, false),
        ('Inter-Medium_v2', 500, false),
      ]) {
        expect(FontNames.weightOf(name), weight, reason: name);
        expect(FontNames.isItalic(name), italic, reason: name);
      }
      expect(FontNames.familyOf('OpenSans-BoldItalic'), 'OpenSans');
      expect(FontNames.familyOf('Work_Sans-Medium-VF'), 'Work Sans');
      expect(FontNames.familyOf('Bold'), 'Bold');
      expect(FontNames.isValid('Street 1.0'), isTrue);
      expect(FontNames.isValid('House/Font'), isFalse);
      expect(FontNames.isValid(' '), isFalse);
    });
  });

  test('the search waits until nobody types any more', () async {
    server
      ..addFile('Home page')
      ..addFile('Checkout');
    await signIn();
    desk
      ..search('ho')
      ..search('home');
    expect(desk.section, DashSection.search);
    expect(desk.found, isNull);
    await Future<void>.delayed(const Duration(milliseconds: 700));
    expect([for (final file in desk.found!) file.name], ['Home page']);
    expect(commands().where((c) => c == 'search-files'), hasLength(1));
    desk.go(DashSection.projects);
    expect(desk.term, isEmpty);
  });

  test('names that exist already', () {
    expect(freshName('New File', []), 'New File 1');
    expect(freshName('New File', ['New File 1', 'x']), 'New File 2');
    expect(copyName('Start', ['Start']), 'Start (copy)');
    expect(copyName('Start', ['Start (copy)']), 'Start (copy) 2');
  });

  group('Thumbnails', () {
    final demo = PenpotPackage.decode(
      File('assets/demo.penpot').readAsBytesSync(),
    );

    /// This is how the server answers if [boardId] is the chosen board.
    String answer({String? boardId}) {
      final page = demo.pages.first;
      final shown = boardId == null
          ? page.objects.values
          : page.subtreeOf(boardId);
      return jsonEncode({
        '~:file-id': '~u${demo.mainFileId}',
        '~:revn': 3,
        '~:page': {
          ...asTransit(page.meta)! as Map<String, dynamic>,
          '~:thumbnail-frame-id': ?(boardId == null ? null : '~u$boardId'),
          '~:objects': {
            for (final shape in shown)
              '~u${shape.id}': {'~#shape': asTransit(shape.json)},
          },
        },
      });
    }

    test('show the whole first page', () {
      final source = readThumbnail(answer(), demo.mainFileId)!;
      final page = demo.pages.first;
      expect(source.page.root.children, page.root.children);
      expect(source.page.objects.length, page.objects.length);
      expect(source.area.width / source.area.height, closeTo(1.5, 1e-9));
      for (final id in page.root.children) {
        final bounds = page[id]!.bounds;
        expect(source.area.expandToInclude(bounds), source.area);
      }
    });

    test('or only the chosen board', () {
      final board = demo.pages.first.root.children.first;
      final source = readThumbnail(answer(boardId: board), demo.mainFileId)!;
      expect(source.page.root.children, [board]);
      final bounds = demo.pages.first[board]!.bounds;
      expect(source.area.center.dx, closeTo(bounds.center.dx, 1e-6));
      expect(
        source.area.width,
        closeTo(
          bounds.width > bounds.height * 1.5
              ? bounds.width
              : bounds.height * 1.5,
          1e-6,
        ),
      );
    });

    test('an empty page has none', () {
      expect(readThumbnail('{"~:page": {}}', 'x'), isNull);
      expect(readThumbnail('{}', 'x'), isNull);
    });

    test('of components, the libraries come as a set', () {
      Map<String, Object?> point(double x, double y) => {
        '~#point': {'~:x': x, '~:y': y},
      };
      final text = jsonEncode({
        '~#set': [
          {
            '~:id': '~ushelf',
            '~:library-summary': {
              '~:components': {
                '~:count': 1,
                '~:sample': [
                  {
                    '~:id': '~ubutton',
                    '~:name': 'Button',
                    '~:main-instance-id': '~umain',
                    '~:objects': {
                      '~umain': {
                        '~#shape': {
                          '~:id': '~umain',
                          '~:type': '~:frame',
                          '~:name': 'Button',
                          '~:parent-id': '~uelsewhere',
                          '~:frame-id': '~uelsewhere',
                          '~:shapes': <Object?>[],
                          '~:points': [
                            point(10, 20),
                            point(110, 20),
                            point(110, 60),
                            point(10, 60),
                          ],
                        },
                      },
                    },
                  },
                ],
              },
            },
          },
        ],
      });
      final button = readSamples(text)['button']!;
      expect(button.page.root.children, ['main']);
      expect(button.page['main']!.name, 'Button');
      expect(button.area, const Rect.fromLTWH(10, -10, 100, 100));
    });

    test('come from the server or are drawn, at most two at a time', () async {
      server
        ..assets['image'] = Uint8List(7)
        ..addFile('Done', thumbnail: 'image');
      for (var i = 0; i < 4; i++) {
        server.addFile('New $i');
      }
      final send = server.send;
      connection.dispose();
      connection = PenpotConnection(
        PenpotAccounts(
          store: _Store(const [_login]),
          send: (ask) async =>
              ask.uri.pathSegments.last == 'get-file-data-for-thumbnail'
              ? HttpAnswer(200, utf8.encode(answer()))
              : send(ask),
        ),
      );
      desk.dispose();
      desk = DashboardDesk(
        connection,
        onNotice: notices.add,
        draw: (source) async {
          drawn.add(source);
          await brush?.future;
          return Uint8List(1);
        },
      );
      await signIn();
      final files = desk.filesIn('drafts')!;
      final ready = files.firstWhere((file) => file.name == 'Done');
      expect(await desk.thumbnailOf(ready), hasLength(7));
      expect(drawn, isEmpty);

      brush = Completer();
      final missing = [
        for (final file in files)
          if (file.thumbnailId == null) desk.thumbnailOf(file),
      ];
      await Future<void>.delayed(const Duration(milliseconds: 500));
      expect(drawn, hasLength(2));
      brush!.complete();
      expect(await Future.wait(missing), everyElement(hasLength(1)));
      expect(drawn, hasLength(4));
      // Nobody draws it a second time.
      await desk.thumbnailOf(files.last);
      expect(drawn, hasLength(4));
    });
  });
}
