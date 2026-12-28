import Foundation

extension GitHubClient {
    /// Loads one file of a repository as it is at a commit. The iOS app reads a file this way
    /// until it has the commit's archive.
    ///
    /// - Parameters:
    ///   - path: The file's path, relative to the repository's root.
    ///   - commit: The commit's full object ID.
    /// - Returns: The file's bytes as UTF-8 text. Invalid bytes become U+FFFD.
    /// - Throws: `GitHubError.http` with status 404 when the commit doesn't have the file, or
    ///   the user can't read the repository.
    public func fileText(repository: RepositoryRef, path: String, commit: String) async throws -> String {
        // With the raw media type, GitHub returns the file's bytes. With the default, it returns JSON, and only for a file under 1 MB.
        let data = try await get(
            Self.contentsPath(repository: repository, path: path, commit: commit), accept: "application/vnd.github.raw+json"
        )
        return String(decoding: data, as: UTF8.self)
    }

    /// Returns the path and query of the request for a file's contents at a commit. It
    /// percent-encodes the file's path, because a file name can contain a space, `#`, `?`, or `%`.
    static func contentsPath(repository: RepositoryRef, path: String, commit: String) -> String {
        let encoded = path.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) ?? path
        return "/repos/\(repository.owner)/\(repository.name)/contents/\(encoded)?ref=\(commit)"
    }
}
