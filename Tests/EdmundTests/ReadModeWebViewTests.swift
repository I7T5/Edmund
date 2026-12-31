import Testing
import WebKit
@testable import EdmundCore

@Suite("ReadModeWebView — navigation delegate")
@MainActor
struct ReadModeWebViewTests {

    // Regression guard: WebKit only calls a delegate method it passes
    // `respondsToSelector:`. Under Swift 6 the completion-handler form of
    // `decidePolicyFor` fails to satisfy the (concurrency-annotated) protocol
    // requirement and gets registered under the wrong selector, so WebKit never
    // calls it and every link navigates in-view. The async form registers the
    // correct selector — assert that here so the fix can't silently regress.
    @Test("nav delegate responds to the real decidePolicyFor selector")
    func decidePolicySelectorRegistered() {
        let webView = ReadModeWebView()
        let delegate = webView.navigationDelegate as? NSObject
        #expect(delegate != nil)
        let selector = NSSelectorFromString("webView:decidePolicyForNavigationAction:decisionHandler:")
        #expect(delegate?.responds(to: selector) == true)
    }

    @Test("navigation policy only allows read-mode routes and browser handoffs")
    func navigationPolicyClassifiesSchemes() {
        #expect(ReadModeNavigationPolicy.decision(
            for: URL(string: "about:blank#section")!,
            navigationType: .linkActivated) == .allow)
        #expect(ReadModeNavigationPolicy.decision(
            for: URL(string: "x-edmund-wiki:Note%23Heading")!,
            navigationType: .linkActivated) == .openWiki("Note#Heading"))
        #expect(ReadModeNavigationPolicy.decision(
            for: URL(string: "x-edmund-link:notes%2Ftoday.md")!,
            navigationType: .linkActivated) == .openInternal("notes/today.md"))
        #expect(ReadModeNavigationPolicy.decision(
            for: URL(string: "https://example.com")!,
            navigationType: .linkActivated) == .openExternal(URL(string: "https://example.com")!))
        #expect(ReadModeNavigationPolicy.decision(
            for: URL(string: "x-edmund-copy:bGV0IHggPSAx")!,
            navigationType: .linkActivated) == .copyCode("bGV0IHggPSAx"))
        #expect(ReadModeNavigationPolicy.decision(
            for: URL(string: "x-edmund-task:12")!,
            navigationType: .linkActivated) == .toggleTask(12))
        #expect(ReadModeNavigationPolicy.decision(
            for: URL(string: "x-edmund-task:twelve")!,
            navigationType: .linkActivated) == .cancel)
        #expect(ReadModeNavigationPolicy.decision(
            for: URL(string: "file:///etc/passwd")!,
            navigationType: .linkActivated) == .cancel)
        #expect(ReadModeNavigationPolicy.decision(
            for: URL(string: "ftp://example.com/file")!,
            navigationType: .linkActivated) == .cancel)
        #expect(ReadModeNavigationPolicy.decision(
            for: URL(string: "about:blank")!,
            navigationType: .reload) == .reload)
    }

    // Entering Read mode from the top of a document restores (first block, 0).
    // Putting that block's top at the viewport top scrolled the page's top
    // padding away, so the heading sat against the toolbar.
    @Test("the start of the first block scrolls to the top of the page")
    func firstBlockStartIsPageTop() async throws {
        let webView = ReadModeWebView()
        webView.frame = NSRect(x: 0, y: 0, width: 400, height: 200)
        var loaded = false
        webView.onLoadFinished = { loaded = true }
        let body = (1...40).map { "Paragraph \($0)." }.joined(separator: "\n\n")
        webView.render(markdown: "# Title\n\n" + body, theme: .default, callouts: [:])
        for _ in 0..<200 where !loaded { try await Task.sleep(for: .milliseconds(50)) }
        #expect(loaded)

        func scrollTop() async throws -> Double? {
            (try await webView.evaluateJavaScript("document.scrollingElement.scrollTop") as? NSNumber)?.doubleValue
        }
        let firstID = try await webView.evaluateJavaScript("document.querySelector('[id^=\"edmund-l\"]').id") as? String
        let firstLine = try #require(firstID.flatMap { Int($0.dropFirst("edmund-l".count)) })
        _ = try await webView.evaluateJavaScript("document.scrollingElement.scrollTop = 300")
        #expect((try await scrollTop() ?? 0) > 0)
        webView.setScrollPosition(line: firstLine, fraction: 0)
        #expect(try await scrollTop() == 0)
        // Anywhere else still puts the block's top at the viewport top.
        webView.setScrollPosition(line: firstLine, fraction: 0.5)
        #expect((try await scrollTop() ?? 0) > 0)
    }

    // A file that appears stands in for one the sandbox stops blocking.
    @Test("granting a folder shows its images without leaving Read mode")
    func folderGrantReloadsThePage() async throws {
        let folder = FileManager.default.temporaryDirectory
            .appendingPathComponent("folder-grant-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let webView = ReadModeWebView()
        webView.frame = NSRect(x: 0, y: 0, width: 400, height: 200)
        func shownImages(expecting count: Int) async throws -> Int {
            var shown = -1
            for _ in 0..<100 where shown != count {
                try await Task.sleep(for: .milliseconds(50))
                shown = try await webView.evaluateJavaScript(
                    "document.querySelector('.page') ? document.querySelectorAll('img.md-image').length : -1") as? Int ?? -1
            }
            return shown
        }
        webView.render(markdown: "![a](a.png)", theme: .default, callouts: [:], baseURL: folder)
        #expect(try await shownImages(expecting: 0) == 0)
        #expect(webView.imageSources == ["a.png"])

        let png = try #require(Data(base64Encoded:
            "iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAADUlEQVR42mNk+M9QDwADhgGAWjR9awAAAABJRU5ErkJggg=="))
        try png.write(to: folder.appendingPathComponent("a.png"))
        // Not the notification itself: it would reload the pages of the suites
        // running next to this one.
        webView.reloadAfterOutsideChange()
        #expect(try await shownImages(expecting: 1) == 1)
    }

    @Test("scroll position string parser")
    func parseScrollPosition() {
        let parsed = ReadModeWebView.parseScrollPosition("42,0.5")
        #expect(parsed?.line == 42)
        #expect(parsed?.fraction == 0.5)

        #expect(ReadModeWebView.parseScrollPosition("") == nil)
        #expect(ReadModeWebView.parseScrollPosition("notanumber,0.5") == nil)
        #expect(ReadModeWebView.parseScrollPosition("3,notanumber") == nil)
        #expect(ReadModeWebView.parseScrollPosition("3") == nil)
    }
}
