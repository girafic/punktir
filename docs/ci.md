# Continuous integration

GitHub Actions checks every push and every pull request (`check.yml`): format, analysis and all tests. After a push, the findings, the formatted files and pictures of the interface go to the branch `ci-result`. Pull requests from outside may not write there, their findings are in the log.

More runs start on request, by adding a tag to the commit message:

| Tag | Workflow | What happens |
|---|---|---|
| `[live linux]`, `[live windows]`, `[live macos]` | `live.yml` | Starts the app on a real machine: opens a file, draws, saves, closes, and draws everything the renderer can do. The pictures go to `ci-live-…`, to compare them with the pictures `case-….png` from the tests |
| `[build]` | `build.yml` | Builds the apps for Android, Linux, Windows and macOS. They are attached to the run as artifacts. Can also be started by hand |
| `[penpot]` | `penpot.yml` | Replays the changes that the editor sends to a server with Penpot's own code (2.20.0), see `tool/penpot/check.clj`. Can also be started by hand |

`[skip ci]` skips all of them, as usual on GitHub.
