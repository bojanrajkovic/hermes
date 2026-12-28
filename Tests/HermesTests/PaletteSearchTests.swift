import Foundation
import GitHubKit
import TestSupport
import Testing
@testable import Hermes

@Suite struct PaletteLinkTests {
    @Test func aPastedLinkIsTheOnlyRow() {
        let items = paletteItems(for: "https://github.com/octo/app/pull/12", in: PaletteContext())
        #expect(items.map(\.action) == [.link(.pullRequest(RepositoryRef(owner: "octo", name: "app"), number: 12, target: nil))])
        #expect(items.first?.title == "Open octo/app#12")
    }
}

@Suite struct PaletteItemsTests {
    private var context: PaletteContext {
        PaletteContext(
            repositories: [repairScripts, airway],
            pullRequests: [pullRequest(95, title: "Give a query one canonical form"), pullRequest(7, in: repairScripts, title: "Airway notes")],
            issues: [(airway, issue(40, title: "Query links expire"))],
            sessions: [.init(id: UUID(), title: "Fix query links", subtitle: "airway#40")],
            accounts: [
                Account(kind: .personal, login: "bojan", name: "Bojan", avatarURL: URL(string: "https://example.com/a.png")!),
                Account(kind: .organization, login: "Freenode-Csharp", name: "Freenode ##csharp", avatarURL: URL(string: "https://example.com/b.png")!),
            ],
            currentAccount: "bojan",
            currentRepository: nil
        )
    }

    @Test func repositoryNameRanksAboveTitlesThatMentionIt() {
        let actions = paletteItems(for: "airway", in: context).map(\.action)
        #expect(actions.first == .repository(airway))
        #expect(actions.contains(.show(.pullRequest(ItemKey(repository: repairScripts, number: 7)))))
    }

    @Test func fuzzyRepositoryNamePicksTheBestMatchFirst() {
        #expect(paletteItems(for: "air", in: context).first?.action == .repository(airway))
    }

    @Test func referenceToALoadedPullRequestShowsIt() {
        let items = paletteItems(for: "airway#95", in: context)
        #expect(items.first?.action == .show(.pullRequest(ItemKey(repository: airway, number: 95))))
    }

    @Test func referenceToALoadedIssueShowsIt() {
        let items = paletteItems(for: "air#40", in: context)
        #expect(items.first?.action == .show(.issue(ItemKey(repository: airway, number: 40))))
    }

    @Test func referenceToAnUnloadedNumberOffersToLoadIt() {
        let items = paletteItems(for: "airway#999", in: context)
        #expect(items.first?.action == .open(ItemKey(repository: airway, number: 999)))
    }

    @Test func referenceWithAnOwnerNeedsNoLoadedRepository() {
        let items = paletteItems(for: "apple/swift#1", in: context)
        #expect(items.map(\.action) == [.open(ItemKey(repository: RepositoryRef(owner: "apple", name: "swift"), number: 1))])
    }

    @Test func bareNumberUsesTheCurrentRepository() {
        var context = context
        #expect(paletteItems(for: "#95", in: context).isEmpty)

        context.currentRepository = airway
        #expect(paletteItems(for: "#95", in: context).map(\.action) == [.show(.pullRequest(ItemKey(repository: airway, number: 95)))])
    }

    @Test func findsTitlesSessionsAndCommands() {
        let actions = paletteItems(for: "query", in: context).map(\.action)
        #expect(actions.contains(.show(.pullRequest(ItemKey(repository: airway, number: 95)))))
        #expect(actions.contains(.show(.issue(ItemKey(repository: airway, number: 40)))))
        #expect(actions.contains { if case .show(.session) = $0 { true } else { false } })

        #expect(paletteItems(for: "refresh", in: context).first?.action == .refresh)
        #expect(paletteItems(for: "freenode", in: context).first?.action == .account(login: "Freenode-Csharp"))
    }

    @Test func emptyQueryListsCommandsThenRepositories() {
        let actions = paletteItems(for: "", in: context).map(\.action)
        #expect(actions.first == .refresh)
        #expect(!actions.contains(.account(login: "bojan")))
        #expect(actions.suffix(2) == [.repository(repairScripts), .repository(airway)])
    }
}
