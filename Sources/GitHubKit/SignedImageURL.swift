import Foundation

extension GitHubClient {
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
    public func signedImageURL(for image: URL, in repository: RepositoryRef) async throws -> URL? {
        let html = try await post(
            "/markdown", body: ["text": "![](\(image.absoluteString))", "mode": "gfm", "context": repository.description])
        return String(decoding: html, as: UTF8.self)
            .firstMatch(of: /src="(https:\/\/private-user-images\.githubusercontent\.com\/[^"]+)"/)
            .flatMap { URL(string: String($0.1).replacing("&amp;", with: "&")) }
    }
}
