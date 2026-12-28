/// Decides whether a wide screen hides the list pane.
///
/// This file compiles on macOS too, where the tests run.
enum ListPane {
    /// - Parameters:
    ///   - isPortrait: Whether the window is taller than it is wide.
    ///   - hasOpenItem: Whether the selected tab has a pull request or an issue open. Without one,
    ///     the space beside the pane is empty, so the pane always shows.
    ///   - userHidIt: The user's last choice with the sidebar button. Nil when no choice applies.
    static func isHidden(isPortrait: Bool, hasOpenItem: Bool, userHidIt: Bool?) -> Bool {
        hasOpenItem && (userHidIt ?? isPortrait)
    }
}
