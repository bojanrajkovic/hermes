#if os(macOS)
import AppKit
#else
import UIKit
#endif
import OSLog
import SwiftUI
import WebKit

private let log = Logger(subsystem: "Hermes", category: "MarkdownUI")

/// What the page renders. Mirrors the `payload` object documented in `renderer.js`.
struct MarkdownPayload: Equatable {
    enum Content: Equatable {
        case document(markdown: String)
        case diff(old: String, new: String, markers: [Int: Int])
    }

    var content: Content
    var baseURL: URL?
    var sizing: MarkdownView.Sizing
    /// Whether a diff's blocks show the "+" button that starts a comment.
    var takesComments = true

    var json: [String: Any] {
        var json: [String: Any] = [
            "baseURL": baseURL?.absoluteString ?? NSNull(),
            "fit": sizing == .fitContent,
            "comments": takesComments,
        ]
        switch content {
        case .document(let markdown):
            json["mode"] = "document"
            json["markdown"] = markdown
        case .diff(let old, let new, let markers):
            json["mode"] = "diff"
            json["old"] = old
            json["new"] = new
            json["markers"] = Dictionary(uniqueKeysWithValues: markers.map { (String($0.key), $0.value) })
        }
        return json
    }
}

/// A message the page posts to Swift.
enum PageMessage: Equatable {
    case ready
    /// The content's height, with the page width and the payload number that it was measured at.
    /// `isLoadingImages` is true while any image is loading, because an image's height can be 0 until it loads.
    case height(CGFloat, width: CGFloat, render: Int, isLoadingImages: Bool)
    case link(URL)
    case comment(ClosedRange<Int>)
    case marker(line: Int)
    case scroll(top: CGFloat)
    case image(URL)

    /// Parses a script message body. Returns `nil` for anything malformed,
    /// including a link whose scheme is not http, https, or mailto: the page
    /// shows untrusted Markdown, so it must not be able to open `file:` or
    /// app-specific URLs.
    init?(body: Any) {
        guard let body = body as? [String: Any], let type = body["type"] as? String else { return nil }
        switch type {
        case "ready":
            self = .ready
        case "height":
            guard let value = body["value"] as? Double, value >= 0, let width = body["width"] as? Double, let render = body["render"] as? Int,
                  let isLoadingImages = body["isLoadingImages"] as? Bool
            else { return nil }
            self = .height(value, width: width, render: render, isLoadingImages: isLoadingImages)
        case "link":
            guard let string = body["url"] as? String, let url = URL(string: string),
                  let scheme = url.scheme?.lowercased(), ["http", "https", "mailto"].contains(scheme)
            else { return nil }
            self = .link(url)
        case "comment":
            guard let start = body["start"] as? Int, let end = body["end"] as? Int, start >= 1, end >= start else { return nil }
            self = .comment(start...end)
        case "marker":
            guard let line = body["line"] as? Int, line >= 1 else { return nil }
            self = .marker(line: line)
        case "scroll":
            guard let top = body["top"] as? Double, top >= 0 else { return nil }
            self = .scroll(top: top)
        case "image":
            // Accepts http(s) images and the images that the scheme handler serves.
            guard let string = body["url"] as? String, let url = URL(string: string), let scheme = url.scheme?.lowercased(),
                  ["http", "https"].contains(scheme)
                    || (scheme == BundleSchemeHandler.scheme && url.path.hasPrefix("/local/"))
                    || BundleSchemeHandler.attachment(at: url) != nil
            else { return nil }
            self = .image(url)
        default:
            return nil
        }
    }
}

/// Serves these files to the page:
/// - the bundled page and libraries, under `hermes-md://bundle/`
/// - the images of a local base directory, under `hermes-md://bundle/local/`
/// - images attached on github.com, under `hermes-md://bundle/github.com/`
///
/// A custom scheme gives the page a real origin, which the page's content
/// security policy needs for `'self'`. The page cannot load `file:` URLs, so
/// local images come through this handler too.
final class BundleSchemeHandler: NSObject, WKURLSchemeHandler {
    nonisolated static let scheme = "hermes-md"
    static let shellURL = URL(string: "\(scheme)://bundle/index.html")!

    nonisolated static let root = Bundle.module.url(forResource: "Page", withExtension: nil)!.standardizedFileURL

    private static let localPrefix = "/local/"
    nonisolated private static let attachmentPrefix = "\(scheme)://bundle/github.com/"
    private static let mimeTypes = ["html": "text/html", "js": "text/javascript", "css": "text/css"]
    private static let imageTypes = [
        "png": "image/png", "jpg": "image/jpeg", "jpeg": "image/jpeg", "gif": "image/gif", "svg": "image/svg+xml",
        "webp": "image/webp", "avif": "image/avif", "bmp": "image/bmp", "ico": "image/x-icon",
    ]

    /// The directory whose images are served under `local/`. With `nil`, none are.
    var localRoot: URL?

    /// Returns the URL to load for an image on github.com. The handler calls this each
    /// time the page loads the image, because a signed URL expires.
    var signImageURL: @MainActor (URL) async -> URL = { $0 }

    private var downloads: [ObjectIdentifier: Task<Void, Never>] = [:]

    /// Returns the github.com URL of the attached image that the page loads from `url`, or `nil`
    /// when `url` isn't an attached image's URL.
    nonisolated static func attachment(at url: URL) -> URL? {
        guard url.absoluteString.hasPrefix(attachmentPrefix) else { return nil }
        return URL(string: "https://github.com/" + url.absoluteString.dropFirst(attachmentPrefix.count))
    }

    /// The file a URL maps to, and its MIME type. Returns `nil` for a path
    /// that leaves its root directory and for a local file that is not an
    /// image: the page shows untrusted Markdown, which must not reach other files.
    func resource(for url: URL) -> (file: URL, mimeType: String)? {
        var root = Self.root, types = Self.mimeTypes, path = url.path
        if path.hasPrefix(Self.localPrefix) {
            guard let localRoot else { return nil }
            root = localRoot.standardizedFileURL
            types = Self.imageTypes
            path = String(path.dropFirst(Self.localPrefix.count))
        }
        let file = root.appendingPathComponent(path).standardizedFileURL

        guard file.path.hasPrefix(root.path + "/"), let mimeType = types[file.pathExtension.lowercased()] else { return nil }
        return (file, mimeType)
    }

    func webView(_ webView: WKWebView, start task: any WKURLSchemeTask) {
        if let url = task.request.url, let image = Self.attachment(at: url) {
            download(image, for: task, at: url)
            return
        }
        guard let url = task.request.url, let (file, mimeType) = resource(for: url), let data = try? Data(contentsOf: file) else {
            task.didFailWithError(URLError(.fileDoesNotExist))
            return
        }

        let encoding = mimeType.hasPrefix("text/") ? "utf-8" : nil
        task.didReceive(URLResponse(url: url, mimeType: mimeType, expectedContentLength: data.count, textEncodingName: encoding))
        task.didReceive(data)
        task.didFinish()
    }

    func webView(_ webView: WKWebView, stop task: any WKURLSchemeTask) {
        downloads.removeValue(forKey: ObjectIdentifier(task))?.cancel()
    }

    private func download(_ image: URL, for task: any WKURLSchemeTask, at url: URL) {
        let id = ObjectIdentifier(task)
        downloads[id] = Task {
            let result: Result<(Data, URLResponse), any Error>
            do {
                result = .success(try await URLSession.shared.data(from: await signImageURL(image)))
            } catch {
                result = .failure(error)
            }

            // WebKit raises an exception when the handler responds to a stopped task.
            guard downloads.removeValue(forKey: id) != nil else { return }
            switch result {
            case .success((let data, let response)):
                task.didReceive(URLResponse(
                    url: url, mimeType: response.mimeType, expectedContentLength: data.count, textEncodingName: nil))
                task.didReceive(data)
                task.didFinish()
            case .failure(let error):
                log.error("An attached image didn't load: \(error.localizedDescription, privacy: .public)")
                task.didFailWithError(error)
            }
        }
    }
}

#if os(macOS)
/// A web view that can hand scroll events to the enclosing native scroll view.
final class MarkdownWKWebView: WKWebView {
    var forwardsScroll = false

    // WebKit's menu entries that open or download a URL go nowhere in the bundled shell,
    // so `willOpenMenu` removes them. A click on an image opens the lightbox instead.
    private static let unsupportedMenuItems: Set<String> = [
        "WKMenuItemIdentifierOpenLink", "WKMenuItemIdentifierOpenImageInNewWindow", "WKMenuItemIdentifierOpenLinkInNewWindow",
        "WKMenuItemIdentifierOpenFrameInNewWindow", "WKMenuItemIdentifierDownloadImage",
        "WKMenuItemIdentifierDownloadLinkedFile",
    ]

    override func willOpenMenu(_ menu: NSMenu, with event: NSEvent) {
        super.willOpenMenu(menu, with: event)
        menu.items.removeAll { Self.unsupportedMenuItems.contains($0.identifier?.rawValue ?? "") }
    }

    // A mostly horizontal scroll stays in the page, so a wide code block or
    // table scrolls sideways when the view is sized to its content.
    override func scrollWheel(with event: NSEvent) {
        if forwardsScroll, abs(event.scrollingDeltaY) >= abs(event.scrollingDeltaX) {
            nextResponder?.scrollWheel(with: event)
        } else {
            super.scrollWheel(with: event)
        }
    }
}
#else
/// A web view that can leave vertical scrolling to the enclosing native scroll view.
final class MarkdownWKWebView: WKWebView {
    /// True turns off the web view's own scrolling, for a page that is as tall as its content.
    /// A wide code block or table still scrolls sideways, because the page puts each one in
    /// its own scroll area.
    var forwardsScroll = false {
        didSet { scrollView.isScrollEnabled = !forwardsScroll }
    }
}
#endif

/// Owns the web view, pushes payloads into the page, and routes its messages.
@MainActor
final class MarkdownWebController: NSObject, WKNavigationDelegate, WKScriptMessageHandler {
    let webView: MarkdownWKWebView
    private(set) var isReady = false
    private var payload: MarkdownPayload?
    /// The current payload number. The page returns it in each height message.
    private var renders = 0
    let schemeHandler = BundleSchemeHandler()

    var onHeight: @MainActor (CGFloat) -> Void = { _ in }
    var onStartComment: @MainActor (ClosedRange<Int>) -> Void = { _ in }
    var onSelectMarker: @MainActor (Int) -> Void = { _ in }
    #if os(macOS)
    var openURL: @MainActor (URL) -> Void = { NSWorkspace.shared.open($0) }
    private var lightbox: ImageLightbox?
    lazy var openImage: @MainActor (URL) -> Void = { [unowned self] url in
        lightbox?.close()
        lightbox = ImageLightbox(url: url, schemeHandler: schemeHandler)
        lightbox?.show()
    }
    #else
    var openURL: @MainActor (URL) -> Void = { UIApplication.shared.open($0) }
    var openImage: @MainActor (URL) -> Void = { _ in }
    #endif

    override init() {
        let configuration = WKWebViewConfiguration()
        configuration.setURLSchemeHandler(schemeHandler, forURLScheme: BundleSchemeHandler.scheme)
        webView = MarkdownWKWebView(frame: .zero, configuration: configuration)
        super.init()

        // The page is transparent, so nothing flashes before the first render
        // and the host's background shows through.
        #if os(macOS)
        webView.setValue(false, forKey: "drawsBackground")
        #else
        webView.isOpaque = false
        // `decidePolicyFor` cancels the navigation that a preview's Open Link action starts.
        webView.allowsLinkPreview = false
        webView.backgroundColor = .clear
        webView.scrollView.backgroundColor = .clear
        #endif
        webView.underPageBackgroundColor = .clear
        webView.navigationDelegate = self
        configuration.userContentController.add(self, name: "hermes")
        webView.load(URLRequest(url: BundleSchemeHandler.shellURL))
    }

    /// The pool that the web view returns to. `nil` if the web view isn't from a pool.
    fileprivate weak var pool: MarkdownWebViewPool?

    /// Returns the web view to its pool, or tears it down when it isn't from a pool. `MarkdownWebView` calls
    /// this when SwiftUI removes the view.
    func dismantle() {
        if let pool { pool.add(self) } else { tearDown() }
    }

    /// Empties the page, scrolls it to the top, and removes the last view's actions. The next view sets its
    /// own actions and Markdown.
    fileprivate func reset() {
        // `update` ignores a payload that equals the current one, and the next view can have the same Markdown.
        payload = nil
        onHeight = { _ in }
        onStartComment = { _ in }
        onSelectMarker = { _ in }
        openURL = { _ in }
        openImage = { _ in }
        schemeHandler.signImageURL = { $0 }
        if isReady { webView.evaluateJavaScript("Hermes.reset()") }
    }

    /// Breaks the retain cycle through the script message handler.
    fileprivate func tearDown() {
        webView.configuration.userContentController.removeAllScriptMessageHandlers()
    }

    /// Renders `payload` in place. Does nothing when it equals the last one.
    func update(_ payload: MarkdownPayload) {
        guard payload != self.payload else { return }
        self.payload = payload
        renders += 1
        webView.forwardsScroll = payload.sizing == .fitContent
        schemeHandler.localRoot = payload.baseURL.flatMap { url in
            url.isFileURL ? (url.hasDirectoryPath ? url : url.deletingLastPathComponent()) : nil
        }
        Task { await push() }
    }

    /// Sends the current payload to the page and waits for it to finish drawing, diagrams included.
    func push() async {
        guard isReady, var payload = payload?.json else { return }
        payload["render"] = renders
        do {
            _ = try await webView.callAsyncJavaScript(
                "return Hermes.render(payload)", arguments: ["payload": payload], in: nil, contentWorld: .page)
        } catch {
            log.error("Markdown render failed: \(error.localizedDescription, privacy: .public)")
        }
    }

    func userContentController(_ userContentController: WKUserContentController, didReceive message: WKScriptMessage) {
        guard let message = PageMessage(body: message.body) else { return }
        switch message {
        case .ready:
            // Also fires after a reload, so the page gets its content back.
            isReady = true
            Task { await push() }
        case .height(let height, let width, let render, let isLoadingImages):
            // A web view from the pool can still report a height for the last view's Markdown or for its old
            // width. Ignore that height. The page reports again after it renders the new Markdown at the new width.
            guard pool == nil || (render == renders && width > 0 && abs(width - webView.bounds.width) < 1) else { return }
            // Don't shrink the view while images load. Otherwise a row above the screen shrinks and grows again
            // each time it renders, and the rows on the screen move.
            onHeight(isLoadingImages ? max(height, webView.bounds.height) : height)
        case .link(let url):
            openURL(url)
        case .comment(let lines):
            onStartComment(lines)
        case .marker(let line):
            onSelectMarker(line)
        #if os(macOS)
        case .image(let url):
            openImage(url)
        case .scroll(let top):
            // As tall as the enclosing scroll view shows, so the target lands at the top.
            let height = webView.enclosingScrollView?.contentView.bounds.height ?? 1
            webView.scrollToVisible(NSRect(x: 0, y: top, width: 1, height: height))
        #else
        case .image(let url):
            // shortcut: a local image doesn't open, because the in-app browser accepts only http and https URLs.
            // Add a viewer when the iOS app shows Markdown with local images.
            let image = BundleSchemeHandler.attachment(at: url) ?? url
            if image.scheme != BundleSchemeHandler.scheme { openImage(image) }
        case .scroll:
            // shortcut: on iOS, a tap on a link to a place in the same comment, such as a footnote,
            // doesn't scroll to that place.
            break
        #endif
        }
    }

    /// Only the bundled page loads. Links reach Swift as messages instead.
    func webView(_ webView: WKWebView, decidePolicyFor navigationAction: WKNavigationAction) async -> WKNavigationActionPolicy {
        navigationAction.request.url == BundleSchemeHandler.shellURL ? .allow : .cancel
    }

    func webViewWebContentProcessDidTerminate(_ webView: WKWebView) {
        isReady = false
        webView.reload()
    }
}

#if os(macOS)
typealias PlatformViewRepresentable = NSViewRepresentable
#else
typealias PlatformViewRepresentable = UIViewRepresentable
#endif

/// Stores web views so that `MarkdownView`s can reuse them while the user scrolls. A new web view starts a
/// process and loads the page, and that drops frames in a scroll. A web view from the pool only has to render
/// the new Markdown.
@MainActor
public final class MarkdownWebViewPool {
    /// The web views that aren't in use, in order of how long they've been idle, longest first.
    private var idle: [MarkdownWebController] = []
    /// How many web views the pool has created, including the ones in use.
    private(set) var created = 0
    /// `warm(for:)` stops when the pool has created this many web views. About this many comments fit on two screens.
    static let warmLimit = 8

    public init() {}

    /// Creates web views and loads their pages before a view needs them. It stops when the pool has created a web
    /// view for each comment, or has created `warmLimit` web views. Creating several web views at once drops
    /// frames, so this method waits about one frame after it creates each one.
    /// - Parameter commentCount: The number of comments in the scroll view.
    public func warm(for commentCount: Int) async {
        while created < min(commentCount, Self.warmLimit), !Task.isCancelled {
            idle.append(create())
            try? await Task.sleep(for: .milliseconds(16))
        }
    }

    /// Returns the web view that has been idle longest, because its page is the most likely to have loaded.
    func take() -> MarkdownWebController {
        idle.isEmpty ? create() : idle.removeFirst()
    }

    private func create() -> MarkdownWebController {
        created += 1
        let controller = MarkdownWebController()
        controller.pool = self
        return controller
    }

    fileprivate func add(_ controller: MarkdownWebController) {
        controller.reset()
        idle.append(controller)
    }

    isolated deinit { idle.forEach { $0.tearDown() } }
}

extension EnvironmentValues {
    /// The pool that a `MarkdownView` takes its web view from and returns it to. If `nil`, each view creates its
    /// own web view.
    @Entry public var markdownWebViewPool: MarkdownWebViewPool?
}

/// Hosts the web view in SwiftUI.
struct MarkdownWebView: PlatformViewRepresentable {
    var payload: MarkdownPayload
    var pool: MarkdownWebViewPool?
    var onHeight: @MainActor (CGFloat) -> Void = { _ in }
    var onStartComment: @MainActor (ClosedRange<Int>) -> Void = { _ in }
    var onSelectMarker: @MainActor (Int) -> Void = { _ in }

    func makeCoordinator() -> MarkdownWebController {
        pool?.take() ?? MarkdownWebController()
    }

    #if os(macOS)
    func makeNSView(context: Context) -> MarkdownWKWebView { context.coordinator.webView }
    func updateNSView(_ webView: MarkdownWKWebView, context: Context) { update(context) }
    static func dismantleNSView(_ webView: MarkdownWKWebView, coordinator: MarkdownWebController) { coordinator.dismantle() }
    #else
    func makeUIView(context: Context) -> MarkdownWKWebView { context.coordinator.webView }
    func updateUIView(_ webView: MarkdownWKWebView, context: Context) { update(context) }
    static func dismantleUIView(_ webView: MarkdownWKWebView, coordinator: MarkdownWebController) { coordinator.dismantle() }
    #endif

    private func update(_ context: Context) {
        let controller = context.coordinator
        controller.onHeight = onHeight
        controller.onStartComment = onStartComment
        controller.onSelectMarker = onSelectMarker
        let openURL = context.environment.openURL
        controller.openURL = { openURL($0) }
        let signImageURL = context.environment.signImageURL, page = payload.baseURL
        controller.schemeHandler.signImageURL = { await signImageURL($0, on: page) }
        #if os(iOS)
        let openImage = context.environment.openImage
        controller.openImage = { openImage?($0) }
        #endif
        controller.update(payload)
    }
}

/// Wraps the web view with the frame its sizing mode needs.
struct SizedMarkdownWebView: View {
    var payload: MarkdownPayload
    /// The height until the first render. It is at least one point, so the page lays out at the real width
    /// and can report its height.
    var initialHeight: CGFloat = 1
    var onHeight: @MainActor (CGFloat) -> Void = { _ in }
    var onStartComment: @MainActor (ClosedRange<Int>) -> Void = { _ in }
    var onSelectMarker: @MainActor (Int) -> Void = { _ in }

    /// The content's height. Nil until the first render.
    @State private var contentHeight: CGFloat?
    @Environment(\.markdownWebViewPool) private var pool

    var body: some View {
        #if os(iOS)
        page.modifier(ImageSheet(page: payload.baseURL))
        #else
        page
        #endif
    }

    @ViewBuilder private var page: some View {
        switch payload.sizing {
        case .fill:
            MarkdownWebView(payload: payload, onStartComment: onStartComment, onSelectMarker: onSelectMarker)
        case .fitContent:
            MarkdownWebView(
                payload: payload, pool: pool,
                onHeight: { height in
                    let height = max(height, 1)
                    guard abs(height - (contentHeight ?? 0)) > 0.5 else { return }
                    contentHeight = height
                    onHeight(height)
                },
                onStartComment: onStartComment,
                onSelectMarker: onSelectMarker
            )
            // Hide a web view from the pool until it has rendered this view's Markdown.
            .opacity(pool != nil && contentHeight == nil ? 0 : 1)
            .frame(height: contentHeight ?? max(initialHeight, 1))
        }
    }
}

#if os(macOS)
/// A window that shows one image, scaled to fit. A click toggles actual size, and Escape closes it.
@MainActor
final class ImageLightbox: NSObject {
    private final class Window: NSWindow {
        override func cancelOperation(_ sender: Any?) { close() }
    }

    private let window: Window
    let webView: WKWebView

    init(url: URL, schemeHandler: BundleSchemeHandler) {
        let configuration = WKWebViewConfiguration()
        configuration.setURLSchemeHandler(schemeHandler, forURLScheme: BundleSchemeHandler.scheme)
        webView = WKWebView(frame: .zero, configuration: configuration)

        let screen = NSScreen.main?.visibleFrame.size ?? NSSize(width: 1200, height: 800)
        window = Window(
            contentRect: NSRect(x: 0, y: 0, width: screen.width * 0.7, height: screen.height * 0.7),
            styleMask: [.titled, .closable, .resizable], backing: .buffered, defer: false)
        window.title = url.lastPathComponent
        window.contentView = webView
        window.isReleasedWhenClosed = false
        window.center()
        super.init()

        let source = url.absoluteString.replacingOccurrences(of: "&", with: "&amp;").replacingOccurrences(of: "\"", with: "&quot;")
        webView.loadHTMLString(
            """
            <meta name="color-scheme" content="dark">
            <style>
              body { margin: 0; background: #1e1e1e; height: 100vh; display: flex; overflow: auto; }
              img { margin: auto; max-width: 100vw; max-height: 100vh; object-fit: contain; cursor: zoom-in; }
              img.actual { max-width: none; max-height: none; cursor: zoom-out; }
            </style>
            <img src="\(source)" onclick="this.classList.toggle('actual')">
            """, baseURL: BundleSchemeHandler.shellURL)
    }

    func show() {
        window.makeKeyAndOrderFront(nil)
    }

    func close() {
        window.close()
    }
}
#endif
