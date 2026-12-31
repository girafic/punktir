# How it works

```
lib/format/    read and write .penpot files (binfile-v3), fonts, clipboard
lib/model/     shape, page, paths, fills, text
lib/geometry/  Bézier curves: intersect, combine, smooth
lib/render/    CanvasRenderer (interface) and DartUiRenderer
lib/editor/    selection, undo, hit testing, resizing, rotation, layout, reordering, duplication, text edits
lib/spec/      CSS, HTML and SVG from shapes, export
lib/pdf/       write PDF files, embed fonts
lib/mcp/       server for AI tools
lib/l10n/      language of the interface
lib/plugins/   run Penpot plugins, api/ holds their interface
lib/ui/        shell, headers, rulers, canvas, text editor, layers, sidebar, theme
lib/online/    connection to the Penpot server, saving, merging, live connection, comments
lib/platform/  file dialogs, network
native/        QuickJS for plugins, HarfBuzz for text, and the few functions Dart uses to talk to them. CMakeLists.txt builds a library from it for Windows, Linux and Android, on Apple devices the Xcode project compiles it into the app
tool/          demo file, color tokens, platform setup, checks
```

Penpot 2.20.0 is the reference for everything below. File names ending in `.cljs`, `.cljc` and `.rs` belong to Penpot.

## Principles

**The JSON is the source of truth.** `Shape` wraps the raw map and reads values only when needed. Unknown attributes survive every change, and untouched shapes are written back byte for byte.

**Large files.** `PenpotPackage` reads the shapes in several isolates. `JsonReader` keeps names and values that repeat only once, which halves the memory. An untouched shape remembers its compressed entry (`Shape.entry`), so saving copies it without unpacking anything. A shape that was only moved refers to its earlier state (`Shape.form`) and gets its own JSON when somebody asks for it, so dragging a board with thousands of shapes hardly costs anything. `tool/check_speed.dart` measures all of this with real files.

**Better to refuse than to write something wrong.** What the editor cannot write the way Penpot does, it leaves alone and says why, for example when it comes to the structure of component copies.

**One way into the history.** Every change ends in `EditorController._record`. A step holds all pages before and after it, plus the entries of the package that changed. What the step was about is not stored: `history.dart` compares both states when the history list shows it.

**The interface follows Penpot's style sheets.** Sizes, spacing, font sizes and colors come from the SCSS files and the picture of the interface in Penpot's documentation, the labels from Penpot's translations. The building blocks are in `ui/controls.dart` and `ui/theme.dart`: fields 32 points high, headings and buttons in capitals, icons of 12 in lists and fields (`PpIcon.small`), 16 in buttons. Different on purpose: there is no Penpot logo. On macOS, Cmd + Y opens the history, because Penpot's shortcut hides the other programs there.

## Rendering

**The renderer can be replaced.** The editor only knows `CanvasRenderer`. A Rust variant could provide a `Texture` widget there.

**Cache.** Every child of the page root is recorded as a `ui.Picture`, and so is everything in it that consists of several shapes (`PieceCache`). Panning and zooming only replay them, and a change only records again what the shape is in. Whatever moves as a whole keeps its picture, and frosted glass keeps its background as long as nothing changes there. While a selection with hundreds of shapes is being dragged, the page itself is not worked out either: `PageGlide` only remembers how far, and moves a shape when somebody asks for it. Let go on the page or in an ordinary board, it stays that way, and so does a step with the arrow keys: nothing else can follow there, so nothing is worked out at all. In a layout, a group or a component, the step is worked out once at the end. The same goes for the way through other boards: when the selection gets into one, the page is worked out with it in there, in a layout once for every place, and from then on it only moves along. If that is most of the page, the tiles move along too, because it looks as if someone had only moved the view. Then only what stays behind is drawn anew. As soon as something else would follow, such as a group, every step is worked out as usual.

**Heavy pages come from tiles.** Replaying is still too slow when thousands of shapes with shadows and frosted glass are visible at once. `TilePolicy` watches how long the screen takes. If that is too long, `TileCache` takes over, like Penpot's own renderer: finished images of 512 pixels, made while nothing moves. While zooming, the old ones are scaled. What has changed since a tile was made is drawn directly on top, so an edit is always visible at once. Up close there is less to draw, there the page is drawn directly again if that is fast enough. Pages that are fast anyway never get tiles. A board with hundreds of shapes is an image of its own while it is being dragged. `tool/check_tiles.dart` compares all of this with direct drawing on real files: except for a board that is being dragged, less than 0.1 % of the pixels differ visibly.

**Checked on real graphics hardware.** `flutter test` draws with Skia, the app uses Impeller on all three desktop systems. Across 27 comparison pictures, at most 0.004 % of the pixels differ, apart from the smoothing at edges. One bug in Impeller is worked around: with OpenGL, so on Linux and Windows, gradients with three or more colors would otherwise be in the wrong place (`fineStops` in `paints.dart`).

**Gradients count in fractions of the box,** across their direction too, like `shapes/gradients.cljs` and `objectBoundingBox` in SVG. In a wide box, the colors of a slanted gradient therefore run at an angle to its line. Penpot's new WebGL renderer still calculates this differently, the default in 2.20 is the older one. Checked against Penpot's exporter: `tool/check_server.dart` lets it draw the templates from `test/svg`.

**Frosted glass.** `dart:ui` cannot read what has already been drawn. For the background blur, `ShapePainter` therefore draws everything below the shape on the same level once more, blurred and clipped to the outline. SVG and PDF do the same, checked against Chromium and Poppler: at most 0.5 % visibly different pixels. If more than two of these areas overlap, the lower ones stay sharp in the background. In an SVG without an opaque area behind it, the sharp version shines through transparent spots.

**Fonts arrive when a text needs them.** `assets/gfonts.txt` lists the 1,910 Google Fonts that Penpot offers, one line per name with its styles as a bit mask. Only Work Sans, Roboto Mono and Source Sans Pro are included. Every piece of text that is drawn reports its style to `FontRequests`, and `platform/font_store.dart` gets it: from your own files, from the Penpot team, from the folder of the last time or from the chosen `FontSource`. When a file opens, it also asks for all pages at once, so nothing is missing offline later. If a text is changed before its font has arrived, `refitTexts` measures it again afterwards, in the same step of the history. WOFF2 files of your own are unpacked by `format/woff2.dart` with a Brotli decoder in Dart, compared with fontTools on 78 fonts. If a font is missing, the sidebar says so, and the canvas shows Work Sans. Characters that the chosen font lacks come from the same Noto fonts as in Penpot, `editor/fallback_fonts.dart` has its table of scripts. Only emoji come from the system.

**Fonts do not need Google.** `platform/font_sources.dart` knows three sources. A Penpot server passes on the files of Google under `internal/gfonts/font/`, that is how the browser gets them. Their places are in `assets/gfont-files.txt`, made from Penpot's own list by `tool/gen_font_files.py`. Bunny Fonts has the interface of Google, but one WOFF file per script. The engine only looks in one file per family and style, so the Latin one stands for the family, and `LoadedFonts.partsFor` puts the others behind it for the texts that need them. Google itself does not get a browser name and therefore sends whole TTF files instead of split WOFF2.

**Fonts of the device.** The canvas draws with them right away, but paths and PDFs need their files. On the desktop and Android `platform/system_fonts.dart` finds these in the usual folders. iPadOS has no such folders, so `ios/Runner/InstalledFonts.swift` hands out the tables of a font, and `FontFile.assemble` puts them together again. Fonts installed by other apps need the permission in `Runner.entitlements` and a request by name (`CTFontManagerRequestFonts`), which is valid until the app ends. `FontStore` therefore remembers the names, never the files, and only repeats requests that worked before, because iPadOS shows a dialog for every name it does not know.

**Installed fonts in the list.** Penpot has nothing like it, a browser does not tell what is installed. They get a `fontId` that starts with `device-`. For Penpot that is an unknown font, like a deleted one of the team, so it draws a substitute. The Mac is asked for its fonts, because programs such as Adobe Fonts provide theirs from anywhere. It uses the same Swift file as the iPad. The other systems read the names and weights from the files, without loading them whole. That only happens once a text is selected, and `FontCatalog` leaves out what Penpot offers anyway.

## Geometry

**Boolean shapes are calculated here.** `geometry/combine.dart` splits all edges where they cross and keeps what has the area on exactly one side. The method differs from Penpot's, the result does not: compared with the 31 boolean shapes of four real files and with 6,000 random combinations. `bools.dart` recalculates after every change to a part, before the layout.

**Strokes to areas.** Penpot asks Skia for this, but `dart:ui` does not give away the outline of a line. `geometry/stroke_outline.dart` calculates it: parallels to every curve, joins, caps and dashes. `combine.dart` then unites everything into one clean edge. Checked on 120 random curves against the distance to the line and on 61 shapes against the drawn picture. Solid strokes differ in at most 12 of more than 10,000 pixels. Along curves, dashes sit slightly differently than on the canvas, because Skia measures less precisely there.

**Text to paths.** `dart:ui` tells where a character is, but not what it looks like. `format/glyph_outlines.dart` therefore reads the outline from the font file, for TrueType and PostScript. Which glyphs a text consists of is worked out by `render/glyph_layout.dart` with HarfBuzz (`native/pp_text.cpp`), the library that Skia uses on the canvas: for whole paragraphs, split by script and direction in the same way, and with the same order of fallback fonts. The place still comes from the canvas, so nothing adds up over a line. Where the native code is missing, `render/simple_shaper.dart` only knows ligatures. For a font of the system, `platform/system_fonts.dart` looks for its file. Baseline, underline, and synthetic bold and italic follow Skia. From this, `editor/text_outline.dart` builds the outline and the area of the stroke, like Penpot's `text_paths.rs`. Compared with the picture on the canvas in 17 cases and for twelve strokes: at most one in a thousand pixels is off by more than a quarter of a point.

**Editing paths.** `NodePath` is a path as points with handles, `PathEditor` remembers where the pen is and what is selected. What gets written is always the SVG string that Penpot expects.

**Snapping follows `snap.cljs`.** `snapping.dart` collects the targets once per drag: corners and centers of the neighbors in the same board, guides and equal distances. Targets catch within 10 pixels, distances within 20. Unlike in Penpot, the nearest target always wins.

**Whole pixels follow `pixel_precision.cljc`.** While dragging, every element of the selection lands on whole units on its own, with its width, height and top left corner. For rotated elements the frame around them counts. Arrow keys, rotating, flipping and number fields do not round.

**Guides** from the rulers are stored in `guides` of the page, those of a board in its `grids` (`model/guide.dart`, calculated like `geom/grid.cljc`). What belongs to a board moves with it.

## Layout

**Resizing works like in Penpot.** `resize.dart` reproduces the constraints from `constraints.cljc`. `test/constraints_fixture.json` holds 100 cases from a literal port of the original.

**Scaling with the content.** `scale_content.dart` follows Penpot's `apply-scale-content` and only converts what grows there too. `resizeShapes` gets the factor as well, constraints do not count then. `ui/measures.dart` draws the distances like `measurements.cljs`.

**Flex.** `flex_layout.dart` is the pure calculation without access to the page. `test/flex_fixture.json` holds 120 cases from a literal port of `flex_layout/*.cljc`. `reflow.dart` compares the page before and after a change and only rearranges the boards that are affected, from the inside out. Every change in `EditorController` goes through it. Untouched boards stay as they are in the file.

**Grid.** `grid_layout.dart` calculates columns, rows and positions, `test/grid_fixture.json` holds 120 cases from a literal port of `grid_layout/*.cljc`. `grid_cells.dart` assigns the children to cells: `GridPlan` is a working copy of the grid, `assignCells` runs before every `reflow` and keeps children, cells and layer list together. `grid_editor.dart` is the mode on the canvas after `grid_layout/editor.cljs` and `shape_layout.cljs`, `ui/grid_overlay.dart` draws it and tells what is under the pointer. Two differences: “Create area” really creates an area for a single cell, while Penpot only pins it, and a named area stays one when you make it larger.

**Reordering follows `generate-relocate`.** `structure.dart` sets parent, board, constraints, `componentRoot` and layout attributes like Penpot. `relocateBlocker` gives the reason if something is not possible.

**Duplicating follows `generate-duplicate-changes`.** A main component becomes a linked copy, links within the selection point to the copies, flows and guides come along.

## Components

**Copies follow their main component.** `sync.dart` follows `generate-sync-shape-direct`: copies take over everything except what is in their `touched`, on all pages and through nested components, in the same step of the history. Unlike Penpot, the editor only passes on what has just changed in the main component. Inconsistent copies from old files therefore do not jump. Checked with random changes to main components and an independent comparison. `components.dart` creates, renames, deletes and detaches.

**Variants stay consistent.** In Penpot, name, properties and membership are stored twice, at the shape and in the library. `settleVariants` in `variants.dart` updates both after every change, no matter whether someone moves a variant, renames it, copies it or dissolves its set. `swap.dart` switches copies and keeps their own changes where the two variants are alike. Checked with random changes against the rules in Penpot's `validate.cljc`.

**Swapping** takes the same path as switching a variant (`swap_editor.dart`), only without keeping changes, like `component-multi-swap`. Inside a component, the new copy remembers in `touched` which part it stands for, otherwise the next sync would bring the old one back.

**The way back.** `main_update.dart` transfers the changes of a copy to its main component, like `generate-sync-shape-inverse`: appearance, text, layout, new, deleted and reordered layers, swapped parts. The normal sync to all other copies follows. Checked with random changes, in flex and grid layouts too: afterwards the main component equals the copy, and every copy meets Penpot's rules. `restoreComponent` in `components.dart` brings back deleted main components, which Penpot keeps in the file for that purpose.

**The library takes effect at once.** `library_editor.dart` creates and sorts colors and typographies, `library_sync.dart` passes changes on to everything that refers to them, on all pages in one step. Deleting only removes the reference, the appearance stays. `shape_colors.dart` brings the colors of fill, stroke, shadow, guides and text into one form for that.

**Libraries of other files** are in the same package, as in an export from Penpot. `library_files.dart` adds them or replaces their version. Like `sync-file`, this syncs copies completely, not only what changed, while their own changes (`touched`) stay. The file is then written so that Penpot takes the link over when importing.

**Pasting between files.** `editor/transfer.dart` takes images along and turns main components into new ones. Copies whose component does not exist in the target are detached. Penpot leaves them linked, but then to nothing. The editor does not recalculate copied layouts, otherwise the text would shift as soon as a font is missing.

## Design tokens

**Tokens take effect at once.** `model/tokens.dart` reads and changes `tokens.json` with its sets and themes, `token_values.dart` resolves references, formulas and units, `token_apply.dart` sets the values. A changed token or another theme reaches all shapes on all pages in one step. Only what has just changed is passed on. Checked with Penpot's own sample file: all resolved values match those Penpot wrote to the shapes.

**Functions in tokens.** `token_formula.dart` calculates like [Tokenscript](https://github.com/penpot/tokenscript-interpreter), which Penpot uses for this: `lighten`, `darken`, `saturate`, `desaturate`, `mix`, `invert`, `rgba({color}, 0.5)`, plus `round`, `min`, `max`, `pow` and the other math functions. Colors are only rounded at the end. Checked against values calculated in JavaScript with the formulas from Penpot's scripts. Two peculiarities are kept: a translucent color becomes opaque, and `mix()` shifts the hue when mixing with white, gray or black, because their arbitrary hue counts too. With gray, the result can therefore differ slightly from Penpot. In Penpot itself, Tokenscript is currently only on with the flag `enable-tokenscript`, otherwise it shows such tokens as invalid.

**Token files.** `format/token_files.dart` reads what Penpot reads: DTCG in the old and the new version, the files of Tokens Studio, references by `$ref` and `$extends`. Colors from other color spaces become hex. What Penpot does not know, such as gradients, is left out, and a dialog lists it. If a file does not say what is active, all sets or the first theme of every group are on. In Penpot everything would be off.

**Tokens from a library.** In newer versions of Penpot, a file can use the tokens of a linked library, and `tokens-status.json` stores for each file which themes and sets are active. `token_store.dart` reads and writes both. If a token changes on a page of the library, all files in the document that use it get the change.

**Tokens let go.** Changing a value by hand separates it from its design token, as in Penpot. `tokens.dart` compares the page before and after the change for this. What `reflow.dart` calculates afterwards does not count.

## Text, color, images, SVG

**Text keeps its styles.** `editContent` compares old and new text and only replaces the changed part of the text tree. `formatContent` sets styles for the whole text or a marked part. Canvas and text editor share `spanStyle`.

**Sidebars.** Every section follows the file of the same name under `ui/workspace/sidebar/`. `SelectionKind` says whether a section is about one layer, a group or several, its title and values depend on that: for fills, strokes and text a group stands for its content, as with `type->read-mode`. `ui/number_field.dart` is `numeric-input-wrapper*`: a field that gets `NumberTokens` shows the token that sets its value, offers the ones that fit and applies them when a brace is typed. `ui/tooltip.dart` places the labels of all buttons, only the innermost element under the mouse shows one. Which texts and colors there are takes a look at every layer in the selection. `ui/selection_survey.dart` does that in one go for up to 2,000 of them, and otherwise in slices of five milliseconds between the frames, as soon as the selection has come to rest. While so many layers are dragged, only position and size are brought up to date.

**Tokens tab.** `ui/token_panel.dart` holds source, themes, sets and tokens, `token_sets.dart` the tree of sets that the dialog for themes uses as well, `token_pill.dart` a single token and `token_menu.dart` its context menu. `TokenUsage` counts once per build what is attached to the selection, otherwise every token would go through all layers. A set belongs to a group through the slashes in its name; `TokenLibrary` keeps the sets of a group together, because Penpot stores them as a tree.

**Color picker.** `ui/color_picker.dart` puts it together: `color_sliders.dart` draws the three tabs and holds the color as `PickedColor`, so hue and saturation do not get lost with black and gray. `color_swatches.dart` shows libraries, `color_tokens.dart` the tokens and the row in the sidebar. `paint_picker.dart` adds gradient and image, the color then belongs to the selected stop. While it is open, `GradientEditor` shows the same stops, start, end and width as handles on the canvas, and the color picker lets clicks through to them.

**Cropping does not change the image.** The file only says where it lies in relation to the shape (`fillImage.transform`). Penpot draws this, but has no controls for it.

**Inserting SVG.** What Penpot can do itself becomes just that: shapes, gradients, shadows, masks, text. The rest stays an SVG attribute at the shape, as in Penpot's own import, with its nodes in `svgDefs`: repeated and shifted gradients, patterns, dash arrays and luminance masks. `model/svg_paint.dart` reads this for canvas, SVG and PDF. Checked against resvg. Images that are only linked are loaded by `platform/linked_images.dart` and become part of the file. Like Penpot's server, it asks no addresses in the local network, because the SVG can come from anyone.

**The clipboard works like in the browser.** Penpot stores copied shapes as Transit text, a notation from the Clojure world. `penpot_clipboard.dart` reads it, `penpot_clipboard_writer.dart` writes it: from the JSON of the file, where almost everything is text, it makes IDs, keywords, points and outlines again. Old values that Penpot would refuse are brought into today's form. Checked with `check-shape` from Penpot's own package `@penpot/library`: all 13,827 shapes from 85 pages of public files are valid there. `shape_props.dart` transfers properties like `extract-props` and `patch-props`.

**Copied text carries its styles in HTML.** Penpot hides the text tree as Transit in the attribute `data-penpot-text` of an empty span, because browsers keep that. `writePenpotText` and `readPenpotText` do the same, and `editor/styled_text.dart` leaves out what the open file cannot reach. `platform/text_clipboard.dart` puts words and HTML on the clipboard through the launchers, as Flutter only knows plain text. `format/html_text.dart` reads the words and paragraphs of other programs.

## Code and export

**Code from the design.** `spec/css.dart` follows `style_css*.cljs`, `spec/html.dart` adds the skeleton. What CSS cannot draw, such as paths, masks or outer strokes, is in the HTML as SVG. `spec/svg_export.dart` goes through the same order as `ShapePainter`. Compared with the picture of the canvas in Chromium. Unlike in Penpot, the selected element is part of the page flow instead of sitting at its place on the canvas, and defaults that apply in CSS anyway are left out.

**PDF without a browser.** Penpot prints its PDFs with Chromium, here `pdf/svg_to_pdf.dart` writes them: from the SVG of `spec/svg_export.dart`, which for this purpose names the font file and the place of every glyph and replaces filters with images. Areas, lines, gradients, masks and text stay vectors, embedded fonts only contain the characters that are used, JPEG goes in unchanged. Glyphs that are not simply one character, such as ligatures or accents, carry their text along (`ActualText`), so copying gives back what was typed. Checked on 89 boards from public Penpot files: drawn with PDFium, the library behind Chrome, at most 1.3 % of the pixels visibly differ from the canvas, all of them edges of text.

**Prototypes follow `interactions.cljc`.** `model/interaction.dart` knows triggers, actions and transitions, `prototype_editor.dart` creates links and flows, `prototype_player.dart` plays them without drawing anything. The view in `ui/prototype_viewer.dart` only moves what the player reports.

**Focus mode only filters the view.** `EditorController.shownPage` is the page with the focused shapes as the only children of the root. Canvas and layer list draw, hit and list that one. Changes always go to the whole page.

## Server

**Saving means sending differences.** `online/file_changes.dart` compares the state from the server with the one in the editor and turns it into the same changes Penpot sends in the browser, `token_changes.dart` does it for design tokens. Their IDs are not part of the export, so they are fetched from the server before saving.

**Merging has three sides.** `online/file_merge.dart` knows the common starting point, the new state from the server and your own, and compares every property. If both changed the same one, yours wins. Position and size only go together, and what is deleted stays deleted. The history converts every step to the new state, so undo only takes back your own changes.

**Live through Penpot's WebSocket.** `online/live_room.dart` listens on `ws/notifications`: who is there, where the cursors are, what others save. Penpot only allows this with a session, not with an access token. `change_replay.dart` applies the changes of others like `process-changes`, as far as they come up all the time while drawing. For everything else, such as new components and tokens, `live_sync.dart` loads the file again. Both then go through merging, which waits while you are dragging or typing.

**Without the server.** `platform/offline_files.dart` keeps a folder per file and account: the state of the server as a package, the changes that it does not have yet as a second one, and `about.json` with everything else that `RemoteDocument` knows, such as the revision and which images have been uploaded. That file is written last and names the other two, so there is always something that fits together. `RemoteDocument.kept` goes on from there, and the rest is the same as with a connection: `LiveSync` notices that the server is back, gets the news through `FileMerge` and saves. It never saves before it knows the news, because the state here can be from long ago. For files that nobody has open, `platform/offline_sender.dart` does the same every half a minute, as long as there is something to send. If two windows do it at once, nothing happens twice: identifiers are the same, and the second one finds no differences.

**Dashboard.** `online/dashboard_desk.dart` follows `data/dashboard.cljs`, `ui/dashboard.dart` the views under `ui/dashboard/`. It is shown as long as no document is open in `EditorController`. If the server has no current thumbnail of a file, Penpot draws one and stores it there. The editor draws it too (`online/thumbnails.dart`), but keeps it to itself: looking at something should not change anything on the server.

**Versions.** `online/version_desk.dart` follows `data/workspace/versions.cljs`. There is no export of an old version. For the preview, `online/versions.dart` therefore reads the answer in Transit, where every shape is packed once more in the short notation (`expandTransit`), and fetches images that are no longer in the file. `ui/version_viewer.dart` shows this with its own `EditorController`, which may only read (`isReadOnly`), and does not touch the open file.

**Shared libraries.** Only the server knows who uses which library. `online/library_desk.dart` asks it and links or unlinks. The package always holds the current state of the library. `editor/library_update.dart` brings the file up to date when the user wants it, by the rules of `sync-file` and without knowing the old state. For other files to learn about a changed main component, it gets a new timestamp when saving. In Penpot the browser does this, not the server. If a copy gives its appearance back to a main component there, `RemoteDocument` saves the library first and then the file, each with its own state. If that was not clear from the command, the editor asks before saving.

**Comments are not part of the file.** `online/comment_desk.dart` fetches them separately and asks again every 15 seconds. At a board they move with it, and the editor sends the new position along when saving.

## Plugins

**Plugins run apart from the app.** Their code lives in its own QuickJS (`native/pp_js.c`, `plugins/js_engine.dart`) without access to files or network. `assets/plugins/penpot.js` builds the `penpot` object there. Every access to it goes to `PluginApi` as JSON and is answered at once. What a plugin changes in one go is one step in the history. `fetch` follows the rules of a browser: what another server does not share with others, the plugin does not get to see. The window shows a web page, which only talks to the code through messages. On macOS Flutter fits in a page of WebKit (`macos/Runner/PluginWebView.swift`). On Windows and Linux it has no way to do that, so `ui/system_page.dart` lets the system lay a page over the view of Flutter and keeps it in place: WebView2 (`windows/runner/plugin_page.cpp`) or WebKitGTK (`linux/runner/plugin_page.cc`), which is only loaded when a plugin needs it. Nothing of the app can be drawn above such a page, so a picture takes its place while a menu or a dialog is open. `integration_test/plugin_test.dart` checks all of that with a real mouse and keyboard. Checked with Penpot's own test of the interface (`test/plugins/suite.js`): 579 of 581 cases pass, the other two are on purpose and explained in `test/plugin_test.dart`. `tool/check_plugins.dart` also runs plugins from the web.

## Languages

`tr('Layers')` looks up the English text from the code in `assets/l10n/<language>.json`. `tool/l10n/texts.json` names the keys in Penpot's `.po` files for every text, and `tool/l10n/build.py` puts all languages together from them. Almost two thirds of the texts exist in Penpot too. The rest only belongs to this editor and is shown in English, except in German, just like everything in Penpot that nobody has translated yet. Without a choice of your own, the language of the system applies. Eleven languages of which only a few per cent are translated in Penpot are not offered. A test finds all texts in the code and checks that every language fits into the interface.

## Tabs and windows

`ui/tab_host.dart` is the content of the window. It owns what belongs to the app and not to a file: the accounts, recent files, installed plugins, the connection for AI tools and the window itself. `ui/tabs.dart` has the list of tabs (`TabDesk`) without any interface.

Every tab is a complete `EditorShell` with its own editor, history, dashboard, account (`PenpotConnection`) and connection to a file, the same way as a page in a browser. A `TabStart` says what it shows first, like the address in a link. So nothing in the shell has to know about several files. Tabs that are not in front stay in the tree but are not painted, get no keys and give back their pictures after a while.

Each tab has a navigator of its own, so dialogs only cover their tab. Menus count their position from the corner of the window. That is why the tabs fill it completely and only learn through the padding of `MediaQuery` that the bar takes up space at the top.

The viewer gets the document as it is at that moment. Documents never change, so this copy costs nothing.

**Windows.** Flutter's own support for several windows is still experimental in the stable channel. So every window has an engine of its own. On macOS all of them belong to one app, `EditorWindows` in `MainFlutterWindow.swift` knows them: it hands files to the window in front, asks all of them before quitting and tells which one has the menu bar. On the iPad, every window is a scene of iPadOS, also with an engine of its own, and `EditorWindows.swift` is what they have in common. On Windows and Linux a new window is simply another process.

Windows do not share any memory. A tab moves through a temporary folder (`ui/tab_pack.dart`) that the other window reads and deletes. While someone drags one, `EditorWindows` looks for the window below the pointer and tells it where the tab would land; outside of the app, a small panel stands in for the tab, because Flutter only draws in its own window. The iPad has drag and drop of its own, also between windows and to the edge of the screen, and an app cannot start it by itself. So the bar reports where its tabs are, `ios/Runner/TabDrags.swift` lets iPadOS lift them, and `TabDrags` in `platform/desktop_window.dart` hears what becomes of them. The tab is only packed when it is dropped. A new window at the edge arrives with nothing but a token, and its engine waits until the other window has sent the tab. Settings, login, plugins and recent files are in the data folder of the app. `platform/shared_folder.dart` watches it, so a change in one window reaches the others. Nobody can watch a folder on the iPad, there the windows tell each other. Only one window at a time can have the connection for AI tools, because its port is fixed.

## Window and system

`platform/desktop_window.dart` talks to the launchers under `macos/`, `windows/` and `linux/`: title, dot for unsaved changes, color of the title bar, files from Finder, Explorer or dropped onto the window. The app asks before closing. Windows and Linux start the app once more for every file that someone opens. That second one hands the file over to the window used last and ends before it shows anything: `handover.cpp` finds the window and sends it a `WM_COPYDATA`, `handover.cc` calls it on the session bus, where the window used last owns the name `de.girafic.punktir.Files` and the others wait in line for it. On macOS and the iPad, `ui/native_menu.dart` builds the menu bar from the same entries as the main menu and the context menu. It only catches up when nothing happens for a moment, otherwise it would be rewritten with every frame while dragging. `platform/settings.dart` keeps language, theme, nudge amount, rulers, board names and palette in `settings.json`. `platform/update_check.dart` asks GitHub once a day where the latest release is. The answer is a redirect with the version in it, so nothing has to be downloaded for that. What happens then is below, under “Updates”. `ui/news.dart` is the window after an update, like `ui/releases.cljs` in Penpot. Its pictures in `assets/news/` are animated WebP, because every platform can play that without a plugin. `platform/recent_files.dart` remembers the files used last. On macOS a bookmark of the system belongs to that, because the sandboxed app could not read them after a restart otherwise.

**Tablets.** `ui/touch_bar.dart` holds the modifier keys for devices without a keyboard. `platform/held_keys.dart` puts them together with the real ones, so everything that asks for Shift, Alt or Cmd asks there and not in `HardwareKeyboard`. `ui/above_keyboard.dart` moves the interface up as far as needed to keep the cursor above the on-screen keyboard; nothing gets a new size, so the canvas does not jump. When memory runs out, tabs that are not in front give back their images and tiles, the one in front only the tiles nobody sees.

**Unsaved work.** `ui/kept_tabs.dart` stores it in the data folder of the app. Tablets write it when the app leaves the screen. On the desktop, `ui/unsaved_keeper.dart` looks every two seconds: documents are immutable, so comparing the object tells whether something is new. Every window holds a lock on a file, and the system releases it when the app ends in whatever way. The next window that can take the lock takes over the folders beside it. Files from a server do not go there: `packUnsaved` writes their changes to the place described under “Without the server”, and only notes which file it was.

**Updates.** `platform/updater.dart` loads a new version and installs it once the app has ended, so that nobody loses anything: quitting asks about unsaved work as always. On macOS [Sparkle](https://sparkle-project.org) does it, because an app in the sandbox cannot replace itself. `macos/Runner/AppUpdater.swift` tells the app how far it is, and the app shows that itself. On Windows, `platform/windows_updater.dart` loads the installer, and the last window starts it before it closes. The installer waits until the program is gone. If someone opens the app in the meantime, that start leaves a note and ends again, and the installer opens the new version when it is done (`windows/runner/updates.cpp`). Every window is a program of its own there, so “Restart now” asks the others to close first.

Every release comes with `appcast.xml`, the list that both systems read. It is signed, and so are the files in it, with an Ed25519 key that only the one who publishes has. The public part is in the app: `updateKey` in `platform/update_feed.dart` and `SUPublicEDKey` in `macos/Runner/Info.plist`. So not even someone who gets into the account on GitHub can bring a version of their own into installed apps, or an old one. `format/ed25519.dart` checks the signatures on Windows, first after loading and again before the start. Before a restart, each window writes down which files are open, in the same place as unsaved work, and the new version opens them.

**iPad.** `platform/documents.dart` and its counterpart `ios/Runner/DocumentBridge.swift` borrow files from the system instead of copying them: they read and write through a file coordinator, and a bookmark finds a file again after a restart. They also bring what is dropped onto the window or chosen from the photos. iPadOS lays its window buttons over the upper left corner. `WindowCorner` in `SceneDelegate.swift` measures them, and `ui/window_room.dart` keeps a strip free for them. `ui/kept_tabs.dart` writes unsaved tabs when a window leaves the screen, because the system may end it there. iPadOS also closes windows without asking the app, so each one has a folder of its own, and the next window takes over what a closed one has left behind. Logins are in the keychain instead of a file.

**Android.** `DocumentBridge.kt` is the counterpart of `platform/documents.dart` there. It opens the dialogs of the system for files and keeps the access they give. A file has no path, only an address, and some addresses are just a number. So a location is the address, followed by the folder and the name: `content://…/document/33#/Download/Home.penpot`. Everything in Dart that shows or compares paths works with that as well. Files from other apps arrive as an intent, before the interface is ready or while it is running. There is only one activity (`singleTask`), because a second one would not know what is open in the first. Android has no type for `.penpot`, so the filters in the manifest take what other apps make of it: any file, a ZIP archive, or an address that ends in the name.

**Custom shortcuts.** `platform/key_map.dart` translates a key press into the intended shortcut before `_onKey` in `shell.dart` sees it. That is why only the intended ones are found there and in the menus. Keys for editing paths are exempt. ⇧L is assigned twice in Penpot, here it belongs to the arrow.

The app icon is `tool/icon/icon.svg`. `python3 tool/icon/make_icons.py` draws the sizes for all platforms from it.
