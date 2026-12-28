import 'dart:convert';

import 'package:flutter/foundation.dart';

import '../format/json_utils.dart';
import '../format/transit.dart';
import '../l10n/l10n.dart';
import '../model/document.dart';
import '../model/shape.dart';
import 'penpot_client.dart';

/// An earlier state of a file on the server that one can go back to.
class FileVersion {
  const FileVersion({
    required this.id,
    required this.label,
    required this.created,
    required this.isPinned,
    this.authorId,
    this.lockedBy,
  });

  factory FileVersion.fromJson(Json json) => FileVersion(
    id: '${json['id']}',
    label: json['label'] as String? ?? '',
    created:
        DateTime.tryParse('${json['createdAt']}')?.toLocal() ?? DateTime(0),
    isPinned: json['createdBy'] == 'user',
    authorId: json['profileId'] as String?,
    lockedBy: json['lockedBy'] as String?,
  );

  final String id;
  final String label;
  final DateTime created;

  /// Someone has created or pinned it. What the server saves by itself
  /// disappears there after a while.
  final bool isPinned;
  final String? authorId;

  /// Who has locked it against deletion.
  final String? lockedBy;

  bool get isLocked => lockedBy != null;

  /// State that the server kept before repairing the file.
  bool get isRepair => label.startsWith('internal/repair/');

  /// How the list calls it.
  String get title => isPinned
      ? (label.isEmpty ? tr('Unnamed version') : label)
      : titleOf(created, isRepair: isRepair);

  static String titleOf(DateTime day, {required bool isRepair}) => isRepair
      ? tr('Before automatic repair, {0}', [dayOf(day)])
      : tr('Autosaved {0}', [dayOf(day)]);

  /// For example “December 25, 2026”. This is the name of a new version until
  /// someone gives it one.
  static String dayOf(DateTime time) => L10n.day(time);

  static String timeOf(DateTime time) =>
      '${dayOf(time)}, ${'${time.hour}'.padLeft(2, '0')}:'
      '${'${time.minute}'.padLeft(2, '0')}';
}

/// Entry of the list: a pinned version or all that the server saved by itself
/// on one day.
class VersionEntry {
  const VersionEntry._(this.versions, this.time, {required this.isGroup});

  /// The latest first.
  final List<FileVersion> versions;
  final DateTime time;
  final bool isGroup;

  /// The latest on top, like `group-snapshots` in Penpot. What was created
  /// before repairs stands on its own.
  static List<VersionEntry> of(Iterable<FileVersion> versions) {
    final days = <(DateTime day, bool isRepair), List<FileVersion>>{};
    final entries = <VersionEntry>[];
    final sorted = [...versions]
      ..sort((a, b) => b.created.compareTo(a.created));
    for (final version in sorted) {
      if (version.isPinned) {
        entries.add(VersionEntry._([version], version.created, isGroup: false));
        continue;
      }
      final time = version.created;
      final day = DateTime(time.year, time.month, time.day);
      days.putIfAbsent((day, version.isRepair), () => []).add(version);
    }
    for (final MapEntry(:key, :value) in days.entries) {
      entries.add(VersionEntry._(value, key.$1, isGroup: true));
    }
    int rank(VersionEntry entry) => entry.versions.first.isRepair ? 0 : 1;
    return entries..sort((a, b) {
      final byTime = b.time.compareTo(a.time);
      return byTime == 0 ? rank(a).compareTo(rank(b)) : byTime;
    });
  }
}

/// Commands for versions.
extension VersionCommands on PenpotClient {
  Future<List<FileVersion>> versions(String fileId) async => [
    for (final json in asJsonList(
      await ask('get-file-snapshots', {'fileId': fileId}),
    ))
      FileVersion.fromJson(json),
  ];

  /// Gives a version a name. An automatically saved one is pinned by this.
  Future<void> renameVersion(String fileId, String id, String label) =>
      ask('update-file-snapshot', {'fileId': fileId, 'id': id, 'label': label});

  Future<void> deleteVersion(String fileId, String id) =>
      ask('delete-file-snapshot', {'fileId': fileId, 'id': id});

  /// Locks a version so that others cannot delete it.
  Future<void> lockVersion(
    String fileId,
    String id, {
    required bool isLocked,
  }) => ask(isLocked ? 'lock-file-snapshot' : 'unlock-file-snapshot', {
    'fileId': fileId,
    'id': id,
  });

  Future<void> restoreVersion(String fileId, String id) =>
      ask('restore-file-snapshot', {'fileId': fileId, 'id': id});

  /// The version [id] for viewing. There is no export of it, so the document is
  /// made of [current], the current state of the file [fileId], and of what the
  /// server says about the old one.
  Future<PenpotDocument> version(
    String id, {
    required String fileId,
    required PenpotDocument current,
  }) async {
    final content = await compute(_read, (
      await versionInTransit(fileId, id),
      fileId,
    ));
    final own = RegExp(
      '^files/$fileId/(?:pages|components|colors|typographies|thumbnails)/',
    );
    final images = await imagesFor({
      for (final id in content.images)
        if (!current.mediaToObject.containsKey(id)) id,
    });
    return PenpotDocument(
      name: current.name,
      pages: [
        ...content.pages,
        for (final page in current.pages)
          if (page.fileId != fileId) page,
      ],
      entries: {
        for (final MapEntry(:key, :value) in current.entries.entries)
          if (!own.hasMatch(key)) key: value,
        ...content.entries,
        for (final MapEntry(:key, :value) in images.entries)
          imagePath(key): value,
      },
      mediaToObject: {
        ...current.mediaToObject,
        for (final id in images.keys) id: imagePath(id),
      },
    );
  }

  /// Images from files. If one is missing on the server, its place stays empty.
  Future<Map<String, Uint8List>> imagesFor(Set<String> ids) async {
    final result = <String, Uint8List>{};
    const atOnce = 6;
    for (var i = 0; i < ids.length; i += atOnce) {
      await Future.wait([
        for (final id in ids.skip(i).take(atOnce))
          image(
            id,
          ).then<void>((bytes) => result[id] = bytes, onError: (Object _) {}),
      ]);
    }
    return result;
  }
}

/// Where an image loaded from the server is in the document.
String imagePath(String imageId) => 'objects/$imageId.png';

/// What can be different in a version than today, and which images it needs.
typedef VersionContent = ({
  List<PenpotPage> pages,
  Map<String, Uint8List> entries,
  Set<String> images,
});

VersionContent _read((String text, String fileId) source) =>
    readVersion(source.$1, source.$2);

/// Reads what the server answers to `get-file-snapshot`.
@visibleForTesting
VersionContent readVersion(String text, String fileId) {
  final data = asJson(fromFileTransit(asJson(jsonDecode(text))?['~:data']));
  final index = asJson(data?['pagesIndex']);
  if (data == null || index == null) {
    throw PenpotServerException(
      tr('The server does not provide the content of this version.'),
    );
  }
  final pages = <PenpotPage>[];
  for (final (at, id) in asStringList(data['pages']).indexed) {
    final page = asJson(index[id]);
    final objects = asJson(page?['objects']);
    if (page == null || objects == null) {
      throw PenpotServerException(
        tr('The server does not provide a page of this version.'),
      );
    }
    pages.add(
      PenpotPage(
        fileId: fileId,
        meta: {...page, 'id': id, 'index': at}..remove('objects'),
        objects: {
          for (final MapEntry(:key, :value) in objects.entries)
            key: Shape(asJson(value)!),
        },
      ),
    );
  }
  final images = {
    for (final page in pages)
      for (final shape in page.objects.values) ...imagesIn(shape.json),
  };
  return (
    pages: pages,
    entries: {
      for (final folder in const ['components', 'colors', 'typographies'])
        for (final MapEntry(:key, :value)
            in (asJson(data[folder]) ?? const <String, dynamic>{}).entries)
          'files/$fileId/$folder/$key.json': utf8.encode(jsonEncode(value)),
    },
    images: images,
  );
}

/// Identifiers of the images that occur in [json].
Set<String> imagesIn(Object? json) {
  final images = <String>{};
  void visit(Object? value) {
    if (value is List) return value.forEach(visit);
    if (value is! Map) return;
    for (final MapEntry(:key, :value) in value.entries) {
      if (const {'fillImage', 'strokeImage', 'metadata'}.contains(key)) {
        if (asJson(value)?['id'] case final String id) images.add(id);
      }
      visit(value);
    }
  }

  visit(json);
  return images;
}

/// Content of a file from an answer of the server, the way it would be in the
/// file format.
Object? fromFileTransit(Object? raw) => transitValue(
  raw,
  onTagged: (tag, value) => switch (value) {
    // Every shape is Transit once more on its own, in the short notation.
    final Map<dynamic, dynamic> objects
        when tag.startsWith('penpot/objects-map') =>
      {
        for (final MapEntry(:key, :value) in objects.entries)
          '$key': value is String
              ? fromFileTransit(expandTransit(value))
              : value,
      },
    final Uint8List bytes => pathFromBytes(bytes),
    _ => value,
  },
);
