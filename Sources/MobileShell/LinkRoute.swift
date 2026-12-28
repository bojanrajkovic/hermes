import Foundation
import GitHubKit

/// What the iOS app does with a link. The link is a `hermes://` link that another app or the
/// share extension opened, or a link that the user tapped in a comment.
///
/// This file compiles on macOS too, where the tests run.
enum LinkRoute: Equatable {
    /// Show the page of the pull request or issue. The number can be a pull request's or an
    /// issue's in either kind of link, because GitHub accepts an issue's number in a pull
    /// request link, and a pull request's number in an issue link. For a number that isn't in
    /// the store, the app fetches the item from GitHub.
    case item(ItemKey)
    /// Show the repository's pull requests in the Repositories tab.
    case repository(RepositoryRef)
    /// Show the stack's bottom pull request.
    case stack(RepositoryRef, number: Int)
    /// Open the web page in the browser. The app has no page for it.
    case browser(URL)
    /// Show an alert. Neither the app nor the browser can open the link, such as `hermes://octo`.
    case unreadable

    /// - Parameters:
    ///   - open: The pull request or issue whose page is on screen.
    ///   - lists: Whether the account's Repositories tab lists a repository.
    init(url: URL, open: ItemKey? = nil, lists: (RepositoryRef) -> Bool) {
        let isWeb = url.scheme?.lowercased() != "hermes"
        switch DeepLink(url: url) {
        case nil:
            self = isWeb ? .browser(url) : .unreadable
        case .repository where isWeb:
            // A github.com path with two parts can be a page such as /settings/tokens.
            self = .browser(url)
        case .repository(let repository):
            self = lists(repository) ? .repository(repository) : .browser(Self.page("\(repository)"))
        case .issue(let repository, let number, _), .pullRequest(let repository, let number, _):
            let key = ItemKey(repository: repository, number: number)
            // A web link to the item on screen points to something the page doesn't show, such
            // as a comment or a commit, so the link opens in the browser.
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

extension ItemKey {
    /// The `hermes://` link that opens this pull request or issue in the app. A page opens
    /// another item through this link, so the app shows the item as it shows any link's target.
    var appURL: URL {
        // The link is a pull request link for either kind, because `LinkRoute` reads both kinds the same way.
        URL(string: "hermes://\(repository)/pull/\(number)")!
    }
}
