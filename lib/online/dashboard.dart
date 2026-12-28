import '../format/json_utils.dart';
import '../l10n/l10n.dart';
import 'penpot_client.dart';
import 'teams.dart';

DateTime? _date(Object? value) => DateTime.tryParse('$value')?.toLocal();

/// Team that the account is a member of.
class DashTeam {
  const DashTeam({
    required this.id,
    required this.name,
    required this.isDefault,
    required this.canEdit,
    this.isAdmin = false,
    this.isOwner = false,
    this.photoId,
  });

  factory DashTeam.fromJson(Json json) {
    final permissions = asJson(json['permissions']);
    return DashTeam(
      id: '${json['id']}',
      name: '${json['name'] ?? ''}',
      isDefault: json['isDefault'] == true,
      canEdit:
          permissions == null ||
          permissions['canEdit'] == true ||
          permissions['isAdmin'] == true ||
          permissions['isOwner'] == true,
      isAdmin:
          permissions?['isAdmin'] == true || permissions?['isOwner'] == true,
      isOwner: permissions?['isOwner'] == true,
      photoId: json['photoId'] as String?,
    );
  }

  final String id;
  final String name;

  /// The own one that every account has.
  final bool isDefault;
  final bool canEdit;

  /// May manage members and invitations.
  final bool isAdmin;
  final bool isOwner;
  final String? photoId;

  String get title => isDefault ? tr('Personal Projects') : name;

  /// The same team with a different role of the account.
  DashTeam withRole(TeamRole role) => DashTeam(
    id: id,
    name: name,
    isDefault: isDefault,
    canEdit: role != TeamRole.viewer,
    isAdmin: role == TeamRole.admin || role == TeamRole.owner,
    isOwner: role == TeamRole.owner,
    photoId: photoId,
  );
}

class DashProject {
  const DashProject({
    required this.id,
    required this.teamId,
    required this.name,
    required this.isDefault,
    required this.isPinned,
    required this.count,
    required this.modified,
    this.deletedFrom,
    this.team = '',
  });

  factory DashProject.fromJson(Json json) => DashProject(
    id: '${json['id']}',
    teamId: '${json['teamId'] ?? ''}',
    name: '${json['name'] ?? ''}',
    isDefault: json['isDefault'] == true,
    isPinned: json['isPinned'] == true,
    count: doubleOr(json['count'], 0).toInt(),
    modified: _date(json['modifiedAt']),
    deletedFrom: _date(json['deletedAt']),
    team: json['isDefaultTeam'] == true
        ? tr('Personal Projects')
        : '${json['teamName'] ?? ''}',
  );

  final String id;
  final String teamId;
  final String name;

  /// The drafts of the team.
  final bool isDefault;
  final bool isPinned;

  /// This many files are in it.
  final int count;
  final DateTime? modified;

  /// When a deleted project and its files are gone for good.
  final DateTime? deletedFrom;
  bool get isDeleted => deletedFrom != null;

  /// Name of the team where several occur.
  final String team;

  String get title => isDefault ? tr('Drafts') : name;

  RemoteProject get remote =>
      RemoteProject(id: id, name: title, team: team, teamId: teamId);

  DashProject copyWith({String? name, bool? isPinned, int? count}) =>
      DashProject(
        id: id,
        teamId: teamId,
        name: name ?? this.name,
        isDefault: isDefault,
        isPinned: isPinned ?? this.isPinned,
        count: count ?? this.count,
        modified: modified,
        deletedFrom: deletedFrom,
        team: team,
      );
}

/// What a shared library contains.
typedef LibrarySummary = ({
  int components,
  int colors,
  int typographies,

  /// Some of what is in it.
  List<({String id, String name})> componentSamples,
  List<({String name, String color, double opacity})> colorSamples,
  List<String> typographyNames,
});

class DashFile {
  const DashFile({
    required this.id,
    required this.name,
    required this.projectId,
    required this.teamId,
    required this.modified,
    required this.revision,
    required this.isShared,
    this.thumbnailId,
    this.deletedFrom,
    this.summary,
  });

  /// [teamId] is not in every answer.
  factory DashFile.fromJson(Json json, {required String teamId}) => DashFile(
    id: '${json['id']}',
    name: '${json['name'] ?? tr('Untitled')}',
    projectId: '${json['projectId'] ?? ''}',
    teamId: '${json['teamId'] ?? teamId}',
    modified: _date(json['modifiedAt']),
    revision: (
      revn: doubleOr(json['revn'], 0).toInt(),
      vern: doubleOr(json['vern'], 0).toInt(),
    ),
    isShared: json['isShared'] == true,
    thumbnailId: (json['thumbnailId'] ?? json['mediaId']) as String?,
    deletedFrom: _date(json['willBeDeletedAt']),
    summary: _summary(asJson(json['librarySummary'])),
  );

  /// A file that is open without the dashboard knowing it.
  factory DashFile.of(RemoteFile file) => DashFile(
    id: file.id,
    name: file.name,
    projectId: file.projectId,
    teamId: file.teamId,
    modified: file.modified,
    revision: file.revision,
    isShared: false,
  );

  final String id;
  final String name;
  final String projectId;
  final String teamId;
  final DateTime? modified;
  final FileRevision revision;
  final bool isShared;

  /// Picture of the current state. After every change it is missing until
  /// someone stores a new one.
  final String? thumbnailId;

  /// When a deleted file is gone for good.
  final DateTime? deletedFrom;
  final LibrarySummary? summary;

  RemoteFile get remote => RemoteFile(
    id: id,
    name: name,
    projectId: projectId,
    teamId: teamId,
    modified: modified,
    revision: revision,
  );

  DashFile copyWith({
    String? name,
    bool? isShared,
    DateTime? deletedFrom,
  }) => DashFile(
    id: id,
    name: name ?? this.name,
    projectId: projectId,
    teamId: teamId,
    modified: modified,
    revision: revision,
    isShared: isShared ?? this.isShared,
    thumbnailId: thumbnailId,
    deletedFrom: deletedFrom ?? this.deletedFrom,
    summary: summary,
  );

  static LibrarySummary? _summary(Json? json) {
    if (json == null) return null;
    int count(String key) => doubleOr(asJson(json[key])?['count'], 0).toInt();
    List<Json> samples(String key) => asJsonList(asJson(json[key])?['sample']);
    List<String> names(String key) => [
      for (final item in samples(key)) '${item['name'] ?? ''}',
    ];
    return (
      components: count('components'),
      colors: count('colors'),
      typographies: count('typographies'),
      componentSamples: [
        for (final item in samples('components'))
          (id: '${item['id'] ?? ''}', name: '${item['name'] ?? ''}'),
      ],
      colorSamples: [
        for (final item in samples('colors'))
          (
            name: '${item['name'] ?? ''}',
            color: '${item['color'] ?? '#000000'}',
            opacity: doubleOr(item['opacity'], 1),
          ),
      ],
      typographyNames: names('typographies'),
    );
  }
}

/// Looks for a name that does not exist in [used] yet: “New File 1”, “New File
/// 2”. Like `generate-unique-name` in Penpot.
String freshName(String base, Iterable<String> used) {
  final taken = used.toSet();
  for (var i = 1; ; i++) {
    final name = '$base $i';
    if (!taken.contains(name)) return name;
  }
}

/// The same for a duplicate: “Start (copy)”, “Start (copy) 2”.
String copyName(String name, Iterable<String> used) {
  final taken = used.toSet();
  for (var i = 1; ; i++) {
    final copy = i == 1
        ? tr('{0} (copy)', [name])
        : tr('{0} (copy) {1}', [name, i]);
    if (!taken.contains(copy)) return copy;
  }
}

/// Commands for teams, projects and files.
extension DashboardCommands on PenpotClient {
  Future<List<DashTeam>> teams() async => [
    for (final json in asJsonList(await ask('get-teams')))
      DashTeam.fromJson(json),
  ];

  /// Projects of a team, including deleted ones that can still be restored.
  Future<List<DashProject>> projectsOf(String teamId) async => [
    for (final json in asJsonList(
      await ask('get-projects', {'teamId': teamId}),
    ))
      DashProject.fromJson(json),
  ];

  /// Projects of all teams in which the account may write.
  Future<List<DashProject>> allProjects() async => [
    for (final json in asJsonList(await ask('get-all-projects')))
      DashProject.fromJson(json),
  ];

  Future<List<DashFile>> _dash(
    String command,
    Json params,
    String teamId,
  ) async => [
    for (final json in asJsonList(await ask(command, params)))
      DashFile.fromJson(json, teamId: teamId),
  ];

  /// The ten latest files from every project.
  Future<List<DashFile>> recentFiles(String teamId) =>
      _dash('get-team-recent-files', {'teamId': teamId}, teamId);

  Future<List<DashFile>> filesOf(String projectId, {required String teamId}) =>
      _dash('get-project-files', {'projectId': projectId}, teamId);

  Future<List<DashFile>> librariesIn(String teamId) =>
      _dash('get-team-shared-files', {'teamId': teamId}, teamId);

  Future<List<DashFile>> deletedFiles(String teamId) =>
      _dash('get-team-deleted-files', {'teamId': teamId}, teamId);

  Future<List<DashFile>> searchFiles(String teamId, String term) => _dash(
    'search-files',
    {'teamId': teamId, 'searchTerm': term},
    teamId,
  );

  // --- Projects -------------------------------------------------------------

  Future<DashProject> createProject(String teamId, String name) async =>
      DashProject.fromJson(
        asJson(await ask('create-project', {'teamId': teamId, 'name': name})) ??
            const {},
      );

  Future<void> renameProject(String id, String name) =>
      ask('rename-project', {'id': id, 'name': name});

  Future<DashProject> duplicateProject(String id, String name) async =>
      DashProject.fromJson(
        asJson(
              await ask('duplicate-project', {'projectId': id, 'name': name}),
            ) ??
            const {},
      );

  Future<void> moveProject(String id, String teamId) =>
      ask('move-project', {'projectId': id, 'teamId': teamId});

  Future<void> pinProject(DashProject project, {required bool isPinned}) =>
      ask('update-project-pin', {
        'id': project.id,
        'teamId': project.teamId,
        'isPinned': isPinned,
      });

  Future<void> deleteProject(String id) => ask('delete-project', {'id': id});

  // --- Files ----------------------------------------------------------------

  /// Creates an empty file.
  Future<DashFile> createFile(DashProject project, String name) async =>
      DashFile.fromJson(
        asJson(
              await ask('create-file', {
                'projectId': project.id,
                'name': name,
              }),
            ) ??
            const {},
        teamId: project.teamId,
      );

  Future<void> duplicateFile(String id, String name) =>
      ask('duplicate-file', {'fileId': id, 'name': name});

  Future<void> moveFiles(Set<String> ids, String projectId) =>
      ask('move-files', {
        'ids': [...ids],
        'projectId': projectId,
      });

  Future<void> deleteFile(String id) => ask('delete-file', {'id': id});

  Future<void> restoreFiles(String teamId, Set<String> ids) => streamed(
    'restore-deleted-team-files',
    {
      'teamId': teamId,
      'ids': [...ids],
    },
  );

  Future<void> purgeFiles(String teamId, Set<String> ids) => streamed(
    'permanently-delete-team-files',
    {
      'teamId': teamId,
      'ids': [...ids],
    },
  );
}
