#if os(iOS)
import DiffKit
import GitHubKit
import SwiftUI
import UIKit

/// What the collection view shows for one file. Its caller reads the models in a SwiftUI
/// `body` and passes the values in, so a change arrives through `updateUIView`.
struct DiffCollectionContent: Equatable {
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
}

/// One file's diff in a `UICollectionView`, in the unified layout. A code line is a
/// `LineRowCell`, which draws itself as the Mac's `NativeLineCell` does. A hunk header is a
/// label, and a notice is a SwiftUI view in a hosting cell.
///
/// The layout knows every row's height without building the row, so the scroll indicator
/// keeps its size while scrolling, and the view reuses a screenful of cells.
struct DiffCollectionView: UIViewRepresentable {
    let content: DiffCollectionContent
    /// The row that is at the top when the view first shows. Nil shows the file's first row.
    let firstRow: RowID?
    /// Called with the row at the top after each scroll.
    let topRowChanged: (RowID) -> Void
    let loadLargeDiff: () -> Void
    /// Called with a line's threads when the user taps the line.
    let showThreads: ([ReviewThread]) -> Void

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
        coordinator.showThreads = showThreads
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
final class DiffCollectionCoordinator: NSObject, UICollectionViewDataSource, UICollectionViewDelegateFlowLayout {
    let collectionView: UICollectionView
    var topRowChanged: (RowID) -> Void = { _ in }
    var loadLargeDiff: () -> Void = {}
    var showThreads: ([ReviewThread]) -> Void = { _ in }

    private var content = DiffCollectionContent()
    /// Row heights at `heightsWidth`. A notice's height is measured, so it is computed once per width.
    private var heights: [RowID: CGFloat] = [:]
    private var heightsWidth: CGFloat = 0
    /// The row that the view scrolls to after its first layout with rows.
    private var firstRow: RowID?
    private var topRow: RowID?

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
        collectionView.didLayout = { [weak self] in self?.scrollToStart() }
        collectionView.addGestureRecognizer(UITapGestureRecognizer(target: self, action: #selector(tapped)))
    }

    // MARK: Updating

    /// Shows `new`. Rows that only changed their text redraw in place, so syntax colors arrive
    /// without moving the scroll position. Any other change reloads the rows, because it can
    /// change their heights.
    func show(_ new: DiffCollectionContent) {
        guard new != content else { return }
        let old = content
        content = new
        guard old.rows.map(\.id) == new.rows.map(\.id), old.metrics == new.metrics, old.digits == new.digits,
              old.badges == new.badges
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
            (cell as? LineRowCell)?.show(
                row, digits: content.digits, metrics: content.metrics, badge: content.badges[numbers],
                hasNewComments: content.newLines.contains(numbers)
            )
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
            return lineRowHeight(sides(of: row, badge: badge, digits: content.digits, width: width, metrics: metrics), metrics: metrics)
        case .hunk:
            return HunkRowCell.height(metrics: metrics)
        case .notice(let notice):
            return UIHostingController(rootView: NoticeRow(notice: notice) {})
                .sizeThatFits(in: CGSize(width: width, height: .greatestFiniteMagnitude)).height.rounded(.up)
        }
    }

    // MARK: Scroll position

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

    /// Shows the threads of the tapped line. A tap on a line without threads does nothing.
    @objc private func tapped(_ recognizer: UITapGestureRecognizer) {
        guard let indexPath = collectionView.indexPathForItem(at: recognizer.location(in: collectionView)),
              case .unified(let line) = content.rows[indexPath.item].kind,
              let threads = content.items[line.line.numbers]?.threads, !threads.isEmpty
        else { return }
        showThreads(threads)
    }
}

/// The sides of a code-line row. The code of a line that has a badge wraps before the badge.
@MainActor
private func sides(of row: DiffRow, badge: LineBadge?, digits: Int, width: CGFloat, metrics: DiffMetrics) -> [LineSide] {
    let badgeRoom = badge.map { LineRowPainter.badgeRoom(of: $0, metrics: metrics) } ?? 0
    return lineSides(of: row.kind, digits: digits, width: width, metrics: metrics, trailingInset: badgeRoom)
}

/// A code line of the diff's collection view.
///
/// It draws itself with `LineRowPainter`, because a SwiftUI view per row would lay out a
/// screenful of hosting views on every scrolled frame.
private final class LineRowCell: UICollectionViewCell {
    private var row: DiffRow?
    private var digits = 0
    private var metrics = DiffMetrics()
    private var badge: LineBadge?
    private var hasNewComments = false
    /// The line numbers and code, ready to draw. Built on the first draw and after the appearance changes.
    private var texts: [LineText?]?

    /// The diameter of the dot on the badge of a line that has new comments.
    private static let newDotSize: CGFloat = 6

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

    func show(_ row: DiffRow, digits: Int, metrics: DiffMetrics, badge: LineBadge?, hasNewComments: Bool) {
        guard row != self.row || digits != self.digits || metrics != self.metrics || badge != self.badge
            || hasNewComments != self.hasNewComments
        else { return }
        self.row = row
        self.digits = digits
        self.metrics = metrics
        self.badge = badge
        self.hasNewComments = hasNewComments
        texts = nil
        setNeedsDisplay()

        var label = row.cells.map { spokenLine($0.line) }.joined(separator: "\n")
        if let badge, badge.count > 0 {
            label += badge.count == 1 ? ". 1 comment thread" : ". \(badge.count) comment threads"
            if hasNewComments { label += ", with new comments" }
        }
        accessibilityLabel = label
        // A tap on the line shows its threads, and VoiceOver's double tap sends that tap.
        accessibilityHint = badge == nil ? nil : "Shows the comments"
    }

    override func draw(_ rect: CGRect) {
        LineRowPainter.fill(.systemBackground, bounds)
        guard let row else { return }
        let sides = sides(of: row, badge: badge, digits: digits, width: bounds.width, metrics: metrics)
        let texts = texts ?? LineRowPainter.texts(of: sides, metrics: metrics)
        self.texts = texts
        let scale = traitCollection.displayScale
        let isDark = traitCollection.userInterfaceStyle == .dark

        LineRowPainter.drawTints(of: row, sides: sides, height: bounds.height)
        for (index, side) in sides.enumerated() {
            guard let cell = side.cell, let text = texts[index] else { continue }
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

/// The row above a hunk. It shows the enclosing function that git names for the hunk, or the
/// hunk's `@@` range when git names none.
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
