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
