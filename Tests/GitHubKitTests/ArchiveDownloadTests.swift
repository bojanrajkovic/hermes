import Foundation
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

    @Test(arguments: [(6_227, true), (99_999, true), (100_000, false), (2_500_000, false), (nil, false)] as [(Int?, Bool)])
    func aRepositoryDownloadsEarlyOnlyWhenItsReportedSizeIsUnderTheLimit(diskUsage: Int?, expected: Bool) throws {
        let ref = RepositoryRef(owner: "monalisa", name: "hermes")
        let url = try #require(URL(string: "https://github.com/monalisa/hermes"))
        let repository = Repository(ref: ref, url: url, isPrivate: false, openIssueCount: 0, diskUsage: diskUsage)

        #expect(repository.downloadsArchiveEarly == expected)
    }

    @Test func aRepositoryDecodesWithOrWithoutASize() throws {
        let json = #"{"name":"hermes","owner":{"login":"monalisa"},"url":"https://github.com/monalisa/hermes","isPrivate":false,"issues":{"totalCount":0}"#
        let sized = try JSONDecoder().decode(Repository.self, from: Data((json + #","diskUsage":6227}"#).utf8))
        let unsized = try JSONDecoder().decode(Repository.self, from: Data((json + "}").utf8))

        #expect(sized.diskUsage == 6_227)
        #expect(unsized.diskUsage == nil)
    }
}
