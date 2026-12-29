import Foundation
import GitHubKit
import TestSupport
import Testing
@testable import StateKit

@Suite struct InboxFilterTests {
    private let mine = pullRequest(1, author: user("bojan"))
    private let theirs = pullRequest(2, author: user("alice"), draft: true, requested: [.user(login: "bojan")])
    private let failing = pullRequest(3, author: user("alice"), checks: .failed)
    private let quietBot = pullRequest(4, author: user("renovate", bot: true), requested: [.user(login: "bojan")])
    private let failingBot = pullRequest(5, author: user("renovate", bot: true), checks: .failed)

    private func numbers(_ filter: InboxFilter, showingAllBots: Bool = false) -> [Int] {
        [mine, theirs, failing, quietBot, failingBot]
            .filter { filter.matches($0, viewer: "bojan", attention: AttentionSignals(), now: .now, showingAllBots: showingAllBots) }
            .map(\.number)
    }

    @Test func filters() {
        #expect(numbers(.yours) == [1])
        #expect(numbers(.drafts) == [2])
        #expect(numbers(.failing) == [3, 5])
        #expect(numbers(.all) == [1, 2, 3, 5])
    }

    @Test func aMissingRequiredCheckCountsAsFailing() {
        let missing = pullRequest(6, author: user("alice"), checks: .missing)
        #expect(InboxFilter.failing.matches(missing, viewer: "bojan", attention: AttentionSignals(), now: .now, showingAllBots: false))
    }

    @Test func needsAttentionLeavesOutQuietBots() {
        // Yours (1) is old, passing, and unreviewed, so it needs nothing.
        #expect(numbers(.needsAttention) == [2])
        #expect(numbers(.needsAttention, showingAllBots: true) == [2, 4])
    }

    @Test func botsListsEveryBotWhateverTheSetting() {
        #expect(numbers(.bots) == [4, 5])
        #expect(numbers(.bots, showingAllBots: true) == [4, 5])
    }
}

@Suite struct InboxListTests {
    private let notes = RepositoryRef(owner: "bojan", name: "notes")

    private func stacked(_ number: Int, position: Int, requested: Bool = false) -> PullRequest {
        pullRequest(
            number, author: user("alice"),
            stack: StackEntry(stackID: "S", stackNumber: 1, size: 3, baseRefName: "main", position: position),
            requested: requested ? [.user(login: "bojan")] : []
        )
    }

    private func list(
        _ filter: InboxFilter, _ pullRequests: [PullRequest], repositories: [Repository] = [], showingAllBots: Bool = false
    ) -> InboxList {
        filter.list(
            pullRequests, repositories: repositories, viewer: "bojan", attention: AttentionSignals(), now: .now,
            showingAllBots: showingAllBots
        )
    }

    /// Returns each group's pull request numbers, in list order.
    private func numbers(_ list: InboxList) -> [[Int]] {
        list.sections.flatMap(\.groups).map { group in
            switch group {
            case .single(let pullRequest): [pullRequest.number]
            case .stack(let stack): stack.pullRequests.map(\.number)
            }
        }
    }

    @Test func needsAttentionRanksByReasonAndReturnsEachReason() {
        let failing = pullRequest(1, author: user("bojan"), checks: .failed)
        let requested = pullRequest(2, author: user("alice"), requested: [.user(login: "bojan")])
        let quiet = pullRequest(3, author: user("alice"))

        let list = list(.needsAttention, [failing, quiet, requested])
        #expect(numbers(list) == [[2], [1]])
        #expect(list.reasons == [requested.id: .reviewRequested, failing.id: .failingChecks])
    }

    @Test func needsAttentionListsTheWholeStackOfAMemberThatNeedsTheViewer() {
        let top = stacked(12, position: 3)
        let middle = stacked(11, position: 2, requested: true)
        let bottom = stacked(10, position: 1)
        let failing = pullRequest(1, author: user("bojan"), checks: .failed)

        let list = list(.needsAttention, [top, failing, middle, bottom])
        #expect(numbers(list) == [[10, 11, 12], [1]])
        #expect(list.pullRequests.map(\.number) == [10, 11, 12, 1])
        #expect(list.reasons == [middle.id: .reviewRequested, failing.id: .failingChecks])
    }

    @Test func otherFiltersKeepTheOrderAndListOnlyTheStackMembersThatMatch() {
        let draft = pullRequest(
            11, author: user("alice"), draft: true,
            stack: StackEntry(stackID: "S", stackNumber: 1, size: 3, baseRefName: "main", position: 2)
        )
        let all = [pullRequest(2, author: user("alice")), stacked(12, position: 3), draft, pullRequest(1, author: user("alice"))]

        #expect(numbers(list(.all, all)) == [[2], [11, 12], [1]])
        #expect(numbers(list(.drafts, all)) == [[11]])
        #expect(list(.all, all).reasons.isEmpty)
    }

    @Test func needsAttentionPutsTheRepositoryWithTheMostUrgentPullRequestFirst() {
        let failing = pullRequest(1, author: user("bojan"), checks: .failed)
        let requested = pullRequest(2, in: notes, author: user("alice"), requested: [.user(login: "bojan")])
        let failingInNotes = pullRequest(3, in: notes, author: user("bojan"), checks: .failed)

        // `repositories` contains only airway. The filter still ranks notes, which has the most urgent pull request.
        let list = list(.needsAttention, [failing, failingInNotes, requested], repositories: [repository(airway, issues: 2)])
        #expect(list.sections.map(\.ref) == [notes, airway])
        #expect(list.pullRequests.map(\.number) == [2, 3, 1])
        #expect(list.sections.map(\.openIssueCount) == [0, 2])
        #expect(list.reasons == [requested.id: .reviewRequested, failingInNotes.id: .failingChecks, failing.id: .failingChecks])
    }

    @Test func otherFiltersKeepTheAccountsRepositoryOrder() {
        let pullRequests = [pullRequest(1, author: user("alice")), pullRequest(2, in: notes, author: user("alice"))]
        let repositories = [repository(notes), repository(airway), repository(RepositoryRef(owner: "bojan", name: "empty"), issues: 1)]

        #expect(list(.all, pullRequests, repositories: repositories).sections.map(\.ref) == [notes, airway])
        #expect(list(.drafts, pullRequests, repositories: repositories).sections.isEmpty)
    }

    @Test func allCountsTheBotsThatItHides() {
        let pullRequests = [pullRequest(1, author: user("renovate", bot: true))]

        #expect(list(.all, pullRequests).sections.map(\.hiddenBotCount) == [1])
        #expect(list(.all, pullRequests, showingAllBots: true).sections.map(\.shownPullRequestCount) == [1])
        #expect(list(.bots, pullRequests).sections.map(\.shownPullRequestCount) == [1])
    }

    @Test func theMatchCountLeavesOutStackMembersWithoutAReason() throws {
        let stack = [stacked(12, position: 3), stacked(11, position: 2, requested: true), stacked(10, position: 1)]

        let needsYou = list(.needsAttention, stack)
        #expect(needsYou.matchCount(in: try #require(needsYou.sections.first)) == 1)
        let all = list(.all, stack)
        #expect(all.matchCount(in: try #require(all.sections.first)) == 3)
    }
}
