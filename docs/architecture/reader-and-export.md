# Read mode & export: the HTML back-end

Expands [`../ARCHITECTURE.md`](../ARCHITECTURE.md) §6 (Read mode, view
modes, mode-switch sync) and §10 (raw HTML policy). The invariants are
owned by §2 there.

## 1. Why

Read mode is **not** an editor styling mode. It's a separate `WKWebView`
that renders the document as themed HTML. Entering `.reading` swaps the
editor's scroll view out for the webview; Edit and Source stay on the
`EditorTextView`.

Why a second renderer instead of restyling the editor: HTML gives real
typographic layout for reading (and is exactly what PDF export and printing
need), while the editor must keep raw characters in storage. Why they can't
drift apart: both back-ends walk the *same* `swift-markdown` `Document` the
editor parses — one parser, two back-ends (`SpanCollector` → editor
attributes, `HTMLRenderer` → HTML) — and both are themed from the same
`EditorTheme`/`CalloutStyle` via `HTMLTheme`.

## 2. High-level overview

```mermaid
flowchart LR
    MD["swift-markdown Document<br/>(one parse)"] --> SC["SpanCollector<br/>→ editor attributes"]
    MD --> HR["HTMLRenderer<br/>→ HTML"]
    HR --> DH["DocumentHTML<br/>assembly + asset inlining"]
    DH --> RV["ReadModeWebView<br/>(Read mode)"]
    DH --> MP["MarkdownPrinter<br/>(PDF / Print, ⌘P)"]
```

| File (in `Sources/EdmundCore/Export/`) | Job |
| --- | --- |
| `HTMLRenderer.swift` | `MarkupVisitor` → HTML; raw-HTML filtering; line anchors |
| `HTMLTheme.swift` | `EditorTheme` → CSS |
| `DocumentHTML.swift` | Page assembly, CSP meta, asset inlining (math + local images → data URIs, Mermaid → inline SVG), the image-policy chokepoint |
| `ReadModeWebView.swift` | The sandboxed webview + scroll-position mapping |
| `DocumentExporter.swift` | File ▸ Export To ▸ entry points after PDF (HTML, Plain Text, Rich Text Format, Markdown with Embedded Images): save panel, then write |
| `RichTextExport.swift` | Rich Text Format: `DocumentHTML.full(forAttributedString:)` through AppKit's HTML importer. The importer drops inline SVG, so that flavor rasterizes Mermaid, turns task checkboxes into ☐/☑ and unwraps `x-edmund-*` links; ordered lists get the period the importer leaves off. RTFD when the page has an `<img>`, else RTF (TextEdit's rule) |
| `PlainTextExport.swift` | Plain Text, from the **source**, not the HTML (the importer flattens tables, list nesting and task state): removes each span's `delimiterRanges` — what Edit mode hides — keeping list markers, `> `, and tables re-aligned by `prettyAlignedTableLines` |
| `MarkdownPrinter.swift` | Same HTML through `WKWebView.printOperation` — real vector (selectable) text. Both entry points take the document name and strip its extension: Export seeds the save panel with `<name>.pdf`; Print sets `NSPrintOperation.jobTitle`, which is what the print dialog's "Save as PDF" sheet uses for its default filename (the page has no `<title>`, so without it AppKit falls back to the window name, `notes.md`) |

`Document.refreshReadView()` keeps an open Read view in sync with edits and
theme changes. Code blocks are syntax-colored by the same `CodeHighlighter`
+ `CodeSyntaxPalette` as Edit mode. Callout/checkbox icons are inline
Lucide SVG (vector); math glyphs are high-DPI PNG (SwiftMath has no SVG
output yet) — in PDF export, everything else is vector.

Math classing (classing agrees with Edit mode via the shared
`parseDisplayMath`): a `$$…$$` that is a whole paragraph is a block
(`math-display`); one embedded in a prose line is `math-display-inline`, which
`DocumentHTML.fillMath` fills as a `display:block` span
(`.math-display-block`) so it gets its own centered line with the prose
flowing above and below — a `<span>`, not a `<div>`, because the placeholder
sits inside the paragraph's `<p>`. **This is a deliberate divergence**: Edit
mode still flows that case inline, because breaking the line around the run
needs a line break where the source has no break character, which
storage==rawSource forbids. A `$$` inside code stays literal.

### Mermaid diagrams (the "Mermaid" extension)

A ` ```mermaid ` fence renders as an **inline SVG**, in Read mode, HTML export
and PDF (vector — strictly better than math's PNGs). Rich Text Format export
is the exception: AppKit's HTML importer drops inline SVG, so that flavor
(`forAttributedString`) embeds Edit mode's raster as a PNG. Off unless the Mermaid
extension is enabled and its payload installed; see ARCHITECTURE §Extensions.

Two passes, because `HTMLRenderer` is pure and non-isolated and so cannot reach
the `@MainActor` renderer:

1. `HTMLRenderer.visitCodeBlock` **wraps** its ordinary code block in
   `<div class="mermaid-diagram" data-source="<base64>">…</div>`. Base64 so no
   markdown punctuation can break out of the attribute.
2. `DocumentHTML.fillMermaid` (before `fillMath`, so a diagram is never scanned
   for `$…$`) replaces the placeholder with the SVG — or unwraps it.

**Wrapping rather than replacing is the point.** Every fallback — extension
disabled, payload absent, diagram doesn't parse — unwraps to exactly the markup
a normal fence produces, copy button and syntax colouring included, so the
fallback cannot drift from the real thing. The pass must run **even when the
extension is off**, or raw `data-source="…"` placeholders leak into the
finished document. Unwrapping moves the block's `edmund-l<N>` anchor onto the
code block, or a fenced diagram becomes a hole in Read mode's scroll-sync
anchors.

The SVG is spliced in as live markup, not an opaque image, so
`MermaidRenderer.isSafeSVG` is a trust boundary: it rejects script,
`foreignObject`, `use`, event-handler attributes, `@import`, and any `url()`
that is not a same-document fragment reference. **`url(#…)` must stay
allowed** — that is how every arrowhead is drawn (nine in a five-node
flowchart); rejecting `url(` outright silently strips them all.

Colours: only `--bg`/`--fg` are passed, and the library derives the rest by
mixing them at fixed percentages. The CSS rule resets `--line`/`--accent`/
`--muted`/`--surface`/`--border` to `initial` on the SVG, because the page
defines `--accent` (the link colour) on `:root` and it inherits in — arrowheads
were being painted link-blue. No font is passed either: the library's box sizes
come from an Inter-calibrated character-width heuristic, so the editor's serif
body face would risk labels overflowing their boxes.

Edit mode renders the same diagram (`Rendering/EditorTextView+MermaidRendering.swift`),
so both back-ends draw it as ARCHITECTURE §5 asks. Same SVG, different
consumer: CoreSVG (`NSImage(data:)`) ignores CSS custom properties,
`color-mix()` and `<marker>` — and draws black boxes with no labels or
arrowheads when it meets them — so `MermaidSVGFlattener` rewrites those three
and nothing else before the raster. Read mode never sees the flattened form.
The result is vector-backed and synchronous, which is why the Edit-mode path is
the display-math path (overlay on the first character, source hidden, height
reserved) and not an async `WKWebView` snapshot with the §6.1 estimate churn
that would bring.

## 3. Specs

### Sandbox & link policy

The webview needs no file or network reach:

- JavaScript disabled (`allowsContentJavaScript = false`); the page carries
  a `script-src 'none'` CSP meta (`DocumentHTML.full` — Read and Print/PDF
  both consume it); loaded against `baseURL: nil` / explicit `about:blank`.
- Every asset is inlined: math and icons as data URIs; local images as data
  URIs via a `baseURL` (the document's directory) threaded through
  `DocumentHTML`/`ReadModeWebView`/`MarkdownPrinter`. Remote images are off
  by default (`ReadRenderOptions.allowRemoteImages`).
- External `http`/`https`/`mailto` links open in the default browser;
  `file:` and unknown schemes are cancelled instead of fetched in-view.
- `[[Wikilinks]]` and relative markdown links are emitted with private URL
  schemes (`x-edmund-wiki:`, `x-edmund-link:`) so the nav coordinator can
  intercept them and route through the app's document graph — no JavaScript
  involved.
- A link to a local file opens by kind (`LinkedFileOpening`, shared with
  ⌘-click in Edit): text, scripts included, and folders in Edmund; anything
  else in the Quick Look panel (`LinkedFilePreview`), whose own button opens the
  file in its app. Apps, aliases and internet-location files are only selected
  in the Finder: the document picks the path, so a link must not run a file that
  came with it. Symlinks are resolved first.
- "Show in Finder" in the right-click menu needs the link under the pointer,
  which AppKit's `willOpenMenu` isn't given. `ReadModeWebView` asks the page
  just before passing the click on; an answer that comes after the menu opened
  unhides the item in place. The same answer names the other items ("Open
  File", "Copy Path") and lets the copy give the destination as the document has
  it instead of a private URL.

### Raw HTML policy

Read renders raw HTML per GFM (§6.10 inline / §4.6 blocks); Edit shows it
as colored source — the GitHub split (rendered HTML in Edit is impossible
under the storage==rawSource invariant).

The filter, `HTMLRenderer.filterRawHTML`, is the GFM tagfilter (§6.11: the
nine dangerous tag names get `<` → `&lt;`) **plus** hardening beyond spec:
`on*` event-handler attributes stripped, `javascript:`/`vbscript:` URL
schemes neutralized. The sandbox above (JS off, CSP, `baseURL: nil`) sits
behind the filter as defense in depth.

A raw `<img src=…>` (lone or inside a block) is rewritten to the `md-image`
placeholder — the only way images load under `baseURL: nil`, and the
remote-image-policy chokepoint (`DocumentHTML.fillImages`).

Edit-mode side: `.htmlBlock` blocks (all seven §4.6 start conditions in
`BlockParser`) and inline tags (full §6.10 grammar in `parseHTMLTags`)
render as colored source. The `SyntaxHighlighter.htmlFormatTags` whitelist
(`u`/`kbd`/`mark`/`sub`/`sup`/`small`) is *presentation* in Edit (rendered
formatting), not sanitization.

Deliberate divergences from spec:

- The HTML comment regex is laxer (interior `--` allowed).
- A `<`-line that forms a valid table header+separator becomes a table
  (tables win).
- The type-1 tag set is pinned to CommonMark 0.29 (`script|pre|style`, no
  `textarea`).
- A lone self-closing `<script/>` is a type-7 HTML block, not a paragraph.
- The Edit-mode `htmlPairRegex` attr swallow breaks on `>` inside a quoted
  attribute of a whitelist open tag (falls back to colored source).

### Mode-switch viewport sync (Edit ↔ Read)

Line-accurate in both directions:

- Every top-level block in the read HTML carries `id="edmund-l<startLine>"`
  (spliced in `HTMLRenderer.visitDocument`;
  `ReadModeAnchors.topLevelBlockSpans` exposes the same 1-indexed line
  spans to callers).
- `ReadModeWebView` reads and sets its scroll position as (anchor line,
  fraction-into-block) via `evaluateJavaScript` — which runs even with
  content JS disabled and the CSP: both gate only *page content* JS;
  API-injected JS is a separate trusted channel, so the sandbox is
  unchanged. The JS is static templates interpolating only Swift-computed
  numbers. (first block, fraction 0) sets `scrollTop` to 0, the page top,
  rather than the block's top at the viewport top, so entering Read mode
  from the top of a document keeps the body's top padding; an internal link
  to the first block's line lands there too.
- `Document` maps the editor side with `topmostVisibleCharacterOffset()` /
  `line(forOffset:)` / `offset(forLine:)` / `scrollCharacterToTop(_:)`.
  Entry and exit use the same `lineCount` denominator, so an untouched
  round trip is a fixed point.
- Both swap directions are deferred so no intermediate frame is visible:
  Edit→Read swaps in `onLoadFinished` (an HTML cache makes unchanged
  re-entries instant and skips the reload); Read→Edit swaps in
  `readScrollPosition`'s completion, after the editor is positioned while
  still hidden. Re-renders (appearance flip, settings) self-capture and
  restore their scroll.

Two gotchas this feature learned the hard way (owned by
[`../ARCHITECTURE.md`](../ARCHITECTURE.md) §8): capture any viewport anchor
*before* the `viewMode` setter runs, and a far scroll must
style-then-lay-out everything above its target before measuring.
