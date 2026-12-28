import 'dart:typed_data';

import '../format/json_utils.dart';
import '../l10n/l10n.dart';
import 'dashboard.dart';
import 'penpot_client.dart';

/// What someone may do in a team, `types/team.cljc` in Penpot.
enum TeamRole {
  viewer('Viewer'),
  editor('Editor'),
  admin('Admin'),
  owner('Owner');

  const TeamRole(this._label);

  final String _label;
  String get label => tr(_label);

  static TeamRole of(Object? name) =>
      values.where((role) => role.name == name).firstOrNull ?? viewer;
}

class TeamMember {
  const TeamMember({
    required this.id,
    required this.name,
    required this.email,
    required this.role,
    this.photoId,
  });

  factory TeamMember.fromJson(Json json) => TeamMember(
    id: '${json['id'] ?? json['profileId']}',
    name: '${json['name'] ?? json['fullname'] ?? ''}',
    email: '${json['email'] ?? ''}',
    photoId: json['photoId'] as String?,
    role: json['isOwner'] == true
        ? TeamRole.owner
        : json['isAdmin'] == true
        ? TeamRole.admin
        : json['canEdit'] == true
        ? TeamRole.editor
        : TeamRole.viewer,
  );

  final String id;
  final String name;
  final String email;
  final TeamRole role;
  final String? photoId;
}

class TeamInvitation {
  const TeamInvitation({
    required this.email,
    required this.role,
    required this.isExpired,
  });

  factory TeamInvitation.fromJson(Json json) => TeamInvitation(
    email: '${json['email'] ?? ''}',
    role: TeamRole.of(json['role']),
    isExpired: json['expired'] == true,
  );

  final String email;
  final TeamRole role;
  final bool isExpired;
}

typedef TeamStats = ({int projects, int files});

/// Commands for teams, their members and invitations.
extension TeamCommands on PenpotClient {
  Future<DashTeam> createTeam(String name) async => DashTeam.fromJson(
    asJson(await ask('create-team', {'name': name})) ?? const {},
  );

  Future<void> renameTeam(String id, String name) =>
      ask('update-team', {'id': id, 'name': name});

  Future<void> deleteTeam(String id) => ask('delete-team', {'id': id});

  /// Whoever owns the team has to hand it over to [heir] first.
  Future<void> leaveTeam(String id, {String? heir}) =>
      ask('leave-team', {'id': id, 'reassignTo': ?heir});

  /// [type] is `image/png` or `image/jpeg`.
  Future<void> setTeamPhoto(String id, Uint8List bytes, String type) => submit(
    'update-team-photo',
    {'team-id': id},
    part: 'file',
    fileName: type.replaceFirst('image/', 'team.'),
    type: type,
    bytes: bytes,
  );

  Future<TeamStats> teamStats(String id) async {
    final json = asJson(await ask('get-team-stats', {'teamId': id}));
    int count(String key) => doubleOr(json?[key], 0).toInt();
    // The drafts do not count as a project.
    return (projects: count('projects') - 1, files: count('files'));
  }

  // --- Members --------------------------------------------------------------

  /// Whoever owns the team comes first.
  Future<List<TeamMember>> teamMembers(String teamId) async {
    final members = [
      for (final json in asJsonList(
        await ask('get-team-members', {'teamId': teamId}),
      ))
        (TeamMember.fromJson(json), '${json['createdAt'] ?? ''}'),
    ]..sort((a, b) => a.$2.compareTo(b.$2));
    return [
      for (final isOwner in [true, false])
        for (final (member, _) in members)
          if ((member.role == TeamRole.owner) == isOwner) member,
    ];
  }

  Future<void> setRole(String teamId, String memberId, TeamRole role) =>
      ask('update-team-member-role', {
        'teamId': teamId,
        'memberId': memberId,
        'role': role.name,
      });

  Future<void> removeMember(String teamId, String memberId) =>
      ask('delete-team-member', {'teamId': teamId, 'memberId': memberId});

  // --- Invitations ----------------------------------------------------------

  Future<List<TeamInvitation>> invitationsOf(String teamId) async => [
    for (final json in asJsonList(
      await ask('get-team-invitations', {'teamId': teamId}),
    ))
      TeamInvitation.fromJson(json),
  ];

  /// Invites people, the server sends emails for that. Whoever is invited
  /// already gets a new one.
  Future<void> invite(String teamId, Map<String, TeamRole> people) =>
      ask('create-team-invitations', {
        'teamId': teamId,
        'invitations': [
          for (final MapEntry(key: email, value: role) in people.entries)
            {'email': email, 'role': role.name},
        ],
      });

  Future<void> setInvitationRole(
    String teamId,
    String email,
    TeamRole role,
  ) => ask('update-team-invitation-role', {
    'teamId': teamId,
    'email': email,
    'role': role.name,
  });

  Future<void> withdrawInvitation(String teamId, String email) =>
      ask('delete-team-invitation', {'teamId': teamId, 'email': email});

  /// Address at which [email] accepts the invitation in the browser.
  Future<String> invitationLink(String teamId, String email) async {
    final json = asJson(
      await ask('get-team-invitation-token', {
        'teamId': teamId,
        'email': email,
      }),
    );
    return '$server#/auth/verify-token?token='
        '${Uri.encodeQueryComponent('${json?['token'] ?? ''}')}';
  }
}

/// Email addresses from a text, separated by commas, semicolons or white space.
/// `rest` is what is none.
({Set<String> emails, List<String> rest}) parseEmails(String text) {
  final emails = <String>{};
  final rest = <String>[];
  for (final word in text.split(RegExp(r'[,;\s]+'))) {
    if (word.isEmpty) continue;
    if (RegExp(r'^[^@\s]+@[^@\s]+\.[^@\s.]{2,}$').hasMatch(word)) {
      emails.add(word.toLowerCase());
    } else {
      rest.add(word);
    }
  }
  return (emails: emails, rest: rest);
}
