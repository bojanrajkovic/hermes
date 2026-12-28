/// Decides whether a wide screen hides the list pane.
///
/// This file compiles on macOS too, where the tests run.
enum ListPane {
    /// - Parameters:
    ///   - isPortrait: Whether the window is taller than it is wide.
    ///   - hasOpenItem: Whether the selected tab has a pull request or an issue open. When this is
    ///     false, the pane always shows, because the space beside it contains only a placeholder.
    ///   - userHidIt: True when the user hid the pane with the sidebar button, and false when the user
    ///     showed it. When this is nil, the pane hides only in portrait.
    static func isHidden(isPortrait: Bool, hasOpenItem: Bool, userHidIt: Bool?) -> Bool {
        hasOpenItem && (userHidIt ?? isPortrait)
    }
}
