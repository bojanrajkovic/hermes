import GitHubKit
import StateKit
import SwiftUI

/// A pull request in a list. On the Mac, the first line has the CI state, title, and age, and the
/// second has the author, number, state, and size.
/// On iOS, `ItemRow` lays out the row. The iOS row leaves out the author's login and colors the
/// reason's badge with `AttentionReason.tint`.
public struct PullRequestRow: View {
    private let pullRequest: PullRequest
    private let closedState: LinkedPullRequest.State?
    private let reason: AttentionReason?
    private let showsRepository: Bool
    private let showsLineCounts: Bool

    #if os(iOS)
    @ScaledMetric(relativeTo: .caption) private var avatarSize = Theme.rowAvatarSize
    #endif

    /// - Parameters:
    ///   - closedState: Merged or closed once Hermes knows it. Such a pull request stays listed until GitHub's search catches up.
    ///   - reason: Why it is in the attention inbox.
    ///   - showsRepository: Names the repository beside the number, for a list with no repository headers.
    ///   - showsLineCounts: Pass `false` to leave out the added and deleted line counts, for a narrow list.
    public init(
        pullRequest: PullRequest, closedState: LinkedPullRequest.State? = nil, reason: AttentionReason? = nil,
        showsRepository: Bool = false, showsLineCounts: Bool = true
    ) {
        self.pullRequest = pullRequest
        self.closedState = closedState
        self.reason = reason
        self.showsRepository = showsRepository
        self.showsLineCounts = showsLineCounts
    }

    public var body: some View {
        row
            .accessibilityElement(children: .combine)
            .accessibilityLabel(accessibilityLabel)
    }

    #if os(iOS)
    private var row: some View {
        ItemRow(title: pullRequest.title, updatedAt: pullRequest.updatedAt) {
            glyph
        } details: {
            HStack(spacing: Theme.rowMetaSpacing) {
                AvatarView(url: pullRequest.author?.avatarURL, size: avatarSize)
                Text(verbatim: reference).monospacedDigit().lineLimit(1).truncationMode(.middle)
            }
            if showsLineCounts { DiffCounts(additions: pullRequest.additions, deletions: pullRequest.deletions) }
            if let reason { Badge(reason.label, tint: reason.tint) }
            if pullRequest.isDraft { Badge("Draft", systemImage: "pencil.line") }
            if let decision = pullRequest.reviewDecision { ReviewDecisionGlyph(decision: decision) }
            if pullRequest.mergeable == .conflicting { ConflictGlyph() }
        }
    }
    #else
    private var row: some View {
        HStack(alignment: .top, spacing: Theme.rowGlyphSpacing) {
            glyph
                .frame(width: Theme.avatarSize)
                .padding(.top, 2)
            VStack(alignment: .leading, spacing: 2) {
                HStack(alignment: .firstTextBaseline, spacing: Theme.rowMetaSpacing) {
                    Text(pullRequest.title)
                        .font(Theme.Fonts.rowTitle)
                        .lineLimit(1)
                        .truncationMode(.tail)
                    Spacer(minLength: 4)
                    RelativeTime(pullRequest.updatedAt)
                        .font(Theme.Fonts.rowMeta)
                        .foregroundStyle(.secondary)
                }
                // A narrow sidebar drops the author's name before it cuts anything else.
                ViewThatFits(in: .horizontal) {
                    meta(showingLogin: true)
                    meta(showingLogin: false)
                }
                .font(Theme.Fonts.rowMeta)
                .foregroundStyle(.secondary)
            }
        }
        .padding(.vertical, Theme.rowVerticalPadding)
    }

    private func meta(showingLogin: Bool) -> some View {
        HStack(spacing: Theme.rowMetaSpacing) {
            AvatarView(url: pullRequest.author?.avatarURL, size: Theme.rowAvatarSize)
                .help(pullRequest.author?.login ?? "Deleted account")
            Text(verbatim: reference)
                .monospacedDigit()
                .lineLimit(1)
                .fixedSize()
            if showingLogin {
                Text(pullRequest.author?.login ?? "ghost")
                    .lineLimit(1)
                    .fixedSize()
            }
            if let reason { Badge(reason.label) }
            if pullRequest.isDraft { Badge("Draft", systemImage: "pencil.line") }
            if let decision = pullRequest.reviewDecision { ReviewDecisionGlyph(decision: decision) }
            if pullRequest.mergeable == .conflicting { ConflictGlyph() }
            Spacer(minLength: 4)
            if showsLineCounts { DiffCounts(additions: pullRequest.additions, deletions: pullRequest.deletions) }
        }
    }
    #endif

    private var reference: String {
        showsRepository ? "\(pullRequest.repository.name)#\(pullRequest.number)" : "#\(pullRequest.number)"
    }

    /// The merged or closed symbol as the detail view shows it, otherwise the checks.
    @ViewBuilder
    private var glyph: some View {
        if let closedState, closedState != .open {
            Image(systemName: closedState.symbol)
                .foregroundStyle(closedState.tint)
                .help(closedState.label)
                .accessibilityLabel(closedState.label)
        } else {
            StatusGlyph(StatusKind(pullRequest.checkState))
        }
    }

    private var accessibilityLabel: String {
        var parts = ["Pull request \(pullRequest.number)", pullRequest.title]
        if let reason { parts.insert(reason.label, at: 0) }
        if let author = pullRequest.author { parts.append("by \(author.login)") }
        if pullRequest.isDraft { parts.append("draft") }
        if let decision = pullRequest.reviewDecision { parts.append(decision.label) }
        if pullRequest.mergeable == .conflicting { parts.append("merge conflicts") }
        if let closedState, closedState != .open { parts.append(closedState.label) } else { parts.append(StatusKind(pullRequest.checkState).label) }
        return parts.joined(separator: ", ")
    }
}

extension AttentionReason {
    /// The color of the reason's badge:
    /// - red when the pull request is blocked
    /// - blue when someone is waiting for the viewer's review
    /// - green when the pull request can merge
    /// - the secondary color for every other reason
    public var tint: Color {
        switch self {
        case .reviewRequested, .teamReviewRequested: .blue
        case .changesRequested, .failingChecks, .conflicts, .needsRebase: .red
        case .readyToMerge: .green
        case .newCommits, .mentioned, .openedRecently: .secondary
        }
    }
}

extension StatusKind {
    public init(_ state: ChecksRollup?) {
        switch state {
        case .passed: self = .passed
        case .failed: self = .failed
        case .optionalFailed: self = .warning
        case .pending: self = .pending
        case .missing: self = .missing
        case nil: self = .none
        }
    }
}

extension LinkedPullRequest.State {
    public var label: String {
        switch self {
        case .open: "Open"
        case .closed: "Closed"
        case .merged: "Merged"
        }
    }

    public var symbol: String {
        switch self {
        case .open: "arrow.triangle.pull"
        case .closed: "xmark.circle"
        case .merged: "arrow.triangle.merge"
        }
    }

    public var tint: Color {
        switch self {
        case .open: .green
        case .closed: .red
        case .merged: .purple
        }
    }
}

extension ReviewDecision {
    public var label: String {
        switch self {
        case .approved: "Approved"
        case .changesRequested: "Changes requested"
        case .reviewRequired: "Review required"
        }
    }

    public var symbol: String {
        switch self {
        case .approved: "person.fill.checkmark"
        case .changesRequested: "person.fill.xmark"
        case .reviewRequired: "person.fill.questionmark"
        }
    }

    public var tint: Color {
        switch self {
        case .approved: .green
        case .changesRequested: .red
        case .reviewRequired: .secondary
        }
    }
}

public struct ReviewDecisionGlyph: View {
    private let decision: ReviewDecision
    @Environment(\.backgroundProminence) private var prominence

    public init(decision: ReviewDecision) {
        self.decision = decision
    }

    public var body: some View {
        Image(systemName: decision.symbol)
            .foregroundStyle(prominence == .increased ? AnyShapeStyle(.primary) : AnyShapeStyle(decision.tint))
            .help(decision.label)
            .accessibilityLabel(decision.label)
    }
}

public struct ConflictGlyph: View {
    public init() {}

    public var body: some View {
        Image(systemName: "exclamationmark.triangle.fill")
            .foregroundStyle(.yellow)
            .help("Merge conflicts")
            .accessibilityLabel("Merge conflicts")
    }
}

/// Added and deleted line counts. The sign carries the meaning; the color repeats it.
///
/// On a selected row's highlight the counts take the row's text color,
/// because green and red do not read on the accent color.
public struct DiffCounts: View {
    private let additions: Int
    private let deletions: Int
    @Environment(\.backgroundProminence) private var prominence

    public init(additions: Int, deletions: Int) {
        self.additions = additions
        self.deletions = deletions
    }

    public var body: some View {
        let onHighlight = prominence == .increased
        HStack(spacing: 4) {
            Text(verbatim: "+\(additions)").foregroundStyle(onHighlight ? AnyShapeStyle(.primary) : AnyShapeStyle(.green))
            Text(verbatim: "−\(deletions)").foregroundStyle(onHighlight ? AnyShapeStyle(.primary) : AnyShapeStyle(.red))
        }
        .monospacedDigit()
        .lineLimit(1)
        .fixedSize()
        .accessibilityElement()
        .accessibilityLabel("\(additions) additions, \(deletions) deletions")
    }
}

/// The label of a stack's row. It shows the number of pull requests, the base branch, and each pull
/// request's CI state in order. At an accessibility text size on iOS, the parts wrap onto more lines.
public struct StackRow: View {
    private let stack: PullRequestStack
    @Environment(\.dynamicTypeSize) private var typeSize

    public init(stack: PullRequestStack) {
        self.stack = stack
    }

    public var body: some View {
        Group {
            if typeSize.isAccessibilitySize {
                FlowLayout(spacing: Theme.rowGlyphSpacing) {
                    size
                    base
                    checks
                }
            } else {
                HStack(spacing: Theme.rowGlyphSpacing) {
                    size
                    base
                    Spacer(minLength: 4)
                    checks
                }
            }
        }
        .padding(.vertical, Theme.rowVerticalPadding)
        .accessibilityElement(children: .combine)
        .accessibilityLabel("Stack of \(stack.size) pull requests into \(stack.baseRefName)")
    }

    private var size: some View {
        HStack(spacing: Theme.rowGlyphSpacing) {
            Image(systemName: "square.stack.3d.up")
                .foregroundStyle(.secondary)
                #if os(macOS)
                .frame(width: Theme.avatarSize)
                #endif
            Text("Stack of \(stack.size)")
                .font(Theme.Fonts.rowTitle)
                .lineLimit(1)
        }
    }

    private var base: some View {
        Text(verbatim: "→ \(stack.baseRefName)")
            .font(Theme.Fonts.rowMeta)
            .foregroundStyle(.secondary)
            .lineLimit(1)
            .truncationMode(.middle)
    }

    private var checks: some View {
        HStack(spacing: 2) {
            ForEach(stack.pullRequests) { StatusGlyph(StatusKind($0.checkState)) }
        }
        .font(Theme.Fonts.rowMeta)
    }
}
