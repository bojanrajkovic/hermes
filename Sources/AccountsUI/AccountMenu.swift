#if os(iOS)
import GitHubKit
import HermesUI
import SwiftUI

/// The current user's avatar as a button. Its menu has a picker for the owner whose
/// lists the app shows: the user, or one of the user's organizations. The menu also lists the
/// signed-in users, switches between them, adds a user, and signs the current user out. Other
/// items open the list of ignored repositories, the list of relays, and the notification switches,
/// and set whether Go to Definition downloads a repository over cellular data.
public struct AccountMenu: View {
    private let model: AccountsModel
    private let owners: [Account]
    @Binding private var owner: String
    private let relayNeedsAttention: Bool
    private let showIgnoredRepositories: () -> Void
    private let showRelays: () -> Void
    private let showNotifications: () -> Void
    @AppStorage(ArchiveSettings.allowsCellularKey) private var allowsCellular = false
    /// The avatar's width and height.
    private static let avatarSize: CGFloat = 28

    /// - Parameters:
    ///   - owners: The owners the current user can pick. The menu leaves the picker out when
    ///     there are fewer than two.
    ///   - owner: The login of the selected owner.
    ///   - relayNeedsAttention: Whether a relay needs the user's attention. If so, the avatar has a badge.
    ///   - showIgnoredRepositories: Opens the list of ignored repositories.
    ///   - showRelays: Opens the list of relays.
    ///   - showNotifications: Opens the notification switches.
    public init(
        model: AccountsModel, owners: [Account], owner: Binding<String>, relayNeedsAttention: Bool,
        showIgnoredRepositories: @escaping () -> Void, showRelays: @escaping () -> Void, showNotifications: @escaping () -> Void
    ) {
        self.model = model
        self.owners = owners
        _owner = owner
        self.relayNeedsAttention = relayNeedsAttention
        self.showIgnoredRepositories = showIgnoredRepositories
        self.showRelays = showRelays
        self.showNotifications = showNotifications
    }

    public var body: some View {
        Menu {
            if owners.count > 1 {
                Picker("Owner", selection: $owner) {
                    ForEach(owners) { account in
                        Label(
                            account.name ?? account.login,
                            systemImage: account.kind == .personal ? "person.crop.circle" : "building.2.crop.circle"
                        )
                        .tag(account.login)
                    }
                }
                .pickerStyle(.inline)
            }

            Picker("Account", selection: Binding(get: { model.currentLogin }, set: { if let login = $0 { model.show(login) } })) {
                ForEach(model.signIns) { signIn in
                    Text(signIn.login).tag(signIn.login as String?)
                }
            }
            .pickerStyle(.inline)

            Section("Go to Definition") {
                Toggle("Download Repositories on Cellular", systemImage: "antenna.radiowaves.left.and.right", isOn: $allowsCellular)
            }

            Button("Ignored Repositories…", systemImage: "eye.slash", action: showIgnoredRepositories)

            Button("Relays…", systemImage: "dot.radiowaves.left.and.right", action: showRelays)

            Button("Notifications…", systemImage: "bell", action: showNotifications)

            Button("Add Account…", systemImage: "person.badge.plus") { model.startSignIn() }

            if let login = model.currentLogin {
                Button("Sign Out \(login)", systemImage: "rectangle.portrait.and.arrow.right", role: .destructive) {
                    Task { await model.signOut(login) }
                }
            }
        } label: {
            // The avatar is smaller than `Theme.tapSize`, so the frame extends the button's touch area to that size.
            AvatarView(url: model.current?.avatarURL, size: Self.avatarSize)
                .overlay(alignment: .topTrailing) {
                    if relayNeedsAttention { Circle().fill(.red).frame(width: Theme.badgeDotSize, height: Theme.badgeDotSize) }
                }
                .frame(minWidth: Theme.tapSize, minHeight: Theme.tapSize, alignment: .trailing)
                .contentShape(.rect)
        }
        .accessibilityLabel("Account")
        .accessibilityValue(relayNeedsAttention ? "A relay needs your attention" : "")
    }
}
#endif
