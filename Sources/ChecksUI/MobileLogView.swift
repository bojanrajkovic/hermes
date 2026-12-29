#if os(iOS)
import CoreTransferable
import HermesUI
import SwiftUI

/// Shows a log on iOS, with Find and a menu of view options in the page's toolbar.
struct LogView: View {
    @Bindable var model: LogViewModel
    /// How many times the user tapped Find in Log. Each tap shows the find bar.
    @State private var findCount = 0
    @Environment(\.dynamicTypeSize) private var typeSize

    var body: some View {
        LogTextView(
            model: model, rendered: model.rendered, wrapsLines: model.wrapsLines, matches: model.matches,
            currentMatch: model.currentMatch, focus: model.focus, findCount: findCount
        )
        // The log scrolls under the tab bar and the home indicator.
        .ignoresSafeArea(.container, edges: .bottom)
        .task(id: model.query) { await model.search() }
        .onChange(of: typeSize) { model.render() }
        .toolbar {
            ToolbarItemGroup(placement: .topBarTrailing) {
                Button("Find in Log", systemImage: "magnifyingglass") { findCount += 1 }
                Menu("Log Options", systemImage: "ellipsis") {
                    Toggle("Wrap Lines", systemImage: "arrow.turn.down.left", isOn: $model.wrapsLines)
                    Toggle("Show Timestamps", systemImage: "clock", isOn: $model.showTimestamps)
                    Button(
                        model.allExpanded ? "Collapse All Groups" : "Expand All Groups",
                        systemImage: model.allExpanded
                            ? "arrow.down.and.line.horizontal.and.arrow.up" : "arrow.up.and.line.horizontal.and.arrow.down"
                    ) { model.setAllExpanded(!model.allExpanded) }
                        .disabled(model.document.sections.isEmpty)
                    ShareLink(
                        "Share Log", item: SharedLog(document: model.document, showTimestamps: model.showTimestamps),
                        preview: SharePreview("Job log")
                    )
                }
            }
        }
    }
}

/// The whole log as plain text. The text is built only when the user shares it.
private struct SharedLog: Transferable {
    let document: LogDocument
    let showTimestamps: Bool

    static var transferRepresentation: some TransferRepresentation {
        ProxyRepresentation { LogRenderer.plainText($0.document, showTimestamps: $0.showTimestamps) }
    }
}

/// Shows the log's text. It uses a `UITextView` instead of a SwiftUI stack because a log can have
/// 50,000 lines or more, and TextKit doesn't have to lay them all out at once.
private struct LogTextView: UIViewRepresentable {
    let model: LogViewModel
    let rendered: RenderedLog
    let wrapsLines: Bool
    let matches: [LogMatch]
    let currentMatch: Int?
    let focus: LogFocus?
    let findCount: Int

    func makeCoordinator() -> Coordinator { Coordinator(model: model) }
    func makeUIView(context: Context) -> LogScrollView { context.coordinator.scrollView }
    func updateUIView(_ scrollView: LogScrollView, context: Context) { context.coordinator.update(self) }

    @MainActor
    final class Coordinator: NSObject, UIGestureRecognizerDelegate, @MainActor UIFindInteractionDelegate {
        let scrollView = LogScrollView()
        private var textView: LogUITextView { scrollView.textView }
        private let model: LogViewModel
        private lazy var find = UIFindInteraction(sessionDelegate: self)
        private var rendered = RenderedLog.empty
        private var wrapsLines = true
        private var matches: [LogMatch] = []
        private var currentMatch: Int?
        private var appliedFocus: Int?
        private var pendingFocus: LogFocus?
        private var findCount = 0

        init(model: LogViewModel) {
            self.model = model
            super.init()
            textView.addInteraction(find)
            let tap = UITapGestureRecognizer(target: self, action: #selector(toggleGroup))
            tap.delegate = self
            textView.addGestureRecognizer(tap)
            scrollView.onLayout = { [weak self] in self?.laidOut(oldSize: $0, oldTop: $1) }
        }

        func update(_ view: LogTextView) {
            let textChanged = rendered.text !== view.rendered.text
            if textChanged || wrapsLines != view.wrapsLines {
                let top = textView.topCharacter.flatMap(line(atCharacter:))
                wrapsLines = view.wrapsLines
                if textChanged { setText(view.rendered) }
                scrollView.columns = wrapsLines ? nil : rendered.widestRow
                scrollView.layoutIfNeeded()
                if let top { scroll(toLine: top) }
            }

            if textChanged || matches != view.matches || currentMatch != view.currentMatch {
                (matches, currentMatch) = (view.matches, view.currentMatch)
                textView.highlight(
                    matches.compactMap(rendered.characterRange(of:)),
                    current: currentMatch.flatMap { rendered.characterRange(of: matches[$0]) }
                )
                find.updateResultCount()
            }

            pendingFocus = view.focus
            applyFocus()
            if findCount != view.findCount {
                findCount = view.findCount
                find.presentFindNavigator(showingReplace: false)
            }
        }

        private func setText(_ new: RenderedLog) {
            let old = rendered
            rendered = new
            if let section = new.singleToggledSection(comparedTo: old) {
                // Replacing all the text of a long log causes a visible delay, so when one group
                // expands or collapses, replace only that group's rows.
                let lines = section.header..<section.body.upperBound
                textView.textStorage.replaceCharacters(
                    in: old.characterRange(ofLines: lines),
                    with: new.text.attributedSubstring(from: new.characterRange(ofLines: lines))
                )
            } else {
                textView.textStorage.setAttributedString(new.text)
            }
        }

        // MARK: Scrolling

        private func line(atCharacter character: Int) -> Int? {
            rendered.row(atCharacter: character).map { rendered.lines[$0] }
        }

        private func laidOut(oldSize: CGSize, oldTop: Int?) {
            if textView.bounds.width != oldSize.width, let top = oldTop.flatMap(line(atCharacter:)) { scroll(toLine: top) }
            // Keeps the current match in sight when the keyboard covers part of the log.
            if textView.bounds.height < oldSize.height, currentMatch != nil { appliedFocus = nil }
            applyFocus()
        }

        /// Scrolls a log line to the top of the view. If the line is in a collapsed group, scrolls to
        /// the next visible line instead.
        private func scroll(toLine line: Int) {
            let start = rendered.characterRange(ofLines: line..<line).location
            _ = textView.scroll(to: NSRange(location: start, length: 0), at: 0)
        }

        /// Scrolls to the pending focus once its line is displayed and the view has a size.
        private func applyFocus() {
            guard let focus = pendingFocus, focus.id != appliedFocus, let row = rendered.row(ofLine: focus.line),
                  textView.bounds.height > 0 else { return }
            appliedFocus = focus.id
            // Places the line a third of the way down, so the lines before it are visible too.
            scrollView.scroll(to: focus.match.flatMap(rendered.characterRange(of:)) ?? rendered.characterRange(ofRow: row), at: 1 / 3)
        }

        // MARK: Groups

        /// Returns the log line of the group title at `point`, or nil when there's no title there.
        private func groupTitle(at point: CGPoint) -> Int? {
            guard let character = textView.character(at: point), let row = rendered.row(atCharacter: character),
                  rendered.isGroupTitle(row: row) else { return nil }
            return rendered.lines[row]
        }

        @objc private func toggleGroup(_ tap: UITapGestureRecognizer) {
            guard let line = groupTitle(at: tap.location(in: textView)) else { return }
            model.toggleGroup(titledAt: line)
        }

        func gestureRecognizerShouldBegin(_ gesture: UIGestureRecognizer) -> Bool {
            groupTitle(at: gesture.location(in: textView)) != nil
        }

        func gestureRecognizer(_ gesture: UIGestureRecognizer, shouldRecognizeSimultaneouslyWith other: UIGestureRecognizer) -> Bool {
            true
        }

        // MARK: Find

        func findInteraction(_ interaction: UIFindInteraction, sessionFor view: UIView) -> UIFindSession? {
            LogFindSession(model: model)
        }

        func findInteraction(_ interaction: UIFindInteraction, didEnd session: UIFindSession) {
            model.query = ""
        }
    }
}

/// Connects the system's find bar to the log's search, which also finds matches in collapsed groups.
private final class LogFindSession: UIFindSession {
    private let model: LogViewModel

    init(model: LogViewModel) {
        self.model = model
        super.init()
    }

    override var resultCount: Int { model.matches.count }
    override var highlightedResultIndex: Int { model.currentMatch ?? NSNotFound }
    override func performSearch(query: String, options: UITextSearchOptions?) { model.query = query }
    override func highlightNextResult(in direction: UITextStorageDirection) { model.step(by: direction == .forward ? 1 : -1) }
    override func invalidateFoundResults() { model.query = "" }
}

/// Scrolls the log's text sideways when its rows don't wrap. A `UITextView` scrolls only up and down,
/// so this view contains a text view as wide as the widest row.
private final class LogScrollView: UIScrollView {
    let textView = LogUITextView()
    /// Runs after each layout. The arguments are the text view's size and top character before that layout.
    var onLayout: ((_ oldSize: CGSize, _ oldTop: Int?) -> Void)?
    /// The number of characters in the widest row. When this is nil, rows wrap at the view's width.
    var columns: Int? {
        didSet {
            if columns == nil { contentOffset.x = 0 }
            setNeedsLayout()
        }
    }

    init() {
        super.init(frame: .zero)
        backgroundColor = textView.backgroundColor
        contentInsetAdjustmentBehavior = .never
        addSubview(textView)
    }

    @available(*, unavailable) required init?(coder: NSCoder) { fatalError("not used") }

    override func layoutSubviews() {
        super.layoutSubviews()
        let (oldSize, oldTop) = (textView.frame.size, textView.topCharacter)
        let size = CGSize(width: max(bounds.width, columns.map(textView.width(ofRowsWith:)) ?? 0), height: bounds.height)
        if oldSize != size {
            textView.frame.size = size
            contentSize = size
            textView.layoutIfNeeded()
        }
        // Keeps the text view's scroll indicator at the right edge of the screen.
        textView.verticalScrollIndicatorInsets.right = max(0, size.width - bounds.maxX)
        onLayout?(oldSize, oldTop)
    }

    /// Scrolls so that `range` starts at `fraction` of the way down the visible part of the view.
    func scroll(to range: NSRange, at fraction: CGFloat) {
        let rect = textView.scroll(to: range, at: fraction)
        guard rect.minX < bounds.minX || rect.maxX > bounds.maxX else { return }
        contentOffset.x = min(max(0, rect.minX - bounds.width / 3), max(0, contentSize.width - bounds.width))
    }
}

/// A read-only text view that tints search matches and can scroll to any range of a long log.
private final class LogUITextView: UITextView {
    /// The index of the character at the top left of the view after the last layout. Nil when the log is
    /// scrolled to the top.
    private(set) var topCharacter: Int?
    private let matchLayout = LogLayoutManager()

    init() {
        // TextKit 1 supports non-contiguous layout, so the view can scroll a huge document without
        // laying out all of it.
        let storage = NSTextStorage()
        matchLayout.allowsNonContiguousLayout = true
        storage.addLayoutManager(matchLayout)
        let container = NSTextContainer(size: CGSize(width: 0, height: CGFloat.greatestFiniteMagnitude))
        container.widthTracksTextView = true
        matchLayout.addTextContainer(container)
        super.init(frame: .zero, textContainer: container)
        isEditable = false
        backgroundColor = .systemBackground
        let inset = Theme.rowGlyphSpacing
        textContainerInset = UIEdgeInsets(top: inset, left: inset, bottom: inset, right: inset)
        alwaysBounceVertical = true
        accessibilityLabel = "Job log"
    }

    @available(*, unavailable) required init?(coder: NSCoder) { fatalError("not used") }

    override func layoutSubviews() {
        super.layoutSubviews()
        // UIKit estimates the height of text that isn't laid out yet. If the estimate is too small,
        // UIKit doesn't draw the rows past it.
        layoutManager.ensureLayout(forBoundingRect: bounds, in: textContainer)
        let height = layoutManager.usedRect(for: textContainer).maxY + textContainerInset.top + textContainerInset.bottom
        if contentSize.height < height { contentSize.height = height }
        topCharacter = contentOffset.y > 0
            ? character(at: CGPoint(x: 0, y: bounds.minY + adjustedContentInset.top + textContainerInset.top)) : nil
    }

    /// Returns the width that the view needs to show rows of `columns` characters without wrapping.
    func width(ofRowsWith columns: Int) -> CGFloat {
        let font = UIFont.monospacedSystemFont(ofSize: Theme.codeFontSize, weight: .regular)
        let character = NSAttributedString(string: "0", attributes: [.font: font]).size().width
        return (CGFloat(columns) * character + 2 * textContainer.lineFragmentPadding + textContainerInset.left + textContainerInset.right)
            .rounded(.up)
    }

    func highlight(_ matches: [NSRange], current: NSRange?) {
        (matchLayout.matches, matchLayout.currentMatch) = (matches, current)
        matchLayout.invalidateDisplay(forCharacterRange: NSRange(location: 0, length: textStorage.length))
    }

    /// Scrolls up or down so that `range` starts at `fraction` of the way down the visible part of the view.
    ///
    /// - Returns: The part of the view that shows `range`.
    func scroll(to range: NSRange, at fraction: CGFloat) -> CGRect {
        // With non-contiguous layout, TextKit only estimates the position of a far line and the height
        // of the text. Laying out the text above the line makes the position exact.
        layoutManager.ensureLayout(forCharacterRange: NSRange(location: 0, length: range.upperBound))
        setNeedsLayout()
        layoutIfNeeded()
        let glyphs = layoutManager.glyphRange(forCharacterRange: range, actualCharacterRange: nil)
        let rect = layoutManager.boundingRect(forGlyphRange: glyphs, in: textContainer)
            .offsetBy(dx: textContainerInset.left, dy: textContainerInset.top)
        let visible = bounds.inset(by: adjustedContentInset)
        let top = -adjustedContentInset.top
        let bottom = max(top, contentSize.height - bounds.height + adjustedContentInset.bottom)
        contentOffset.y = min(max(top, rect.minY - visible.height * fraction + top), bottom)
        return rect
    }

    /// Returns the index of the character at `point`, or nil when `point` is below the last row.
    func character(at point: CGPoint) -> Int? {
        guard layoutManager.numberOfGlyphs > 0 else { return nil }
        let inContainer = CGPoint(x: point.x - textContainerInset.left, y: point.y - textContainerInset.top)
        let glyph = layoutManager.glyphIndex(for: inContainer, in: textContainer)
        let row = layoutManager.lineFragmentRect(forGlyphAt: glyph, effectiveRange: nil)
        guard (row.minY..<row.maxY).contains(inContainer.y) else { return nil }
        return layoutManager.characterIndexForGlyph(at: glyph)
    }
}

/// Draws a tint behind the search matches. The Mac's log view uses temporary attributes for this, but
/// UIKit's layout manager doesn't support them.
private final class LogLayoutManager: NSLayoutManager {
    /// The matches in text order.
    var matches: [NSRange] = []
    var currentMatch: NSRange?

    override func drawBackground(forGlyphRange glyphsToShow: NSRange, at origin: CGPoint) {
        super.drawBackground(forGlyphRange: glyphsToShow, at: origin)
        guard let container = textContainers.first, !matches.isEmpty else { return }
        let shown = characterRange(forGlyphRange: glyphsToShow, actualGlyphRange: nil)
        for match in matches.drop(while: { $0.upperBound <= shown.location }) {
            guard match.location < shown.upperBound else { break }
            UIColor.systemYellow.withAlphaComponent(match == currentMatch ? 0.8 : 0.35).setFill()
            enumerateEnclosingRects(
                forGlyphRange: glyphRange(forCharacterRange: match, actualCharacterRange: nil),
                withinSelectedGlyphRange: NSRange(location: NSNotFound, length: 0), in: container
            ) { rect, _ in
                UIRectFillUsingBlendMode(rect.offsetBy(dx: origin.x, dy: origin.y), .normal)
            }
        }
    }
}
#endif
