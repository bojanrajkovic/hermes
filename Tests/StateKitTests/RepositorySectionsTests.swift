import GitHubKit
import TestSupport
import Testing
@testable import StateKit

@Suite struct RepositorySectionTests {
    private let issuesOnly = RepositoryRef(owner: "bojan", name: "notes")
    private let empty = RepositoryRef(owner: "bojan", name: "empty")

    @Test func repositoriesWithPullRequestsComeFirstAndIssueOnlyOnesStay() {
        let sections = repositorySections(
            repositories: [repository(issuesOnly, issues: 3), repository(empty), repository(airway, issues: 2)],
            pullRequests: [pullRequest(1)], showingAllBots: false
        )
        #expect(sections.map(\.ref) == [airway, issuesOnly])
        #expect(sections.map(\.openIssueCount) == [2, 3])
    }

    @Test func countsHiddenBots() throws {
        let bot = user("renovate", bot: true)
        let pullRequests = [pullRequest(1), pullRequest(2, author: bot), pullRequest(3, author: bot, checks: .failed)]

        let hidden = try #require(repositorySections(repositories: [], pullRequests: pullRequests, showingAllBots: false).first)
        #expect(hidden.shownPullRequestCount == 2)
        #expect(hidden.hiddenBotCount == 1)

        let shown = try #require(repositorySections(repositories: [], pullRequests: pullRequests, showingAllBots: true).first)
        #expect(shown.shownPullRequestCount == 3)
        #expect(shown.hiddenBotCount == 0)
    }

    @Test func aRepositoryWithOnlyHiddenBotsIsStillListed() {
        let sections = repositorySections(
            repositories: [repository(airway)], pullRequests: [pullRequest(2, author: user("renovate", bot: true))],
            showingAllBots: false
        )
        #expect(sections.map(\.hiddenBotCount) == [1])
        #expect(sections.first?.groups.isEmpty == true)
    }

    @Test func foldsAStackIntoOneGroup() throws {
        func entry(_ position: Int) -> StackEntry {
            StackEntry(stackID: "S", stackNumber: 1, size: 2, baseRefName: "main", position: position)
        }
        let section = try #require(repositorySections(
            repositories: [], pullRequests: [pullRequest(2, stack: entry(2)), pullRequest(9), pullRequest(1, stack: entry(1))],
            showingAllBots: false
        ).first)
        guard case .stack(let stack) = section.groups.first else {
            Testing.Issue.record("expected a stack first")
            return
        }
        #expect(stack.pullRequests.map(\.number) == [1, 2])
        #expect(section.groups.count == 2)
    }

    @Test func filteredListsLeaveOutRepositoriesWithoutMatches() {
        let sections = repositorySections(
            repositories: [repository(issuesOnly, issues: 3), repository(airway)], pullRequests: [pullRequest(1)],
            showingAllBots: true, includingEmpty: false
        )
        #expect(sections.map(\.ref) == [airway])
    }
}
