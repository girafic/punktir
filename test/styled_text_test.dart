import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter/painting.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:punktir/editor/editor_controller.dart';
import 'package:punktir/editor/fonts.dart';
import 'package:punktir/editor/shape_factory.dart';
import 'package:punktir/editor/styled_text.dart';
import 'package:punktir/editor/text_edit.dart';
import 'package:punktir/format/html_text.dart';
import 'package:punktir/format/json_utils.dart';
import 'package:punktir/format/penpot_clipboard.dart';
import 'package:punktir/format/penpot_clipboard_writer.dart';
import 'package:punktir/format/penpot_package.dart';
import 'package:punktir/model/shape.dart';
import 'package:punktir/platform/text_clipboard.dart';

import 'live_server.dart' show compactTransit;

/// Copying and pasting text with its styles.
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  Json content(List<(String, List<(String, String)>)> paragraphs) => {
    'type': 'root',
    'children': [
      {
        'type': 'paragraph-set',
        'children': [
          for (final (align, runs) in paragraphs)
            {
              ...defaultTextAttrs,
              'type': 'paragraph',
              'textAlign': align,
              'children': [
                for (final (size, text) in runs)
                  {...defaultTextAttrs, 'fontSize': size, 'text': text},
              ],
            },
        ],
      },
    ],
  };

  /// One line per paragraph: `alignment|size:text|…`.
  List<String> short(Json? content) => [
    for (final set in asJsonList(content?['children']))
      for (final p in asJsonList(set['children']))
        [
          p['textAlign'],
          for (final run in asJsonList(p['children']))
            '${run['fontSize']}:${run['text']}',
        ].join('|'),
  ];

  group('Words in HTML', () {
    void check(String html, String? words) =>
        expect(textOfHtml(html), words, reason: html);

    test('come with their paragraphs', () {
      check('<p>One</p><p>Two <b>and</b>  three</p>', 'One\nTwo and three');
      check('One<br>Two<div>Three</div>Four', 'One\nTwo\nThree\nFour');
      check('<ul><li>One<li>Two</ul>', 'One\nTwo');
      check('<h1>\n  Title\n</h1>\n<p>Text</p>', 'Title\nText');
      check('<p>One</p><p><br></p><p><br></p><p>Two</p>', 'One\n\nTwo');
      check('<br><p>One</p><br><br>', 'One');
      check('<table><tr><td>1<td>2<tr><td>3</td> <td>4</table>', '1\t2\n3\t4');
    });

    test('are what a browser shows', () {
      check('<style>p { color: red }</style><p>One</p>', 'One');
      check('<!-- a > b --><title>No</title>One', 'One');
      check('<p style="display:none">No</p><p>One</p>', 'One');
      check('One<script>if (a < b) "</p>"</script> two', 'One two');
      check('<span style="display: block">One</span>Two', 'One\nTwo');
      check(
        'a &lt; b &amp;&amp; c&nbsp;d &#8364;&#x20AC; &foo;',
        'a < b && c d €€ &foo;',
      );
      check('<p title="a > b">One</p>', 'One');
      check('<p>One</p><p><o:p>&nbsp;</o:p></p><p>Two</p>', 'One\n\nTwo');
    });

    test('keep their spaces in code', () {
      check('<pre>if a:\n  b\n</pre>', 'if a:\n  b');
      check(
        '<div style="white-space: pre;"><div>a  b</div><div>  c</div></div>',
        'a  b\n  c',
      );
    });

    test('are not there', () {
      check('', null);
      check('<img src="a.png">', null);
      check('<meta charset="utf-8"><p> </p>', null);
      check('a' * maxClipboardHtml, null);
    });

    test('do not break on something else', () {
      check('a < b', 'a < b');
      check('</p>One</div>', 'One');
      check('<p>One', 'One');
      check('<script>One', null);
      check('&#0;&#x110000;', '\uFFFD\uFFFD');
    });
  });

  group('HTML on the clipboard', () {
    test('has a header on Windows', () {
      const html = '<p>Größe €</p>';
      final format = clipboardFormatOf(html);
      expect(format.last, 0);
      expect(htmlOf(format), contains('<html><body>'));
      expect(htmlOf(format), contains(html));
      expect(textOfHtml(htmlOf(format)), 'Größe €');
      final header = latin1.decode(format.sublist(0, 105));
      int at(String name) =>
          int.parse(RegExp('$name:([0-9]+)').firstMatch(header)![1]!);
      expect(
        utf8.decode(format.sublist(at('StartFragment'), at('EndFragment'))),
        html,
      );
    });

    test('can come without the context', () {
      const html = '<b>One</b>';
      String header(int start) =>
          'Version:1.0\r\nStartHTML:-1\r\nEndHTML:-1\r\n'
          'StartFragment:${'$start'.padLeft(6, '0')}\r\n'
          'EndFragment:${'${start + html.length}'.padLeft(6, '0')}\r\n';
      final text = '${header(header(0).length)}$html and more';
      expect(htmlOf(utf8.encode(text)), html);
    });

    test('is UTF-16 in some programs', () {
      final units = '<b>€</b>'.codeUnits;
      final bytes = ByteData(units.length * 2 + 2)
        ..setUint16(0, 0xFEFF, Endian.little);
      for (final (i, unit) in units.indexed) {
        bytes.setUint16(i * 2 + 2, unit, Endian.little);
      }
      final all = Uint8List.sublistView(bytes);
      expect(htmlOf(all), '<b>€</b>');
      expect(htmlOf(all.sublist(2)), '<b>€</b>');
      expect(htmlOf('<b>'), '<b>');
      expect(htmlOf(null), '');
    });
  });

  const file = '11111111-1111-4111-8111-111111111111';
  const team = '22222222-2222-4222-8222-222222222222';
  final two = content([
    ('left', [('14', 'One '), ('30', 'two')]),
    ('center', [('20', 'three')]),
  ]);

  group('Text for Penpot', () {
    test('is hidden in the HTML', () {
      final html = writePenpotText('a < b\nc', two, fileId: file, teamId: team);
      expect(html, endsWith('</span>a &lt; b<br>c'));
      final found = readPenpotText(html)!;
      expect((found.fileId, found.teamId), (file, team));
      expect(found.content, two);
    });

    test('is read in the short notation of Penpot', () {
      final html = writePenpotText('', two, fileId: file);
      final hidden = RegExp('text="([^"]*)"').firstMatch(html)![1]!;
      final verbose = jsonDecode(utf8.decode(base64Decode(hidden)));
      final compact = compactTransit(verbose);
      expect(compact, startsWith('["^ "'));
      final found = readPenpotText(
        html.replaceFirst(hidden, base64Encode(utf8.encode(compact))),
      )!;
      expect((found.fileId, found.teamId), (file, null));
      expect(found.content, two);
    });

    test('has to be complete', () {
      String of(Object json) =>
          '<span data-penpot-text="'
          '${base64Encode(utf8.encode(jsonEncode(json)))}"></span>';
      expect(readPenpotText('<p>One</p>'), isNull);
      expect(readPenpotText('<span data-penpot-text="abc"></span>'), isNull);
      expect(readPenpotText(of('One')), isNull);
      expect(readPenpotText(of({'~:type': '~:copied-text'})), isNull);
      expect(
        readPenpotText(
          of({
            '~:type': '~:copied-text',
            '~:file-id': '~u$file',
            '~:content': {'~:type': 'root', '~:children': <Object>[]},
          }),
        ),
        isNull,
      );
      expect(
        readPenpotText(
          writePenpotText(
            '',
            content([
              ('left', [('14', 'One\ntwo')]),
            ]),
            fileId: file,
          ),
        ),
        isNull,
      );
    });
  });

  group('Pasted text', () {
    final base = content([
      ('right', [('9', 'Start end')]),
    ]);

    test('keeps its styles, the first paragraph takes over the place', () {
      expect(short(pasteContent(base, 6, 6, two)), [
        'right|9:Start |14:One |30:two',
        'center|20:three|9:end',
      ]);
      expect(short(pasteContent(base, 0, 9, two)), [
        'right|14:One |30:two',
        'center|20:three',
      ]);
      expect(short(pasteContent(emptyTextContent, 0, 0, two)), [
        'left|14:One |30:two',
        'center|20:three',
      ]);
    });

    test('of several layers goes below each other', () {
      expect(short(joinContents([base, two])), [
        'right|9:Start end',
        'left|14:One |30:two',
        'center|20:three',
      ]);
    });
  });

  group('In the editor', () {
    late EditorController editor;
    const visible = Rect.fromLTWH(0, 0, 400, 300);
    Shape only() => editor.selectedShapes.single;

    setUp(() {
      editor = EditorController()
        ..open(
          PenpotPackage.decode(File('assets/demo.penpot').readAsBytesSync()),
        );
    });
    tearDown(() => editor.dispose());

    test('a part of a text goes into another one and back', () {
      editor.pasteText('', at: Offset.zero, visible: visible, styled: two);
      expect(only().name, 'One two\nthree');
      final (:text, :html) = editor.copyText(only().id, 4, 13)!;
      expect(text, 'two\nthree');
      final styled = editor.styledTextIn(text: text, html: html);
      expect(short(styled), ['left|30:two', 'center|20:three']);
      expect(editor.copyText(only().id, 4, 4), isNull);
      expect(editor.styledTextIn(text: text), isNull);
    });

    test('layers bring their texts from top to bottom', () {
      editor
        ..pasteText(
          '',
          at: const Offset(9000, 90),
          visible: visible,
          styled: two,
        )
        ..pasteText('First', at: const Offset(9000, 0), visible: visible);
      final all = [
        for (final shape in editor.page!.objects.values)
          if (shape.type == ShapeType.text && shape.selrect.left >= 9000)
            shape.id,
      ];
      expect(all, hasLength(2));
      editor
        ..select(all)
        ..copySelection();
      expect(short(editor.styledTextIn(text: editor.clipboardText!)), [
        'left|14:First',
        'left|14:One |30:two',
        'center|20:three',
      ]);
      expect(editor.wordsIn(editor.clipboardText!), 'First\nOne two\nthree');
    });

    test('nothing stays that only the other file has', () {
      final custom = mapTextNodes(
        two,
        (node) => {
          ...node,
          'fontId': 'custom-$team',
          'fontFamily': 'Own',
          'fontVariantId': 'own',
          'fontWeight': '650',
          'typographyRefId': team,
          'typographyRefFile': team,
          'fills': [
            {
              'fillImage': {'id': team, 'width': 1, 'height': 1},
            },
          ],
        },
      );
      Json leaf({String? teamId, FontCatalog fonts = const FontCatalog()}) {
        final clean = cleanText(
          (content: custom, fileId: file, teamId: teamId),
          document: editor.document!,
          fileId: editor.page!.fileId,
          fonts: fonts,
        );
        final paragraph = asJsonList(
          asJsonList(clean['children']).first['children'],
        ).first;
        return asJsonList(paragraph['children']).first;
      }

      final other = leaf(teamId: team);
      expect(other['fontId'], 'sourcesanspro');
      expect(other['fontVariantId'], anyOf('600', 'bold'));
      expect(other['typographyRefId'], isNull);
      expect(other['fills'], defaultTextAttrs['fills']);
      expect(other['fontSize'], '14');
      expect(leaf()['fontId'], 'custom-$team');
      final ours = const FontCatalog().withTeam(team, const []);
      expect(leaf(teamId: team, fonts: ours)['fontId'], 'custom-$team');
    });
  });
}
