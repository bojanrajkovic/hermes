import Foundation
import GitHubKit

/// The user's notification switches on this device, and the pull request states from the last refresh. After each
/// refresh, the app compares the new states with the saved ones. Both apps use this class.
@Observable @MainActor
public final class NotificationChoices {
    /// Whether the user wants notifications. Nil until they answer the app's question or use the switch.
    public var isOn: Bool? {
        didSet { defaults.set(isOn, forKey: "notificationsOn") }
    }
    /// The reasons whose switches are on.
    public var reasons: Set<PushReason> {
        didSet { defaults.set(reasons.map(\.code).sorted(), forKey: Self.reasonsKey) }
    }

    /// The reasons in `reasons` that a relay reports as soon as an event happens.
    public var alertReasons: Set<AlertReason> {
        Set(reasons.compactMap { if case .alert(let reason) = $0 { reason } else { nil } })
    }

    @ObservationIgnored private let defaults: UserDefaults
    private static let reasonsKey = "notificationReasons"

    public init(defaults: UserDefaults) {
        self.defaults = defaults
        isOn = defaults.object(forKey: "notificationsOn") as? Bool
        let all = Set(PushReason.allCases)
        reasons = defaults.stringArray(forKey: Self.reasonsKey).map { codes in all.filter { codes.contains($0.code) } }
            ?? all.subtracting([.alert(.teamReviewRequested)])
    }

    /// Compares the current states of an owner's pull requests with the saved ones, and then saves the current ones.
    ///
    /// - Parameters:
    ///   - store: The store that has the owner's lists.
    ///   - viewer: The login of the signed-in user. Each user has their own saved states.
    ///   - ignored: The repositories to leave out.
    /// - Returns: The states that became true and whose switch is on.
    @discardableResult
    public func saveStates(of owner: String, in store: GitHubStore, viewer: String, ignored: Set<RepositoryRef>) -> [PullRequestState] {
        let key = Self.statesKey(of: viewer)
        var saved = defaults.data(forKey: key).flatMap { try? JSONDecoder().decode([String: Set<PullRequestState>].self, from: $0) } ?? [:]
        let changes = StateChanges(
            pullRequests: store.openPullRequests(of: owner).filter { !$0.repository.isOne(of: ignored) },
            viewer: viewer, signals: store.attention(of: owner), saved: saved[owner],
            reasons: Set(reasons.compactMap { if case .state(let reason) = $0 { reason } else { nil } }), now: .now
        )
        saved[owner] = changes.current
        defaults.set(try? JSONEncoder().encode(saved), forKey: key)
        return changes.new
    }

    /// Deletes the saved states of a user, because they include the names of repositories that the user can read.
    public func forgetStates(of login: String) {
        defaults.removeObject(forKey: Self.statesKey(of: login))
    }

    /// The user defaults key of a dictionary that maps an owner's login to the states of the owner's pull requests.
    private static func statesKey(of login: String) -> String { "pullRequestStates.\(login)" }
}
