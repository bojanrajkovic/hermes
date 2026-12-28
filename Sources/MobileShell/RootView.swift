#if os(iOS)
import AccountsUI
import SwiftUI

/// The iPhone and iPad app's window. It shows the signed-out screen while nobody is
/// signed in, and the app for the current user otherwise.
public struct RootView: View {
    @State private var model = AppModel()
    @Environment(\.scenePhase) private var phase

    public init() {}

    public var body: some View {
        Group {
            if let user = model.user {
                // `.id` makes a new `MainView` for each user, so one user's view state never shows for another user.
                MainView(accounts: model.accounts, user: user).id(user.login)
            } else {
                SignedOutView(model: model.accounts)
            }
        }
        .signInSheet(model.accounts)
        .onChange(of: model.accounts.currentLogin) { model.userChanged() }
        .onChange(of: phase, initial: true) {
            switch phase {
            case .active:
                Task {
                    await model.accounts.refreshCurrent()
                    await model.user?.loadOwners()
                }
            case .background: model.saveSnapshot()
            default: break
            }
        }
    }
}
#endif
