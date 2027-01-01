#if os(iOS)
import GitHubKit
import HermesUI
import StateKit
import SwiftUI

/// The rows of a repository's list of open issues, most recently updated first. A tap on a
/// row opens the issue. The last row reports how many issues have loaded, and it loads the
/// next page when it scrolls into view.
struct IssueRows: View {
    let repository: RepositoryRef
    let store: GitHubStore
    /// The pull request or issue that the list's tab has open.
    @Binding var open: ItemKey?
    @Environment(\.isDemo) private var isDemo

    var body: some View {
        let list = store.issueList(of: repository)
        let issues = store.listedIssues(of: repository)
        let total = store.openIssueCount(of: repository)

        ForEach(issues) { issue in
            let key = ItemKey(repository: repository, number: issue.number)
            Button {
                open = key
            } label: {
                IssueRow(issue: issue)
            }
            .tint(.primary)
            .contextMenu { LinkActions(url: issue.url, title: issue.title) }
            // The open issue's row stays highlighted while the issue is on screen.
            .cardRowFill(open == key ? Theme.openRowFill : nil)
        }

        if let error = list.error {
            Label(error, systemImage: "exclamationmark.triangle")
                .font(Theme.Fonts.rowMeta)
                .foregroundStyle(.secondary)
                .lineLimit(2)
        }
        if list.hasNextPage || list.isLoading {
            HStack(spacing: Theme.rowGlyphSpacing) {
                if list.isLoading {
                    ProgressView()
                    Text("Loading issues…")
                } else {
                    Button("Load More") { Task { await store.loadMoreIssues(of: repository) } }
                }
                Spacer(minLength: 4)
                if let total { Text("\(issues.count) of \(total)").monospacedDigit() }
            }
            .font(Theme.Fonts.rowMeta)
            .foregroundStyle(.secondary)
            // After a page fails to load, the row requests it again only when the user taps Load More,
            // so a failing request doesn't repeat in a loop.
            // The load runs in its own task, so it finishes even if this row scrolls off screen.
            .task(id: issues.count) {
                if list.error == nil, !isDemo { Task { await store.loadMoreIssues(of: repository) } }
            }
        } else if let total, total > 0 {
            Text(total == 1 ? "1 issue loaded" : "All \(total) issues loaded")
                .font(Theme.Fonts.rowMeta)
                .foregroundStyle(.tertiary)
        }
    }
}
#endif
