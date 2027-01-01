# Changelog

Punktir follows Penpot 2.20.0.

## 0.56.0

- Plugins run on the iPad and on Android tablets now. The puzzle piece in the toolbar or “Plugins” in the main menu opens the plugins manager, as on the desktop. The window of a plugin can be moved and resized with a finger, and stays above the keyboard while you type in it. What a plugin offers for download goes where you choose.
- Screen readers find the buttons beside a text on their own, for example “Open” in the plugins manager.
- Android: Punktir can install new versions itself. “Install” in the dashboard or under Help loads it while you go on working, and with “Install now” Android asks whether to install it. What you had open is there again afterwards. “Load new versions automatically” in the settings does the first part without asking.
- Android: from this version on, all versions have the same key, and new ones install over the old one. Uninstall an older version once before you install this one. Files you saved on the device stay. Save what is open first, and sign in again afterwards.
- Linux: the `.deb` and the `.rpm` add a source of updates. From then on, new versions come together with the other updates of your system, on Debian, Ubuntu, Fedora and openSUSE. Install this version by hand once more.
- All of that is signed, and nothing gets installed with a wrong signature.

## 0.55.0

- Punktir can install new versions itself, on macOS and on Windows if you have used the installer. “Install” in the dashboard or under Help loads it while you go on working. It is there after the next start, or with “Restart now” right away. Your files open again then.
- “Install new versions automatically” in the settings does that without asking. It is off until you turn it on.
- Every update is signed, and Punktir only takes those with the right signature.
- On Linux, on Android and with the ZIP for Windows, “Download” still opens the page of the release.
- Android: `.penpot` files open from other apps, for example from the app for files, a mail or the downloads. You can also share them with Punktir.

## 0.54.0

- Files from a Penpot server open without a connection. The last 20 you opened stay on this device, together with the state of the server they are based on. You go on working, and the header says “Offline”.
- As soon as the server is back, your changes go there, merged with what others have done. That also happens for files you have closed, at the latest when Punktir starts again. As always, Penpot creates a version before that.
- You can close a file and quit without a connection. Before, Punktir insisted on saving first.
- After a crash, unsaved changes to a file on the server go on in that file. Before, they came back as a copy on the device.
- You can turn this off under “Offline” in the settings. Nothing stays on the device if you do not want to stay signed in. Signing out removes the copies, except for changes that the server does not have yet.
- The list of fonts has a group with everything that is installed: “On this Mac”, “On this computer” or “On this iPad”. Penpot does not have that, and in the browser or on a device without the font there is a substitute. The sidebar says so.

## 0.53.0

- There is an installer for Windows. It does not need an administrator, puts Punktir into the Start menu and opens `.penpot` files with a double click.
- There are packages for Linux: `.deb` for Debian, Ubuntu and their relatives, `.rpm` for Fedora and openSUSE. They add Punktir to the menu and open `.penpot` files too.
- On Windows and Linux, a file that you open while Punktir is running becomes a tab in the window you used last, as on macOS. Before, each one got a window of its own.
- Very large selections are much faster. Selecting, dragging and nudging 1,745 boards with 105,872 layers used to stop for about a second with every step. If most of the page moves, it is no longer drawn anew for that. The sidebar now looks at such a selection a little at a time, so texts and selected colors appear a moment later.
- No file gets lost if you open several while the first one is still loading.
- The ZIP for Windows and the archive for Linux are still there, for those who do not want to install anything.

## 0.52.0

- Punktir tells you when there is a new version. It asks GitHub once a day, and you can turn that off in the settings.
- After an update, a window shows what is new. You can open it again under Help > Release notes.

## 0.51.0

- If the app or the computer crashes on macOS, Windows or Linux, your unsaved changes are there again at the next start. Tablets could do that already.
- Copied text keeps its styles, within a file, between files and between Punktir and Penpot in the browser. Text layers can be pasted into a text as well. Mod + Shift + V still only brings the words.
- The app no longer asks Google for fonts on its own. You choose the source under “Fonts” in the settings: the Penpot server you are signed in to, Bunny Fonts, Google, or nothing at all. Without a choice it is the Penpot server, and Bunny Fonts if there is none.
- Text from websites and other programs comes with its paragraphs, and tables with their columns.

## 0.50.1

Large files run more smoothly:

- The first movement after opening one no longer stutters for up to a second.
- While a large page is drawn for the first time, it is no longer shown in the wrong place.
- Zooming out after a change stays smooth.

## 0.50.0

The first public release. Punktir is a native editor for `.penpot` files: it works offline on your device, or connected to a Penpot server, on macOS, Windows, Linux and Android tablets. Penpot plugins run on macOS, Windows and Linux.

It is young. Keep a backup of files that matter to you, and please [report](https://github.com/girafic/punktir/issues/new/choose) what goes wrong. What is still missing is listed under [Known limits](https://github.com/girafic/punktir#known-limits).
