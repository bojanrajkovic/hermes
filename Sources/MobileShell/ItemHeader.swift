#if os(iOS)
import GitHubKit
import HermesUI
import StateKit
import SwiftUI

/// The header of a pull request's or an issue's page. It shows the title and number, then the
/// repository, the author, and the time of the last update, and then `details`, one under another.
/// Text that doesn't fit on one line wraps onto the next.
struct ItemHeader<Details: View>: View {
    let key: ItemKey
    let title: String
    let author: User?
    let updatedAt: Date
    @ViewBuilder let details: Details

    var body: some View {
        VStack(alignment: .leading, spacing: Theme.rowGlyphSpacing) {
            Text("\(Text(title)) \(Text(verbatim: "#\(key.number)").foregroundStyle(.secondary))")
                .font(Theme.Fonts.detailTitle)
                .textSelection(.enabled)

            // Each dot is part of the text before it, so a new line never starts with a dot.
            FlowLayout(spacing: Theme.rowMetaSpacing) {
                Text(verbatim: "\(key.repository) ·")
                HStack(spacing: Theme.rowMetaSpacing) {
                    AvatarView(url: author?.avatarURL)
                    Text(verbatim: "\(author?.login ?? "ghost") ·")
                }
                TimelineView(.periodic(from: .now, by: 60)) { _ in
                    Text("updated \(updatedAt.formatted(.relative(presentation: .named, unitsStyle: .narrow)))")
                }
            }
            .font(Theme.Fonts.pageMeta)
            .foregroundStyle(.secondary)

            details
        }
    }
}

/// The line in a header that says what blocks a pull request, or that the pull request or issue is
/// merged or closed. The line starts with a colored dot and then `lead` in bold, which is the
/// strongest blocker or the state. The other blockers follow, each in its own color.
struct StatusLine: View {
    private let lead: String
    private let tint: Color
    private let others: [MergeBlocker]

    init(_ lead: String, tint: Color, others: [MergeBlocker] = []) {
        self.lead = lead
        self.tint = tint
        self.others = others
    }

    init(_ status: PullRequestStatus) {
        switch status {
        case .blocked(let strongest, let others): self.init(strongest.label, tint: strongest.kind.tint, others: others)
        case .ready: self.init("Ready to merge", tint: .green)
        case .merged: self.init(LinkedPullRequest.State.merged.label, tint: LinkedPullRequest.State.merged.tint)
        case .closed: self.init(LinkedPullRequest.State.closed.label, tint: LinkedPullRequest.State.closed.tint)
        }
    }

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: Theme.rowMetaSpacing) {
            Image(systemName: "circle.fill").imageScale(.small).foregroundStyle(tint)
            // A single `Text` can wrap between any two words. Each separator is joined to the blocker before it,
            // so a new line never starts with a separator.
            others.reduce(Text(lead).fontWeight(.semibold)) { line, blocker in
                Text("\(line)\(Text(verbatim: " ·").foregroundStyle(.secondary)) \(Text(blocker.label).foregroundStyle(blocker.kind.tint))")
            }
        }
        .font(Theme.Fonts.rowSummary)
        .accessibilityElement()
        .accessibilityLabel(([lead] + others.map(\.label)).joined(separator: ", "))
    }
}

extension MergeBlocker.Kind {
    fileprivate var tint: Color {
        switch self {
        case .problem: .red
        case .waiting: .orange
        case .neutral: .secondary
        }
    }
}
#endif
