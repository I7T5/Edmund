import Testing
import WebKit
@testable import EdmundCore

@Suite("ReadModeWebView — navigation delegate")
@MainActor
struct ReadModeWebViewTests {
    init() { ThemeScratch.activate() }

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

    // The text and fonts are unchanged, so the page used to be left as it was.
    @Test("choosing another theme recolors the page on screen")
    func themeChangeRebuildsThePage() async throws {
        let webView = ReadModeWebView()
        webView.appearance = NSAppearance(named: .aqua)
        webView.frame = NSRect(x: 0, y: 0, width: 400, height: 200)
        /// Renders under `name` until the page has `background`. The store is
        /// shared, so the name holds only for the call that reads it: a scroll
        /// position to restore makes a second render read it at once too. More
        /// than once, as another suite's `.renderEngineChanged` rebuilds the
        /// page under the store's own theme.
        func page(under name: String, turns background: String) async throws -> Bool {
            for _ in 0..<5 {
                var loaded = false
                webView.onLoadFinished = { loaded = true }
                let saved = ThemeStore.shared.activeGeneralLight
                ThemeStore.shared.activeGeneralLight = name
                webView.setPendingScrollRestore(line: 1, fraction: 0)
                webView.render(markdown: "# Title", theme: .default, callouts: [:])
                ThemeStore.shared.activeGeneralLight = saved
                for _ in 0..<200 where !loaded { try await Task.sleep(for: .milliseconds(50)) }
                let color = try await webView.evaluateJavaScript(
                    "getComputedStyle(document.body).backgroundColor") as? String
                if color == background { return true }
            }
            return false
        }
        #expect(try await page(under: "solarized-light", turns: "rgb(253, 246, 227)"))
        #expect(try await page(under: "classic-light", turns: "rgb(255, 255, 255)"))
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
