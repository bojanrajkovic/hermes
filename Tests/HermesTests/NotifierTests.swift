import Foundation
import GitHubKit
import StateKit
import Testing
import UserNotifications
@testable import Hermes

@MainActor
struct NotifierTests {
    private let repository = RepositoryRef(owner: "acme", name: "api")

    @Test func aBannerShowsUnlessTheFrontWindowShowsTheItem() {
        let shown = ItemKey(repository: repository, number: 5)
        let other = ItemKey(repository: repository, number: 6)
        #expect(Notifier.presentation(of: shown, shown: .pullRequest(shown)) == [])
        #expect(Notifier.presentation(of: shown, shown: .issue(shown)) == [])
        #expect(Notifier.presentation(of: other, shown: .pullRequest(shown)).contains(.banner))
        #expect(Notifier.presentation(of: shown, shown: nil).contains(.banner))
    }

    @Test func aRelayIsAskedForReasonsOnlyWhileNotificationsAreOn() throws {
        let name = "hermes-tests-\(UUID())"
        let defaults = try #require(UserDefaults(suiteName: name))
        defer { defaults.removePersistentDomain(forName: name) }
        let store = AppStore(defaults: defaults)

        #expect(store.relays.reasons().isEmpty)
        store.notifier.turn(on: true)
        #expect(store.relays.reasons() == Set(AlertReason.allCases).subtracting([.teamReviewRequested]))
        store.notifier.turn(on: false)
        #expect(store.relays.reasons().isEmpty)
    }
}
