# Using the editor

The editor follows Penpot: same tools, same shortcuts, same rules. Press `?` for all shortcuts, in an open file they are in the left sidebar. A click on a row assigns your own or turns it off.

“Mod” stands for Cmd on macOS and Ctrl everywhere else.

## Selecting and moving

| Input | Effect |
|---|---|
| Click / double-click / Mod + click | select / go one level deeper / select the deepest element directly |
| Rectangle or ellipse without a fill | a click only hits its stroke, inside it reaches what lies behind. Once selected, it can be dragged anywhere within its frame, like every selection |
| Shift while clicking / while dragging | add to the selection / stay on one axis |
| Mod + A | select everything next to the selection, or everything on the page if nothing is selected. Locked and hidden layers are left out |
| Enter / Shift + Enter | select the children / the parent |
| Tab / Shift + Tab | select the next / previous layer on the same level |
| Drag into another board | moves the selection there, in a layout to the position or cell under the pointer |
| Drag a layer in the list | reorder it or move it elsewhere, on tablets after a long press |
| Mod + Up / Down | one step to the front / back, with Shift all the way |
| Drag with Alt | drags a copy |
| Hold Alt and point | distances from the selection to the element under the pointer, or else to its board. Under “Inspect” they are always shown |
| Mod + D | duplicate, repeats the offset of the last copy |
| Arrow keys, with Shift | 1 or 10 units (Settings > Nudge amount). In a flex layout one position further, in a grid one cell |
| Alt + A, H, D / W, V, S | align left, center, right / top, middle, bottom. A single element aligns to its parent |
| Mod + Alt + Shift + H / V | distribute horizontally / vertically |
| Shift + H / Shift + V | flip horizontally / vertically |
| Drag corners and edges | resize, with Shift in proportion, with Alt around the center |
| Drag just outside a corner | rotate, with Shift in steps of 15 degrees, with Mod in steps of 45 |
| K | scale with the content: fonts, strokes, corners, effects and spacing grow by the same factor. The sidebar then shows size, factor and anchor point. K or Escape ends it |
| 1 to 9, 0 | opacity 10 to 90 %, 100 %. Two digits in quick succession are more precise: 4 and 5 give 45 %, 0 twice gives 0 % |
| Mod + G / Shift + G | group / ungroup a group or board |
| Mod + M, with Shift | create a mask, release it |
| Mod + Alt + G | wrap the selection in a board, white on the page, transparent inside a board |
| Alt + N | rename in the layer list |
| Mod + Shift + H / L | hide or show / lock or unlock |
| F | focus mode: shows only the selected layers, on the canvas and in the list. F again brings everything back |
| Delete, Backspace | delete |
| Escape | drop the tool, cancel dragging, clear the selection |
| Right-click, long press | menu with all actions, also in the layer list. “Select layer” lists everything below the pointer, even what is covered. On macOS they are in the menu bar as well, under “Object” and “Text” |

## Drawing

| Input | Effect |
|---|---|
| V, B, R, E, T, P, Shift + C | select, board, rectangle, ellipse, text, path, freehand |
| L / Shift + L | line / arrow: drag, with Shift in steps of 15 degrees. A click creates a line of 100 |
| Drag / click with a tool | draw it / create it in the default size |
| Hover over rectangle or path in the toolbar, long press or tap twice | ellipse, line and arrow, or freehand |
| Puzzle piece in the toolbar | opens the plugins manager |
| Share, at the top right | invites people to the team of the file. Only admins of a team see it |
| Shift + K | insert images (PNG, JPEG, GIF, WebP), or SVG as editable shapes |
| Double-click a selected image, or Enter | crop: drag the frame, move the image underneath, scale it at its corners, nudge it with the arrow keys. Escape, Enter or a click elsewhere ends it. The image stays whole, “Reset crop” is in the context menu |
| Double-click text, or Enter | edit the text. Escape or a click elsewhere ends it. Styles from the sidebar then apply to the marked part |
| Mod + B, I, U, Alt + Shift + 5 | bold, italic, underline, strikethrough, for the selected layers or the marked part |
| Mod + Shift + . / , | larger or smaller by 1 |

## Paths

| Input | Effect |
|---|---|
| Path tool: click / drag | set a point / a point with handles, with Shift in steps of 15 degrees. The path closes at its start, Escape or Enter lets go of the line |
| Double-click a path, or Enter | edit points. A click selects points, lines and handles, with Shift several, a frame does the same. A click near the middle of a line inserts a point, a double-click ends editing |
| Point: Mod / Alt / both | click: corner or curve / delete / delete with its lines. Drag: new handles / duplicate |
| Line: Mod / Alt / both | click: curve or straight / insert a point / delete. Drag: bend / duplicate |
| Handle: Mod / Alt / both | drag: opposite handle keeps the same length / only this one / opposite one keeps its own length. A click deletes it. Without a key, the behavior chosen in the toolbar applies |
| While editing P, M, X, C, J, K, Delete | keep drawing, move, corner, curve, join, separate, delete. Shift + Delete also removes the lines at the point |
| While editing Shift + H, V and Mod + ' | flip, toggle snapping to other points |
| While editing Mod + J | merge several points into one |
| While editing Mod + C, X, V, D | copy, cut, paste, duplicate the selected points. Without an open path, pasting creates a new one |
| With a finger or pen | a double tap on a line inserts a point, on a point it switches between corner and curve. “Done” ends editing |
| Context menu > Flatten | turns shapes and text into a plain path |
| Context menu > Stroke to path | puts the stroke above the shape as a filled path, with dashes, ends and arrow heads, for text as well. For a group, all of them go into a new group |
| Mod + Alt + U, D, I, E | union, difference, intersection, exclude. A single group is converted |

## Colors and styles

| Input | Effect |
|---|---|
| Color field in the sidebar | color picker: field, wheel with complementary color, or sliders for HSB and HSL. Below them the recent colors and those of the page and the libraries. The stops of a gradient can be dragged on the bar and on the canvas, a click on the line adds one |
| Hexagon in the color picker | color tokens of the active sets. As in Penpot, tokens go to the first fill and the first stroke, otherwise the icon is gray |
| I, or the icon in the color picker | eyedropper: picks a color from the canvas, the magnifier shows the pixels underneath. Escape puts it away |
| Alt + P / Alt + T | colors / typographies at the bottom edge. A click colors the fill, with Alt or after a long press the stroke |
| Click a heading in the sidebar | collapses the section |

## Components and libraries

| Input | Effect |
|---|---|
| Mod + K / Shift + K | create a component, turn a component into variants, add another variant / detach a copy |
| Click a component on the left | puts a copy in the middle of the view, dragging places it where you want |
| Tap the name of a copy in the sidebar | swaps it for another component, also in the middle of a component |
| Context menu of a copy > Update main component | takes its changes over into the main component, and so into all other copies |
| Context menu of a copy > Restore main component | brings a deleted main component back. For a variant the entry is called “Restore variant” |
| Context menu of a main component > Create annotation | a short note, 300 characters at most. It is shown in the sidebar and under “Inspect”, for every copy too. Save with the check mark, Mod + Enter or a click elsewhere, Escape discards it |
| Rename a variant in the layer list | sets its values: `Large, Red` in order or `Color=Red` by name |
| Drag a main component into a set / out of it | it becomes a variant / a component of its own |
| Assets > Manage library | add components, colors and typographies of another `.penpot` file. With a new version of that file, everything that uses it follows. For a file on the server, the shared libraries of the team are listed here |
| Assets > + beside Components | turns images and SVG files into components, one each |
| Context menu of a component in the assets | paste, rename, duplicate or delete its main component, group, combine several as variants |
| Button in front of the search | shows only components, colors or typographies |
| Click a color or typography on the left | applies it to the selection, colors with Alt to the stroke. Select several with Mod or Shift. Context menu or long press: rename, edit, duplicate, delete, group |
| Drag an entry on the left onto a group | moves it there, onto the heading of the list out of all groups, onto another entry into a new group |

## Design tokens

| Input | Effect |
|---|---|
| Click a token on the left | applies it to the selection or removes it. The ring in front of it is full if the whole selection has it. The context menu offers every place on its own, plus edit, duplicate, copy the path, delete |
| Button in a number field, or `{` in it | the tokens that fit this field. `{name}` applies one directly. The button on the right of a token in the field detaches it, the value stays |
| Dots in a name | make groups, such as `color.button.border`. The context menu of a group renames, duplicates or deletes all of its tokens. If something refers to them, the editor asks whether it should follow |
| Value of a token | a value, a reference such as `{space.small}`, a formula such as `{space.small} * 2` or a function such as `lighten({color.accent}, 0.2)`. The result is shown right below, or the reason why there is none |
| Checkbox of a set or a group of sets | turns it on and off. A new set is off at first |
| `/` in the name of a set | makes groups. Drag sets and groups to change their order, the last one wins. The context menu adds, renames, duplicates and deletes them |
| Themes > Edit | create, change and delete themes. A theme turns on several sets at once, of each group only one applies |
| Tokens tab > Tools | import tokens as JSON (one file, several, a ZIP or a folder, also from a `.penpot` file) and export them (one file, or one per set in a ZIP). An import replaces all existing tokens |
| Tokens tab > Source | uses the tokens of a library in the document. They can only be edited there, but switched here as well |

## Layouts

| Input | Effect |
|---|---|
| Shift + A, with Mod | flex layout, grid layout for a board or around the selection. Again removes it |
| Double-click an empty spot in a grid, or “Edit grid” | opens the grid on the canvas. Escape, Enter or “Done” closes it |
| Grid: click, Shift + click, Mod + click on cells | select one, everything up to there, add or remove one. Dragging the edge changes the size. The menu merges cells, turns them into an area or a board, and copies whole rows and columns |
| Grid: drag a tab or gap / click a size / drag a size / plus | adjust rows and columns / type a size such as `120`, `50%`, `1fr` or `auto` / reorder, with Mod without the content / append. Context menu on a size: duplicate, insert, delete |

## Guides and snapping

| Input | Effect |
|---|---|
| Mod + Shift + R | show or hide the rulers. They count from the board that holds the selection |
| Drag from a ruler onto the canvas | a guide, attached to the board under the pointer or free. Dragging moves it, back onto the ruler removes it |
| Guide: double-click / right-click / Delete | enter a position / change the color, remove it / delete the guide under the pointer. Hold Mod to reach what lies underneath |
| Mod + ' | show or hide guides, on German keyboards with # |
| Mod + Shift + G, Shift + ', Backslash | toggle snapping to ruler guides, to board guides, to other elements |
| Comma / Shift + Comma | toggle snapping to whole pixels / the pixel grid. The grid shows from 800 % on, its color is in the sidebar when nothing is selected |

## Copy, paste, export

| Input | Effect |
|---|---|
| Mod + C, X, V | copy, cut, paste, also into another file, from Penpot in the browser to here and back. Text from other programs becomes a text layer, an image an image layer at the pointer |
| Mod + C, X, V while typing | text keeps its styles, also between here and Penpot in the browser. Copied text layers can be pasted into a text too. Other programs only bring words and paragraphs, as in Penpot |
| Mod + Shift + V | paste only the words, in the style of the place where they end up. SVG code stays text too. Copied layers replace the selected ones |
| Mod + Alt + C / V | copy only the properties / apply them to the selection: appearance, layout, font and their tokens |
| Context menu > Copy as image, SVG, CSS or text | puts a PNG in double resolution, the code or the words on the clipboard |
| File > Export selection | exports the selection as PNG in double resolution, SVG or PDF. JPEG, WebP, other sizes and name suffixes are under “Export” in the sidebar. Several files come as a ZIP |
| Mod + Shift + E | the export settings of the selection as a list with previews, or those of the whole page. Uncheck what you do not want |
| Main menu > File > Export boards as PDF | all boards of the page, or the selected ones, in one PDF, one page each |
| “Inspect” tab | nothing changes by hand in the meantime, “Done” above the canvas or another tab ends that |
| “Inspect” tab: click a value | copies it as CSS, or the name of its token |

## Prototypes and viewer

| Input | Effect |
|---|---|
| Prototype tab: drag the handle at the right edge | links the selection to the board where you let go. Letting go on empty space removes a link |
| Play button, label above a board | plays the prototype in a tab of its own, as the file is right now. Arrow keys, Space and Enter turn pages, Home starts over, F fits or fills, Shift + F fills the screen, Escape closes |
| G then V, G then C, G then I, G then D | opens the viewer to play, with the comments or to inspect / goes to the dashboard |
| In the viewer: G then C, G then I, G then V | comments, inspect, play. Inspect shows the layers of the board on the left, values and code on the right, and the distances to the element under the pointer |
| In the viewer: click the name of the board or page | shows all boards as pictures / changes the page, only in the viewer |
| In the viewer: F, + and -, Shift + 0, or a click on the zoom | fits the board or fills the window with it, larger, smaller, 100 %. As in Penpot, it begins with 100 % |

## Tabs and windows

Every file, the dashboard and the viewer can have a tab of their own, like Penpot in a browser. The bar shows up as soon as there are two, on macOS and the iPad also as soon as there is a second window.

| Input | Effect |
|---|---|
| Dashboard: Mod + click a file or project, context menu > Open file in a new tab | opens it in a new tab |
| New file, open a file, drag one onto the window | a new tab, if the one in front has a file already |
| Mod + T / Mod + W | new tab / close the tab. Unsaved changes are asked about first. On macOS and the iPad, the last tab closes its window if there is another one |
| Ctrl + Tab, Ctrl + Shift + Tab | next, previous tab |
| Drag a tab, middle click, right click | reorder, close, menu |
| Drag a tab out of the bar, right click > Move tab to a new window | gives the tab a window of its own. Unsaved changes come along, the history stays behind |
| macOS: drag a tab onto the bar of another window, right click > Move tab to another window | the tab goes on there. With its last tab, a window closes |
| Mod + Shift + N | new window |
| Show main component, name of a library | for a file from the server, the library opens in its own tab |

What is open already only comes to the front, on macOS and the iPad also from another window. While a dialog is open in one tab, the others stay usable.

**After a crash** or a power failure, unsaved changes are there again at the next start. While you work, the editor writes them aside a few seconds after every pause, on your own device only. Your file changes when you save it, not before. If the app ends once more while it opens them, it asks before the next attempt.

**Without a connection,** files from a Penpot server that you opened before are still there, see [Penpot server](connections.md#penpot-server).

## View, pages and files

| Input | Effect |
|---|---|
| Mouse wheel, trackpad | pan, with Mod or pinch zoom |
| Space or middle mouse button | move the view |
| Hold Z and click, with Alt | zoom in, zoom out at that spot |
| Shift + 0 / 1 / 2, + / - | 100 % / everything / selection, zoom in / out |
| Alt + L / Alt + I, G then I, G then V | layers / assets, inspect, play the prototype |
| Backslash | show or hide both sidebars. Drag their edge to make them wider |
| Mod + F | search the layers of the page, by name or text. Enter jumps to the next hit. The button in front of the field limits it to boards, groups, masks, components, texts, images or shapes, also without a text |
| Cmd + Alt + F, elsewhere Ctrl + H | find and replace, one by one or all in one step. New text takes the style of the first replaced character |
| Clock at the top right, Ctrl + Alt + H, on macOS Cmd + Y | history: all steps since opening the file, for a file on the server its versions too. A click on a step jumps there, back or forward |
| Alt + Q | clear the history |
| Alt + M | switch the theme: dark, light, same as the system |
| Your account > Settings, on macOS also Punktir > Language | language of the interface and theme |
| Mod + N, O, Z, Shift + Z | new file, open, undo, redo |
| Mod + S / Shift + S | save to the open file / under another name. New files ask for a place the first time |
| Help > Release notes | what is new in this version. The window opens by itself after an update |
| Settings > Updates, Help > Check for updates | Punktir looks for a newer version once a day and points to it in the dashboard. It only asks GitHub which release is the latest. You can turn that off in the settings. On macOS, and on Windows if you have used the installer, “Install” loads the new version while you go on working. It is there after the next start, or with “Restart now” right away, and your files open again. “Install new versions automatically” in the settings does the loading without asking. On Android, “Install” loads it too, and “Install now” hands it to the system, which asks before it replaces the app. With the packages for Linux, new versions come together with the updates of your system. Elsewhere “Download” opens the page of the release. Not on the iPad |
| File > Fonts | shows where the fonts of the file come from and which are missing. Pick your own files here, or choose where fonts are downloaded from. That is also in the settings of the dashboard: from the Penpot server, as in the browser, from Bunny Fonts, from Google, or not at all. What has been downloaded once stays on the device. On the iPad, “Search this device” also looks among the fonts you have installed |
| Text > Font | fonts in the file, of the team, installed on this device, and all of Penpot's. Installed ones are only there for whoever has them: Penpot in the browser shows a substitute. If others need the font, add it to those of the team in the dashboard |
| File > Recent files | the last ten files, in the dashboard under “On this device” the last five |
| Double-click a `.penpot` file in the file manager | opens it as a tab in the window you used last. On Windows and Linux Punktir has to be installed for that |
| Drag a file onto the window | opens a `.penpot` file, places images and SVG at that spot. “Open with” in Finder or Explorer works too |
| Double-click a file name, page or layer | rename it. Context menu of a page: duplicate, delete |
| Pages: drag / Shift or Mod + click | reorder / select several to delete them together. An empty page called “---” is a separator |
| Shift + T | use a board as the thumbnail of the file |

## Tablets

A bar above the canvas stands in for the keyboard:

| Button | Effect |
|---|---|
| Shift, Option, Command (Alt and Ctrl on Android) | stays held until the next tap on it: add to the selection, keep proportions, measure distances, copy while dragging, just like the keys |
| Undo, redo, delete | delete takes the selection, the selected points of a path, or the guide that was tapped last |
| Layers, design | only in narrow windows, where one sidebar at most is open |
| Crossed-out eye | shows or hides both sidebars |
| Pen | only after a pen was used: a single finger moves the canvas and only the pen draws, or both draw |
| Arrows | turns the bar upright or flat. Drag it anywhere by any of its buttons |

| Fingers | Effect |
|---|---|
| One finger | selects, moves and draws |
| Two fingers | pan and zoom |
| Tap with two fingers / three fingers | undo / redo |
| Long press | context menu, in the list of layers it picks up a layer to drag it |
| Long press on a tab | menu when you let go, or drag it along the bar. On the iPad also into another window, or to the edge of the screen for a window of its own |
| Double tap | opens a group or board, edits text and paths |

What you type stays above the on-screen keyboard. A real keyboard works as on the desktop.

**Several windows on the iPad:** File > New window, or drag a tab to the edge of the screen. Its menu does the same: Move tab to a new window. Drop a tab anywhere in another window to go on there, on the bar at the place you choose. They share the login, settings and recent files. A file that is open already comes to the front, also from another window. When you close a window with unsaved work, the next one you open brings it back.

**Menu bar of the iPad:** swipe down from the top edge, or move the pointer there. It has the same menus as on the Mac. With a keyboard, hold Cmd to see the shortcuts.

**Files on the iPad** stay where they are, on the device or in iCloud Drive. Save writes to the same place, without asking again. Tap a `.penpot` file in the Files app and choose the editor, or drag files and images into the editor from an app beside it. Images also come straight from the photo library, those in HEIC become JPEG. Exports go to the share sheet: to other apps, the photos or a device nearby. If iPadOS ends the app in the background, unsaved work is there again at the next start.

**Files on Android** stay where they are too, on the device or in a cloud storage whose app offers its files. Tap a `.penpot` file in the app for files, in a mail or among the downloads, or share it with Punktir. A download from Penpot can end in `.penpot.zip` there, that works as well. Save writes to the same place, a new file and every export ask where to put it. If the other app only lets Punktir read the file, as with an attachment, saving asks too, and the file does not appear among the recent ones. Unsaved work is there again at the next start here as well.

**Fonts on the iPad:** the fonts of iPadOS are always there. The ones you have installed with other apps, listed in Settings > General > Fonts, are only given to an app that asks for them by name. File > Fonts > Search this device does that for the missing ones, and iPadOS may ask you for permission. From then on they come by themselves. The editor does not copy them: if you remove a font from the iPad, it is missing here too. In the list of fonts, only those of iPadOS are under “On this iPad”.

## Comments

Only for files on a server.

| Input | Effect |
|---|---|
| C | comments: a click on the canvas writes a new one, a click on a bubble opens the thread, dragging moves it. `@` mentions someone, Mod + Enter sends. All of them are listed on the right |
| Mod + Shift + C | show or hide the bubbles while editing |
| Alt + Shift + C | link to the page in Penpot, or to the selected boards |
