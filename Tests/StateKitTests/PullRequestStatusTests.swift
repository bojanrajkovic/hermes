import GitHubKit
import TestSupport
import Testing
@testable import StateKit

@Suite struct PullRequestStatusTests {
    private func status(
        _ pullRequest: PullRequest, merge state: MergeStateStatus? = .clean, required: [String] = [], checks: [Check] = [],
        signals: AttentionSignals = AttentionSignals(), canPush: Bool = true
    ) -> PullRequestStatus {
        let readiness = state.map {
            MergeReadiness(state: $0, allowedMethods: [.squash], defaultMethod: .squash, viewerCanPush: canPush, requiredChecks: required)
        }
        return pullRequestStatus(of: pullRequest, viewer: "bojan", signals: signals, readiness: readiness, checks: checks)
    }

    private func check(_ name: String, _ state: StatusState) -> Check {
        .status(StatusContext(context: name, state: state, targetURL: nil, description: nil))
    }

    // MARK: No blocker

    @Test func readyWhenNothingBlocks() {
        #expect(status(pullRequest(1, review: .approved)) == .ready)
        #expect(status(pullRequest(1, checks: nil)) == .ready)
        #expect(status(pullRequest(1, checks: .optionalFailed), merge: .unstable) == .ready)
    }

    @Test func mergedAndClosedIgnoreBlockers() {
        #expect(status(pullRequest(1, checks: .failed, state: .merged), merge: .dirty) == .merged)
        #expect(status(pullRequest(1, draft: true, state: .closed), merge: nil) == .closed)
    }

    // MARK: One blocker

    @Test func reportsEachBlockerOnItsOwn() {
        let merged = AttentionSignals(mergedBranches: [ItemBranch(repository: airway, name: "feature-a")])

        #expect(status(pullRequest(1, review: .changesRequested), merge: .blocked) == .blocked(.changesRequested, others: []))
        #expect(status(pullRequest(1, checks: .missing), merge: .blocked) == .blocked(.checkMissing, others: []))
        #expect(status(pullRequest(1, mergeable: .conflicting)) == .blocked(.conflicts(base: "main"), others: []))
        #expect(status(pullRequest(1, base: "dev"), merge: .dirty) == .blocked(.conflicts(base: "dev"), others: []))
        #expect(status(pullRequest(1, base: "feature-a"), signals: merged) == .blocked(.needsRebase, others: []))
        #expect(status(pullRequest(1), merge: .behind) == .blocked(.behind(base: "main"), others: []))
        #expect(status(pullRequest(1, review: .reviewRequired), merge: .blocked) == .blocked(.reviewRequired, others: []))
        #expect(status(pullRequest(1, checks: .pending), merge: .unstable) == .blocked(.checksRunning, others: []))
        #expect(status(pullRequest(1, draft: true), merge: .draft) == .blocked(.draft, others: []))
    }

    @Test func aBlockedMergeWithNoKnownReasonIsNotReady() {
        #expect(status(pullRequest(1, review: .approved), merge: .blocked) == .blocked(.otherRequirement, others: []))
    }

    @Test func notReadyWhenTheViewerCannotPush() {
        #expect(status(pullRequest(1, review: .approved), canPush: false) == .blocked(.noPermission, others: []))
        #expect(status(pullRequest(1, checks: .failed), canPush: false) == .blocked(.checksFailing(count: nil), others: []))
    }

    @Test func anUnknownMergeStateIsNotReady() {
        #expect(status(pullRequest(1), merge: nil) == .blocked(.undetermined, others: []))
        #expect(status(pullRequest(1), merge: .unknown) == .blocked(.undetermined, others: []))
        #expect(status(pullRequest(1, draft: true), merge: nil) == .blocked(.draft, others: []))
    }

    // MARK: Failing checks

    @Test func countsFailedRequiredChecksOrElseAllFailedChecks() {
        let failing = pullRequest(1, checks: .failed)
        let checks = [check("Test", .failure), check("Lint", .error), check("Docs", .failure), check("Build", .success)]

        #expect(status(failing, required: ["Test", "Lint", "Build"], checks: checks) == .blocked(.checksFailing(count: 2), others: []))
        #expect(status(failing, checks: checks) == .blocked(.checksFailing(count: 3), others: []))
        #expect(status(failing) == .blocked(.checksFailing(count: nil), others: []))
    }

    // MARK: Order

    @Test func blockersFollowTheInboxOrder() {
        let blocked = pullRequest(1, draft: true, checks: .failed, review: .reviewRequired, mergeable: .conflicting)

        #expect(status(blocked, merge: .dirty) == .blocked(
            .checksFailing(count: nil), others: [.conflicts(base: "main"), .reviewRequired, .draft]
        ))
        #expect(status(pullRequest(1, checks: .failed, review: .changesRequested)) == .blocked(
            .changesRequested, others: [.checksFailing(count: nil)]
        ))
    }

    @Test func aReviewRequestedFromTheViewerComesFirst() {
        let requested = pullRequest(
            1, author: user("alice"), checks: .failed, review: .reviewRequired, requested: [.user(login: "bojan")]
        )

        #expect(status(requested) == .blocked(.reviewRequired, others: [.checksFailing(count: nil)]))
    }

    @Test func labels() {
        #expect(MergeBlocker.checksFailing(count: 1).label == "1 check failing")
        #expect(MergeBlocker.checksFailing(count: 2).label == "2 checks failing")
        #expect(MergeBlocker.checksFailing(count: nil).label == "Checks failing")
        #expect(MergeBlocker.conflicts(base: "dev").label == "Conflicts with dev")
    }
}
