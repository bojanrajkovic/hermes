import StateKit
import SwiftUI

extension View {
    /// Keeps `interest` fresh in `store` while this view is on screen. Views that show the
    /// same interest share one poll, and it stops when the last of them goes away.
    ///
    /// When the `isDemo` environment value is true, the modifier skips the poll, and the view
    /// shows the records already in the store.
    public func showing(_ interest: Interest, in store: GitHubStore) -> some View {
        modifier(Showing(interest: interest, store: store))
    }
}

private struct Showing: ViewModifier {
    let interest: Interest
    let store: GitHubStore
    @Environment(\.isDemo) private var isDemo

    func body(content: Content) -> some View {
        content.task(id: interest) {
            if !isDemo { await store.showing(interest) }
        }
    }
}

extension EnvironmentValues {
    /// True while the store holds invented records, as in the iOS app's demo mode. GitHub
    /// rejects the demo users' tokens, so a load would replace the records with an error.
    @Entry public var isDemo = false
}
