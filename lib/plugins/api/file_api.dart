import 'dart:async';
import 'dart:typed_data';

import '../../format/document_edit.dart';
import '../../format/json_utils.dart';
import '../../format/penpot_package.dart';
import '../../online/versions.dart';
import 'page_api.dart';
import 'plugin_api.dart';
import 'wire.dart';

/// The open file, its versions and images in it, after `file.cljs`.
class FileApi extends ApiPart {
  FileApi(super.api);

  PluginRef get current => refTo(api.openPage.fileId);

  static PluginRef refTo(String fileId) =>
      PluginRef('file', {'i': fileId, 'f': fileId});

  // --- Reading ------------------------------------------------------------

  @override
  Object? read(PluginRef ref, String name) {
    switch (ref.kind) {
      case 'image':
        return ref.data[name];
      case 'fileVersion':
        return _readVersion(ref, name);
    }
    final document = api.document;
    final json = document.jsonOf('files/${ref.file}.json');
    return switch (name) {
      'id' => ref.file,
      'name' => document.fileName(ref.file),
      'revn' =>
        api.host.remote?.file.revision.revn ??
            doubleOr(json?['revn'], 0).toInt(),
      'features' => asStringList(json?['features'])..sort(),
      'pages' => [
        for (final page in document.pages)
          if (page.fileId == ref.file) PageApi.refTo(page),
      ],
      _ => ApiPart.unknown(ref, name),
    };
  }

  // --- Plugin data --------------------------------------------------------

  /// Values that plugins store on a file. They are in an entry of their own in
  /// the package.
  Object? data(
    String fileId,
    String name,
    List<Object?> arguments, {
    String permission = 'content:write',
  }) {
    final path = 'files/$fileId/plugin-data.json';
    return api.pluginData(
      name,
      arguments,
      source: {'pluginData': api.document.jsonOf(path)},
      check: (code) {
        api.needWrite(code, permission: permission);
        if (fileId != api.openPage.fileId) {
          throw NotValid(code, 'Cannot write to a connected library');
        }
      },
      store: (data) => api.change(
        () => editor.replaceDocument(
          api.label,
          (document) => withJsonEntry(document, path, data),
        ),
      ),
    );
  }

  // --- Methods ------------------------------------------------------------

  @override
  void write(PluginRef ref, String name, Object? value) {
    if (ref.kind != 'fileVersion' || name != 'label') {
      return super.write(ref, name, value);
    }
    if (value is! String || value.isEmpty) throw NotValid(name, value);
    api.needWrite(name);
    final version = _versions[ref.id]!;
    _versions[ref.id] = _renamed(version, value);
    final remote = api.host.remote;
    if (remote == null) return;
    unawaited(
      remote.client
          .renameVersion(remote.file.id, ref.id, value)
          .then<void>((_) {}, onError: (Object e) => api.self.report('$e')),
    );
  }

  @override
  Object? call(PluginRef ref, String name, List<Object?> arguments) {
    Object? arg(int index) => arguments.elementAtOrNull(index);
    if (PluginApi.isDataCall(name)) return data(ref.file, name, arguments);
    switch (ref.kind) {
      case 'image':
        return _imageData(ref);
      case 'fileVersion':
        return _callVersion(ref, name);
    }
    switch (name) {
      // Only Penpot itself can check this, nothing invalid is created here.
      case 'validate':
        return const <Object>[];
      case 'export':
        return _export(arg(0), arg(1));
      case 'findVersions':
        return _findVersions(ref, asJson(arg(0)));
      case 'saveVersion':
        return _saveVersion(ref, arg(0));
      default:
        ApiPart.unknown(ref, name);
    }
  }

  Future<Object?> _export(Object? format, Object? type) async {
    if (format != null && format != 'penpot' && format != 'zip') {
      throw NotValid('format', 'Invalid format: $format');
    }
    return PenpotPackage.write(api.document);
  }

  Future<Object?> _imageData(PluginRef ref) async {
    final document = api.document;
    final bytes = document.entries[document.mediaToObject[ref.id] ?? ''];
    if (bytes == null) throw const PluginError('The image was not found');
    return bytes;
  }

  // --- Versions -----------------------------------------------------------

  final Map<String, FileVersion> _versions = {};

  static const PluginError _offline = PluginError(
    '[PENPOT PLUGIN] The file is not stored on a Penpot server',
  );

  PluginRef _versionRef(FileVersion version) {
    _versions[version.id] = version;
    return PluginRef('fileVersion', {'i': version.id});
  }

  static FileVersion _renamed(FileVersion version, String label) => FileVersion(
    id: version.id,
    label: label,
    created: version.created,
    isPinned: true,
    authorId: version.authorId,
    lockedBy: version.lockedBy,
  );

  Object? _readVersion(PluginRef ref, String name) {
    final version = _versions[ref.id]!;
    return switch (name) {
      'label' => version.label,
      'createdBy' =>
        api.may('user:read') ? api.host.person(version.authorId) : null,
      'createdAt' => version.created,
      'isAutosave' => !version.isPinned,
      _ => ApiPart.unknown(ref, name),
    };
  }

  Future<Object?> _findVersions(PluginRef ref, Json? criteria) async {
    if (!api.may('content:read')) {
      throw const NotValid(
        'findVersions',
        "Plugin doesn't have 'content:read' permission",
      );
    }
    final user = asJson(criteria?['createdBy']);
    final remote = api.host.remote ?? (throw _offline);
    final versions = await remote.client.versions(remote.file.id);
    return [
      for (final version in versions)
        if (user == null || version.authorId == user['id'])
          _versionRef(version),
    ];
  }

  Future<Object?> _saveVersion(PluginRef ref, Object? label) async {
    const code = 'saveVersion';
    api.needWrite(code);
    if (label is! String || label.trim().isEmpty) throw NotValid(code, label);
    final remote = api.host.remote ?? (throw _offline);
    await api.host.save();
    final id = await remote.client.createVersion(remote.file.id, label);
    final versions = await remote.client.versions(remote.file.id);
    return _versionRef(
      versions.firstWhere((v) => v.id == id, orElse: () => versions.first),
    );
  }

  Future<Object?> _callVersion(PluginRef ref, String name) async {
    api.needWrite(name);
    final remote = api.host.remote ?? (throw _offline);
    final version = _versions[ref.id]!;
    switch (name) {
      case 'restore':
        await api.host.restore(version);
      case 'remove':
        await remote.client.deleteVersion(remote.file.id, ref.id);
      case 'pin':
        if (version.isPinned) {
          throw NotValid(name, 'Only auto-saved versions can be pinned');
        }
        final label = FileVersion.dayOf(version.created);
        await remote.client.renameVersion(remote.file.id, ref.id, label);
        return _versionRef(_renamed(version, label));
      default:
        ApiPart.unknown(ref, name);
    }
    return undefined;
  }
}
