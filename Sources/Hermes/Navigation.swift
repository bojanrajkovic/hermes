import Foundation
import GitHubKit
import StateKit
import HermesUI

/// A pull request or issue, named by repository and number.
/// What a window was opened with, kept current as it changes: the window's
/// account, a `hermes://` link to what it shows, the pull request tab, and which
/// list groups are open. macOS saves it with the window, so a relaunch restores them.
struct WindowState: Codable, Hashable {
    var id = UUID()
    var login: String?
    var url: URL?
    var tab = PullRequestTab.files
    /// `WindowModel.expansion`: list groups the user opened or closed, by node ID.
    var expansion: [String: Bool] = [:]

    init(id: UUID = UUID(), login: String? = nil, url: URL? = nil, tab: PullRequestTab = .files, expansion: [String: Bool] = [:]) {
        self.id = id
        self.login = login
        self.url = url
        self.tab = tab
        self.expansion = expansion
    }

    private enum CodingKeys: String, CodingKey { case id, login, url, tab, expansion }

    /// A window saved before a field existed restores with that field's default.
    init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        id = try container.decode(UUID.self, forKey: .id)
        login = try container.decodeIfPresent(String.self, forKey: .login)
        url = try container.decodeIfPresent(URL.self, forKey: .url)
        tab = try container.decodeIfPresent(PullRequestTab.self, forKey: .tab) ?? .files
        expansion = try container.decodeIfPresent([String: Bool].self, forKey: .expansion) ?? [:]
    }
}
extension PullRequest {
    /// The pull requests that merge when this one does: itself, and for a
    /// stacked one the open members of its stack below it, bottom first.
    func mergeSet(among pullRequests: [PullRequest]) -> [PullRequest] {
        guard let entry = stack else { return [self] }
        let below = pullRequests
            .filter { $0.stack?.stackID == entry.stackID && ($0.stack?.position ?? 0) < entry.position }
            .sorted { ($0.stack?.position ?? 0) < ($1.stack?.position ?? 0) }
        return below + [self]
    }
}

/// What the detail pane shows.
enum Destination: Hashable, Sendable {
    case pullRequest(ItemKey)
    case issue(ItemKey)
    case session(UUID)
    /// A local branch that has no open pull request, read from the user's checkout.
    case localBranch(LocalBranchKey)
}

/// The tabs of a pull request's detail pane.
enum PullRequestTab: Int, CaseIterable, Identifiable, Sendable, Codable {
    case conversation, files, checks, sessions

    var id: Self { self }

    var title: String {
        switch self {
        case .conversation: "Conversation"
        case .files: "Files"
        case .checks: "Checks"
        case .sessions: "Sessions"
        }
    }
}

/// Which of a repository's lists the middle column shows.
enum RepositoryList: String, CaseIterable, Identifiable, Sendable {
    /// Local stacks shows only for a repository with a checkout.
    case pullRequests, issues, localStacks

    var id: Self { self }
}

/// What the sidebar selected for the middle column to list: an Inbox filter, a repository,
/// or the sessions.
enum Scope: Hashable, Sendable {
    case filter(InboxFilter)
    case repository(RepositoryRef)
    case sessions
}
