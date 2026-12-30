import Foundation
import GitHubKit
import Testing
@testable import MobileShell

@Suite struct LinkRouteTests {
    private let app = RepositoryRef(owner: "octo", name: "app")

    private func route(_ string: String, open: ItemKey? = nil, listed: Bool = true, loaded: Bool = true) -> LinkRoute {
        LinkRoute(url: URL(string: string)!, open: open, repositories: listed ? [app] : [], hasLoadedLists: loaded)
    }

    @Test func aPullRequestLinkOpensThePageAndIgnoresAConversationComment() {
        let key = ItemKey(repository: app, number: 12)
        #expect(route("hermes://octo/app/pull/12") == .item(key))
        #expect(route("hermes://octo/app/pull/12#issuecomment-123") == .item(key))
        #expect(route("https://github.com/octo/app/pull/12#pullrequestreview-123") == .item(key))
    }

    @Test func aLinkToAFileLineOrReviewCommentOpensTheFilesEvenWhenThePullRequestIsOnScreen() {
        let key = ItemKey(repository: app, number: 12)
        let hash = DeepLink.pathHash("Sources/App.swift")
        let line = DeepLink.PullRequestTarget.file(pathHash: hash, lines: DeepLink.Lines(side: .right, start: 4, end: 9))
        for open in [nil, key] {
            #expect(route("https://github.com/octo/app/pull/12/changes#diff-\(hash)R4-R9", open: open) == .item(key, target: line))
            #expect(route("https://github.com/octo/app/pull/12/files", open: open) == .item(key, target: .files))
            #expect(route("https://github.com/octo/app/pull/12#discussion_r456", open: open) == .item(key, target: .reviewComment(456)))
        }
    }

    @Test func anIssueLinkOpensLikeAPullRequestLink() {
        #expect(route("https://github.com/octo/app/issues/5") == .item(ItemKey(repository: app, number: 5)))
    }

    @Test func aWebLinkToThePullRequestOnScreenOpensInTheBrowser() {
        let key = ItemKey(repository: app, number: 12)
        let comment = "https://github.com/octo/app/pull/12#issuecomment-456"
        #expect(route(comment, open: key) == .browser(URL(string: comment)!))
        #expect(route("hermes://octo/app/pull/12", open: key) == .item(key))
        #expect(route("https://github.com/octo/app/pull/13", open: key) == .item(ItemKey(repository: app, number: 13)))
    }

    @Test func aStackLinkOpensTheStack() {
        #expect(route("hermes://octo/app/stack/7") == .stack(app, number: 7))
    }

    @Test func aHermesRepositoryLinkOpensAListedRepository() {
        #expect(route("hermes://octo/app") == .repository(app))
        #expect(route("hermes://octo/app", listed: false) == .browser(URL(string: "https://github.com/octo/app")!))
    }

    @Test func aRepositoryLinkWaitsUntilTheListsLoadUnlessTheRepositoryIsAlreadyListed() {
        #expect(route("hermes://octo/app", listed: false, loaded: false) == .waitForLists)
        #expect(route("hermes://octo/app", listed: true, loaded: false) == .repository(app))
        #expect(route("hermes://octo/app/pull/12", listed: false, loaded: false) == .item(ItemKey(repository: app, number: 12)))
    }

    @Test func otherWebLinksOpenInTheBrowser() {
        for link in [
            "https://github.com/octo/app", "https://github.com/settings/tokens", "https://github.com/octo/app/actions/runs/1",
            "https://example.com/octo/app/pull/12", "mailto:octo@example.com",
        ] {
            #expect(route(link) == .browser(URL(string: link)!))
        }
    }

    @Test func aJoinLinkOpensTheRelayQuestionAndAMalformedOneIsUnreadable() throws {
        let tenant = try #require(RelayTenant(server: URL(string: "https://relay.example.invalid")!))
        #expect(route(tenant.joinLink.absoluteString, loaded: false) == .relay(.join(tenant)))
        #expect(route("hermes://relay.join?server=https%3A%2F%2Frelay.example.invalid&tenant=short") == .unreadable)
    }

    @Test func anUnrecognizedHermesLinkIsUnreadable() {
        #expect(route("hermes://octo") == .unreadable)
        #expect(route("hermes://octo/app/wiki") == .unreadable)
    }
}
