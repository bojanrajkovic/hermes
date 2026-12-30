import Foundation
import GitHubKit
import TestSupport
import Testing
@testable import StateKit

@Suite struct PullRequestStatesTests {
    private func changes(
        _ pullRequests: [PullRequest], saved: Set<PullRequestState>?, reasons: Set<StateReason> = Set(StateReason.allCases),
        signals: AttentionSignals = AttentionSignals()
    ) -> StateChanges {
        StateChanges(
            pullRequests: pullRequests, viewer: "bojan", signals: signals, saved: saved, reasons: reasons,
            now: Date(timeIntervalSince1970: 2_000_000_000)
        )
    }

    private func state(_ number: Int, _ reason: StateReason) -> PullRequestState {
        PullRequestState(key: ItemKey(repository: airway, number: number), reason: reason)
    }

    private let ready = pullRequest(1, review: .approved)

    @Test func aReadyPullRequestIsNewOnce() {
        let first = changes([ready], saved: [])
        #expect(first.new == [state(1, .readyToMerge)])

        #expect(changes([ready], saved: first.current).new.isEmpty)
    }

    @Test func aStateThatEndsAndComesBackIsNewAgain() {
        let pending = changes([pullRequest(1, checks: .pending, review: .approved)], saved: [state(1, .readyToMerge)])
        #expect(pending.new.isEmpty)
        #expect(pending.current.isEmpty)

        #expect(changes([ready], saved: pending.current).new == [state(1, .readyToMerge)])
    }

    @Test func theFirstComparisonSavesTheStatesAndFindsNothingNew() {
        let first = changes([ready], saved: nil)

        #expect(first.new.isEmpty)
        #expect(first.current == [state(1, .readyToMerge)])
    }

    @Test func aStateWhoseSwitchIsOffIsSavedButNotNew() {
        let off = changes([ready], saved: [], reasons: [.conflicts])

        #expect(off.new.isEmpty)
        // Turning the switch on later doesn't notify about a state that was true already.
        #expect(changes([ready], saved: off.current).new.isEmpty)
    }

    @Test func aPullRequestKeepsItsStatesWhileGitHubComputesWhetherItCanMerge() {
        let unknown = changes([pullRequest(1, review: .approved, mergeable: .unknown)], saved: [state(1, .readyToMerge)])

        #expect(unknown.new.isEmpty)
        #expect(changes([ready], saved: unknown.current).new.isEmpty)
        #expect(changes([pullRequest(1, mergeable: .conflicting)], saved: unknown.current).new == [state(1, .conflicts)])
    }

    @Test func aStateIsFoundEvenWhenAStrongerReasonExists() {
        // Each pull request also has another reason: a review request for the first, and failed checks for the second.
        let theirs = pullRequest(2, author: user("alice"), head: "new", requested: [.user(login: "bojan")], reviewed: "old")
        let failing = pullRequest(3, checks: .failed, mergeable: .conflicting)

        #expect(changes([theirs, failing], saved: []).new == [state(2, .newCommits), state(3, .conflicts)])
    }

    @Test func aNeededRebaseAndAConflictAreOneState() {
        let signals = AttentionSignals(mergedBranches: [ItemBranch(repository: airway, name: "feature-a")])
        let stacked = pullRequest(4, base: "feature-a")
        let conflicting = pullRequest(4, mergeable: .conflicting, base: "feature-a")

        let rebase = changes([stacked], saved: [], signals: signals)
        #expect(rebase.new == [state(4, .conflicts)])
        #expect(changes([conflicting], saved: rebase.current, signals: signals).new.isEmpty)

        #expect(NotificationText(.conflicts, of: stacked).body == "Needs a rebase, because feature-a was merged.")
        #expect(NotificationText(.conflicts, of: conflicting).body == "Conflicts with feature-a.")
    }
}
