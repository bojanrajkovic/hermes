import AppKit
import GitHubKit
import os
import StateKit
import UserNotifications

/// Posts the Mac's notifications while Hermes runs: one for each event that a relay sends with a reason, and
/// one for each pull request state that became true. `plans/notifications.md` describes both.
@Observable @MainActor
final class Notifier {
    let choices: NotificationChoices
    /// Whether the user turned notifications off for Hermes in System Settings. False until Hermes reads the setting.
    private(set) var isDenied = false

    @ObservationIgnored private let relays: Relays
    @ObservationIgnored private let github: GitHubStore
    @ObservationIgnored private let ignoreList: IgnoreList
    @ObservationIgnored private let canPost: Bool
    private static let log = Logger(subsystem: "com.coderinserepeat.hermes", category: "notifications")

    /// - Parameter canPost: Whether to post notifications and ask for permission. Tests and snapshots pass false,
    ///   because `UNUserNotificationCenter.current()` crashes outside an app bundle.
    init(relays: Relays, github: GitHubStore, ignoreList: IgnoreList, defaults: UserDefaults, canPost: Bool) {
        choices = NotificationChoices(defaults: defaults)
        self.relays = relays
        self.github = github
        self.ignoreList = ignoreList
        self.canPost = canPost
        relays.reasons = { [weak self] in self?.wantedReasons ?? [] }
    }

    // MARK: The user's choice

    /// Whether any relay that this Mac uses can send reasons.
    var isAvailable: Bool { !relays.namesReasons.isEmpty }

    /// Whether Hermes should ask the user about notifications. It asks once, after the first connection to a relay
    /// that can send reasons.
    var isAsking: Bool { choices.isOn == nil && isAvailable }

    /// The reasons that Hermes asks each relay to send with events. Empty while notifications are off.
    var wantedReasons: Set<AlertReason> { choices.isOn == true && !isDenied ? choices.alertReasons : [] }

    /// Turns notifications on or off. The first time that the user turns them on, macOS asks for permission.
    func turn(on isOn: Bool) {
        choices.isOn = isOn
        guard isOn, canPost else { return }
        Task {
            do {
                try await UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .sound])
            } catch {
                Self.log.error("couldn't ask for permission: \(error, privacy: .public)")
            }
            await updatePermission()
        }
    }

    /// Reads whether the user turned notifications off for Hermes in System Settings.
    func updatePermission() async {
        guard canPost else { return }
        isDenied = await UNUserNotificationCenter.current().notificationSettings().authorizationStatus == .denied
    }

    /// Reconnects the relays each time `wantedReasons` changes. Runs until its task is cancelled.
    func keepRelaysUpdated() async {
        for await _ in Observations({ self.wantedReasons }) { relays.updateNotifications() }
    }

    // MARK: Posting

    /// Posts a notification for an event that has a reason, if that reason's switch is on and the user doesn't
    /// ignore the repository.
    func received(_ event: RelayEvent) {
        guard canPost, let notification = event.notification,
              notification.isWanted(reasons: wantedReasons, teams: github.viewerTeams),
              !event.happened(in: ignoreList.inForce) else { return }
        Task {
            do {
                let text = try await NotificationText.load(for: notification.alert, client: github.client)
                try await UNUserNotificationCenter.current().post(text, id: event.delivery, sound: .default)
            } catch {
                Self.log.error("couldn't post a notification for \(event.name, privacy: .public): \(describe(error), privacy: .public)")
            }
        }
    }

    /// Compares each account's pull request states with the saved ones after every refresh that succeeds. Runs
    /// until its task is cancelled.
    func watchStates() async {
        var compared: [String: Date] = [:]
        for await refreshes in Observations({ self.github.accounts.compactMapValues(\.lastRefresh) }) {
            for (login, date) in refreshes where compared[login] != date {
                compared[login] = date
                await compareStates(of: login)
            }
        }
    }

    /// Saves the states of an account's pull requests, and posts a notification for each new one. While Hermes is
    /// the active app, it saves the states without posting, because the user can see the Inbox.
    private func compareStates(of login: String) async {
        guard let viewer = github.viewer else { return }
        let new = choices.saveStates(of: login, in: github, viewer: viewer, ignored: ignoreList.inForce)
        guard canPost, choices.isOn == true, isAvailable, !NSApp.isActive else { return }
        for state in new {
            guard let pullRequest = github.pullRequest(state.key) else { continue }
            do {
                try await UNUserNotificationCenter.current().post(NotificationText(state.reason, of: pullRequest), id: state.notificationID)
            } catch {
                Self.log.error("couldn't post a notification: \(error, privacy: .public)")
            }
        }
    }

    /// Returns the presentation options for a notification that arrives while Hermes is the active app. It shows as a
    /// banner unless the front window shows its pull request or issue. `.sound` has no effect on a silent notification.
    ///
    /// - Parameter shown: What the front window shows.
    static func presentation(of item: ItemKey?, shown: Destination?) -> UNNotificationPresentationOptions {
        switch shown {
        case .pullRequest(let key) where key == item, .issue(let key) where key == item: []
        default: [.banner, .list, .sound]
        }
    }
}
