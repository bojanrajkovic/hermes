#if os(iOS)
import DiffKit
import GitHubKit
import SwiftUI
import UIKit

/// The values that the collection view shows for one file. `FileDiffView` reads them from the
/// models in its `body`, so SwiftUI calls `updateUIView` when a value changes.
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
/// The layout computes every row's height without building the row's cell. So the scroll
/// indicator's size stays the same during a scroll, and the view builds about a screenful of cells.
struct DiffCollectionView: UIViewRepresentable {
    let content: DiffCollectionContent
    /// The row that is at the top when the view first shows. With nil, the view starts at the file's first row.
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
final class DiffCollectionCoordinator: NSObject, UICollectionViewDataSource, UICollectionViewDelegateFlowLayout,
    UIGestureRecognizerDelegate {
    let collectionView: UICollectionView
    var topRowChanged: (RowID) -> Void = { _ in }
    var loadLargeDiff: () -> Void = {}
    var showThreads: ([ReviewThread]) -> Void = { _ in }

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
    }

    // MARK: Updating

    /// Shows `new`. When only the rows' colors changed, the visible cells redraw in place, so new
    /// syntax colors leave the scroll position unchanged. Any other change reloads the rows,
    /// because it can change their heights.
    func show(_ new: DiffCollectionContent) {
        guard new != content else { return }
        let old = content
        content = new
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
            return lineRowHeight(sides(of: row, badge: badge, digits: content.digits, width: width, metrics: metrics), metrics: metrics)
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

    /// The threads of the line at `point`. Nil when the row there isn't a line with threads.
    private func threads(at point: CGPoint) -> [ReviewThread]? {
        // After a reload and until the next layout, `indexPathForItem(at:)` can return a row that no longer exists.
        guard let indexPath = collectionView.indexPathForItem(at: point), content.rows.indices.contains(indexPath.item),
              case .unified(let line) = content.rows[indexPath.item].kind,
              let threads = content.items[line.line.numbers]?.threads, !threads.isEmpty
        else { return nil }
        return threads
    }

    /// Shows the threads of the tapped line.
    @objc private func tapped(_ recognizer: UITapGestureRecognizer) {
        if let threads = threads(at: recognizer.location(in: collectionView)) { showThreads(threads) }
    }

    /// Lets the tap recognizer receive a touch only on a line with threads, so a notice's button handles its own taps.
    func gestureRecognizer(_ recognizer: UIGestureRecognizer, shouldReceive touch: UITouch) -> Bool {
        threads(at: touch.location(in: collectionView)) != nil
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
/// screenful of hosting views on every frame of a scroll.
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
