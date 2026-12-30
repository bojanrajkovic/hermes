import StateKit

/// What the Relays sheet says about a tenant, and whether the avatar button shows a badge for it.
///
/// This file compiles on macOS too, where the tests run.
struct RelayStatus: Equatable {
    let text: String
    /// Whether the tenant stays disconnected until the user signs in to it. False for a connection
    /// that dropped, because the app reconnects by itself.
    let needsAttention: Bool

    /// - Parameters:
    ///   - state: The state of the tenant's connection. Nil before the app first tries to connect.
    ///   - signInError: Why the last sign-in to the tenant failed.
    init(state: RelayState?, signInError: String? = nil) {
        switch state {
        case nil, .connecting: (text, needsAttention) = ("Connecting…", false)
        case .connected(let repositories):
            (text, needsAttention) = (repositories.count == 1 ? "Connected, 1 repository" : "Connected, \(repositories.count) repositories", false)
        case .waiting: (text, needsAttention) = ("Reconnecting…", false)
        case .signedOut: (text, needsAttention) = (signInError ?? "Sign in to get live updates.", true)
        case .gone: (text, needsAttention) = (signInError ?? "This account is no longer on the relay. Ask the account's owner for a new link.", true)
        }
    }
}
