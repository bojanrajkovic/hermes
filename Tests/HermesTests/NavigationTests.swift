import Foundation
import HermesUI
import StateKit
import Testing
@testable import Hermes

@Suite struct SharedViewLogicTests {
    @Test(arguments: [
        (30.0, "now"), (5 * 60, "5m"), (3 * 3600, "3h"), (2 * 86400, "2d"), (20 * 86400, "2w"),
        (100 * 86400, "3mo"), (800 * 86400, "2y"),
    ] as [(Double, String)])
    func compactAges(seconds: Double, expected: String) {
        let now = Date(timeIntervalSince1970: 1_000_000_000)
        #expect(compactAge(of: now.addingTimeInterval(-seconds), now: now) == expected)
    }

    @Test func parsesHexColors() {
        #expect(RGB(hex: "ff0000") == RGB(red: 1, green: 0, blue: 0))
        #expect(RGB(hex: "#00FF00") == RGB(red: 0, green: 1, blue: 0))
        #expect(RGB(hex: "fff") == nil)
        #expect(RGB(hex: "zzzzzz") == nil)
    }

    @Test func labelTextReadsOnBothBackgrounds() throws {
        let navy = try #require(RGB(hex: "0e2a5c"))
        let yellow = try #require(RGB(hex: "fbca04"))

        #expect(navy.legible(onDark: true).luminance > 0.7)
        #expect(navy.legible(onDark: false) == navy)
        #expect(yellow.legible(onDark: false).luminance < 0.4)
        #expect(yellow.legible(onDark: true) == yellow)
    }
}
