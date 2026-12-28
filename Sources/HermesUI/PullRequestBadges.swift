import GitHubKit
import SwiftUI

/// The badges under a pull request's title: its state, its branches, its review decision,
/// whether it conflicts with its base, and its auto-merge method.
///
/// `body` returns the badges as sibling views, and the parent view lays them out. The Mac's
/// header puts them in an `HStack`, and the iOS page wraps them with ``FlowLayout``.
public struct PullRequestBadges: View {
    private let pullRequest: PullRequest

    public init(pullRequest: PullRequest) {
        self.pullRequest = pullRequest
    }

    public var body: some View {
        state
        BranchChips(head: pullRequest.headRefName, base: pullRequest.baseRefName)
        if let decision = pullRequest.reviewDecision {
            Badge(decision.label, systemImage: decision.symbol, tint: decision.tint)
        }
        switch pullRequest.mergeable {
        case .conflicting: Badge("Conflicts", systemImage: "exclamationmark.triangle.fill", tint: .orange)
        case .mergeable: Badge("No conflicts", systemImage: "arrow.triangle.merge")
        case .unknown: EmptyView()
        }
        if let method = pullRequest.autoMergeMethod {
            Badge("Auto-merge: \(method.shortTitle)", systemImage: "clock.arrow.trianglehead.counterclockwise.rotate.90", tint: .green)
        }
    }

    @ViewBuilder
    private var state: some View {
        switch pullRequest.state {
        case .merged, .closed:
            Badge(pullRequest.state.label, systemImage: pullRequest.state.symbol, tint: pullRequest.state.tint)
        case .open:
            if pullRequest.isDraft {
                Badge("Draft", systemImage: "pencil.line")
            } else {
                Badge("Open", systemImage: "arrow.triangle.pull", tint: .green)
            }
        }
    }
}

/// `head → base`, with long branch names truncated in the middle.
public struct BranchChips: View {
    private let head: String
    private let base: String

    public init(head: String, base: String) {
        self.head = head
        self.base = base
    }

    public var body: some View {
        HStack(spacing: 4) {
            chip(head)
            Image(systemName: "arrow.right")
                .font(.caption)
                .foregroundStyle(.secondary)
                .accessibilityLabel("into")
            chip(base)
        }
        .accessibilityElement(children: .combine)
    }

    private func chip(_ name: String) -> some View {
        Text(name)
            .font(Theme.Fonts.chip)
            .lineLimit(1)
            .truncationMode(.middle)
            .padding(.horizontal, 6)
            .padding(.vertical, 1)
            .background(.quaternary, in: RoundedRectangle(cornerRadius: Theme.badgeCornerRadius))
            .help(name)
            .textSelection(.enabled)
    }
}

/// Lays out its subviews in rows, left to right, and starts a new row when the next subview
/// doesn't fit. The layout proposes its whole width to every subview, so a subview that is
/// wider truncates its text.
public struct FlowLayout: Layout {
    private let spacing: CGFloat

    public init(spacing: CGFloat = 8) {
        self.spacing = spacing
    }

    public func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let width = proposal.width ?? .infinity
        let sizes = subviews.map { $0.sizeThatFits(ProposedViewSize(width: width, height: nil)) }
        let rows = Self.rows(widths: sizes.map(\.width), fitting: width, spacing: spacing)
        let widths = rows.map { row in row.map { sizes[$0].width }.reduce(0, +) + spacing * CGFloat(row.count - 1) }
        let heights = rows.map { row in row.map { sizes[$0].height }.max() ?? 0 }
        return CGSize(width: widths.max() ?? 0, height: heights.reduce(0, +) + spacing * CGFloat(max(rows.count - 1, 0)))
    }

    public func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        // Wraps the rows at the proposed width, as `sizeThatFits` does. SwiftUI rounds the size from
        // `sizeThatFits` to whole pixels, so the bounds can be a fraction of a point too narrow for the same rows.
        let width = proposal.width ?? .infinity
        let sizes = subviews.map { $0.sizeThatFits(ProposedViewSize(width: width, height: nil)) }
        var y = bounds.minY
        for row in Self.rows(widths: sizes.map(\.width), fitting: width, spacing: spacing) {
            let height = row.map { sizes[$0].height }.max() ?? 0
            var x = bounds.minX
            for index in row {
                subviews[index].place(
                    at: CGPoint(x: x, y: y + height / 2), anchor: .leading, proposal: ProposedViewSize(sizes[index])
                )
                x += sizes[index].width + spacing
            }
            y += height + spacing
        }
    }

    /// Returns the indices of the subviews in each row. The function adds subviews to a row
    /// while they fit in `width` with `spacing` between them, and puts at least one subview in
    /// every row.
    static func rows(widths: [CGFloat], fitting width: CGFloat, spacing: CGFloat) -> [[Int]] {
        var rows: [[Int]] = []
        var used: CGFloat = 0
        for (index, itemWidth) in widths.enumerated() {
            if let last = rows.indices.last, used + spacing + itemWidth <= width {
                rows[last].append(index)
                used += spacing + itemWidth
            } else {
                rows.append([index])
                used = itemWidth
            }
        }
        return rows
    }
}

extension TimelineEntry.Kind {
    /// The words that follow the author's login in the entry's header, such as "approved these changes".
    public var verb: String {
        switch self {
        case .comment, .review(.commented), .review(.pending): "commented"
        case .review(.approved): "approved these changes"
        case .review(.changesRequested): "requested changes"
        case .review(.dismissed): "left a review that was dismissed"
        }
    }

    /// The symbol and tint for a review that approves the pull request or requests changes.
    public var badge: (symbol: String, tint: Color)? {
        switch self {
        case .review(.approved): ("person.fill.checkmark", .green)
        case .review(.changesRequested): ("person.fill.xmark", .red)
        default: nil
        }
    }
}
