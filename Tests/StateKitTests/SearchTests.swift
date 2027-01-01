import Foundation
import GitHubKit
import TestSupport
import Testing
@testable import StateKit

@Suite struct SearchQueryTests {
    @Test(arguments: [
        ("", SearchQuery.empty),
        ("   ", .empty),
        ("#123", .reference(repository: nil, number: 123)),
        ("airway#95", .reference(repository: "airway", number: 95)),
        ("air #95", .reference(repository: "air", number: 95)),
        ("bojan/airway#95", .reference(repository: "bojan/airway", number: 95)),
        ("example.com#7", .reference(repository: "example.com", number: 7)),
        ("airway", .text("airway")),
        ("fix #95 later", .text("fix #95 later")),
        ("airway#", .text("airway#")),
        ("#12a", .text("#12a")),
        // GitHub's names are ASCII, so other letters make the input plain text.
        ("café#7", .text("café#7")),
        (" https://github.com/octo/app/pull/12#discussion_r4 ", .link(.pullRequest(RepositoryRef(owner: "octo", name: "app"), number: 12, target: .reviewComment(4)))),
        ("hermes://octo/app/issues/5", .link(.issue(RepositoryRef(owner: "octo", name: "app"), number: 5, comment: nil))),
        ("https://example.com/octo/app", .text("https://example.com/octo/app")),
    ])
    func parses(input: String, expected: SearchQuery) {
        #expect(SearchQuery(input) == expected)
    }
}

@Suite struct FuzzyScoreTests {
    @Test func rejectsWhenLettersAreMissingOrOutOfOrder() {
        #expect(fuzzyScore("xyz", in: "airway") == nil)
        #expect(fuzzyScore("yawria", in: "airway") == nil)
    }

    @Test func ignoresCase() {
        #expect(fuzzyScore("AIR", in: "airway") == fuzzyScore("air", in: "Airway"))
    }

    @Test func prefersWordStartsAndRuns() throws {
        let prefix = try #require(fuzzyScore("air", in: "airway"))
        let inside = try #require(fuzzyScore("air", in: "repair-scripts"))
        let scattered = try #require(fuzzyScore("air", in: "catnip-forks"))
        #expect(prefix > inside)
        #expect(inside > scattered)
    }

    @Test func findsTheBestStartNotTheFirst() throws {
        // The first "a" is inside "repair"; the word start in "air" is the better match.
        let late = try #require(fuzzyScore("air", in: "data-air"))
        let early = try #require(fuzzyScore("air", in: "data-xir"))
        #expect(late > early)
    }

    @Test func everyWordMustMatch() {
        #expect(fuzzyScore("query spec", in: "feat(contract): define the query spec") != nil)
        #expect(fuzzyScore("query zebra", in: "feat(contract): define the query spec") == nil)
    }

    @Test func shorterCandidateWinsATie() throws {
        let short = try #require(fuzzyScore("air", in: "air"))
        let long = try #require(fuzzyScore("air", in: "airway"))
        #expect(short > long)
    }
}

@Suite struct SearchResultsTests {
    private let queryForm = pullRequest(95, title: "Give a query one canonical form")
    private let notes = pullRequest(7, in: repairScripts, title: "Airway notes")
    private let expiry = issue(40, title: "Query links expire")

    private func results(_ input: String) -> [SearchResult] {
        searchResults(
            for: SearchQuery(input), pullRequests: [queryForm, notes], issues: [(airway, expiry)],
            repositories: [repairScripts, airway]
        )
    }

    @Test func textFindsPullRequestsAndIssuesByTitle() {
        // Both titles have the word, and the shorter title wins.
        #expect(results("query") == [.issue(expiry, in: airway), .pullRequest(queryForm)])
        #expect(results("zebra").isEmpty)
    }

    @Test func theBestTitleMatchComesFirst() {
        // "Airway notes" starts with the text. The other title only has the letters in order.
        #expect(results("air") == [.pullRequest(notes), .pullRequest(queryForm)])
    }

    @Test func aReferenceFindsALoadedPullRequestOrIssue() {
        #expect(results("airway#95") == [.pullRequest(queryForm)])
        #expect(results("airway#40") == [.issue(expiry, in: airway)])
    }

    @Test func aReferenceMatchesRepositoryNamesByFuzzyScore() {
        // "air" matches both repositories, and "airway" is the better match.
        #expect(results("air#95") == [.pullRequest(queryForm), .unloaded(ItemKey(repository: repairScripts, number: 95))])
    }

    @Test func aReferenceToANumberThatIsNotLoadedReturnsAnUnloadedRow() {
        #expect(results("airway#999") == [.unloaded(ItemKey(repository: airway, number: 999))])
    }

    @Test func aReferenceWithAnOwnerUsesThatRepositoryEvenWhenItIsNotLoaded() {
        #expect(results("apple/swift#1") == [.unloaded(ItemKey(repository: RepositoryRef(owner: "apple", name: "swift"), number: 1))])
    }

    @Test func aReferenceWhoseNameMatchesNoRepositoryReturnsNoRows() {
        #expect(results("zebra#1").isEmpty)
    }

    @Test func aBareNumberFindsEveryLoadedItemWithThatNumber() {
        #expect(results("#7") == [.pullRequest(notes)])
        #expect(results("#40") == [.issue(expiry, in: airway)])
        #expect(results("#999").isEmpty)
    }

    @Test func anEmptyQueryAndALinkFindNothing() {
        #expect(results("").isEmpty)
        #expect(results("https://github.com/bojan/airway/pull/95").isEmpty)
    }
}

@MainActor
@Suite struct IgnoringSearchTests {
    @Test func aSearchLeavesOutIgnoredRepositories() {
        let store = GitHubStore(client: GitHubClient(token: { "" }))
        store.fill(
            account: "bojan", pullRequests: [pullRequest(95, title: "Notes"), pullRequest(7, in: repairScripts, title: "Notes")],
            repositories: [repository(airway), repository(repairScripts)], mentions: []
        )
        let ignoredKey = ItemKey(repository: airway, number: 95)
        func keys(_ input: String) -> [ItemKey] { store.search(SearchQuery(input), in: "bojan", ignoring: [airway]).map(\.key) }

        #expect(keys("notes") == [ItemKey(repository: repairScripts, number: 7)])
        #expect(keys("airway#95").isEmpty)
        #expect(keys("bojan/airway#95") == [ignoredKey])
    }
}

@Suite struct GitHubSearchTextTests {
    @Test(arguments: ["relay socket", "is:merged relay", "-repo:octocat/hermes relay", #""set repo: first""#, "myrepo:x", "relay"])
    func addsTheAccountWhenNoQualifierNamesRepositories(text: String) {
        #expect(gitHubSearchText(for: text, in: "monalisa") == "\(text) user:monalisa")
    }

    @Test(arguments: ["repo:octocat/hermes relay", "relay org:acme", "user:octocat", "owner:octocat relay", "Repo:octocat/hermes", "(repo:a/b OR repo:a/c)"])
    func returnsTheTextUnchangedWhenAQualifierNamesRepositories(text: String) {
        #expect(gitHubSearchText(for: text, in: "monalisa") == text)
    }
}

@Suite struct UnlistedResultsTests {
    private func hit(_ repository: RepositoryRef, _ number: Int) -> ItemHit {
        ItemHit(key: ItemKey(repository: repository, number: number), kind: .issue(.closed), title: "Notes", author: nil, updatedAt: .now)
    }

    private func unlisted(
        _ hits: [ItemHit], for text: String = "notes", listed: [SearchResult] = [], ignoring ignored: Set<RepositoryRef> = []
    ) -> GitHubSearchResults {
        let repositories = [airway, repairScripts].map { RepositoryHit(ref: $0, isPrivate: false, description: nil) }
        let found = GitHubSearchResults(items: ItemHits(hits: hits, totalCount: 9, nextCursor: "c1"), repositories: repositories)
        return unlistedResults(of: found, for: text, listed: listed, ignoring: ignored)
    }

    @Test func leavesOutListedItemsAndDuplicates() {
        let results = unlisted(
            [hit(airway, 95), hit(airway, 7), hit(repairScripts, 95), hit(airway, 7)],
            listed: [.pullRequest(pullRequest(95, title: "Notes"))]
        )
        #expect(results.items.hits.map(\.key) == [ItemKey(repository: airway, number: 7), ItemKey(repository: repairScripts, number: 95)])
        #expect(results.items.nextCursor == "c1")
    }

    @Test func leavesOutIgnoredRepositoriesUnlessTheTextHasARepoQualifier() {
        let hits = [hit(airway, 7), hit(repairScripts, 8)]
        let ignoring = unlisted(hits, ignoring: [airway])
        #expect(ignoring.items.hits.map(\.key.repository) == [repairScripts])
        #expect(ignoring.repositories.map(\.ref) == [repairScripts])

        let named = unlisted(hits, for: "repo:\(airway) notes", ignoring: [airway])
        #expect(named.items.hits == hits)
        #expect(named.repositories.count == 2)
        #expect(unlisted(hits, for: "org:bojan notes", ignoring: [airway]).items.hits.count == 1)
    }
}
