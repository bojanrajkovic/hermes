#if os(iOS)
import GitHubKit
import StateKit
import SwiftUI

/// Shows the page of the pull request or issue that a tab has open. A tab stores the open
/// item as an `ItemKey`, which has only a repository and a number. The page shows `IssuePage`
/// when the store has an issue for the key, and `PullRequestPage` otherwise.
struct ItemPage: View {
    let key: ItemKey
    let store: GitHubStore

    var body: some View {
        // A repository numbers its pull requests and issues in one sequence, so the store has a pull
        // request or an issue for a key, never both.
        if store.issue(key) != nil {
            IssuePage(key: key, store: store)
        } else {
            PullRequestPage(key: key, store: store)
        }
    }
}
#endif
