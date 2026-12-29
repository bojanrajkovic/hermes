import GitHubKit
import StateKit
import SwiftUI

/// A list row for an issue. On the Mac, the first line shows the issue's state, title, and age, and
/// the second line shows its number, labels, linked pull requests, and comment count. On iOS,
/// `ItemRow` lays out the row.
public struct IssueRow: View {
    private let issue: Issue
    private let repositoryName: String?
    /// Labels shown before the rest collapse into "+N".
    private static let labelLimit = 3

    /// - Parameter repositoryName: The repository's name, which the row shows before the number.
    ///   Pass it in a list that spans repositories.
    public init(issue: Issue, repositoryName: String? = nil) {
        self.issue = issue
        self.repositoryName = repositoryName
    }

    public var body: some View {
        row.accessibilityElement(children: .combine)
    }

    #if os(iOS)
    private var row: some View {
        ItemRow(title: issue.title, updatedAt: issue.updatedAt) {
            IssueStateGlyph(state: issue.state)
        } details: {
            Text(verbatim: reference).monospacedDigit().lineLimit(1).truncationMode(.middle)
            labels
            counts
        }
    }
    #else
    private var row: some View {
        HStack(alignment: .top, spacing: Theme.rowGlyphSpacing) {
            IssueStateGlyph(state: issue.state)
                .frame(width: Theme.avatarSize)
                .padding(.top, 2)
            VStack(alignment: .leading, spacing: 2) {
                HStack(alignment: .firstTextBaseline, spacing: Theme.rowMetaSpacing) {
                    Text(issue.title)
                        .font(Theme.Fonts.rowTitle)
                        .lineLimit(1)
                        .truncationMode(.tail)
                    Spacer(minLength: 4)
                    RelativeTime(issue.updatedAt)
                        .font(Theme.Fonts.rowMeta)
                        .foregroundStyle(.secondary)
                }
                HStack(spacing: Theme.rowMetaSpacing) {
                    Text(verbatim: reference)
                        .monospacedDigit()
                        .lineLimit(1)
                        .fixedSize()
                    labels
                    Spacer(minLength: 4)
                    counts
                }
                .font(Theme.Fonts.rowMeta)
                .foregroundStyle(.secondary)
            }
        }
        .padding(.vertical, Theme.rowVerticalPadding)
    }
    #endif

    private var reference: String { "\(repositoryName ?? "")#\(issue.number)" }

    @ViewBuilder
    private var labels: some View {
        ForEach(issue.labels.prefix(Self.labelLimit), id: \.self) {
            LabelChip(name: $0.name, hexColor: $0.color)
        }
        if issue.labels.count > Self.labelLimit {
            Text(verbatim: "+\(issue.labels.count - Self.labelLimit)").lineLimit(1).fixedSize()
        }
    }

    @ViewBuilder
    private var counts: some View {
        if !issue.linkedPullRequests.isEmpty {
            Label("\(issue.linkedPullRequests.count)", systemImage: "arrow.triangle.pull")
                .labelStyle(.compact)
                .help(linkedHelp)
                .accessibilityLabel(linkedHelp)
        }
        if issue.commentCount > 0 {
            Label("\(issue.commentCount)", systemImage: "bubble")
                .labelStyle(.compact)
                .accessibilityLabel(issue.commentCount == 1 ? "1 comment" : "\(issue.commentCount) comments")
        }
    }

    private var linkedHelp: String {
        "Linked pull requests: " + issue.linkedPullRequests.map { "#\($0.number)" }.joined(separator: ", ")
    }
}

public struct IssueStateGlyph: View {
    private let state: Issue.State

    public init(state: Issue.State) {
        self.state = state
    }

    public var body: some View {
        Image(systemName: state == .open ? "smallcircle.filled.circle" : "checkmark.circle")
            .foregroundStyle(state == .open ? Color.green : Color.purple)
            .help(state == .open ? "Open" : "Closed")
            .accessibilityLabel(state == .open ? "Open issue" : "Closed issue")
    }
}

/// An icon and a number set tight, for counts on a row's metadata line.
public struct CompactLabelStyle: LabelStyle {
    public func makeBody(configuration: Configuration) -> some View {
        HStack(spacing: 2) {
            configuration.icon
            configuration.title.monospacedDigit().lineLimit(1)
        }
        .fixedSize()
    }
}

extension LabelStyle where Self == CompactLabelStyle {
    public static var compact: CompactLabelStyle { CompactLabelStyle() }
}

/// A list row for a repository. It shows the repository's name, then its counts of pull requests and open issues.
public struct RepositoryRow: View {
    private let section: RepositorySection
    private let showsCounts: Bool

    /// - Parameter showsCounts: Pass `false` where the row's children show the counts.
    public init(section: RepositorySection, showsCounts: Bool = true) {
        self.section = section
        self.showsCounts = showsCounts
    }

    public var body: some View {
        HStack(spacing: Theme.rowMetaSpacing) {
            Label(section.ref.name, systemImage: section.isPrivate ? "lock" : "book.closed")
                .lineLimit(1)
                .truncationMode(.tail)
            Spacer(minLength: 4)
            if showsCounts {
                HStack(spacing: Theme.rowGlyphSpacing) {
                    if section.shownPullRequestCount > 0 {
                        Label("\(section.shownPullRequestCount)", systemImage: "arrow.triangle.pull").labelStyle(.compact)
                    }
                    if section.shownPullRequestCount == 0, section.hiddenBotCount > 0 {
                        Label("\(section.hiddenBotCount)", systemImage: "eye.slash")
                            .labelStyle(.compact)
                            .help("Bot pull requests hidden")
                    }
                    if section.openIssueCount > 0 {
                        Label("\(section.openIssueCount)", systemImage: "smallcircle.filled.circle").labelStyle(.compact)
                    }
                }
                .font(Theme.Fonts.rowMeta)
                .foregroundStyle(.secondary)
            }
        }
        .accessibilityElement(children: .combine)
        .accessibilityLabel(
            [
                section.ref.name,
                section.shownPullRequestCount == 1 ? "1 pull request" : "\(section.shownPullRequestCount) pull requests",
                section.openIssueCount == 1 ? "1 issue" : "\(section.openIssueCount) issues",
            ].joined(separator: ", ")
        )
    }
}
