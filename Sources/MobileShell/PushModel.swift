#if os(iOS)
import AccountsUI
import GitHubKit
import os
import StateKit
import UIKit
import UserNotifications

/// Stores the user's notification choices, registers the device with the relays, and handles the notifications
/// that arrive. One set of choices applies to every relay.
///
/// iOS passes a relay's alert to the notification extension, which writes the text. After a relay's silent push,
/// this model refreshes the lists and posts a notification for each state that became true.
@Observable @MainActor
public final class PushModel {
    /// The app's only instance. The app delegate passes iOS's calls to it.
    public static var shared: PushModel { AppModel.shared.push }

    /// iOS's setting for this app.
    enum Permission {
        case undetermined, denied, allowed
    }

    /// Nil until the app reads the setting.
    private(set) var permission: Permission?
    /// Whether the user wants notifications. Nil until they answer the app's question or use the switch.
    private(set) var isOn: Bool? {
        didSet { defaults.set(isOn, forKey: "notificationsOn") }
    }
    /// The reasons that the user wants notifications for. After a change, `Relays.updatePush()` sends them to the
    /// relays.
    var reasons: Set<PushReason> {
        didSet { defaults.set(reasons.map(\.code).sorted(), forKey: Self.reasonsKey) }
    }
    /// The page of the notification that the user tapped, as a `hermes://` link, until `RootView` opens it.
    var tappedPage: URL?

    /// Apple's token for the app on this device, in hex. The model saves it, so the first connection to a relay
    /// after a launch can include it.
    private var deviceToken: String? {
        didSet { defaults.set(deviceToken, forKey: "deviceToken") }
    }

    /// Returns the current user's state. Nil while nobody is signed in.
    @ObservationIgnored var user: () -> UserModel? = { nil }
    /// Saves the current user's lists, so the next launch loads only what changed since.
    @ObservationIgnored var saveSnapshot: () async -> Void = {}
    @ObservationIgnored private let accounts: AccountsModel
    @ObservationIgnored private let relays: Relays
    @ObservationIgnored private let ignoreList: IgnoreList
    @ObservationIgnored private let defaults: UserDefaults
    private static let reasonsKey = "notificationReasons"
    private static let log = Logger(subsystem: "com.coderinserepeat.hermes", category: "push")

    init(accounts: AccountsModel, relays: Relays, ignoreList: IgnoreList, defaults: UserDefaults = .standard) {
        self.accounts = accounts
        self.relays = relays
        self.ignoreList = ignoreList
        self.defaults = defaults
        isOn = defaults.object(forKey: "notificationsOn") as? Bool
        deviceToken = defaults.string(forKey: "deviceToken")
        let all = Set(PushReason.allCases)
        reasons = defaults.stringArray(forKey: Self.reasonsKey).map { codes in all.filter { codes.contains($0.code) } }
            ?? all.subtracting([.alert(.teamReviewRequested)])
        relays.push = { [weak self] in self?.registration }
    }

    // MARK: The user's choice

    /// Whether the app should ask the user about notifications. It asks once per device, after the first connection to
    /// a relay that sends them.
    var isAsking: Bool { isOn == nil && isAvailable }

    /// Whether any relay on this device sends notifications.
    var isAvailable: Bool { !relays.sendsNotifications.isEmpty }

    /// Turns notifications on or off. The first time that the user turns them on, iOS asks for permission.
    func turn(on isOn: Bool) {
        self.isOn = isOn
        guard isOn else { return }
        Task {
            do {
                try await UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .sound])
            } catch {
                Self.log.error("couldn't ask for permission: \(error, privacy: .public)")
            }
            await updatePermission()
        }
    }

    /// Reads iOS's setting, because the user can change it in Settings. If notifications are on and iOS allows
    /// them, asks Apple for the device token, which can change between launches.
    func updatePermission() async {
        guard !Demo.isOn else { return }
        permission = switch await UNUserNotificationCenter.current().notificationSettings().authorizationStatus {
        case .notDetermined: .undetermined
        case .denied: .denied
        default: .allowed
        }
        if isOn == true, permission == .allowed { UIApplication.shared.registerForRemoteNotifications() }
        relays.updatePush()
    }

    /// The teams of the current user, from the lists that have loaded.
    var teams: Set<Reviewer> {
        guard let store = user()?.github else { return [] }
        return store.accounts.keys.reduce(into: []) { $0.formUnion(store.attention(of: $1).teams) }
    }

    /// The repositories whose alerts the relay skips.
    var ignored: Set<RepositoryRef> { ignoreList.inForce }

    /// The registration that the app sends to each relay. Nil until the user turns notifications on and Apple
    /// sends a device token. After the user turns notifications off, it has an empty list of reasons, so the
    /// relay deletes what it stores about the device.
    private var registration: RelayPush? {
        guard let deviceToken else { return nil }
        #if DEBUG
        let environment = RelayPush.Environment.sandbox
        #else
        let environment = RelayPush.Environment.production
        #endif
        // While `permission` is nil, only the user's last choice decides.
        let isWanted = isOn == true && permission != .denied && !accounts.signIns.isEmpty
        // The relay uses the teams only for team review requests.
        let teams = isWanted && reasons.contains(.alert(.teamReviewRequested)) ? teams : []
        return RelayPush(
            deviceToken: deviceToken, environment: environment, teams: teams, reasons: isWanted ? reasons : [],
            ignored: isWanted ? ignored : []
        )
    }

    // MARK: Calls from iOS

    /// Saves the token that Apple sent for this device, and sends it to the relays.
    public func registered(deviceToken: Data) {
        let token = deviceToken.map { String(format: "%02x", $0) }.joined()
        if token != self.deviceToken { self.deviceToken = token }
        relays.updatePush()
    }

    public func registrationFailed(_ error: any Error) {
        Self.log.error("couldn't get a device token from Apple:\(error.localizedDescription, privacy: .public)")
    }

    /// Returns how to show a notification that arrives while the app is on screen: as a banner, unless the
    /// notification is about the pull request that the user is looking at. iOS plays a sound only for a
    /// notification that has a sound. Each alert from a relay has the default sound, and a notification
    /// about a state change is silent.
    public func presentation(of content: UNNotificationContent) -> UNNotificationPresentationOptions {
        if let item = content.item, let user = user(), item == user.open[user.shownTab] { return [] }
        return [.banner, .list, .sound]
    }

    /// Opens the page of a notification that the user tapped, as the user that the notification is for.
    public func open(_ content: UNNotificationContent) {
        if let hash = PushAlert.user(in: content.userInfo), let login = accounts.signIns.user(withHash: hash)?.login,
           login != accounts.currentLogin {
            accounts.show(login)
        }
        // `LinkRoute` sends a github.com link to the item on screen to the browser, and keeps a `hermes://` link in the app.
        tappedPage = content.page.flatMap(DeepLink.appURL(forGitHub:))
    }

    // MARK: States

    /// Refreshes the lists after a relay's silent push, and notifies about the states that became true.
    ///
    /// It refreshes only the current user's lists, because the app saves only those between launches.
    ///
    /// - Returns: Whether the push was for the current user.
    public func refresh(for userInfo: [AnyHashable: Any]) async -> Bool {
        guard let user = user(), let hash = PushAlert.user(in: userInfo),
              accounts.signIns.user(withHash: hash)?.login == user.login else { return false }
        let started = Date.now
        let store = user.github

        let owners = Set(store.accounts.keys).union([user.owner])
        await withTaskGroup(of: Void.self) { group in
            for owner in owners { group.addTask { await store.refresh(owner) } }
        }

        var posted = 0
        for owner in owners {
            // A failed refresh leaves the lists incomplete, and the next comparison would report the missing states as new.
            guard let lastRefresh = store.lists(of: owner).lastRefresh, lastRefresh >= started else { continue }
            let new = saveStates(of: owner, for: user)
            guard UIApplication.shared.applicationState == .background, isOn == true else { continue }
            for state in new {
                guard let pullRequest = store.pullRequest(state.key) else { continue }
                await post(NotificationText(state.reason, of: pullRequest), id: "\(state.key)/\(state.reason.rawValue)")
                posted += 1
            }
        }
        await saveSnapshot()

        let seconds = Date.now.timeIntervalSince(started)
        Self.log.notice("refreshed \(owners.count) owners after a silent push in \(seconds, format: .fixed(precision: 2)) s, and posted \(posted) notifications")
        return true
    }

    /// Saves the states of the selected owner's pull requests without a notification, because the user can see
    /// them in the Inbox.
    func saveShownStates() {
        guard !Demo.isOn, let user = user(), user.github.lists(of: user.owner).lastRefresh != nil else { return }
        saveStates(of: user.owner, for: user)
    }

    /// Compares the states of an owner's pull requests with the saved ones, and saves them.
    ///
    /// - Returns: The states that became true and whose switch is on.
    @discardableResult
    private func saveStates(of owner: String, for user: UserModel) -> [PullRequestState] {
        let key = Self.statesKey(of: user.login)
        var saved = defaults.data(forKey: key).flatMap { try? JSONDecoder().decode([String: Set<PullRequestState>].self, from: $0) } ?? [:]
        let ignored = user.ignoreList.inForce
        let changes = StateChanges(
            pullRequests: user.github.openPullRequests(of: owner).filter { !ignored.contains($0.repository) },
            viewer: user.login, signals: user.github.attention(of: owner), saved: saved[owner],
            reasons: Set(reasons.compactMap { if case .state(let reason) = $0 { reason } else { nil } }), now: .now
        )
        saved[owner] = changes.current
        defaults.set(try? JSONEncoder().encode(saved), forKey: key)
        return changes.new
    }

    /// Deletes the saved states of a user, because they include the names of repositories that the user can read.
    func forgetStates(of login: String) {
        defaults.removeObject(forKey: Self.statesKey(of: login))
    }

    /// The user defaults key of a dictionary that maps an owner's login to the states of the owner's pull requests.
    private static func statesKey(of login: String) -> String { "pullRequestStates.\(login)" }

    private func post(_ text: NotificationText, id: String) async {
        let content = UNMutableNotificationContent()
        content.show(text)
        do {
            try await UNUserNotificationCenter.current().add(UNNotificationRequest(identifier: id, content: content, trigger: nil))
        } catch {
            Self.log.error("couldn't post a notification: \(error, privacy: .public)")
        }
    }

    #if DEBUG
    /// Sets the permission and the switch for a screen of the demo.
    func fill(permission: Permission, isOn: Bool?) {
        self.permission = permission
        self.isOn = isOn
    }
    #endif
}
#endif
