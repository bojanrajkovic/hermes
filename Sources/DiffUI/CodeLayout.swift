import DiffKit
import SwiftUI
import SyntaxKit

/// Where an identifier's characters are in a line's displayed text, in which
/// every tab of the source has become four spaces.
///
/// - Parameter range: UTF-16 offsets in `source`.
func displayRange(of range: Range<Int>, in source: String) -> Range<Int> {
    let units = Array(source.utf16)
    let tab: UInt16 = 9
    func shift(_ offset: Int) -> Int { offset + 3 * units.prefix(offset).count { $0 == tab } }
    return shift(range.lowerBound)..<shift(range.upperBound)
}

/// One line's code laid out by TextKit as a code-line row draws it, for finding the
/// character at a point and where a range of characters is drawn. The Mac's table cell and
/// the iOS collection view cell both use it.
///
/// Its points and rects are relative to where the row draws the code: `LineSide.codeX`
/// across, and `DiffMetrics.rowPadding` down.
@MainActor
struct CodeLayout {
    /// The width that the code wraps at.
    let width: CGFloat
    private let storage: NSTextStorage
    private let manager = NSLayoutManager()
    private let container: NSTextContainer

    /// - Parameter code: The line's displayed text in the code font, from `LineRowPainter.codeString`.
    init(_ code: NSAttributedString, width: CGFloat, metrics: DiffMetrics) {
        self.width = width
        storage = NSTextStorage(attributedString: code)
        // As the string drawing that draws the line: its line height, no font leading, no padding at
        // the sides. At some font sizes a layout manager's own line is a point shorter.
        let paragraph = NSMutableParagraphStyle()
        paragraph.minimumLineHeight = metrics.lineHeight
        paragraph.maximumLineHeight = metrics.lineHeight
        storage.addAttribute(.paragraphStyle, value: paragraph, range: NSRange(location: 0, length: storage.length))
        manager.usesFontLeading = false
        container = NSTextContainer(size: CGSize(width: width, height: .greatestFiniteMagnitude))
        container.lineFragmentPadding = 0
        manager.addTextContainer(container)
        storage.addLayoutManager(manager)
    }

    /// Returns the UTF-16 offset, in the displayed text, of the character drawn at `point`.
    /// Returns nil when the point isn't on a character, such as past the end of the line.
    func offset(at point: CGPoint) -> Int? {
        guard manager.numberOfGlyphs > 0 else { return nil }
        let glyph = manager.glyphIndex(for: point, in: container)
        guard manager.boundingRect(forGlyphRange: NSRange(location: glyph, length: 1), in: container).contains(point) else { return nil }
        return manager.characterIndexForGlyph(at: glyph)
    }

    /// Computes the rects where a range of the displayed text is drawn: one rect for each line
    /// that the range wraps onto.
    func rects(of range: NSRange) -> [CGRect] {
        var rects: [CGRect] = []
        let glyphs = manager.glyphRange(forCharacterRange: range, actualCharacterRange: nil)
        manager.enumerateEnclosingRects(
            forGlyphRange: glyphs, withinSelectedGlyphRange: NSRange(location: NSNotFound, length: 0), in: container
        ) { rect, _ in
            rects.append(rect)
        }
        return rects
    }

    /// Finds the identifier of `line` that is drawn at `point`. Returns nil when the point isn't on an identifier.
    ///
    /// - Parameter identifiers: The line's identifiers, with ranges in the line's own text.
    func identifier(at point: CGPoint, of line: DiffLine, among identifiers: [Identifier]) -> Identifier? {
        guard let offset = offset(at: point) else { return nil }
        return identifiers.first { displayRange(of: $0.range, in: line.text).contains(offset) }
    }
}
