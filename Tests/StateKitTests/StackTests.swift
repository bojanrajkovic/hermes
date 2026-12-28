import Foundation
import GitHubKit
import TestSupport
import Testing
@testable import StateKit

@MainActor
struct StackTests {
    private let stub = StubHTTP()
    private let store: GitHubStore

    init() {
        store = GitHubStore(client: stub.client)
    }

    /// Stores a member of one three-member stack at `position`, counted from the bottom.
    private func member(
        _ number: Int, position: Int, listed: Bool = true, state: LinkedPullRequest.State = .open
    ) -> PullRequest {
        let entry = StackEntry(stackID: "S_1", stackNumber: 4, size: 3, baseRefName: "main", position: position)
        let member = pullRequest(number, stack: entry, state: state)
        store.pullRequests[member.key] = member
        if listed { store.accounts["bojan", default: AccountLists()].openPullRequests.append(member.key) }
        return member
    }

    @Test func beforeALoadTheMembersAreTheListedOnesFromTheBottomUp() {
        let top = member(12, position: 3)
        let middle = member(11, position: 2)
        _ = member(10, position: 1, listed: false)

        #expect(store.stackMembers(of: top).map(\.number) == [11, 12])
        #expect(store.stackMembers(of: middle).map(\.number) == [11, 12])
    }

    @Test func afterALoadTheMembersAreTheOnesGitHubListsInItsOrder() {
        let top = member(12, position: 3)
        _ = member(11, position: 2)
        let merged = member(10, position: 1, listed: false)
        store.stacks["S_1"] = [merged.key, ItemKey(repository: airway, number: 11), top.key]

        #expect(store.stackMembers(of: top).map(\.number) == [10, 11, 12])
    }

    @Test func aLoadReportsTheMemberThatGitHubDidNotReturn() async {
        let top = member(12, position: 3)
        _ = member(11, position: 2)
        // GitHub lists three members. The stub's queue is empty when the load requests #10, which the
        // store doesn't have, so that request fails.
        stub.enqueue(body: #"{"pull_requests":[{"number":10},{"number":11},{"number":12}]}"#)

        await store.loadStack(of: top)

        #expect(store.stackErrors["S_1"] == "Couldn't load #10.")
        #expect(store.stackMembers(of: top).map(\.number) == [11, 12])
    }

    @Test func aLoadKeepsTheStoresCopyOfAMergedMember() async {
        let top = member(12, position: 3)
        _ = member(11, position: 2)
        _ = member(10, position: 1, listed: false, state: .merged)
        // The stub has an answer only for the stack's request, so the load must not request #10.
        stub.enqueue(body: #"{"pull_requests":[{"number":10},{"number":11},{"number":12}]}"#)

        await store.loadStack(of: top)

        #expect(store.stackErrors["S_1"] == nil)
        #expect(store.stackMembers(of: top).map(\.number) == [10, 11, 12])
    }

    @Test func aMergeIncludesTheOpenMembersThatTheAccountsListLacks() {
        let top = member(13, position: 4, listed: false)
        let unlisted = member(12, position: 3, listed: false)
        let closed = member(11, position: 2, listed: false, state: .closed)
        let merged = member(10, position: 1, listed: false, state: .merged)
        store.stacks["S_1"] = [merged.key, closed.key, unlisted.key, top.key]

        #expect(store.mergeSet(of: top).map(\.number) == [12, 13])
    }

    @Test func aPullRequestOutsideAStackHasNoMembers() {
        _ = member(12, position: 3)
        #expect(store.stackMembers(of: pullRequest(20)).isEmpty)
    }
}
