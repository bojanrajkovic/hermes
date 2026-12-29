#if os(iOS)
import SafariServices
import SwiftUI

extension EnvironmentValues {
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
