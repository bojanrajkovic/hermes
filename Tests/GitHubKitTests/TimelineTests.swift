import Foundation
import TestSupport
import Testing
@testable import GitHubKit

@Suite struct TimelineTests {
    private func date(_ offset: TimeInterval) -> Date { Date(timeIntervalSince1970: offset) }

    private func comment(_ id: String, at offset: TimeInterval) -> GitHubKit.Comment {
        GitHubKit.Comment(id: id, databaseID: 1, author: user("alice"), body: "A comment", createdAt: date(offset), reactions: [])
    }

    private func review(_ id: String, by login: String = "bob", _ state: Review.State, _ body: String = "", at offset: TimeInterval?) -> Review {
        Review(id: id, author: user(login), state: state, body: body, submittedAt: offset.map(date), reactions: [])
    }

    private func thread(_ id: String, comments: [GitHubKit.Comment]) -> ReviewThread {
        ReviewThread(
            id: id, path: "a.swift", line: 3, startLine: nil, diffSide: .right, startDiffSide: nil, isResolved: false,
            isOutdated: false, comments: comments
        )
    }

    @Test func mergesCommentsAndReviewsByDateAndDropsEmptyOnes() {
        let detail = PullRequestDetail(
            id: "PR", body: "", reactions: [],
            comments: [comment("c1", at: 10)],
            reviews: [
                review("r1", .approved, at: 30),
                review("r2", .commented, at: 5),
                review("r3", .commented, "A summary", at: 20),
                review("r4", by: "bojan", .pending, "Draft", at: nil),
            ],
            requestedReviewers: [], commits: [], reviewThreads: []
        )
        #expect(timeline(of: detail).map(\.id) == ["c1", "r3", "r1"])
    }

    @Test func aReviewThreadSortsByItsFirstComment() {
        let detail = PullRequestDetail(
            id: "PR", body: "", reactions: [],
            comments: [comment("c1", at: 10), comment("c2", at: 40)],
            reviews: [review("r1", .changesRequested, at: 30)],
            requestedReviewers: [], commits: [],
            reviewThreads: [
                thread("t2", comments: [comment("t2a", at: 35), comment("t2b", at: 50)]),
                thread("t1", comments: [comment("t1a", at: 25), comment("t1b", at: 60)]),
            ]
        )
        #expect(activity(of: detail).map(\.id) == ["c1", "t1", "r1", "t2", "c2"])
    }
}
