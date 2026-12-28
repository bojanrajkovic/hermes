import GitHubKit
import UIKit

/// The "Open in Hermes" action in the share sheet. It reads the shared link, opens the link in
/// Hermes, and ends the share. It shows an alert only when the link doesn't open.
final class ShareViewController: UIViewController {
    override func viewDidAppear(_ animated: Bool) {
        super.viewDidAppear(animated)
        let providers = (extensionContext?.inputItems as? [NSExtensionItem] ?? []).flatMap { $0.attachments ?? [] }
        guard let provider = providers.first(where: { $0.canLoadObject(ofClass: URL.self) }) else { return refuse(Self.wrongLink) }
        _ = provider.loadObject(ofClass: URL.self) { url, _ in
            Task { @MainActor in self.open(url) }
        }
    }

    private func open(_ shared: URL?) {
        guard let shared, let link = DeepLink.appURL(forGitHub: shared) else { return refuse(Self.wrongLink) }
        guard openInHermes(link) else { return refuse("This version of iOS doesn't let the share sheet open Hermes.") }
        extensionContext?.completeRequest(returningItems: nil)
    }

    /// Starts Hermes by opening a `hermes://` link.
    ///
    /// iOS has no supported way for a share extension to open its app:
    /// `NSExtensionContext.open` returns false in a share extension. `openInHermes` walks
    /// up the responder chain to the `UIApplication` that hosts the extension and calls
    /// `open(_:)` on it.
    ///
    /// - Returns: False when the responder chain has no `UIApplication`.
    private func openInHermes(_ link: URL) -> Bool {
        var responder: UIResponder? = self
        while let current = responder {
            if let application = current as? UIApplication {
                application.open(link)
                return true
            }
            responder = current.next
        }
        return false
    }

    private static let wrongLink = "Hermes opens links to pull requests, issues, stacks, and repositories on github.com."

    /// Shows an alert with `message`, and cancels the share when the user taps OK.
    private func refuse(_ message: String) {
        let alert = UIAlertController(title: "Hermes Can't Open This Link", message: message, preferredStyle: .alert)
        alert.addAction(UIAlertAction(title: "OK", style: .default) { _ in
            self.extensionContext?.cancelRequest(withError: CocoaError(.userCancelled))
        })
        present(alert, animated: true)
    }
}
