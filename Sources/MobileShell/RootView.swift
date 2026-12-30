#if os(iOS)
import AccountsUI
import SwiftUI

/// The iPhone and iPad app's window. It shows the signed-out screen while nobody is
/// signed in, and the app for the current user otherwise.
public struct RootView: View {
    private let model = AppModel.shared
    /// A link that another app asked Hermes to open. It waits here while nobody is signed in.
    @State private var link: URL?
    @Environment(\.scenePhase) private var phase

    public init() {}

    public var body: some View {
        Group {
            if let user = model.user {
                // `.id` makes a new `MainView` for each user, so one user's view state never shows for another user.
                MainView(accounts: model.accounts, user: user, relays: model.relays, link: $link).id(user.login)
            } else {
                SignedOutView(model: model.accounts)
            }
        }
        .signInSheet(model.accounts)
        .onOpenURL { link = $0 }
        .onChange(of: model.accounts.currentLogin) { model.userChanged() }
        .onChange(of: phase, initial: true) {
            switch phase {
            case .active:
                Task {
                    await model.accounts.refreshCurrent()
                    await model.user?.loadOwners()
                }
                Task { await model.user?.archives.removeExpired() }
            case .background: model.saveSnapshot()
            default: break
            }
            updateRelays()
        }
        .onChange(of: model.accounts.signIns.map(\.login)) { updateRelays() }
        .task { await model.relays.keepConnected() }
    }

    /// Keeps the relays connected while a user is signed in and the app isn't in the background,
    /// and looks for the relays that a new user's accounts publish.
    private func updateRelays() {
        model.relays.setConnected(!model.accounts.signIns.isEmpty && phase != .background)
        if phase == .active { Task { await model.relays.discover(for: model.accounts) } }
    }
}
#endif
