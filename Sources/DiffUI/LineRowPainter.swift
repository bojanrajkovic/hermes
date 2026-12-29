import DiffKit
import HermesUI
import SwiftUI

/// The line numbers and the code of one side of a code-line row, ready to draw.
typealias LineText = (gutter: NSAttributedString, code: NSAttributedString)

/// Draws the parts of a code-line row that the Mac's table cell and the iOS collection view
/// cell both show: the row's tints, each side's line numbers and code, and a line's comment badge.
///
/// The text is drawn with the string drawing options SwiftUI uses for a `Text`, so it wraps
/// and measures the same. Call the drawing methods while a graphics context is current, with
/// its origin at the top left.
@MainActor
enum LineRowPainter {
    /// The room for the symbol in a line's comment badge.
    static let badgeIconWidth: CGFloat = 12
    /// Inside a badge, before its symbol and after its count.
    static let badgePadding: CGFloat = 5
    /// Between a badge's symbol and its count.
    static let badgeGap: CGFloat = 4
    /// From a badge to the end of its row.
    static let badgeInset: CGFloat = 6

    // MARK: Text

    /// A line's styled text in the code font, with its syntax colors and intraline emphasis.
    static func codeString(_ text: AttributedString, metrics: DiffMetrics) -> NSAttributedString {
        let result = NSMutableAttributedString(
            string: String(text.characters), attributes: [.font: metrics.codeFont, .foregroundColor: PlatformColor.text]
        )
        var location = 0
        for run in text.runs {
            let length = String(text[run.range].characters).utf16.count
            let range = NSRange(location: location, length: length)
            location += length
            if let color = run[AttributeScopes.SwiftUIAttributes.ForegroundColorAttribute.self] {
                result.addAttribute(.foregroundColor, value: PlatformColor(color), range: range)
            }
            if let color = run[AttributeScopes.SwiftUIAttributes.BackgroundColorAttribute.self] {
                result.addAttribute(.backgroundColor, value: PlatformColor(color), range: range)
            }
        }
        return result
    }

    /// The text of each side. `nil` for the half of a split row that has no line.
    static func texts(of sides: [LineSide], metrics: DiffMetrics) -> [LineText?] {
        sides.map { side in
            guard let cell = side.cell else { return nil }
            let gutter = NSAttributedString(
                string: side.gutter, attributes: [.font: metrics.codeFont, .foregroundColor: PlatformColor.secondaryText]
            )
            return (gutter, codeString(cell.text, metrics: metrics))
        }
    }

    // MARK: Drawing

    static func fill(_ color: PlatformColor, _ rect: CGRect) {
        color.setFill()
        #if os(macOS)
        rect.fill(using: .sourceOver)
        #else
        UIRectFillUsingBlendMode(rect, .normal)
        #endif
    }

    /// Tints the sides of a row `height` tall: green or red behind an added or deleted line, a
    /// darker band behind its line numbers, and gray behind the half of a split row that has
    /// no line. A row of context lines has no tint.
    static func drawTints(of row: DiffRow, sides: [LineSide], height: CGFloat) {
        guard !row.cells.allSatisfy({ $0.line.kind == .context }) else { return }
        for side in sides {
            let rect = CGRect(x: side.x, y: 0, width: side.width, height: height)
            guard let kind = side.cell?.line.kind else {
                fill(PlatformColor(Color.primary.opacity(0.04)), rect)
                continue
            }
            guard kind != .context else { continue }
            fill(PlatformColor(DiffColors.row(kind)), rect)
            fill(PlatformColor(DiffColors.gutter(kind)), CGRect(x: side.x, y: 0, width: side.gutterWidth, height: height))
        }
    }

    /// Draws a side's line numbers and code, and the "No newline at end of file" note under
    /// a line that has no newline.
    ///
    /// - Parameter scale: The context's pixels per point. Text starts on a whole pixel, as
    ///   SwiftUI places it, and the gutter's width is a fraction of a point.
    static func drawText(_ text: LineText, of line: DiffLine, side: LineSide, metrics: DiffMetrics, scale: CGFloat, isDark: Bool) {
        func snapped(_ x: CGFloat) -> CGFloat { (x * scale).rounded() / scale }
        let top = DiffMetrics.rowPadding

        // SwiftUI sizes a `Text` to whole pixels and right-aligns that box.
        let gutterWidth = (text.gutter.size().width * scale).rounded(.up) / scale
        text.gutter.draw(
            with: CGRect(x: snapped(side.codeX - gutterWidth), y: top, width: gutterWidth, height: metrics.lineHeight),
            options: .usesLineFragmentOrigin, context: nil
        )
        let height = codeHeight(line, width: side.codeWidth, metrics: metrics)
        let codeX = snapped(side.codeX)
        text.code.draw(
            with: CGRect(x: codeX, y: top, width: side.codeWidth, height: height), options: .usesLineFragmentOrigin, context: nil
        )

        if line.ending == .none, let note = NoNewlineNote.image(isDark: isDark, scale: scale) {
            let rect = CGRect(origin: CGPoint(x: codeX, y: top + height + NoNewlineNote.spacing), size: NoNewlineNote.size)
            #if os(macOS)
            note.draw(in: rect, from: .zero, operation: .sourceOver, fraction: 1, respectFlipped: true, hints: nil)
            #else
            note.draw(in: rect)
            #endif
        }
    }

    // MARK: Comment badge

    /// The capsule a line's comment badge is drawn in: the trailing end of its side.
    static func badgeRect(of badge: LineBadge, side: LineSide, metrics: DiffMetrics) -> CGRect {
        badgeRect(of: badge, rowWidth: side.x + side.width, metrics: metrics)
    }

    /// Returns the frame of a line's comment badge, at the trailing end of a row that is `rowWidth` points wide.
    static func badgeRect(of badge: LineBadge, rowWidth: CGFloat, metrics: DiffMetrics) -> CGRect {
        let width = badgeWidth(badge, metrics: metrics)
        return CGRect(
            x: rowWidth - width - badgeInset, y: DiffMetrics.rowPadding, width: width, height: metrics.lineHeight
        ).integral
    }

    /// The room at the end of a side that a badge and the space on both sides of it take.
    static func badgeRoom(of badge: LineBadge, metrics: DiffMetrics) -> CGFloat {
        (badgeWidth(badge, metrics: metrics) + 2 * badgeInset).rounded(.up)
    }

    private static func badgeWidth(_ badge: LineBadge, metrics: DiffMetrics) -> CGFloat {
        let count = badge.count > 0 ? badgeCount(badge, metrics: metrics).size().width + badgeGap : 0
        return badgeIconWidth + count + 2 * badgePadding
    }

    private static func badgeCount(_ badge: LineBadge, metrics: DiffMetrics) -> NSAttributedString {
        let font = PlatformFont.systemFont(ofSize: metrics.codeFont.pointSize - 1, weight: .semibold)
        return NSAttributedString(string: String(badge.count), attributes: [.font: font, .foregroundColor: PlatformColor.white])
    }

    static func drawBadge(_ badge: LineBadge, in rect: CGRect, metrics: DiffMetrics) {
        let color: PlatformColor = switch badge.style {
        case .open: .accent
        case .resolved: .systemGray
        case .draft: .systemOrange
        }
        color.setFill()
        #if os(macOS)
        NSBezierPath(roundedRect: rect, xRadius: rect.height / 2, yRadius: rect.height / 2).fill()
        #else
        UIBezierPath(roundedRect: rect, cornerRadius: rect.height / 2).fill()
        #endif

        let name = badge.count == 0 ? "pencil" : badge.style == .resolved ? "checkmark" : "bubble.left.fill"
        if let image = symbol(name, pointSize: metrics.codeFont.pointSize - 2) {
            let size = image.size
            let symbolRect = CGRect(
                x: rect.minX + badgePadding + (badgeIconWidth - size.width) / 2, y: rect.midY - size.height / 2,
                width: size.width, height: size.height
            )
            #if os(macOS)
            image.draw(in: symbolRect, from: .zero, operation: .sourceOver, fraction: 1, respectFlipped: true, hints: nil)
            #else
            image.draw(in: symbolRect)
            #endif
        }
        if badge.count > 0 {
            let count = badgeCount(badge, metrics: metrics)
            let size = count.size()
            count.draw(at: CGPoint(x: rect.minX + badgePadding + badgeIconWidth + badgeGap, y: rect.midY - size.height / 2))
        }
    }

    #if os(iOS)
    /// Draws a tinted box behind a marked identifier, on each line that it wraps onto.
    ///
    /// - Parameters:
    ///   - range: The identifier's UTF-16 offsets in `source`.
    ///   - source: The line's own text.
    ///   - origin: Where the row draws the code.
    static func drawMark(of range: Range<Int>, in source: String, layout: CodeLayout, at origin: CGPoint) {
        for rect in layout.rects(of: NSRange(displayRange(of: range, in: source))) {
            let box = UIBezierPath(roundedRect: rect.offsetBy(dx: origin.x, dy: origin.y).insetBy(dx: -2, dy: 0), cornerRadius: 3)
            UIColor.tintColor.withAlphaComponent(0.22).setFill()
            box.fill()
            UIColor.tintColor.setStroke()
            box.stroke()
        }
    }

    /// The diameter of the dot on the badge of a line that has new comments.
    private static let newDotSize: CGFloat = 6

    /// Draws a red dot, with a ring in the row's color, on the top trailing corner of a badge.
    static func drawNewDot(onBadgeIn rect: CGRect) {
        let dot = CGRect(x: rect.maxX - newDotSize / 2 - 1, y: rect.minY, width: newDotSize, height: newDotSize)
        UIColor.systemBackground.setFill()
        UIBezierPath(ovalIn: dot.insetBy(dx: -1, dy: -1)).fill()
        UIColor.systemRed.setFill()
        UIBezierPath(ovalIn: dot).fill()
    }
    #endif

    /// A white, semibold SF Symbol.
    private static func symbol(_ name: String, pointSize: CGFloat) -> PlatformImage? {
        #if os(macOS)
        let configuration = NSImage.SymbolConfiguration(pointSize: pointSize, weight: .semibold)
            .applying(NSImage.SymbolConfiguration(paletteColors: [.white]))
        return NSImage(systemSymbolName: name, accessibilityDescription: nil)?.withSymbolConfiguration(configuration)
        #else
        UIImage(systemName: name, withConfiguration: UIImage.SymbolConfiguration(pointSize: pointSize, weight: .semibold))?
            .withTintColor(.white, renderingMode: .alwaysOriginal)
        #endif
    }
}
