import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart';

import '../format/json_utils.dart';
import '../online/dashboard.dart';
import 'tabs.dart';

/// A tab on its way to another window. Windows do not share any memory, so it
/// goes through a folder that the new window deletes again.
@immutable
class TabPack {
  const TabPack({
    this.title,
    this.path,
    this.origin,
    this.bytes,
    this.isEdited = false,
    this.pageId,
    this.boardId,
    this.isViewer = false,
    this.file,
    this.teamId,
    this.projectId,
    this.account,
    this.isPlace = false,
  });

  /// Name of the file, `null` for the dashboard.
  final String? title;

  /// Where it is on this device.
  final String? path;
  final String? origin;

  /// Content of the file. `null` if the new window gets it from the server.
  final Uint8List? bytes;
  final bool isEdited;
  final String? pageId;

  /// For the viewer.
  final String? boardId;
  final bool isViewer;

  /// The file on the server.
  final DashFile? file;

  /// For the dashboard.
  final String? teamId;
  final String? projectId;

  /// Identifier of the account that the tab works with.
  final String? account;

  /// Only says where the tab was, for a restart after an update. Everything is
  /// saved.
  final bool isPlace;

  /// See [TabStart.place].
  String? get place => isViewer
      ? null
      : file != null
      ? ServerFileStart.placeOf(file!.id, account)
      : path != null
      ? DeviceFileStart.placeOf(path!)
      : null;

  static const String _about = 'tab.json';
  static const String _content = 'document.penpot';

  /// Writes everything to a new folder and returns its path.
  Future<String> write() async {
    final folder = await Directory.systemTemp.createTemp('punktir-tab-');
    await writeTo(folder);
    return folder.path;
  }

  /// The same to a certain [folder].
  Future<void> writeTo(Directory folder) async {
    await folder.create(recursive: true);
    if (bytes case final bytes?) {
      await File('${folder.path}/$_content').writeAsBytes(bytes, flush: true);
    }
    await File('${folder.path}/$_about').writeAsString(
      jsonEncode({
        'title': ?title,
        'path': ?path,
        'origin': ?origin,
        'isEdited': isEdited,
        'pageId': ?pageId,
        'boardId': ?boardId,
        'isViewer': isViewer,
        'teamId': ?teamId,
        'projectId': ?projectId,
        'account': ?account,
        if (isPlace) 'isPlace': true,
        if (file case final file?)
          'file': {
            'id': file.id,
            'name': file.name,
            'projectId': file.projectId,
            'teamId': file.teamId,
            'revn': file.revision.revn,
            'vern': file.revision.vern,
            'isShared': file.isShared,
          },
      }),
      flush: true,
    );
  }

  /// Takes the tab out of the folder at [path]. `null` if it is not one.
  static Future<TabPack?> take(String path) async {
    final folder = Directory(path);
    try {
      return await read(folder);
    } finally {
      try {
        await folder.delete(recursive: true);
      } on FileSystemException {
        // The system cleans up there anyway.
      }
    }
  }

  /// The same, but the folder stays.
  static Future<TabPack?> read(Directory folder) async {
    try {
      final json = asJson(
        jsonDecode(await File('${folder.path}/$_about').readAsString()),
      );
      if (json == null) return null;
      final content = File('${folder.path}/$_content');
      String? text(String key) => json[key] as String?;
      final file = asJson(json['file']);
      return TabPack(
        title: text('title'),
        path: text('path'),
        origin: text('origin'),
        bytes: content.existsSync() ? await content.readAsBytes() : null,
        isEdited: json['isEdited'] == true,
        pageId: text('pageId'),
        boardId: text('boardId'),
        isViewer: json['isViewer'] == true,
        file: file == null ? null : DashFile.fromJson(file, teamId: ''),
        teamId: text('teamId'),
        projectId: text('projectId'),
        account: text('account'),
        isPlace: json['isPlace'] == true,
      );
    } on Object catch (error) {
      debugPrint('Tab: $error');
      return null;
    }
  }
}

/// What the app was started with: files, and the tab that another window has
/// given away.
({List<String> files, String? tab}) readArguments(List<String> arguments) {
  String? tab;
  final files = <String>[];
  for (final argument in arguments) {
    if (argument.startsWith(tabOption)) {
      tab = argument.substring(tabOption.length);
    } else {
      files.add(argument);
    }
  }
  return (files: files, tab: tab);
}

const String tabOption = '--tab=';
