import GitHubKit
import UIKit

/// The "Open in Hermes" action in the share sheet. It reads the shared link, opens the link in
/// Hermes, and ends the share. It shows an alert only when the link doesn't open.
final class ShareViewController: UIViewController {
    /// Collapses the sheet that iOS presents the extension in, so it doesn't cover the screen with
    /// a blank card while Hermes opens.
    override func viewDidLoad() {
        super.viewDidLoad()
        sheetPresentationController?.detents = [.custom { _ in 0 }]
    }

    /// Reads the shared link and opens it in Hermes. `openInHermes` needs the view to be in a window
    /// to reach the `UIApplication`, and this is the earliest callback in which it is.
    override func viewIsAppearing(_ animated: Bool) {
        super.viewIsAppearing(animated)
        let providers = (extensionContext?.inputItems as? [NSExtensionItem] ?? []).flatMap { $0.attachments ?? [] }
        guard let provider = providers.first(where: { $0.canLoadObject(ofClass: URL.self) }) else { return refuse(Self.wrongLink) }
        _ = provider.loadObject(ofClass: URL.self) { url, _ in
            Task { @MainActor in await self.open(url) }
        }
    }

    private func open(_ shared: URL?) async {
        guard let shared, let link = DeepLink.appURL(forGitHub: shared) else { return refuse(Self.wrongLink) }
        guard await openInHermes(link) else { return refuse("This version of iOS doesn't let the share sheet open Hermes.") }
        extensionContext?.completeRequest(returningItems: nil)
    }

    /// Starts Hermes by opening a `hermes://` link.
    ///
    /// Calls `NSExtensionContext.open` first. Apple's documentation lists only Today widgets and
    /// iMessage apps as supporting that call on iOS. When the call returns false, `openInHermes`
    /// walks up the responder chain to the `UIApplication` that hosts the extension and calls
    /// `open(_:)` on it.
    ///
    /// - Returns: False when `NSExtensionContext.open` returns false and the responder chain has
    ///   no `UIApplication`.
    private func openInHermes(_ link: URL) async -> Bool {
        if await extensionContext?.open(link) == true { return true }
        var responder: UIResponder? = self
        while let current = responder {
            if let application = current as? UIApplication {
                application.open(link, options: [:], completionHandler: nil)
                return true
            }
            responder = current.next
        }
        return false
    }

    private static let wrongLink = "Hermes opens links to pull requests, issues, stacks, and repositories on github.com."

    /// Shows an alert with `message`, and cancels the share when the user taps OK.
    private func refuse(_ message: String) {
        sheetPresentationController?.detents = [.large()]
        let alert = UIAlertController(title: "Hermes Can't Open This Link", message: message, preferredStyle: .alert)
        alert.addAction(UIAlertAction(title: "OK", style: .default) { _ in
            self.extensionContext?.cancelRequest(withError: CocoaError(.userCancelled))
        })
        present(alert, animated: true)
    }
}
