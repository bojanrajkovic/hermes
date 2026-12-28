import GitHubKit

/// A page above a tab's list in the tab's navigation stack.
///
/// The app computes each tab's path from what the tab has open and from the screen's width. When the
/// width changes, the path changes, and the open item and its files stay open.
///
/// This file compiles on macOS too, where the tests run.
enum TabPage: Hashable {
    /// The lists of a repository, in the Repositories tab.
    case repository(RepositoryRef)
    /// The page of the pull request or issue that the tab has open.
    case item(ItemKey)
    /// The changed files of the pull request that the tab has open.
    case files(ItemKey)

    /// Returns the pages above a tab's list.
    ///
    /// On a narrow screen, the open item's page covers the list, and the item's files cover that page.
    /// On a wide screen, the item's page shows beside the list pane. When the files are open, they
    /// show beside the pane, and the item's page moves into the pane.
    /// - Parameters:
    ///   - repositories: The repository that the user opened in the Repositories tab. Empty when
    ///     no repository is open, and in every other tab.
    ///   - open: The pull request or issue that the tab has open.
    ///   - showsFiles: Whether the tab shows the changed files of `open`.
    static func path(repositories: [RepositoryRef], open: ItemKey?, showsFiles: Bool, isWide: Bool) -> [TabPage] {
        var path = repositories.map(TabPage.repository)
        guard let open else { return path }
        if !isWide || showsFiles { path.append(.item(open)) }
        if !isWide && showsFiles { path.append(.files(open)) }
        return path
    }

    /// The item or the files that close when the user goes back.
    enum Closed {
        case item, files
    }

    /// Returns what closes when the user goes back from `old` to `new`. Nil when neither the item nor its files close.
    static func closed(from old: [TabPage], to new: [TabPage], isWide: Bool) -> Closed? {
        let popped = old.filter { !new.contains($0) }
        let isItemPopped = popped.contains { if case .item = $0 { true } else { false } }
        // On a wide screen, the item still shows beside the pane after its page leaves the pane.
        if isItemPopped { return isWide ? .files : .item }
        return popped.contains { if case .files = $0 { true } else { false } } ? .files : nil
    }
}
