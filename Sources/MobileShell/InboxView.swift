#if os(iOS)
import GitHubKit
import HermesUI
import StateKit
import SwiftUI

/// The Inbox tab. It lists the pull requests under one cross-repository filter, with one card for
/// each repository. The large title is the filter's short title, and a tap on it opens a menu of
/// the filters. The `needsAttention` filter is selected at launch.
struct InboxView<Account: View>: View {
    @Bindable var user: UserModel
    @Binding var open: ItemKey?
    /// The avatar button. The bar puts it at the trailing end of the title's line.
    @ViewBuilder let account: Account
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
        .listStyle(.insetGrouped)
        .overlay {
            LoadState(store: store, login: owner, isEmpty: list.sections.isEmpty) {
                ContentUnavailableView(
                    "No Pull Requests", systemImage: filter.symbol, description: Text(filter.emptyDescription)
                )
            }
        }
        // A large title in the navigation bar scrolls away with the list. This inset contains the title, the
        // filter menu, and the avatar button, so they stay on screen while the list scrolls.
        .safeAreaInset(edge: .top, spacing: 0) {
            VStack(alignment: .leading, spacing: 0) {
                HStack(spacing: Theme.rowMetaSpacing) {
                    filterMenu(pullRequests, viewer: viewer, attention: attention, now: now)
                    Spacer(minLength: 0)
                    account
                }
                if !user.organization.isEmpty {
                    Text(user.organization).font(Theme.Fonts.rowSummary).foregroundStyle(.secondary)
                }
            }
            .padding(.horizontal, Theme.detailInset)
            .padding(.vertical, Theme.rowMetaSpacing)
            .background(Color(.systemGroupedBackground))
            .overlay(alignment: .bottom) { Divider() }
        }
        // The view hides the navigation bar because the bar above the list replaces it. It still sets a navigation
        // title, because the Back button's menu shows that title.
        .navigationTitle(filter.shortTitle)
        .navigationBarTitleDisplayMode(.inline)
        .toolbarVisibility(.hidden, for: .navigationBar)
    }

    private func filterMenu(_ pullRequests: [PullRequest], viewer: String, attention: AttentionSignals, now: Date) -> some View {
        Menu {
            Picker("Filter", selection: $filter) {
                ForEach(InboxFilter.allCases) { filter in
                    let count = pullRequests.count {
                        filter.matches($0, viewer: viewer, attention: attention, now: now, showingAllBots: filter == .all)
                    }
                    Label("\(filter.shortTitle) (\(count))", systemImage: filter.symbol)
                }
            }
        } label: {
            HStack(spacing: Theme.rowMetaSpacing) {
                Text(filter.shortTitle).lineLimit(1).minimumScaleFactor(0.5)
                Image(systemName: "chevron.down").font(Theme.Fonts.paneHeading)
            }
            .font(Theme.Fonts.pageTitle)
            .foregroundStyle(Color(.label))
        }
        .accessibilityAddTraits(.isHeader)
    }
}

/// The header of a repository's pull requests in the Inbox. A tap collapses or expands the repository.
private struct RepositoryHeader: View {
    let section: RepositorySection
    /// The number of the repository's pull requests under the filter.
    let count: Int
    @Binding var collapsed: Set<RepositoryRef>
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.dynamicTypeSize) private var typeSize

    var body: some View {
        let isCollapsed = collapsed.contains(section.ref)
        Button {
            withAnimation(reduceMotion ? nil : .default) {
                if isCollapsed { collapsed.remove(section.ref) } else { collapsed.insert(section.ref) }
            }
        } label: {
            HStack(spacing: Theme.rowMetaSpacing) {
                Text(section.ref.name)
                    .font(Theme.Fonts.paneHeading)
                    .foregroundStyle(Color(.label))
                    // At the largest text sizes, a word can be wider than the list pane. The name shrinks instead of breaking.
                    .lineLimit(typeSize.isAccessibilitySize ? 1 : nil)
                    .minimumScaleFactor(0.5)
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
        .listRowInsets(.vertical, 0)
        .accessibilityLabel(
            "\(section.ref.name)\(section.isPrivate ? ", private" : ""), \(count == 1 ? "1 pull request" : "\(count) pull requests")"
        )
        .accessibilityValue(isCollapsed ? "collapsed" : "expanded")
        .accessibilityAddTraits(.isHeader)
    }
}
#endif
