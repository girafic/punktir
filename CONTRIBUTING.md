# Contributing to Punktir

Bug reports, translations and code are all welcome. This page tells you how to get something in without surprises.

## The one rule: Penpot comes first

Punktir works on the same files as Penpot, so both have to agree on what a file means. Penpot 2.20.0 is the reference.

- A file that Punktir saves has to open in Penpot, and look the same there.
- What Punktir cannot write the way Penpot does, it leaves alone and says why. It does not guess.
- Features that Penpot itself does not have are the exception. Please open an issue before you write code for one.

## Reporting a bug

Use the form under “Issues”. The most useful thing is a small file that shows the problem. Issues are public, so do not attach work that belongs to a client or an employer. An empty page with the one shape that goes wrong is better anyway.

Does the same file look right in Penpot? Then it is a bug here. If Penpot does the same, it belongs to [Penpot](https://github.com/penpot/penpot/issues).

**Security problems** do not belong in a public issue. Use “Report a vulnerability” under the tab “Security”.

## Changing code

The [README](README.md#getting-started) explains how to start the app, [How it works](docs/architecture.md) explains the code and where it departs from Penpot.

Before you open a pull request:

```bash
dart format .
flutter analyze
flutter test
```

- **One topic per pull request.** Say what was wrong and how you noticed that it is right now.
- **Add a test** that fails without your change. Tests are in `test/`, one file per topic. A new test file also gets a line in `tool/run_tests.dart`.
- **Changes to what gets saved** need more than a unit test. `tool/check_server.dart` saves against a real Penpot on your own computer, the top of the file explains how.
- **The interface** follows Penpot: the same icons, the same spacing, the same words. Use the building blocks in `lib/ui/controls.dart` and the colors in `lib/ui/theme.dart`.
- **If you port code from Penpot**, name the file it comes from in a comment. Its license is the same as ours.
- **Everything in the repository is in English**, including comments and commit messages.

The pictures in the README come from `test/readme_test.dart`. If your change shows in them, copy the new ones from `build/shots/readme-*.png` to `docs/images/`.

## A new version

Every version tells people what is new, once in words and once in the window after the update:

1. The version goes into `pubspec.yaml`, `lib/ui/theme.dart`, `README.md` and `.github/ISSUE_TEMPLATE/bug_report.yml`.
2. `CHANGELOG.md` gets a section, which becomes the text of the release.
3. `lib/ui/news.dart` gets an entry with a page for everything people will notice.
4. Every page gets a picture that moves, and so does the start, which only the latest version has: draw the scenes in `tool/news/<version>.js` and film them with `tool/news/make_news.py`. No words in them, they are the same for every language.

`flutter test` fails if the entry or a picture is missing, and there is no release without them.

## Texts and translations

The English text is in the code, in `tr('…')`. If you add one, add it to `tool/l10n/texts.json` too: with the key of Penpot's translation if there is one, otherwise with `null`, and with a German translation in `tool/l10n/own/de.json`. Then build the language files. The top of `tool/l10n/build.py` explains the format and the command.

Most translations come straight from Penpot. If one of those is wrong, it is best corrected [there](https://help.penpot.app/contributing-guide/translations), then both projects get it. Texts that only Punktir has are in `tool/l10n/own/<language>.json`. Only German is complete, so this is an easy way to help.

## License

Punktir is licensed under the [Mozilla Public License 2.0](LICENSE). By sending a contribution you agree that it is published under the same license, and you confirm that you are allowed to give it away.
