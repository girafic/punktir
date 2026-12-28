import 'package:punktir/editor/editor_controller.dart';
import 'package:punktir/format/document_edit.dart';

/// What plugins can store everywhere, the way it is in the file. [value] is
/// everywhere, `null` takes it out again.
void keepPluginData(EditorController editor, String shape, String? value) {
  final file = editor.document!.mainFileId;
  final data = <String, dynamic>{
    'plugin/aaaaaaaa-0000-4000-8000-000000000001': {'myKey': ?value},
    'shared/My space': {'a_b-C': ?value, 'stays': 'yes'},
  };
  editor
    ..replacePage(
      'Plugin',
      (page) => page
          .withShapes({
            shape: page[shape]!.patched({'pluginData': data}),
          })
          .withChanges(meta: {...page.meta, 'pluginData': data}),
    )
    ..replaceDocument('Plugin', (document) {
      var next = withJsonEntry(
        document,
        'files/$file/plugin-data.json',
        data,
      );
      for (final path in document.entries.keys) {
        if (!RegExp(
          '^files/$file/(colors|typographies|components)/[^/]+\\.json\$',
        ).hasMatch(path)) {
          continue;
        }
        next = withJsonEntry(next, path, {
          ...document.jsonOf(path)!,
          'pluginData': data,
        });
      }
      return next;
    });
}

/// A color, a typography and a component from [shape].
void addOneOfEach(EditorController editor, String shape) {
  editor.assets
    ..addColor({'color': '#ff0000', 'opacity': 1}, name: 'Red')
    ..addTypography(name: 'Body text');
  editor
    ..select([shape])
    ..createComponentFromSelection();
}
