import Foundation
import Testing
@testable import GitHubKit

struct FileContentsTests {
    private let repository = RepositoryRef(owner: "octocat", name: "widgets")

    /// Returns the URL that the client requests for `path`, built as `get(_:accept:)` builds it.
    private func url(of path: String, commit: String = "abc123") throws -> URL {
        let request = GitHubClient.contentsPath(repository: repository, path: path, commit: commit)
        return try #require(URL(string: request, relativeTo: GitHubClient.api)).absoluteURL
    }

    @Test func theRequestURLIncludesTheFilePathAndTheCommit() throws {
        let url = try url(of: "Sources/App/main.swift")
        #expect(url.absoluteString == "https://api.github.com/repos/octocat/widgets/contents/Sources/App/main.swift?ref=abc123")
    }

    @Test(arguments: ["docs/release notes.md", "issues/#12.md", "what?.txt", "100%/done.md", "docs/日本語.md", "a+b/c&d.swift"])
    func reservedCharactersInAFilePathStayInTheURLPath(path: String) throws {
        let url = try url(of: path)
        #expect(url.path(percentEncoded: false) == "/repos/octocat/widgets/contents/\(path)")
        #expect(url.query() == "ref=abc123")
        #expect(url.fragment() == nil)
    }
}
