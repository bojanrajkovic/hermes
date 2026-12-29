#if os(iOS)
import SafariServices
import SwiftUI

/// The action that `ImageSheet` calls to get the URL to load for a tapped image.
public struct SignImageURLAction {
    private let sign: @MainActor (_ image: URL, _ page: URL?) async -> URL

    /// - Parameter sign: Takes the image's URL and the URL of the github.com page that shows the image.
    public init(_ sign: @escaping @MainActor (_ image: URL, _ page: URL?) async -> URL) {
        self.sign = sign
    }

    @MainActor func callAsFunction(_ image: URL, on page: URL?) async -> URL { await sign(image, page) }
}

extension EnvironmentValues {
    /// Signs an image's URL before the image opens. The default returns the URL unchanged.
    @Entry public var signImageURL = SignImageURLAction { image, _ in image }

    /// Opens a tapped image. `ImageSheet` sets this action.
    @Entry var openImage: OpenURLAction?
}

/// Opens a tapped image in a sheet with the system's in-app browser, where the user can pinch to zoom.
struct ImageSheet: ViewModifier {
    private struct OpenedImage: Identifiable {
        let id: URL
        let signedURL: URL
    }

    /// The URL of the github.com page that shows the image.
    let page: URL?
    @State private var opened: OpenedImage?
    @Environment(\.signImageURL) private var signImageURL

    func body(content: Content) -> some View {
        content
            .environment(\.openImage, OpenURLAction { url in
                Task { opened = OpenedImage(id: url, signedURL: await signImageURL(url, on: page)) }
                return .handled
            })
            .sheet(item: $opened) { SafariView(url: $0.signedURL).ignoresSafeArea() }
    }
}

private struct SafariView: UIViewControllerRepresentable {
    let url: URL

    func makeUIViewController(context: Context) -> SFSafariViewController { SFSafariViewController(url: url) }
    func updateUIViewController(_ controller: SFSafariViewController, context: Context) {}
}
#endif
