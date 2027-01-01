import HermesUI
import SwiftUI

/// The code font's size, and the user defaults keys of the diff's settings. The Mac stores the size
/// and the layout. iOS stores one layout for a narrow screen and one for a wide screen. On iOS, the
/// size follows the system's text size.
enum DiffDefaults {
    #if os(macOS)
    static let layoutKey = "DiffUI.layout"
    static let fontSizeKey = "DiffUI.codeFontSize"
    static let fontSize = 12.0
    #else
    static let narrowLayoutKey = "DiffUI.narrowLayout"
    static let wideLayoutKey = "DiffUI.wideLayout"
    static var fontSize: Double { Theme.codeFontSize }
    #endif
    static let fontSizeRange = 9.0...24.0
}

/// Sizes that follow the code font size.
struct DiffMetrics: Equatable {
    let font: Font
    /// The same font, for the code lines that a cell draws itself.
    let codeFont: PlatformFont
    /// The advance of one character of the code font.
    let characterWidth: CGFloat
    /// The height of one line of code. String drawing without font leading gives the height SwiftUI gives a `Text`.
    let lineHeight: CGFloat
    static let gutterPadding: CGFloat = 8
    static let rowPadding: CGFloat = 1
    /// The width of the bar beside each added or changed line on the iOS whole-file page, and of the
    /// bar on the edge of a card in the split layout.
    static let changeBarWidth: CGFloat = 3
    static let headerPaddingHorizontal: CGFloat = 10
    static let headerPaddingVertical: CGFloat = 6
    static let fileSpacing: CGFloat = 14
    /// The height of the bars above the file list and the diff, so their bottom edges line up.
    static let barHeight: CGFloat = 34
    static let hunkPadding: CGFloat = 3
    /// The height of a file header. The table uses it until it has measured the row.
    static let headerHeight: CGFloat = 29
    static let listMinWidth: CGFloat = 420
    static let listMinHeight: CGFloat = 160
    static let paneMinHeight: CGFloat = 220
    static let paneIdealHeight: CGFloat = 320
    static let renderedMinHeight: CGFloat = 120
    static let definitionPopoverSize = CGSize(width: 640, height: 360)

    init(fontSize: Double = DiffDefaults.fontSize) {
        let size = min(max(fontSize, DiffDefaults.fontSizeRange.lowerBound), DiffDefaults.fontSizeRange.upperBound)
        let font = PlatformFont.monospacedSystemFont(ofSize: size, weight: .regular)
        self.font = Font(font)
        codeFont = font
        #if os(macOS)
        characterWidth = font.maximumAdvancement.width
        #else
        characterWidth = NSAttributedString(string: "0", attributes: [.font: font]).size().width
        #endif
        lineHeight = NSAttributedString(string: "x", attributes: [.font: font])
            .boundingRect(with: CGSize(width: 1_000, height: 1_000), options: .usesLineFragmentOrigin, context: nil).height.rounded(.up)
    }

    /// The width of a gutter that shows `columns` line numbers of up to `digits` digits each.
    func gutterWidth(digits: Int, columns: Int) -> CGFloat {
        // One character of padding on each side.
        CGFloat(digits * columns + columns + 1) * characterWidth
    }

    /// The width of the `+` / `−` column.
    var markerWidth: CGFloat { characterWidth * 2 }
}

extension EnvironmentValues {
    @Entry var diffMetrics = DiffMetrics()
}

#if os(macOS)
extension FocusedValues {
    /// The diff on screen in the focused window, for ``DiffCommands``.
    @Entry var diffModel: DiffModel?
}
#endif
