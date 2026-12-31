import Foundation
import GitHubKit
import TestSupport
import Testing
@testable import StateKit

/// A reaction shows at once in the loaded detail, and then the detail shows what GitHub answered.
@MainActor
struct ReactionTests {
    private let stub = StubHTTP()
    private let store: GitHubStore
    private let key = ItemKey(repository: airway, number: 1)
    private let before = [ReactionGroup(kind: .thumbsUp, count: 1, viewerHasReacted: false)]
    private let refusal = #"null, "errors":[{"message":"Reactions are locked."}]"#

    init() {
        store = GitHubStore(client: stub.client)
    }

    /// GitHub's answer when `count` users reacted with a thumbs up.
    private func answer(count: Int, viewerHasReacted: Bool) -> String {
        #"{"result":{"reactionGroups":[{"content":"THUMBS_UP","viewerHasReacted":\#(viewerHasReacted),"reactors":{"totalCount":\#(count)}}]}}"#
    }

    private func thumbsUp(_ count: Int, viewerHasReacted: Bool) -> [ReactionGroup] {
        [ReactionGroup(kind: .thumbsUp, count: count, viewerHasReacted: viewerHasReacted)]
    }

    private func comment(_ id: String) -> GitHubKit.Comment {
        GitHubKit.Comment(id: id, databaseID: 1, author: nil, body: "", createdAt: .now, reactions: before)
    }

    private func loadPullRequest() {
        store.details[key] = PullRequestDetail(
            id: "PR_1", body: "", reactions: before, comments: [comment("IC_1")],
            reviews: [Review(id: "PRR_1", author: nil, state: .commented, body: "", submittedAt: .now, reactions: before)],
            requestedReviewers: [], commits: [],
            reviewThreads: [
                ReviewThread(
                    id: "PRRT_1", path: "a.swift", line: 1, startLine: nil, diffSide: .right, startDiffSide: nil,
                    isResolved: false, isOutdated: false, comments: [comment("PRRC_1")]
                ),
            ]
        )
    }

    /// Waits until the store shows `expected`, which it does before GitHub answers.
    private func waitUntilShown(_ expected: [ReactionGroup], on subject: String) async {
        while store.reactions(of: subject, in: key) != expected { await Task.yield() }
    }

    @Test(arguments: ["PR_1", "IC_1", "PRR_1", "PRRC_1"])
    func aReactionChangesOnlyItsSubjectOnAPullRequest(subject: String) async throws {
        loadPullRequest()
        // Three other users have reacted since the detail loaded.
        stub.enqueue(answer(count: 5, viewerHasReacted: true), delay: 0.05)

        async let toggled: Void = store.toggleReaction(.thumbsUp, on: subject, in: key)
        await waitUntilShown(thumbsUp(2, viewerHasReacted: true), on: subject)
        try await toggled

        for id in ["PR_1", "IC_1", "PRR_1", "PRRC_1"] {
            #expect(store.reactions(of: id, in: key) == (id == subject ? thumbsUp(5, viewerHasReacted: true) : before))
        }
    }

    @Test(arguments: ["I_1", "IC_1"])
    func aReactionChangesOnlyItsSubjectOnAnIssue(subject: String) async throws {
        let issue = issue(1, title: "An issue")
        store.store(.issue(issue), for: key)
        store.issueDetails[key] = IssueDetail(body: "", reactions: before, comments: [comment("IC_1")])
        let id = subject == "I_1" ? issue.id : subject
        stub.enqueue(answer(count: 5, viewerHasReacted: true))

        try await store.toggleReaction(.thumbsUp, on: id, in: key)

        #expect(store.issueDetails[key]?.reactions == (subject == "I_1" ? thumbsUp(5, viewerHasReacted: true) : before))
        #expect(store.issueDetails[key]?.comments[0].reactions == (subject == "IC_1" ? thumbsUp(5, viewerHasReacted: true) : before))
    }

    @Test func aRefusedReactionRestoresTheEarlierOnes() async {
        loadPullRequest()
        stub.enqueue(refusal)

        await #expect(throws: GitHubError.self) {
            try await store.toggleReaction(.heart, on: "IC_1", in: key)
        }
        #expect(store.reactions(of: "IC_1", in: key) == before)
    }

    @Test func theSecondOfTwoQuickTapsUndoesTheFirst() async throws {
        loadPullRequest()
        stub.enqueue(answer(count: 2, viewerHasReacted: true), delay: 0.1)
        stub.enqueue(answer(count: 1, viewerHasReacted: false))

        async let first: Void = store.toggleReaction(.thumbsUp, on: "IC_1", in: key)
        await waitUntilShown(thumbsUp(2, viewerHasReacted: true), on: "IC_1")
        async let second: Void = store.toggleReaction(.thumbsUp, on: "IC_1", in: key)
        await waitUntilShown(before, on: "IC_1")
        try await first
        // The first answer doesn't show, because the second tap is newer.
        #expect(store.reactions(of: "IC_1", in: key) == before)
        try await second

        #expect(store.reactions(of: "IC_1", in: key) == before)
        #expect(store.reactionChanges.isEmpty)
    }

    @Test func aRefusedSecondTapShowsWhatGitHubAnsweredToTheFirst() async throws {
        loadPullRequest()
        stub.enqueue(answer(count: 2, viewerHasReacted: true), delay: 0.1)
        stub.enqueue(refusal)

        async let first: Void = store.toggleReaction(.thumbsUp, on: "IC_1", in: key)
        await waitUntilShown(thumbsUp(2, viewerHasReacted: true), on: "IC_1")
        await #expect(throws: GitHubError.self) {
            try await store.toggleReaction(.heart, on: "IC_1", in: key)
        }
        try await first

        #expect(store.reactions(of: "IC_1", in: key) == thumbsUp(2, viewerHasReacted: true))
    }
}
