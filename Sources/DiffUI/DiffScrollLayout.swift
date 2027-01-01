import DiffKit
import Foundation
import GitHubKit

/// One file in the iOS diff's scroll. It has the rows that show under the file's header, and the
/// values that the rows' gutters show.
struct DiffSection: Equatable {
    let diff: FileDiff
    /// Empty while the file is collapsed to its header.
    var rows: [DiffRow] = []
    /// How many digits a line number is padded to.
    var digits = 3
    /// The comment badge of each line that has comments.
    var badges: [DiffLine.Numbers: LineBadge] = [:]
    /// The lines with a comment added since the user's last visit.
    var newLines: Set<DiffLine.Numbers> = []

    var file: FileDiff.ID { diff.id }
    /// The file's path, which determines the language of its code.
    var path: String { diff.path }

    /// Returns the comment badge of each side of a row. An unchanged line has its badge on the new side.
    func badges(of row: DiffRow) -> [DiffKit.DiffSide: LineBadge] {
        guard !badges.isEmpty else { return [:] }
        return row.cells.reduce(into: [:]) { $0[$1.line.numbers.side] = badges[$1.line.numbers] }
    }

    /// Returns whether each row has the same height, at every width, as the row at the same index
    /// in `other`.
    func hasHeights(of other: DiffSection) -> Bool {
        guard file == other.file, digits == other.digits, badges == other.badges, rows.count == other.rows.count else { return false }
        // Most updates change one file. The rows of every other file share storage with the old
        // rows, so `==` compares them in constant time.
        return rows == other.rows || zip(rows, other.rows).allSatisfy { $0.id == $1.id && $0.hasHeight(of: $1) }
    }
}

extension DiffRow {
    /// The text that the row shows. It leaves out the line numbers, because they change when a push
    /// adds a line above the row.
    fileprivate var text: String {
        switch kind {
        case .unified(let cell), .split(_, let cell?), .split(let cell?, nil):
            switch cell.line.kind {
            case .addition: "+" + cell.line.text
            case .deletion: "-" + cell.line.text
            case .context: " " + cell.line.text
            }
        case .hunk(let header): "@@" + header.heading
        case .card(.thread(let thread, _), _): "thread " + thread.id
        case .card(.draft(let draft), _): "draft \(draft.id)"
        case .notice, .split(nil, nil): ""
        }
    }
}

/// Matches the rows that are in both `old` and `new`. Returns a dictionary from each row's index in
/// `old` to its index in `new`.
///
/// It first matches the keys that occur once in each array. From each match, it then compares the
/// rows above and below, and matches them while their keys are equal. That step matches repeated
/// keys, such as blank lines.
func matchingRows<Key: Hashable>(from old: [Key], to new: [Key]) -> [Int: Int] {
    let newIndexes = Dictionary(grouping: new.indices) { new[$0] }
    var matches: [Int: Int] = [:]
    for (key, indexes) in Dictionary(grouping: old.indices, by: { old[$0] }) {
        guard indexes.count == 1, let found = newIndexes[key], found.count == 1 else { continue }
        matches[indexes[0]] = found[0]
        for step in [-1, 1] {
            var (oldIndex, newIndex) = (indexes[0] + step, found[0] + step)
            while old.indices.contains(oldIndex), new.indices.contains(newIndex), matches[oldIndex] == nil, old[oldIndex] == new[newIndex] {
                matches[oldIndex] = newIndex
                oldIndex += step
                newIndex += step
            }
        }
    }
    return matches
}

/// Builds the iOS diff's sections, one for each file in the diff's order. The cards of a line's threads and
/// pending comments follow the line's row. When both lines of a split row have cards, the deleted line's cards are first.
///
/// - Parameter expanded: The resolved threads that the user has expanded.
@MainActor
func diffSections(
    files: [FileModel], review: ReviewLayout?, expanded: Set<ReviewThread.ID> = [], writing: ReviewModel.LineRef?, isNew: (Comment) -> Bool
) -> [DiffSection] {
    let badges = review?.badges(writing: writing) ?? [:]
    return files.map { file in
        var rows = file.isCollapsed ? [] : file.rows
        if !rows.isEmpty, let cards = review?.cards(in: file.id, expanded: expanded), !cards.isEmpty {
            var cardRows: [Int: [DiffRow]] = [:]
            for (line, cards) in cards {
                guard let index = rows.firstIndex(showing: RowID(file: file.id, item: .line(line))) else { continue }
                let new = cards.map { DiffRow(id: RowID(file: file.id, item: $0.id), kind: .card($0, side: line.side)) }
                cardRows[index] = line.side == .left ? new + (cardRows[index] ?? []) : (cardRows[index] ?? []) + new
            }
            rows = rows.enumerated().flatMap { [$1] + (cardRows[$0] ?? []) }
        }
        return DiffSection(
            diff: file.diff, rows: rows, digits: file.gutterDigits,
            badges: badges[file.id] ?? [:], newLines: review?.lines(in: file.id, withCommentWhere: isNew) ?? []
        )
    }
}

/// Returns the line at the top of the iOS diff, such as "2 of 35 viewed · +235 −62".
func viewedSummary(viewed: Int, of files: Int, additions: Int, deletions: Int) -> String {
    "\(viewed) of \(files) viewed · +\(additions) −\(deletions)"
}

/// Where each header and row of the iOS diff is, in points from the top of the scroll.
///
/// A file's header sticks to the top of the screen while the file's rows scroll under it. So a
/// header has two positions: where it is in the scroll, and where it shows. Functions that take
/// a `visibleTop` need the position in the scroll of the top edge of the screen's diff, which is
/// the collection view's content offset.
struct DiffScrollLayout {
    /// A header or a row, by index.
    struct Place: Equatable {
        let section: Int
        /// Nil for the section's header.
        let row: Int?
    }

    private(set) var sections: [DiffSection]
    let headerHeight: CGFloat
    /// The top of each section, then the end of the last one.
    private let sectionTops: [CGFloat]
    /// For each section, the top of each row from the section's top, then the section's height.
    private let rowTops: [[CGFloat]]

    /// - Parameter rowHeights: The heights of each section's rows.
    init(sections: [DiffSection] = [], headerHeight: CGFloat = 0, rowHeights: [[CGFloat]] = []) {
        self.sections = sections
        self.headerHeight = headerHeight
        rowTops = rowHeights.map { heights in
            heights.reduce(into: [headerHeight]) { $0.append($0[$0.count - 1] + $1) }
        }
        sectionTops = rowTops.reduce(into: [0]) { $0.append($0[$0.count - 1] + $1[$1.count - 1]) }
    }

    /// Returns a copy of this layout that shows `sections`. Each new row must have the same height
    /// as the row that it replaces.
    func showing(_ sections: [DiffSection]) -> DiffScrollLayout {
        var layout = self
        layout.sections = sections
        return layout
    }

    /// Returns a copy of this layout in which the cards have the heights that `height` returns. Returns nil
    /// when every card already has that height.
    func resizingCards(_ height: (ReviewCard, DiffKit.DiffSide, DiffSection) -> CGFloat) -> DiffScrollLayout? {
        var hasChanged = false
        let heights = sections.indices.map { section in
            zip(sections[section].rows, rowHeights(ofSection: section)).map { row, old in
                guard case .card(let card, let side) = row.kind else { return old }
                let new = height(card, side, sections[section])
                if new != old { hasChanged = true }
                return new
            }
        }
        return hasChanged ? DiffScrollLayout(sections: sections, headerHeight: headerHeight, rowHeights: heights) : nil
    }

    /// The height of the whole scroll.
    var height: CGFloat { sectionTops[sections.count] }

    // MARK: Positions

    /// Returns the position in the scroll of the top of a header or a row.
    func top(of place: Place) -> CGFloat {
        sectionTops[place.section] + (place.row.map { rowTops[place.section][$0] } ?? 0)
    }

    func height(of place: Place) -> CGFloat {
        guard let row = place.row else { return headerHeight }
        return rowTops[place.section][row + 1] - rowTops[place.section][row]
    }

    func rowHeights(ofSection section: Int) -> [CGFloat] {
        zip(rowTops[section].dropFirst(), rowTops[section]).map { $0 - $1 }
    }

    /// Computes the position where a section's header shows. The header sticks to `visibleTop`
    /// while the section's rows scroll under it. Then the end of the section pushes the header off.
    func shownHeaderTop(ofSection section: Int, visibleTop: CGFloat) -> CGFloat {
        max(sectionTops[section], min(visibleTop, sectionTops[section + 1] - headerHeight))
    }

    // MARK: Searches

    /// Finds the sections that have a header or a row between two positions.
    func sections(from minY: CGFloat, to maxY: CGFloat) -> Range<Int> {
        overlapping(sectionTops, from: minY, to: maxY)
    }

    /// Finds the rows of a section between two positions in the scroll.
    func rows(ofSection section: Int, from minY: CGFloat, to maxY: CGFloat) -> Range<Int> {
        let top = sectionTops[section]
        return overlapping(rowTops[section], from: minY - top, to: maxY - top)
    }

    /// Returns the first row or header that shows, whole or in part, below the header at the top of
    /// the screen. Returns a file's header when that header isn't stuck, or when the file is
    /// collapsed.
    func topPlace(visibleTop: CGFloat) -> Place? {
        guard !sections.isEmpty else { return nil }
        let section = min(sections(from: visibleTop, to: .greatestFiniteMagnitude).lowerBound, sections.count - 1)
        if sections[section].rows.isEmpty || sectionTops[section] >= visibleTop { return Place(section: section, row: nil) }
        let row = rows(ofSection: section, from: visibleTop + headerHeight, to: .greatestFiniteMagnitude).lowerBound
        if row < sections[section].rows.count { return Place(section: section, row: row) }
        // The next file's header has pushed this file's header partly off the screen, and this
        // file's header covers the file's last rows.
        return section + 1 < sections.count ? Place(section: section + 1, row: nil) : Place(section: section, row: row - 1)
    }

    /// Returns the files whose colors and hidden lines should load. These are the expanded files on the
    /// screen or within one screen height of it. Returns nil while the user scrolls faster than one
    /// screen height a second, so a fling doesn't load the files that it passes.
    /// - Parameters:
    ///   - distance: How far the diff scrolled in the last `time` seconds.
    func filesToLoad(visibleTop: CGFloat, height: CGFloat, scrolled distance: CGFloat, in time: TimeInterval) -> [FileDiff.ID]? {
        guard abs(distance) <= height * time else { return nil }
        return sections(from: visibleTop - height, to: visibleTop + 2 * height)
            .filter { !sections[$0].rows.isEmpty }.map { sections[$0].file }
    }

    /// Returns the off-screen cards that are less than one screen height above the screen or less than two
    /// screen heights below it, the nearest card first. The diff creates the views of these cards before the
    /// cards scroll into view.
    func cardsToPrepare(visibleTop: CGFloat, height: CGFloat) -> [Place] {
        let (minY, maxY) = (visibleTop - height, visibleTop + 3 * height)
        let cards = sections(from: minY, to: maxY).flatMap { section in
            rows(ofSection: section, from: minY, to: maxY).compactMap { row -> (place: Place, distance: CGFloat)? in
                guard case .card = sections[section].rows[row].kind else { return nil }
                let place = Place(section: section, row: row)
                let top = top(of: place)
                return (place, max(top - (visibleTop + height), visibleTop - top - self.height(of: place)))
            }
        }
        return cards.filter { $0.distance >= 0 }.sorted { $0.distance < $1.distance }.map(\.place)
    }

    /// Returns the ID of a header or a row. The ID stays the same when the places around it change.
    func id(of place: Place) -> RowID {
        place.row.map { sections[place.section].rows[$0].id } ?? RowID(file: sections[place.section].file, item: .header)
    }

    /// Finds the header or row with an ID. For a deleted line's ID, finds the row that shows the line in
    /// either layout. Returns the file's header when the file is collapsed or no longer has the row.
    /// Returns nil when the diff no longer has the file.
    func place(of id: RowID) -> Place? {
        guard let section = sections.firstIndex(where: { $0.file == id.file }) else { return nil }
        return Place(section: section, row: id.item == .header ? nil : sections[section].rows.firstIndex(showing: id))
    }

    /// Returns whether any part of a row is between two positions in the scroll. Returns false for a row that
    /// is no longer in the diff.
    func shows(_ id: RowID, from minY: CGFloat, to maxY: CGFloat) -> Bool {
        guard let place = place(of: id), place.row != nil else { return false }
        return top(of: place) < maxY && top(of: place) + height(of: place) > minY
    }

    // MARK: Scrolling

    /// Returns the `visibleTop` that shows a row. The row goes directly under its file's header, or
    /// in the middle of the space below the header.
    func visibleTop(showing id: RowID, at anchor: DiffScrollState.Request.Anchor, visibleHeight: CGFloat) -> CGFloat? {
        guard let place = place(of: id) else { return nil }
        guard place.row != nil else { return top(of: place) }
        let room = visibleHeight - headerHeight - height(of: place)
        return top(of: place) - headerHeight - (anchor == .center ? max(room / 2, 0) : 0)
    }

    /// Returns the `visibleTop` that keeps the user's place on the screen when `new` replaces this
    /// layout.
    ///
    /// The first row on the screen stays where it is. When `new` doesn't have that row, the
    /// nearest row or header above it stays instead. So a file that collapses while its header
    /// is stuck leaves the header at the top, with the next file under it.
    ///
    /// When a file has a new diff, the function matches the file's rows by their text, because a
    /// line's number changes when a push adds or removes lines above it.
    func visibleTop(keeping visibleTop: CGFloat, in new: DiffScrollLayout) -> CGFloat {
        guard let start = topPlace(visibleTop: visibleTop) else { return visibleTop }
        let newSections = Dictionary(new.sections.enumerated().map { ($1.file, $0) }) { first, _ in first }

        for section in stride(from: start.section, through: 0, by: -1) {
            guard let newSection = newSections[sections[section].file] else { continue }
            let rows = sections[section].rows, after = new.sections[newSection]
            let hasSameDiff = sections[section].diff == after.diff
            let newRows = hasSameDiff
                ? matchingRows(from: rows.map(\.id), to: after.rows.map(\.id))
                : matchingRows(from: rows.map(\.text), to: after.rows.map(\.text))
            let last = section == start.section ? start.row ?? -1 : rows.count - 1
            for row in stride(from: last, through: 0, by: -1) {
                // In the split layout, a deleted line can share its row with an added line.
                guard let newRow = newRows[row] ?? (hasSameDiff ? after.rows.firstIndex(showing: rows[row].id) : nil) else { continue }
                let (place, newPlace) = (Place(section: section, row: row), Place(section: newSection, row: newRow))
                let moved = new.top(of: newPlace) - top(of: place)
                // When the user scrolls up, a card enters at the top of the screen, and its height is measured
                // then. The text that the user is reading is below the card, so keep the card's bottom in place.
                // When the user expands or collapses a card, keep its header in place instead.
                if case .card = rows[row].kind, after.rows[newRow].hasHeight(of: rows[row]), top(of: place) < visibleTop + headerHeight {
                    return visibleTop + moved + new.height(of: newPlace) - height(of: place)
                }
                return visibleTop + moved
            }
            return visibleTop + new.sectionTops[newSection] - shownHeaderTop(ofSection: section, visibleTop: visibleTop)
        }
        return visibleTop
    }
}

/// Returns the indexes of the spans that overlap `minY..<maxY`. Span `i` goes from `edges[i]` to
/// `edges[i + 1]`, and the edges are in ascending order. The range is empty when no span overlaps.
private func overlapping(_ edges: [CGFloat], from minY: CGFloat, to maxY: CGFloat) -> Range<Int> {
    /// Counts the edges at the start of `edges` that satisfy `isBefore`.
    func count(where isBefore: (CGFloat) -> Bool) -> Int {
        var low = 0, high = edges.count
        while low < high {
            let middle = (low + high) / 2
            if isBefore(edges[middle]) { low = middle + 1 } else { high = middle }
        }
        return low
    }
    let first = max(count { $0 <= minY } - 1, 0)
    return first..<max(first, min(count { $0 < maxY }, edges.count - 1))
}
