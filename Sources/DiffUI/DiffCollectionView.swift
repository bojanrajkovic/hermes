#if os(iOS)
import DiffKit
import GitHubKit
import HermesUI
import SwiftUI
import SyntaxKit
import UIKit

/// The values that the collection view shows. `FilesDiffView` reads them from the models in its
/// `body`, so SwiftUI calls `updateUIView` when a value changes.
struct DiffCollectionContent: Equatable {
    var sections: [DiffSection] = []
    var metrics = DiffMetrics()
    /// The height of each file header, which follows the system's text size.
    var headerHeight: CGFloat = 0
    /// The identifier to mark, when it is on one of the rows.
    var mark: SymbolMark?
    /// Whether the definition sheet is open over the diff.
    var hasSheet = false
    /// The lines of the range that the user is selecting or commenting on, and their file.
    var selectionFile: FileDiff.ID?
    var selection: Set<DiffLine.Numbers> = []
    /// The row to scroll to. The view scrolls once for each request.
    var request: DiffScrollState.Request?
}

/// The diffs of every changed file in one `UICollectionView`, in the unified layout. Each file is
/// a section, and its header sticks to the top while the file's rows scroll under it. A code
/// line is a `LineRowCell`, which draws itself as the Mac's `NativeLineCell` does. A header, a
/// hunk's row, and a notice are SwiftUI views in hosting cells. A review thread or a pending
/// comment is a card in a row under its line. A tap on an identifier looks it up, and a tap on a
/// line's comment badge starts a comment.
///
/// `DiffScrollLayout` contains every row's height, which the coordinator computes without building
/// the row's cell. So the scroll indicator's size stays the same during a scroll, and the view
/// builds about a screenful of cells. The row of a card has an estimated height until
/// the card renders.
struct DiffCollectionView: UIViewRepresentable {
    let content: DiffCollectionContent
    let files: ChangedFiles

    func makeCoordinator() -> DiffCollectionCoordinator {
        DiffCollectionCoordinator(files: files)
    }

    func makeUIView(context: Context) -> UICollectionView {
        context.coordinator.collectionView
    }

    func updateUIView(_ collectionView: UICollectionView, context: Context) {
        context.coordinator.cards.environment = context.environment
        context.coordinator.show(content)
    }

    static func dismantleUIView(_ collectionView: UICollectionView, coordinator: DiffCollectionCoordinator) {
        coordinator.cards.releaseAll()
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

/// Sets the frames of the headers and rows from a `DiffScrollLayout`.
///
/// It replaces `UICollectionViewFlowLayout`, which asks for the size of every row of the diff
/// again after each change to one file.
private final class DiffCollectionLayout: UICollectionViewLayout {
    var rows = DiffScrollLayout()
    /// The content offset to set when a batch update ends.
    var offsetAfterUpdate: CGPoint?

    override var collectionViewContentSize: CGSize {
        CGSize(width: collectionView?.bounds.width ?? 0, height: rows.height)
    }

    override func layoutAttributesForElements(in rect: CGRect) -> [UICollectionViewLayoutAttributes]? {
        rows.sections(from: rect.minY, to: rect.maxY).flatMap { section in
            [header(ofSection: section)] + rows.rows(ofSection: section, from: rect.minY, to: rect.maxY).map { attributes(ofRow: $0, in: section) }
        }
    }

    override func layoutAttributesForItem(at indexPath: IndexPath) -> UICollectionViewLayoutAttributes? {
        guard rows.sections.indices.contains(indexPath.section), rows.sections[indexPath.section].rows.indices.contains(indexPath.item)
        else { return nil }
        return attributes(ofRow: indexPath.item, in: indexPath.section)
    }

    override func layoutAttributesForSupplementaryView(ofKind kind: String, at indexPath: IndexPath) -> UICollectionViewLayoutAttributes? {
        rows.sections.indices.contains(indexPath.section) ? header(ofSection: indexPath.section) : nil
    }

    private func attributes(ofRow row: Int, in section: Int) -> UICollectionViewLayoutAttributes {
        let attributes = UICollectionViewLayoutAttributes(forCellWith: IndexPath(item: row, section: section))
        let place = DiffScrollLayout.Place(section: section, row: row)
        attributes.frame = CGRect(x: 0, y: rows.top(of: place), width: collectionViewContentSize.width, height: rows.height(of: place))
        return attributes
    }

    private func header(ofSection section: Int) -> UICollectionViewLayoutAttributes {
        let attributes = UICollectionViewLayoutAttributes(
            forSupplementaryViewOfKind: UICollectionView.elementKindSectionHeader, with: IndexPath(item: 0, section: section)
        )
        let top = rows.shownHeaderTop(ofSection: section, visibleTop: collectionView?.bounds.minY ?? 0)
        attributes.frame = CGRect(x: 0, y: top, width: collectionViewContentSize.width, height: rows.headerHeight)
        // The rows scroll under the header.
        attributes.zIndex = 1
        return attributes
    }

    // MARK: Invalidation

    override func shouldInvalidateLayout(forBoundsChange newBounds: CGRect) -> Bool { true }

    /// A scroll moves only the headers at the top of the screen, so only they are laid out again.
    override func invalidationContext(forBoundsChange newBounds: CGRect) -> UICollectionViewLayoutInvalidationContext {
        let context = super.invalidationContext(forBoundsChange: newBounds)
        guard let bounds = collectionView?.bounds, bounds.size == newBounds.size else { return context }
        let tops = [bounds.minY, newBounds.minY].sorted()
        context.invalidateSupplementaryElements(
            ofKind: UICollectionView.elementKindSectionHeader,
            at: rows.sections(from: tops[0], to: tops[1] + rows.headerHeight).map { IndexPath(item: 0, section: $0) }
        )
        return context
    }

    override func targetContentOffset(forProposedContentOffset proposed: CGPoint) -> CGPoint {
        offsetAfterUpdate ?? proposed
    }
}

@MainActor
final class DiffCollectionCoordinator: NSObject, UICollectionViewDataSource, UICollectionViewDelegate, UIGestureRecognizerDelegate {
    let collectionView: UICollectionView
    private let files: ChangedFiles
    private var review: ReviewModel? { files.review }

    private var content = DiffCollectionContent()
    private let layout: DiffCollectionLayout
    /// The rows in the collection view and where they are. Empty until the view has a width.
    private var rows: DiffScrollLayout { layout.rows }
    /// The heights of the notices at the current width. Measuring one builds a hosting controller,
    /// and most binary files have the same notice.
    private var noticeHeights: [FileNotice: CGFloat] = [:]
    /// The view's size when it last laid out its rows.
    private var laidOutSize = CGSize.zero
    /// The content offset when the rows last moved.
    private var visibleTop: CGFloat = 0
    /// The task that loads the files near the screen when the scroll settles. It's nil when the rows
    /// aren't moving.
    private var settling: Task<Void, Never>?
    /// The time between two checks of the scroll's speed, in seconds.
    private static let settlingInterval: TimeInterval = 0.1
    /// Whether the rows have room under them for the definition sheet.
    private var hasSheetRoom = false

    /// The views of the review cards near the screen.
    let cards = DiffCards()
    /// Whether a card has a new height that the layout doesn't have yet.
    private var needsCardHeights = false
    /// The task that runs `prepareCards()`. It's nil when `prepareCards()` isn't running.
    private var preparing: Task<Void, Never>?

    private let lineCell = UICollectionView.CellRegistration<LineRowCell, DiffRow> { _, _, _ in }
    private let cardCell = UICollectionView.CellRegistration<CardCell, DiffRow> { _, _, _ in }
    /// A cell that hosts a SwiftUI view: a hunk's row or a notice.
    private let hostedCell = UICollectionView.CellRegistration<UICollectionViewCell, DiffRow> { _, _, _ in }
    private let headerCell = UICollectionView.SupplementaryRegistration<UICollectionViewCell>(
        elementKind: UICollectionView.elementKindSectionHeader
    ) { _, _, _ in }

    init(files: ChangedFiles) {
        self.files = files
        layout = DiffCollectionLayout()
        let collectionView = DiffCollection(frame: .zero, collectionViewLayout: layout)
        collectionView.backgroundColor = .systemBackground
        collectionView.alwaysBounceVertical = true
        collectionView.backgroundView = cards.holder
        self.collectionView = collectionView
        super.init()

        collectionView.dataSource = self
        collectionView.delegate = self
        collectionView.didLayout = { [weak self] in self?.didLayout() }
        for recognizer in [
            UITapGestureRecognizer(target: self, action: #selector(tapped)),
            UILongPressGestureRecognizer(target: self, action: #selector(pressed)),
        ] {
            recognizer.delegate = self
            collectionView.addGestureRecognizer(recognizer)
        }
    }

    // MARK: Updating

    /// Shows `new`. When only the rows' colors changed, the visible cells redraw in place. When
    /// rows were added, were removed, or changed height, what the user is reading stays where it
    /// is on the screen.
    func show(_ new: DiffCollectionContent) {
        guard new != content else { return }
        let old = content
        content = new
        if old.hasSheet != new.hasSheet { setSheetRoom(new.hasSheet) }
        // The view has no width until its first layout, which shows the rows.
        guard laidOutSize.width > 0 else { return }
        // The system's text size determines both.
        let isSameTextSize = old.metrics == new.metrics && old.headerHeight == new.headerHeight
        let hasHeights = isSameTextSize && old.sections.count == new.sections.count
            && zip(old.sections, new.sections).allSatisfy { $0.hasHeights(of: $1) }
        if hasHeights {
            layout.rows = rows.showing(new.sections)
            configureVisibleCells()
        } else {
            if !isSameTextSize {
                noticeHeights = [:]
                cards.releasePrepared()
            }
            changeRows(to: scrollLayout(reusingHeights: isSameTextSize))
        }
        followRequest()
    }

    /// Replaces the rows, and keeps the first row on the screen where it is.
    private func changeRows(to new: DiffScrollLayout) {
        let old = rows
        let top = lowered(old.visibleTop(keeping: collectionView.contentOffset.y, in: new), in: new)
        let changes = rowChanges(from: old, to: new)
        layout.offsetAfterUpdate = CGPoint(x: 0, y: top)
        defer { layout.offsetAfterUpdate = nil }
        if let changes {
            // A batch update leaves the other cells alone, so a menu that is open on a header stays open.
            UIView.performWithoutAnimation {
                collectionView.performBatchUpdates {
                    layout.rows = new
                    collectionView.deleteItems(at: changes.removed)
                    collectionView.insertItems(at: changes.inserted)
                }
            }
            configureVisibleCells()
        } else {
            layout.rows = new
            collectionView.reloadData()
        }
        layout.invalidateLayout()
        collectionView.contentOffset.y = top
        rowsMoved()
    }

    /// Returns the rows to remove and insert, or nil when the files themselves changed.
    private func rowChanges(from old: DiffScrollLayout, to new: DiffScrollLayout) -> (removed: [IndexPath], inserted: [IndexPath])? {
        guard old.sections.map(\.file) == new.sections.map(\.file) else { return nil }
        var removed: [IndexPath] = [], inserted: [IndexPath] = []
        for (section, (old, new)) in zip(old.sections, new.sections).enumerated() where old.rows != new.rows {
            guard let changes = DiffUI.rowChanges(from: old.rows.map(\.id), to: new.rows.map(\.id)) else { return nil }
            removed += changes.removed.map { IndexPath(item: $0, section: section) }
            inserted += changes.inserted.map { IndexPath(item: $0, section: section) }
        }
        return (removed, inserted)
    }

    /// Computes where the content's rows are at the view's width.
    ///
    /// - Parameter reusingHeights: Whether the heights of the rows in the view are still right for
    ///   rows that didn't change.
    private func scrollLayout(reusingHeights: Bool) -> DiffScrollLayout {
        let shown = reusingHeights ? Dictionary(rows.sections.enumerated().map { ($1.file, $0) }) { first, _ in first } : [:]
        let heights = content.sections.map { section -> [CGFloat] in
            guard let index = shown[section.file] else { return section.rows.map { height(of: $0, in: section) } }
            let old = rows.sections[index]
            let oldHeights = rows.rowHeights(ofSection: index)
            if section.hasHeights(of: old) { return oldHeights }
            // Measures only the changed file's new rows, and reuses the heights of its other rows.
            let oldRows = old.digits == section.digits && old.badges == section.badges
                ? Dictionary(old.rows.enumerated().map { ($1.id, $0) }) { first, _ in first } : [:]
            return section.rows.map { row in
                if let index = oldRows[row.id], row.hasHeight(of: old.rows[index]) { return oldHeights[index] }
                return height(of: row, in: section)
            }
        }
        return DiffScrollLayout(sections: content.sections, headerHeight: content.headerHeight, rowHeights: heights)
    }

    private func height(of row: DiffRow, in section: DiffSection) -> CGFloat {
        let (metrics, width) = (content.metrics, laidOutSize.width)
        switch row.kind {
        case .unified, .split:
            let badge = row.cells.first.flatMap { section.badges[$0.line.numbers] }
            return lineRowHeight(rowSides(of: row, badge: badge, digits: section.digits, width: width, metrics: metrics), metrics: metrics)
        case .hunk:
            return HunkRow.height(metrics: metrics)
        case .notice(let notice):
            if let height = noticeHeights[notice] { return height }
            let height = UIHostingController(rootView: NoticeRow(notice: notice) {})
                .sizeThatFits(in: CGSize(width: width, height: .greatestFiniteMagnitude)).height.rounded(.up)
            noticeHeights[notice] = height
            return height
        case .card(let card):
            return height(of: card, digits: section.digits)
        }
    }

    // MARK: Cards

    /// Returns the x position where the code starts in the lines above a card.
    private func codeX(digits: Int) -> CGFloat {
        content.metrics.gutterWidth(digits: digits, columns: 2) + content.metrics.markerWidth
    }

    private func height(of card: ReviewCard, digits: Int) -> CGFloat {
        let replies = if case .thread(let thread, _) = card { review?.layout.replies[thread.id] ?? [] } else { [DraftComment]() }
        let space = ReviewCardView.space(inWidth: laidOutSize.width, codeX: codeX(digits: digits))
        return files.cardHeights.height(of: card, replies: replies, in: space).rounded(.up)
    }

    /// Saves a card's height. Updates the layout once, after all the cards that changed in this turn of the
    /// run loop have reported.
    private func measured(_ card: ReviewCard, in space: CardHeights.Space, height: CGFloat) {
        files.cardHeights[CardHeights.Item(card), space] = height
        guard !needsCardHeights else { return }
        needsCardHeights = true
        Task { [weak self] in self?.updateCardHeights() }
    }

    /// Sets the cards' rows to their measured heights. Adjusts the scroll offset so the text that the user is
    /// reading stays in place. A scroll in progress continues.
    private func updateCardHeights() {
        needsCardHeights = false
        guard let new = rows.resizingCards({ height(of: $0, digits: $1.digits) }) else { return }
        let old = rows, offset = collectionView.contentOffset.y
        // Leave `contentSizeAdjustment` unset. After a batch update, UIKit can add the adjustment to a size of
        // zero, and the list then jumps to the top. UIKit reads the new size from the layout instead.
        let context = UICollectionViewLayoutInvalidationContext()
        context.contentOffsetAdjustment = CGPoint(x: 0, y: old.visibleTop(keeping: offset, in: new) - offset)
        layout.rows = new
        layout.invalidateLayout(with: context)
    }

    private func view(of card: ReviewCard, in section: DiffSection) -> ReviewCardView? {
        guard let review else { return nil }
        let (width, codeX) = (laidOutSize.width, codeX(digits: section.digits))
        let space = ReviewCardView.space(inWidth: width, codeX: codeX)
        return ReviewCardView(card: card, files: files, review: review, width: width, codeX: codeX, scroll: cards.scroll) { [weak self] in
            self?.measured(card, in: space, height: $0)
        }
    }

    /// Creates the views of the cards near the screen, so the comments can render before the cards scroll into
    /// view. Creating several views at once drops frames, so this method waits about one frame after each view.
    /// It returns when a fast scroll starts.
    private func prepareCards() async {
        defer { preparing = nil }
        while collectionView.window != nil, !cards.scroll.isFast {
            let places = rows.cardsToPrepare(visibleTop: visibleTop, height: collectionView.bounds.height)
            guard let place = places.first(where: { !cards.hasView(of: rows.id(of: $0)) }), let row = place.row else { return }
            let section = rows.sections[place.section]
            guard case .card(let card) = section.rows[row].kind, let view = view(of: card, in: section) else { return }
            cards.prepare(view, of: section.rows[row].id, height: rows.height(of: place), under: collectionView.viewController)
            try? await Task.sleep(for: .milliseconds(16))
        }
    }

    private func configureVisibleCells() {
        for indexPath in collectionView.indexPathsForVisibleItems {
            guard let cell = collectionView.cellForItem(at: indexPath) else { continue }
            configure(cell, at: indexPath)
        }
    }

    private func configure(_ cell: UICollectionViewCell, at indexPath: IndexPath) {
        let section = rows.sections[indexPath.section]
        let row = section.rows[indexPath.item]
        switch row.kind {
        case .unified(let line):
            let numbers = line.line.numbers
            guard let cell = cell as? LineRowCell else { break }
            cell.show(
                row, path: section.path, digits: section.digits, metrics: content.metrics, badge: section.badges[numbers],
                hasNewComments: section.newLines.contains(numbers), mark: content.mark?.row == row.id ? content.mark?.range : nil,
                isInSelection: content.selectionFile == section.file && content.selection.contains(numbers)
            )
            cell.lookUp = { [weak self] identifier in self?.lookUp(identifier, on: row.id, in: section.path) }
            cell.startComment = { [weak self] in self?.review?.startComment(file: section.file, from: line.line, to: line.line) }
        case .hunk(let header):
            cell.contentConfiguration = UIHostingConfiguration { [weak self, metrics = content.metrics] in
                HunkRow(header: header, metrics: metrics) { self?.file(section.file)?.expand(region: header.region, $0) }
            }
            .margins(.all, 0)
        case .notice(let notice):
            cell.contentConfiguration = UIHostingConfiguration { [weak self] in
                NoticeRow(notice: notice) {
                    guard let self, let file = self.file(section.file) else { return }
                    self.files.model.showLargeDiff(file)
                }
            }
            .margins(.all, 0)
        case .card(let card):
            guard let cell = cell as? CardCell, let view = view(of: card, in: section) else { break }
            cards.show(view, of: row.id, in: cell, under: collectionView.viewController)
        case .split:
            // The iOS diff is unified, so no file has a split row.
            break
        }
    }

    private func file(_ id: FileDiff.ID) -> FileModel? { files.model.files.first { $0.id == id } }

    // MARK: Collection view

    func numberOfSections(in collectionView: UICollectionView) -> Int { rows.sections.count }

    func collectionView(_ collectionView: UICollectionView, numberOfItemsInSection section: Int) -> Int {
        rows.sections[section].rows.count
    }

    func collectionView(_ collectionView: UICollectionView, cellForItemAt indexPath: IndexPath) -> UICollectionViewCell {
        let row = rows.sections[indexPath.section].rows[indexPath.item]
        let cell: UICollectionViewCell = switch row.kind {
        case .unified, .split: collectionView.dequeueConfiguredReusableCell(using: lineCell, for: indexPath, item: row)
        case .hunk, .notice: collectionView.dequeueConfiguredReusableCell(using: hostedCell, for: indexPath, item: row)
        case .card: collectionView.dequeueConfiguredReusableCell(using: cardCell, for: indexPath, item: row)
        }
        // The collection view can create a cell before it adds the cell to the window. A prepared card would stop
        // rendering in that cell, so `willDisplay` puts the card in its cell instead.
        if !(cell is CardCell) { configure(cell, at: indexPath) }
        return cell
    }

    func collectionView(
        _ collectionView: UICollectionView, viewForSupplementaryElementOfKind kind: String, at indexPath: IndexPath
    ) -> UICollectionReusableView {
        let cell = collectionView.dequeueConfiguredReusableSupplementary(using: headerCell, for: indexPath)
        // The header reads the file's model, so SwiftUI updates it without the collection view.
        if let file = file(rows.sections[indexPath.section].file) {
            cell.contentConfiguration = UIHostingConfiguration { [files] in FileHeader(file: file, files: files) }.margins(.all, 0)
        }
        return cell
    }

    /// Configures a cell again as its row scrolls in. The collection view builds a cell before
    /// its row is on screen, and `show(_:)` redraws only the cells on screen, so a cell built
    /// early can have old content.
    func collectionView(_ collectionView: UICollectionView, willDisplay cell: UICollectionViewCell, forItemAt indexPath: IndexPath) {
        guard rows.sections.indices.contains(indexPath.section), rows.sections[indexPath.section].rows.indices.contains(indexPath.item)
        else { return }
        configure(cell, at: indexPath)
    }

    // MARK: Scroll position

    /// The height of the part of the view that the tab bar and the definition sheet don't cover.
    private var visibleHeight: CGFloat { collectionView.bounds.height - collectionView.adjustedContentInset.bottom }

    /// Lays out the rows when the view gets a width and when its width changes, such as when the
    /// device rotates. The row that was at the top stays at the top. When only the height changes,
    /// UIKit keeps the middle of the view in place, so the rows go back to where they were.
    private func didLayout() {
        let size = collectionView.bounds.size
        guard size.width > 0, size.height > 0 else { return }
        // The room depends on the view's height, which changes on rotation.
        setSheetRoom(hasSheetRoom)
        guard size != laidOutSize else { return }
        let hasNewWidth = size.width != laidOutSize.width
        laidOutSize = size
        if hasNewWidth {
            noticeHeights = [:]
            cards.releasePrepared()
            layout.rows = scrollLayout(reusingHeights: false)
            collectionView.reloadData()
            layout.invalidateLayout()
            if let row = files.topRow { scroll(to: row, at: .top) }
        } else {
            collectionView.contentOffset.y = lowered(visibleTop, in: rows)
        }
        followRequest()
        rowsMoved()
    }

    /// Scrolls to the row of the content's request, unless the diff has already followed it.
    private func followRequest() {
        guard let request = content.request, request.serial != files.followedRequest else { return }
        files.followedRequest = request.serial
        scroll(to: request.row, at: request.anchor)
    }

    private func scroll(to row: RowID, at anchor: DiffScrollState.Request.Anchor) {
        guard let top = rows.visibleTop(showing: row, at: anchor, visibleHeight: visibleHeight) else { return }
        collectionView.contentOffset.y = lowered(top, in: rows)
    }

    /// Limits `top` to the positions that a scroll can stop at.
    private func lowered(_ top: CGFloat, in rows: DiffScrollLayout) -> CGFloat {
        max(min(top, rows.height - visibleHeight), 0)
    }

    func scrollViewDidScroll(_ scrollView: UIScrollView) {
        // A resize moves the rows before `didLayout()` puts them back.
        guard scrollView.bounds.size == laidOutSize else { return }
        rowsMoved()
    }

    /// Saves the row at the top, and loads the files near the screen when the scroll settles.
    private func rowsMoved() {
        visibleTop = collectionView.contentOffset.y
        guard let place = rows.topPlace(visibleTop: visibleTop) else { return }
        let row = rows.id(of: place)
        if row != files.topRow {
            files.topRow = row
            files.model.visibleRowsChanged([row])
        }
        if settling == nil { settling = Task { [weak self] in await self?.loadWhenSettled() } }
    }

    /// Checks the scroll's speed every `settlingInterval` seconds. When the scroll is slow or stopped,
    /// tells the model which files are near the screen, and lets the cards render their comments. Releases the
    /// views of cards far from the screen, and starts `prepareCards()`. Returns when the rows stop moving.
    private func loadWhenSettled() async {
        defer { settling = nil }
        var last = visibleTop, distance: CGFloat
        repeat {
            try? await Task.sleep(for: .seconds(Self.settlingInterval))
            distance = visibleTop - last
            last = visibleTop
            let near = rows.filesToLoad(
                visibleTop: visibleTop, height: collectionView.bounds.height, scrolled: distance, in: Self.settlingInterval
            )
            if let near, near != files.model.nearFiles { files.model.nearFiles = near }
            if cards.scroll.isFast != (near == nil) { cards.scroll.isFast = near == nil }
            // This range extends half a screen height past the range of `prepareCards()` in each direction. If the
            // ranges were equal, the app could release and recreate a view each time the user scrolled a little
            // back and forth.
            let height = collectionView.bounds.height
            cards.release { !rows.shows($0, from: visibleTop - 1.5 * height, to: visibleTop + 3.5 * height) }
            if preparing == nil { preparing = Task { [weak self] in await self?.prepareCards() } }
        } while distance != 0
    }

    // MARK: Taps

    /// Returns the row at `point` and its section, or nil when the point is on a header or outside
    /// the rows.
    private func row(at point: CGPoint) -> (section: DiffSection, row: DiffRow, indexPath: IndexPath)? {
        // `indexPathForItem(at:)` finds the row under a stuck header too.
        let isOnHeader = collectionView.visibleSupplementaryViews(ofKind: UICollectionView.elementKindSectionHeader)
            .contains { $0.frame.contains(point) }
        // After a reload and until the next layout, `indexPathForItem(at:)` can return a row that no longer exists.
        guard !isOnHeader, let indexPath = collectionView.indexPathForItem(at: point), rows.sections.indices.contains(indexPath.section),
              rows.sections[indexPath.section].rows.indices.contains(indexPath.item)
        else { return nil }
        let section = rows.sections[indexPath.section]
        return (section, section.rows[indexPath.item], indexPath)
    }

    /// Returns the code line at `point`, with its file, or nil when the row there isn't a code line.
    private func line(at point: CGPoint) -> (file: FileDiff.ID, line: DiffLine)? {
        guard let (section, row, _) = row(at: point), case .unified(let cell) = row.kind else { return nil }
        return (section.file, cell.line)
    }

    /// Returns the line whose comment badge is at `point`. A line has a badge when it has threads,
    /// pending comments, or the comment being written. The badge is at the end of its line.
    private func badgedLine(at point: CGPoint) -> (file: FileDiff.ID, line: DiffLine)? {
        guard point.x > laidOutSize.width - Theme.tapSize, let (section, row, _) = row(at: point),
              case .unified(let cell) = row.kind, section.badges[cell.line.numbers] != nil
        else { return nil }
        return (section.file, cell.line)
    }

    /// Returns the line whose badge is just below `point`. A line is shorter than `Theme.tapSize`, so a
    /// tap on the end of the line above a badge also counts as a tap on the badge. The tap area extends
    /// up only, because the row below the badge is usually a card.
    private func badgedLine(below point: CGPoint) -> (file: FileDiff.ID, line: DiffLine)? {
        guard let (_, row, indexPath) = row(at: point), case .unified = row.kind,
              let bottom = collectionView.layoutAttributesForItem(at: indexPath)?.frame.maxY,
              bottom - point.y < Theme.tapSize - content.metrics.lineHeight
        else { return nil }
        return badgedLine(at: CGPoint(x: point.x, y: bottom + 1))
    }

    /// Finds the identifier that a code line draws at `point`, and returns it with the line's cell,
    /// row, and path. Returns nil when the point isn't on an identifier.
    private func identifier(at point: CGPoint) -> (identifier: Identifier, cell: LineRowCell, row: RowID, path: String)? {
        guard let (section, row, indexPath) = row(at: point),
              let cell = collectionView.cellForItem(at: indexPath) as? LineRowCell,
              let identifier = cell.identifier(at: collectionView.convert(point, to: cell))
        else { return nil }
        return (identifier, cell, row.id, section.path)
    }

    /// Starts a comment on the line whose badge was tapped, or looks up the tapped identifier.
    @objc private func tapped(_ recognizer: UITapGestureRecognizer) {
        let point = recognizer.location(in: collectionView)
        if let (file, line) = badgedLine(at: point) {
            review?.write(on: line, in: file)
            return
        }
        guard let (identifier, cell, row, path) = identifier(at: point) else {
            if let (file, line) = badgedLine(below: point) { review?.write(on: line, in: file) }
            return
        }
        lookUp(identifier, on: row, in: path)
        // The definition sheet covers the lower half of the diff, so a line there moves up to stay in view.
        setSheetRoom(true)
        let height = collectionView.bounds.height
        if cell.frame.minY - collectionView.contentOffset.y > height * 0.35 {
            // The line stays clear of its file's header, which is stuck to the top.
            let header = rows.headerHeight + content.metrics.lineHeight
            let offset = min(cell.frame.minY - max(height * 0.2, header), lowestOffset)
            collectionView.setContentOffset(CGPoint(x: collectionView.contentOffset.x, y: offset), animated: true)
        }
    }

    private func lookUp(_ identifier: Identifier, on row: RowID, in path: String) {
        files.lookUp(identifier.name, at: SymbolMark(row: row, range: identifier.range), in: path)
    }

    /// The content offset that shows the end of the rows.
    private var lowestOffset: CGFloat { max(rows.height - visibleHeight, 0) }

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

    /// Lets the tap recognizer receive a touch only on an identifier or a comment badge, and the
    /// long press only on a code line. The buttons of a header, a hunk's row, a notice, and a card
    /// then handle their own touches.
    func gestureRecognizer(_ recognizer: UIGestureRecognizer, shouldReceive touch: UITouch) -> Bool {
        let point = touch.location(in: collectionView)
        if recognizer is UILongPressGestureRecognizer { return line(at: point) != nil }
        return badgedLine(at: point) != nil || identifier(at: point) != nil || badgedLine(below: point) != nil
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
            // A comment's lines are all in one file, so a drag into another file leaves the range as it is.
            if let pressed, pressed.file == review.dragOrigin?.file { review.drag(over: [pressed.line]) }
        case .ended:
            review.endDrag(extendsSelection: false)
        default:
            review.cancelDrag()
        }
    }
}

extension UIView {
    /// The view controller that the view is in.
    fileprivate var viewController: UIViewController? {
        sequence(first: self as UIResponder, next: \.next).lazy.compactMap { $0 as? UIViewController }.first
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
        if let spoken = badge?.spoken(hasNewComments: hasNewComments) { label += ". " + spoken }
        accessibilityLabel = label
        // A tap on the badge starts a comment, and VoiceOver's double tap sends that tap.
        accessibilityHint = badge == nil ? nil : "Starts a comment"
    }

    private var sides: [LineSide] {
        row.map { rowSides(of: $0, badge: badge, digits: digits, width: bounds.width, metrics: metrics) } ?? []
    }

    private var identifiers: [Identifier] {
        guard let line = row?.cells.first?.line else { return [] }
        return Syntax.identifiers(in: line.text, language: Language(path: path)).lines.first ?? []
    }

    /// Returns the identifier that the user tapped. `point` is in the cell's coordinates.
    func identifier(at point: CGPoint) -> Identifier? {
        guard let side = sides.first, let cell = side.cell else { return nil }
        let identifiers = identifiers
        guard !identifiers.isEmpty else { return nil }
        let layout = CodeLayout(LineRowPainter.codeString(cell.text, metrics: metrics), width: side.codeWidth, metrics: metrics)
        let local = CGPoint(x: point.x - side.codeX, y: point.y - DiffMetrics.rowPadding)
        return layout.tappedIdentifier(at: local, in: cell.line.text, among: identifiers)
    }

    /// The point that VoiceOver's double tap taps. On a line with a badge, the point is on the
    /// badge, so the double tap starts a comment. On a line without a badge, the point is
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
                LineRowPainter.drawMark(
                    of: mark, in: cell.line.text, layout: CodeLayout(text.code, width: side.codeWidth, metrics: metrics),
                    at: CGPoint(x: side.codeX, y: DiffMetrics.rowPadding)
                )
            }
            LineRowPainter.drawText(text, of: cell.line, side: side, metrics: metrics, scale: scale, isDark: isDark)
            guard let badge else { continue }
            let badgeRect = LineRowPainter.badgeRect(of: badge, side: side, metrics: metrics)
            LineRowPainter.drawBadge(badge, in: badgeRect, metrics: metrics)
            if hasNewComments { LineRowPainter.drawNewDot(onBadgeIn: badgeRect) }
        }
    }
}
#endif
