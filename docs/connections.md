# Penpot server, plugins and AI connection

## Penpot server

Without an open file, the editor shows a dashboard like Penpot's, for design.penpot.app or your own server. The icon at the top left leads back there from a file. “File” in the main menu puts the open document on the server.

- **Logging in** works with email and password as in the browser, or with an access token that you create in Penpot under “Integrations” in your account. If you log in to Penpot with Google or GitHub, you need the token. On your own server, `PENPOT_FLAGS` has to contain `enable-access-tokens` for that.
- Password and token only go to the address you enter. Without encryption (http) this only works on your own computer and in the local network.
- If you stay logged in, the sessions and tokens are stored as `penpot-server.json` in the app's data folder, unencrypted and readable only by your user account. On the iPad they are in the keychain. The password is never stored. “Logout” deletes the entry and ends the session on the server too.
- **Several accounts**, on the same server or on different ones, can be logged in at once. The menu at the bottom left of the dashboard adds them and switches between them. Every tab has its own account: an open file stays with the one it was opened with, and new tabs begin with the one of the tab in front. Logging out only affects the account of the tab. This is not in Penpot, a browser only knows one per server.
- **Dashboard:** switch teams, search, projects and drafts, shared libraries, pinned projects and the trash. Projects and files can be created, renamed, duplicated, moved, deleted and restored, files also imported, downloaded and published as a library. A double-click opens a file, on tablets a tap. Large files can take a while, Esc or “Cancel” leads back. Select several with Shift and drag them onto a project. “On this device” works without a server.
- **Teams** are created and renamed in the menu at the top left. It also holds the members with their roles, invitations and the numbers of the team. Inviting, sending again, withdrawing and copying the link work as in Penpot, the server sends the emails. Leaving and deleting ask first, and the owner of a team has to hand it over.
- **Viewers** of a team only see and inspect its files, as in Penpot. If someone changes their role, this applies at once in an open file.
- **Your account** opens from the menu at the bottom left: name, picture and email address, password, notifications, settings and access tokens. You can only change the password if you are logged in with email and password. A new access token is shown only once.
- **Importing files** works with several at once, from the menu of a project or by dropping them onto it. The editor checks them first. If a file used a library that exists more than once in the team, it asks which one to connect, as Penpot does.
- **Team fonts** are loaded from the server as soon as a text needs them and stay on the device. The dashboard lists them under “Fonts”, where they can be uploaded (TTF, OTF, WOFF, WOFF2), renamed, downloaded and deleted.
- **Working together** needs email and password: the top right shows who has the file open, the cursors of the others move on the canvas with their names, and changes appear at once. With an access token, changes arrive after a few seconds and there are no cursors.
- **Saving changes the file on the server.** Only the differences are sent, just as Penpot does in the browser. Before the first time, the editor asks and creates the version “Before the changes in the editor” in Penpot, so you can go back. After that it saves by itself, like Penpot. “Save automatically” in the “File” menu turns this off.
- This includes design tokens with sets, themes and the choice of the library they come from. If the server does not separate tokens from their status yet (`0027-separate-tokens-status`), tokens can only be saved as a new file.
- **If two people changed the same property,** your version wins, and the editor tells you where that happened. Everything else is merged, and undo only takes back your own changes. Without automatic saving, the editor asks first.
- **Without a connection,** the last 20 files you opened from a server open all the same: they are under “On this device” in the dashboard, and in its place if the server cannot be reached. The header of the file says “Offline”. Go on working, close the file or quit, your changes wait on this device. As soon as the server is back, the editor first gets what others have done, merges it with yours as above, and then saves. Files you have closed are sent too, without opening them. If the editor may not save by itself or a shared library is affected, open the file to decide. Comments, versions, share links and everything else in the dashboard need the server.
- **What stays on the device** are copies of these files in the folder `offline` of the app's data folder, unencrypted and readable only by your user account, together at most about 500 MB. If you do not stay logged in, there are none. Logging out removes them, except for changes that the server does not have yet: those wait for the next login with the same account. “Offline” in the settings turns it off and removes the copies.
- **Versions** are part of the history (clock at the top right), next to the steps since opening under “Actions”. You can keep the current state, name, lock and delete versions, pin those that were saved automatically, look at each one in a preview and restore it. Restoring applies to everyone, and the state before it stays in Penpot as an automatically saved version.
- **Share links** are created with “Share” in the prototype viewer, as in Penpot: for some or all pages, with a choice of who may comment and see the code. Anyone who knows the link sees the prototype, even without an account.
- **Comments** can be read, written, answered, edited, moved, resolved and deleted. They are in Penpot at once, without saving. In the prototype viewer, the speech bubble at the top switches to comments and shows those of the current board.
- **Shared libraries** of the team are linked and unlinked under “Assets > Libraries”, and the open file can be published itself. As in Penpot, both take effect at once. If someone changes something the file uses, the editor tells you and takes it over if you want. With email and password the message comes at once, with an access token after half a minute at the latest.
- **A copy can change its main component** even if that one lives in a shared library. The editor asks first and saves both files, the library before the file. The version “Before the changes in the editor” is created there too.
- “Save on the server” and “Save as a new file on the server” use Penpot's import. Libraries in the package are created anew as well. You then continue in the new file, history included.
- “Save a copy on this device” writes a `.penpot` file. The open file remains the one on the server.

`tool/check_server.dart` tests all of this against a real Penpot in your own network, or in Docker on GitHub (see [ci.md](ci.md)): it creates a demo account, edits copies of the demo file, also with two editors and a live connection, comments, saves, reloads and compares.

A package can contain several files. The document comes first in the page list, the pages of its libraries follow with their names in front.

## Plugins

“Plugins > Plugins manager” in the main menu (Ctrl + Alt + P, on macOS ⌥⌘P) installs the same plugins as Penpot. Enter the address of their manifest, check what the plugin may do, and agree. The [PenpotHub](https://penpot.app/penpothub/plugins) has a selection.

- Plugins run on every system. Their pages are shown by what it has for that: WebKit on macOS and the iPad, WebView2, WebKitGTK, or WebView on Android. If it is missing, the window of the plugin says so.
- On a tablet, drag the title to move the window and the lower right corner to resize it. While you type in the page, the window stays above the keyboard.
- If a plugin may offer files for download, the app on a tablet asks where to put them, as with an export.
- Installed plugins are listed in the “Plugins” menu. One runs at a time. Starting another one or opening another file ends it.
- Before opening a plugin, the editor checks whether its manifest has changed, and asks again if so. Without a connection to its server, a plugin therefore cannot be opened.
- Plugins work in files on your device too. As usual, comments, versions and shared libraries only exist on the server.
- What a plugin stores with layers, pages, colors or the file is there in Penpot as well.
- The list is stored as `plugins.json` in the app's data folder and only applies to this device.

## AI connection (MCP)

On the desktop, “MCP server” in the main menu opens the connection. Once it has been turned on, “MCP” in the toolbar shows whether it is on, and turns it off and on again. Once turned on, the editor listens on `http://127.0.0.1:41414/mcp`, and “Copy command for Claude Code” puts the matching `claude mcp add` command on the clipboard. Other clients need the address and the header `Authorization: Bearer …` from it.

- 23 tools: read the document, layers and library, search, look at a picture, output CSS, HTML or SVG, create, insert SVG, change, move, group, combine, convert strokes to paths, create, switch, swap, detach, push back, restore and annotate components and variants, manage and apply colors and typographies, create, change and apply design tokens, link prototypes, align, delete, undo.
- Every call is one step in the history and follows the same rules as working by hand. If it fails, the page stays as it was.
- Only you can save.
- The server is off after every start. It only accepts requests from your own computer with the key and turns web pages away. “Renew key” locks out old connections. The key is stored as `mcp-token` in the app's data folder.
- Protocol: 2026-07-28 and the versions before it back to 2025-03-26, tested with the official TypeScript SDKs 1.x and 2.x.
