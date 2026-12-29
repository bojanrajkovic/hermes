#if os(iOS)
import GitHubKit
import HermesUI
import StateKit
import SwiftUI

/// The Inbox tab. It lists the pull requests under one cross-repository filter, grouped by
/// repository. The navigation title is the filter's short title, and a tap on it opens a menu of the
/// filters. The `needsAttention` filter is selected at launch.
struct InboxView: View {
    @Bindable var user: UserModel
    @Binding var open: ItemKey?
    @State private var filter = InboxFilter.needsAttention

    var body: some View {
        let store = user.github
        let owner = user.owner
        // The filters use this login to find the user's own pull requests and those that need the user's attention.
        let viewer = user.login
        let pullRequests = user.pullRequests
        let attention = store.attention(of: owner)
        let now = Date.now
        // The All filter lists every bot pull request.
        let list = filter.list(
            pullRequests, repositories: user.repositories, viewer: viewer, attention: attention, now: now,
            showingAllBots: filter == .all
        )

        List {
            RefreshError(store: store, login: owner)
            ForEach(list.sections) { section in
                Section {
                    if !user.collapsedRepositories.contains(section.ref) {
                        PullRequestRows(groups: section.groups, open: $open, reasons: list.reasons)
                    }
                } header: {
                    RepositoryHeader(
                        section: section, count: list.matchCount(in: section), collapsed: $user.collapsedRepositories
                    )
                }
            }
        }
        .listStyle(.plain)
        .overlay {
            LoadState(store: store, login: owner, isEmpty: list.sections.isEmpty) {
                ContentUnavailableView(
                    "No Pull Requests", systemImage: filter.symbol, description: Text(filter.emptyDescription)
                )
            }
        }
        .navigationTitle(filter.shortTitle)
        .navigationSubtitle(owner)
        // iOS draws the title menu's chevron only on an inline title.
        .navigationBarTitleDisplayMode(.inline)
        .toolbarTitleMenu {
            Picker("Filter", selection: $filter) {
                ForEach(InboxFilter.allCases) { filter in
                    let count = pullRequests.count {
                        filter.matches($0, viewer: viewer, attention: attention, now: now, showingAllBots: filter == .all)
                    }
                    Label("\(filter.shortTitle) (\(count))", systemImage: filter.symbol)
                }
            }
        }
    }
}

/// The header of a repository's pull requests in the Inbox. A tap collapses or expands the repository.
private struct RepositoryHeader: View {
    let section: RepositorySection
    /// The number of the repository's pull requests under the filter.
    let count: Int
    @Binding var collapsed: Set<RepositoryRef>
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        let isCollapsed = collapsed.contains(section.ref)
        Button {
            withAnimation(reduceMotion ? nil : .default) {
                if isCollapsed { collapsed.remove(section.ref) } else { collapsed.insert(section.ref) }
            }
        } label: {
            HStack(spacing: Theme.rowMetaSpacing) {
                Text(section.ref.name).font(Theme.Fonts.paneHeading).foregroundStyle(Color(.label))
                if section.isPrivate { Image(systemName: "lock").imageScale(.small) }
                Text(count, format: .number).monospacedDigit()
                Spacer(minLength: 4)
                Image(systemName: "chevron.right")
                    .imageScale(.small)
                    .rotationEffect(.degrees(isCollapsed ? 0 : 90))
            }
            .font(Theme.Fonts.rowSummary)
            .foregroundStyle(Color(.secondaryLabel))
            .frame(minHeight: Theme.tapSize)
            .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .textCase(nil)
        // Rows scroll under the pinned header, so it needs an opaque background that also covers the list's side margins.
        .background { Color(.systemBackground).padding(.horizontal, -Theme.detailInset) }
        .listRowInsets(.vertical, 0)
        .accessibilityLabel(
            "\(section.ref.name)\(section.isPrivate ? ", private" : ""), \(count == 1 ? "1 pull request" : "\(count) pull requests")"
        )
        .accessibilityValue(isCollapsed ? "collapsed" : "expanded")
        .accessibilityAddTraits(.isHeader)
    }
}
#endif
