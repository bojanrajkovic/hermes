import Foundation
import TestSupport
import Testing
@testable import GitHubKit

@Suite struct TimelineTests {
    private func date(_ offset: TimeInterval) -> Date { Date(timeIntervalSince1970: offset) }

    private func comment(_ id: String, at offset: TimeInterval) -> GitHubKit.Comment {
        GitHubKit.Comment(id: id, databaseID: 1, author: user("alice"), body: "A comment", createdAt: date(offset))
    }

    private func thread(_ id: String, comments: [GitHubKit.Comment]) -> ReviewThread {
        ReviewThread(
            id: id, path: "a.swift", line: 3, startLine: nil, diffSide: .right, startDiffSide: nil, isResolved: false,
            isOutdated: false, comments: comments
        )
    }

    @Test func mergesCommentsAndReviewsByDateAndDropsEmptyOnes() {
        let detail = PullRequestDetail(
            id: "PR", body: "",
            comments: [comment("c1", at: 10)],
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

    @Test func aReviewThreadSortsByItsFirstComment() {
        let detail = PullRequestDetail(
            id: "PR", body: "",
            comments: [comment("c1", at: 10), comment("c2", at: 40)],
            reviews: [Review(id: "r1", author: user("bob"), state: .changesRequested, body: "", submittedAt: date(30))],
            requestedReviewers: [], commits: [],
            reviewThreads: [
                thread("t2", comments: [comment("t2a", at: 35), comment("t2b", at: 50)]),
                thread("t1", comments: [comment("t1a", at: 25), comment("t1b", at: 60)]),
            ]
        )
        #expect(activity(of: detail).map(\.id) == ["c1", "t1", "r1", "t2", "c2"])
    }
}
