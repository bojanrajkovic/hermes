import AppKit
import GitHubKit
import SwiftUI

/// Where Hermes sends an incoming link. A link router such as Switchbar can send Hermes any
/// web link. Hermes opens pull requests, issues, and stacks itself and sends other web links
/// to the browser.
enum LinkRoute: Equatable {
    case relay(RelayLink)
    case place(DeepLink)
    case browser
    case refused(String)

    /// If a link that Hermes sent to the browser comes back within this many seconds, it's a router loop.
    static let loopWindow: TimeInterval = 5

    /// - Parameter handoff: The last link Hermes sent to the browser, and when.
    init(url: URL, handoff: (url: URL, date: Date)?, now: Date) {
        if let link = RelayLink(url: url) {
            self = .relay(link)
            return
        }
        let isWeb = WebBrowser.opens(url)
        // When the default browser is a link router, a link that Hermes sends to the browser can come straight back.
        if isWeb, let handoff, handoff.url == url, now.timeIntervalSince(handoff.date) < Self.loopWindow {
            self = .refused("Your link router sent \(url.absoluteString) back to Hermes. Pick a browser under \"Open web pages in\" in Settings.")
            return
        }
        switch DeepLink(url: url) {
        case nil:
            self = isWeb ? .browser : .refused("Hermes can't open \(url.absoluteString).")
        case .repository where isWeb:
            // A github.com path with two parts can be a page such as /settings/tokens as well as a repository.
            self = .browser
        case let link?:
            self = .place(link)
        }
    }
}

/// Opens web pages in the browser picked in Settings, or in the system's default browser.
@MainActor
enum WebBrowser {
    private static let probe = URL(string: "https://github.com")!

    nonisolated static func opens(_ url: URL) -> Bool {
        ["http", "https"].contains(url.scheme?.lowercased())
    }

    /// Opens `url` in the app with `bundleID`, or in the default browser when `bundleID` is nil
    /// or that app isn't installed. Always passes an app to `NSWorkspace`, because otherwise a
    /// local `.html` file, such as the relay's setup page, can open in a text editor.
    static func open(_ url: URL, in bundleID: String?) {
        let app = bundleID.flatMap { NSWorkspace.shared.urlForApplication(withBundleIdentifier: $0) }
            ?? NSWorkspace.shared.urlForApplication(toOpen: probe)
        if let app {
            NSWorkspace.shared.open([url], withApplicationAt: app, configuration: NSWorkspace.OpenConfiguration())
        } else {
            NSWorkspace.shared.open(url)
        }
    }

    struct App: Identifiable {
        let id: String
        let name: String
    }

    /// Lists the apps that can open web links, leaving out Hermes and second copies of a browser.
    static func apps() -> [App] {
        var seen: Set<String> = [Bundle.main.bundleIdentifier ?? ""]
        return NSWorkspace.shared.urlsForApplications(toOpen: probe).compactMap { app in
            guard let id = Bundle(url: app)?.bundleIdentifier, seen.insert(id).inserted else { return nil }
            return App(id: id, name: FileManager.default.displayName(atPath: app.path))
        }
    }
}

extension AppStore {
    /// Sends web pages to `openInBrowser(_:)` and every other link to the system.
    var openURLAction: OpenURLAction {
        OpenURLAction { [self] url in
            guard WebBrowser.opens(url) else { return .systemAction }
            openInBrowser(url)
            return .handled
        }
    }
}
