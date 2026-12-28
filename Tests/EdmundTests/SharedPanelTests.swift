import Testing
import AppKit
@testable import EdmundCore

/// AppKit updates the shared panels only from a key window that is ordered in.
/// The test app is never active, so this one says it is key, and it stays where
/// it is put: off screen.
private final class KeyWindow: NSWindow {
    override var isKeyWindow: Bool { true }
    override func constrainFrameRect(_ frameRect: NSRect, to screen: NSScreen?) -> NSRect {
        frameRect
    }
}

/// The editor leaves AppKit's shared font and color panels alone. A color well
/// in Settings follows the color panel, so anything the editor wrote there
/// ended up in the theme (issue #432).
@Suite("Shared font and color panels", .serialized)
@MainActor
struct SharedPanelTests {

    private func loadEditor() -> (EditorTextView, NSWindow) {
        let editor = makeEditor()
        editor.loadContent("one two three\n")
        let window = KeyWindow(contentRect: editor.frame.offsetBy(dx: -9000, dy: -9000),
                               styleMask: [.titled], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = editor
        window.makeFirstResponder(editor)
        window.makeKeyAndOrderFront(nil)
        ensureFullLayout(editor)
        return (editor, window)
    }

    @Test("Selecting text leaves the shared panels alone")
    func selectionLeavesPanelsAlone() throws {
        let (editor, window) = loadEditor()
        defer { window.orderOut(nil) }
        let picked = NSColor(srgbRed: 1, green: 0, blue: 1, alpha: 1)
        let font = try #require(NSFont(name: "Courier", size: 31))
        NSColorPanel.shared.color = picked
        NSFontManager.shared.setSelectedFont(font, isMultiple: false)
        editor.setSelectedRange(NSRange(location: 4, length: 3))
        #expect(NSColorPanel.shared.color == picked)
        #expect(NSFontManager.shared.selectedFont == font)
    }

    /// Why the panels are not simply switched off: the context menu's Font
    /// submenu goes with `usesFontPanel`, and the format popover replaces it.
    @Test("The context menu keeps its Font submenu")
    func contextMenuKeepsFont() throws {
        let (editor, window) = loadEditor()
        defer { window.orderOut(nil) }
        let event = try #require(NSEvent.mouseEvent(
            with: .rightMouseDown, location: NSPoint(x: 20, y: editor.frame.height - 20),
            modifierFlags: [], timestamp: 0, windowNumber: window.windowNumber,
            context: nil, eventNumber: 0, clickCount: 1, pressure: 1))
        let menu = try #require(editor.menu(for: event))
        #expect(menu.items.contains { item in
            item.submenu?.items.contains {
                $0.action == #selector(NSFontManager.orderFrontFontPanel(_:))
            } == true
        })
    }
}
