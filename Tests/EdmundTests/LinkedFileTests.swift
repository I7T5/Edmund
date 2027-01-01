import AppKit
import Testing
@testable import EdmundCore

/// What following a link to a local file opens it in.
@Suite("Links to files")
struct LinkedFileTests {

    /// The files are empty or plain text: the kind goes by name and type only.
    @Test("A link to a file shows it and runs nothing", arguments: [
        ("a.md", .inEdmund), ("a.txt", .inEdmund), ("a.html", .inEdmund), ("a.json", .inEdmund),
        ("a.ts", .inEdmund), ("README", .inEdmund),
        ("a.sh", .inEdmund), ("a.command", .inEdmund), ("a.py", .inEdmund), ("a.scpt", .inEdmund),
        ("a.png", .inQuickLook), ("a.JPG", .inQuickLook), ("a.svg", .inQuickLook),
        ("a.pdf", .inQuickLook), ("a.mp3", .inQuickLook), ("a.mov", .inQuickLook),
        ("a.docx", .inQuickLook), ("a.zip", .inQuickLook), ("a.pkg", .inQuickLook),
        ("a.dmg", .inQuickLook), ("a.terminal", .inQuickLook),
        ("a.jar", .inQuickLook), ("a.unheard-of", .inQuickLook),
        ("a.webloc", .revealOnly), ("a.inetloc", .revealOnly), ("a.fileloc", .revealOnly),
    ] as [(String, LinkedFileOpening)])
    func linkedFileOpening(name: String, expected: LinkedFileOpening) throws {
        try withFolder { dir in
            let file = dir.appendingPathComponent(name)
            try Data("x".utf8).write(to: file)
            #expect(LinkedFileOpening(for: file) == expected)
        }
    }

    @Test("Folders open in Edmund, apps are only shown, and an alias isn't what it is named")
    func linkedFolderAppAlias() throws {
        try withFolder { dir in
            let fm = FileManager.default
            let folder = dir.appendingPathComponent("v1.2"), app = dir.appendingPathComponent("a.app")
            try fm.createDirectory(at: folder, withIntermediateDirectories: true)
            try fm.createDirectory(at: app.appendingPathComponent("Contents"), withIntermediateDirectories: true)
            #expect(LinkedFileOpening(for: folder) == .inEdmund)
            #expect(LinkedFileOpening(for: app) == .revealOnly)

            let alias = dir.appendingPathComponent("photo.png")
            try URL.writeBookmarkData(app.bookmarkData(options: .suitableForBookmarkFile), to: alias)
            #expect(LinkedFileOpening(for: alias) == .revealOnly)

            let missing = dir.appendingPathComponent("gone.zip")
            #expect(LinkedFileOpening(for: missing) == .inEdmund)
        }
    }

    private func withFolder(_ body: (URL) throws -> Void) throws {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("linked-\(UUID().uuidString)").resolvingSymlinksInPath()
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        try body(dir)
    }
}

/// Read mode's right-click menu on a link.
@MainActor
@Suite("Link menu in Read mode")
struct LinkMenuTests {

    @Test("Show in Finder is offered for links to files only", arguments: [
        ("x-edmund-link:%2E%2E%2Fa%2Epng", "../a.png"), ("x-edmund-wiki:Note%23Heading", "Note#Heading"),
        ("x-edmund-wiki:%23Heading", nil), ("about:blank#section", nil),
        ("https://example.invalid/a.png", nil), ("x-edmund-copy:YWJj", nil), ("x-edmund-task:1", nil),
    ] as [(String, String?)])
    func revealAction(link: String, target: String?) throws {
        let url = try #require(URL(string: link))
        #expect(ReadModeWebView.revealAction(for: url)?.target == target)
    }

    @Test("Copy Link gives the destination in the document, never a private URL", arguments: [
        ("x-edmund-link:%2E%2E%2Fa%2520b%2Epng", "../a%20b.png"), ("x-edmund-wiki:Note%23Heading", "Note#Heading"),
        ("about:blank#%C5%BB%C3%B3%C5%82w", "#\u{17B}\u{F3}\u{142}w"), ("about:blank#a%20b", "#a%20b"),
        ("https://example.invalid/a#b", nil), ("mailto:a@example.invalid", nil),
    ] as [(String, String?)])
    func copiedLink(link: String, text: String?) throws {
        let url = try #require(URL(string: link))
        #expect(ReadModeWebView.copiedLink(for: url) == text)
    }

    @Test("The link menu drops WebKit's dead items and holds Show in Finder until the link is known")
    func linkMenu() throws {
        let webView = ReadModeWebView()
        let menu = NSMenu()
        for name in ["OpenLink", "OpenLinkInNewWindow", "DownloadLinkedFile", "CopyLink"] {
            let item = menu.addItem(withTitle: name, action: nil, keyEquivalent: "")
            item.identifier = NSUserInterfaceItemIdentifier("WKMenuItemIdentifier" + name)
        }
        let click = try #require(NSEvent.mouseEvent(
            with: .rightMouseDown, location: .zero, modifierFlags: [], timestamp: 0, windowNumber: 0,
            context: nil, eventNumber: 0, clickCount: 1, pressure: 1))
        webView.willOpenMenu(menu, with: click)
        #expect(menu.items.map(\.title) == ["OpenLink", "Show in Finder", "CopyLink", "", "Inspect Element"])
        #expect(menu.items[1].isHidden)
    }
}
