import AppKit
import UniformTypeIdentifiers

// MARK: - Internal Link Following
//
// `[[wikilinks]]` and regular `[](dest)` links share one navigation core:
//   - `#heading`            → scroll to a heading in the current document,
//   - `path` / `path#head`  → resolve a file under the opened file's directory
//                             (a direct child, else a recursive search), open
//                             it, and scroll to the heading if one was named;
//                             a picture, PDF or the like shows in Quick Look
//                             (`LinkedFileOpening`),
//   - external URL (scheme) → open in the default app (regular links only).
//
// Resolution needs only the opened file (its directory), not a vault folder.

/// Implemented by the owning document so a freshly opened document can be
/// scrolled to a heading after a cross-file link is followed.
@MainActor
public protocol HeadingNavigable: AnyObject {
    func navigateToHeading(_ heading: String)
}

extension EditorTextView {

    // MARK: Hit testing

    /// The wikilink target under a mouse event, or nil if the click doesn't land
    /// on wikilink display text.
    func wikiTarget(at event: NSEvent) -> String? {
        guard let storage = textStorage, let i = clickCharIndex(at: event) else { return nil }
        return storage.attribute(.editorWikiTarget, at: i, effectiveRange: nil) as? String
    }

    /// True when `target` names a note that isn't there, so it can be drawn as
    /// a placeholder. Never true for `#heading` links, or while the sandbox
    /// hasn't granted the folder, because `fileExists` returns true for
    /// ungranted files; the folder prompt handles that case.
    func wikiNoteIsMissing(_ target: String) -> Bool {
        let path = Self.splitHeading(target).path
        guard !path.isEmpty, let docDir = document?.fileURL?.deletingLastPathComponent(),
              FolderAccess.covers(docDir) else { return false }
        if docDir != wikiNoteExistsDir {
            wikiNoteExists.removeAll()
            wikiNoteExistsDir = docDir
        }
        if let known = wikiNoteExists[path] { return !known }
        let exists = wikiNoteResolves(path)
        wikiNoteExists[path] = exists
        return !exists
    }

    private func wikiNoteResolves(_ path: String) -> Bool {
        resolveLinkedFile(path).map { FileManager.default.fileExists(atPath: $0.path) } ?? false
    }

    /// Re-checks the cached missing notes; true when any now exists (its cache
    /// entry is flipped, so the caller restyles).
    func refreshMissingWikiNotes() -> Bool {
        var flipped = false
        for (path, exists) in wikiNoteExists where !exists && wikiNoteResolves(path) {
            wikiNoteExists[path] = true
            flipped = true
        }
        return flipped
    }

    // MARK: Following

    /// Follows a `[[wikilink]]` target (`path#heading`, no scheme, `.md` implied).
    public func followWikiLink(_ target: String) {
        let (path, heading) = Self.splitHeading(target)
        if path.isEmpty {
            if let heading { scrollToHeading(heading) } else { NSSound.beep() }
            return
        }
        openLinkedFile(path: path, heading: heading)
    }

    /// Selects a `[[wikilink]]`'s file in the Finder.
    public func revealWikiLink(_ target: String) {
        revealLinkedFile(path: Self.splitHeading(target).path)
    }

    /// Follows a regular markdown link destination: an external URL opens in the
    /// default app; `#heading` scrolls in-document; a local `path#heading`
    /// resolves a file and opens it (scrolling to the heading if named).
    public func followLinkDestination(_ destination: String) {
        let dest = destination.trimmingCharacters(in: .whitespaces)
        if let url = URL(string: dest), let scheme = url.scheme, scheme != "file" {
            NSWorkspace.shared.open(url)
            return
        }
        let (path, heading) = Self.decodedFileLink(dest)
        if path.isEmpty {
            if let heading { scrollToHeading(heading) } else { NSSound.beep() }
            return
        }
        openLinkedFile(path: path, heading: heading)
    }

    /// Selects the file of a regular markdown link destination in the Finder.
    public func revealLinkDestination(_ destination: String) {
        revealLinkedFile(path: Self.decodedFileLink(destination.trimmingCharacters(in: .whitespaces)).path)
    }

    /// A markdown link destination is URL-encoded (e.g. `%20` for a space), so
    /// this decodes both the path and the heading anchor.
    private static func decodedFileLink(_ dest: String) -> (path: String, heading: String?) {
        let (path, heading) = splitHeading(dest)
        return (path.removingPercentEncoding ?? path, heading.map { $0.removingPercentEncoding ?? $0 })
    }

    /// Resolves `path` to a file Edmund may read and hands it to `action`,
    /// asking for its folder first when the sandbox blocks it.
    private func withLinkedFile(path: String, _ action: @escaping (URL) -> Void) {
        let resolved = resolveLinkedFile(path)
        guard let fileURL = resolved, FolderAccess.covers(fileURL) else {
            // Sandboxed and the folder isn't granted: the recursive search
            // can't run and `openDocument` would fail with a permission alert.
            // Offer the grant, then retry (once granted, `covers` is true). A
            // resolved target outside the document's folder (absolute, `~`,
            // `file:`) needs its own folder granted; an unresolved one means
            // the search itself was blocked, so ask for the document's.
            let folder = resolved?.deletingLastPathComponent() ?? ungrantedDocumentFolder
            if FolderAccess.isSandboxed, let folder {
                requestFolderAccess(for: folder) { [weak self] in self?.withLinkedFile(path: path, action) }
            } else {
                NSSound.beep()
            }
            return
        }
        // Without `..`: the Finder selects the wrong item for `doc/../img/a.png`.
        action(fileURL.standardizedFileURL)
    }

    private func revealLinkedFile(path: String) {
        guard !path.isEmpty else { NSSound.beep(); return }
        withLinkedFile(path: path) { file in
            guard FileManager.default.fileExists(atPath: file.path) else { NSSound.beep(); return }
            NSWorkspace.shared.activateFileViewerSelecting([file])
        }
    }

    /// Opens the file `path` names: text in Edmund, scrolled to `heading` when
    /// one is named (cross-file, via `HeadingNavigable`), anything else as
    /// `LinkedFileOpening` says.
    private func openLinkedFile(path: String, heading: String?) {
        withLinkedFile(path: path) { fileURL in
            // What the link leads to decides, and is what opens: a symlink's
            // own name says nothing.
            let target = fileURL.resolvingSymlinksInPath()
            switch LinkedFileOpening(for: target) {
            case .inEdmund: Self.openDocument(fileURL, heading: heading)
            case .inQuickLook: LinkedFilePreview.shared.show(target)
            case .revealOnly: NSWorkspace.shared.activateFileViewerSelecting([target])
            }
        }
    }

    private static func openDocument(_ fileURL: URL, heading: String?) {
        NSDocumentController.shared.openDocument(withContentsOf: fileURL, display: true) { _, _, error in
            if let error {
                NSAlert(error: error).runModal()
                return
            }
            guard let heading else { return }
            // Re-find the document by URL on the main actor (the NSDocument
            // isn't Sendable, so we don't capture it across the boundary). By
            // now its content has loaded (showWindows → loadContent).
            Task { @MainActor in
                let doc = NSDocumentController.shared.document(for: fileURL)
                (doc as? HeadingNavigable)?.navigateToHeading(heading)
            }
        }
    }

    // MARK: Heading navigation

    /// Scrolls to the first heading block whose text matches `heading`
    /// (case-insensitive), or — when `heading` is a `^blockid` fragment — to the
    /// block defining that id. Beeps if there is no match. This is the single
    /// chokepoint every internal-link caller funnels through (`[[#heading]]`,
    /// `[[note#heading]]`, `[[#^id]]`, `[[note#^id]]`, and cross-file opens via
    /// `navigateToHeading`), so block-id dispatch and the Edit/Read surface
    /// switch both live here.
    public func scrollToHeading(_ heading: String) {
        if heading.hasPrefix("^") {
            scrollToBlockID(String(heading.dropFirst()))
            return
        }
        let want = heading.lowercased()
        for block in blocks {
            guard case .heading = block.kind,
                  Self.headingText(block.content).lowercased() == want else { continue }
            scrollToBlock(block.range)
            return
        }
        NSSound.beep()
    }

    /// Scrolls to the block that defines the Obsidian `^id` block reference
    /// (a trailing `^id` at the end of a block). Beeps if none does.
    public func scrollToBlockID(_ id: String) {
        for block in blocks {
            var refs: [SyntaxHighlighter.Span] = []
            SyntaxHighlighter.parseBlockRef(block.content, into: &refs)
            let matches = refs.contains {
                if case .blockRef(let bid) = $0.kind { return bid == id }
                return false
            }
            if matches { scrollToBlock(block.range); return }
        }
        NSSound.beep()
    }

    /// The document's headings in source order, for the inspector's outline.
    /// Read off the parsed blocks, so a `#` in a code fence or front matter is
    /// never one.
    ///
    /// Whole-document: the open inspector calls this once per typing pause
    /// (0.3s debounce), whatever the edit touched — ~5.4ms in a debug build on
    /// 12,073 blocks / 1,509 headings, mostly the block iteration. Bounded
    /// alternative if it matters: recompute only the edited blocks' headings
    /// (performance.md §4).
    public var outlineHeadings: [OutlineHeading] {
        blocks.compactMap { block in
            guard case .heading(let level) = block.kind else { return nil }
            return OutlineHeading(level: level, title: OutlineHeading.title(of: block.content),
                                  range: block.range)
        }
    }

    /// The front matter's top-level pairs, for the inspector's Info pane.
    /// Front matter is only ever the first block, so this is O(1) in the
    /// document and O(front matter) in the parse.
    public var frontMatterPairs: [(key: String, value: String)] {
        guard let first = blocks.first, case .frontMatter = first.kind else { return [] }
        return FrontMatter.pairs(in: first.content)
    }

    /// Brings `range`'s block into view. In Edit/Source the editor selects the
    /// block (a visible highlight) and scrolls to it; in Read mode the editor is
    /// hidden, so it scrolls the web view instead — mapping the block's source
    /// line to the nearest top-level anchor the read view actually carries.
    public func scrollToBlock(_ range: NSRange) {
        if viewMode == .reading {
            let line = line(forOffset: range.location)
            // Anchors exist only on top-level block starts; snap `line` to the
            // enclosing block's start so `edmund-l<line>` resolves (reuses the
            // same span map the Read→Edit round trip uses in reverse).
            let spans = ReadModeAnchors.topLevelBlockSpans(for: rawSource)
            let anchorLine = spans.first(where: { $0.startLine <= line && line <= $0.endLine })?.startLine
                ?? spans.last(where: { $0.startLine <= line })?.startLine
                ?? line
            onReadScrollToLine?(anchorLine)
        } else {
            setSelectedRange(range)
            scrollRangeToVisible(range)
        }
    }

    /// The text of a heading line, stripped of its leading `#`s and whitespace.
    static func headingText(_ line: String) -> String {
        var s = Substring(line)
        while s.first == "#" { s = s.dropFirst() }
        return s.trimmingCharacters(in: .whitespaces)
    }

    /// Splits `path#heading` (or `#heading`, or `path`) into a path and the
    /// deepest heading component (so `Note#H1#H2` targets `H2`). A nil heading
    /// means none was named.
    static func splitHeading(_ s: String) -> (path: String, heading: String?) {
        let ns = s as NSString
        let hash = ns.range(of: "#")
        guard hash.location != NSNotFound else {
            return (s.trimmingCharacters(in: .whitespaces), nil)
        }
        let path = ns.substring(to: hash.location).trimmingCharacters(in: .whitespaces)
        let rest = ns.substring(from: hash.upperBound)
        let heading = rest.split(separator: "#").last
            .map { $0.trimmingCharacters(in: .whitespaces) }
            .flatMap { $0.isEmpty ? nil : $0 }
        return (path, heading)
    }

    // MARK: File resolution

    /// Resolves a link `path` to a file URL. Absolute / `~` / `file:` paths load
    /// directly; otherwise it resolves under the opened file's directory — a
    /// direct child first, else a recursive search by filename — appending `.md`
    /// when the path has no extension (Obsidian-style wikilinks omit it).
    func resolveLinkedFile(_ path: String) -> URL? {
        if let url = URL(string: path), url.scheme == "file" { return url }
        if path.hasPrefix("/") { return URL(fileURLWithPath: path) }
        if path.hasPrefix("~") { return URL(fileURLWithPath: (path as NSString).expandingTildeInPath) }

        guard let docDir = document?.fileURL?.deletingLastPathComponent() else { return nil }
        let fm = FileManager.default
        let rel = (path as NSString).pathExtension.isEmpty ? path + ".md" : path

        let direct = docDir.appendingPathComponent(rel)
        if fm.fileExists(atPath: direct.path) { return direct }

        // Recursive search by the link's filename (Obsidian resolves by name).
        let wantName = (rel as NSString).lastPathComponent.lowercased()
        if let walker = fm.enumerator(at: docDir, includingPropertiesForKeys: nil,
                                       options: [.skipsHiddenFiles, .skipsPackageDescendants]) {
            for case let url as URL in walker where url.lastPathComponent.lowercased() == wantName {
                return url
            }
        }
        return nil
    }
}

// MARK: - What a linked file opens in

/// What following a link to a local file does. The document picks the file, and
/// one that came with it (in the same archive, say) is no more trusted than it
/// is, so a click only ever shows it: nothing runs, no other app starts.
enum LinkedFileOpening: Equatable {
    /// Text of any kind, scripts included (shown, never run), and folders.
    case inEdmund
    /// Everything else: pictures, PDFs, office documents, archives… The panel
    /// has a button that opens the file in its own app (`LinkedFilePreview`).
    case inQuickLook
    /// Apps, and files that only point somewhere else: Quick Look's button would
    /// launch the one and follow the other.
    case revealOnly

    /// `file` must have its symlinks resolved.
    init(for file: URL) {
        let values = try? file.resourceValues(forKeys: [.contentTypeKey, .isDirectoryKey, .isPackageKey])
        let ext = file.pathExtension.lowercased()
        // The type on disk knows an alias from the picture it is named after.
        let type = values?.contentType ?? UTType(filenameExtension: ext)
        func isAny(_ kinds: [UTType]) -> Bool { kinds.contains { type?.conforms(to: $0) == true } }

        if isAny([.application, .aliasFile, .internetLocation]) {
            self = .revealOnly
        } else if values?.isDirectory == true {
            self = values?.isPackage == true ? .inQuickLook : .inEdmund
        } else if ext.isEmpty || ext == "ts" {
            // README, LICENSE. And TypeScript, which the system takes for video.
            self = .inEdmund
        } else if isAny([.image]) {   // SVG is text too
            self = .inQuickLook
        } else {   // missing: opening it in Edmund reports that
            self = isAny([.text]) || values == nil ? .inEdmund : .inQuickLook
        }
    }
}
