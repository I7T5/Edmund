# Changelog

All notable changes will be documented here.
Format: [Keep a Changelog](https://keepachangelog.com/en/1.1.0/). Versioning: [Semantic Versioning](https://semver.org/spec/v2.0.0.html).

## [0.9.0] - 2026-12-01

### Added
- Folder support and file sidebar, with Finder Quick Action (#420 #423)
- Insert photo, scan or sketch from iPhone or iPad (#421)
- Inspector: Info and Outline tabs (#422) 
- Format bar: Table, Image, and » for items that don't fit (#427)

### Changed
- Inspector: Full height of window (#422 #424)
- Inspector: Info shows document's front matter (#422)
- Images in editor show at pixel size, as in Read mode (#418)

### Fixed
- Tables: Last row of table at the end of document lines up with the rows above (#419)

## [0.8.4] - 2026-10-25

### Fixed
- Tables: Right alignment displays with consistent paddings and cell borders (#407)
- Tables: Row/Col selection highlight is now overlaid on top of cell borders in dark mode (#409)
- Read mode opens at the top of the page when you switch from the top of a document (#408)

## [0.8.3] - 2026-10-21

Thanks to @foxyfox for their first contribution!

### Added
- Inspector in right sidebar (#403, #404)
- Faster rendering for first switch to Read mode (#386 @arthurlee116)
- Tables: Row or column selection with pill (#389)
- Tables: Drag row or column pill to move (#389)
- Tables: Cut/Copy/Paste cells (#389)
- Tables: Auto-format / align table upon leave; manual formatting at Edit > Align Table Source (#389)
- Settings > Appearance > Manage… sheet (#401)
- macOS Helpbook; help buttons in Settings panes (#395, #404)

### Changed
- App Menu > View > Show Web Inspector instead of Inspect Reader (#404)
- Settings > Appearance: Changing a font no longer changes the font theme; the menu shows Custom (Unsaved) until you choose a theme again (#401)
- Settings > Appearance: A|A button replaces the font size stepper (#401)
- Settings > Appearance: Fonts by script moved to Manage… (#401)
- Settings > Appearance: New Font Theme… saves current fonts (#401)
- Top padding, left insets, and minor cosmetic tweaks for multiple panes (#400)
- Reordered items in Settings > General (#399)
- Disabled More extensions button in Extensions (#399)

### Fixed
- Quick Look (#390 @foxyfox) (#402 @i7t5)
- Code block labels are now never chopped from the top (#396)
- Code block copy buttons don't reappear if cursor is not hovering over (#396)
- Tables: Typing in a cell near the top or bottom of window no longer scrolls view (#397)
- Tables: View no longer jumps by table's height after you click into a table (#397)
- Tables: Deleting several emptied rows or columns with Delete now undoes in one step (#389)
- Settings > Appearance: Deleting a font theme restyles open documents once instead of twice (#401)

## [0.8.2] - 2026-10-05

### Added
- Remember window position from last opening (#382)

### Changed
- Various performance improvements for long documents; Edmund now handles 1 MB files with ease (#383)
  - Opening a long document is much faster
  - Scrolling is smoother
  - Edit/Read switching is faster
  - Zoom, font size, light/dark switching is faster

### Fixed
- Editor: IME input on line above a table no longer cuts off mid-composition, and the table keeps its borders (#381)
- Editor: Dragging across table cells no longer lags in long documents (#383)
- Editor: Zooming in a long document no longer drifts viewport(#383)
- Editor: Viewport no longer creeps up with Edit/Read switch (#383)

## [0.8.1] - 2026-09-28

Minor bug fixes and UI and performance improvements. Thanks to @robince for their first contribution!

### Added
- Editor: Play GIF in loop
- Status bar: Added top border to match toolbar
- App menu > View's Status bar section

### Changed
- Various performance improvements
  - Editor: Faster typing and caret movement in long documents (#343 @i7t5)
  - Editor: Undo history keeps only the changed text of each step, so memory stays flat during long editing sessions (#331 @arthurlee116)
  - Editor: Faster redraws and pointer tracking for line numbers, table buttons and code copy buttons (#353 @arthurlee116)
  - Editor: Faster restyling of tables and callouts when caret moves elsewhere (#354 @arthurlee116)
  - Status bar: Word and character counts update after a pause in typing, not on every keystroke (#357 @arthurlee116)
  - Read mode: Re-renders once after a burst of edits (#357 @arthurlee116)
- Editor: Reveal `#`s for empty headings
- Editor: `Shift+Return` on list items now starts a markerless indented new line
- Editor: Spell check now skips math, links, images, etc. 
- Editor: Improved animation for copy button for code block and matched hover background to show raw table button
- Images: Image and placeholders inside headings are now heading-sized
- Toolbar: Removed right-click action from toolbar items
- Toolbar: Changed view-mode button's label to "Edit" / "Read"
- Toolbar: Changed view-mode button's tooltip to "Show Reader" / "Show Editor"
- Status bar: Moved "Auto-Hide" control to View menu
- App menu > View's `CMD+E` now reads "Show Reader" / "Show Editor"
- App menu > View's Auto-Hide options now reads "Automatically hide..."
- App menu > Help > Acknowledgements jumps to browser instead of default application for `.html`
- Settings > Syntax > Code syntax's scrollbar appears/fades with System Settings
- Settings > Syntax > Code syntax's edit button symbol changed to `ellipses.circle`
- Settings > Advanced > Diagnostics includes crash reporting with updated notes
- Downsized application by removing extra fonts

### Fixed
- Editor: Undo after IME input (Chinese, Japanese, accented letters) restores text from before composition in one step (#331 @arthurlee116)
- Tables and images now shrinks when window narrows below max content-width (#290 @robince @i7t5)
- Images: Placeholder baseline alignment
- Images: Placeholder now reads "Embedded" without typo
- Math: Baseline alignment
- Callout: Icon baseline alignment and padding tweaks in both editor and reader
- Advanced Math: Removed extra horizontal paddding
- Advanced Math: Rendering in dark mode
- Status bar: Character count no longer lags one keystroke behind (#357 @arthurlee116)
- Settings: Hard Wrap Paragraphs now appears in Settings > Key Bindings

## [0.8.0] - 2026-09-22

Mermaid support. Image gets copied to folder. Sandboxing. Various bug-fixes. Thanks to @lluminate for their first contribution! 

### Added
- Mermaid support ([beautiful-mermaid](https://github.com/lukilabs/beautiful-mermaid)) via Extensions (#279 @CaliLuke @i7t5)
- App Menu > File > Export To > HTML / Markdown with Embedded Images (#330 @arthurlee116)
- App Menu > File > Export To > Plain Text / Rich Text Format
- App Menu > Edit > Copy As > Plain Text / Rich Text
- App Menu > Help
- Settings > Advanced > Crash reports: Quick-send bug report to GitHub on crash
- Record AX chrome-driving traps in the live-repro skill (#283 @arthurlee116)

### Changed
- Images: Paste/drop copies image into `<docname>.assets` folder (#330 @arthurlee116)
- Export: Export as PDF moved to Export To menu
- Sandboxing: Folder grants for images and wikilinks
- Sandboxing: Logs are now located in `Application Support/`

### Fixed
- Broken link for screenshot-studio and shields.io in README.md (#276 @lluminate)
- Reload when file changes on disk (#293)
- Content width does not work with portrait display (#324)
- `$$ … $$` block indented under a list item does not render in both Edit and Read mode (#325)
- Settings > Extensions: Now only installed rows dim, and "last updated" describes the extension

## [0.7.0] - 2026-09-15

Editor, code syntax, and better organized font theme. More table editing fixes. Various refinements. 

### Added
- Settings > Appearance > Font theme
- Settings > Themes (#292)
- Tables: Divider between add and delete operations in row/column menu
- App Menu > Format > Headings > Increment/Decrement heading level
- Editor: Quick-wrap selection with `~$%*=` and the backtick
- Editor: Detect and remove list markers `-/- [ ]/1.` from pasteboard content if pasting into list
- Editor: Copy button for code blocks
- Reader: Click to toggle checkbox

### Changed
- Tables: Delete on cell selection clears cell content; Delete on empty complete row or column removes it
- Tables: Return on a header's separator row auto-fills in and prettifies the table
- Tables: Disabled delete pipes between cells in formatted state
- Tables: Controls (`</>` button, pills) scale with zoom `CMD+=/-/0`
- Tables: `</>` button makes way only when pills are actually in the way
- Settings > Autopair parentheses and quotes doesn't pair backticks anymore

### Fixed
- Nested emphasis (italic inside bold, or bold inside italic)
- Tables: a single-dash delimiter row (`- | -`) now renders as a table
- Tables: Selection, caret movement, row/column pills, and zoom behavior with wrapped cells and/or header row containing wrapped cells
- Tables: `</>` button makes way for row pills with "Show line numbers" off
- Reader: Nested checkboxes aren't dimmed or strikethrough when checked
- Settings > Key Bindings: "Format" app menu is in order with the rest
- Print > PDF no longer keep the `.md` extension in filename

## [0.6.1] - 2026-09-12

Various table editing fixes.

### Fixed
- Tables: Content of wrapped cells don't fully display
- Tables: Caret jumps to start of cell and jumps back if you click at the end

### Changed
- Tables: Automatically insert pipes when pasting incomplete tables
- Tables: Users cannot merge columns by deleting pipes
- Tables: Users cannot remove the padding space before and after pipes


## [0.6.0] - 2026-09-10

### Added
- Table editing within cells, row/column actions, copy as spreadsheet date
- Image drag and drop

### Changed
- Deleting opening parentheses/quotes automatically removes corresponding closing character if they are adjacent when pairing setting is on
- Automatically detect required indent instead of relying on settings tab size when tabbing on nested lists

### Fixed
- Indent list selection sometimes indents the non-selected
- PDFs end in `.pdf` instead of `.md.pdf`


## [0.5.0] - 2026-08-22

Thanks to @arthurlee116 for their first contribution (#268)

### Added
- Settings > Appearance > Font per script (#268 @arthurlee116)

## [0.4.3] - 2026-08-17

Thanks to @aahventures for their first contribution (#269)

### Added
- ⌘W to close window and ⌥⌘W to close all windows (#269 @aahventures)

### Fixed
- Typewriter scroll not centering while typing on the last line of the document (#277)
- Launching app after closing every window with autoquit off no longer creates two blank documents (#278)

## [0.4.2] - 2026-08-11

Thanks to @jdobbs for their first contribution (#266)

### Added
- Format bar in Apple Mail style
- Toolbar items from Apple Notes: format, table, images, links, share
- Overscroll: Allow overscroll up to half the viewport height at the bottom of the window by default. Top and bottom with typewriter scroll on

### Changed
- Moved typewriter scroll and focus mode from View to Edit menu

### Fixed
- RaTeX path rendering (#265)
- QuickLook infinite load for macOS 26 (#266 @jdobbs)
- Open two Untitled windows instead of one at launch without restore window

## [0.4.1] - 2026-08-01

### Fixed
- Min window width was too wide (temp fix)

## [0.4.0] - 2026-08-01

Fixed table misalignment (#251). Added Settings > Extensions and Advanced Math extension. Various UI improvements. 

### Added
- Settings > General > Manage Version History...
- Settings > Extensions
- Advanced Math extension via [RaTeX](https://ratex.lites.dev)

### Changed
- Read mode styling now better aligns with edit mode (header size, line height, callout color and padding)
- Removed document change settings from Settings > General to follow AppKit conventions
- Removed redundant configs from Settings > Edit and reworded some settings

### Fixed
- Table misalignment #251
- Table text alignment in edit mode
- Auto-hide toolbar now works
- Open Recent now populates
- Edmund now actually creates backups when auto-save is off
- Finder services


## [0.3.0] - 2026-07-27

Settings stuff. 

Thanks to @CaliLuke for his first contribution (#236) and for being the first community contributor :D

### Added
- Improved performance (#236 @CaliLuke)
- **(Almost) Full Obsidian-flavored Markdown support**: YAML front matter, `[image|dimension()` (implicit), `^block`, `#tag`, collapsible callout
- **Find and replace** in Apple Notes fashion
- **Settings > Edit**: Hide toolbar, focus mode, detect indentation, show invisible characters, show line numbers, hard-wrap long lines
- **Settings > Syntax**: Toggle Markdown syntax support, add code block syntax
- **Settings > Key Bindings**
- Edit > Find, Spelling & Grammar, Transformations, Speech menus
- Finder services
- `Option+Cmd+I` to open inspector

### Changed
- Misc UI improvements: Numbered lists marker in read mode, thicker thematic break, removed bottom border from edit mode tables, removed inline code color from read mode
- Dark mode readability: Empty checkbox in edit mode, blockquote bars in read mode, table borders in edit mode
- Code block syntax highlighting is now controlled by syntax-based JSON instead of general regex
- Inline math block renders as block in read mode
- Format > Comments now wraps selection in `<!-- selection -->`

### Fixed
- Headers don't render spaces after `#...`
- Indented code block renders as monospace
- Replaced right-click "Font" menu in edit mode with our custom Format > Font menu


## [0.2.1] - 2026-07-17

### Added
- Window menu
- Code block copy button in read mode

### Changed
- Code blocks are now styled by default, similar to blockquotes / callouts
- Math blocks inline are now rendered as a block, instead of inline in `\displaystyle`
- Switching between edit and read mode now preserves viewport
- Lighter background color in dark mode to reduce contrast

### Fixed
- `$$...$$` was not rendering verbatim
- External images glitching and freezing the app
- Switching from read to edit mode waits for edit mode to fully load


## [0.2.0] - 2026-07-13

Full GFM support per the [specs](https://github.github.com/gfm/). Existing implementations better respect GFM specs where applicable. Automatic renumbering of numbered lists. Various editor UX improvements. 

### Added
- GFM elements
  - Setext headings (`Title` underlined by `===`/`---`) render in edit mode
  - Autolinks: bare `www.…`, `http(s)://…`, and email addresses become real links in both modes
  - Indented code blocks
  - HTML elements except for ones [officially disallowed](https://github.github.com/gfm/#disallowed-raw-html-extension-)
  - Reference links
  - Block quote lazy continuation
- Nested styling
  - Headings support all inline styling (not just math)
  - Nested block quote in edit mode
  - Tables support inline styling in edit mode
- Automatic renumbering for numbered list

### Changed
- A `---` line directly under a paragraph is now a setext h2 underline
- Heading delimiter always shows when user is typing on the heading line
- `==highlight==` now follows GFM-style flanking: content can't begin or end with whitespace (`== spaced ==` stays literal)
- Tables rows now have separators
- List continuation no longer adds extra `-` or `- [ ]` if user creates the corresponding list right before the corresponding delimiter. E.g., `- hi |(Enter here)- bye` no longer creates extra `-`.

### Fixed
- Security issues found by GitHub code scanning
- Block quote bar too tall
- Tables
  - Delimiter row cell count differs from the header are not tables in edit mode (GFM Example 203)
  - Backslash-escaped pipes (`\|`) are cell content
  - Content overflow wraps out of cell in edit mode
- ATX heading closing sequence (`# foo ###`) hides
- Newline inserted at a display-math block boundary leaves a stray centered line

## [0.1.4] - 2026-07-09

Various small fixes and improvement and new round of grind at the [delete caret drift](https://github.com/I7T5/Edmund/issues/156). I think it actually worked this time, but don't quote me on it. 

### Added
- `CMD+=`, `CMD+-`, and `CMD+0` to zoom in/out/reset. Also in View menu
- External images rendering in editor
- Block external images setting in Settings > Advanced 

### Changed
- Rename "Source Mode" to "Show Source in Editor" in app and button menu. Removed icon from button menu. 
- Opening an existing file closes the last opened Untitled window with no edit history
- Move Automatic updates to Settings > General
- Apply Settings > Appearance > Max content width to read mode 

### Fixed
- Images have extra bottom padding when editor is not in full screen
- Images do not resize with max content width if the user changes the setting when the app is open
- Tables overflow handled by horizontal scroll
- Callouts have an extra line at the bottom when they are the last element of a file
- Footnotes rendering in edit mode and linking between inline marker and content in read mode
- Math environments `\begin{}...\end{}` padding offset in edit mode
- Math environments `\begin{}...\end{}` rendering in read mode
- Delete caret drift, round 7 ([docs](docs/delete-drift-investigation.md)) [#156](https://github.com/I7T5/Edmund/issues/156)

---

## [0.1.3] — 2026-07-04

### Fixed
- Delete caret drift *with reproduction* ([docs](docs/investigations/delete-drift-investigation.md)) [#156](https://github.com/I7T5/Edmund/issues/156)

---

## [0.1.2] — 2026-07-03

Polishing the editor and trying to have Fable 5 fix all the big bugs while I still have it with me. 

### Changed
- Redo now jumps to where changed text was instead of caret
- Removed old code for identity mapping, etc., using [ponytail](https://github.com/DietrichGebert/ponytail)-review

### Fixed
- Updater [#158](https://github.com/I7T5/Edmund/issues/158)
- Icon display for callouts with custom titles ([docs](docs/investigations/archives/callout-title-wrap-investigation.md))
- Undo/redo viewport glitches from TextKit 2 ([docs](docs/investigations/viewport-glitch-investigation.md))
- Delete caret drift ([docs](docs/investigations/delete-drift-investigation.md)) [#156](https://github.com/I7T5/Edmund/issues/156)

---

## [0.1.1] — 2026-06-29

### Added
- Thematic Break `---`/`***` in the Format menu
- Remember window size: new document windows reopen at the size of the last one.

### Changed
- Max content width is now an absolute physical width (cm / in) with a max-width cap and a cm/in unit toggle. 
- Typewriter Mode renamed to Typewriter Scroll

### Fixed
- Typewriter Scroll no longer jumps the viewport when you click to reposition the caret — it re-centers only while typing.

---

## [0.1.0] — 2026-06-27

First public release.

- **Live WYSIWYG preview** — Typora/Obsidian style
- **GFM support** — bold, italic, strikethrough, tables, task lists, fenced code with syntax highlighting, blockquotes, alerts
- **Extended syntax** — ==highlights==, [[WikiLinks]], `[^footnotes]`, Obsidian-flavored callouts and comments
- **Math** — inline (`$…$`) and display (`$$…$$`) rendering via SwiftMath
- **Native macOS UI** — AppKit editor, SwiftUI settings panel, full Dark Mode support
- **Keyboard-first** — configurable shortcuts, no required mouse interaction
- **Auto-update** — Sparkle 2.x with EdDSA-signed appcast; checks on launch
- **Open source** — Apache 2.0
