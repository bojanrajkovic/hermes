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
