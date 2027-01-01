import DiffKit
import Foundation

/// How changed lines are arranged.
public enum DiffLayout: String, Sendable, Hashable, CaseIterable {
    /// One column: deletions above the additions that replace them.
    case unified
    /// Two columns: the old file on the left, the new file on the right.
    case split
}

/// Identifies a row in the diff list. Stable across reloads, so the table keeps
/// rows, their measured heights, and the scroll position when the diff changes around them.
struct RowID: Hashable, Sendable {
    enum Item: Hashable, Sendable {
        /// The file's sticky header.
        case header
        /// A code line. A split row uses its new-side line, or the old-side
        /// line when it has no new side, so most IDs are the same in both layouts.
        case line(DiffLine.Numbers)
        /// The header above the hunk that starts at these lines.
        case hunk(oldStart: Int, newStart: Int)
        /// The expander after the last hunk.
        case end
        case notice(Int)
        /// The file's rendered Markdown, shown in place of its lines.
        case rendered
        /// The gap after the file.
        case spacer
        /// The iOS diff's card for a review thread.
        case thread(String)
        /// The iOS diff's card for a pending comment.
        case draft(UUID)
    }

    let file: FileDiff.ID
    let item: Item
}

/// One code line with its styled text.
struct LineCell: Hashable, Sendable {
    let line: DiffLine
    let text: AttributedString
}

/// The row above a hunk (or after the last one). It shows the `@@` range and
/// the controls that reveal the unchanged lines hidden at that point.
struct HunkHeader: Hashable, Sendable {
    /// Index of the hidden region: the hunk the row sits above, or
    /// `hunks.count` for the row after the last hunk.
    let region: Int
    /// `@@ -1,5 +1,7 @@`, or empty for the row after the last hunk.
    let range: String
    /// The enclosing function git printed after the range. May be empty.
    let heading: String
    /// Unchanged lines still hidden here. 0 until the file's text is loaded.
    let hidden: Int
    /// Whether lines can be revealed toward the hunk above (false at the top of the file).
    let canExpandDown: Bool
    /// Whether lines can be revealed toward the hunk below (false after the last hunk).
    let canExpandUp: Bool

    /// A button that reveals hidden lines.
    struct Expander: Hashable {
        let title: String
        /// The name of the control's SF Symbol.
        let symbol: String
        let amount: Expansion
    }

    /// The number of lines that a "Show 20 More Lines" button reveals.
    static let step = 20

    /// Lists the row's buttons in order. When more than `step` lines are hidden, the list
    /// starts with the buttons that reveal `step` lines from an end that borders a hunk. The
    /// last button reveals every hidden line. The list is empty when nothing is hidden.
    var expanders: [Expander] {
        guard hidden > 0 else { return [] }
        var expanders: [Expander] = []
        if hidden > Self.step {
            if canExpandDown {
                expanders.append(Expander(
                    title: "Show \(Self.step) More Lines Below the Previous Change", symbol: "chevron.down", amount: .down(Self.step)
                ))
            }
            if canExpandUp {
                expanders.append(Expander(
                    title: "Show \(Self.step) More Lines Above the Next Change", symbol: "chevron.up", amount: .up(Self.step)
                ))
            }
        }
        let all = hidden == 1 ? "Show the Hidden Line" : "Show All \(hidden) Hidden Lines"
        return expanders + [Expander(title: all, symbol: "arrow.up.and.down", amount: .all)]
    }

    /// The text that the row shows for the number of hidden lines, such as "3 hidden lines".
    /// Empty when nothing is hidden.
    var hiddenLabel: String {
        hidden == 0 ? "" : hidden == 1 ? "1 hidden line" : "\(hidden) hidden lines"
    }
}

/// What a file shows in place of, or above, its lines.
enum FileNotice: Hashable, Sendable {
    case binary
    /// GitHub didn't send the file's lines.
    case omitted
    case renamed(from: String, to: String)
    case copied(from: String, to: String)
    case modeChanged(old: String, new: String)
    case empty
    /// The diff is long, so it is not rendered until the user asks.
    case large(lines: Int)
}

struct DiffRow: Identifiable, Hashable, Sendable {
    enum Kind: Hashable, Sendable {
        case hunk(HunkHeader)
        case unified(LineCell)
        case split(old: LineCell?, new: LineCell?)
        case notice(FileNotice)
        /// A card and the side of its line. Only the iOS diff has these rows. The Mac shows a line's
        /// comments in a popover.
        case card(ReviewCard, side: DiffSide)
    }

    let id: RowID
    let kind: Kind

    /// The row's code lines: one, the two sides of a split row, or none. A context line of a split row counts once.
    var cells: [LineCell] {
        switch kind {
        case .unified(let cell): [cell]
        case .split(let old, let new): old == new ? [old].compactMap { $0 } : [old, new].compactMap { $0 }
        case .hunk, .notice, .card: []
        }
    }
}

extension DiffLine.Numbers {
    /// The side that shows the line's comments. A deleted line's comments are on the old side, and any other line's
    /// are on the new side.
    var side: DiffSide { newNumber == nil ? .left : .right }
}

extension [DiffRow] {
    /// Returns the index of the row whose ID is `id`. A split row's ID identifies its new line. If no
    /// row has the ID of a deleted line, returns the index of the split row that shows the line on its
    /// old side.
    func firstIndex(showing id: RowID) -> Int? {
        if let index = firstIndex(where: { $0.id == id }) { return index }
        guard case .line(let numbers) = id.item, numbers.side == .left else { return nil }
        return firstIndex { row in
            if case .split(let old?, _) = row.kind { row.id.file == id.file && old.line.numbers == numbers } else { false }
        }
    }
}

/// The unchanged lines of one file that the user has revealed, and those still hidden.
struct FileExpansion: Hashable, Sendable {
    /// Hidden lines by region index. Empty until the file's text is loaded.
    private(set) var regions: [Int: HiddenRegion] = [:]
    /// Lines revealed from the top of a region. They follow the hunk above it.
    private(set) var top: [Int: [DiffLine]] = [:]
    /// Lines revealed from the bottom of a region. They lead into the hunk below it.
    private(set) var bottom: [Int: [DiffLine]] = [:]

    init() {}

    init(regions: [HiddenRegion]) {
        self.regions = Dictionary(regions.map { ($0.hunkIndex, $0) }) { first, _ in first }
    }

    func hidden(in region: Int) -> Int { regions[region]?.lines.count ?? 0 }

    /// Reveals lines of a region.
    ///
    /// - Returns: The lines that became visible, for styling.
    @discardableResult
    mutating func expand(region: Int, _ expansion: Expansion) -> [DiffLine] {
        guard let revealed = regions[region]?.expand(expansion), !revealed.isEmpty else { return [] }
        if case .up = expansion {
            bottom[region] = revealed + (bottom[region] ?? [])
        } else {
            top[region, default: []] += revealed
        }
        return revealed
    }

    /// Whether any line of the region has been revealed.
    func isOpened(_ region: Int) -> Bool { top[region] != nil || bottom[region] != nil }
}

/// A file with more diff lines than this is collapsed behind a "Load diff" button.
let largeFileLineLimit = 2_000

/// Builds the rows of one file.
///
/// Per region `r` and the hunk below it, the order is: lines revealed from
/// the region's top, the hunk header, lines revealed from the region's
/// bottom, then the hunk's own lines.
///
/// - Parameters:
///   - showsLargeDiff: Whether the user asked to see a diff over ``largeFileLineLimit``.
///   - text: The styled text of a line.
func diffRows(
    file: FileDiff, expansion: FileExpansion, layout: DiffLayout, showsLargeDiff: Bool = false,
    text: (DiffLine) -> AttributedString
) -> [DiffRow] {
    func row(_ item: RowID.Item, _ kind: DiffRow.Kind) -> DiffRow {
        DiffRow(id: RowID(file: file.id, item: item), kind: kind)
    }
    func cell(_ line: DiffLine) -> LineCell { LineCell(line: line, text: text(line)) }
    func context(_ lines: [DiffLine]) -> [DiffRow] {
        lines.map { line in
            row(.line(line.numbers), layout == .unified ? .unified(cell(line)) : .split(old: cell(line), new: cell(line)))
        }
    }

    var rows: [DiffRow] = []
    var notices: [FileNotice] = []
    switch file.change {
    // Both notices say that the file has no changes, but a file with an omitted diff can have some.
    case .renamed(let from, let to) where file.hunks.isEmpty && file.content != .omitted: notices.append(.renamed(from: from, to: to))
    case .copied(let from, let to) where file.hunks.isEmpty && file.content != .omitted: notices.append(.copied(from: from, to: to))
    default: break
    }
    if file.isModeChange, let old = file.oldMode, let new = file.newMode {
        notices.append(.modeChanged(old: old, new: new))
    }
    if file.content == .binary {
        notices.append(.binary)
    } else if file.content == .omitted {
        notices.append(.omitted)
    } else if file.hunks.isEmpty, notices.isEmpty {
        notices.append(.empty)
    }
    let lineCount = file.hunks.reduce(0) { $0 + $1.lines.count }
    let isHeldBack = lineCount > largeFileLineLimit && !showsLargeDiff
    if isHeldBack { notices.append(.large(lines: lineCount)) }
    rows += notices.enumerated().map { row(.notice($0.offset), .notice($0.element)) }
    guard !isHeldBack else { return rows }

    let hunks = file.hunks
    for region in 0...hunks.count {
        rows += context(expansion.top[region] ?? [])

        let hidden = expansion.hidden(in: region)
        if region < hunks.count {
            let hunk = hunks[region]
            // Once a region is fully revealed, its hunks read as one block.
            if hidden > 0 || !expansion.isOpened(region) {
                // Revealed lines make the hunk start earlier than its range says, so the range goes.
                let isOpened = expansion.isOpened(region)
                let header = HunkHeader(
                    region: region,
                    range: isOpened ? "" : "@@ -\(hunk.oldStart),\(hunk.oldCount) +\(hunk.newStart),\(hunk.newCount) @@",
                    heading: isOpened ? "" : hunk.sectionHeading, hidden: hidden,
                    canExpandDown: region > 0, canExpandUp: true
                )
                rows.append(row(.hunk(oldStart: hunk.oldStart, newStart: hunk.newStart), .hunk(header)))
            }
            rows += context(expansion.bottom[region] ?? [])
            switch layout {
            case .unified:
                rows += hunk.lines.map { row(.line($0.numbers), .unified(cell($0))) }
            case .split:
                rows += hunk.splitRows.compactMap { pair in
                    guard let anchor = pair.new ?? pair.old else { return nil }
                    return row(.line(anchor.numbers), .split(old: pair.old.map(cell), new: pair.new.map(cell)))
                }
            }
        } else if hidden > 0 {
            let header = HunkHeader(
                region: region, range: "", heading: "", hidden: hidden,
                canExpandDown: !hunks.isEmpty, canExpandUp: false
            )
            rows.append(row(.end, .hunk(header)))
        }
    }
    return rows
}

/// The row indexes to remove from the old list and to insert into the new one.
struct RowChanges: Equatable {
    var removed = IndexSet()
    var inserted = IndexSet()
}

/// Computes the removals and insertions that turn the rows `old` into `new`.
///
/// - Returns: `nil` when rows that stay changed their order, or an ID repeats. The list then reloads.
func rowChanges(from old: [RowID], to new: [RowID]) -> RowChanges? {
    let oldSet = Set(old)
    let newSet = Set(new)
    guard oldSet.count == old.count, newSet.count == new.count else { return nil }
    var changes = RowChanges()
    for (index, id) in old.enumerated() where !newSet.contains(id) { changes.removed.insert(index) }
    for (index, id) in new.enumerated() where !oldSet.contains(id) { changes.inserted.insert(index) }
    let kept = old.lazy.filter(newSet.contains)
    guard kept.elementsEqual(new.lazy.filter(oldSet.contains)) else { return nil }
    return changes
}
