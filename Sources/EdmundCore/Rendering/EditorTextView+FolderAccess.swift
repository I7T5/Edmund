import AppKit

extension NSAttributedString.Key {
    /// Marks an image token whose folder the sandbox hasn't granted, so a
    /// cmd+click re-offers the grant (`FolderAccess`). The value is the image's
    /// file URL.
    static let editorNeedsFolderAccess = NSAttributedString.Key("EditorNeedsFolderAccess")
}

// MARK: - Folder grants (App Sandbox)
//
// The one UI surface of `FolderAccess`: an open panel preset to the folder that
// holds the document and its images (or a link target's). Raised in three cases:
//   - automatically, once per folder per launch, when a render meets an
//     unreadable local image or a wiki link in an ungranted folder;
//   - from a followed wiki link that can't be read (a target outside the
//     document's folder asks for its own folder);
//   - on cmd+click of a placeholder, as the retry after Cancel, and the only
//     way to an image too far from the document to ask about unprompted.

extension EditorTextView {

    /// Folders already prompted this launch — Cancel means "not now", not
    /// "ask again on every restyle".
    // ponytail: main-thread only, same as the store.
    nonisolated(unsafe) private static var promptedFolders = Set<String>()
    /// The folders a panel was actually opened for, which can be a parent of
    /// several of the above.
    nonisolated(unsafe) private static var offeredFolders = Set<String>()

    private var documentFolder: URL? { document?.fileURL?.deletingLastPathComponent() }

    /// The document's folder when the sandbox needs a grant to read beside it.
    var ungrantedDocumentFolder: URL? {
        guard FolderAccess.isSandboxed, let dir = documentFolder,
              !FolderAccess.covers(dir) else { return nil }
        return dir
    }

    /// The image under a cmd+click that still needs a grant.
    func ungrantedImage(at event: NSEvent) -> URL? {
        guard let storage = textStorage, let i = clickCharIndex(at: event) else { return nil }
        return storage.attribute(.editorNeedsFolderAccess, at: i, effectiveRange: nil) as? URL
    }

    /// Called from styling, for the folder of one unreadable image (default: the
    /// document's, for a wiki link). Styling goes viewport first, so the panel
    /// waits for a look at every image in the document: one question then
    /// covers them all.
    func promptForFolderAccessOnce(for folder: URL? = nil) {
        guard !isOfferingFolderAccess,
              let dir = folder ?? ungrantedDocumentFolder,
              Self.promptedFolders.insert(dir.standardizedFileURL.path).inserted else { return }
        isOfferingFolderAccess = true
        let markdown = rawSource
        let options = ReadRenderOptions(features: markdownFeatures)
        // Off the render path, and out of the initial layout, when the window
        // may not exist yet.
        Task { @MainActor [weak self] in
            let body = try? await ReadHTMLRenderer.shared.render(markdown: markdown, options: options)
            guard let self else { return }
            self.isOfferingFolderAccess = false
            if !self.offerFolderAccess(forImageSources: DocumentHTML.imageSources(in: body ?? ""),
                                       orDocumentFolder: true) {
                Self.promptedFolders.remove(dir.standardizedFileURL.path)   // retry on the next restyle
            }
        }
    }

    /// Offers the folder that holds the document and the images it names in
    /// `sources`, unless it was already offered. Read mode calls this with the
    /// images of its page: the hidden editor may never style that far.
    /// With `orDocumentFolder` it asks for that folder even when no image needs
    /// it (a wiki link does). Returns false when there was no window to ask in.
    @discardableResult
    public func offerFolderAccess(forImageSources sources: [String],
                                  orDocumentFolder: Bool = false) -> Bool {
        guard FolderAccess.isSandboxed, !isOfferingFolderAccess, let documentFolder else { return true }
        // `fileExists` sees ungranted files too (`FolderAccess`): a broken link
        // must not widen the question.
        let files = sources.compactMap(resolveImageURL).filter {
            !FolderAccess.covers($0) && FileManager.default.fileExists(atPath: $0.path)
        }
        let offer = FolderAccess.folderToOffer(documentFolder: documentFolder, files: files)
        guard !FolderAccess.covers(offer), !files.isEmpty || orDocumentFolder else { return true }
        guard let window, window.attachedSheet == nil else { return false }
        for file in files {
            Self.promptedFolders.insert(file.standardizedFileURL.deletingLastPathComponent().path)
        }
        guard Self.offeredFolders.insert(offer.standardizedFileURL.path).inserted else { return true }
        requestFolderAccess(for: offer)
        return true
    }

    /// The retry on a placeholder: the folder shared with the document, or the
    /// image's own when that would be too broad.
    func requestFolderAccess(forImage image: URL) {
        guard let documentFolder else { return }
        let offer = FolderAccess.folderToOffer(documentFolder: documentFolder, files: [image])
        let covered = FolderAccess.folder(covering: image.standardizedFileURL.path,
                                          in: [offer.standardizedFileURL.path]) != nil
        requestFolderAccess(for: covered ? offer : image.standardizedFileURL.deletingLastPathComponent())
    }

    /// Asks for `folder` (default: the document's); on OK stores the grant,
    /// which redraws every open document (`.folderAccessGranted`), then runs
    /// `then` (a retried link follow).
    func requestFolderAccess(for folder: URL? = nil, then: (() -> Void)? = nil) {
        guard let window, let dir = folder ?? documentFolder else { return }
        let panel = NSOpenPanel()
        panel.canChooseFiles = false
        panel.canChooseDirectories = true
        panel.canCreateDirectories = false
        panel.directoryURL = dir
        panel.prompt = "Allow"
        panel.message = "Edmund needs access to \(dir.lastPathComponent) to show its images and linked notes."
        panel.beginSheetModal(for: window) { response in
            guard response == .OK, let url = panel.url else { return }
            FolderAccess.grant(url)
            then?()
        }
    }
}
