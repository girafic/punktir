# Continuous integration

GitHub Actions checks every push and every pull request (`check.yml`): format, analysis and all tests. After a push, the findings, the formatted files and pictures of the interface go to the branch `ci-result`. Pull requests from outside may not write there, their findings are in the log.

More runs start on request, by adding a tag to the commit message:

| Tag | Workflow | What happens |
|---|---|---|
| `[live linux]`, `[live windows]`, `[live macos]`, `[live android]` | `live.yml` | Starts the app on a real machine, for Android in the emulator: opens a file, draws, saves, closes, draws everything the renderer can do and runs a plugin (the last two not on Android). The pictures go to `ci-live-…`, to compare them with the pictures `case-….png` from the tests |
| `[packages]` | `live.yml` | Together with `[live linux]` or `[live windows]`: builds the installers, installs them, opens files like the file manager, updates and removes them. On Linux also in containers with other systems. The findings are in `packages.txt` and `distros.txt` on `ci-live-…` |
| `[fonts]` | `live.yml` | Together with `[live linux]`, `[live windows]` or `[live macos]`: only starts the app of `tool/check_fonts.dart`, which lists everything that is installed. The list is in `fonts.txt` |
| `[profile]` | `profile.yml` | Opens the test file with more than 100,000 layers, selects and moves everything, and writes down which functions the time goes to, see `tool/profile.dart`. The result goes to `ci-profile`, with pictures of the screen |
| `[build]` | `build.yml` | Builds and packs the apps for Android, Linux, Windows and macOS (`tool/pack.sh`), starts them once and tries the installers. They are attached to the run as artifacts. Can also be started by hand |
| `[release]` | `release.yml` | Builds the apps, starts them once, and puts them into a draft under “Releases”. Its text comes from `CHANGELOG.md` and `.github/install.md` |
| `[penpot]` | `penpot.yml` | Replays the changes that the editor sends to a server with Penpot's own code (2.20.0), see `tool/penpot/check.clj`. Can also be started by hand |
| `[server]` | `penpot.yml` | Starts a whole Penpot 2.20.0 in Docker, with Penpot's own compose file, and runs the app of `tool/check_server.dart` in it: two editors, live connection, libraries, dashboard, working offline and more. The findings are in `.ci/server.txt` on the branch `ci-penpot` |

`[skip ci]` skips all of them, as usual on GitHub.

## Packages

`tool/pack.sh` puts the finished app into `out/`, one file per way to install it:

- **Windows:** `windows/installer/punktir.iss` is the installer, made with Inno Setup. It installs for one person without an administrator, `/ALLUSERS` does it for everyone and `/VERYSILENT` without a question. While the app runs it holds a mutex, so an update asks to close it first. The app itself can then ask about unsaved changes.
- **Linux:** `linux/packaging/build.sh` makes the `.deb` and the `.rpm` from the same folder. The entry for the menu, the type of the file and the description for app stores are beside it. What the packages need comes from the programs in them, so they are built on the oldest system that is supported.

## Releasing

1. Raise the version in `pubspec.yaml`, `lib/ui/theme.dart`, the README and `.github/ISSUE_TEMPLATE/bug_report.yml`, and write a section for it in `CHANGELOG.md`. The window about it is explained in [CONTRIBUTING.md](../CONTRIBUTING.md#a-new-version).
2. Push to `main`, start “Release” under “Actions”, and wait for the draft. An empty commit with `[release]` on another branch starts it as well.
3. Sign the app for macOS on a Mac with a Developer ID: download the `.dmg` from the draft, run `bash tool/dmg/build.sh ~/Downloads/punktir-<version>-macos.dmg`, and replace the one in the draft. Running “Release” again would put an unsigned one there.
4. Read the draft under “Releases” and publish it. Only then the tag is created.
