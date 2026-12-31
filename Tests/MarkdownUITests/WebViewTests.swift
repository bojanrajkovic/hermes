import AppKit
import SwiftUI
import Testing
import WebKit
@testable import MarkdownUI

/// A web view in an offscreen window, driven the same way the SwiftUI views drive it.
@MainActor
struct Page {
    let controller: MarkdownWebController
    let window: NSWindow
    private(set) var openedURLs: Box<[URL]> = Box([])

    final class Box<Value> {
        var value: Value
        init(_ value: Value) { self.value = value }
    }

    init(width: CGFloat = 820, dark: Bool = false, controller: MarkdownWebController = MarkdownWebController()) {
        self.controller = controller
        window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: width, height: 600), styleMask: [.borderless], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.appearance = NSAppearance(named: dark ? .darkAqua : .aqua)
        window.contentView = controller.webView
        controller.openURL = { [openedURLs] in openedURLs.value.append($0) }
    }

    func render(
        _ content: MarkdownPayload.Content, baseURL: URL? = nil, sizing: MarkdownView.Sizing = .fill, takesComments: Bool = true
    ) async throws {
        let deadline = ContinuousClock.now + .seconds(20)
        while !controller.isReady {
            try #require(ContinuousClock.now < deadline, "the page never became ready")
            try await Task.sleep(for: .milliseconds(20))
        }
        controller.update(MarkdownPayload(content: content, baseURL: baseURL, sizing: sizing, takesComments: takesComments))
        await controller.push()
    }

    func evaluate(_ script: String) async throws -> Any? {
        try await controller.webView.callAsyncJavaScript(script, arguments: [:], in: nil, contentWorld: .page)
    }

    /// Writes the whole rendered page to a PNG, on the window background color.
    func snapshot(to url: URL) async throws {
        let height = try #require(try await evaluate("return document.getElementById('content').getBoundingClientRect().height") as? Double)
        window.setContentSize(NSSize(width: window.frame.width, height: max(height, 50)))
        try await Task.sleep(for: .milliseconds(300))

        let image: NSImage = try await withCheckedThrowingContinuation { continuation in
            controller.webView.takeSnapshot(with: nil) { image, error in
                if let image { continuation.resume(returning: image) } else { continuation.resume(throwing: error ?? CocoaError(.fileWriteUnknown)) }
            }
        }
        let dark = window.appearance?.name == .darkAqua
        let flattened = NSImage(size: image.size, flipped: false) { rect in
            (dark ? NSColor(white: 0.12, alpha: 1) : NSColor.white).setFill()
            rect.fill()
            image.draw(in: rect)
            return true
        }
        let bitmap = try #require(flattened.tiffRepresentation.flatMap(NSBitmapImageRep.init(data:)))
        try #require(bitmap.representation(using: .png, properties: [:])).write(to: url)
    }
}

@MainActor
@Suite struct WebViewTests {
    @Test func scriptsInMarkdownNeverRun() async throws {
        let page = Page()
        try await page.render(.document(markdown: """
            <script>window.pwned = 'script'</script>
            <img src="hermes-md://bundle/missing.png" onerror="window.pwned = 'onerror'">
            <svg onload="window.pwned = 'svg'"></svg>
            <iframe srcdoc="<script>parent.pwned = 'iframe'</script>"></iframe>
            <style>#content { display: none }</style>

            [link](javascript:window.pwned='link')
            <a id="raw" href="javascript:window.pwned='raw'">raw</a>

            Still **rendered**.
            """))
        _ = try await page.evaluate("document.querySelectorAll('#content a').forEach(a => a.click())")
        try await Task.sleep(for: .milliseconds(300))

        #expect(try await page.evaluate("return window.pwned ?? null") is NSNull)
        #expect(try await page.evaluate("return document.querySelectorAll('#content script, #content iframe, #content style, #content [onerror], #content [onload]').length") as? Int == 0)
        #expect(try await page.evaluate("return getComputedStyle(document.getElementById('content')).display") as? String == "block")
        #expect(try await page.evaluate("return document.querySelector('#content strong').textContent") as? String == "rendered")
        #expect(page.openedURLs.value.isEmpty)
    }

    /// A pull request's Markdown must not be able to cover the page or fake
    /// a commentable block with line numbers of its choosing.
    @Test func rawHTMLCannotRestyleThePageOrPassForDiffMarkup() async throws {
        let page = Page()
        var comments: [ClosedRange<Int>] = []
        var markers: [Int] = []
        page.controller.onStartComment = { comments.append($0) }
        page.controller.onSelectMarker = { markers.append($0) }

        let new = """
            Real.

            <div id="fake" class="md-block md-added keep" data-start="90" data-end="99" data-md="x" style="position:fixed;inset:0">fake</div>

            <span id="badge" class="md-badge" data-line="77">9</span>

            | a |
            |--:|
            | 1 |
            """
        try await page.render(.diff(old: "Real.", new: new, markers: [:]))

        #expect(try await page.evaluate("return document.getElementById('fake').className") as? String == "keep")
        #expect(try await page.evaluate("return document.getElementById('fake').hasAttribute('style')") as? Bool == false)
        #expect(try await page.evaluate("return document.querySelectorAll('[data-start=\"90\"], [data-line]').length") as? Int == 0)
        #expect(try await page.evaluate("return document.querySelector('#content th').style.textAlign") as? String == "right")
        #expect(try await page.evaluate("return document.querySelectorAll('.md-block[data-start]').length") as? Int == 3)

        _ = try await page.evaluate("""
            document.getElementById('badge').click();
            const fake = document.getElementById('fake');
            fake.dispatchEvent(new MouseEvent('mouseover', {bubbles: true}));
            document.querySelector('.md-add')?.click();
            """)
        try await Task.sleep(for: .milliseconds(200))
        #expect(markers.isEmpty)
        // A raw HTML block is not wrapped, so it has no comment button.
        #expect(comments.isEmpty)
    }

    @Test func mermaidLoadsWithTheFirstDiagram() async throws {
        let page = Page()
        try await page.render(.document(markdown: "No diagram."))
        #expect(try await page.evaluate("return typeof mermaid") as? String == "undefined")

        try await page.render(.document(markdown: "```mermaid\ngraph TD\n  A[Start] --> B[End]\n```\n\n```mermaid\nnot a diagram\n```"))
        #expect(try await page.evaluate("return document.querySelectorAll('#content .mermaid-diagram svg').length") as? Int == 1)
        #expect(try await page.evaluate("return document.querySelector('#content .mermaid-diagram').textContent.includes('Start')") as? Bool == true)
        // A diagram that does not parse shows its source and one line of the error.
        #expect(try await page.evaluate("return document.querySelectorAll('#content .mermaid-error').length") as? Int == 1)
        #expect(try await page.evaluate("return document.querySelector('#content pre').textContent.trim()") as? String == "not a diagram")
        #expect(try await page.evaluate("return document.querySelectorAll('body > :not(article, script)').length") as? Int == 0)
    }

    @Test func keepsTheScrollPositionWhenTheMarkdownChanges() async throws {
        let page = Page()
        let paragraphs = (1...200).map { "Paragraph \($0)." }
        try await page.render(.document(markdown: paragraphs.joined(separator: "\n\n")))
        _ = try await page.evaluate("window.scrollTo(0, 1500)")
        #expect(try await page.evaluate("return window.scrollY") as? Double == 1500)

        try await page.render(.document(markdown: (paragraphs + ["One more."]).joined(separator: "\n\n")))
        #expect(try await page.evaluate("return window.scrollY") as? Double == 1500)
    }

    @Test func linksOpenExternallyAndResolveAgainstTheBaseURL() async throws {
        let page = Page()
        let base = URL(string: "https://github.com/owner/repo/blob/main/docs/")!
        try await page.render(.document(markdown: "[guide](guide.md) [abs](https://example.com/x) ![shot](img/a.png) [top](#top)"), baseURL: base)
        _ = try await page.evaluate("document.querySelectorAll('#content a').forEach(a => a.click())")
        try await Task.sleep(for: .milliseconds(200))

        #expect(page.openedURLs.value.map(\.absoluteString) == ["https://github.com/owner/repo/blob/main/docs/guide.md", "https://example.com/x"])
        #expect(try await page.evaluate("return document.querySelector('#content img').src") as? String == "https://github.com/owner/repo/blob/main/docs/img/a.png")
        #expect(page.controller.webView.url == BundleSchemeHandler.shellURL)
    }

    /// A view sized to its content cannot scroll itself, so the enclosing scroll view moves.
    @Test func inPageLinkScrollsTheEnclosingScrollView() async throws {
        let page = Page()
        let scrollView = NSScrollView(frame: NSRect(x: 0, y: 0, width: 820, height: 600))
        page.window.contentView = scrollView
        page.controller.webView.frame = NSRect(x: 0, y: 0, width: 820, height: 3000)
        scrollView.documentView = page.controller.webView

        let filler = Array(repeating: "Paragraph.", count: 40).joined(separator: "\n\n")
        try await page.render(.document(markdown: "[go](#deep-heading)\n\n\(filler)\n\n## Deep heading\n\n\(filler)"), sizing: .fitContent)
        let top = try #require(try await page.evaluate("return document.getElementById('deep-heading').getBoundingClientRect().top") as? Double)
        _ = try await page.evaluate("document.querySelector('#content a').click()")
        try await Task.sleep(for: .milliseconds(200))

        #expect(top > 600)
        #expect(abs(scrollView.contentView.bounds.minY - top) < 1)
    }

    @Test func clickingAnImageOpensTheLightboxUnlessTheImageIsLinked() async throws {
        let page = Page()
        var opened: [URL] = []
        page.controller.openImage = { opened.append($0) }
        try await page.render(.document(markdown: "![a](https://example.com/a.png) [![b](https://example.com/b.png)](https://example.com/x)"))
        _ = try await page.evaluate("document.querySelectorAll('#content img').forEach(i => i.click())")
        try await Task.sleep(for: .milliseconds(200))

        #expect(opened.map(\.absoluteString) == ["https://example.com/a.png"])
        #expect(page.openedURLs.value.map(\.absoluteString) == ["https://example.com/x"])
    }

    @Test func lightboxShowsALocalImageAndAnAttachedImage() async throws {
        let directory = FileManager.default.temporaryDirectory.appending(path: "hermes-md-\(UUID().uuidString)", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let pixel = "iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAADUlEQVR42mNkYPhfDwAChwGA60e6kgAAAABJRU5ErkJggg=="
        try #require(Data(base64Encoded: pixel)).write(to: directory.appending(path: "a.png"))

        let handler = BundleSchemeHandler()
        handler.localRoot = directory
        handler.signImageURL = { _ in directory.appending(path: "a.png") }
        for path in ["local/a.png", "github.com/user-attachments/assets/1a-2b"] {
            let lightbox = ImageLightbox(url: URL(string: "hermes-md://bundle/\(path)")!, schemeHandler: handler)
            let deadline = ContinuousClock.now + .seconds(10)
            var width = 0
            while width == 0, ContinuousClock.now < deadline {
                try await Task.sleep(for: .milliseconds(50))
                width = try await lightbox.webView.callAsyncJavaScript(
                    "return document.querySelector('img')?.naturalWidth ?? 0", arguments: [:], in: nil, contentWorld: .page) as? Int ?? 0
            }
            #expect(width == 1, "\(path)")
        }
    }

    @Test func relativeImagesLoadFromALocalBaseDirectory() async throws {
        let directory = FileManager.default.temporaryDirectory.appending(path: "hermes-md-\(UUID().uuidString)", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: directory.appending(path: "docs"), withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let pixel = "iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAADUlEQVR42mNkYPhfDwAChwGA60e6kgAAAABJRU5ErkJggg=="
        try #require(Data(base64Encoded: pixel)).write(to: directory.appending(path: "docs/a shot.png"))

        let page = Page()
        try await page.render(.document(markdown: "![in](docs/a%20shot.png) ![out](../outside.png)"), baseURL: directory)
        let widths = try await page.evaluate("""
            const images = [...document.querySelectorAll('#content img')];
            await Promise.all(images.map(image => image.complete || new Promise(done => { image.onload = image.onerror = done; })));
            return images.map(image => image.naturalWidth);
            """)
        #expect(widths as? [Int] == [1, 0])
    }

    @Test func onlyAnImageAttachedOnGitHubLoadsThroughTheSchemeHandler() async throws {
        let page = Page()
        page.controller.schemeHandler.signImageURL = { _ in URL(fileURLWithPath: "/missing.png") }
        let attached = [
            "https://github.com/user-attachments/assets/1a-2b", "https://github.com/octo/demo/assets/12/3c-4d?size=1",
        ]
        let others = [
            "https://github.com/octo/demo/raw/main/assets/a.png", "https://example.com/user-attachments/assets/1a-2b",
            "https://user-images.githubusercontent.com/1/2.png",
        ]
        try await page.render(
            .document(markdown: (attached + others).map { "![](\($0))" }.joined(separator: " ")),
            baseURL: URL(string: "https://github.com/octo/demo/pull/1"))

        let sources = try await page.evaluate("return [...document.querySelectorAll('#content img')].map(image => image.src)")
        #expect(sources as? [String] == [
            "hermes-md://bundle/github.com/user-attachments/assets/1a-2b",
            "hermes-md://bundle/github.com/octo/demo/assets/12/3c-4d?size=1",
        ] + others)
    }

    @Test func anAttachedImageLoadsFromItsSignedURLAndOpensOnClick() async throws {
        let file = FileManager.default.temporaryDirectory.appending(path: "hermes-md-\(UUID().uuidString).png")
        defer { try? FileManager.default.removeItem(at: file) }
        let pixel = "iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAADUlEQVR42mNkYPhfDwAChwGA60e6kgAAAABJRU5ErkJggg=="
        try #require(Data(base64Encoded: pixel)).write(to: file)

        let page = Page()
        var signed: [String] = []
        var opened: [URL] = []
        page.controller.schemeHandler.signImageURL = { signed.append($0.absoluteString); return file }
        page.controller.openImage = { opened.append($0) }
        try await page.render(
            .document(markdown: "![](https://github.com/user-attachments/assets/1a-2b)"),
            baseURL: URL(string: "https://github.com/octo/demo/pull/1"))
        let width = try await page.evaluate("""
            const image = document.querySelector('#content img');
            await (image.complete || new Promise(done => { image.onload = image.onerror = done; }));
            image.click();
            return image.naturalWidth;
            """)
        try await Task.sleep(for: .milliseconds(200))

        #expect(width as? Int == 1)
        #expect(signed == ["https://github.com/user-attachments/assets/1a-2b"])
        #expect(opened.compactMap(BundleSchemeHandler.attachment(at:)).map(\.absoluteString) == signed)
    }

    /// If the handler responds to a stopped request, WebKit raises an exception that ends the process.
    @Test func handlerDoesNotRespondToAStoppedImageRequest() async throws {
        let page = Page()
        var isWaiting = false
        var answer: CheckedContinuation<URL, Never>?
        page.controller.schemeHandler.signImageURL = { _ in
            isWaiting = true
            return await withCheckedContinuation { answer = $0 }
        }
        try await page.render(
            .document(markdown: "![](https://github.com/user-attachments/assets/1a-2b)"),
            baseURL: URL(string: "https://github.com/octo/demo/pull/1"))
        let deadline = ContinuousClock.now + .seconds(10)
        while !isWaiting, ContinuousClock.now < deadline { try await Task.sleep(for: .milliseconds(20)) }
        try #require(isWaiting)

        _ = try await page.evaluate("window.stop()")
        try await Task.sleep(for: .milliseconds(200))
        answer?.resume(returning: BundleSchemeHandler.root.appending(path: "index.html"))
        try await Task.sleep(for: .milliseconds(200))
        #expect(try await page.evaluate("return document.querySelector('#content img').naturalWidth") as? Int == 0)
    }

    @Test func updatesInPlaceWithoutReloading() async throws {
        let page = Page()
        try await page.render(.document(markdown: "one"))
        _ = try await page.evaluate("window.survivor = true")
        try await page.render(.document(markdown: "two"))

        #expect(try await page.evaluate("return window.survivor === true") as? Bool == true)
        #expect(try await page.evaluate("return document.getElementById('content').textContent.trim()") as? String == "two")
    }

    @Test func diffButtonsReportLinesAndMarkers() async throws {
        let page = Page()
        var comments: [ClosedRange<Int>] = []
        var markers: [Int] = []
        page.controller.onStartComment = { comments.append($0) }
        page.controller.onSelectMarker = { markers.append($0) }

        try await page.render(.diff(old: "Keep.\n\nOld text here.", new: "Keep.\n\nNew para\nspans two lines.\n\n- item", markers: [3: 1, 4: 2]))
        let badges = try await page.evaluate("return Array.from(document.querySelectorAll('.md-badge'), badge => badge.textContent).join()")
        #expect(badges as? String == "1,2")
        // The badges are inside their block and don't overlap.
        let isStacked = try await page.evaluate("""
            const [first, second] = Array.from(document.querySelectorAll('.md-badge'), badge => badge.getBoundingClientRect());
            const block = document.querySelector('.md-added').getBoundingClientRect();
            return first.bottom <= second.top && second.bottom <= block.bottom;
            """)
        #expect(isStacked as? Bool == true)

        _ = try await page.evaluate("""
            document.querySelectorAll('.md-badge').forEach(badge => badge.click());
            const block = document.querySelector('.md-added');
            block.dispatchEvent(new MouseEvent('mouseover', {bubbles: true}));
            block.querySelector('.md-add').click();
            """)
        try await Task.sleep(for: .milliseconds(200))

        #expect(markers == [3, 4])
        #expect(comments == [3...4])
    }

    @Test func aDiffWithCommentsOffHidesTheAddButton() async throws {
        let page = Page()
        try await page.render(.diff(old: "Keep.", new: "Keep.\n\nNew para.", markers: [:]), takesComments: false)

        let hasButton = try await page.evaluate("""
            const block = document.querySelector('.md-added');
            block.dispatchEvent(new MouseEvent('mouseover', {bubbles: true}));
            return block.querySelector('.md-add') !== null;
            """)
        #expect(hasButton as? Bool == false)
    }

    @Test func reportsContentHeightWhenItGrowsAndShrinks() async throws {
        let page = Page()
        var heights: [CGFloat] = []
        page.controller.onHeight = { heights.append($0) }

        try await page.render(.document(markdown: "one\n\ntwo\n\nthree"), sizing: .fitContent)
        try await Task.sleep(for: .milliseconds(300))
        let tall = try #require(heights.last)
        #expect(tall > 40 && tall < 200)

        try await page.render(.document(markdown: "one"), sizing: .fitContent)
        try await Task.sleep(for: .milliseconds(300))
        #expect(try #require(heights.last) < tall)
    }

    @Test func theHeightDoesNotShrinkWhileAnImageLoads() async throws {
        let page = Page()
        var heights: [CGFloat] = []
        page.controller.onHeight = { heights.append($0) }
        let (gate, open) = AsyncStream.makeStream(of: Void.self)
        page.controller.schemeHandler.signImageURL = { _ in
            for await _ in gate {}
            return URL(filePath: "/missing.png")
        }

        try await page.render(
            .document(markdown: "![](https://github.com/user-attachments/assets/1a-2b)"),
            baseURL: URL(string: "https://github.com/octo/demo/pull/1"), sizing: .fitContent)
        try await Task.sleep(for: .milliseconds(300))
        #expect(heights.last == page.controller.webView.bounds.height)

        // After the image fails to load, the view can shrink to the content's height.
        open.finish()
        try await Task.sleep(for: .milliseconds(500))
        #expect(try #require(heights.last) < 100)
    }

    @Test func returningAWebViewToThePoolResetsIt() async throws {
        let pool = MarkdownWebViewPool()
        let page = Page(width: 300, controller: pool.take())
        let markdown = String(repeating: "a [link](https://example.com)\n\n", count: 60)
        var firstHeights: [CGFloat] = [], secondHeights: [CGFloat] = []
        page.controller.onHeight = { firstHeights.append($0) }
        try await page.render(.document(markdown: markdown), sizing: .fitContent)
        try await Task.sleep(for: .milliseconds(300))
        let height = try #require(firstHeights.last)
        _ = try await page.evaluate("window.scrollTo(0, 200)")
        #expect(try await page.evaluate("return window.scrollY") as? Int == 200)

        page.controller.dismantle()
        #expect(pool.take() === page.controller)
        firstHeights = []
        #expect(try await page.evaluate("return document.getElementById('content').textContent") as? String == "")
        #expect(try await page.evaluate("return window.scrollY") as? Int == 0)

        // The next view has the same Markdown, and its page still renders and reports its height.
        page.controller.onHeight = { secondHeights.append($0) }
        try await page.render(.document(markdown: markdown), sizing: .fitContent)
        try await Task.sleep(for: .milliseconds(300))
        #expect(secondHeights.last == height)
        #expect(firstHeights.isEmpty)
        // The first view's action no longer runs.
        _ = try await page.evaluate("document.querySelector('#content a').click()")
        try await Task.sleep(for: .milliseconds(100))
        #expect(page.openedURLs.value.isEmpty)
    }

    @Test func warmingAPoolLoadsOnePageForEachCommentUpToTheLimit() async throws {
        let pool = MarkdownWebViewPool()
        let inUse = pool.take()
        await pool.warm(for: 3)
        #expect(pool.created == 3)
        let first = pool.take()
        #expect(first !== inUse)
        // The page loads although the web view isn't in a window.
        let deadline = ContinuousClock.now + .seconds(20)
        while !first.isReady, ContinuousClock.now < deadline { try await Task.sleep(for: .milliseconds(20)) }
        #expect(first.isReady)

        await pool.warm(for: 2)
        #expect(pool.created == 3)
        await pool.warm(for: 100)
        #expect(pool.created == MarkdownWebViewPool.warmLimit)
    }

    @Test func aMeasuredHeightReplacesTheEstimateOnlyAtTheMeasuredWidth() {
        let heights = MarkdownHeights()
        let markdown = String(repeating: "word ", count: 100)
        let (narrow, wide) = (heights.height(of: markdown, width: 200), heights.height(of: markdown, width: 400))
        #expect(narrow > wide)
        heights[markdown, width: 200] = 999
        #expect(heights.height(of: markdown, width: 200) == 999)
        #expect(heights.height(of: markdown, width: 400) == wide)
    }

    /// The view must settle on its content height instead of resizing forever.
    @Test func fitContentViewSettlesOnItsContentHeight() async throws {
        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 500, height: 400), styleMask: [.borderless], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        let host = NSHostingView(rootView: ScrollView {
            MarkdownView(markdown: "# Title\n\nA paragraph.\n\n- a\n- b", sizing: .fitContent)
        })
        window.contentView = host

        func webViewHeight() -> CGFloat? {
            var stack: [NSView] = [host]
            while let view = stack.popLast() {
                if view is WKWebView { return view.frame.height }
                stack.append(contentsOf: view.subviews)
            }
            return nil
        }

        var samples: [CGFloat] = []
        for _ in 0..<40 {
            host.layoutSubtreeIfNeeded()
            try await Task.sleep(for: .milliseconds(50))
            if let height = webViewHeight() { samples.append(height) }
        }
        let settled = try #require(samples.last)
        #expect(settled > 60 && settled < 300)
        #expect(samples.suffix(10).allSatisfy { $0 == settled })
    }

    /// Writes PNGs for visual checks. Runs only when `MARKDOWNUI_SNAPSHOT_DIR`
    /// is set. Every `*.md` file in that directory is rendered in light and
    /// dark; `NAME.old.md` next to `NAME.md` also produces a rich diff.
    @Test(.enabled(if: ProcessInfo.processInfo.environment["MARKDOWNUI_SNAPSHOT_DIR"] != nil))
    func writeSnapshots() async throws {
        let directory = URL(fileURLWithPath: ProcessInfo.processInfo.environment["MARKDOWNUI_SNAPSHOT_DIR"]!)
        let files = try FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil)
            .filter { $0.pathExtension == "md" && !$0.lastPathComponent.hasSuffix(".old.md") }

        for file in files {
            let name = file.deletingPathExtension().lastPathComponent
            let markdown = try String(contentsOf: file, encoding: .utf8)
            let old = try? String(contentsOf: directory.appendingPathComponent("\(name).old.md"), encoding: .utf8)

            for dark in [false, true] {
                let suffix = dark ? "dark" : "light"
                let page = Page(dark: dark)
                try await page.render(.document(markdown: markdown))
                try await page.snapshot(to: directory.appendingPathComponent("\(name)-\(suffix).png"))
                if let old {
                    try await page.render(.diff(old: old, new: markdown, markers: [1: 3]))
                    _ = try await page.evaluate("document.querySelector('li.md-added, .md-added')?.dispatchEvent(new MouseEvent('mouseover', {bubbles: true}))")
                    try await page.snapshot(to: directory.appendingPathComponent("\(name)-diff-\(suffix).png"))
                }
            }
        }
    }
}
