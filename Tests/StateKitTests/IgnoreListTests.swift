import Foundation
import GitHubKit
import TestSupport
import Testing
@testable import StateKit

/// Stands in for iCloud's key-value store.
private final class FakeCloud: CloudStore {
    var values: [String: [Any]] = [:]
    private(set) var writes = 0

    func array(forKey key: String) -> [Any]? { values[key] }
    func set(_ array: [Any]?, forKey key: String) {
        values[key] = array
        writes += 1
    }
    func synchronize() -> Bool { true }
}

@Suite struct IgnoreListLaunchTests {
    @Test func aListInICloudReplacesTheLocalList() {
        #expect(IgnoreList.launchAction(local: [airway], cloud: [repairScripts]) == .take([repairScripts]))
    }

    @Test func anEmptyListInICloudReplacesTheLocalList() {
        #expect(IgnoreList.launchAction(local: [airway], cloud: []) == .take([]))
    }

    @Test func theLocalListIsUploadedWhenICloudHasNoList() {
        #expect(IgnoreList.launchAction(local: [airway], cloud: nil) == .upload)
    }

    @Test func nothingHappensWhenNeitherSideHasAList() {
        #expect(IgnoreList.launchAction(local: [], cloud: nil) == .nothing)
    }
}

@MainActor
@Suite final class IgnoreListTests {
    private let suite = "IgnoreListTests-\(UUID().uuidString)"
    private let defaults: UserDefaults
    private let cloud = FakeCloud()

    init() throws { defaults = try #require(UserDefaults(suiteName: suite)) }
    isolated deinit { defaults.removePersistentDomain(forName: suite) }

    /// The list that a launch without iCloud reads from the local settings.
    private var saved: Set<RepositoryRef> { IgnoreList(defaults: defaults, cloud: nil).repositories }

    /// Changes iCloud's list the way another device does.
    private func changeOnAnotherDevice(to names: [String]?) {
        cloud.values[IgnoreList.key] = names
        NotificationCenter.default.post(name: NSUbiquitousKeyValueStore.didChangeExternallyNotification, object: cloud)
    }

    @Test func aChangeIsSavedLocallyAndInICloud() {
        let list = IgnoreList(defaults: defaults, cloud: cloud)
        list.repositories = [repairScripts, airway]

        #expect(saved == [airway, repairScripts])
        #expect(cloud.values[IgnoreList.key] as? [String] == ["bojan/airway", "bojan/repair-scripts"])
    }

    @Test func removingTheLastRepositoryStoresAnEmptyListInICloud() {
        let list = IgnoreList(defaults: defaults, cloud: cloud)
        list.repositories = [airway]
        list.repositories.remove(airway)

        #expect(cloud.values[IgnoreList.key]?.isEmpty == true)
    }

    @Test func aLaunchSavesICloudsListLocally() {
        cloud.values[IgnoreList.key] = ["bojan/airway"]

        #expect(IgnoreList(defaults: defaults, cloud: cloud).repositories == [airway])
        #expect(saved == [airway])
        #expect(cloud.writes == 0)
    }

    @Test func aLaunchUploadsTheLocalListWhenICloudHasNoList() {
        IgnoreList(defaults: defaults, cloud: nil).repositories = [airway]
        _ = IgnoreList(defaults: defaults, cloud: cloud)

        #expect(cloud.values[IgnoreList.key] as? [String] == ["bojan/airway"])
    }

    @Test func aChangeOnAnotherDeviceReplacesTheListWithoutWritingItBack() {
        let list = IgnoreList(defaults: defaults, cloud: cloud)
        list.repositories = [airway]
        changeOnAnotherDevice(to: ["bojan/repair-scripts"])

        #expect(list.repositories == [repairScripts])
        #expect(saved == [repairScripts])
        #expect(cloud.writes == 1)
    }

    /// iCloud also posts `didChangeExternallyNotification` when the user signs out or switches to another Apple account.
    @Test func theLocalListIsUnchangedWhenICloudsListIsRemoved() {
        let list = IgnoreList(defaults: defaults, cloud: cloud)
        list.repositories = [airway]
        changeOnAnotherDevice(to: nil)

        #expect(list.repositories == [airway])
        #expect(saved == [airway])
    }
}
