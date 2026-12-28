import '../format/json_utils.dart';
import '../l10n/l10n.dart';
import 'penpot_client.dart';

/// Address that Penpot tells when something happens in the team.
class Webhook {
  const Webhook({
    required this.id,
    required this.address,
    required this.type,
    required this.isActive,
    this.errorCode = '',
    this.creatorId = '',
  });

  factory Webhook.fromJson(Json json) => Webhook(
    id: '${json['id'] ?? ''}',
    address: '${json['uri'] ?? ''}',
    type: '${json['mtype'] ?? types.first}',
    isActive: json['isActive'] == true,
    errorCode: '${json['errorCode'] ?? ''}',
    creatorId: '${json['profileId'] ?? ''}',
  );

  static const List<String> types = [
    'application/json',
    'application/transit+json',
  ];

  final String id;
  final String address;
  final String type;
  final bool isActive;

  /// Why the last delivery failed, empty if it went well.
  final String errorCode;
  final String creatorId;

  bool get isFine => errorCode.isEmpty;

  String get lastDelivery => isFine
      ? tr('Last delivery was successful.')
      : '${tr('Last delivery was not successful.')} ${reasonOf(errorCode)}';

  /// What the server means by [code], `translate-error-hint` in Penpot.
  static String reasonOf(String code) => switch (code) {
    'invalid-uri' => tr('URL does not pass validation.'),
    'ssl-validation' ||
    'ssl-validation-error' => tr('Error on SSL validation.'),
    'timeout' => tr('Timeout'),
    'connection-error' => tr('Connection error, URL not reachable'),
    _ when code.startsWith('unexpected-status') => tr(
      'Unexpected status {0}',
      [code.split(':').last.trim()],
    ),
    _ when code.startsWith('blocked-request') => tr(
      'Connection error, URL not reachable',
    ),
    _ => tr('Unexpected error on validating'),
  };
}

extension WebhookCommands on PenpotClient {
  Future<List<Webhook>> webhooksOf(String teamId) async => [
    for (final json in asJsonList(
      await ask('get-webhooks', {'teamId': teamId}),
    ))
      Webhook.fromJson(json),
  ];

  /// Without [id], it is a new one. The server calls the address once to check
  /// it.
  Future<void> saveWebhook(
    String teamId, {
    String? id,
    required String address,
    required String type,
    required bool isActive,
  }) => ask(id == null ? 'create-webhook' : 'update-webhook', {
    'id': ?id,
    if (id == null) 'teamId': teamId,
    'uri': address,
    'mtype': type,
    'isActive': isActive,
  });

  Future<void> deleteWebhook(String id) => ask('delete-webhook', {'id': id});
}
