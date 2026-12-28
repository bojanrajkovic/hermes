import Foundation
import GitHubKit

/// A cross-repository pull request filter.
public enum InboxFilter: String, CaseIterable, Identifiable, Sendable {
    case needsAttention, yours, failing, drafts, bots, all

    public var id: Self { self }

    public var title: String {
        switch self {
        case .needsAttention: "Needs Your Attention"
        case .yours: "Yours"
        case .failing: "Failing CI"
        case .drafts: "Drafts"
        case .bots: "Bots"
        case .all: "All Pull Requests"
        }
    }

    public var symbol: String {
        switch self {
        case .needsAttention: "bell"
        case .yours: "person"
        case .failing: "xmark.octagon"
        case .drafts: "pencil.line"
        case .bots: "gearshape.2"
        case .all: "tray.full"
        }
    }

    /// Whether `pullRequest` belongs under this filter.
    ///
    /// Every filter except `bots` leaves out the bot pull requests the bot
    /// filter hides. `bots` lists every bot pull request.
    ///
    /// - Parameters:
    ///   - viewer: The signed-in user's login.
    ///   - attention: The viewer's part in each pull request, for `needsAttention`.
    public func matches(
        _ pullRequest: PullRequest, viewer: String, attention: AttentionSignals, now: Date, showingAllBots: Bool
    ) -> Bool {
        if self == .bots { return pullRequest.author?.isBot == true }
        guard pullRequest.isShown(showingAllBots: showingAllBots) else { return false }

        switch self {
        case .needsAttention: return attentionReason(for: pullRequest, viewer: viewer, signals: attention, now: now) != nil
        case .yours: return pullRequest.author?.login == viewer
        case .failing: return pullRequest.checkState?.isFailing == true
        case .drafts: return pullRequest.isDraft
        case .bots, .all: return true
        }
    }
}
