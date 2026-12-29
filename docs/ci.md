# Continuous integration

GitHub Actions checks every push and every pull request (`check.yml`): format, analysis and all tests. After a push, the findings, the formatted files and pictures of the interface go to the branch `ci-result`. Pull requests from outside may not write there, their findings are in the log.

More runs start on request, by adding a tag to the commit message:

| Tag | Workflow | What happens |
|---|---|---|
| `[live linux]`, `[live windows]`, `[live macos]`, `[live android]` | `live.yml` | Starts the app on a real machine, for Android in the emulator: opens a file, draws, saves, closes, draws everything the renderer can do and runs a plugin (the last two not on Android). The pictures go to `ci-live-…`, to compare them with the pictures `case-….png` from the tests |
| `[build]` | `build.yml` | Builds and packs the apps for Android, Linux, Windows and macOS, and starts them once. They are attached to the run as artifacts. Can also be started by hand |
| `[release]` | `release.yml` | Builds the apps, starts them once, and puts them into a draft under “Releases”. Its text comes from `CHANGELOG.md` and `.github/install.md` |
| `[penpot]` | `penpot.yml` | Replays the changes that the editor sends to a server with Penpot's own code (2.20.0), see `tool/penpot/check.clj`. Can also be started by hand |

`[skip ci]` skips all of them, as usual on GitHub.

## Releasing

1. Raise the version in `pubspec.yaml`, `lib/ui/theme.dart`, the README and `.github/ISSUE_TEMPLATE/bug_report.yml`, and write a section for it in `CHANGELOG.md`.
2. Push to `main`, start “Release” under “Actions”, and wait for the draft. An empty commit with `[release]` on another branch starts it as well.
3. Sign the app for macOS on a Mac with a Developer ID: download the `.dmg` from the draft, run `bash tool/dmg/build.sh ~/Downloads/punktir-<version>-macos.dmg`, and replace the one in the draft. Running “Release” again would put an unsigned one there.
4. Read the draft under “Releases” and publish it. Only then the tag is created.
