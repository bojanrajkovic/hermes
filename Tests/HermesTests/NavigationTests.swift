import Foundation
import GitHubKit
import HermesUI
import StateKit
import TestSupport
import Testing
@testable import Hermes

@Suite struct TimelineTests {
    @Test func mergesCommentsAndReviewsByDateAndDropsEmptyOnes() {
        func date(_ offset: TimeInterval) -> Date { Date(timeIntervalSince1970: offset) }
        let detail = PullRequestDetail(
            id: "PR", body: "",
            comments: [Comment(id: "c1", databaseID: 1, author: user("alice"), body: "First", createdAt: date(10))],
            reviews: [
                Review(id: "r1", author: user("bob"), state: .approved, body: "", submittedAt: date(30)),
                Review(id: "r2", author: user("bob"), state: .commented, body: "", submittedAt: date(5)),
                Review(id: "r3", author: user("bob"), state: .commented, body: "A summary", submittedAt: date(20)),
                Review(id: "r4", author: user("bojan"), state: .pending, body: "Draft", submittedAt: nil),
            ],
            requestedReviewers: [], commits: [], reviewThreads: []
        )
        #expect(timeline(of: detail).map(\.id) == ["c1", "r3", "r1"])
    }
}

@Suite struct SharedViewLogicTests {
    @Test(arguments: [
        (30.0, "now"), (5 * 60, "5m"), (3 * 3600, "3h"), (2 * 86400, "2d"), (20 * 86400, "2w"),
        (100 * 86400, "3mo"), (800 * 86400, "2y"),
    ] as [(Double, String)])
    func compactAges(seconds: Double, expected: String) {
        let now = Date(timeIntervalSince1970: 1_000_000_000)
        #expect(compactAge(of: now.addingTimeInterval(-seconds), now: now) == expected)
    }

    @Test func parsesHexColors() {
        #expect(RGB(hex: "ff0000") == RGB(red: 1, green: 0, blue: 0))
        #expect(RGB(hex: "#00FF00") == RGB(red: 0, green: 1, blue: 0))
        #expect(RGB(hex: "fff") == nil)
        #expect(RGB(hex: "zzzzzz") == nil)
    }

    @Test func labelTextReadsOnBothBackgrounds() throws {
        let navy = try #require(RGB(hex: "0e2a5c"))
        let yellow = try #require(RGB(hex: "fbca04"))

        #expect(navy.legible(onDark: true).luminance > 0.7)
        #expect(navy.legible(onDark: false) == navy)
        #expect(yellow.legible(onDark: false).luminance < 0.4)
        #expect(yellow.legible(onDark: true) == yellow)
    }
}

@Suite struct MergeSetTests {
    private func stacked(_ number: Int, position: Int, stack: String = "S1") -> PullRequest {
        pullRequest(number, stack: StackEntry(stackID: stack, stackNumber: 9, size: 3, baseRefName: "main", position: position))
    }

    @Test func aStackedPullRequestMergesWithTheOnesBelowIt() {
        let all = [stacked(12, position: 3), stacked(10, position: 1), stacked(11, position: 2), stacked(20, position: 1, stack: "S2"), pullRequest(30)]
        #expect(all[2].mergeSet(among: all).map(\.number) == [10, 11])
        #expect(all[0].mergeSet(among: all).map(\.number) == [10, 11, 12])
        #expect(all[1].mergeSet(among: all).map(\.number) == [10])
    }

    @Test func aPullRequestOutsideAStackMergesAlone() {
        let single = pullRequest(30)
        #expect(single.mergeSet(among: [single, stacked(10, position: 1)]).map(\.number) == [30])
    }
}
