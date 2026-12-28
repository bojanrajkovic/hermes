import Testing
@testable import GitHubKit

struct ArchiveDownloadTests {
    private static let wifi = NetworkConditions(isOnline: true, isExpensive: false, isConstrained: false)
    private static let cellular = NetworkConditions(isOnline: true, isExpensive: true, isConstrained: false)
    private static let lowDataWifi = NetworkConditions(isOnline: true, isExpensive: false, isConstrained: true)
    private static let lowDataCellular = NetworkConditions(isOnline: true, isExpensive: true, isConstrained: true)
    private static let offline = NetworkConditions(isOnline: false, isExpensive: false, isConstrained: false)

    @Test(arguments: [false, true])
    func wifiDownloadsWhateverTheSetting(allowsCellular: Bool) {
        #expect(ArchiveDownloadDecision(network: Self.wifi, allowsCellular: allowsCellular) == .download)
    }

    @Test func cellularAndAHotspotWaitUnlessTheSettingAllowsThem() {
        #expect(ArchiveDownloadDecision(network: Self.cellular, allowsCellular: false) == .wait(.cellular))
        #expect(ArchiveDownloadDecision(network: Self.cellular, allowsCellular: true) == .download)
    }

    @Test func lowDataModeWaitsUnlessTheSettingAllowsIt() {
        #expect(ArchiveDownloadDecision(network: Self.lowDataWifi, allowsCellular: false) == .wait(.lowDataMode))
        #expect(ArchiveDownloadDecision(network: Self.lowDataWifi, allowsCellular: true) == .download)
        // Cellular data is the reason that the sheet gives when both apply.
        #expect(ArchiveDownloadDecision(network: Self.lowDataCellular, allowsCellular: false) == .wait(.cellular))
    }

    @Test(arguments: [false, true])
    func anOfflineDeviceWaits(allowsCellular: Bool) {
        #expect(ArchiveDownloadDecision(network: Self.offline, allowsCellular: allowsCellular) == .wait(.offline))
    }
}
