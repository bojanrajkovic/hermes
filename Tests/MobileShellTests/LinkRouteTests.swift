import Foundation
import GitHubKit
import Testing
@testable import MobileShell

@Suite struct LinkRouteTests {
    private let app = RepositoryRef(owner: "octo", name: "app")

    private func route(_ string: String, open: ItemKey? = nil, listed: Bool = true) -> LinkRoute {
        LinkRoute(url: URL(string: string)!, open: open) { _ in listed }
    }

    @Test func aPullRequestLinkOpensThePageAndIgnoresTheCommentOrFile() {
        let key = ItemKey(repository: app, number: 12)
        #expect(route("hermes://octo/app/pull/12") == .pullRequest(key))
        #expect(route("https://github.com/octo/app/pull/12/files#r456") == .pullRequest(key))
        #expect(route("hermes://octo/app/pull/12#issuecomment-123") == .pullRequest(key))
    }

    @Test func anIssueLinkOpensLikeAPullRequestLink() {
        #expect(route("https://github.com/octo/app/issues/5") == .pullRequest(ItemKey(repository: app, number: 5)))
    }

    @Test func aWebLinkToThePullRequestOnScreenOpensInTheBrowser() {
        let key = ItemKey(repository: app, number: 12)
        let comment = "https://github.com/octo/app/pull/12#discussion_r456"
        #expect(route(comment, open: key) == .browser(URL(string: comment)!))
        #expect(route("hermes://octo/app/pull/12", open: key) == .pullRequest(key))
        #expect(route("https://github.com/octo/app/pull/13", open: key) == .pullRequest(ItemKey(repository: app, number: 13)))
    }

    @Test func aStackLinkOpensTheStack() {
        #expect(route("hermes://octo/app/stack/7") == .stack(app, number: 7))
    }

    @Test func aHermesRepositoryLinkOpensAListedRepository() {
        #expect(route("hermes://octo/app") == .repository(app))
        #expect(route("hermes://octo/app", listed: false) == .browser(URL(string: "https://github.com/octo/app")!))
    }

    @Test func otherWebLinksOpenInTheBrowser() {
        for link in [
            "https://github.com/octo/app", "https://github.com/settings/tokens", "https://github.com/octo/app/actions/runs/1",
            "https://example.com/octo/app/pull/12", "mailto:octo@example.com",
        ] {
            #expect(route(link) == .browser(URL(string: link)!))
        }
    }

    @Test func anUnrecognizedHermesLinkIsUnreadable() {
        #expect(route("hermes://octo") == .unreadable)
        #expect(route("hermes://octo/app/wiki") == .unreadable)
    }
}
