import 'dart:math' as math;

import 'package:flutter/widgets.dart';

import 'theme.dart';

enum CodeLanguage { css, markup, json }

/// Code with colored parts, can be scrolled in both directions. Only the lines
/// that are visible get created.
class CodeView extends StatefulWidget {
  const CodeView({super.key, required this.code, required this.language});

  final String code;
  final CodeLanguage language;

  @override
  State<CodeView> createState() => _CodeViewState();
}

class _CodeViewState extends State<CodeView> {
  static const double _lineHeight = 18;

  /// Characters per line, an embedded path can be very long.
  static const int _longest = 1200;

  late List<String> _lines = _split();
  final ScrollController _across = ScrollController();
  final ScrollController _down = ScrollController();

  List<String> _split() => [
    for (final line in widget.code.split('\n'))
      line.length > _longest ? '${line.substring(0, _longest)}…' : line,
  ];

  @override
  void didUpdateWidget(CodeView oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.code != widget.code) _lines = _split();
  }

  @override
  void dispose() {
    _across.dispose();
    _down.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final theme = PpTheme.of(context);
    // Roboto Mono is 0.6 wide per character.
    final width =
        _lines.fold(0, (longest, line) => math.max(longest, line.length)) *
            theme.type.code.fontSize! *
            0.602 +
        2 * Sp.m;
    return LayoutBuilder(
      builder: (context, constraints) => SingleChildScrollView(
        controller: _across,
        scrollDirection: Axis.horizontal,
        child: SizedBox(
          width: math.max(width, constraints.maxWidth),
          child: ListView.builder(
            controller: _down,
            primary: false,
            padding: const EdgeInsets.all(Sp.m),
            itemExtent: _lineHeight,
            itemCount: _lines.length,
            itemBuilder: (context, index) => Text.rich(
              TextSpan(
                children: [
                  for (final (text, kind) in tokensOf(
                    _lines[index],
                    widget.language,
                  ))
                    TextSpan(
                      text: text,
                      style: TextStyle(color: _color(theme.colors, kind)),
                    ),
                ],
              ),
              softWrap: false,
              overflow: TextOverflow.visible,
              style: theme.type.code,
            ),
          ),
        ),
      ),
    );
  }

  static Color _color(PpColors colors, CodeToken kind) => switch (kind) {
    CodeToken.plain => colors.foregroundPrimary,
    CodeToken.comment => colors.foregroundSecondary,
    CodeToken.name => colors.accentPrimary,
    CodeToken.key => colors.accentTertiary,
    CodeToken.value => colors.accentQuaternary,
  };
}

enum CodeToken { plain, comment, name, key, value }

/// Splits a line into colored pieces. Line by line is enough, the generated
/// code has nothing that spans several.
List<(String, CodeToken)> tokensOf(String line, CodeLanguage language) {
  final result = <(String, CodeToken)>[];
  void add(String text, CodeToken kind) {
    if (text.isNotEmpty) result.add((text, kind));
  }

  final start = line.trimLeft();
  if (start.startsWith('/*') || start.startsWith('<!--')) {
    add(line, CodeToken.comment);
    return result;
  }
  if (language == CodeLanguage.css) {
    final rule = _declaration.firstMatch(line);
    if (rule != null) {
      add(rule[1]!, CodeToken.key);
      add(': ', CodeToken.plain);
      add(rule[2]!, CodeToken.value);
      add(';', CodeToken.plain);
    } else if (line.endsWith('{')) {
      add(line.substring(0, line.length - 1), CodeToken.name);
      add('{', CodeToken.plain);
    } else {
      add(line, CodeToken.plain);
    }
    return result;
  }
  if (language == CodeLanguage.json) {
    final pair = _member.firstMatch(line);
    add(pair?[1] ?? '', CodeToken.key);
    add(pair?[2] ?? '', CodeToken.plain);
    final rest = pair?[3] ?? line;
    final isValue = RegExp(r'[\w"]').hasMatch(rest);
    add(rest, isValue ? CodeToken.value : CodeToken.plain);
    return result;
  }
  var at = 0;
  for (final tag in _tag.allMatches(line)) {
    add(line.substring(at, tag.start), CodeToken.plain);
    add(tag[1]!, CodeToken.plain);
    add(tag[2]!, CodeToken.name);
    final attributes = tag[3]!;
    var from = 0;
    for (final pair in _attribute.allMatches(attributes)) {
      add(attributes.substring(from, pair.start), CodeToken.plain);
      add(pair[1]!, CodeToken.key);
      add('=', CodeToken.plain);
      add(pair[2]!, CodeToken.value);
      from = pair.end;
    }
    add(attributes.substring(from), CodeToken.plain);
    add(tag[4]!, CodeToken.plain);
    at = tag.end;
  }
  add(line.substring(at), CodeToken.plain);
  return result;
}

final RegExp _member = RegExp(r'^(\s*"(?:[^"\\]|\\.)*")(: ?)(.*)$');
final RegExp _declaration = RegExp(r'^(\s+[a-z-]+): (.*);$');
final RegExp _tag = RegExp(r'(</?)([A-Za-z][\w:-]*)([^>]*?)(/?>)');
final RegExp _attribute = RegExp(r'([\w:-]+)=("[^"]*")');
