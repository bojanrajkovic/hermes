import Foundation

extension GitHubClient {
    /// Returns a signed URL for an image on github.com, and `image` unchanged for any other host.
    ///
    /// This also returns `image` in these cases:
    /// - GitHub doesn't sign the URL.
    /// - The request fails.
    /// - `page` isn't a page of a repository on github.com.
    ///
    /// - Parameter page: The URL of the page that shows the image. The URL's path includes the
    ///   repository's owner and name.
    public func loadableURL(for image: URL, on page: URL?) async -> URL {
        guard image.host() == "github.com", let page, page.host() == "github.com", page.pathComponents.count > 2
        else { return image }
        let repository = RepositoryRef(owner: page.pathComponents[1], name: page.pathComponents[2])
        return (try? await signedImageURL(for: image, in: repository)) ?? image
    }

    /// Asks GitHub for a URL that loads an attached image without a github.com session.
    ///
    /// Markdown contains an attachment's permanent URL, which needs a session when the
    /// repository is private. GitHub's Markdown renderer replaces it with a signed URL that
    /// expires after 5 minutes.
    ///
    /// - Parameter repository: The repository whose page shows the image. GitHub signs URLs only
    ///   when the request includes a repository.
    /// - Returns: The signed URL, or nil when GitHub doesn't sign `image`.
    /// - Throws: As `get(_:accept:)`.
    func signedImageURL(for image: URL, in repository: RepositoryRef) async throws -> URL? {
        let html = try await post(
            "/markdown", body: ["text": "![](\(image.absoluteString))", "mode": "gfm", "context": repository.description])
        return String(decoding: html, as: UTF8.self)
            .firstMatch(of: /src="(https:\/\/private-user-images\.githubusercontent\.com\/[^"]+)"/)
            .flatMap { URL(string: String($0.1).replacing("&amp;", with: "&")) }
    }
}
