import Foundation
import GitHubKit
import Testing
@testable import Hermes

struct LinkRouteTests {
    let now = Date(timeIntervalSinceReferenceDate: 1000)
    let app = RepositoryRef(owner: "octo", name: "app")

    func route(_ string: String, handoff: (url: URL, date: Date)? = nil) -> LinkRoute {
        LinkRoute(url: URL(string: string)!, handoff: handoff, now: now)
    }

    @Test func pullRequestsIssuesAndStacksOnGitHubOpenInHermes() {
        #expect(route("https://github.com/octo/app/pull/12") == .place(.pullRequest(app, number: 12, target: nil)))
        #expect(route("https://github.com/octo/app/issues/5") == .place(.issue(app, number: 5, comment: nil)))
        #expect(route("http://github.com/octo/app/stack/7") == .place(.stack(app, number: 7)))
    }

    @Test func otherWebLinksGoToTheBrowser() {
        #expect(route("https://github.com/octo/app") == .browser)
        #expect(route("https://github.com/settings/tokens") == .browser)
        #expect(route("https://github.com/octo/app/actions/runs/1") == .browser)
        #expect(route("https://example.com/octo/app/pull/12") == .browser)
    }

    @Test func hermesRepositoryLinksOpenInHermes() {
        #expect(route("hermes://octo/app") == .place(.repository(app)))
    }

    @Test func anUnreadableHermesLinkIsRefused() {
        #expect(route("hermes://octo") == .refused("Hermes can't open hermes://octo."))
    }

    @Test func relayLinksGoToTheRelay() {
        guard case .relay = route("hermes://relay.join?server=https://relay.example.com&tenant=0123456789abcdef0123456789abcdef") else {
            Issue.record("not a relay link")
            return
        }
    }

    @Test func aLinkThatComesBackFromTheBrowserIsRefused() {
        let url = URL(string: "https://github.com/octo/app/pull/12")!
        guard case .refused = route(url.absoluteString, handoff: (url, now.addingTimeInterval(-2))) else {
            Issue.record("a link sent to the browser 2 seconds ago opened again")
            return
        }
    }

    @Test func aLaterOrDifferentLinkOpensAsUsual() {
        let url = URL(string: "https://github.com/octo/app/pull/12")!
        #expect(route(url.absoluteString, handoff: (url, now.addingTimeInterval(-6))) == .place(.pullRequest(app, number: 12, target: nil)))
        #expect(route("https://github.com/octo/app/pull/13", handoff: (url, now)) == .place(.pullRequest(app, number: 13, target: nil)))
    }
}
