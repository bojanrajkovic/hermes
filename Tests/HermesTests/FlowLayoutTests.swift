import CoreGraphics
import Testing
@testable import HermesUI

@Suite struct FlowLayoutTests {
    private func rows(_ widths: [CGFloat], fitting width: CGFloat) -> [[Int]] {
        FlowLayout.rows(widths: widths, fitting: width, spacing: 8)
    }

    @Test func addsSubviewsToARowWhileTheyFitWithTheirSpacing() {
        #expect(rows([40, 40, 40], fitting: 136) == [[0, 1, 2]])
        #expect(rows([40, 40, 40], fitting: 135) == [[0, 1], [2]])
        #expect(rows([], fitting: 100) == [])
    }

    @Test func putsASubviewWiderThanTheLayoutInItsOwnRow() {
        #expect(rows([40, 300, 40], fitting: 100) == [[0], [1], [2]])
    }
}
