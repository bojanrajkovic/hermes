#if os(iOS)
import GitHubKit
import HermesUI
import StateKit
import SwiftUI

/// The Inbox tab. It shows a chip for each cross-repository filter and lists the pull requests
/// under the selected filter. The `needsAttention` filter is selected at launch.
struct InboxView: View {
    let store: GitHubStore
    /// The owner whose pull requests the tab lists.
    let owner: String
    /// The signed-in user. The filters use this login to find the user's own pull requests and
    /// those that need the user's attention.
    let viewer: String
    @Binding var open: ItemKey?
    @State private var filter = InboxFilter.needsAttention

    var body: some View {
        let pullRequests = store.openPullRequests(of: owner)
        let attention = store.attention(of: owner)
        let now = Date.now
        // The All filter lists every bot pull request.
        let list = filter.list(pullRequests, viewer: viewer, attention: attention, now: now, showingAllBots: filter == .all)

        List {
            // The chips are the list's pinned section header. If they were in a bar above the
            // list, the bar's scroll view would inset its content by the navigation bar's safe
            // area and draw the chips below the bar.
            Section {
                RefreshError(store: store, login: owner)
                PullRequestRows(groups: list.groups, open: $open, reasons: list.reasons, showsRepository: true)
            } header: {
                FilterChips(selection: $filter) { filter in
                    pullRequests.count {
                        filter.matches($0, viewer: viewer, attention: attention, now: now, showingAllBots: filter == .all)
                    }
                }
            }
        }
        .listStyle(.plain)
        .overlay {
            LoadState(store: store, login: owner, isEmpty: list.groups.isEmpty) {
                ContentUnavailableView(
                    "No Pull Requests", systemImage: filter.symbol, description: Text(filter.emptyDescription)
                )
            }
        }
        .navigationTitle("Inbox")
        .navigationSubtitle(owner)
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
                        chip.accessibilityAddTraits(.isSelected)
                    } else {
                        // A list header dims `.primary`, so the chip's label uses `Color(.label)`.
                        chip.tint(Color(.systemGray5)).foregroundStyle(Color(.label))
                    }
                }
            }
            // The `.bordered` style loses its fill while the header is pinned.
            .buttonStyle(.borderedProminent)
            .buttonBorderShape(.capsule)
            .padding(.horizontal)
            .padding(.vertical, Theme.rowGlyphSpacing)
        }
        .scrollIndicators(.hidden)
        .font(Theme.Fonts.body)
        .textCase(nil)
        // Rows scroll under the pinned header, so the header needs an opaque background to hide them.
        .background(Color(.systemBackground))
        .listRowInsets(EdgeInsets())
    }
}
#endif
