#if os(iOS)
import GitHubKit
import HermesUI
import StateKit
import SwiftUI

/// The Inbox tab. It shows a chip for each cross-repository filter and lists the pull requests
/// under the selected filter. The `needsAttention` filter is selected at launch.
struct InboxView: View {
    let store: GitHubStore
    let login: String
    @Binding var open: ItemKey?
    @State private var filter = InboxFilter.needsAttention

    var body: some View {
        let pullRequests = store.openPullRequests(of: login)
        let attention = store.attention(of: login)
        let now = Date.now
        let list = filter.list(pullRequests, viewer: login, attention: attention, now: now, showingAllBots: false)

        List {
            RefreshError(store: store, login: login)
            PullRequestRows(groups: list.groups, open: $open, reasons: list.reasons, showsRepository: true)
        }
        .listStyle(.plain)
        .overlay {
            LoadState(store: store, login: login, isEmpty: list.groups.isEmpty) {
                ContentUnavailableView(
                    "No Pull Requests", systemImage: filter.symbol, description: Text(filter.emptyDescription)
                )
            }
        }
        .safeAreaInset(edge: .top, spacing: 0) {
            FilterChips(selection: $filter) { filter in
                pullRequests.count {
                    filter.matches($0, viewer: login, attention: attention, now: now, showingAllBots: false)
                }
            }
        }
        .navigationTitle("Inbox")
        .pushing($open, in: store)
    }
}

/// One row of chips that scrolls sideways. Each chip shows a filter's short title and the
/// number of pull requests under that filter.
private struct FilterChips: View {
    @Binding var selection: InboxFilter
    let count: (InboxFilter) -> Int

    var body: some View {
        ScrollView(.horizontal) {
            HStack(spacing: Theme.rowGlyphSpacing) {
                ForEach(InboxFilter.allCases) { filter in
                    let count = count(filter)
                    let chip = Button { selection = filter } label: {
                        Text(verbatim: "\(filter.shortTitle) \(count)").monospacedDigit()
                    }
                    .accessibilityLabel("\(filter.title), \(count)")

                    if filter == selection {
                        chip.buttonStyle(.borderedProminent).accessibilityAddTraits(.isSelected)
                    } else {
                        chip.buttonStyle(.bordered).foregroundStyle(.primary)
                    }
                }
            }
            .buttonBorderShape(.capsule)
            .padding(.horizontal)
            .padding(.vertical, Theme.rowGlyphSpacing)
        }
        .scrollIndicators(.hidden)
        .background(.bar, ignoresSafeAreaEdges: [])
    }
}
#endif
