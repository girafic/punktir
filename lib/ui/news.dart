import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';

import '../l10n/l10n.dart';
import '../platform/links.dart';
import '../platform/update_check.dart';
import 'canvas_menu.dart';
import 'controls.dart';
import 'dialogs.dart';
import 'theme.dart';

/// What is new in a version, the text for the window after an update.
class News {
  const News({required this.version, required this.pages, this.summary});

  final String version;

  /// For the start. That only comes for the latest version, so older ones do
  /// not need one, and no picture `start` either.
  final String? summary;
  final List<NewsPage> pages;
}

/// One new feature.
class NewsPage {
  const NewsPage({
    required this.picture,
    required this.title,
    required this.text,
    this.points = const [],
    this.closing,
  });

  /// Name of the scene in `tool/news/<version>.js`.
  final String picture;
  final String title;
  final String text;
  final List<String> points;
  final String? closing;
}

/// Every version needs an entry here, with pictures: `test/news_test.dart` fails
/// without it, and there is no release either. `tool/news/make_news.py` makes
/// the pictures. Older entries can stay for those who skip versions, and go
/// together with their pictures when they get too large.
List<News> get allNews => [
  News(
    version: '0.56.0',
    summary: tr(
      'Plugins run on the iPad and on Android tablets now, and on Android and '
      'Linux new versions come to you.',
    ),
    pages: [
      NewsPage(
        picture: 'plugins',
        title: tr('Plugins on tablets'),
        text: tr(
          'The same plugins as in Penpot, now on the iPad and on Android '
          'tablets too.',
        ),
        points: [
          tr(
            'The puzzle piece in the toolbar opens the plugins manager. There '
            'you install one with its address.',
          ),
          tr(
            'Move the window of a plugin with its title, and change its size '
            'at the lower right corner.',
          ),
          tr('It makes room for the keyboard as long as you type in it.'),
        ],
      ),
      NewsPage(
        picture: 'system',
        title: tr('Updates on Android and Linux'),
        text: tr(
          'Up to now you had to download every new version yourself there.',
        ),
        points: [
          tr(
            'On Android, Punktir loads the new version. Then one tap is '
            'enough, and Android asks whether to install it.',
          ),
          tr(
            'On Debian, Ubuntu, Fedora and openSUSE, it comes together with '
            'the other updates of your system.',
          ),
          tr('Only what is signed with our key gets installed.'),
        ],
        closing: tr(
          'In the settings you can choose that Punktir loads new versions '
          'without asking.',
        ),
      ),
    ],
  ),
  News(
    version: '0.55.0',
    pages: [
      NewsPage(
        picture: 'install',
        title: tr('New versions install themselves'),
        text: tr(
          'Up to now you had to download and install every version yourself. '
          'On macOS, and on Windows with the installer, one click is enough '
          'from now on.',
        ),
        points: [
          tr('You go on working while the new version is loading.'),
          tr('It is there after the next start, or right away if you like.'),
          tr('After a restart, your files open again.'),
        ],
        closing: tr(
          'In the settings you can choose that Punktir does it without asking.',
        ),
      ),
      NewsPage(
        picture: 'tapped',
        title: tr('Files open from other apps on Android'),
        text: tr(
          'Tap a .penpot file in the app for files, in a mail or among the '
          'downloads, and it opens in Punktir.',
        ),
        points: [
          tr('You can also share a file with Punktir from another app.'),
          tr(
            'Files on the device are saved where they are. With an attachment, '
            'Punktir asks for a place.',
          ),
        ],
      ),
    ],
  ),
  News(
    version: '0.54.0',
    pages: [
      NewsPage(
        picture: 'offline',
        title: tr('Go on without the server'),
        text: tr(
          'The files you opened last stay on this device. On a train or during '
          'an outage you go on working in them.',
        ),
        points: [
          tr('Your changes go to the server as soon as it is back.'),
          tr('What others have done meanwhile is merged with them.'),
          tr('Without a connection, the files are under “On this device”.'),
        ],
        closing: tr(
          'You can turn this off in the settings. Then nothing stays here.',
        ),
      ),
      NewsPage(
        picture: 'installed',
        title: tr('Your own fonts are in the list'),
        text: tr(
          'Everything that is installed on this device has a group of its own '
          'in the list of fonts, with all its styles.',
        ),
        closing: tr(
          'Penpot in the browser shows a substitute for them. If others need '
          'the font, add it to those of your team.',
        ),
      ),
    ],
  ),
  News(
    version: '0.53.0',
    pages: [
      NewsPage(
        picture: 'files',
        title: tr('A double click is enough'),
        text: tr(
          'There is an installer for Windows now, and packages for Debian, '
          'Ubuntu, Fedora and openSUSE. With them, .penpot files open with a '
          'double click.',
        ),
        points: [
          tr('Punktir is in the Start menu or in the menu of your desktop.'),
          tr('More files open as tabs in the same window, as on the Mac.'),
        ],
        closing: tr(
          'You can still use it without installing. Your settings stay the '
          'same either way.',
        ),
      ),
      NewsPage(
        picture: 'large',
        title: tr('Thousands of layers at once'),
        text: tr(
          'Select everything on a huge page and move it with the mouse or the '
          'arrow keys: Punktir no longer stops for that.',
        ),
        closing: tr(
          'We tried it with 1,745 boards and more than 100,000 layers. Every '
          'step used to take about a second there.',
        ),
      ),
    ],
  ),
  News(
    version: '0.52.0',
    pages: [
      if (UpdateCheck.isSupported)
        NewsPage(
          picture: 'updates',
          title: tr('Always up to date'),
          text: tr(
            'Punktir looks for a new version once a day and tells you in the '
            'dashboard. It does not install anything by itself, and you can '
            'turn it off in the settings.',
          ),
        ),
    ],
  ),
  News(
    version: '0.51.0',
    pages: [
      NewsPage(
        picture: 'crash',
        title: tr('Your work survives a crash'),
        text: tr(
          'If the app or the computer crashes, your unsaved changes are there '
          'again the next time you start Punktir.',
        ),
        closing: tr(
          'Tablets could already do that. Now it works on macOS, Windows and '
          'Linux too.',
        ),
      ),
      NewsPage(
        picture: 'text',
        title: tr('Text keeps its styles'),
        text: tr(
          'Copy a part of a text and paste it into another one, also in another '
          'file or in Penpot in the browser. Fonts, colors and sizes come '
          'along.',
        ),
        points: [
          tr('Copied text layers can be pasted into a text too.'),
          tr('{0} only pastes the words.', [
            MenuEntry.display(MenuEntry.command('⇧V')),
          ]),
        ],
      ),
      NewsPage(
        picture: 'fonts',
        title: tr('Fonts without Google'),
        text: tr(
          'Punktir no longer asks Google for fonts on its own. You choose where '
          'they come from: the Penpot server you are signed in to, Bunny Fonts, '
          'Google, or nowhere at all.',
        ),
        closing: tr(
          'You find the choice in the settings of the dashboard and under File '
          '> Fonts.',
        ),
      ),
    ],
  ),
];

/// What someone has not seen yet who last had the version [seen], the latest
/// first. `null` is a version that did not have this window.
List<News> newsSince(String? seen) => [
  for (final news in allNews)
    if (seen == null || isNewerVersion(news.version, seen)) news,
];

/// The window after an update, built like the one in Penpot, see
/// `ui/releases.cljs` there, but it can be closed on every page. Without
/// [news] it shows the latest version.
Future<void> showNews(BuildContext context, [List<News>? news]) {
  final all = news ?? allNews.take(1).toList();
  return showPpPopover<void>(
    context,
    barrier: const Color(0x99000000),
    builder: (context) => _NewsWindow(news: all),
  );
}

class _NewsWindow extends StatefulWidget {
  const _NewsWindow({required this.news});

  final List<News> news;

  @override
  State<_NewsWindow> createState() => _NewsWindowState();
}

class _NewsWindowState extends State<_NewsWindow> {
  late final List<(String version, NewsPage page)> _pages = [
    for (final news in widget.news)
      for (final page in news.pages) (news.version, page),
  ];

  /// -1 is the start.
  int _index = -1;

  bool get _isLast => _index == _pages.length - 1;

  void _go(int index) {
    if (index >= -1 && index < _pages.length) setState(() => _index = index);
  }

  void _next() => _isLast ? Navigator.of(context).pop() : _go(_index + 1);

  @override
  Widget build(BuildContext context) => CallbackShortcuts(
    bindings: {
      const SingleActivator(LogicalKeyboardKey.enter): _next,
      const SingleActivator(LogicalKeyboardKey.arrowRight): () =>
          _go(_index + 1),
      const SingleActivator(LogicalKeyboardKey.arrowLeft): () =>
          _go(_index - 1),
    },
    child: Focus(
      autofocus: true,
      child: SafeArea(
        child: LayoutBuilder(builder: (context, room) => _frame(context, room)),
      ),
    ),
  );

  static const Size _size = Size(888, 500);

  Widget _frame(BuildContext context, BoxConstraints room) {
    final colors = PpTheme.of(context).colors;
    // Smaller windows get a smaller one. Only when it gets really narrow, the
    // picture is on top and loses its edges.
    final isRow = room.maxWidth >= 620;
    final width = math.min(
      isRow ? _size.width : 480.0,
      room.maxWidth - 2 * Sp.xl,
    );
    final height = math.min(
      isRow ? _size.height : 640.0,
      room.maxHeight - 2 * Sp.xl,
    );
    final (version, page) = _index < 0
        ? (widget.news.first.version, null)
        : _pages[_index];
    final picture = _NewsPicture(
      key: ValueKey((version, page?.picture)),
      name: '$version-${page?.picture ?? 'start'}',
    );
    final content = Stack(
      fit: StackFit.expand,
      children: [
        Padding(
          padding: EdgeInsets.all(width == _size.width ? 40 : Sp.xxl),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Expanded(
                child: SingleChildScrollView(
                  key: ValueKey(_index),
                  child: _text(context, page),
                ),
              ),
              const SizedBox(height: Sp.xxl),
              _navigation(context),
            ],
          ),
        ),
        PositionedDirectional(
          top: Sp.s,
          end: Sp.s,
          child: PpIconButton(
            icon: 'close',
            label: tr('Close'),
            onTap: () => Navigator.of(context).pop(),
          ),
        ),
      ],
    );
    return Center(
      child: Container(
        width: width,
        height: height,
        clipBehavior: Clip.antiAlias,
        decoration: BoxDecoration(
          color: colors.backgroundPrimary,
          borderRadius: BorderRadius.circular(8),
        ),
        foregroundDecoration: BoxDecoration(
          borderRadius: BorderRadius.circular(8),
          border: Border.all(color: colors.backgroundQuaternary, width: 2),
        ),
        child: isRow
            ? Row(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  AspectRatio(aspectRatio: 324 / 496, child: picture),
                  Expanded(child: content),
                ],
              )
            : Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  Expanded(flex: 2, child: picture),
                  Expanded(flex: 3, child: content),
                ],
              ),
      ),
    );
  }

  Widget _text(BuildContext context, NewsPage? page) {
    final PpTheme(:colors, :type) = PpTheme.of(context);
    final body = type.bodyMedium.copyWith(color: colors.foregroundSecondary);
    if (page == null) {
      final version = widget.news.first.version;
      return Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        spacing: Sp.l,
        children: [
          Padding(
            padding: const EdgeInsetsDirectional.only(end: Sp.l),
            child: Text(
              tr('What’s new in {0}?', [kAppName]),
              style: type.titleMedium,
            ),
          ),
          Container(
            height: 32,
            padding: const EdgeInsets.symmetric(horizontal: Sp.m),
            alignment: Alignment.center,
            decoration: BoxDecoration(
              color: colors.foregroundPrimary,
              borderRadius: BorderRadius.circular(8),
            ),
            constraints: const BoxConstraints(maxWidth: 140),
            child: Text(
              tr('Version {0}', [
                // As in Penpot, the last number only matters if there is one.
                version.endsWith('.0')
                    ? version.substring(0, version.length - 2)
                    : version,
              ]).toUpperCase(),
              style: type.headlineSmall.copyWith(
                color: colors.backgroundTertiary,
              ),
            ),
          ),
          if (widget.news.first.summary case final summary?)
            Text(summary, style: body),
          Hover(
            builder: (context, hovered) => GestureDetector(
              onTap: () => unawaited(openLink('${UpdateCheck.releases}')),
              child: Text(
                tr('All changes'),
                style: type.bodyMedium.copyWith(
                  color: colors.accentPrimary,
                  decoration: hovered ? TextDecoration.underline : null,
                ),
              ),
            ),
          ),
        ],
      );
    }
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      spacing: Sp.l,
      children: [
        // Not below the button that closes the window.
        Padding(
          padding: const EdgeInsetsDirectional.only(end: Sp.l),
          child: Text(page.title, style: type.titleMedium),
        ),
        Text(page.text, style: body),
        for (final point in page.points)
          Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            spacing: Sp.s,
            children: [
              Text('•', style: body),
              Expanded(child: Text(point, style: body)),
            ],
          ),
        if (page.closing case final closing?) Text(closing, style: body),
      ],
    );
  }

  Widget _navigation(BuildContext context) {
    final colors = PpTheme.of(context).colors;
    return Row(
      children: [
        if (_index >= 0 && _pages.length > 1)
          for (final (index, (_, page)) in _pages.indexed)
            Semantics(
              button: true,
              selected: index == _index,
              label: page.title,
              child: GestureDetector(
                behavior: HitTestBehavior.opaque,
                onTap: () => _go(index),
                child: Container(
                  width: 12,
                  height: 12,
                  margin: const EdgeInsetsDirectional.only(end: Sp.s),
                  decoration: BoxDecoration(
                    shape: BoxShape.circle,
                    color: index == _index
                        ? colors.accentPrimary
                        : colors.backgroundQuaternary,
                  ),
                ),
              ),
            ),
        const Spacer(),
        IntrinsicWidth(
          child: PpButton(
            label: _isLast ? tr('Let’s go') : tr('Continue'),
            primary: true,
            onTap: _next,
          ),
        ),
      ],
    );
  }
}

/// Runs in a loop, or stands still for people who have turned animations off.
class _NewsPicture extends StatelessWidget {
  const _NewsPicture({super.key, required this.name});

  final String name;

  @override
  Widget build(BuildContext context) => Image.asset(
    'assets/news/$name'
    '${MediaQuery.disableAnimationsOf(context) ? '-still' : ''}.webp',
    fit: BoxFit.cover,
    excludeFromSemantics: true,
  );
}
