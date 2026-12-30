import Foundation
import GitHubKit
import TestSupport
import Testing
@testable import StateKit

@MainActor
struct NotificationChoicesTests {
    private let suite = "notification-choices-tests-\(UUID().uuidString)"
    private let defaults: UserDefaults
    private let store = GitHubStore(client: StubHTTP().client)

    init() throws {
        defaults = try #require(UserDefaults(suiteName: suite))
    }

    /// Replaces the pull requests in bojan's list with this one.
    private func list(_ pullRequest: PullRequest) {
        store.pullRequests[pullRequest.key] = pullRequest
        store.accounts["bojan", default: AccountLists()].openPullRequests = [pullRequest.key]
    }

    private func newStates(_ choices: NotificationChoices, viewer: String = "bojan", ignored: Set<RepositoryRef> = []) -> [StateReason] {
        choices.saveStates(of: "bojan", in: store, viewer: viewer, ignored: ignored).map(\.reason)
    }

    @Test func theChoicesSurviveARelaunch() {
        defer { defaults.removePersistentDomain(forName: suite) }
        let choices = NotificationChoices(defaults: defaults)
        #expect(choices.isOn == nil)
        #expect(Set(PushReason.allCases).subtracting(choices.reasons) == [.alert(.teamReviewRequested)])

        choices.isOn = false
        choices.reasons = [.alert(.mention), .state(.conflicts)]

        let relaunched = NotificationChoices(defaults: defaults)
        #expect(relaunched.isOn == false)
        #expect(relaunched.reasons == [.alert(.mention), .state(.conflicts)])
        #expect(relaunched.alertReasons == [.mention])
    }

    @Test func aStateIsComparedWithTheOneSavedBeforeARelaunch() {
        defer { defaults.removePersistentDomain(forName: suite) }
        list(pullRequest(1, checks: .pending, review: .approved))
        #expect(newStates(NotificationChoices(defaults: defaults)).isEmpty)

        list(pullRequest(1, review: .approved))
        let relaunched = NotificationChoices(defaults: defaults)
        #expect(newStates(relaunched) == [.readyToMerge])
        #expect(newStates(relaunched).isEmpty)

        // Another user's first comparison only saves the states.
        list(pullRequest(1, author: user("alice"), mergeable: .conflicting))
        #expect(newStates(relaunched, viewer: "alice").isEmpty)
    }

    @Test func anIgnoredRepositoryHasNoStates() {
        defer { defaults.removePersistentDomain(forName: suite) }
        let choices = NotificationChoices(defaults: defaults)
        list(pullRequest(1, checks: .pending, review: .approved))
        choices.saveStates(of: "bojan", in: store, viewer: "bojan", ignored: [])

        list(pullRequest(1, review: .approved))
        #expect(newStates(choices, ignored: [RepositoryRef(owner: "Bojan", name: "Airway")]).isEmpty)
    }
}
