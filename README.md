<img src="tool/icon/icon.svg" width="96" alt="">

# Punktir

Punktir is a native editor for `.penpot` files, written entirely in Flutter. It runs on macOS, Windows, Linux, iPad and Android tablets, offline or connected to a [Penpot](https://penpot.app) server.

The name comes from the *Punktirfeder*, the German dotting pen: a drafting tool with little gears that draws dotted and dashed lines.

This is an independent project. It is not made or endorsed by the Penpot team.

![The editor: layers on the left, two boards of a plant app in the middle, the design tab on the right](docs/images/editor.png)

| Prototypes with flows and links | On the iPad, here in the light theme |
|---|---|
| ![Three boards connected by links, with the prototype tab open](docs/images/prototype.png) | ![The editor on an iPad with the touch bar below the canvas](docs/images/ipad.png) |

**Status: 0.56.0.** The editor is usable, but young. macOS gets the most testing, the versions for the iPad and Android have only run in simulators so far. Keep a backup of files that matter to you.

## What it does

- **Files:** open, edit and save `.penpot` files on your device, or work directly on a Penpot server with its dashboard, teams, projects, versions, share links and comments, also with several accounts at once
- **Tablets:** a bar with the keys that a keyboard would have, gestures for undo and redo, pen support, and files that stay in their place, on the device or in a cloud storage
- **Tabs and windows:** several files, the dashboard and the viewer side by side, on the desktop and the iPad also in windows of their own
- **Live collaboration:** see who has the file open, their cursors and their changes, and merge edits that happened at the same time
- **Drawing:** shapes, boards, text, images, paths with full node editing, boolean operations, masks, strokes and text converted to paths
- **Layout:** flex and grid layouts, constraints, guides, snapping, alignment
- **Design systems:** components, variants, shared libraries, colors, typographies and design tokens with sets, themes and formulas
- **Prototypes:** flows, interactions and transitions with a built-in viewer
- **Hand-off:** measurements, CSS and HTML, export to PNG, JPEG, WebP, SVG and PDF
- **Exchange:** copy and paste to and from Penpot in the browser, import SVG as editable shapes
- **Plugins:** runs Penpot plugins
- **AI tools:** an optional local MCP server lets tools such as Claude Code work on the open document
- **Languages:** the interface comes in 38 languages, based on Penpot's own translations

Everything except the server features works offline, and files from a server that you opened before do too: your changes wait on the device and are merged once the server is back.

## Download

Apps for macOS, Windows (installer or ZIP), Linux (`.deb`, `.rpm` or archive) and Android tablets are under [Releases](https://github.com/girafic/punktir/releases), with a note on how to install them. New versions then come by themselves or with one click. For the iPad you have to build it yourself. [CHANGELOG.md](CHANGELOG.md) says what is new.

## Getting started

You need Flutter 3.44 or later.

```bash
git clone https://github.com/girafic/punktir.git
cd punktir
flutter pub get
flutter run -d macos     # or windows, linux, a connected device
flutter analyze
flutter test             # writes pictures to build/demo.png and build/shots/
```

The tests also run inside the app itself, without a command line: use `tool/run_tests.dart` as the target in Xcode or with `flutter run`. The top of that file explains how.

`dart run tool/setup.dart` adds the permissions for files and network. You only need it after recreating the platform folders with `flutter create`.

**On an iPad:** the simulator needs no preparation. For a real one, put your team into `ios/Flutter/Signing.xcconfig`, a file that Git ignores:

```
DEVELOPMENT_TEAM = ABCDE12345
PP_ENTITLEMENTS = Runner/Runner.entitlements
```

The second line lets the editor use fonts that other apps have installed. Leave it out if Apple does not give your account the “Fonts” capability, everything else works without it.

## Documentation

- [Using the editor](docs/usage.md): shortcuts, mouse, touch and pen
- [Penpot server, plugins and AI connection](docs/connections.md)
- [How it works](docs/architecture.md): the code, and where it follows or departs from Penpot
- [Continuous integration](docs/ci.md)

## Contributing

Punktir is made and maintained by [girafic](https://github.com/girafic).

Bug reports, translations and code are welcome. [CONTRIBUTING.md](CONTRIBUTING.md) explains how it works, and why Penpot comes first.

## Known limits

**Display**
- Embedded SVG from old files (`svg-raw`) is drawn without filters and embedded style sheets.
- Importing SVG: filters other than shadow and blur are kept, but only Penpot shows them. Linked images are downloaded, except from the local network. The editor reports what is missing.
- Fonts: team fonts are not part of a `.penpot` file. If the file does not come from the server, you have to pick their TTF, OTF, WOFF or WOFF2 files once.

**Prototypes and export**
- Boards do not scroll on their own in the viewer. As in Penpot, the whole view scrolls.
- PDF: soft shadows, blurs, emoji and embedded SVG that contains text become images, as the format has nothing else for them. Text stays text if its font file is available and its license allows embedding. Otherwise it becomes an image too, with an invisible copy on top, so you can still search and copy it.
- HTML: a border takes up space in CSS, but not in Penpot. In a layout with a border, the content moves inwards by its width.

**Plugins**
- On Linux, the window of a plugin needs WebKitGTK, on Windows WebView2, and on Android the system WebView. Most devices have them already.
- Most plugins are made for a mouse. On a tablet, their buttons can be small, and what only reacts to hovering does not.
- Plugins that ask for more than one file (`allow:global`, `manage:…`) are refused.
- Text inside an SVG arrives as a text layer, in Penpot as `svg-raw`.

**Editing**
- While you type, a text with mixed alignment is shown with a single one. The file keeps the mix.
- Text only turns into a path, or part of a boolean shape, if its font file is available. Variable fonts do not work, and emoji are left out, as in Penpot. Arabic, the scripts of India and Southeast Asia and accents of their own need the native code, which has only been tested on macOS so far.
- Clipboard: Penpot or the system refuses more than 16 MB of text, on Android more than 0.4 MB. In that case only the layer names end up there. Pasting within the same window still works.
- The order of layers inside component copies is fixed, and their parts are hidden instead of deleted, as in Penpot.
- Boolean shapes cannot contain boards, as in Penpot.

**Penpot server**
- After unlinking a library, copies of its components stay copies without a main component, as in Penpot.
- Penpot does not announce renamed files and new comments. Comments arrive after 15 seconds at the latest.

**Files**
- The compact binfile layout (manifest versions 2 and 3) and the old binfile-v1 are refused with a message.
- Android does not know `.penpot` files, and other apps often call them ZIP archives. So Android offers Punktir for real ZIP archives too, and Punktir then says that it is something else.

## License

This project is licensed under the [Mozilla Public License 2.0](LICENSE), the same license Penpot uses.

> This Source Code Form is subject to the terms of the Mozilla Public License, v. 2.0. If a copy of the MPL was not distributed with this file, You can obtain one at https://mozilla.org/MPL/2.0/.

This notice applies to every file in this repository, except for the third-party parts listed here.

- **Penpot** (MPL-2.0, © KALEIDOS SUBSIDIARY SL): `assets/icons/` except `app.svg`, `command.svg`, `option.svg`, `orphan.svg`, `redo.svg`, `scale.svg`, `shift.svg`, `turn-bar.svg` and `undo.svg`, `assets/gfonts.txt`, `lib/ui/tokens.g.dart`, `lib/ui/board_presets.g.dart`, `test/plugins/suite.js`, and the translations in `assets/l10n/`
- **Unicode CLDR** (Unicode License v3): names of months and days in `assets/l10n/`, see `assets/licenses/cldr.txt`
- **QuickJS-ng** (MIT): `native/quickjs/`, see the `LICENSE` file there
- **Brotli** (MIT): the data in `lib/format/brotli_data.g.dart`, see `assets/licenses/brotli.txt`
- **HarfBuzz** 15.2.0 (Old MIT): `native/harfbuzz/`, only the files it needs, see the `COPYING` file there
- **WebView2 SDK** (BSD-3-Clause, © Microsoft): not in this repository, the build for Windows downloads it, see `assets/licenses/webview2.txt`
- **Flutter** (BSD-3-Clause, © The Flutter Authors): the parts of `android/`, `ios/`, `linux/`, `macos/` and `windows/` that come from Flutter's app templates
- **Work Sans, Roboto Mono, Source Sans Pro** (SIL OFL 1.1): `assets/fonts/`
- **Inter and Noto Sans** (SIL OFL 1.1): small excerpts for the tests in `test/fonts/`

“Penpot” is a trademark of Kaleidos. The product name of this editor is set in `lib/ui/theme.dart` (`kAppName`) and in the launchers under `android/`, `ios/`, `linux/`, `macos/` and `windows/`.
