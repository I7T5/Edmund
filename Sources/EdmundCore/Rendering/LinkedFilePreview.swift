import QuickLookUI

// MARK: - Quick Look for linked files
//
// Following a link to a picture, a PDF or any other file Edmund doesn't edit
// shows it in the panel Finder opens with Space. The panel has its own "Open
// with…" button, so nothing leaves for another app until the user says so.

/// What the shared Quick Look panel shows. The panel takes its contents from
/// the first responder of the main window: the editor or the Read page, which
/// both forward to this.
@MainActor
final class LinkedFilePreview: NSObject, @preconcurrency QLPreviewPanelDataSource {

    static let shared = LinkedFilePreview()

    /// The last file shown; nil until a link opens one.
    private(set) var file: URL?

    func show(_ file: URL) {
        self.file = file
        guard let panel = QLPreviewPanel.shared() else { return }
        if panel.isVisible {
            panel.updateController()
            panel.reloadData()
        }
        panel.makeKeyAndOrderFront(nil)
    }

    func numberOfPreviewItems(in panel: QLPreviewPanel!) -> Int { file == nil ? 0 : 1 }

    func previewPanel(_ panel: QLPreviewPanel!, previewItemAt index: Int) -> QLPreviewItem! {
        file as NSURL?
    }

    // The panel asks on the main thread, but AppKit declares these methods
    // without saying so.

    nonisolated static var hasFile: Bool {
        MainActor.assumeIsolated { shared.file != nil }
    }

    nonisolated static func takeControl(of panel: QLPreviewPanel) {
        MainActor.assumeIsolated { panel.dataSource = shared }
    }

    /// False when the panel wasn't showing a linked file.
    nonisolated static func releaseControl(of panel: QLPreviewPanel) -> Bool {
        MainActor.assumeIsolated {
            guard panel.dataSource === shared else { return false }
            panel.dataSource = nil
            return true
        }
    }
}

extension EditorTextView {
    public override func acceptsPreviewPanelControl(_ panel: QLPreviewPanel!) -> Bool {
        LinkedFilePreview.hasFile || super.acceptsPreviewPanelControl(panel)
    }

    public override func beginPreviewPanelControl(_ panel: QLPreviewPanel!) {
        guard LinkedFilePreview.hasFile else { return super.beginPreviewPanelControl(panel) }
        LinkedFilePreview.takeControl(of: panel)
    }

    public override func endPreviewPanelControl(_ panel: QLPreviewPanel!) {
        if !LinkedFilePreview.releaseControl(of: panel) { super.endPreviewPanelControl(panel) }
    }
}

extension ReadModeWebView {
    public override func acceptsPreviewPanelControl(_ panel: QLPreviewPanel!) -> Bool {
        LinkedFilePreview.hasFile || super.acceptsPreviewPanelControl(panel)
    }

    public override func beginPreviewPanelControl(_ panel: QLPreviewPanel!) {
        guard LinkedFilePreview.hasFile else { return super.beginPreviewPanelControl(panel) }
        LinkedFilePreview.takeControl(of: panel)
    }

    public override func endPreviewPanelControl(_ panel: QLPreviewPanel!) {
        if !LinkedFilePreview.releaseControl(of: panel) { super.endPreviewPanelControl(panel) }
    }
}
