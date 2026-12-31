import Testing
import Foundation
@testable import EdmundCore

/// The sandbox folder-grant store. Security-scoped bookmarks can't be created
/// or resolved outside a sandboxed process, so `swift test` covers the pure
/// matching and the unsandboxed no-op contract; the grant flow itself is on
/// the live checklist (sandboxed build, cmd+click a placeholder).
@Suite("Folder access")
struct FolderAccessTests {

    @Test("A grant covers the folder itself and anything below it")
    func coversNested() {
        let granted = ["/Users/x/Notes"]
        #expect(FolderAccess.folder(covering: "/Users/x/Notes", in: granted) == "/Users/x/Notes")
        #expect(FolderAccess.folder(covering: "/Users/x/Notes/pic.png", in: granted) == "/Users/x/Notes")
        #expect(FolderAccess.folder(covering: "/Users/x/Notes/deep/er/pic.png", in: granted) == "/Users/x/Notes")
    }

    @Test("Matching is on whole path components, not string prefixes")
    func wholeComponents() {
        let granted = ["/Users/x/Notes", "/Users/x/Other/"]
        #expect(FolderAccess.folder(covering: "/Users/x/Notes2/pic.png", in: granted) == nil)
        #expect(FolderAccess.folder(covering: "/Users/x/Other/pic.png", in: granted) == "/Users/x/Other/")
        #expect(FolderAccess.folder(covering: "/Users/x/pic.png", in: []) == nil)
    }

    @Test("Unsandboxed: every URL counts as covered")
    func unsandboxedCoversAll() {
        #expect(!FolderAccess.isSandboxed)
        #expect(FolderAccess.covers(URL(fileURLWithPath: "/nowhere/at/all.png")))
    }

    private func offer(_ document: String, _ files: String...) -> String {
        FolderAccess.folderToOffer(documentFolder: URL(fileURLWithPath: document),
                                   files: files.map { URL(fileURLWithPath: $0) },
                                   home: "/Users/x").path
    }

    @Test("One question covers the document and the images around it")
    func offersTheSharedFolder() {
        let docs = "/Users/x/Projects/game/docs"
        #expect(offer(docs, docs + "/pics/a.png") == docs)
        #expect(offer(docs, docs + "/../tokens/one/a.png") == "/Users/x/Projects/game")
        #expect(offer(docs, docs + "/pics/a.png", docs + "/../tokens/a.png",
                      docs + "/../maps/b.png") == "/Users/x/Projects/game")
        #expect(offer("/Volumes/Disk/game/docs", "/Volumes/Disk/game/a.png") == "/Volumes/Disk/game")
        let iCloud = "/Users/x/Library/Mobile Documents/com~apple~CloudDocs/game"
        #expect(offer(iCloud + "/docs", iCloud + "/a.png") == iCloud)
    }

    // The document names the files, so it must not be able to ask for much more
    // than itself.
    @Test("A distant image does not widen the question", arguments: [
        "/etc/a.png", "/Users/x/a.png", "/Users/x/.ssh/a.png", "/Users/y/a.png",
        "/Users/x/Projects/other/a.png", "/Users/x/Library/a.png",
    ])
    func distantImagesAreLeftOut(file: String) {
        let docs = "/Users/x/Projects/game/docs"
        #expect(offer(docs, file) == docs)
        #expect(offer(docs, file, "/Users/x/Projects/game/a.png") == "/Users/x/Projects/game")
    }

    @Test("Shared folders that hold everything are never offered")
    func broadFolders() {
        #expect(offer("/Volumes/Disk/docs", "/Volumes/Disk/a.png") == "/Volumes/Disk/docs")
        #expect(offer("/Users/x/Library/A/docs", "/Users/x/Library/A/a.png") == "/Users/x/Library/A/docs")
        let iCloud = "/Users/x/Library/Mobile Documents/com~apple~CloudDocs"
        #expect(offer(iCloud + "/docs", iCloud + "/a.png") == iCloud + "/docs")
    }

    @MainActor
    @Test("Image sources are read from the rendered page, not from code")
    func imageSources() {
        let markdown = """
        ![a](pics/a.png)

        > text <img src="../tokens/b.png" width="64" alt="B">

        `![c](c.png)` and ![d](https://example.com/d.png)
        """
        #expect(DocumentHTML.imageSources(in: HTMLRenderer.render(markdown: markdown, options: .default))
            == ["pics/a.png", "../tokens/b.png", "https://example.com/d.png"])
    }

    @Test("Read mode tells a denied image from a broken one")
    func deniedOrBroken() throws {
        let file = FileManager.default.temporaryDirectory
            .appendingPathComponent("denied-\(UUID().uuidString).png")
        defer { try? FileManager.default.removeItem(at: file) }
        try Data("no image".utf8).write(to: file)
        #expect(LocalImageInlining.failure(reading: file, isCovered: { _ in false }) == .notAnImage)
        try FileManager.default.setAttributes([.posixPermissions: 0], ofItemAtPath: file.path)
        #expect(LocalImageInlining.failure(reading: file, isCovered: { _ in false }) == .needsFolderAccess)
        #expect(LocalImageInlining.failure(reading: file, isCovered: { _ in true }) == .notAnImage)
    }
}
