import SwiftUI

/// The action that returns the URL to load for an image on github.com. An image
/// attached in a private repository needs a signed URL, which works without a github.com session.
public struct SignImageURLAction {
    private let sign: @MainActor (_ image: URL, _ page: URL?) async -> URL

    /// - Parameter sign: Takes the image's URL and the URL of the github.com page that shows the image.
    public init(_ sign: @escaping @MainActor (_ image: URL, _ page: URL?) async -> URL) {
        self.sign = sign
    }

    @MainActor func callAsFunction(_ image: URL, on page: URL?) async -> URL { await sign(image, page) }
}

extension EnvironmentValues {
    /// Signs an image's URL just before the image loads. The default returns the URL unchanged.
    @Entry public var signImageURL = SignImageURLAction { image, _ in image }
}
