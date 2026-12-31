import Foundation
import GitHubKit
import TestSupport
import Testing
@testable import StateKit

@MainActor
struct RelaysTests {
    private func next(_ ending: RelayConnection.Ending, failures: Int = 0, ran: TimeInterval = 60) -> Relays.Next {
        Relays.next(after: ending, failures: failures, ran: ran)
    }

    @Test func theRelaysOwnEndingsAreFollowedAtOnce() {
        #expect(next(.recheck) == .connect)
        #expect(next(.unauthorized) == .signIn)
        #expect(next(.gone) == .stop)
    }

    @Test func aFailureWaitsLongerEachTimeUntilAConnectionHolds() {
        #expect(next(.failed("dropped")) == .wait(delay: 30, failures: 1))
        #expect(next(.failed("dropped"), failures: 2) == .wait(delay: 120, failures: 3))
        // Five minutes connected was a working connection, so the count starts over.
        #expect(next(.failed("dropped"), failures: 6, ran: 300) == .wait(delay: 30, failures: 1))
    }

    @Test func theRetryDelayDoublesFromHalfAMinuteToHalfAnHour() {
        #expect([1, 2, 3, 7, 30].map(Retry.delay) == [30, 60, 120, 1800, 1800])
    }

    @Test func aRecheckWithinSecondsWaitsLikeAFailure() {
        #expect(next(.recheck, ran: 1) == .wait(delay: 30, failures: 1))
        #expect(next(.recheck, failures: 1, ran: 1) == .wait(delay: 60, failures: 2))
    }

    @Test func aChangedRepositoryListReturnsTheOwnersOfChangedRepositories() {
        let site = RepositoryRef(owner: "acme", name: "site")
        let renamed = RepositoryRef(owner: "acme", name: "website")
        let mine = RepositoryRef(owner: "octocat", name: "dotfiles")

        #expect(Relays.owners(changedFrom: [site, mine], to: [site, mine]).isEmpty)
        #expect(Relays.owners(changedFrom: [site, mine], to: [renamed, mine]) == ["acme"])
        #expect(Relays.owners(changedFrom: [site], to: [site, mine]) == ["octocat"])
        #expect(Relays.owners(changedFrom: [site, mine], to: []) == ["acme", "octocat"])
    }

    @Test func aPublishedTenantIsOfferedUntilItIsJoinedOrTurnedDown() throws {
        let suite = "relays-tests-\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let server = try #require(URL(string: "https://relay.example.invalid"))
        let joined = try #require(RelayTenant(server: server))
        let published = try #require(RelayTenant(server: server))
        defaults.set(try JSONEncoder().encode([RelayMembership(tenant: joined, app: nil)]), forKey: Relays.key)

        let relays = Relays(defaults: defaults, open: { _ in })
        #expect(!relays.shouldOffer(joined))
        #expect(relays.shouldOffer(published))

        // Turned down once, it is not offered again, on this launch or the next.
        relays.decline(published)
        #expect(!relays.shouldOffer(published))
        #expect(!Relays(defaults: defaults, open: { _ in }).shouldOffer(published))

        // Settings still lists it, and not the one this Mac uses.
        relays.found([PublishedRelay(account: "acme", tenant: joined), PublishedRelay(account: "octo", tenant: published)])
        #expect(relays.available == [PublishedRelay(account: "octo", tenant: published)])
    }

    @Test func theNextOfferSkipsATenantThatWasJoinedDeclinedOrRemoved() throws {
        let suite = "relays-tests-\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let server = try #require(URL(string: "https://relay.example.invalid"))
        let published = try ["acme", "octo", "hubot"].map { PublishedRelay(account: $0, tenant: try #require(RelayTenant(server: server))) }
        let relays = Relays(defaults: defaults, open: { _ in })
        #expect(relays.nextOffer == nil)

        relays.found(published)
        #expect(relays.nextOffer == published[0])
        relays.join(published[0].tenant)
        #expect(relays.nextOffer == published[1])
        relays.decline(published[1].tenant)
        #expect(relays.nextOffer == published[2])

        // The iOS app declines the tenant that it removes.
        relays.decline(published[2].tenant)
        relays.forget(try #require(relays.memberships.first))
        relays.decline(published[0].tenant)
        #expect(relays.nextOffer == nil)
        #expect(relays.available == published)
    }

    private let publishRepositories: Set<RepositoryRef> = [
        RepositoryRef(owner: "Bojan", name: "hermes"),
        RepositoryRef(owner: "acme", name: "api"),
        RepositoryRef(owner: "someone-else", name: "tool"),
    ]
    private let ownedAccounts = ["bojan", "acme", "octo-org"]

    @Test func publishOffersTheAppsAccountForATenantSetUpHere() throws {
        let server = try #require(URL(string: "https://relay.example.invalid"))
        let tenant = try #require(RelayTenant(server: server))
        let membership = RelayMembership(tenant: tenant, app: .init(account: "acme", slug: "hermes-acme"))

        #expect(membership.publishAccounts(repositories: publishRepositories, ownedAccounts: ownedAccounts) == ["acme"])
        #expect(membership.publishAccounts(repositories: [], ownedAccounts: []) == ["acme"])
    }

    @Test func publishOffersOwnedAccountsThatOwnTheTenantsRepositories() throws {
        let server = try #require(URL(string: "https://relay.example.invalid"))
        let tenant = try #require(RelayTenant(server: server))
        let membership = RelayMembership(tenant: tenant, app: nil)

        // In the order of the owned accounts. `Bojan` matches `bojan` because GitHub logins
        // are case-insensitive.
        #expect(membership.publishAccounts(repositories: publishRepositories, ownedAccounts: ownedAccounts) == ["bojan", "acme"])
        #expect(membership.publishAccounts(repositories: [], ownedAccounts: ownedAccounts).isEmpty)
    }

    @Test func aTenantRecordsTheOrganizationThatPublishesIt() throws {
        let suite = "relays-tests-\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let server = try #require(URL(string: "https://relay.example.invalid"))
        let fromAnOrganization = try #require(RelayTenant(server: server))
        let fromAPerson = try #require(RelayTenant(server: server))
        let byLink = try #require(RelayTenant(server: server))
        let relays = Relays(defaults: defaults, open: { _ in })

        relays.join(fromAnOrganization, organization: "acme")
        relays.join(fromAPerson)
        relays.join(byLink)
        func organization(of tenant: RelayTenant) -> String? { relays.memberships.first { $0.tenant == tenant }?.organization }
        #expect(organization(of: fromAnOrganization) == "acme")
        #expect(organization(of: fromAPerson) == nil)
        #expect(organization(of: byLink) == nil)

        // A link names no account. The tenant gets its organization once one publishes it,
        // and a person's account never gives it one.
        relays.found([
            PublishedRelay(account: "octo-org", isOrganization: true, tenant: byLink),
            PublishedRelay(account: "bojan", tenant: fromAPerson),
        ])
        #expect(organization(of: byLink) == "octo-org")
        #expect(organization(of: fromAPerson) == nil)
        #expect(Relays(defaults: defaults, open: { _ in }).memberships.first { $0.tenant == byLink }?.organization == "octo-org")
    }

    @Test func signingOutForgetsTheRelaysThatTheUserJoined() throws {
        let server = try #require(URL(string: "https://relay.example.invalid"))
        func membership(joinedBy login: String?) throws -> RelayMembership {
            RelayMembership(tenant: try #require(RelayTenant(server: server)), app: nil, joinedBy: login)
        }
        let monalisas = try membership(joinedBy: "monalisa")
        let octocats = try membership(joinedBy: "octocat")
        let unrecorded = try membership(joinedBy: nil)
        let all = [monalisas, octocats, unrecorded]
        func forgotten(_ login: String, stillSignedIn: [String]) -> [RelayMembership] {
            Relays.memberships(all, toForgetAfterSignOutOf: login, stillSignedIn: stillSignedIn)
        }

        #expect(forgotten("monalisa", stillSignedIn: ["octocat"]) == [monalisas])
        #expect(forgotten("hubot", stillSignedIn: ["monalisa", "octocat"]).isEmpty)
        // After the last sign-out, Hermes also forgets a relay with no recorded user, and a relay whose user was signed
        // out by GitHub earlier.
        #expect(forgotten("octocat", stillSignedIn: []) == all)
    }

    @Test func aNewMembershipRecordsTheCurrentUserAndAnOldMembershipStillLoads() throws {
        let suite = "relays-tests-\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let server = try #require(URL(string: "https://relay.example.invalid"))
        let saved = #"[{"tenant":{"server":"https://relay.example.invalid","id":"0123456789abcdef0123456789abcdef"}}]"#
        defaults.set(Data(saved.utf8), forKey: Relays.key)

        let relays = Relays(defaults: defaults, open: { _ in })
        relays.currentLogin = { "monalisa" }
        relays.join(try #require(RelayTenant(server: server)))

        #expect(Relays(defaults: defaults, open: { _ in }).memberships.map(\.joinedBy) == [nil, "monalisa"])
    }

    @Test func aBurstOfEventsLoadsOnceAndThenOnceMore() {
        var bursts = EventBursts()
        let key = ItemKey(repository: airway, number: 7)

        // The first event loads. The next two wait for that load, and another load is not held up.
        let loads = [
            bursts.shouldLoad(.record(key)), bursts.shouldLoad(.record(key)), bursts.shouldLoad(.record(key)),
            bursts.shouldLoad(.detail(key)),
        ]
        #expect(loads == [true, false, false, true])

        // One more load covers both.
        let again = bursts.loaded(.record(key))
        #expect(again)
        // No event came during the second load, so the burst is over and the next event loads at once.
        let over = bursts.loaded(.record(key))
        #expect(!over)
        let next = bursts.shouldLoad(.record(key))
        #expect(next)
    }

    @Test func eventsNameThePartOfAPullRequestTheyChange() {
        #expect(EventPart(event: "pull_request_review_comment") == .threads)
        #expect(EventPart(event: "pull_request_review_thread") == .threads)
        for name in ["check_run", "check_suite", "status"] {
            #expect(EventPart(event: name) == .checks)
        }
        #expect(EventPart(event: "pull_request") == nil)
        #expect(EventPart(event: "issue_comment") == nil)
    }

    @Test func onlyARepositoryEventReloadsTheRepositoryList() {
        #expect(reloadsRepositories(event: "repository"))
        for name in ["pull_request", "installation_repositories", "push", "issues"] {
            #expect(!reloadsRepositories(event: name))
        }
    }
}
