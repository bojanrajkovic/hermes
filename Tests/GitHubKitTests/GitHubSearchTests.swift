import Foundation
import GitHubKit
import TestSupport
import Testing

@Suite struct GitHubSearchTests {
    private let hermes = RepositoryRef(owner: "monalisa", name: "hermes")

    private func node(_ number: Int, _ type: String, state: String, draft: Bool? = nil, author: String? = "octocat") -> String {
        let draft = draft.map { #""isDraft": \#($0),"# } ?? ""
        let author = author.map { #"{"login": "\#($0)"}"# } ?? "null"
        return """
            {"__typename": "\(type)", "number": \(number), "title": "Title \(number)", "state": "\(state)", \(draft)
             "updatedAt": "2027-01-01T00:00:00Z", "author": \(author),
             "repository": {"name": "hermes", "owner": {"login": "monalisa"}}}
            """
    }

    private func items(_ nodes: [String], count: Int, cursor: String?) -> String {
        """
        {"issueCount": \(count), "pageInfo": {"hasNextPage": \(cursor != nil), "endCursor": "\(cursor ?? "end")"},
         "nodes": [\(nodes.joined(separator: ","))]}
        """
    }

    @Test func aSearchDecodesEachKindOfRow() async throws {
        let stub = StubHTTP()
        let nodes = [
            node(1, "PullRequest", state: "OPEN", draft: false),
            node(2, "PullRequest", state: "OPEN", draft: true),
            node(3, "PullRequest", state: "MERGED", draft: false),
            node(4, "PullRequest", state: "CLOSED", draft: true, author: nil),
            node(5, "Issue", state: "OPEN"),
            node(6, "Issue", state: "CLOSED"),
        ]
        stub.enqueue("""
            {"items": \(items(nodes, count: 57, cursor: "c1")), "repositories": {"nodes": [
              {"name": "hermes", "owner": {"login": "monalisa"}, "isPrivate": false, "description": "Reviews pull requests"},
              {"name": "notes", "owner": {"login": "monalisa"}, "isPrivate": true, "description": null}
            ]}}
            """)

        let results = try await stub.client.search("relay user:monalisa")

        #expect(results.items.hits.map(\.kind) == [
            .pullRequest(.open), .draftPullRequest, .pullRequest(.merged), .pullRequest(.closed), .issue(.open), .issue(.closed),
        ])
        #expect(results.items.hits.first == ItemHit(
            key: ItemKey(repository: hermes, number: 1), kind: .pullRequest(.open), title: "Title 1", author: "octocat",
            updatedAt: Date(timeIntervalSince1970: 1_798_761_600)
        ))
        #expect(results.items.hits[3].author == nil)
        #expect(results.items.totalCount == 57)
        #expect(results.items.nextCursor == "c1")
        #expect(results.repositories == [
            RepositoryHit(ref: hermes, isPrivate: false, description: "Reviews pull requests"),
            RepositoryHit(ref: RepositoryRef(owner: "monalisa", name: "notes"), isPrivate: true, description: nil),
        ])
    }

    @Test func nextCursorIsNilOnTheLastPage() async throws {
        let stub = StubHTTP()
        stub.enqueue(#"{"items": \#(items([node(7, "Issue", state: "OPEN")], count: 21, cursor: nil))}"#)

        let page = try await stub.client.searchItems("relay", after: "c1")

        #expect(page.hits.map(\.key.number) == [7])
        #expect(page.nextCursor == nil)
    }
}
