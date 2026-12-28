#if os(iOS)
import AccountsUI
import GitHubKit
import SwiftUI

/// The iPhone and iPad app's window. It shows the signed-out screen while nobody is
/// signed in, and the app for the current user otherwise.
public struct RootView: View {
    @State private var accounts = RootView.accounts()
    @Environment(\.scenePhase) private var phase

    public init() {}

    public var body: some View {
        Group {
            if let login = accounts.currentLogin, let client = accounts.client {
                // `.id(login)` makes a new `MainView` for each user, so one user's lists never show for another user.
                MainView(accounts: accounts, login: login, client: client).id(login)
            } else {
                SignedOutView(model: accounts)
            }
        }
        .signInSheet(accounts)
        .onChange(of: phase, initial: true) {
            if phase == .active { Task { await accounts.refreshCurrent() } }
        }
    }

    /// Creates the app's `AccountsModel`. A debug build reads two environment variables, so
    /// a script can take a screenshot of each screen: `HERMES_DEMO=1` signs in two invented
    /// users, and `HERMES_SCREEN=sign-in` starts a sign-in at launch.
    private static func accounts() -> AccountsModel {
        #if DEBUG
        let environment = ProcessInfo.processInfo.environment
        let accounts = environment["HERMES_DEMO"] == "1"
            ? AccountsModel(storage: DemoStorage(), defaults: UserDefaults(suiteName: "hermes-demo")!)
            : AccountsModel()
        if environment["HERMES_SCREEN"] == "sign-in" { accounts.startSignIn() }
        return accounts
        #else
        return AccountsModel()
        #endif
    }
}

#if DEBUG
/// Two invented signed-in users for `HERMES_DEMO=1`, kept in memory. Their tokens
/// are not real, so GitHub rejects every request made with them.
private final class DemoStorage: SignInStorage, @unchecked Sendable {
    private let lock = NSLock()
    private var signIns = ["monalisa", "octocat"].map { login in
        SignIn(
            login: login, name: nil, avatarURL: URL(string: "https://github.com/\(login).png")!,
            token: UserToken(
                accessToken: "demo", accessTokenExpiresAt: .distantFuture, refreshToken: "demo", refreshTokenExpiresAt: .distantFuture
            )
        )
    }

    func all() -> [SignIn] { lock.withLock { signIns } }
    func save(_ signIn: SignIn) { lock.withLock { signIns = signIns.filter { $0.login != signIn.login } + [signIn] } }
    func remove(login: String) { lock.withLock { signIns.removeAll { $0.login == login } } }
}
#endif
#endif
