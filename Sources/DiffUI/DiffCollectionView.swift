#if os(iOS)
import DiffKit
import GitHubKit
import SwiftUI
import SyntaxKit
import UIKit

/// The values that the collection view shows for one file. `FileDiffView` reads them from the
/// models in its `body`, so SwiftUI calls `updateUIView` when a value changes.
struct DiffCollectionContent: Equatable {
    /// The file's path, which determines the language of its code.
    var path = ""
    var rows: [DiffRow] = []
    /// How many digits a line number is padded to.
    var digits = 3
    var metrics = DiffMetrics()
    /// The threads and drafts on each line that has any.
    var items: [DiffLine.Numbers: LineItems] = [:]
    /// The comment badge of each line that has comments.
    var badges: [DiffLine.Numbers: LineBadge] = [:]
    /// The lines with a comment added since the user's last visit.
    var newLines: Set<DiffLine.Numbers> = []
    /// The identifier to mark, when it is on one of the rows.
    var mark: SymbolMark?
    /// Whether the definition sheet is open over the diff.
    var hasSheet = false
    /// The lines of the range that the user is selecting or commenting on.
    var selection: Set<DiffLine.Numbers> = []
}

/// One file's diff in a `UICollectionView`, in the unified layout. A code line is a
/// `LineRowCell`, which draws itself as the Mac's `NativeLineCell` does. A hunk header is a
/// label, and a notice is a SwiftUI view in a hosting cell. A tap on an identifier looks it
/// up, and a tap elsewhere on a line that has review threads shows the threads.
///
/// The layout computes every row's height without building the row's cell. So the scroll
/// indicator's size stays the same during a scroll, and the view builds about a screenful of cells.
struct DiffCollectionView: UIViewRepresentable {
    let content: DiffCollectionContent
    /// The row that is at the top when the view first shows. With nil, the view starts at the file's first row.
    let firstRow: RowID?
    /// Called with the row at the top after each scroll.
    let topRowChanged: (RowID) -> Void
    let loadLargeDiff: () -> Void
    /// The pull request's review. A tap on a line that has a comment badge shows the line's
    /// comments, and a long press on a line starts a comment.
    let review: ReviewModel?
    /// Called with an identifier's name and its place in the diff when the user taps it.
    let lookUp: (String, SymbolMark) -> Void

    func makeCoordinator() -> DiffCollectionCoordinator {
        DiffCollectionCoordinator(firstRow: firstRow)
    }

    func makeUIView(context: Context) -> UICollectionView {
        context.coordinator.collectionView
    }

    func updateUIView(_ collectionView: UICollectionView, context: Context) {
        let coordinator = context.coordinator
        coordinator.topRowChanged = topRowChanged
        coordinator.loadLargeDiff = loadLargeDiff
        coordinator.review = review
        coordinator.lookUp = lookUp
        coordinator.show(content)
    }
}

/// A collection view that tells its coordinator when it has laid out its rows.
private final class DiffCollection: UICollectionView {
    var didLayout: (() -> Void)?

    override func layoutSubviews() {
        super.layoutSubviews()
        didLayout?()
    }
}

@MainActor
final class DiffCollectionCoordinator: NSObject, UICollectionViewDataSource, UICollectionViewDelegateFlowLayout,
    UIGestureRecognizerDelegate {
    let collectionView: UICollectionView
    var topRowChanged: (RowID) -> Void = { _ in }
    var loadLargeDiff: () -> Void = {}
    var review: ReviewModel?
    var lookUp: (String, SymbolMark) -> Void = { _, _ in }

    private var content = DiffCollectionContent()
    /// Row heights at `heightsWidth`. Measuring a notice's height builds a hosting controller, so
    /// each height is computed once per width.
    private var heights: [RowID: CGFloat] = [:]
    private var heightsWidth: CGFloat = 0
    /// The view's width when it last laid out its rows.
    private var laidOutWidth: CGFloat = 0
    /// The row that the view scrolls to once it has laid out its rows. Nil after that scroll.
    private var firstRow: RowID?
    private var topRow: RowID?
    /// Whether the rows have room under them for the definition sheet.
    private var hasSheetRoom = false

    private let lineCell = UICollectionView.CellRegistration<LineRowCell, DiffRow> { _, _, _ in }
    private let hunkCell = UICollectionView.CellRegistration<HunkRowCell, DiffRow> { _, _, _ in }
    private let noticeCell = UICollectionView.CellRegistration<UICollectionViewCell, DiffRow> { _, _, _ in }

    init(firstRow: RowID?) {
        let layout = UICollectionViewFlowLayout()
        layout.minimumLineSpacing = 0
        layout.minimumInteritemSpacing = 0
        let collectionView = DiffCollection(frame: .zero, collectionViewLayout: layout)
        collectionView.backgroundColor = .systemBackground
        collectionView.alwaysBounceVertical = true
        self.collectionView = collectionView
        self.firstRow = firstRow
        super.init()

        collectionView.dataSource = self
        collectionView.delegate = self
        collectionView.didLayout = { [weak self] in self?.didLayout() }
        let tap = UITapGestureRecognizer(target: self, action: #selector(tapped))
        tap.delegate = self
        collectionView.addGestureRecognizer(tap)
        collectionView.addGestureRecognizer(UILongPressGestureRecognizer(target: self, action: #selector(pressed)))
    }

    // MARK: Updating

    /// Shows `new`. When only the rows' colors changed, the visible cells redraw in place, so new
    /// syntax colors leave the scroll position unchanged. Any other change reloads the rows,
    /// because it can change their heights.
    func show(_ new: DiffCollectionContent) {
        guard new != content else { return }
        let old = content
        content = new
        if old.hasSheet != new.hasSheet { setSheetRoom(new.hasSheet) }
        guard old.rows.count == new.rows.count, zip(old.rows, new.rows).allSatisfy({ $0.id == $1.id && $0.hasHeight(of: $1) }),
              old.metrics == new.metrics, old.digits == new.digits, old.badges == new.badges
        else {
            heights = [:]
            collectionView.reloadData()
            return
        }
        for indexPath in collectionView.indexPathsForVisibleItems {
            guard let cell = collectionView.cellForItem(at: indexPath) else { continue }
            configure(cell, with: content.rows[indexPath.item])
        }
    }

    private func configure(_ cell: UICollectionViewCell, with row: DiffRow) {
        switch row.kind {
        case .unified(let line):
            let numbers = line.line.numbers
            guard let cell = cell as? LineRowCell else { break }
            cell.show(
                row, path: content.path, digits: content.digits, metrics: content.metrics, badge: content.badges[numbers],
                hasNewComments: content.newLines.contains(numbers), mark: content.mark?.row == row.id ? content.mark?.range : nil,
                isInSelection: content.selection.contains(numbers)
            )
            cell.lookUp = { [weak self] identifier in
                self?.lookUp(identifier.name, SymbolMark(row: row.id, range: identifier.range))
            }
            cell.startComment = { [weak self] in self?.review?.startComment(file: row.id.file, from: line.line, to: line.line) }
        case .hunk(let header):
            (cell as? HunkRowCell)?.show(header, font: content.metrics.codeFont)
        case .notice(let notice):
            cell.contentConfiguration = UIHostingConfiguration { [loadLargeDiff] in
                NoticeRow(notice: notice, loadLargeDiff: loadLargeDiff)
            }
            .margins(.all, 0)
        case .split:
            // The iOS diff is unified, so no file has a split row.
            break
        }
    }

    // MARK: Collection view

    func collectionView(_ collectionView: UICollectionView, numberOfItemsInSection section: Int) -> Int {
        content.rows.count
    }

    func collectionView(_ collectionView: UICollectionView, cellForItemAt indexPath: IndexPath) -> UICollectionViewCell {
        let row = content.rows[indexPath.item]
        let cell: UICollectionViewCell = switch row.kind {
        case .unified, .split: collectionView.dequeueConfiguredReusableCell(using: lineCell, for: indexPath, item: row)
        case .hunk: collectionView.dequeueConfiguredReusableCell(using: hunkCell, for: indexPath, item: row)
        case .notice: collectionView.dequeueConfiguredReusableCell(using: noticeCell, for: indexPath, item: row)
        }
        configure(cell, with: row)
        return cell
    }

    /// Configures a cell again as its row scrolls in. The collection view builds a cell before
    /// its row is on screen, and `show(_:)` redraws only the cells on screen, so a cell built
    /// early can have old content.
    func collectionView(_ collectionView: UICollectionView, willDisplay cell: UICollectionViewCell, forItemAt indexPath: IndexPath) {
        guard content.rows.indices.contains(indexPath.item) else { return }
        configure(cell, with: content.rows[indexPath.item])
    }

    func collectionView(
        _ collectionView: UICollectionView, layout: UICollectionViewLayout, sizeForItemAt indexPath: IndexPath
    ) -> CGSize {
        let width = collectionView.bounds.width
        if width != heightsWidth {
            heights = [:]
            heightsWidth = width
        }
        let row = content.rows[indexPath.item]
        if let height = heights[row.id] { return CGSize(width: width, height: height) }
        let height = height(of: row, width: width)
        heights[row.id] = height
        return CGSize(width: width, height: height)
    }

    private func height(of row: DiffRow, width: CGFloat) -> CGFloat {
        let metrics = content.metrics
        switch row.kind {
        case .unified, .split:
            let badge = row.cells.first.flatMap { content.badges[$0.line.numbers] }
            return lineRowHeight(rowSides(of: row, badge: badge, digits: content.digits, width: width, metrics: metrics), metrics: metrics)
        case .hunk:
            return HunkRowCell.height(metrics: metrics)
        case .notice(let notice):
            return UIHostingController(rootView: NoticeRow(notice: notice) {})
                .sizeThatFits(in: CGSize(width: width, height: .greatestFiniteMagnitude)).height.rounded(.up)
        }
    }

    // MARK: Scroll position

    /// Invalidates the layout when the view's width changes, such as when the device rotates,
    /// because a flow layout otherwise keeps the rows' old sizes. The row that was at the top
    /// stays at the top.
    private func didLayout() {
        let width = collectionView.bounds.width
        if width != laidOutWidth {
            if laidOutWidth > 0 { firstRow = topRow }
            laidOutWidth = width
            collectionView.collectionViewLayout.invalidateLayout()
        }
        // The room depends on the view's height, which is zero until the first layout and changes on rotation.
        setSheetRoom(hasSheetRoom)
        scrollToStart()
    }

    /// Scrolls to the starting row, once the view has a size and rows.
    private func scrollToStart() {
        guard let firstRow, !content.rows.isEmpty, collectionView.bounds.height > 0 else { return }
        self.firstRow = nil
        guard let index = content.rows.firstIndex(where: { $0.id == firstRow }), index > 0 else { return }
        collectionView.scrollToItem(at: IndexPath(item: index, section: 0), at: .top, animated: false)
    }

    func scrollViewDidScroll(_ scrollView: UIScrollView) {
        // The first row whose bottom edge is under the navigation bar's bottom edge.
        let top = CGPoint(x: scrollView.bounds.midX, y: scrollView.contentOffset.y + scrollView.adjustedContentInset.top + 1)
        guard let indexPath = collectionView.indexPathForItem(at: top), content.rows.indices.contains(indexPath.item) else { return }
        let row = content.rows[indexPath.item].id
        guard row != topRow else { return }
        topRow = row
        topRowChanged(row)
    }

    // MARK: Taps

    /// Returns the code line at `point`, with its file, or nil when the row there isn't a code line.
    private func line(at point: CGPoint) -> (file: FileDiff.ID, line: DiffLine)? {
        // After a reload and until the next layout, `indexPathForItem(at:)` can return a row that no longer exists.
        guard let indexPath = collectionView.indexPathForItem(at: point), content.rows.indices.contains(indexPath.item),
              case .unified(let cell) = content.rows[indexPath.item].kind
        else { return nil }
        return (content.rows[indexPath.item].id.file, cell.line)
    }

    /// Returns the line at `point` when that line has a comment badge. A line has a badge when
    /// it has threads, pending comments, or the comment being written.
    private func commentedLine(at point: CGPoint) -> ReviewModel.LineRef? {
        guard let (file, line) = line(at: point), content.badges[line.numbers] != nil else { return nil }
        return ReviewModel.LineRef(file: file, line: line.numbers)
    }

    /// Finds the identifier that a code line draws at `point`, and returns it with the line's cell
    /// and row. Returns nil when the point isn't on an identifier.
    private func identifier(at point: CGPoint) -> (identifier: Identifier, cell: LineRowCell, row: RowID)? {
        guard let indexPath = collectionView.indexPathForItem(at: point), content.rows.indices.contains(indexPath.item),
              let cell = collectionView.cellForItem(at: indexPath) as? LineRowCell,
              let identifier = cell.identifier(at: collectionView.convert(point, to: cell))
        else { return nil }
        return (identifier, cell, content.rows[indexPath.item].id)
    }

    /// Looks up the tapped identifier. A tap elsewhere on a line with a comment badge shows the line's comments.
    @objc private func tapped(_ recognizer: UITapGestureRecognizer) {
        let point = recognizer.location(in: collectionView)
        guard let (identifier, cell, row) = identifier(at: point) else {
            if let line = commentedLine(at: point) { review?.focusedLine = line }
            return
        }
        lookUp(identifier.name, SymbolMark(row: row, range: identifier.range))
        // The definition sheet covers the lower half of the diff, so a line there moves up to stay in view.
        setSheetRoom(true)
        let height = collectionView.bounds.height
        if cell.frame.minY - collectionView.contentOffset.y > height * 0.35 {
            let offset = min(cell.frame.minY - height * 0.2, lowestOffset)
            collectionView.setContentOffset(CGPoint(x: collectionView.contentOffset.x, y: offset), animated: true)
        }
    }

    /// The content offset that shows the end of the rows.
    private var lowestOffset: CGFloat {
        let inset = collectionView.adjustedContentInset
        return max(collectionView.contentSize.height + inset.bottom - collectionView.bounds.height, -inset.top)
    }

    /// Adds room under the rows as tall as the definition sheet at half height, or removes it.
    /// With the room, a line near the end of the diff can scroll above the sheet.
    private func setSheetRoom(_ hasRoom: Bool) {
        hasSheetRoom = hasRoom
        let room = hasRoom ? collectionView.bounds.height / 2 : 0
        guard collectionView.contentInset.bottom != room else { return }
        collectionView.contentInset.bottom = room
        if collectionView.contentOffset.y > lowestOffset {
            collectionView.setContentOffset(CGPoint(x: collectionView.contentOffset.x, y: lowestOffset), animated: true)
        }
    }

    /// Lets the tap recognizer receive a touch only on an identifier or on a line with comments,
    /// so a notice's button handles its own taps.
    func gestureRecognizer(_ recognizer: UIGestureRecognizer, shouldReceive touch: UITouch) -> Bool {
        let point = touch.location(in: collectionView)
        return commentedLine(at: point) != nil || identifier(at: point) != nil
    }

    // MARK: Comments

    /// Starts a comment on the pressed line when the finger lifts. A drag before the finger lifts
    /// extends the comment over the lines up to the finger, as a drag in the Mac's gutter does.
    @objc private func pressed(_ recognizer: UILongPressGestureRecognizer) {
        guard let review else { return }
        let pressed = line(at: recognizer.location(in: collectionView))
        switch recognizer.state {
        case .began:
            guard let pressed else { return }
            review.beginDrag(file: pressed.file, line: pressed.line)
            UIImpactFeedbackGenerator(style: .medium).impactOccurred()
        case .changed:
            if let pressed { review.drag(over: [pressed.line]) }
        case .ended:
            review.endDrag(extendsSelection: false)
        default:
            review.cancelDrag()
        }
    }
}

/// The sides of a code-line row. The code of a line that has a badge wraps before the badge.
@MainActor
private func rowSides(of row: DiffRow, badge: LineBadge?, digits: Int, width: CGFloat, metrics: DiffMetrics) -> [LineSide] {
    let badgeRoom = badge.map { LineRowPainter.badgeRoom(of: $0, metrics: metrics) } ?? 0
    return lineSides(of: row.kind, digits: digits, width: width, metrics: metrics, trailingInset: badgeRoom)
}

/// A code line of the diff's collection view.
///
/// It draws itself with `LineRowPainter`, because a SwiftUI view per row would lay out a
/// screenful of hosting views on every frame of a scroll.
private final class LineRowCell: UICollectionViewCell {
    /// Looks up an identifier of the line. VoiceOver's actions call it.
    var lookUp: ((Identifier) -> Void)?

    private var row: DiffRow?
    private var path = ""
    private var digits = 0
    private var metrics = DiffMetrics()
    private var badge: LineBadge?
    private var hasNewComments = false
    /// The identifier to mark, as UTF-16 offsets in the line's text.
    private var mark: Range<Int>?
    /// Whether the line is in the range that the user is selecting or commenting on.
    private var isInSelection = false
    /// Starts a comment on the line. VoiceOver offers it as an action, because a long press is slow with VoiceOver on.
    var startComment: () -> Void = {}
    /// The line numbers and code, ready to draw. Built on the first draw and after the appearance changes.
    private var texts: [LineText?]?

    /// The diameter of the dot on the badge of a line that has new comments.
    private static let newDotSize: CGFloat = 6
    /// How far to the side of an identifier a tap still counts as a tap on it. A character of
    /// the code font is narrower than a fingertip.
    private static let tapSlop: CGFloat = 5

    override init(frame: CGRect) {
        super.init(frame: frame)
        backgroundColor = .systemBackground
        isOpaque = true
        // The cell draws again when a rotation or an unfold changes its width.
        contentMode = .redraw
        isAccessibilityElement = true
        accessibilityTraits = .staticText
        registerForTraitChanges([UITraitUserInterfaceStyle.self]) { (cell: LineRowCell, _: UITraitCollection) in
            cell.texts = nil
            cell.setNeedsDisplay()
        }
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("not used") }

    func show(
        _ row: DiffRow, path: String, digits: Int, metrics: DiffMetrics, badge: LineBadge?, hasNewComments: Bool, mark: Range<Int>?,
        isInSelection: Bool
    ) {
        guard row != self.row || path != self.path || digits != self.digits || metrics != self.metrics || badge != self.badge
            || hasNewComments != self.hasNewComments || mark != self.mark || isInSelection != self.isInSelection
        else { return }
        self.row = row
        self.path = path
        self.mark = mark
        self.digits = digits
        self.metrics = metrics
        self.badge = badge
        self.hasNewComments = hasNewComments
        self.isInSelection = isInSelection
        texts = nil
        setNeedsDisplay()

        var label = row.cells.map { spokenLine($0.line) }.joined(separator: "\n")
        if let badge, badge.count > 0 {
            label += badge.count == 1 ? ". 1 comment thread" : ". \(badge.count) comment threads"
            if hasNewComments { label += ", with new comments" }
        }
        accessibilityLabel = label
        // A tap on the badge shows the line's threads, and VoiceOver's double tap sends that tap.
        accessibilityHint = badge == nil ? nil : "Shows the comments"
    }

    private var sides: [LineSide] {
        row.map { rowSides(of: $0, badge: badge, digits: digits, width: bounds.width, metrics: metrics) } ?? []
    }

    private var identifiers: [Identifier] {
        guard let line = row?.cells.first?.line else { return [] }
        return Syntax.identifiers(in: line.text, language: Language(path: path)).lines.first ?? []
    }

    /// Returns the identifier at `point`, or within `tapSlop` to the left or right of the point.
    /// The point is in the cell's coordinates.
    func identifier(at point: CGPoint) -> Identifier? {
        guard let side = sides.first, let cell = side.cell else { return nil }
        let identifiers = identifiers
        guard !identifiers.isEmpty else { return nil }
        let layout = CodeLayout(LineRowPainter.codeString(cell.text, metrics: metrics), width: side.codeWidth, metrics: metrics)
        let local = CGPoint(x: point.x - side.codeX, y: point.y - DiffMetrics.rowPadding)
        return [0, -Self.tapSlop, Self.tapSlop].lazy
            .compactMap { layout.identifier(at: CGPoint(x: local.x + $0, y: local.y), of: cell.line, among: identifiers) }
            .first
    }

    /// The point that VoiceOver's double tap taps. On a line with a badge, the point is on the
    /// badge, so the double tap shows the line's threads. On a line without a badge, the point is
    /// on the line numbers, where a tap does nothing. The default point is the middle of the line,
    /// where a tap looks up whichever identifier is there.
    override var accessibilityActivationPoint: CGPoint {
        get {
            var rect = CGRect(x: 0, y: 0, width: 2, height: bounds.height)
            if let badge, let side = sides.first { rect = LineRowPainter.badgeRect(of: badge, side: side, metrics: metrics) }
            let onScreen = UIAccessibility.convertToScreenCoordinates(rect, in: self)
            return CGPoint(x: onScreen.midX, y: onScreen.midY)
        }
        set { super.accessibilityActivationPoint = newValue }
    }

    /// An action that starts a comment on the line, and one action for each identifier of the
    /// line, so VoiceOver can look up a definition.
    override var accessibilityCustomActions: [UIAccessibilityCustomAction]? {
        get {
            var seen: Set<String> = []
            let addComment = UIAccessibilityCustomAction(name: "Add Comment") { [weak self] _ in
                self?.startComment()
                return true
            }
            return [addComment] + identifiers.filter { seen.insert($0.name).inserted }.map { identifier in
                UIAccessibilityCustomAction(name: "Go to Definition of \(identifier.name)") { [weak self] _ in
                    self?.lookUp?(identifier)
                    return true
                }
            }
        }
        set { super.accessibilityCustomActions = newValue }
    }

    override func draw(_ rect: CGRect) {
        LineRowPainter.fill(.systemBackground, bounds)
        guard let row else { return }
        let sides = sides
        let texts = texts ?? LineRowPainter.texts(of: sides, metrics: metrics)
        self.texts = texts
        let scale = traitCollection.displayScale
        let isDark = traitCollection.userInterfaceStyle == .dark

        LineRowPainter.drawTints(of: row, sides: sides, height: bounds.height)
        // The lines of the comment being written have the accent color over their line numbers, as on the Mac.
        if isInSelection, let side = sides.first {
            LineRowPainter.fill(.tintColor.withAlphaComponent(0.25), CGRect(x: side.x, y: 0, width: side.gutterWidth, height: bounds.height))
        }
        for (index, side) in sides.enumerated() {
            guard let cell = side.cell, let text = texts[index] else { continue }
            if let mark {
                // Draws a tinted box behind the marked identifier, on each line that it wraps onto.
                let layout = CodeLayout(text.code, width: side.codeWidth, metrics: metrics)
                for rect in layout.rects(of: NSRange(displayRange(of: mark, in: cell.line.text))) {
                    let box = UIBezierPath(
                        roundedRect: rect.offsetBy(dx: side.codeX, dy: DiffMetrics.rowPadding).insetBy(dx: -2, dy: 0), cornerRadius: 3
                    )
                    UIColor.tintColor.withAlphaComponent(0.22).setFill()
                    box.fill()
                    UIColor.tintColor.setStroke()
                    box.stroke()
                }
            }
            LineRowPainter.drawText(text, of: cell.line, side: side, metrics: metrics, scale: scale, isDark: isDark)
            guard let badge else { continue }
            let badgeRect = LineRowPainter.badgeRect(of: badge, side: side, metrics: metrics)
            LineRowPainter.drawBadge(badge, in: badgeRect, metrics: metrics)
            if hasNewComments {
                // A dot on the badge's top trailing corner, with a ring in the row's color around it.
                let dot = CGRect(
                    x: badgeRect.maxX - Self.newDotSize / 2 - 1, y: badgeRect.minY, width: Self.newDotSize, height: Self.newDotSize
                )
                UIColor.systemBackground.setFill()
                UIBezierPath(ovalIn: dot.insetBy(dx: -1, dy: -1)).fill()
                UIColor.systemRed.setFill()
                UIBezierPath(ovalIn: dot).fill()
            }
        }
    }
}

/// The row above a hunk. It shows the function heading from the hunk's `@@` line, or the `@@`
/// range when the heading is empty.
private final class HunkRowCell: UICollectionViewCell {
    private let label = UILabel()

    static func height(metrics: DiffMetrics) -> CGFloat {
        metrics.lineHeight + 2 * DiffMetrics.headerPaddingVertical
    }

    override init(frame: CGRect) {
        super.init(frame: frame)
        backgroundColor = .systemBackground
        contentView.backgroundColor = .tintColor.withAlphaComponent(0.08)
        label.textColor = .secondaryLabel
        label.lineBreakMode = .byTruncatingTail
        label.frame = contentView.bounds.insetBy(dx: DiffMetrics.gutterPadding, dy: 0)
        label.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        contentView.addSubview(label)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("not used") }

    func show(_ header: HunkHeader, font: UIFont) {
        label.font = font
        label.text = header.heading.isEmpty ? header.range : header.heading
    }
}
#endif
