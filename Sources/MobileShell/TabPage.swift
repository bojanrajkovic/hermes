import GitHubKit

/// A page above a tab's list in the tab's navigation stack.
///
/// The app computes each tab's path from what the tab has open and from the screen's width, so a
/// change of width changes the path and leaves the open item and its files alone. This file compiles
/// on macOS too, where the tests run.
enum TabPage: Hashable {
    /// The lists of a repository, in the Repositories tab.
    case repository(RepositoryRef)
    /// The page of the pull request or issue that the tab has open.
    case item(ItemKey)
    /// The changed files of the pull request that the tab has open.
    case files(ItemKey)

    /// Returns the pages above a tab's list.
    ///
    /// On a narrow screen, the open item's page and then its files cover the list. On a wide screen,
    /// they show beside the list pane, and the pane shows the pull request's page only while the files
    /// take that page's place.
    /// - Parameters:
    ///   - repositories: The repository whose lists the tab shows. Empty in the other tabs.
    ///   - open: The pull request or issue that the tab has open.
    ///   - showsFiles: Whether the tab shows the changed files of `open`.
    static func path(repositories: [RepositoryRef], open: ItemKey?, showsFiles: Bool, isWide: Bool) -> [TabPage] {
        var path = repositories.map(TabPage.repository)
        guard let open else { return path }
        if !isWide || showsFiles { path.append(.item(open)) }
        if !isWide && showsFiles { path.append(.files(open)) }
        return path
    }

    /// What closes when the user goes back from one path to a shorter one.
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
