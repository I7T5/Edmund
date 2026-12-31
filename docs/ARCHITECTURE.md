# Edmund — architecture & agent onboarding

Native macOS Markdown editor with live preview (AppKit + TextKit 2, SPM,
macOS 14+). Read this before any non-trivial change. **Keep it updated** —
when you learn something non-obvious or change an invariant, edit this file
in the same PR.

This is the agent-oriented canonical summary — dense, terse. Humans wanting
the narrative write-up start at
[`docs/architecture/README.md`](architecture/README.md); the same-PR update
rule applies to both.

---

## 1. Build / run / test

```bash
swift build                 # debug build of both targets
swift test                  # full suite (≈1900 tests, ~1 min)
swift test --filter Callout # one suite
./scripts/repro.sh [pattern]  # live-app scenarios (Tests/Repro/*.repro) in a debug bundle; local only, not CI
./scripts/build-app.sh      # builds build/Edmund.app — SANDBOXED (release + bundles + icon + codesign)
./scripts/build-app.sh --variant adhoc   # unsandboxed dev build (ReproScript / CGEvent driver)
./scripts/build-app.sh --variant mas     # Mac App Store: sandboxed, no Sparkle, no SU* keys (still ad-hoc signed)
./scripts/screenshots.sh [names|--failed|--compose-only]  # App Store / README / site shots from scripts/screenshots/*.shot into misc/screenshots/<version>/; local only
./scripts/screenshots-publish.sh         # approved shots → docs/assets/screenshots, site, README list; archives the old set
./scripts/recordings.sh [names|--failed|--compose-only]   # README / site / App Store preview clips from scripts/recordings/*.rec into misc/recordings/<version>/; local only
./scripts/review-recording.sh [Edmund.app]                # the App Review recording: you perform launch → quit, it films and rates
```

`screenshots.sh` builds `build/EdmundShots.app` with its own bundle id
(`com.i7t5.edmund.shots`), so it starts from factory settings and never
touches the real app's preferences. `/screenshots` describes the take →
review one shot at a time → publish loop. `recordings.sh` does the same with
`build/EdmundRecordings.app` (`com.i7t5.edmund.recordings`), signed with the
Apple Development identity: the app films its own window (ReproScript
`record`, ScreenCaptureKit), which needs a Screen Recording grant, and only a
stable signature keeps that grant across rebuilds. `/recordings` describes the
film → rate → refine loop.

Run the app for visual checks (gotchas in §8):
```bash
pkill -x edmd; build/Edmund.app/Contents/MacOS/edmd /path/to/file.md &   # adhoc variant only
open -n -a "$PWD/build/Edmund.app" /path/to/file.md                      # sandboxed variant
```
A sandboxed build launched by binary path **cannot open the file argument**
("You don't have permission") — a command-line path is not a powerbox grant.
`open`/Finder go through LaunchServices, which grants it.

Two SPM targets (`Package.swift`):
- **`EdmundCore`** — library: all editor logic, parsing, rendering,
  `EditorTextView`. Has the tests. **Most work happens here.**
- **`edmd`** — executable: `NSDocument` app shell, Settings (SwiftUI), menus,
  window setup.

Dependencies: `swift-markdown` (CommonMark/GFM), `SwiftMath` (LaTeX),
`Sparkle` (auto-update).

---

## 2. The two non-negotiable invariants

Break either and the whole editor misbehaves in subtle ways.

1. **Text storage always equals `rawSource`.** Rendering is *attribute-only*
   — never insert/delete display characters. Delimiters (`**`, `` ` ``,
   `[!note]`, …) are *hidden* (near-zero font + clear color), never stripped.
   Consequences: no `NSTextAttachment` (TextKit 2 only honors them on U+FFFC,
   which `rawSource` never contains — images/icons are drawn as overlays
   instead, §5); display offset == raw offset (identity mapping).

2. **TextKit 2 only.** Never touch `NSTextView.layoutManager`, never store
   `NSTextBlock`/`NSTextTable` attributes — either silently reverts the view
   to TextKit 1 for good. A DEBUG tripwire asserts if TK1 engages. Layout is
   viewport-based (only on-screen content laid out) — that's what makes big
   documents fast.

---

## 3. Rendering pipeline (the core loop)

```
rawSource ─BlockParser─▶ [Block] ─SyntaxHighlighter─▶ spans ─styleBlock─▶ attributes in storage
```

- **`BlockParser`** (`Parsing/`) splits `rawSource` into `Block`s (paragraph,
  heading — ATX or setext, list run, quote/callout run, code fence, indented
  code run, table…). `Block.kind` is a `BlockKind` enum (e.g.
  `.quoteRun(isCallout:)`). Indented code is the parser's only
  backward-looking rule (a run starts only after a blank line), so
  `consumeBlock` carries `prevLine` and the incremental parse won't resync
  onto an indented-code-ish line. Lists are one block per line, except a list
  item whose content opens an unclosed `$$` merges its `$$…$$` display-math run
  (forward, like the fence rules) so the span can form across lines.
- **`SyntaxHighlighter`** + `+Walker`/`+WalkerInline`/`+CustomParsers`
  produce styling spans. Custom parsers handle the non-CommonMark syntax:
  callouts, `==highlight==`, wikilinks, `%%` and `<!-- -->` comments,
  footnotes, math, backslash escapes, inline HTML tags incl. `<img>`, GFM
  autolinks.
- **`styleBlock(_:cursorPosition:listDepth:)`**
  (`Rendering/EditorTextView+Rendering.swift`) renders ONE block. Each feature
  has a `Rendering/` extension: Callout, Code, Image, List, ListMarker, Math,
  Mermaid, Table, WikiLinks. `listDepth` is the one piece of *document* context a block
  can't derive from its own text (see §6's list nesting); callers without a
  block index pass nil and get a whitespace estimate.
- **Recompose** (`TextView/EditorTextView+Composition.swift`) drives styling:
  - `recompose(cursorInRaw:)` — full: replace storage with rawSource, restyle
    all blocks (load, undo, indent).
  - `recomposeDirty(_:cursorInRaw:)` — restyle a set of block indices in
    place (the workhorse; attribute-only).
  - `recomposeIncremental(...)` — restyle just the block(s) the cursor moved
    between (most cursor moves).
  - **Active block**: the block under the caret renders its *raw* markdown
    (delimiters visible/editable); all others render styled.
- **Lazy styling** (`TextView/EditorTextView+LazyStyling.swift`): a large
  dirty set styles only the viewport synchronously; the rest is finished by
  the **idle drain** (time-budgeted main-thread slices) and **scroll
  promotion** (style blocks as they enter the viewport). Keeps large docs
  responsive.

---

## 4. Edit flow & undo

- Edits go through NSTextView's normal path: `shouldChangeText` records a
  coalesced undo snapshot → NSTextView mutates storage → `didChangeText`
  syncs `rawSource` and restyles the edited block(s) (`+EditFlow`,
  `+Composition`).
- **Incremental parsing**: edits capture a pending edit on
  `EditorTextStorage`; reparse a window, not the whole doc.
- **Undo/redo** is custom: stacks of `rawSource` snapshots (`+Undo.swift`),
  bypassing NSTextView's undo. Restore *diffs* the snapshot against current
  text (`textDiff`, single contiguous span) and applies it via the
  range-bounded `recomposeReplacing` — never a full `recompose`, which would
  reset every fragment to a TK2 height estimate and make the follow-up
  scroll land wrong. The changed text is selected (caret at the deletion
  point for pure deletions) and drives the viewport: hold if any of it is
  on-screen, else center it. The snapshot's stored caret is only a fallback
  for a no-op diff.
- **Cursor tracking** (`+SelectionTracking`): moving between blocks restyles
  both; moving within a block updates which token's delimiters are revealed.

---

## 5. TextKit 2 specifics (how visuals are drawn)

- **`DecoratedTextLayoutFragment`** (custom `NSTextLayoutFragment`,
  `DecoratedTextLayoutFragment.swift`) draws two custom attributes behind/over the text:
  - **`.blockDecoration`** (paragraph-level): callout boxes, quote bars,
    table borders, thematic-break rules, code-block backgrounds. Fragments
    tile vertically, so a multi-line run renders as one continuous box/bar.
    A box's `bottomPad` grows the *last* fragment's frame (TK2 omits
    trailing paragraph spacing from the fragment; draw-time-only padding
    would be dead space).
  - **`.fragmentOverlay`** (character-level): an image *or stroked vector
    path* drawn at a character's laid-out position — rendered math, list
    bullets/checkboxes, callout header icon+name image, custom-title callout
    icon (path). The anchor glyph is hidden and `.kern` reserves the
    drawing's advance width (same trick as the table renderer).
- **Drawing layers.** `drawBackground(in:)` paints under TextKit 2's fragment
  views, so anything a fragment draws (table borders, every `.blockDecoration`)
  covers it. Chrome that must sit on top needs a view of its own above them:
  non-hit-testing, with a layer `zPosition` above its siblings (TextKit adds
  fragment views after it), and placed on the next run-loop turn in common
  modes, never during the draw pass. `TableSelectionOverlay`
  (`EditorTextView+TableHandles.swift`) is the pattern.
- **Hiding** text = `hiddenFont` (≈0.01pt) + clear `foregroundColor` — how
  delimiters and in-source markers vanish without changing the string.
- **Dark-mode chrome palette** (`+ListRendering.swift`): the system semantic
  colors are too faint on the `#292929` background, so dark mode substitutes
  fixed sRGB grays and Read mode's CSS vars carry the same values, so the two
  views match pixel-for-pixel. `syntaxDimColor` (the whole dim tier —
  delimiters, `%%comments%%`, `^blockrefs`, list markers, quote bars) →
  `darkChromeGray` #696969 = `--marker`; table borders → `darkRuleGray`
  #555555 = `--table-border`; the `---` rule → `darkHRuleGray` #4a4a4a =
  `--hr`; body text → #e6e6e6 = `--fg`; code backgrounds #333333 = `--code-bg`
  with inline code a step above at #3c3c3c = `--inline-code-bg`. Light mode
  keeps the semantic colors. Build these with `srgbRed:`, **not**
  `NSColor(hex:)` or `calibratedWhite:` — the calibrated space renders visibly
  lighter than the hex it was given (same trap as `editorBackgroundColor`).
- **Hairlines are filled, not stroked.** A 1pt stroke straddles a pixel
  boundary and covers *two* device rows on Retina, so a stroked line reads
  twice as heavy as a filled one beside it. The whole table grid — column
  borders *and* row rules — fills exactly one device pixel; the `---` rule
  fills three. The verticals were filled first and the row rules left stroked,
  which is what put the heavier weight around a table once the grid was closed
  on all four sides. The backing scale comes from
  `context.convertToDeviceSpace(CGSize(width: 1, height: 1))` —
  `context.ctm.a` reports 1 even at 2x.
- **Image overlays only work on single-line fragments.** An *image* on a
  *multi-line* (wrapping) fragment re-triggers a layout pass that wedges it
  to one line; a *shape* does not. So the wrapping callout custom title's
  icon is a stroked `CGPath` (`SVGPath` parses the vendored Lucide
  geometry), never an image — see
  `docs/investigations/archives/callout-title-wrap-investigation.md`.
- **Repeated immutable overlays are process-cached.** List markers, callout
  headers/icons, and identical math overlays must reuse the same
  `FragmentOverlay` value across editor instances. Creating one per block
  grows Foundation's process-wide weak attribute-dictionary intern table and
  makes later lazy-styling slices progressively slower. Cache keys include
  every visual/metric input, and the `NSCache`-backed marker caches are bounded.
- **Custom attributed-string values need discriminating hashes.** Value
  equality paired with constant-by-kind/count hashes turns Foundation's global
  attribute-dictionary interner into a collision chain and makes styling
  superlinear. Hash every field used by equality whenever the value permits it.

---

## 6. Feature map (where to look)

| Area | Files |
| --- | --- |
| Editor core / state | `TextView/EditorTextView.swift` (+ many extensions) |
| Parsing | `Parsing/BlockParser.swift`, `SyntaxHighlighter*.swift`, `CodeHighlighter.swift`, `CodeSyntaxPalette.swift` (shared Tomorrow/One-Dark hex table — read by both the editor's `NSColor` palette and the HTML CSS generator) |
| Code-fence highlighting | A pluggable seam, not a hardcoded scanner. `CodeHighlighter` is the facade: it resolves the effective language, then hands `(code, language)` to the active `CodeSyntaxBackend`. `BuiltinSyntaxBackend` is the default — one single-pass O(n) char scanner driven by a declarative `LanguageDefinition` (keywords, comment/string delimiters) rather than per-language code. `SyntaxDefinitionStore` loads those definitions from two places: the bundled JSON in `EdmundCore/Resources/Syntaxes/` and the user's Application Support dir, so **users can add a language without a rebuild**. Settings ▸ Syntax picks the fallback language (`settings.syntax.defaultCodeSyntax`). |
| Block model | `Model/Block.swift`, `Callout.swift`, `EditorTheme.swift`, `ListIndentState.swift`, `ListDepthMap.swift` (list nesting depth per block — see the List nesting row below), `LinkDefinitionState.swift` (incremental index of `[label]: dest` reference-link definitions, which resolve across blocks — so a definition edit dirties the blocks that cite it; each block parses with only the definitions it references, `definitions(for:)`, labels matched case-insensitively via `lowercased()` rather than full Unicode folding — appending them all made every parse O(definitions); the styled-content cache key omits them because `canCacheStyledContent` refuses any `[`), `LineEnding.swift` (buffer is always LF internally so `BlockParser`'s `\n` split stays clean; the file's original CRLF/CR style is remembered and written back on save), `StatusBarPrefs.swift`, `SVGPath.swift` (minimal SVG→`CGPath` for the vendored Lucide geometry — §5's wrapping-callout icon) |
| Text storage | `TextView/EditorTextStorage.swift` — `NSTextStorage` subclass whose `fixAttributes` does **font substitution only**. The editor manages every attribute on every character (incl. custom keys like `.blockDecoration`/`.fragmentOverlay`), so AppKit's usual attribute fixing would fight it. Substitution is **cascade-aware**: when `EditorTheme.fontCascade` assigns a font to a script (`Model/FontCascade.swift` — `FontCascadeScript` classifier + `FontCascadeResolver` cache), graphemes of that script get the user's font (at the run's size × the script's `fontCascadeSizeRatios` entry) *before* coverage is even checked, and the generic CoreText fallback pass skips those sequences (applied later in the same fix list, it would silently overwrite the cascade). The UTF-16 pre-scan bound is U+00A9, not U+0300: ©/® are `isEmoji` and lead the emoji CSS range, so a higher bound would let a "© 2026" line keep the body font in Edit while Read paints the emoji face. Empty cascade ⇒ byte-identical pre-cascade behavior. Also carries the `pendingEdit` that drives incremental reparse (§4) and the bypassed-edit heal (§8). |
| Markdown feature toggles | `Model/MarkdownFeatures.swift` — one `OptionSet` (`.all` default) gating each extension (highlight, `%%`comment, callout, wikilink, footnote, math, image dimensions `\|WxH`, `![[embed]]`, collapsible callouts `[!x]-/+`, plus Phase-2 front-matter/tag/blockRef/multi-block-comment). Threaded into `SyntaxHighlighter.parse(features:)` (gates each custom-parser pass; callout gated at render via `calloutInfo`), `EditorTextView.markdownFeatures` (didSet recompose), and `ReadRenderOptions.features` (→ `HTMLRenderer`). Assembled from per-feature UserDefaults toggles by `AppSettings.markdownFeatures`; Settings ▸ Syntax pane. A cleared flag renders the syntax as plain text in **both** back-ends. |
| Rendering | `Rendering/EditorTextView+*Rendering.swift` (Callout, Code, Image, List, Math, Mermaid, Table, WikiLinks) |
| Wiki-link existence | `wikiNoteIsMissing` (`Rendering/EditorTextView+WikiLinks.swift`) draws a missing note dimmed with a dashed underline. The result is cached per path in `wikiNoteExists`, per document folder. When the app regains focus, only cached-missing paths are re-checked, and the document restyles if one now exists. It is not drawn while the caret is inside the link or before the folder is granted. |
| Table editing (interactive) | `TextView/EditorTextView+TableHandles.swift` (row/column ⋯ pills — a click selects the whole row or column, `TableAxisSelection`, and turns the pill into an accent tab whose chevron (or a double click) opens the add/delete menu — the cell-selection box and its dots, and every rule about where a caret may rest in a table), `TextView/EditorTextView+TableReorder.swift` (dragging a pill moves its row or column: the grid is read once at drag start, each tick repaints only the lifted box and the insertion bar, and the drop is one `replaceTable` edit via `movedTableRows`/`movedTableColumns`), `TextView/EditorTextView+TableRawButton.swift` (the `</>` toggle: revealed by hover *or* the caret being in the table, sharing the line-number margin with the row pill), `Rendering/EditorTextView+TableGeometry.swift` (`TableGrid` — row rects and column edges read back off the `.tableRow` decoration), `Editing/EditorTextView+TableStructure.swift` (add/delete row and column; Delete on a cell selection clears it, a second Delete on an empty complete row/column removes it; Return on the separator autocompletes the table in canonical aligned form via `prettyAlignedTableLines`; an edited table's source is aligned when the caret leaves it, `formatTableOnLeaving`, folded into the last edit's undo step, and on Edit ▸ Align Table Source), `Editing/EditorTextView+TableInlineEditing.swift` (Tab/Return between cells, and the deletions that must not eat table structure), `Rendering/EditorTextView+TableCellCaret.swift` (a *wrapped* cell — one drawn from the scratch layout — hides its real characters, so its caret, selection highlight, drag-select and Up/Down are drawn and resolved by hand there, AppKit's caret view hidden meanwhile; a drag that leaves the cell becomes a cell block), `Editing/EditorTextView+TableCopy.swift` (⌘C: a cell's own text, or a selected block as tab-separated rows for a spreadsheet plus Edmund's own `TableCellsClip` grid; ⌘X copies a block and empties it; paste of a grid — the clip, a spreadsheet's `.tabularText`, or text with a tab — overwrites cells from the caret's and grows the table, and the clip pasted outside a table makes a new one). All the chrome scales with zoom (`tableChromeScale`). The gestures and their traps: §8. |
| Code block copy button | `TextView/EditorTextView+CodeCopyButton.swift` — Edit mode's counterpart to Read mode's copy button: the `</>` mechanism (same margin slot, size, ink, hover band) keyed on `.fence` blocks, level with the opening fence. Copies the lines between the fences; on the click the copy glyph and hover fill fade out fast and a semibold `checkmark` in the glyph's own ink (not the accent, which means interactive here), plays SF Symbols' Appear (off-up Replace), holds, Disappears at 1.2s, and glyph and fill fade back over 0.2s. The checkmark lives in a transient non-hit-testing `CopiedGlyphView` (`drawBackground` has no layer to animate) that never holds the copy glyph — a Replace inside one view recolours the outgoing symbol with the incoming one's ink. The copy glyph is rendered at the point size that fits the square, never scaled down to it (SF Symbols thickens strokes at small sizes). Hover is the only visible reveal; VoiceOver gets every button in the viewport regardless, as `CodeCopyButtonElement` children of the text view (press copies, and a copy announces "Copied"). Source mode gets none. |
| Images | Edit mode renders `![alt](path)` **inline**: outside the token an overlay draws the picture (raw, editable markdown shows when the caret is inside it); an image that can't load draws a small icon + the reason instead. Size: a raster image's pixels, one point each (`naturalSize(of:)`), as Read mode's WebKit lays it out — not `NSImage.size`, which honours the file's dpi (a 300 dpi photo would draw at a quarter of its pixel width); vector images (PDF, SVG) keep `NSImage.size`. Declared sizes (`<img width>`, Obsidian `|size`) and the clamp to the text column apply after. Resolution: absolute/`~`/`file:` load directly, relative resolves against the document's directory, `https` only when `allowRemoteImages` (`AppSettings.blockExternalImages`) and always async, `http` never (ATS). Loaded images are cached in a plain dict, **not** `NSCache` — eviction re-fetched remote badges and tripped host rate limits. Failure reasons are one shared `ImageLoadFailure` enum so Edit and Read report the same words. `Rendering/EditorTextView+ImageRendering.swift`. **Animated GIFs** play in Edit mode (`Rendering/EditorTextView+GIFAnimation.swift`): the decoded `NSImage` already holds every frame, so a display link on the editor sets the rep's `currentFrame` from wall-clock time modulo the loop (loops forever; views of one cached GIF agree) and redraws the fragment. The fragment's `draw` starts the link whenever it paints an animated overlay; the first tick with none in the viewport stops it, so an off-screen GIF costs nothing. Redraw has to mark the fragment's own `_NSTextViewportElementView` — marking the text view never repaints TextKit 2 text. A share link such as `tenor.com/….gif` is an HTML page, not an image, and correctly shows "Not an image". |
| Inserting images | Format ▸ Image ▸ Attach File… lands on `insertImages(at:)` (`Editing/EditorTextView+FormattingCommands.swift`), inserting `![alt text](dest)` with the placeholder selected and referencing the file where it lies. `imageDestination(for:)` writes a path relative to the document's folder when the file sits under it, absolute otherwise, percent-encoded (a raw space or `)` would truncate the destination; `LocalImageInlining.resolve` decodes symmetrically). **Paste and drop** go through the attach flow (`Editing/EditorTextView+ImageAttachments.swift`, its own `performDragOperation`): an image file or raw image data is copied into a sibling `<docname>.assets/` folder and linked relatively; Option-drop links the file in place; a remote image URL is inserted as-is. An unsaved document is saved first. Continuity Camera (Import from iPhone or iPad: photo, scan, sketch) takes the same path: `validRequestor` claims PNG/TIFF and `readSelection(from:)` hands the pasteboard to the attach flow. `Editing/EditorTextView+ImageDrop.swift` keeps only the pasteboard type ordering. |
| Invisible characters | `TextView/EditorTextView+Invisibles.swift` — faint marks (· → ¬ ␣ ▯) overdrawn on laid-out whitespace, riding `DecoratedTextLayoutFragment.draw`. Pure display overlay: no characters inserted, TextKit 2 only. `EditorTextView.invisibles` ← `AppSettings.invisiblesConfig`; Settings ▸ Edit. Mechanism: [`architecture/editor-affordances.md`](architecture/editor-affordances.md). |
| List nesting depth | `Model/ListDepthMap.swift` — how far in a list item is drawn. A **stack of the indent columns of the lines above it**, so depth is local to its own list: `EditorTextView.listDepths` (built lazily, dropped by `blocks`' `didSet`; flip `isStyled` through `setStyled(_:_:)`, which keeps the cache — assigning `blocks[i].isStyled` directly rebuilt the map over the whole document on every restyle), read per block by `listDepth(ofBlock:)` and handed to `styleBlock`. The nesting rule is the editor's own, **not** CommonMark's: *any* deeper indent opens a level, where CommonMark makes a child reach its parent's content column (3 for `1. `) — hence the editor/read-mode split in §9. This replaced `columns / listIndentUnit`: that unit is the document's *narrowest* list indent, so one Tab writing a narrower indent than the document used re-depthed every other list on screen. `listIndentUnit` now only serves `styleBlock` calls with no block index (a list in a table cell or callout, the styling tests). An edit that moves one item re-parents the items nested under it, so `listDepthChanges(from:)` diffs the pre/post depth arrays (by common prefix and suffix) to dirty exactly those. The same array marks a **continuation paragraph** (a markerless line indented under an item, what Shift-Return writes) as `ListDepthMap.continuation(ofDepth:)` (≤ −2), read by `listContinuationDepth(ofBlock:)`: `styleBlock(continuationDepth:)` hides its indent, draws it at the item's text column, and parses it dedented (alone, 4+ spaces is indented code). Living in the same array is what gets it re-styled when the item above changes. |
| List indent guides | Faint vertical hairlines on list items: one per *ancestor* level spanning the item, plus the item's own column beside its wrapped continuation lines. Offsets from `listGuideOffsets(depth:slotWidth:)` (`Rendering/EditorTextView+ListRendering.swift`), written to `.listGuides` **whether or not the setting is on** — the fragment gates the drawing, so toggling is a re-vend, never a restyle. `EditorTextView.showListIndentGuides`; Settings ▸ Edit. Geometry traps (container-relative offsets, `lineFragmentPadding`): [`architecture/editor-affordances.md`](architecture/editor-affordances.md). |
| Line numbers | `TextView/EditorTextView+LineNumbers.swift` — source line numbers (Settings ▸ Edit ▸ Lines, off by default), `EditorTextView.showLineNumbers`. **Two placements over one walk**, and the placement is **not** a setting: it follows whether the margin can hold them (beside the content by default, a `LineNumberRulerView` at the window edge otherwise). Also home to `line(forOffset:)`/`offset(forLine:)`, binary-searching the cached `lineStarts`. Editor-only; never printed. Placement rules, the macOS 14 SIGSEGV, draw rules and the tabular-figure face: [`architecture/editor-affordances.md`](architecture/editor-affordances.md). |
| Focus mode | `TextView/EditorTextView+FocusMode.swift` — dims all but the lines the selection touches (Settings ▸ Edit ▸ Editor, Edit ▸ Focus Mode; off by default), `EditorTextView.focusMode`. **One transparency layer around `DecoratedTextLayoutFragment.draw`**, so text and its decorations fade as one composite; it cannot be a scrim (NSTextView composites fragments *after* `draw(_:)` returns). Editor-only. Why, and the measurements: [`architecture/editor-affordances.md`](architecture/editor-affordances.md). |
| Read mode / Export | `Export/` — `HTMLRenderer` (MarkupVisitor → HTML; callout/checkbox icons are inline Lucide SVGs from `LucideIcons`), `HTMLTheme` (EditorTheme → CSS; the font cascade becomes one `@font-face { src: local("Family"); unicode-range: … }` block per configured script — plus `size-adjust` when the script has a size ratio — with the cascade families leading `--body-font`), `DocumentHTML` (assembly + asset inlining: math + local images → data URIs), `ReadModeWebView`, `MarkdownPrinter` (PDF/Print). `Document.refreshReadView()` keeps an open Read view in sync with edits and theme changes. The website imports `site/src/styles/read.css`, which `SiteReadCSSTests` generates from `HTMLTheme.css(.default, Classic light)`; nothing regenerates it automatically, so after an `HTMLTheme` change run `EDMUND_SITE_READ_CSS=$PWD/site/src/styles/read.css swift test --filter SiteReadCSS`. |
| Extensions | `Extensions/` — `EdmundExtension` (protocol + metadata), `ExtensionRegistry.all` (a static array; there is no backend), `ExtensionPayloadInstaller` (download → SHA-256 verify → unpack → stamp → atomic move, shared by every payload). Two entries: **Advanced Math** (RaTeX WASM, `Math/RaTeX/`) and **Mermaid** (`beautiful-mermaid` JS, `Diagrams/`). Neither is bundled — each is a pinned, hash-verified payload fetched at runtime and hosted in JavaScriptCore, so the shipped binary stays 100% Swift and the default app size is unchanged. Enable state persists in `settings.extensions.enabledIDs`; `AppSettings.applyExtensionStates()` wires it to the live renderers and posts `.renderEngineChanged` (up to three times at launch). Editors restyle only fence blocks and blocks containing `$` on it (`renderEngineDidChange`), so an engine that draws anything else must widen that filter. Settings ▸ Extensions. **Not** a third-party code-loading mechanism — see the header of `EdmundExtension.swift`. |
| Icons | `Model/LucideIcons.swift` — vendored [Lucide](https://lucide.dev) SVGs (ISC, `LICENSES/lucide.txt`). Callout headers use them in **both** modes: Read inlines the SVG (CSS-tinted via `currentColor`); Edit rasterizes to a tinted `NSImage` overlay. SF Symbols can't ship in exported PDFs (license); app-chrome SF Symbols are fine (in-app UI). Edit-mode task checkboxes still use SF Symbols (on-screen only); Read-mode checkboxes are a composed Lucide SVG. |
| Edit behaviors | `Editing/EditorTextView+{List,Blockquote}Continuation.swift`, `+Indentation.swift`, `+AutoPairs.swift`, `+ListRenumbering.swift` |
| Hard wrap | `Editing/HardWrap.swift` (pure `wrap`/`unwrap`) + `Editing/EditorTextView+HardWrap.swift` (Edit ▸ Hard Wrap Paragraphs). Settings ▸ Edit ▸ Document, off by default; read at **load/save time in `Document`**, not pushed onto the editor. Treated as a property of the *file*: opening a wrapped file joins its paragraphs, save re-wraps, and **only files that arrived wrapped are wrapped** (`wasHardWrapped`). The column is **derived from the file's own existing breaks**, not guessed. Requires strict line breaks. Full rules, GFM constraints and perf numbers: [`architecture/hard-wrap.md`](architecture/hard-wrap.md). |
| Formatting commands | `Editing/EditorTextView+Formatting{Core,Commands}.swift` (Format-menu actions); menu built from `edmd/App/FormatMenu.swift` |
| Lazy/compose/undo/scroll | `TextView/EditorTextView+{Composition,LazyStyling,Undo,TypewriterScroll,SelectionTracking,ContentWidth,EditFlow}.swift` |
| App shell | `edmd/App/{main,Document,DocumentController}.swift`; menu bar in `main.swift` `setupMenuBar()` + `FormatMenu.swift`; Sparkle `SPUStandardUpdaterController` in `AppDelegate` |
| macOS integrations | Services menu (`edmd/App/ServicesProvider.swift` + `NSServices` in `Info.plist`), App Intents (`edmd/App/Intents.swift`), Quick Look preview and thumbnail (`EdmundQuickLook`, a data-based preview returning `QuickLookPage.html`; `EdmundThumbnail`, drawing `QuickLookPage.thumbnail` for Finder's preview column and icons), Finder's "Open in Edmund" Quick Action on folders (`EdmundOpenFolder`, a `com.apple.ui-services` action extension whose view-controller principal class shows nothing and hands the folders to the containing app through `NSWorkspace.open(_:withApplicationAt:)`; App Store packaging leaves it out until a `com.i7t5.edmund.openfolder` profile exists; PlugInKit only discovers it through its registered containing app, never a hand-added `pluginkit -a`), AppleScript code-fence syntax (`EdmundCore/Resources/Syntaxes/applescript.json`). **One shipped-but-not-live-verifiable limitation** (App Intents metadata needs an Xcode-project build): [`architecture/macos-integrations.md`](architecture/macos-integrations.md). |
| Settings (SwiftUI) | `edmd/Settings/*` (AppSettings = UserDefaults keys; FontSettings; Appearance/General/Advanced views) |
| Help book | `Resources/Edmund.help` (Apple Help Book: static HTML in `en.lproj/`, one `<a name>` anchor per topic). App `Info.plist` `CFBundleHelpBookFolder`/`CFBundleHelpBookName` (= the book's `CFBundleIdentifier`) make Help ▸ Edmund Help (`showHelp:`) open it. `build-app.sh` copies it and generates `en.lproj/Edmund.cshelpindex` (`HPDBookCSIndexPath`, CotEditor's layout) with `hiutil` — never committed. `index.html` is the table of contents: `shared/toc.js` points Tips' toolbar contents button (undocumented `HelpViewer.showTOCButton`) and a "Table of Contents" link on each page at it, CotEditor's model. Tips' own sidebar is Apple-only (filled from its content service), so nothing is drawn beside the page. A new page must be listed in the index (tested). **Duplicate registrations break the book**: helpd resolves it through LaunchServices by bundle id + version, so a stale build of the same version without the book (other worktrees' `build/`, `/Applications`) makes Tips show nothing — `lsregister -u` the stale copies. Settings panes and the Manage Warnings / Version History sheets carry a SwiftUI `HelpLink(anchor:)`; anchors are `HelpAnchor` in `Settings/SettingsControls.swift`, and `HelpBookTests` fails on a missing anchor, a broken link between pages, or a plist mismatch. Under `swift run` there is no bundle, so Help shows AppKit's "isn't available" alert. **Tips caches books by app version**: it serves a copy from `~/Library/Group Containers/group.com.apple.helpviewer.content/Library/Caches/com.i7t5.edmund.com.i7t5.edmund.help*<version>.help`, so an edited page never shows until that folder is deleted (plus `killall helpd`); right after, the first few anchor opens can land on "content unavailable" while Tips re-copies the book — open one more to warm it. Live check: ReproScript `helpbutton <pane>` presses a pane's `?` in-process (`launch-debug.sh` bundles the book). A UI change that alters a setting or step updates its page (hig-reviewer checks). |
| Key bindings | `edmd/Settings/KeyBindingStore.swift` + `KeyBindingsSettingsView.swift`. Every rebindable command is a `MenuCommand` (`App/FormatMenu.swift`) with a stable `id`, a `group` (the menu it lives under) and a default `Shortcut`; `makeItem()` resolves the user's override from `KeyBindingStore` and registers the built `NSMenuItem` in `KeyBindingCatalog`, so the pane retunes shortcuts live without rebuilding the menu bar. Overrides live in one UserDefaults dict (`settings.keyBindings`, `id → "shift+cmd+e"`); an empty string means "user removed this shortcut", a missing key means "use the default". **Moving a command between menus means renaming its id, and a rename must come with a migration** — an override is filed under the id, so renaming it alone strands the user's shortcut under a key nothing reads. That doesn't fall back to the default, it silently stops firing. `KeyBindingStore.migrateRenamedIDs` (called first thing in `setupMenuBar()`) re-files them, leaving alone any binding already set under the new id; add a pair to its `renamedIDs` table whenever you move one. Conflicts are checked against the **live `NSApp.mainMenu`**, not the catalog, so system items (⌘S, ⌘C) count too; a chord without ⌘ or ⌃ is refused outright (it would fire while typing). Only Edmund's own commands are listed — the OS-standard items stay fixed. File ▸ Close (`main.swift`) makes AppKit inject an ⌥⌘W *Close All* alternate, so that one `addItem` call reserves both chords in this scan. |
| Crash reports | `EdmundCore/Diagnostics/CrashReporter.swift` + `AppDelegate.offerCrashReport` — MetricKit → prompt → prefilled GitHub issue, no server (§7) |
| Auto-update | Sparkle 2.x. `Info.plist`: `SUFeedURL` (raw GitHub URL to `appcast.xml`), `SUPublicEDKey`. `scripts/release.sh`: build → DMG (sindresorhus `create-dmg`, **npm** — not the homebrew tool) → EdDSA sign → update appcast → `gh release create`. The DMG is the Sparkle enclosure. CI: `.github/workflows/release.yml` (tag-triggered). Full pipeline + signing + `RELEASE_TOKEN`: §13. |
| Find & Replace | `EdmundCore/Find/FindEngine.swift` (pure search), `TextView/EditorTextView+Find.swift` (match state, highlight drawing, pop animation, `EditorFindHandling`), `edmd/Views/FindBarView.swift` (the bar), `edmd/App/FindController.swift` (mediator); Edit ▸ Find menu in `main.swift` |
| Format bar | `edmd/Views/FormatBarView.swift` (layout + state refresh) and `FormatBarControls.swift` (the controls), on `ChromeBarView.swift` (titlebar-material + hairline base shared with the find bar), `edmd/App/FormatMenu.swift` (the Heading and Callout pulldowns are the same `headingMenu()`/`calloutMenu()` factories as the Format menu — one menu definition, three homes; the Image pulldown is the toolbar's `FormatToolbar.imagePopupMenu()`), `Document.formatBar` (owned by the document; **off by default**, toggled by View ▸ Show/Hide Format Bar, `settings.edit.showFormatBar`, force-hidden in Reading mode). Stacks **above** the find bar, both through `layoutTopBars()` (§6 top-bar insets). Bar is horizontally centred and opaque (a fill under its material, so text scrolling beneath never shows). When the groups don't fit, whole groups move from the trailing end into a `»` pulldown, `NSToolbar`-style (`updateOverflow`, rebuilt per open in `menuNeedsUpdate`) |
| Format-bar on-state | `EdmundCore/Editing/EditorTextView+ActiveStyles.swift` — the read-only counterpart to the toggles: `activeFormattingActions()`, `activeHeadingLevel()`, `activeCalloutType()`, refreshed from `editorDidChange` / `editorSelectionDidChange`. It scans **source delimiters, not rendered attributes**, because the attributes are lossy for this: a heading is also bold, and `==mark==` and a code span are both a background fill. Star *run length* is what separates `*x*` / `**x**` / `***x***`. A callout deliberately does not also light Block Quote (it is one underneath, but the callout pulldown gives the more specific answer). Hover/on chips live on `BarControlChip`; a chip is a fixed-height box centred on the bar's `interior`, **not** on the control's own bounds — sizing it per control made every symbol a different chip height. |
| Standard text menus | `edmd/App/main.swift` — Edit ▸ Spelling and Grammar, Transformations, Speech; stock `NSTextView` actions routed to the first responder. **Substitutions is deliberately excluded** (§8) |
| Spell check | `Editing/EditorTextView+SpellCheck.swift` — AppKit's continuous checker over the raw markdown, filtered. **Skipped:** everything that isn't prose (`skippedRanges`: links — text and URL — images, embeds, wikilinks, code, math, HTML tags, #tags, footnote/block refs; whole fences, display math, HTML blocks, front matter) and anything in `hiddenFont` (a mark under rendered markup draws as a stray dot). A `,`/`;`-joined token of ≤ 3-letter parts (`a,b,c`, `i,ii,iii`) — which NSSpellChecker flags as one word — is re-checked part by part; longer parts (`Hello,world`) are a missing space and stay flagged. **Fresh marks:** restyles are attribute-only, so AppKit never re-checked a word it skipped under the caret; `recomposeDirty` re-checks every restyled block (sparing the caret word only on the edit path, as AppKit does) unless the restyle runs inside `stylingOnly(_:)` (load, scroll promotion, zoom, appearance, theme, view mode, render engine, column width — the text and caret are unchanged), a same-block caret move re-checks its block, and `rescanSpelling` checks the whole document on open and whenever either checking toggle flips. That scan is asynchronous (`requestChecking`): the visible blocks first, then ~8 KB line-aligned chunks one at a time; a chunk's marks apply only if its text is unchanged, and `spellScanGeneration` cancels a superseded scan. NSSpellChecker serializes requests, so a synchronous check issued mid-scan waits for the chunk in flight — the reason for both the small chunks and `stylingOnly`. The per-block re-check is synchronous (`NSSpellChecker.check` + `setSpellingState`): `checkText(in:)` delivers on a later run-loop pass, and `super.handleTextCheckingResults` set no marks for results handed to it directly. AppKit's own pass and the Spelling panel (`checkSpelling`, `showGuessPanel`) go through the same filter. Blocks over 2,000 chars re-check only the caret's line per keystroke. |
| Status bar | `edmd/Views/StatusBarView.swift`, prefs in `Model/StatusBarPrefs.swift` (app-wide; `save` posts `didChangeNotification` so every window's bar follows). View ▸ Show/Hide Status Bar + Always Show Status Bar (≙ `!autoHide`) mirror the toolbar pair; the bar's context menu picks fields only |
| Inspector | `edmd/Views/InspectorViewController.swift` — the right-hand inspector, CotEditor's layout: a row of icon tabs (Info `doc` — not `info.circle`, which is the toolbar's inspector button — then Outline `list.bullet.indent`, the default pane; the selected tab is accent-tinted and, where the symbol has one, its `.fill` variant, Xcode's convention) under the toolbar, then the selected pane. The strip is the format bar's height (`FormatBarView.barHeight`) with its hairline on the same edge and its 12pt glyphs in 22×18 buttons, so the two strips line up across the split; the choice is `AppSettings.inspectorPane`, shared by every window. **Outline** is an `NSOutlineView` whose top-level rows are the headings (from `EditorTextView.outlineHeadings`, nested by `OutlineNode.tree` in `Model/OutlineHeading.swift`); it opens expanded, or folded to two levels past `foldThreshold` headings — decided once, at first fill; a heading the user collapsed stays collapsed across rebuilds. **Info** is a Front Matter section — the first block's top-level `key: value` pairs via `EditorTextView.frontMatterPairs` / `Model/FrontMatter.swift` (not a YAML parser: flat pairs, block lists joined with ", "), refreshed with the outline and hidden when there is none — then Count (words, characters, location, line) and Text Settings (the line ending, under CotEditor's section name). Those fields are pushed from `Document.updateStatusBar` only while the inspector is open; only changed labels are set. Each section is its own `NSGridView`, stacked in a scroll view. Drawn in one colour from the titlebar strip down (`BackgroundView.color`: `windowBackgroundColor` in dark mode, #F2F2F2 in light, a step lighter than the window's #ECECEC); the panes draw no background of their own, as a fill of the same colour measured a shade off. **Full height**: the window has `.fullSizeContentView`, so the inspector item runs up under the toolbar and its grey fills the titlebar above it (the colour change at its edge); its tabs hang below the toolbar by `NSView.belowToolbar` (constraints to the window's `contentLayoutGuide`, pinned in `viewDidMoveToWindow`). The editor pane runs up there too — the content item's `allowsFullHeightLayout = false` did not stop it — so the pane is a `BelowToolbarController` holding `containerView`, and everything in it starts below the toolbar, as before. Not the safe area for either: inside a split item on macOS 14 it misses the toolbar (Folder windows row). The default window is therefore 800×600 as a *content* rect. The window's content view controller is an `EditorSplitViewController` (inspector = `NSSplitViewItem(inspectorWithViewController:)` in both windows; `autosaveName` `EdmundInspector` keeps the open/closed state and width across windows and launches). A folder window shows the same full-height inspector: its file pane runs full height, and the folder toolbar (`FolderToolbar1`) carries its own tracking separator bound to the file's split (§8). Toolbar (id `MainToolbar4`): view mode, then `.inspectorTrackingSeparator` — the divider that continues the split's edge through the toolbar — then the `info.circle` item (`FormatToolbar.inspector`) over the inspector. That item sends `toggleInspector(_:)` up the chain (ours rather than AppKit's `.toggleInspector` for the glyph); View ▸ Show/Hide Inspector goes through `Document.toggleInspectorShown` because the split controller never retitles a menu item. The outline and Info update only while open (0.3s debounce for the outline; the `isCollapsed` observer catches both up on expand). An edit that keeps the heading count and levels retitles the existing `OutlineNode`s in place and reloads only those rows (past 50, one rebuild): a rebuild re-expands every node and drops the selection; a click goes to the heading by index — caret + `scrollCharacterToTop` in Edit/Source, `scrollToBlock` in Read. ReproScript `inspector` / `outline` / `outlineclick` / `inspectortab` drive it (the toolbar button stays disabled without a key window) |
| Folder windows | `edmd/App/FolderDocument.swift` (`FolderDocument`, `FolderWindowController`, `BelowToolbarController`, `FolderWindow`), `edmd/Views/FileBrowserViewController.swift`, `EdmundCore/Model/FolderItem.swift` — a folder opened from the Open panel, a Dock/Finder drop (`public.folder` entry in `Info.plist`), Open Recent or the CLI is typed `public.folder` (`DocumentController.contentType(of:)`) and opens as a read-only `FolderDocument`: one window (tabbing disallowed), a sidebar `NSSplitViewItem` with the file browser running full height behind the toolbar (`.fullSizeContentView`; the placeholder is pinned below it by `NSView.belowToolbar` in `BelowToolbarController`: constraints to the window's `contentLayoutGuide`, because the safe area missed the toolbar inset on macOS 14, and an inset measured in `viewDidLayout` went stale there when AppKit itself moved a nested split item below the toolbar — while a file's pane runs full height and holds its editor below the toolbar itself, so its inspector can run up into the strip), and the clicked file's editor beside it. Each file is an ordinary `Document` built from `makeEditor` / `makeToolbar(identifier: "FolderToolbar1")` / `makeEditorPane` / `attach(to:)` — the same pieces `makeWindowControllers` assembles — with its pane and toolbar cached until it closes. A file switched away from stays open (`files`) while it is among the last `FolderDocument.keptFiles` (8) shown, which skips the re-render on the way back, or while it has unsaved changes; a hidden file's editor stops its idle styling (`detach` clears `isEditorPresentationActive`), a settings change closes the clean hidden ones (`Document.restylableDocuments`), and closing the window asks about each edited one (`FolderWindow.performClose`). The browser: lazily read `FolderItem` tree (folders first, Finder order, `.DS_Store`/`.git` never listed, hidden files behind a context-menu toggle `settings.folder.showsHiddenFiles`), SF Symbol rows laid out as CotEditor's (system sidebar row size), files the editor shouldn't open dimmed and opened in their own app on double-click (`FolderItem.isEditable`: Markdown, plain text, extensionless — not source code, which UTType counts as plain text and the editor would render as Markdown), and a footer laid over the list on the sidebar material (the list insets through `additionalSafeAreaInsets`; a separator shows while rows are under it) with a + pull-down (New File/New Folder: Finder-numbered `Untitled.md` / `untitled folder` in the selected folder, `FolderItem.freeURL`) and a filename filter (filter glyph; 0.3s debounce; keeps the folders above each match; stops at a 20,000-entry budget). Each folder's rows are cached in the browser until its listing or the filter changes (the outline asks per child index), and an FSEvents batch filters once. The context menu, in Finder's order: Open in New Window, Show in Finder | Move to Trash | Rename, Duplicate | Share… | Show Hidden Files, acting on the clicked row (no Open in New Tab: a folder window takes no tabs). File operations are `FolderItem.rename` / `move` / `duplicate` / `trash`, coordinated (`NSFileCoordinator`) so an open `Document`, a file presenter, follows its file; rename, duplicate and drops run off the main thread (`performFileOperation`: a big copy, or a move kept waiting by the open document, would stall the window), then reload and select on main — never from inside the outline's own end-editing, which raised "NSTableView data re-entrancy" live. `FileOutlineView` maps Return to an inline rename (base name selected) and ⌘⌫ to Move to Trash, which is refused while a file at or under the row has unsaved changes (`FolderDocument.hasUnsavedFile(under:)`) and closes the clean ones first (`closeFiles(under:)`). Rows drag onto folders to move (a drop on a file targets its folder) and out to the Finder as a copy; Finder drops copy in, refused when the name exists. No undo for any of these. FSEvents on the root reloads read directories (not NSFilePresenter, which misses uncoordinated writes). View ▸ Show/Hide Sidebar (⌃⌘S) is `FolderWindowController.toggleFolderSidebar(_:)` so it can be retitled. ReproScript `folderopen` / `folderfilter` / `folderaction` (in-process new-file, new-folder, select, rename, type, commit, cancel, duplicate, trash, statusbar) / `folderpoint` (a sidebar point for `realclick`) / `realkey` (real HID keys) drive it; gotchas in §8 |
| Build/packaging | `scripts/build-app.sh` (release build + Sparkle.framework embedding + signing, `--variant sparkle\|adhoc\|mas`), `Package.swift`, `Info.plist`, `Resources/` |
| App Sandbox | The shipping build is sandboxed (`Resources/Edmund-Sparkle.entitlements`: sandbox, user-selected r/w, app-scope bookmarks, print, network client, Sparkle's `-spks`/`-spki` mach-lookup exceptions; `Info.plist` `SUEnableInstallerLauncherService`). Container: `~/Library/Containers/com.i7t5.edmund/` — the sparkle variant signs **with the bundle id** (no `--identifier` override) because the container name and macOS's automatic preferences migration key off the signing id. `Resources/container-migration.plist` moves `Application Support/Edmund` (themes, syntaxes, RaTeX payload) into the container on the first sandboxed launch; verified live 2026-09-15, prefs migrate automatically. Logs: `Log.defaultDirectory` = Application Support/Edmund/Logs (container-native, Settings ▸ Advanced ▸ Show in Finder). Files *beside* a document: Documents/Desktop/Downloads are entitled on the GitHub build (home-relative temporary exceptions); MAS entitles none — App Review scrutinizes exceptions and rejected `files.downloads.read-write` under 2.4.5(i) — so anything else, and everything on MAS, needs a grant. `Model/FolderAccess.swift` (app-scoped bookmarks in `folderGrants`, lazily resolved, scope started once per process; entitled folders read from the running signature via `SecTask`, real home via `getpwuid`) + `Rendering/EditorTextView+FolderAccess.swift` (the `NSOpenPanel`: raised automatically once per folder per launch when a render, in Edit or Read, meets an unreadable local image or a wiki link in an ungranted document folder. It asks for the nearest folder holding the document *and* its images (`FolderAccess.folderToOffer`), so `../images/a.png` works; the document picks those paths, so a folder as broad as home or `~/Projects` is never offered and such an image is asked about only on ⌘-click. A grant posts `.folderAccessGranted`, which redraws every editor and Read page. Also raised from a followed wiki link that can't be read (a target outside the document's folder asks for *its* folder). ⌘-click of a placeholder re-raises it as the retry after Cancel. A parent folder covers everything below it). Gotcha: under the sandbox `fileExists` answers **true** for an ungranted file while the read is denied — gate on `FolderAccess.covers`, never on stat. `-debug.reproScript` / CGEvents need the adhoc variant. **MAS variant** (`--variant mas`): `EDMUND_MAS=1` makes `Package.swift` drop the Sparkle product from the `edmd` target (package dependency stays, so `Package.resolved` never churns); `main.swift` gates the updater + "Check for Updates…", and `Settings/AdvancedSettingsView.swift` gates the Software updates row, behind `#if canImport(Sparkle)`; the script skips embedding, strips the `SU*` keys with `plutil -remove`, signs with `Resources/Edmund.entitlements` (no mach-lookup exceptions). Still ad-hoc signed — App Store Connect certs/provisioning are outside the repo. Crash reports work under the sandbox: MetricKit payloads (§7) replaced the `.ips` scan, which the sandbox can't read. |

Notable subsystems:

- **A draw-only setting needs more than `invalidateLayout` to appear.** The
  layout manager hands back its *cached* fragments, so a paragraph vended as a
  plain `NSTextLayoutFragment` stays plain and the new overdraw never shows
  (measured: a live toggle drew nothing until the next edit). `refreshOverdraw()`
  also pokes the storage with an attributes-only `edited(.editedAttributes, …)`
  — no text change, no restyle, no undo entry — to force a re-vend. Invisibles,
  list indent guides and focus mode all depend on it; the affordances that use
  it are in
  [`architecture/editor-affordances.md`](architecture/editor-affordances.md).

- **Typewriter scroll**: keeps caret vertically centered. Must lay out the
  viewport↔caret span before measuring (else stale TK2 estimates);
  re-centers only on *typing* — a mouse-down sets
  `suppressTypewriterCentering` so click-placing the caret doesn't yank the
  viewport. Centering scrolls, so the mode also needs somewhere to scroll
  *to*: `updateScrollOverscroll` reserves half a clip height of blank space
  above the first line while it is on. Without that slack the first screenful,
  the last screenful and any document shorter than the window can never reach
  center, which is what made the feature read as "doesn't center at all".
- **Overscroll past the ends** (`updateScrollOverscroll`): half a clip height
  below the last line in both modes (so the line being written is never pinned
  to the window's bottom edge, and typewriter scroll can center the last
  line), plus the typewriter-only room above. The space is bought **inside the
  document view** — `textContainerInset.height` grows the frame by twice its
  height and the overridden `textContainerOrigin` decides how that splits
  between the ends (`overscrollTopPad` / `overscrollBottomPad`), followed by an
  explicit `sizeToFit()`, since the frame doesn't track the inset otherwise.
  Not `NSScrollView.contentInsets`: AppKit restricts hit-testing to the scroll
  view's frame *minus* its insets, so half a viewport at each end left a
  zero-height live area and no click anywhere in the window moved the caret
  (§8). `setFrameSize` also floors the view at the clip height, so a document
  shorter than the window still covers it — the area below a short text view
  belongs to the clip view, which swallows clicks. The scroll code still asks
  the clip view for its limits (`clampedScrollY` wraps `constrainBoundsRect`)
  rather than hand-rolling a clamp; `preservingViewportAnchor` is the
  exception and floors at 0 only, since it runs mid-re-tile when the clip
  view's idea of the document height is stale (clamping there yanked the
  viewport ~770pt).
- **Top chrome bars are the one thing that *does* use `contentInsets`**
  (`applyTopBarInset`, `+ContentWidth.swift`). The find and format bars stack
  under the toolbar and hand their combined height to `editor.additionalTopInset`
  via `Document.layoutTopBars()` — the sole writer, so a resize recomputing the
  overscroll can't drop a bar's share. The hit-testing objection above does not
  apply here: the band a top bar costs is the band it covers, so the live area
  only loses what the reader could not click anyway.
  - The inset does **not** shrink the clip view. The clip still spans the whole
    scroll view and the document scrolls *under* the bar; what moves is the
    scroll range's top end, from 0 to `-inset`. So the bars add no document
    height — no overscroll, unlike the ends above.
  - Every conversion between clip coordinates and "the top of what the reader
    can see" must therefore add `viewportTopInset`, and use
    `visibleContentHeight` (clip height *minus* the bars) where it used to use
    the clip height. Typewriter centering, `scrollCharacterToTop` and
    `topmostVisibleCharacterOffset` all do.
  - **Sample the scroll origin *before* assigning the inset.** Shrinking it
    re-clamps the clip view immediately, so an origin read afterwards has
    already absorbed part of the delta — subtracting it again scrolled the
    document *down* by a bar's height when a bar closed. Covered by
    `TopBarInsetTests`.
  - Set `automaticallyAdjustsContentInsets = false` first, or AppKit recomputes
    the insets from the titlebar and stamps on the bars' value.
- **Content width** (`+ContentWidth.swift`): an **absolute physical**
  max-column width — set in cm/in in Settings, stored as cm, converted to
  points via the display's real PPI (`NSScreen.physicalPPI`, from
  `CGDisplayScreenSize`; long edge ÷ long edge, because `frame` rotates with
  a portrait display and the mm size doesn't — #324). Applied as a symmetric `textContainerInset.width`
  cap: wider windows center the column, narrower ones fill. Recomputed on
  resize and on moving to a differently-scaled display
  (`NSWindow.didChangeScreenNotification`). Tables and image overlays bake geometry into styled
  attributes: a coalesced common-mode timer compares the usable container width
  and restyles those blocks outside the resize pass,
  including during live resizing, at most 30 times per second. The pending
  one-shot timer applies the final width after the drag ends. A one-off
  change outside a drag (zoom, the column-width setting) skips the timer and
  takes the next run-loop hop, so it lands before the frame draws. Comparing the
  inset alone misses narrower windows with fixed margins. The refresh
  preserves the viewport, waits out
  marked text/pending edits, and uses the existing lazy dirty-block path for
  offscreen work. Image sizes are baked at render time (§5 `fragmentOverlay`),
  so TextKit reflow alone cannot resize them.
- **Format menu & shortcuts**: pure AppKit (no SwiftUI scene, so SwiftUI
  `Commands` isn't an option). `FormatMenu.swift` is a declarative command
  table (`MenuCommand` + `Shortcut`, each with a stable `id` so a later pass
  can read per-command shortcut overrides from UserDefaults). Items use a
  nil target and route through the responder chain to the focused
  `EditorTextView`'s `@objc format…` actions — same wiring as undo/redo.
  Actions funnel through two primitives in `+FormattingCore.swift`:
  `applyFormattingEdit` (single contiguous edit, modeled on the Tab-indent
  path) and `applyWholeDocumentEdit` (non-contiguous, e.g. footnotes).
- **View modes**: ⌘E (View menu + toolbar button) *toggles* editing ↔ Read
  via `Document.toggleViewMode`. **Source is not a third toggle stop** —
  it's a persisted preference (`AppSettings.sourceMode`, View ▸ Show
  Source in Editor): when on, the editing half of the toggle is Source
  instead of Edit, and a freshly opened document honors it. Every toolbar
  button is a plain bordered `NSToolbarItem` (image + `isBordered`, no
  custom view), so AppKit gives them one size, hover and Icon-and-Text
  label layout; none carries a right-click menu (§8). Toolbar has
  `allowsUserCustomization = true` (an AppKit `NSToolbar` feature).
- **Read mode is a separate WKWebView**, not an editor styling mode.
  `.reading` swaps the editor's scroll view for a `ReadModeWebView`
  rendering themed HTML (`Export/`); Edit and Source stay on the
  `EditorTextView`. One parser, two back-ends (`SpanCollector` → editor
  attributes, `HTMLRenderer` → HTML), same `EditorTheme` via `HTMLTheme` —
  the two can't drift. Sandboxed: JS disabled, `script-src 'none'` CSP,
  `baseURL: nil`, every asset inlined as data URIs; remote images off by
  default (`ReadRenderOptions.allowRemoteImages`); external
  `http`/`https`/`mailto` links open in the browser, `file:`/unknown
  schemes cancelled; wikilinks/relative links use private
  `x-edmund-wiki:`/`x-edmund-link:` schemes the nav coordinator intercepts.
  The same channel carries the two in-page actions: a code block's copy
  button (`x-edmund-copy:<base64>`, handled in the web view) and a task
  item's checkbox (`x-edmund-task:<sourceLine>` → `ReadModeWebView.onToggleTask`
  → `Document` → `editor.toggleTask(atLine:)` on the hidden editor, then
  `setTaskChecked` patches the box's DOM in place over the host-side JS
  channel — never a reload, which blanks a frame and lands the scroll only
  as near as the anchor restore can; formatting edits post no
  `NSText.didChangeNotification`, so nothing else refreshes). Line numbers in that HTML are **source**
  lines: `HTMLRenderer.preprocess` strips front matter and block `%%` comments
  before swift-markdown parses, and reports what it cut so `originalLine`
  can map back — the `edmund-l<N>` anchors below use the same map.
  **View ▸ Show Web Inspector (⌥⌘I)** is a semi-toggle on `Document`, not on the web
  view, so it works from Edit too: it switches to Read and opens WebKit's
  private `_inspector`, and closes it when already up; entering Edit always
  hides it. The read view's context menu carries the same item as "Inspect
  Element", with WebKit's own duplicate removed.
  **Export To ▸ PDF… / Print… (⌘P)** run the same HTML through
  `WKWebView.printOperation` (`MarkdownPrinter`; vector text, math is
  high-DPI PNG). The PDF is named after the document minus its extension —
  Print via `NSPrintOperation.jobTitle`, since the page has no `<title>`.
  **File ▸ Export To ▸** follows Pages' Export To: PDF, HTML, Plain Text,
  Rich Text Format (RTF, or RTFD with pictures), Markdown with Embedded
  Images — shared formats in Pages' order, the app's own format last. Rich
  Text is the HTML through AppKit's importer; Plain Text is built from the
  source. **Edit ▸ Copy As ▸ Plain Text / Rich Text** puts the same
  conversions of the selection on the clipboard (Rich Text as one item with
  RTF(D), HTML and plain-text forms); greyed out without a selection or
  outside the editor. Full spec: `docs/architecture/reader-and-export.md`.
- **Find & Replace** (in-document, ⌘F / ⌥⌘F / ⌘G / ⇧⌘G): **not**
  `NSTextFinder` — it renders the system bar rather than the Notes look, and
  its highlighting drives `NSLayoutManager`, which the TextKit 2 tripwire
  (§2) forbids. Instead: `FindEngine` is a pure `NSString.range(of:)` scan
  (case-sensitive / whole-word options, no regex) over `rawSource`; because
  of the identity invariant, search index == raw index == display index, so
  there is **no offset mapping**. Highlighting is **draw-only** — a
  `drawBackground(in:)` override fills rects from
  `enumerateTextSegments(in:type:.highlight)`, offset by
  `textContainerOrigin` — so it never writes attributes into storage and
  can't perturb recompose. Navigation never moves the caret (that would
  trigger the active-block-renders-raw recompose); it scrolls via
  `revealFindMatch`, which leaves an already-visible match alone and
  otherwise puts the hit's line at the top. Every match gets a grey resting
  background; the one just navigated to also gets a Preview-style "pop" — a
  drop-shadowed rounded yellow box that springs in from a larger scale with
  an `easeOutBack` overshoot, holds, then fades, driven by a `CADisplayLink`
  (`emphasisSpring`, `emphasisHold`, `emphasisFade`, `startScale` in
  `+Find.swift`). Replace / Replace All are the
  only paths that touch text and go through the sanctioned edit cycle (§4),
  Replace All rebuilding the source back-to-front so it lands as one undo
  step. EdmundCore stays unaware of the controller via the
  `EditorFindHandling` protocol — the same decoupling as
  `contextFontMenuProvider`. The bar itself is an `NSGridView` (2×2) so the
  two fields share a left edge and the `‹ ›` / `Replace|All` clusters share
  theirs; find-only is one row and toggling Replace reveals the second and
  moves **Done** down onto it, with a hairline along the bar's bottom edge
  (whichever row is last) matching the toolbar separator.
  **Keyboard model.** ⌘F and ⌥⌘F each *toggle their own* bar — the shortcut
  for the bar already showing closes it, the other switches to it, so ⌘F from
  the replace bar drops the replace row rather than closing outright:

  | from | ⌘F | ⌥⌘F |
  | --- | --- | --- |
  | closed | find | replace |
  | find | closed | replace |
  | replace | find | closed |

  Return / ⇧Return in the search field step to the next / previous match, as
  do ⌘G / ⇧⌘G. Tab walks the bar in visual order and wraps — including
  *inside* the segmented controls, so `‹`, `›`, `Replace` and `All` are each
  individually reachable — and ⇧Tab walks it in reverse. Both behaviours
  needed AppKit worked around; see §8.
- **Mode-switch viewport sync** (Edit ↔ Read, line-accurate both ways):
  read HTML blocks carry `id="edmund-l<startLine>"` anchors; scroll maps as
  (anchor line, fraction-into-block) via API-injected `evaluateJavaScript`
  (a trusted channel — content-JS-off and the CSP don't gate it); both
  directions share the same `lineCount` denominator so an untouched round
  trip is a fixed point; both swaps are deferred so no intermediate frame
  shows. Full spec: `docs/architecture/reader-and-export.md`. Two hard-won
  gotchas (§8): capture the anchor *before* the `viewMode` setter runs;
  far scrolls must style-then-lay-out everything above the target before
  measuring.

---

## 7. Settings & persistence

- `AppSettings` (`edmd/Settings`) = UserDefaults keys + typed accessors.
  SwiftUI panes use `@AppStorage`. Live changes broadcast to every open
  `Document.editor` (the font/line-height/content-width `applyTo…` helpers).
- **Eight panes**, built by `SettingsWindowController.addPane`: General,
  Appearance, Themes, Edit, Syntax, Key Bindings, Extensions, Advanced. Keys are
  namespaced to match (`settings.<pane>.<name>`), so the key tells you which
  pane owns it. There is no "Markdown" pane — the Markdown feature toggles
  (§6) live under `settings.syntax.*`.
- **Appearance and Themes are separate on purpose.** Appearance owns typography
  and the broad choices (light/dark, the measure, both faces, line height, the
  per-script cascade); Themes owns color, and is the authoring pane — it makes
  and edits themes. Fonts were briefly a third *theme kind*, named by an editor
  theme; that added a third noun with an assignment between it and the others,
  and it let the light↔dark switch change the reader's typeface. A writing app's
  font is chosen once and kept, so it is a setting, and a theme is a color
  scheme. Typography keys therefore keep their old `Editor*` names
  (`EditorFontName`, `EditorLineSpacing`, …) rather than moving to a
  `settings.font.*` namespace: they are the shipped keys, and renaming them
  would strand every existing install.
- **Themes are JSON, loaded by `ThemeStore`** (§`Sources/EdmundCore/Model/`).
  Two kinds — `GeneralTheme` (editor chrome) and `SyntaxTheme` (code tokens) —
  each declaring the appearance it is legible on; the app holds one active theme
  per kind per appearance and swaps on light↔dark. A file's stem is the theme's
  `name` and the value stored in settings, so renaming touches `displayName`
  only. Bundled themes load first and a user file of the same name shadows one,
  which is what lets a shipped theme be edited without being replaced and
  restored by deleting the shadow. A `nil` color means "use the platform default
  for this role" and is resolved at the call site, beside the value it falls
  back to — not the same as missing data, because a semantic color like
  `NSColor.textColor` tracks Increase Contrast and a hex cannot. The per-script font cascade is NOT a
  pane: it is the "Fonts by script" box in the Manage font themes sheet
  (Appearance ▸ Manage…, `FontThemesSheet.swift`)
  (`EditorFontCascade` = `[script: family]` dict, `EditorFontCascadeSizeRatios`
  = `[script: ratio]` — ratios of the body size, so zoom and body-size changes
  scale the cascade for free; unset scripts keep the system fallback). The
  sheet's theme list is the pane's picker by another means: selecting a row
  writes the same `themeFont` binding and the pane's `onChange` applies it,
  because `FontSettings` edits only the live preset. Only the sheet writes
  edits into that preset (`FontSettings.writesPreset`); a pane edit changes
  the screen alone, and the popup reads Custom (Unsaved) while `FontSettings.matches`
  is false. Every column-2 cell in
  the Appearance Grid is `maxWidth: .infinity` with fixed-width labels, or
  the Grid hands the pane's slack to the label column.
- This section owns the *mechanism* and the settings with non-obvious
  behavior, not the full key list — that inventory drifts fastest and lives in
  `.claude/skills/edmund-config-and-flags/`. Grep
  `Sources/edmd/Settings/AppSettings.swift` for the current truth.
- Theme/appearance/fonts flow into `EditorTheme` → the editor's derived
  `bodyFont`, colors, paragraph styles.
- **Max content width** persists as **centimetres** (`maxContentWidthCm`);
  cm/in is a display unit (`contentWidthUnit`), the column is always
  physical (§6). Default is locale-aware — 5 in (US) / 12 cm (elsewhere) —
  and is the slider's magnetic snap point; slider range: 3 in floor → the
  screen's physical width (`NSScreen.physicalWidthCm`).
- **Window size and position** persist as the last window's full **frame**
  (`settings.window.lastWidth`/`lastHeight`/`lastOriginX`/`lastOriginY`, saved
  on resize and move, never in full screen) — §8 on why frame, not content
  size. An origin no screen shows (`AppSettings.reachableFrame`) falls back to
  centering. Every window opens at the same saved frame (no cascade).
- **"Reopen windows from last session" (`reopenWindows`) has to be enforced in
  two places**, because AppKit brings work back by two independent routes:
  1. *Window restoration.* Document windows are `isRestorable = true` for the
     whole session so a crash can hand back unsaved work;
     `AppDelegate.applicationShouldTerminate` clears the flag on a **clean**
     quit when the preference is off, so nothing is archived. A blank untitled
     document is the exception: it holds nothing a crash could hand back, so
     `Document` leaves its window unarchived and gives it the flag on the first
     edit (`updateChangeCount`) instead. An *unclean* exit never runs
     `applicationShouldTerminate`, and what AppKit restores from that archive
     arrives through `NSDocumentController`'s own restoration path
     (`_restorePersistentDocumentWithState:` → `_openUntitledDocumentOfType:`),
     which neither route-2's `reopenDocument` nor
     `applicationShouldOpenUntitledFile` sees — so a blank window that *is*
     archived cannot be stopped downstream.
  2. *Drafts.* With autosave-in-place on (`Document.autosavesInPlace` =
     `autoSaveWithVersions`, default on), every unsaved **untitled** document is
     kept by AppKit as a draft in `~/Library/Autosave Information/Unsaved edmd
     Document N.md` (`edmd` = the executable name) and reopened at the next
     launch through
     `NSDocumentController.reopenDocument(for:withContentsOf:display:)`. That
     route ignores `isRestorable` entirely, so route 1 never reached it: stale
     drafts came back at *every* launch and stacked up as "Untitled",
     "Untitled 2", … on top of the blank launch document.
     `DocumentController.reopenDocument` overrides it and skips drafts
     (`urlOrNil == nil`) when the preference is off. It only skips the reopen —
     the draft files are never deleted. Once skipped, AppKit drops the draft
     from its restore record, so turning the preference back on later does not
     resurrect old drafts; the file is still on disk.

  The blank-document-on-startup preference (`startupAction`) has its own pair of
  routes, and they are easy to double up: at launch AppKit asks
  `applicationShouldOpenUntitledFile`, but on a *reopen* (Dock click, or opening
  the still-running app again) it asks `applicationShouldHandleReopen` first and
  then — if that returns `true` — runs its own handling, which for a document app
  with no windows opens an untitled document through
  `applicationShouldOpenUntitledFile` as well. Making the document in the reopen
  delegate *and* returning `true` therefore produced two blank windows (#278);
  the delegate returns `false` once it has handled the no-window case.
  Miniaturized windows count as visible, so that branch only runs when there is
  genuinely nothing to bring back.
- **The file changing on disk** is AppKit's policy, with two Edmund pieces
  (`Document.swift`, "Watching the file on disk"; #293). A clean document
  reloads; a dirty one gets AppKit's own "changed by another application"
  sheet (Save Anyway / Revert / Save As) at its next (auto)save — no custom
  alert, the wording is Apple's. Piece 1: every reload lands in
  `revert(toContentsOf:ofType:)`, and `read(from:ofType:)` only parks the
  text in `pendingContent`, so the override adopts it into the editor (caret
  clamped, Read view refreshed) — without it the revert cleared the change
  count while the editor kept the old text, and the next save wrote that back
  over the other app's changes. Piece 2: AppKit's file presenter only hears
  *coordinated* writes (other Cocoa apps); CLI tools, git, vim, VS Code write
  without coordination, so a kqueue `DispatchSource` on `fileURL` re-arms
  across atomic replaces and calls `revert` when the modification date no
  longer matches and the document is clean. Our own save also fires it, but
  the dates match by then, so it is a no-op.
- **Diagnostic logging** (`EdmundCore/Diagnostics/Log.swift`): file logger,
  off by default in release and on by default in DEBUG builds
  (`AppSettings.diagnosticsDefault`). `Log.{debug,info,error}(_:category:)` and
  `Log.measure(_:) { … }` (single-line durations) write to
  `Log.defaultDirectory/edmund-YYYY-MM-DD.log`
  (`~/Library/Application Support/Edmund/Logs`, container-relative when
  sandboxed) on a private serial queue. One
  compile-time level threshold (DEBUG = `debug`+; release = `info`+); the
  user only toggles on/off and picks retention (Settings ▸ General ▸
  Diagnostics). `AppSettings.applyLogging()` pushes toggle/retention into
  `Log.configure` at launch and on change; retention is pruned there.
- **Crash reports** (`EdmundCore/Diagnostics/CrashReporter.swift`),
  CotEditor-style — no server, nothing uploaded by Edmund. A MetricKit
  subscriber (held by `AppDelegate`) receives last session's crash on the
  next launch; `CrashReport.parse` turns the payload JSON into versions,
  exception/signal and the attributed thread's frames (`binary +0xoffset
  (UUID)`, innermost first). `AppDelegate.offerCrashReport` shows "Edmund
  quit unexpectedly." with **Report on GitHub…** / **Ignore** / Don't ask
  again; Report opens a prefilled `issues/new` URL (label `bug`, ≤12 frames)
  and puts the full JSON on the clipboard. Gated by
  `AppSettings.offerCrashReports` (default on; Settings ▸ Advanced). Payloads
  carry no home path or file names, unlike the `.ips` files this replaced
  (which the sandbox can't read anyway). Symbolicate with the release's
  `edmd-<version>.dSYM.zip` (attached by `release.yml` / `release.sh`),
  matched on binary UUID: `atos -o edmd.dSYM -arch arm64 -l 0x100000000
  <0x100000000 + offset>`. macOS can't simulate a payload; DEBUG builds take
  `-debug.fakeCrashReport <payload.json>` to drive the real prompt.

---

## 8. Quirks & gotchas (will bite you)

### Build, signing & packaging

- **Build with the compiler CI builds with.** CI is macos-15 with Xcode pinned
  to 16.2, which is **Swift 6.0.3** (macos-14, retired 2026-11-02, got it from
  `latest-stable`). Since 2026-08-10 the local CLI
  matches it: the `TOOLCHAINS` export in `~/.zshrc` is commented out, so
  `swift --version` reports 6.0.3 and a green local `swift test` means what it
  says. The swift.org 6.3.3 toolchain is still installed for one-offs
  (`TOOLCHAINS=org.swift.633202606251a swift build`) — but it is **newer than
  CI**, and newer accepts what CI rejects. Two ways that has already cost a red
  `test` run:
  - SwiftUI's `View` is `@MainActor @preconcurrency`, so on 6.0.3 a `static
    func` on a `View` is inferred main-actor-isolated and a synchronous test
    suite cannot call it (PR #249). Mark such helpers `nonisolated`.
  - An **unapplied method reference** is inferred on 6.0.3 as throwing *and* as
    losing its actor isolation, so `forEach(removeTrackingArea)` and
    `compactMap(Self.chip(of:))` failed to compile there and nowhere here
    (PR #270). Spell the argument out: `forEach { removeTrackingArea($0) }`.
  If you do run 6.3.3 for something, check parity before pushing with the
  toolchain named explicitly, into a scratch path so it can't poison `.build`:
  `TOOLCHAINS=com.apple.dt.toolchain.XcodeDefault swift test --scratch-path /tmp/ci-build`.
  (Naming the toolchain beats `env -u TOOLCHAINS`: an agent in a worktree
  session has its `env` wrappers refused, since the harness can't see what they
  do to the command inside.)
- **SwiftMath fonts**: `build-app.sh` must copy `*.bundle` into the `.app`
  root (it does). Without it the app **crashes the instant it renders any
  LaTeX**.
- **Sparkle codesign — must seal the whole bundle**: Sparkle re-validates
  the downloaded update's Apple code signature (`SUUpdateValidator`); a
  bundle that reports as signed but fails `SecStaticCodeCheckValidity` is
  rejected as *"The update is improperly signed…"*. The old script signed
  only the main binary (no `_CodeSignature/CodeResources`) — **every
  Sparkle update failed** (the v0.1.0→0.1.1 error). Fix: `build-app.sh`
  signs inside-out — Sparkle.framework with `--deep`, all three appexes
  (Quick Look preview and thumbnail, and the Open in Edmund action
  `EdmundOpenFolder`), each with its own entitlements — then seals the
  outer `.app` **without** `--deep` (it would re-sign the appexes and strip
  their sandbox entitlements)
  while the root holds only `Contents/`, then copies the SwiftPM resource
  bundles in **after** signing (they must sit at the bundle root — the
  generated `Bundle.module` accessor is hardcoded to `Bundle.main.bundleURL` —
  and codesign refuses to seal with any item at the root). Each appex gets the
  same treatment: its bundles go at its root after it is signed, before the
  outer seal. Those unsealed root items make
  `codesign --verify` (CLI) and `--strict` complain, but Sparkle's actual
  check (`SecStaticCodeCheckValidityWithErrors` +
  `kSecCSCheckAllArchitectures`, non-strict) tolerates it — verified
  against that exact API. Developer ID + notarization would be cleaner;
  ad-hoc is the current limit.
- **Sparkle keypair**: public key in `Info.plist` `SUPublicEDKey`, private
  key in the login keychain **and** the CI secret `SPARKLE_ED_PRIVATE_KEY`.
  Don't let them diverge. Details: §13.
- **`create-dmg` — npm only, three quirks**: install via **npm**
  (`npm install --global create-dmg`), not Homebrew — different tools,
  incompatible CLIs; needs Node ≥20. Exits **2** (not 0) when it can't
  Developer-ID-sign (we ship ad-hoc) but still produces the `.dmg` —
  `release.sh` and CI use `|| true` then verify the file exists. Names the
  output `"Edmund <version>.dmg"` (space); both scripts rename to
  `Edmund-<version>.dmg` before signing/uploading.
- **Stale builds**: `swift build` (debug *and* release) can print `Build
  complete!` after compiling a changed file **without relinking `edmd`** —
  you run old code. Detect: grep
  `strings .build/arm64-apple-macosx/debug/edmd` for a long string literal
  unique to the new code (literals ≤15 bytes are stored inline on arm64 and
  never appear). Cure: `swift package clean`; if a visual change "doesn't
  take", `rm -rf .build` and rebuild. `shasum` the binary to confirm it
  changed. Never hand-delete `.build/…/edmd.build/` — corrupts the
  output-file-map and wedges the target until a full clean.

### Running & verifying the app

- **ReproScript moves windows to a Retina screen.** `front`, `resizewindow`
  and `settingspane` move a window that sits on a 1x screen to a Retina one
  (a 1x capture has half the pixels), so on a Mac with a 1x display attached
  the window's screen, and so its geometry, differs from where AppKit put it.
- **`open Edmund.app` foregrounds a running instance** instead of
  relaunching. `pkill -x edmd` first, or launch the binary directly
  (`build/Edmund.app/Contents/MacOS/edmd file.md &`).
- **Screencapture for visual verification**: capture by window id (reliable
  even if not frontmost): `CGWindowListCopyWindowInfo` → find by
  `kCGWindowName` → `screencapture -x -o -l<id> out.png`. Crop by detected
  window bounds (the wallpaper defeats brightness-based auto-crop).
  **Never `screencapture -R <rect>`** — it grabs whatever window is in front,
  which on a machine the maintainer is using is their browser (this has
  produced screenshots of Trello and of the agent's own terminal), and the
  reflex fix — `osascript … set frontmost` plus `keystroke` — then types into
  whoever holds focus. Use
  `.claude/skills/edmund-live-repro-and-diagnostics/scripts/ui-harness.sh capture`
  and drive input with `-debug.reproScript` (in-process, no focus steal).
  A `PreToolUse` hook (`.claude/hooks/guard-focus-steal.sh`) denies both
  patterns. After
  many rapid launch/kill cycles window-server state can glitch (tiny
  windows, state restoration) —
  `rm -rf ~/Library/"Saved Application State"/com.i7t5.edmund.savedState`
  and relaunch.
- **Settings panes render offscreen** (DEBUG builds): `.build/debug/edmd
  -debug.render pane:Appearance -debug.renderOut out.png [-debug.renderDark YES]
  -debug.disableUpdater YES` — also `editor:<name>` / `syntax:<name>` for a
  theme's detail box and `sheet:FontThemes` for the Manage font themes sheet
  (`Sources/edmd/App/SettingsRender.swift`). Live
  `screencapture` has never worked for these panes; use this, don't
  hand-build a scaffold. It captures through ScreenCaptureKit, which needs
  Screen Recording granted to the launching process; without it the render
  exits with `could not capture window <id>`. `-debug.themesRoot <dir>` points
  `ThemeStore.userThemesRoot` elsewhere; an empty dir shows only the shipped
  themes (help-book screenshots on a Mac with edited built-ins). The other way
  in: ReproScript `settingspane <png> <pane>` renders a live pane's content
  view with `cacheDisplay`, logs its Help button's bottom and trailing insets,
  and takes no focus.
- **Focus rings and selection emphasis need a key window,** and only an
  instance started through LaunchServices can become key — which has no
  Screen Recording grant of its own. So: `open -n <bundle> --stdout out.txt
  --args -debug.render pane:Appearance -debug.renderHold 20 …`; the render
  prints `window <id>` and stays up, and the shell (which holds the grant)
  runs `screencapture -x -o -l<id>`. A pane's attached sheet is the window
  captured. `-debug.openFontThemes YES` opens Manage… and
  `-debug.renameFontTheme YES` puts its selected row into rename; the rename is
  never committed, since the render exits.
- **Counting an app's windows is the flakiest measurement in this repo — don't
  trust one source.** `CGWindowListCopyWindowInfo(.optionAll)` (what
  `winid.swift` uses) lists windows the app has already *closed*, so a stale
  entry reads as a window that is still open — enough to invent a bug that
  isn't there. `.optionOnScreenOnly` fixes that but lists nothing for an app
  launched with `open -g` (backgrounded), and System Events' `name of every
  window` is intermittently empty for a process that was never activated or was
  started by exec'ing the binary. Cross-check at least two, and when the answer
  actually matters, ask the app: a temporary probe that appends to a file from
  `Document.makeWindowControllers` counts documents exactly, needs no focus, and
  works before `Log.configure` has run (the logger silently drops everything
  emitted earlier in launch, including from `applicationShouldOpenUntitledFile`).
  `Thread.callStackSymbols` in that probe is what names the *creator* of a
  surprise window — the AppKit frames say whether it came from restoration,
  draft reopening, or the delegate.
- **State restoration needs a signed bundle.** An unsigned debug build never
  restores anything, so restoration bugs are invisible in the usual
  `build/EdmundDbg.app` loop. Reproduce with a *signed* release clone under its
  own bundle id (`scripts/build-app.sh`, then `PlistBuddy` the
  `CFBundleIdentifier` to e.g. `com.i7t5.edmundrepro` and `codesign -s -`) so
  the run has its own defaults and its own saved state and can never disturb the
  maintainer's installed Edmund. `codesign --deep` fails with "unsealed contents
  present in the bundle root" until the SwiftPM `*.bundle` resources at the
  `.app` root and both appex roots (`EdmundQuickLook.appex`,
  `EdmundThumbnail.appex`) are moved aside and put back after
  signing. Note the isolated
  clone still shares `~/Library/Autosave Information` and the "Unsaved edmd
  Document" namespace with the real app — a draft it reopens may be the
  maintainer's.
- **Visual work is measured, not eyeballed — and the measuring rig is
  reusable.** Aligning chrome takes a dozen launch/state/capture/measure cycles;
  `.claude/skills/edmund-live-repro-and-diagnostics/scripts/ui-harness.sh` and
  `ui-measure.py` are that loop, already encoding the flaky bits (AX-driven
  clicks, appearance forced per-launch via `-settings.appearance.mode`, capture
  by window id without stealing focus). Extend them for new surfaces rather than
  rebuilding one-off shell; they are permanent fixtures, not scratch files.
- **Don't drive the Settings window with System Events** to capture a pane.
  `click at {x, y}` is a no-op, the toolbar's pane items are intermittently
  absent from the AX element list, and the window frequently opens
  off-screen — where `CGWindowListCopyWindowInfo(.optionOnScreenOnly)`
  can't see it and `screencapture -R` grabs whatever else occupies that
  rect (another agent's window, in a parallel-worktree session). Instead
  add a temporary `showSettings(nil)` + `selectedTabViewItemIndex = N` in
  `applicationDidFinishLaunching`, build, capture by window id, then revert.
  Deterministic and needs no accessibility at all. Note
  `kCGWindowOwnerPID` bridges to `Int`, not `Int32` — the wrong cast
  silently matches nothing.

### TextKit 2 layout & geometry

- **Width not known at first styling**: on load the view may be unsized, so
  anything that bakes the content width (e.g. callout header images)
  renders at a fallback width until a width-settled re-render. Prefer real
  wrapping text over width-baked images.
- **`NSScrollView.contentInsets` kill hit-testing.** AppKit restricts the
  scroll view's content area — and with it every click — to the frame *minus*
  its insets. Reserving half a viewport at each end for typewriter scroll left
  a zero-height live area: the caret stopped following clicks anywhere in the
  window, with nothing wrong in the mouse or selection code. Reserve blank
  space **inside the document view** instead, so every point of the window is
  still over the text view and a click in a blank band lands on the nearest
  character. The exception is a band that is *covered by chrome* — the top
  bars (§6) do use `contentInsets`, because the clicks that inset costs are
  clicks the bar was going to eat regardless. The test is not "is it an inset"
  but "would the reader have been able to click there".
- **`textContainerOrigin.y` is not the inset you set, and the default is
  OS-dependent.** AppKit splits the leftover space between the view's frame
  and the text container's own height, so the origin comes back as
  `(frameHeight - containerHeight)/2` — the inset cancels out. macOS 15
  returned 160 for an inset of 160; macos-14 CI returned 135 and clamped
  typewriter scroll's first line 14pt low (green locally, red on CI, twice).
  `textContainerOrigin` is a documented override point, so Edmund owns the
  value (`EditorTextView.swift`): the pad is exact, identical on every OS, and
  can be asymmetric — which the symmetric `textContainerInset` alone can't
  express. TextKit 2 lays fragments out against the override. Note the frame
  follows an inset change only after an explicit `sizeToFit()`;
  `layoutIfNeeded` leaves it stale. **Measure inset behavior on a flipped
  document view** — probing with a plain `NSView` inverts which end each inset
  extends and produced exactly the wrong conclusion here.
- **Attribute-only changes don't re-measure geometry in TK2**: after
  restyling a block whose height/indent changed, `invalidateLayout(for:)`
  its range or the fragment keeps a stale frame (empty bands / clipped
  lines). `recomposeDirty` and the idle drain do this; new paths must too.
- **TK2 height *estimates* are the root of most viewport glitches.** A
  fragment has a real frame only once laid out; everything else (and total
  document height) is an estimate corrected as layout reaches it — that's
  the scroller jumping and scroll-to-target landing wrong (a documented TK2
  limitation; even TextEdit shows it). Mitigations: docs ≤
  `fullLayoutMaxLength` (100k UTF-16) are kept **fully laid out** by a
  coalesced next-run-loop settle (`scheduleFullLayoutSettle`, wrapped in
  `preservingViewportAnchor` so corrections never shift what's on screen;
  a restyled table's invalid rows are laid out first, see "A restyled table
  has no layout" below);
  `centerViewportOnCaret` re-measures after its first scroll and corrects
  the residual; undo/redo avoids resetting layout at all (§4). Never trust
  an off-screen fragment's y-coordinate without laying out the span first.
- **TK2 can strand content above the document origin.** Edits near the top
  of a tall document can leave the first fragment at negative y — first
  line unreachable, scroller already at top. `repairContentAboveOrigin`
  (run by the layout settle) detects a negative first-fragment origin and
  re-lays start→viewport inside `preservingViewportAnchor`.
- **A selection taller than the viewport must be revealed at its *nearest*
  end** (`scrollRangeToVisible` override): always revealing the top fought
  drag-selection autoscroll and oscillated the viewport mid-drag.
- **A bitmap overlay must land on the device grid or it gets resampled** —
  and a resampled bitmap reads as *bolder*, not blurrier, because the same
  ink spreads over more pixels. Both halves matter: the destination size
  must be a whole number of device pixels (an `NSImage`'s point size is
  rounded independently of its pixel count, so `image.size` usually is
  *not*), and the origin must be a whole device pixel (a text baseline, or
  a centered x, never is). `mathOverlay` snaps the size; `deviceAligned`
  (`DecoratedTextLayoutFragment.swift`) snaps the origin in *device* space, since a
  scrolled clip view can leave the CTM's translation on a fraction of a
  point. Measured on RaTeX equations before the fix: +32–38% inked device
  pixels at the same total ink, with solid-coverage pixels collapsing
  (173 → 31). Read mode pins its `<img>` to the PNG's exact pixel count for
  the same reason (`DocumentHTML.fillMath`).
- **CoreSVG (`NSImage(data:)` on an SVG) ignores CSS custom properties,
  `color-mix()` and `<marker>`** — and fails *quietly*: unresolved colours
  draw black, markers draw nothing, so a beautiful-mermaid diagram comes out
  as black boxes with no labels or arrowheads. It does honour `<style>` class
  rules, `<text>`, `text-anchor`, `opacity`, `stroke-dasharray`, `transform`.
  `Diagrams/MermaidSVGFlattener.swift` rewrites exactly those three and
  nothing else; the result is a vector-backed rep, so Mermaid's Edit-mode
  overlay needs none of the device-grid snapping above. Read mode hands
  WebKit the original — never the flattened form.

### Edit, selection & storage integrity

- **`updateDragTypeRegistration()` is a no-op during `commonInit`.** Measured:
  `registeredDraggedTypes` stays empty after calling it there, so an
  overridden `acceptableDragTypes` never reaches the drag system and drops
  silently do nothing — until something later flips `isEditable` (the
  `viewMode` setter does), at which point AppKit re-registers on its own and
  the feature spontaneously starts working. Register explicitly
  (`registerForDraggedTypes(acceptableDragTypes)`) instead. AppKit's later
  re-registration reads the same overridden property, so it survives Read-mode
  round trips — there is a test pinning that (`ImageDropTests`).
- **`readSelection(from:type:)` serves drag *and* paste.** It is the hook
  NSTextView's drag destination calls after moving the insertion point to the
  drop location — but `readablePasteboardTypes` also drives `paste:`, so a
  type added for dropping changes pasting too. Image drops no longer reach
  it: the attach flow's own `performDragOperation`
  (`Editing/EditorTextView+ImageAttachments.swift`) takes them. For a
  non-image file drop, `readSelection` declines `.fileURL`, so AppKit falls
  through to the next type and pastes the path as text. Order
  matters: a Finder drag carries a file URL **and** a plain-string path, and
  the first supported type wins, so `.fileURL` has to lead or a drop pastes a
  bare path (`Editing/EditorTextView+ImageDrop.swift`).
- **Never mutate storage while an IME is composing (`hasMarkedText()`)**:
  during composition storage holds the provisional marked text, so
  `storage == rawSource` is transiently false and `didChangeText` defers
  syncing until commit. Styling that runs
  `beginEditing`/`setAttributes`/`invalidateLayout` mid-composition can
  strand the marked text in the input context — `didChangeText` then keeps
  bailing on its own guard and every later edit drifts the caret (the old
  "delete-drift" bug). Every storage-touching styling path must guard
  `!hasMarkedText()` — including async ones scheduled *before* composition
  began (`+SelectionTracking`'s caret-move restyle). `becomeFirstResponder`
  resyncs from storage as a catch-all. Full write-up:
  `docs/investigations/delete-drift-investigation.md`.
  The same lag breaks any rule that maps a storage offset onto `blocks`:
  it must stand down while `EditorTextStorage.pendingEdit != nil`. Today
  that is the table caret rules in `setSelectedRanges` and
  `deletionHitsTableStructure` in `shouldChangeText`. On stale ranges,
  Pinyin typed above a table had its caret moved into the first cell and
  its commit refused (issue #365).
- **AppKit does not pair every storage mutation with `didChangeText`.** A
  drag-move whose drop lands on no valid target (e.g. released past the end
  of the document) deletes the dragged range via `shouldChangeText` →
  `replaceCharacters` and **never calls `didChangeText`** — silently
  freezing `rawSource`/`blocks`; every edit then drifts the caret and
  autosave writes the stale `rawSource` (delete-drift round 4).
  `shouldChangeText` therefore schedules a next-run-loop bypass check: a
  storage `pendingEdit` still unconsumed means the closing `didChangeText`
  never came, and the editor heals by running the same sync (`+EditFlow`,
  `scheduleBypassedEditSyncCheck`; breadcrumb in the log under `Log.defaultDirectory`: `healing
  storage edit that bypassed didChangeText`). Never build a sync path on
  the assumption that `didChangeText` follows every edit.
- **A bypassed edit also leaves TK2's selection fixup queued** (delete-drift
  round 6). The skipped
  `-[NSTextLayoutManager _fixSelectionAfterChangeInCharacterRange:]` fires
  at the **next** `endEditing` — even an attribute-only restyle — mapping
  the stale selection against post-edit coordinates and leaping the caret
  blocks away. It moves even a freshly set, valid caret, so the heal must
  set the caret (derived from the pendingEdit hull) *before* the sync **and
  re-assert it after** (`+EditFlow`). Suspicious selection changes arrive
  mid-recompose (`up=Y` in traces); under verbose diagnostics
  `traceSelectionOrigin` logs the mover's call stack — start there. This
  class does not reproduce headless (the test harness runs the fixup
  synchronously): DEBUG builds accept `-debug.reproScript <path>`
  (`Sources/edmd/App/ReproScript.swift`) — in-process keystroke replay
  (`caret` / `type` / `backspace` / `bypassdelete` / `assertcaret` /
  `logsel` / `scroll` / `viewmode` / `readscroll` / `logstate`) through the
  real `window.sendEvent` key path — no Accessibility/TCC needed, works on
  an invisible Space. Pass `-debug.disableUpdater YES` alongside —
  Sparkle's failed-update alert on dev builds is **modal at launch** and
  blocks everything until dismissed. Chronicle:
  `docs/investigations/delete-drift-investigation.md` round 6; method:
  `docs/dev-guides/live-repro-guide.md`.
- **AppKit's caret on macOS 14+ is a view (`NSTextInsertionIndicator`, a
  direct subview of the text view) and it hides with an animated fade —
  *after* it has moved to the new selection.** Clearing `insertionPointColor`
  or `updateInsertionPointStateAndRestartTimer(false)` shortens the fade but
  never skips it, so a caret carried live into a wrapped table cell ghosted
  ~100 ms at the cell's hidden characters (the cell start) — the "caret
  flash". Only `isHidden` on that view (not animated) removes it:
  `setAppKitCaretHidden` in `EditorTextView+TableCellCaret.swift`, called
  *before* the selection moves. The view exists only once the window has
  been key, so in-process probes (`clickprobe`) never see any of this — use
  real clicks (`realclick`/`realoff`) with `burst` capture. Chronicle:
  `docs/investigations/caret-flash-investigation.md`.
- **Never read layout-fragment geometry right after a restyle without
  `ensureLayout` first — and ensure from the document start.** A click's
  own selection change restyles the active block (`applyBlockStyle`), which
  invalidates its fragments *and* the newline before it; until the next
  layout pass `textLayoutFragment(for:)` hands back a fragment whose frame
  sits at the origin (rects ~120pt high, 10pt left). The wrapped-cell caret
  remembered such a band as "where the old caret is" and the next click never
  repainted the real one: a solid ghost caret on the previous visual line,
  only when the second click came before the first blink tick (the tick
  re-reads after layout). `ensureLayout` for the caret's paragraph alone
  stacked the row after the last *valid* fragment (66pt off), from the
  block start 5pt off (the paragraph above is invalid too); from
  `documentRange.location` it is exact and ~15µs when nothing is pending
  (`wrappedCellRects`). Found by logging what `setNeedsDisplay` was
  actually called with (`-debug.caretTrace`).
- **A table is styled for the line width it had at the time; the width
  changing later must restyle it.** Column widths are clamped to the
  available line width (`distributeColumnWidths`) and an overflowing cell
  kerns out its whole column, so a row styled for a wider column and then
  narrowed is wider than the line and TextKit 2 force-wraps it — the next
  column's cells land on a second line of near-zero height (only 0.01pt
  hidden characters on the first), drawn over the first column's text.
  Reached by ⌘0 then ⌘− (`Document.setZoom` applies the theme before it
  shrinks `maxContentWidthPoints`) and by pulling a window in.
  `updateContentInset` restyles table and image blocks when the usable
  width changes — not the inset, which a window already narrower than the
  cap never changes (`EditorTextView+ContentWidth.swift`).
- **A rendered table ignores its source padding past one space.**
  `hideSurplusCellPadding` (`EditorTextView+TableRendering.swift`) draws a
  cell's leading and trailing spaces beyond the first at `hiddenFont`, so
  `| a |` and `| a      |` measure the same. Without it, aligning a table's
  source (`formattedTableLines`, run when the caret leaves an edited table)
  widened columns on screen: it pads in characters, and in a proportional
  font `WWWW` and `iiiiiiii` are not the same width. Because the format is
  invisible, it is folded into the previous edit's undo entry rather than
  given its own — otherwise the first ⌘Z after leaving a table appeared to do
  nothing.
- **Table chrome scales with the text.** The `</>` button follows the code
  size (as the line numbers it shares a margin with); the pills, their gap
  and band, and the cell-selection dots follow the body size
  (`tableChromeScale`). The base constants are the sizes at the defaults.
  The header's reserved band (`tableHandleBand`) is sized for the *selected*
  column tab (16pt), not the plain pill, so selecting a column never shifts
  the page.
- **`burst` (ReproScript) frames can be stale for a *static* window**: a
  ScreenCaptureKit stream delivers frames on change, and a fresh stream's
  first frames can be the compositor's last-cached surface — a zoom that had
  clearly applied showed as unzoomed. For a static state use a
  `screencapture -l` still (`capture-window.sh`); the stream is for
  transients (a caret paint, a click sequence).
- **The `viewMode` setter recomposes every block when Source is on either
  side of the switch, collapsing far geometry to estimates** (~17pt/line
  base vs ~27pt styled) — `recomposeDirty` on a large dirty set defers
  non-viewport styling to the idle drain. Between Edit and Read it restyles
  only the active block and blocks containing `%%`, `<!--` or `^` (what Read
  hides); a new Read-only hidden construct must join that filter. Two
  consequences (the read-mode viewport-drift bug): capture any viewport
  anchor **before** `editor.viewMode = mode` runs (`Document.setViewMode`
  does), and a far `scrollCharacterToTop` must style-then-lay-out
  everything above its target before measuring
  (`ensureBlocksStyled(upTo:)` + `ensureLayout`) — an unstyled block's
  laid-out height is provisional, and the styling that catches up
  re-measures it. (The idle drain now anchors each slice with
  `preservingViewportAnchor`, but a target measured against provisional
  heights still lands wrong.) A target too far to lay out cheaply (past 60k
  from the start and from the viewport) is first revealed with
  `scrollRangeToVisible`, then the now-short span is laid out and the target
  pinned; returning after the reveal walked each Edit↔Read round trip up.

### AppKit chrome & controls

- **A custom toolbar item can't win a right-click from a view-level
  handler.** With `allowsUserCustomization = true` the toolbar turns any
  secondary (right / control) click over the toolbar — *including* a custom
  item view — into its "Customize Toolbar…" context menu. The view's
  `menu`, a `rightMouseDown` override, and a secondary-button
  `NSClickGestureRecognizer` **all lose**. The view-mode and Link buttons
  once won it by intercepting in an `NSWindow.sendEvent(_:)` override;
  both menus were removed (2026-09-23) because a hidden right-click menu on
  a toolbar button is undiscoverable and takes AppKit's own toolbar menu
  away. Don't reintroduce one — give a toolbar button a visible pull-down
  (`NSMenuToolbarItem`, like Image) if it needs a menu.
- **Window-size persistence must round-trip the frame, not the content
  size.** Before `.fullSizeContentView`, saving `contentView.bounds.size` and
  re-applying it as the initializer's `contentRect` grew the window by
  title-bar + (unified) toolbar height every reopen; heights below the frame
  `minSize` are still silently rejected. Save `window.frame.size`, re-apply with
  `window.setFrame(_:)` **after the toolbar is installed** (the frame is
  only final then), so frame-in == frame-out (`windowDidResize`/`windowDidMove`
  ↔ `makeWindowControllers` in `Document.swift`). Setup itself resizes and
  moves the window; those notifications must not save, or they overwrite the
  stored origin with the build-time (0, 0) before it is read — so the saved
  frame is read first and `savesWindowFrame` flips on the next run-loop turn.
- **Pin the editor's scroll view by constraints, not autoresizing.** On
  macOS 14, resizing `containerView` during a folder window's setup left an
  autoresized (`[.width, .height]`) `NSScrollView` the right height but one
  toolbar height (52pt) low inside a correctly placed container (CI's
  `editorBelowToolbar`: top 496 where 548 was expected; the view chain showed
  the container at 0…548, the scroll view at −52…496). macOS 15 never showed
  it. The scroll view and the Read-mode web view are pinned to
  `containerView`'s edges (`Document.pin(_:to:)`).
- **A frame-managed subview parked at the zero frame sets the window's
  minimum width.** A top chrome bar resizes by `autoresizingMask`, but its
  contents are Auto Layout, so its required constraints reach the window as
  a `contentMinSize`. A flexible-width autoresizing view only grows by the
  *delta* from the width it was added at — so a bar added at `.zero` first
  reaches the width its fields and buttons need when the window is that much
  wider than it opened. AppKit reads the minimum as `initial width + bar
  minimum` and inflates the opening frame to satisfy it: the 800pt default
  opened at 1014 and would not shrink below it, `window.minSize` was
  inert (dropping it to 320 moved neither number), and the initial size and
  the minimum moved together. Fix: size the bar to the container when
  parking it — `FindController.init` for the find bar, and the `setFrameSize`
  before `addSubview` in `Document.makeWindowControllers()` for the format bar,
  which inherits the whole scar. Note this is invisible to headless
  tests — only the live window server applies `contentMinSize`, so verify by
  launching and asking AX to resize the window smaller than it can go.
- **`NSSearchField`'s magnifier glyph can't be repositioned — draw your
  own.** AppKit draws it ~3.75pt below the field's vertical centre (a 21×15
  image in a rect the field's full 22pt height). Every built-in hook is a
  dead end, and each was measured, not assumed:
  `searchButtonRect(forBounds:)` is only a *sizing probe* (AppKit calls it
  with a 40000×40000 bounds, never to position); the button cell's
  `drawInterior(withFrame:in:)` is bypassed by the search field's private
  draw path; the cell ignores a replacement image entirely (the Big Sur
  regression, FB8913004), so re-padding the image does nothing; and the
  glyph is not a subview, so there is nothing to move in `layout()`.
  `imageRect(forBounds:)` *is* honoured, but drawing is clipped to a fixed
  band, so shifting or growing the rect just chops the top off the glyph.
  What works (`FindBarView.swift`): swap in a button cell whose
  `imageRect` returns `.zero` — it draws nothing but still handles the
  click, so the search-options menu keeps working — and draw the
  magnifier + ▾ yourself in the field's `draw(_:)`, centred on
  `searchButtonRect(forBounds: bounds)` (that call *is* correct for real
  bounds). Template images drawn by hand render flat black, so tint per
  draw or the glyph won't follow light/dark. *Swapping* the glyph, as
  opposed to moving it, does work (macOS 15, the folder sidebar's filter
  in `FileBrowserViewController`): set the search button cell's `image`
  and `alternateImage` *after* `controlSize`, which resets them.
- **A folder window moves one window controller between documents.**
  `FolderDocument` never gives a file its own window: `show(_:)` detaches the
  old file (`Document.detach(from:)`, `removeWindowController`) and adds the
  controller to the new one, so the responder chain, Save/Revert, menu
  validation and `windowControllers.first?.window` sheets reach the showing
  file unchanged. Consequences: (1) `removeWindowController` does *not* close
  a document, closing the *window* does — so `release(_:)` swaps in the
  placeholder before closing the showing file, or the window would go with
  it; (2) the window hands the text view its undo manager, so
  `FolderWindowController.windowWillReturnUndoManager` returns the showing
  file's, or every file would share one history; (3) AppKit restores a
  document window by its controller's document — the file — so the folder
  window encodes the folder itself (security-scoped bookmark + relative path
  of the file) and `DocumentController.restoreWindow` claims that state
  before AppKit's own handling; (4) the window's close button only asks
  about the showing file, so `FolderWindow.performClose` reviews every edited
  file first.
- **`toggleSidebar:` stops at the first split view controller in the chain.**
  In a folder window that is the editor's own editor/inspector split, which
  has no sidebar and would swallow the toolbar's `.toggleSidebar` item; it is
  an `EditorSplitViewController`, which declines the action in
  `responds(to:)`, so it reaches the folder window's split.
- **An inspector-behaviour split item cuts the toolbar short in a
  full-size-content window.** AppKit ends the toolbar's items at the
  inspector's edge and paints the strip above it in the window's background
  colour, wherever the item sits, even below the toolbar in a nested split.
  Edmund takes that cut on purpose in both windows: it is CotEditor's
  full-height inspector, so the strip has to hold the inspector itself. A
  folder window therefore shows a file's pane full height
  (`BelowToolbarController.show(_:belowToolbar: false)`) while the editor
  pane inside it holds itself below the toolbar. AppKit's
  `.inspectorTrackingSeparator` follows only the window's own split (in a
  folder window, sidebar + file), so the folder toolbar vends its own
  `NSTrackingSeparatorToolbarItem` bound to the file's split
  (`Document.folderInspectorSeparatorID`). The editor, inspector and folder content items set
  `titlebarSeparatorStyle = .line`: in a full-size window each split item
  draws its own line, and `.automatic` draws it only once content scrolls
  under the toolbar (and never over the inspector in a folder window).
- **FSEvents callbacks must be nonisolated statics.** A closure written
  inside a `@MainActor` class is main-actor isolated, and Swift 6 traps
  (`dispatch_assert_queue_fail`) when FSEvents calls it on its queue — the
  stream's `release` callback included, which runs at teardown.
  `FolderDocument.watchCallback` / `releaseWatchTarget` are `nonisolated
  static let`s; events hop to main with `RunLoop.main.perform`, which tests
  can spin, where `DispatchQueue.main` never drains.
- **Place a hand-drawn SF Symbol by its *ink*, not its image bounds.** Symbol
  images carry internal padding that varies per symbol, so drawing one at its
  image rect lands it a couple of points off whatever you measured. Render the
  symbol once, scan its alpha for a tight bounding box, then scale/offset so the
  *ink* hits the measured target (`CountingSearchField.inkBounds`). Two traps:
  `NSBitmapImageRep.size` must be assigned **before** the `NSGraphicsContext` is
  made — it defines the context's coordinate space, and a late assignment
  measures at the wrong scale; and a text field's coordinate space is **flipped**,
  so a positive y offset moves a glyph *down*. Both were found by sweeping the
  constant and measuring, which is the only way to settle a sign question here.
- **A first-responder menu command dies wherever the target isn't in the
  responder chain.** The Edit ▸ Find items route to `EditorTextView`, so with
  focus inside the find bar the editor is *not* in the chain — the bar is —
  and ⌘F / ⌥⌘F / ⌘G / ⇧⌘G greyed out exactly while you were typing a query.
  Fix: implement the same selectors on the focused view too (`FindBarView`
  forwards them). Applies to any overlay that takes focus.
- **AppKit rebuilds the window's key-view loop and wipes your `nextKeyView`.**
  A hand-built Tab chain silently reverts whenever the view tree changes;
  `window.autorecalculatesKeyViewLoop = false` is what makes it stick. Views
  that can't become key views are skipped automatically, so declaring the
  whole chain (buttons included) is safe — but buttons only join when macOS
  *Keyboard navigation* is on, which nothing in-app can override.
- **Tab never enters an `NSSegmentedControl`.** AppKit focuses segments
  individually — the focus ring sits on one segment and ← / → move it — but
  Tab always leaves the whole control, so a trailing segment (`›`, `All`) is
  unreachable by Tab alone. `SegmentTabbingControl` translates Tab into that
  arrow handling until the last segment, then releases it to the key-view
  loop. The focused index has no public accessor, so it's mirrored, and the
  mirror must be seeded by *entry direction* — AppKit enters on the leading
  segment forwards and the trailing one via ⇧Tab.
- **`NSVisualEffectView` ignores `draw(_:)`.** It renders its material through
  layers and never calls a custom draw, so a border painted there is simply
  invisible (measured: nothing appeared). Use a pinned subview with a layer
  background, and refresh its `cgColor` on
  `viewDidChangeEffectiveAppearance` — a colour snapshot won't follow the
  appearance by itself.
- **An `NSPopUpButton`'s AX menu hides the currently-selected item.** AX
  enumeration reorders the menu so the selected item comes first *with a blank
  title*, and the trailing separator reads as a blank non-menu element — so a
  hand-count of `AXMenuItem`s is always one short of the true menu. When
  verifying the format bar's Heading and Callout pulldowns by AX, read the items by title
  against `FormatMenu.headingMenu()`/`calloutMenu()` (the same factories the
  Format menu uses — one definition, three homes) rather than trusting a
  count.

### Deliberate omissions

- **Edit ▸ Substitutions is deliberately absent.** Smart quotes/dashes, text
  replacement and autocorrect are switched off in
  `EditorTextView.commonInit()` on purpose: they rewrite typed Markdown, and
  the completion machinery can strand marked text and break
  storage == rawSource (delete-drift investigation). Don't add the standard
  Substitutions menu back — it re-exposes exactly those toggles. Same reason
  "Correct Spelling Automatically" is left out of Spelling and Grammar.

- **Edit-mode math looks "heavier" than read-mode math because it *is* a
  different color, not a rendering defect.** Edit mode colors math (and all
  text) with `.textColor` (pure black in light appearance); read mode uses
  the softer `#1a1a1a`/`#e6e6e6` `--fg` palette for everything. Both are
  working as designed — math just matches its ambient text color in each
  mode. See `docs/investigations/math-ratex-weight-investigation.md`.
- **A `//` line comment inside `HTMLTheme.swift`'s CSS string literal is
  invalid CSS and silently drops the whole rule** (CSS has no `//` syntax;
  the parser chokes past it until the next `{`). Use `/* */`. Cost a whole
  round of "why doesn't this CSS change do anything" — see
  `docs/investigations/math-ratex-weight-investigation.md` Round 1.
- **Correct a click's selection in `setSelectedRanges`, not after
  `super.mouseDown`.** `super.mouseDown` runs the whole tracking loop and does
  not return until the mouse comes *up* — and it paints while it tracks. A
  correction applied after it returns is one the user watches happen: the caret
  sits in the wrong place for the length of the click and then jumps. Every
  table click rule (the caret off a cell's padding, the blank-space
  double-click, the drag-across-cells block) is applied to the `ranges` going
  in, so the first selection installed is the right one and there is no
  intermediate state to paint. `tableClickPoint`/`tableClickCount`/
  `tableClickHit` carry the gesture's facts for exactly that span, because
  `setSelectedRanges` knows none of them on its own.
- **Read the table grid with layout forced on the click paths.**
  `tableGrid` enumerates the rows' layout fragments, and enumerating with no
  options does **not** force layout. A click restyles the block it lands in, so
  by the time the grid is read those fragments can be invalidated and not laid
  out again — and an unlaid-out fragment reports a frame with *no height*,
  collapsing the whole grid onto one line (`bounds` y18–18) so that no point is
  ever inside the table. Every geometric lookup then fails silently and the
  caret rules fall back to offset-only paths that cannot tell one cell's pad
  from the next cell's start. `tableGrid(blockIndex:ensuringLayout:)` forces it
  for the click paths; the draw pass must not (forcing layout there re-enters
  the viewport layout controller and blanks the view), and a collapsed grid is
  reported as *no* grid rather than a zero-height one.
- **A restyled table has no layout until something lays it out again.**
  Restyling a table (a click into it, a caret move between its cells, typing,
  the raw toggle) rewrites its attributes and invalidates all of its rows at
  once. Until they are laid out again TextKit 2 reports them with no height, or
  stacked at the wrong y, while the screen still shows the old frames. Anchoring
  on that reading jumped the viewport by the table's height (~600pt) once the
  settle ran; reading the caret's rect from it made AppKit's autoscroll scroll
  on every keystroke in a cell near an edge; and a frame drawn before the next
  run-loop turn showed the table with no rows. `restyleBlock` sets
  `layoutInvalidatedByRestyle` for a `.table` block (documents up to
  `fullLayoutMaxLength`) and queues the settle; `validateInvalidatedLayout`
  lays the document out synchronously, once every block is styled, in
  `applyBlockStyle`, `recomposeDirty`, the raw-table toggle, `lineRect` and at
  both ends of `preservingViewportAnchor` (outside `body`, so a genuine height
  change is still compensated). Pinned by `TableEditViewportTests`. Other
  multi-fragment blocks may collapse the same way; none has been seen.
- **A cell's padding is one kerned glyph, and the hidden pipe sits in the
  middle of it.** The column's slack is split between the cell's trailing space
  and the row's closing pipe, so that pipe draws at the visual midpoint of the
  blank space — and AppKit hit-tests both like any glyph, splitting each
  advance at its midpoint. That is why a click in a cell's empty space could
  land anywhere from the cell's text end to the *next* cell's first character
  depending on which half of the pad it was in, and why a caret resting on the
  pipe looks like it is floating in mid-cell. Judge such a click by the cell
  the *point* is in, never by the offset alone.
- **The format bar has no alignment buttons** (left/center/right/justify),
  despite being the natural home for them, per an explicit decision with the
  maintainer: block-alignment has no Markdown representation, so the buttons
  would silently no-op or rewrite text. Text alignment stays out of the bar;
  anything that can't round-trip through `rawSource` does not get a button.

---

## 9. Known issues / lurking problems

- **Edit and Read mode nest lists by different rules.** The editor opens a
  level on *any* deeper indent (`ListDepthMap`, §6); Read mode is cmark, which
  needs a child to reach its parent's content column — 2 for `- `, 3 for `2. `,
  4 for `10. `. So `1. a` / `  1. x` draws nested in the editor and parses flat
  in Read mode (and on GitHub, and in pandoc). Tab writes the cmark-correct
  column so *new* nesting agrees (`indentString(from:)`), but hand-typed or
  imported indents can still disagree. Tightening the editor to cmark is a
  one-line change in `ListDepthMap` — and it silently re-draws every existing
  document that nests two spaces under an ordered marker, which is why it
  hasn't been made.
- **Images can't be drawn on multi-line (wrapping) fragments** (TK2 image
  wedge — collapses the fragment's layout to one line). Resolved for the
  callout custom-title icon via stroked `CGPath` (shapes don't wedge); the
  constraint still holds for any *new* overlay that could share a line with
  wrapping text. Full investigation:
  `docs/investigations/archives/callout-title-wrap-investigation.md`.
- **RaTeX rendered inline math in display style until 0.1.14**, because
  `renderLatex`'s `displayMode` argument didn't exist yet and the engine
  defaults to display — so `$\sum_{i=1}^{n}$` stacked its limits above and
  below mid-sentence. Fixed by passing the argument explicitly
  (`WasmMathHost.render`). Prefixing `\displaystyle` was never the lever it
  appeared to be: with the default already display, it measured identically
  with and without.
- **The recorded "RaTeX `aligned` row-spacing" defect did not survive
  re-testing and is not a known bug.** It was filed against 0.1.12 by
  comparing two *different* equations rather than one equation across two
  versions. Head-to-head on identical input, 0.1.12 and 0.1.14 both stack
  multi-row `aligned` correctly (four `\lim`/`\frac` rows: 4 clean
  y-clusters, ~10em total, both versions). Nothing upstream was ever waiting
  to be fixed here. If multi-row math ever collapses again, the escaping
  round-trip is the thing to suspect first, not RaTeX's layout — see the next
  entry. Full write-up: `docs/investigations/math-ratex-multirow-investigation.md`.
- **swift-markdown unescapes `\\` before you ever see the LaTeX.** A `Text`
  node's `.string` has Markdown backslash-unescaping applied (`\\`→`\`,
  `\$`→`$`), which silently turns an `aligned` block's row separators into
  nothing — every row lands on one line. Read mode therefore parses math from
  the *raw* source (`sourceText(paragraph)` in `HTMLRenderer.visitParagraph`),
  exactly as edit mode reads by range. The `?? Self.plainText(of:)` fallback
  on that line is the mangled path — anything that makes `sourceText` return
  nil reintroduces the collapse.
- **TextKit drops `paragraphSpacingBefore` and `lineSpacing` on the document's
  first paragraph.** Space reserved that way vanishes when the block opens the
  document (a callout there once got ~5pt of top padding instead of ~22pt). A
  callout's top room is therefore reserved on the header line itself, by
  raising its hidden anchor glyph's `.baselineOffset`
  (`reserveCalloutTopRoom`, `+CalloutRendering.swift`); the header paragraph
  gets no `lineSpacing` so it lands the same anywhere. `minimumLineHeight` is
  not an alternative: it is paragraph-wide and would make every line of a
  wrapped custom title taller. Also reported and **not** reproduced: pushing a
  first-block callout down with newlines loses its background entirely.
- *(Add new ones here as you find them — with a one-line repro and a
  pointer to any deeper write-up in `docs/`.)*

## 10. Still to address

- **Raw HTML: Read renders it per GFM; Edit shows colored source** — the
  GitHub split (rendered HTML in Edit is impossible under
  storage==rawSource). Read filters via `HTMLRenderer.filterRawHTML` = GFM
  tagfilter **plus** hardening (`on*` attributes stripped,
  `javascript:`/`vbscript:` neutralized), behind the webview sandbox (JS
  off, `script-src 'none'` CSP, `baseURL: nil`); a raw `<img>` is rewritten
  to the `md-image` placeholder (`DocumentHTML.fillImages` — the
  remote-image-policy chokepoint). Edit renders `.htmlBlock` blocks and
  inline tags as colored source; the `htmlFormatTags` whitelist is
  *presentation*, not sanitization. Spec divergences + full policy:
  `docs/architecture/reader-and-export.md`. Still deferred in Edit mode:
  reference links/definitions, blockquote lazy continuation,
  entity-reference styling, the 2-trailing-space hard-break span.
- **Edit-mode table alignment** distributes each cell's slack past the
  column's `2 * cellHPad` gutter via `.kern` (the gutter always trails the
  text, because the borders stand a pad left of each column boundary),
  putting the right/center "before" share on the cell's *hidden* leading pipe
  (kern still adds advance on a 0.01pt glyph) —
  `EditorTextView+TableRendering.swift`. Column widths are clamped to the
  available line width (`distributeColumnWidths`,
  `EditorTextView+TableSupport.swift`) so one very wide cell can't stretch
  the table off screen; a cell whose styled width still exceeds its clamped
  column hides its real characters and is redrawn wrapped via a
  `.tableCellWraps` attribute (`TextKit2Attributes.swift`), resolved
  through a detached scratch `NSTextContentStorage`/`NSTextLayoutManager`
  sized to the column's content width — the same "hide the real chars, draw
  the visual yourself" pattern as `.fragmentOverlay`, needed because TK2
  only wraps a whole paragraph at the container edge and has no per-cell
  flow region (that's NSTextTable/NSTextBlock, banned per §2).
  Such a cell still kerns out its full column: its hidden characters
  advance ~nothing, so without that pad every cell after it in the row slid
  left onto its neighbour (#251). Its drawn lines carry the column's
  alignment individually, and a click inside one is resolved against the
  scratch layout (`cellWrapCharacterIndex`, used from `mouseDown`) rather
  than the hidden characters — all of which sit at one x, so AppKit's own
  hit-testing would answer the same character everywhere in the cell. Two
  geometry traps: the fragment's draw point is the row's *text* start
  (already indented by the cell pad, like `.tableRow`'s `leftInset`), and a
  row's own line box starts below its `paragraphSpacingBefore` — a wrapped
  cell has to match both or it draws a pad right of, and a hair above, the
  in-line cells beside it. Column widths also leave the row a little slack
  at the container edge, or a right-aligned column's glyphs reach the edge
  and force-wrap the row. The table is closed on all four sides, after Notes': every data row
  draws a full-width bottom grid line (`.tableRow`'s `bottomBorder`, the last
  row included), the header/body boundary gets its line from `separator`, the
  header carries the top rule on its `topInset`, and the two outer verticals
  join the column borders. **A row's bottom rule is drawn inside the row that
  owns it**, not on the far side of the boundary: the editor repaints one row
  at a time, so a line lying in the next row's rect is one that row erases
  without knowing it was there — and it disappears until something forces a
  full redraw.
- *(Track larger roadmap items in README/ROADMAP; track code-debt here.)*

---

## 11. Quick start for an agent

1. Skim README (what/why), then this doc (how).
2. `swift build && swift test` — confirm green before changing anything.
3. Find the feature's `Rendering/` or `TextView/` extension via §6.
4. Make the change; add/adjust tests in `Tests/EdmundTests` (helpers in
   `TestHelpers.swift`: `makeEditor()`, `ensureFullLayout(_:)`,
   `type(_:into:)`…; tests also call the editor's own `styleBlock(_:)`).
5. Verify per §12 before committing.

Debugging a live-only bug (caret, IME, drag, viewport timing)? Follow
`docs/dev-guides/live-repro-guide.md` — trace-reading first, then the
in-process ReproScript driver; don't burn time on headless attempts for
that class.

---

## 12. Working agreements (pre-commit checklist)

Do these **before every commit** (this is the workflow that worked; deviate
only with reason):

1. **`swift test` is green** (all pass) with zero compiler warnings in
   `Sources/` and `Tests/` — CI's `No warnings` step fails on any. Add tests
   for new behavior / bug repros.
2. **Visual changes are measured, not eyeballed** — build the app and
   `screencapture` the result (§8), or render offscreen to a PNG, or run
   `/verify-live drawing` for a light/dark before/after pair against the
   fork point from `origin/main` (`/ship` offers it; edit-pipeline changes
   get `/verify-live edit-pipeline`). Don't trust
   headless layout alone for anything that draws. For anything phrased as
   *align / centre / balance the padding / match the native control*, report
   **numbers** (device px and points, 2:1 on Retina), not an impression —
   "the glyph's centre is 137.5, the field's is 137.5" settles what "looks
   right" cannot. Drive the app with the reusable harness rather than fresh
   one-off shell: `ui-harness.sh` + `ui-measure.py` in
   `.claude/skills/edmund-live-repro-and-diagnostics/scripts/`. **Keep and
   extend those tools** — they're checked-in fixtures, and the setup cost is
   otherwise paid again every visual task. `ui-measure.py weight` compares
   stroke weight/sharpness between two captures (ink, spread, solidity) —
   that's how the math-overlay resample was proven. No python here has
   numpy/Pillow; run it as
   `uv run --with numpy --with pillow ui-measure.py …`.
3. **Frequent, small, logical commits** — one feature/fix each. Don't
   discard uncommited changes.
4. **Don't autopush, PR, or merge unless asked.** Branch off `main` (don't
   commit straight to it); each fix on its own branch.
5. Touch only what the task needs; match surrounding style; don't refactor
   unrelated code.
6. **Concurrent local work uses `git worktree`, not multiple clones or
   branch-switching.** `git worktree add .worktrees/<branch> <branch>` —
   the directory path mirrors the branch name (e.g. `.worktrees/fix/foo`
   for `fix/foo`), so branches keep the normal `type/slug` naming and never
   get renamed to `worktree-*`. `.worktrees/` is gitignored. Distinct from
   `.claude/worktrees/`, which Claude Code's own EnterWorktree tool manages
   automatically for agent isolation — don't hand-edit that one. That tool
   *does* name its branch `worktree-<name>`; rename it (`git branch -m
   type/slug`) before committing, since the naming rule applies to what lands
   in the history either way. An agent already pinned to one worktree cannot
   `git -C` into another, and `guard-branch-create.sh` blocks `checkout -b` —
   so the route to a second branch mid-session is ExitWorktree then
   EnterWorktree, not a branch switch.
7. **Reviewing someone else's PR uses `/edmund-pr-review <number>`**
   (`.claude/skills/edmund-pr-review/`). It gathers the PR, checks it against
   the invariants and the TextKit 2 estimate rule, verifies the claim the merge
   rests on instead of relaying it, asks the maintainer for the calls that are
   theirs, and emits a merge checklist. Shipping your *own* change is `/ship`
   (`.claude/commands/ship.md`) — different job.

If you (the agent) improve this workflow or discover a better verification
trick, update this section.

---

## 13. Release & CI pipeline

How a release happens, plus the non-obvious things that broke shipping 0.1.0.

**Flow (tag-triggered).** Push a `vX.Y.Z` tag →
`.github/workflows/release.yml` (`macos-15`, Xcode 16.2): build the `.app`
(`build-app.sh`) → DMG (npm `create-dmg`) → EdDSA-sign the DMG →
`gh release create` (notes = the matching `docs/CHANGELOG.md` section, extracted
by `awk`) → commit the new `<item>` into `appcast.xml` on `main`.
`scripts/release.sh` mirrors this locally but leaves the appcast
commit/push to you. The `<item>` also gets a `<description>` (HTML release
notes from the CHANGELOG section via `scripts/changelog-to-html.py`) so
Sparkle's update dialog shows the changelog.

**To cut a release:** bump `CFBundleShortVersionString` / `CFBundleVersion`
in `Info.plist`, add a `## [x.y.z]` section to `docs/CHANGELOG.md`, merge to
`main`, then `git tag vx.y.z && git push origin vx.y.z`.

A `PreToolUse` hook (`.claude/hooks/guard-release-gate.sh`) gates that last
step for agents: it **denies** a tag push / `gh release create` /
`release.sh` whose version disagrees with `Info.plist` or has no non-empty
`## [x.y.z]` section in `docs/CHANGELOG.md`, denies bulk `--tags` pushes, and otherwise
**asks** — showing the version and the notes — so a release is never
automatic. The version number and the release-note wording are the
maintainer's call, not something to infer from "cut a release".

**EdDSA keypair — set up, not a placeholder.** Public key in `Info.plist`
`SUPublicEDKey` (`0XdLbbuO…`); the private key lives in two places that
must stay the *same* keypair: the maintainer's **login keychain** (used by
`release.sh`, no flag) and the Actions secret **`SPARKLE_ED_PRIVATE_KEY`**
(CI). Verified end-to-end: a CI-signed DMG verifies against the
`Info.plist` public key (`sign_update --verify <dmg> <sig>`). If they
diverge, the DMG signs fine but every user's update fails verification.

**`sign_update -s` is fatal for newly generated keys** — deprecated; for
keys generated after that change it prints a warning and **exits 1**. This
killed the first 0.1.0 release. Feed the key on **stdin** instead (both
`release.yml` and `release.sh` do):
`echo "$SPARKLE_ED_PRIVATE_KEY" | sign_update --ed-key-file - <dmg>`.

**Appcast push to protected `main` needs an admin PAT.** `main` requires
the `test` status check; the default `GITHUB_TOKEN` /
`github-actions[bot]` push is rejected (`GH006 … protected branch hook
declined`). `main` protection has `enforce_admins: false`, so an admin's
push bypasses the check — `release.yml`'s **checkout step** authenticates
with a fine-grained admin PAT in the **`RELEASE_TOKEN`** secret (Contents:
read/write). Set it on *checkout*, not by rewriting the push URL:
`actions/checkout` persists an `http.<host>.extraheader` credential that
otherwise overrides inline-URL creds. **`RELEASE_TOKEN` expires
2027-06-27** — rotate before then or releases fail at the appcast push.

**Gatekeeper / notarization.** Ad-hoc signed, not notarized: users hit
Gatekeeper on first launch; the README documents the
`xattr -dr com.apple.quarantine` / right-click-Open workarounds. Developer
ID + notarization (§8) would remove the prompt entirely.

**Never release anything through this pipeline except the main app.** The
tag flow builds and ships `Edmund.app` only. Extension payloads (the RaTeX
WASM, the `beautiful-mermaid` JS bundle) have their own hosting/release path
in `I7T5/edmund-extensions`, on non-`v*` tags — never bundled into or
triggered by an Edmund version tag. (The RaTeX WASM asset was pulled from
release pending `erweixin/RaTeX` inline-mode support and the Advanced Math
extension's repo migration — see `misc/backlog.md`.)

A payload's pinned SHA-256 is taken from the **hosted** asset, never the local
build: the build scripts are byte-stable on one machine but not across
`tar`/`gzip` implementations, so a local artifact is evidence about that
machine, not about what users will fetch. Until an asset is published its hash
stays empty, `isConfigured` is false, and Settings says the extension "isn't
available in this build yet" rather than offering a download that cannot be
verified.

---

## 14. References

Dependencies and prior art worth consulting before designing something new:

- [apple/swift-markdown](https://github.com/apple/swift-markdown) — the
  CommonMark/GFM parser both back-ends walk (§3, §6).
- [SwiftMath](https://github.com/mgriebling/SwiftMath) — LaTeX rendering
  (raster only; no SVG output yet — why exported math is PNG, §6).
- [Sparkle](https://sparkle-project.org) — auto-update (§8, §13 for the
  signing/appcast quirks).
- [Lucide](https://lucide.dev) — vendored icon SVGs (ISC),
  `Model/LucideIcons.swift`.
- [beautiful-mermaid](https://github.com/lukilabs/beautiful-mermaid) — the
  Mermaid extension's engine (MIT, by Craft Docs). Runtime-downloaded, not
  bundled. Its `renderMermaidSVG` is synchronous, which is what lets it run
  inside the synchronous `DocumentHTML.full` assembly instead of forcing the
  whole export path async. The payload also carries
  [elkjs](https://github.com/kieler/elkjs) (**EPL-2.0** — its license text
  travels inside the payload archive, which is the distribution vehicle; no
  elkjs code enters this repo or the app binary) and
  [entities](https://github.com/fb55/entities) (BSD-2-Clause). All three texts
  are mirrored in `LICENSES/` — the code isn't vendored here, but the app does
  hand it to users at runtime, so the terms should be findable without
  unpacking a tarball.
  Read mode's Mermaid support adapts the render-pipeline shape from
  [#235](https://github.com/I7T5/Edmund/pull/235) by
  [@CaliLuke](https://github.com/CaliLuke) — fence recognition, the
  placeholder/fill split, the SVG safety filter and the diagram CSS — with a
  JavaScriptCore backend in place of that PR's Swift + ELK one.
- [nodes-app/swift-markdown-engine](https://github.com/nodes-app/swift-markdown-engine)
  — an independent AppKit + TextKit 2 live-preview markdown engine (Apache
  2.0, macOS 14+). Solves the same problems with different trade-offs —
  useful comparison before inventing a new mechanism for an
  editing-experience problem, and a candidate source of techniques (e.g.
  drag-select autoscroll, overscroll).
