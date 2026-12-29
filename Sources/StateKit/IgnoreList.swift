import Foundation
import GitHubKit

/// The methods of `NSUbiquitousKeyValueStore` that `IgnoreList` calls. Tests pass a fake store.
public protocol CloudStore: AnyObject {
    func array(forKey key: String) -> [Any]?
    func set(_ array: [Any]?, forKey key: String)
    @discardableResult func synchronize() -> Bool
}

extension NSUbiquitousKeyValueStore: CloudStore {}

/// The repositories that the user ignores. Hermes leaves them out of every list.
///
/// `IgnoreList` saves the list in the app's local settings and copies it to iCloud, which sends it to
/// Hermes on the user's other devices. If two devices change the list, the last write wins. In a build
/// without the iCloud entitlement, `NSUbiquitousKeyValueStore` returns nil and discards writes, so the
/// app uses only the local list.
@Observable @MainActor
public final class IgnoreList {
    /// The key of the list in the local settings and in iCloud. Its value is an array of `owner/name` strings.
    nonisolated static let key = "ignoredRepositories"

    /// The user's list. The setter saves the list locally and in iCloud.
    public var repositories: Set<RepositoryRef> {
        get { local }
        set {
            local = newValue
            upload()
        }
    }

    /// The repositories that the app hides. The set is empty when the app was launched with `HERMES_SHOW_IGNORED=1`.
    public var inForce: Set<RepositoryRef> {
        ProcessInfo.processInfo.environment["HERMES_SHOW_IGNORED"] == "1" ? [] : repositories
    }

    /// The list as saved on this device.
    private var local: Set<RepositoryRef> {
        didSet { defaults.set(Self.names(local), forKey: Self.key) }
    }
    private let defaults: UserDefaults
    private let cloud: (any CloudStore)?

    /// - Parameter cloud: iCloud's store, or nil to keep the list on this device.
    public init(defaults: UserDefaults, cloud: (any CloudStore)?) {
        self.defaults = defaults
        self.cloud = cloud
        local = Self.repositories(defaults.array(forKey: Self.key)) ?? []
        guard let cloud else { return }

        NotificationCenter.default.addObserver(
            forName: NSUbiquitousKeyValueStore.didChangeExternallyNotification, object: cloud, queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated { self?.takeCloudList() }
        }
        cloud.synchronize()
        switch Self.launchAction(local: local, cloud: cloudList) {
        case .take(let list): local = list
        case .upload: upload()
        case .nothing: break
        }
    }

    /// What `IgnoreList` does at launch with the local list and iCloud's list.
    public enum LaunchAction: Equatable, Sendable {
        /// Replace the local list with iCloud's.
        case take(Set<RepositoryRef>)
        /// Copy the local list to iCloud.
        case upload
        case nothing
    }

    /// Decides what to do with the two lists at launch. iCloud's list replaces the local list even
    /// when iCloud's is empty, because an empty list means that the user removed every repository.
    /// - Parameter cloud: Nil when iCloud has no list.
    public nonisolated static func launchAction(local: Set<RepositoryRef>, cloud: Set<RepositoryRef>?) -> LaunchAction {
        if let cloud { return .take(cloud) }
        return local.isEmpty ? .nothing : .upload
    }

    private var cloudList: Set<RepositoryRef>? { Self.repositories(cloud?.array(forKey: Self.key)) }

    /// Replaces the local list with iCloud's. If iCloud has no list, for example after the
    /// user signs out of iCloud, the local list doesn't change.
    private func takeCloudList() {
        if let list = cloudList { local = list }
    }

    private func upload() { cloud?.set(Self.names(local), forKey: Self.key) }

    private static func names(_ repositories: Set<RepositoryRef>) -> [String] { repositories.map(\.description).sorted() }

    /// Converts saved `owner/name` strings to repositories. Returns nil when `saved` isn't an array of strings.
    private static func repositories(_ saved: [Any]?) -> Set<RepositoryRef>? {
        guard let names = saved as? [String] else { return nil }
        return Set(names.compactMap { name in
            let parts = name.split(separator: "/", maxSplits: 1).map(String.init)
            return parts.count == 2 ? RepositoryRef(owner: parts[0], name: parts[1]) : nil
        })
    }
}

extension GitHubStore {
    /// Every repository that Hermes has loaded in any account, sorted by name. The user picks the
    /// repositories to ignore from this list.
    public var knownRepositories: [RepositoryRef] {
        Set(repositories.keys).union(pullRequests.keys.map(\.repository))
            .sorted { $0.description.localizedStandardCompare($1.description) == .orderedAscending }
    }
}
