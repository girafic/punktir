import 'dart:typed_data';

import '../format/json_utils.dart';
import '../l10n/l10n.dart';
import 'penpot_client.dart';

/// What Penpot notifies about.
enum NotifyAbout {
  all('All comments, mentions and replies'),
  partial('Only mentions and replies'),
  none('None');

  const NotifyAbout(this._label);

  final String _label;
  String get label => tr(_label);

  static NotifyAbout of(Object? name, NotifyAbout fallback) =>
      values.where((value) => value.name == name).firstOrNull ?? fallback;
}

/// Settings for notifications in the dashboard and by email.
typedef AccountNotifications = ({
  NotifyAbout comments,
  NotifyAbout mailedComments,
  bool mailsInvitations,
});

/// The account that is logged in.
class AccountProfile {
  const AccountProfile({
    required this.id,
    required this.name,
    required this.email,
    required this.notifications,
    this.photoId,
  });

  factory AccountProfile.fromJson(Json json) {
    final notifications = asJson(asJson(json['props'])?['notifications']);
    return AccountProfile(
      id: '${json['id'] ?? ''}',
      name: '${json['fullname'] ?? ''}',
      email: '${json['email'] ?? ''}',
      photoId: json['photoId'] as String?,
      // What is missing is like this in Penpot too.
      notifications: (
        comments: NotifyAbout.of(
          notifications?['dashboardComments'],
          NotifyAbout.all,
        ),
        mailedComments: NotifyAbout.of(
          notifications?['emailComments'],
          NotifyAbout.partial,
        ),
        mailsInvitations: notifications?['emailInvites'] != 'none',
      ),
    );
  }

  final String id;
  final String name;
  final String email;
  final String? photoId;
  final AccountNotifications notifications;
}

/// Access token as the list shows it. The server only names the token itself
/// when it is created.
class AccessKey {
  const AccessKey({required this.id, required this.name, this.expires});

  factory AccessKey.fromJson(Json json) => AccessKey(
    id: '${json['id']}',
    name: '${json['name'] ?? ''}',
    expires: DateTime.tryParse('${json['expiresAt']}')?.toLocal(),
  );

  final String id;
  final String name;

  /// `null` means never.
  final DateTime? expires;

  bool get isExpired => expires?.isBefore(DateTime.now()) ?? false;
}

/// Commands for the own account.
extension AccountCommands on PenpotClient {
  Future<AccountProfile> profile() async =>
      AccountProfile.fromJson(asJson(await ask('get-profile')) ?? const {});

  Future<void> renameAccount(String name) =>
      ask('update-profile', {'fullname': name});

  /// [type] is `image/png` or `image/jpeg`.
  Future<void> setAccountPhoto(Uint8List bytes, String type) => submit(
    'update-profile-photo',
    const {},
    part: 'file',
    fileName: type.replaceFirst('image/', 'profile.'),
    type: type,
    bytes: bytes,
  );

  Future<void> deleteAccountPhoto() => ask('delete-profile-photo');

  /// Deletes the account with everything that only belongs to it.
  Future<void> deleteAccount() => ask('delete-profile');

  /// Whether the address is valid already. Otherwise it has to be confirmed
  /// through an email.
  Future<bool> changeEmail(String email) async =>
      asJson(await ask('request-email-change', {'email': email}))?['changed'] ==
      true;

  /// The server logs out all other sessions.
  Future<void> changePassword({
    required String old,
    required String password,
  }) => ask('update-profile-password', {
    'oldPassword': old,
    'password': password,
  });

  Future<void> setNotifications(AccountNotifications value) =>
      ask('update-profile-notifications', {
        'dashboardComments': value.comments.name,
        'emailComments': value.mailedComments.name,
        'emailInvites': value.mailsInvitations ? 'all' : 'none',
      });

  // --- Access tokens --------------------------------------------------------

  /// Without the keys for Penpot's own MCP server.
  Future<List<AccessKey>> accessKeys() async => [
    for (final json in asJsonList(await ask('get-access-tokens')))
      if (json['type'] != 'mcp') AccessKey.fromJson(json),
  ];

  /// Returns the token. [days] `null` means that it never expires.
  Future<String> createAccessKey(String name, {int? days}) async {
    final json = asJson(
      await ask('create-access-token', {
        'name': name,
        if (days != null) 'expiration': '${days * 24}h',
      }),
    );
    return '${json?['token'] ?? ''}';
  }

  Future<void> deleteAccessKey(String id) =>
      ask('delete-access-token', {'id': id});
}
