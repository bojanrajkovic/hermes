import Foundation
import GitHubKit

/// What the iOS app does with a link. The link is a `hermes://` link that another app or the
/// share extension opened, or a link that the user tapped in a comment.
///
/// This file compiles on macOS too, where the tests run.
enum LinkRoute: Equatable {
    /// Show the page of the pull request or issue. GitHub accepts an issue's number in a pull
    /// request link, and a pull request's number in an issue link. So for a number that isn't
    /// in the store, the app fetches the item from GitHub to find out which kind it is.
    ///
    /// With a `target`, show the pull request's changed files at that file, line, or review comment.
    case item(ItemKey, target: DeepLink.PullRequestTarget? = nil)
    /// Show the repository's pull requests in the Repositories tab.
    case repository(RepositoryRef)
    /// Wait for the account's lists to load, then route the link again. Until then, the app
    /// can't tell whether the Repositories tab lists the repository.
    case waitForLists
    /// Show the stack's page.
    case stack(RepositoryRef, number: Int)
    /// Ask whether to join the relay tenant of a join link, or show an alert for another relay link.
    case relay(RelayLink)
    /// Open the web page in the browser. The app has no page for it.
    case browser(URL)
    /// Show an alert. Neither the app nor the browser can open the link, such as `hermes://octo`.
    case unreadable

    /// - Parameters:
    ///   - open: The pull request or issue whose page is on screen.
    ///   - repositories: The account's repositories that have loaded so far.
    ///   - hasLoadedLists: Whether `repositories` is complete.
    init(url: URL, open: ItemKey? = nil, repositories: [RepositoryRef], hasLoadedLists: Bool) {
        if let relay = RelayLink(url: url) {
            self = .relay(relay)
            return
        }
        let isWeb = url.scheme?.lowercased() != "hermes"
        switch DeepLink(url: url) {
        case nil:
            self = isWeb ? .browser(url) : .unreadable
        case .repository where isWeb:
            // A github.com path with two parts can be a page such as /settings/tokens.
            self = .browser(url)
        case .repository(let repository):
            if repositories.contains(repository) {
                self = .repository(repository)
            } else {
                self = hasLoadedLists ? .browser(Self.page("\(repository)")) : .waitForLists
            }
        case .pullRequest(let repository, let number, let target?) where target.isInFiles:
            self = .item(ItemKey(repository: repository, number: number), target: target)
        case .issue(let repository, let number, _), .pullRequest(let repository, let number, _):
            let key = ItemKey(repository: repository, number: number)
            // A web link to the item on screen points to something that the app can't scroll to,
            // such as a comment on the conversation or a commit, so the link opens in the browser.
            self = isWeb && key == open ? .browser(url) : .item(key)
        case .stack(let repository, let number):
            self = .stack(repository, number: number)
        }
    }

    /// Returns the URL of the github.com page at `path`.
    static func page(_ path: String) -> URL {
        URL(string: "https://github.com/")!.appending(path: path)
    }
}

extension DeepLink.PullRequestTarget {
    /// Whether the pull request's changed files show this target.
    fileprivate var isInFiles: Bool {
        switch self {
        case .files, .file, .reviewComment: true
        case .comment: false
        }
    }
}

extension ItemKey {
    /// The `hermes://` link that opens this pull request or issue in the app. A page opens
    /// another item through this link, so the app shows the item as it shows any link's target.
    var appURL: URL {
        // An issue's link also uses the `/pull/` path, because `LinkRoute` routes a pull request link and an issue link the same way.
        URL(string: "hermes://\(repository)/pull/\(number)")!
    }
}

extension RepositoryRef {
    /// The `hermes://` link that opens this repository in the app, or in the browser when the
    /// Repositories tab doesn't list it.
    var appURL: URL { URL(string: "hermes://\(self)")! }
}
