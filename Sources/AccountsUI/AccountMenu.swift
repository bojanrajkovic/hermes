#if os(iOS)
import GitHubKit
import HermesUI
import SwiftUI

/// The current user's avatar as a toolbar button. Its menu lists the signed-in
/// users, switches between them, adds a user, and signs the current user out.
public struct AccountMenu: View {
    private let model: AccountsModel
    /// The avatar's width and height in the toolbar.
    private static let avatarSize: CGFloat = 28

    public init(model: AccountsModel) {
        self.model = model
    }

    public var body: some View {
        Menu {
            Picker("Account", selection: Binding(get: { model.currentLogin }, set: { if let login = $0 { model.show(login) } })) {
                ForEach(model.signIns) { signIn in
                    Text(signIn.login).tag(signIn.login as String?)
                }
            }
            .pickerStyle(.inline)

            Button("Add Account…", systemImage: "person.badge.plus") { model.startSignIn() }

            if let login = model.currentLogin {
                Button("Sign Out \(login)", systemImage: "rectangle.portrait.and.arrow.right", role: .destructive) {
                    Task { await model.signOut(login) }
                }
            }
        } label: {
            AvatarView(url: model.current?.avatarURL, size: Self.avatarSize)
        }
        .accessibilityLabel("Account")
    }
}
#endif
