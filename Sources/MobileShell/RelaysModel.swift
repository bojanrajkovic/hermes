#if os(iOS)
import AccountsUI
import AuthenticationServices
import GitHubKit
import StateKit
import UIKit

/// A relay tenant that the app asks whether to join.
struct RelayOffer: Equatable {
    let tenant: RelayTenant
    /// The account that publishes the tenant. Nil when the tenant came from a join link and none of the user's accounts publish it.
    let published: PublishedRelay?

    var title: String { "Join the relay \(published.map { "for \($0.account)" } ?? "at \(tenant.host)")?" }
}

/// Manages the relay tenants that this device uses. It asks whether to join new tenants, shows the
/// browser sheet for signing in, and opens and closes the connections. All signed-in users share the tenants.
/// When a user signs out, the model forgets the tenants that the user joined.
@Observable @MainActor
final class RelaysModel {
    @ObservationIgnored private(set) lazy var relays = Relays(defaults: defaults) { [weak self] in self?.showSignIn($0) }
    /// The tenant of the last `hermes://relay.join` link, until the user answers whether to join it.
    var linkedTenant: RelayTenant?

    /// Why the last sign-in to each tenant failed, by the tenant's ID.
    private var signInErrors: [String: String] = [:]
    /// Whether the browser sheet of a sign-in is open. It covers the app's questions.
    private(set) var isSigningIn = false
    /// The tenants that each signed-in user's accounts publish, by the user's login.
    /// `discover(for:)` adds a user's entry when the lookup succeeds.
    @ObservationIgnored private var published: [String: [PublishedRelay]] = [:]
    @ObservationIgnored private var session: ASWebAuthenticationSession?
    @ObservationIgnored private let presenter = SignInPresenter()
    @ObservationIgnored private var backgroundTask = UIBackgroundTaskIdentifier.invalid
    private let defaults: UserDefaults

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
    }

    /// The tenant to ask about now.
    var offer: RelayOffer? {
        if let linkedTenant {
            return RelayOffer(tenant: linkedTenant, published: relays.published.first { $0.tenant == linkedTenant })
        }
        return relays.nextOffer.map { RelayOffer(tenant: $0.tenant, published: $0) }
    }

    /// Whether any tenant needs the user's attention. If so, the avatar button has a badge.
    var needsAttention: Bool { relays.memberships.contains { status(of: $0).needsAttention } }

    func status(of membership: RelayMembership) -> RelayStatus {
        RelayStatus(state: relays.states[membership.id], signInError: signInErrors[membership.id])
    }

    // MARK: Joining

    /// Looks up the tenants that the accounts of each signed-in user publish. Skips a user whose
    /// lookup already succeeded. If a lookup fails, the app tries it again the next time that it
    /// comes to the front.
    func discover(for accounts: AccountsModel) async {
        // GitHub rejects the demo users' tokens.
        guard !Demo.isOn else { return }
        for login in accounts.signIns.map(\.login) where published[login] == nil {
            let client = accounts.client(for: login)
            guard let viewer = try? await client.viewer() else { continue }
            published[login] = await client.publishedRelays(of: viewer.accounts)
        }

        keepPublished(by: accounts.signIns.map(\.login))
    }

    /// Removes the entries in `published` for users who aren't in `logins`, and passes the remaining tenants to `relays`.
    private func keepPublished(by logins: [String]) {
        published = published.filter { logins.contains($0.key) }
        // Two users can belong to one organization, so this leaves out repeats.
        relays.found(logins.flatMap { published[$0] ?? [] }.reduce(into: []) { if !$0.contains($1) { $0.append($1) } })
    }

    /// Forgets the tenants that the user `login` joined, after that user signs out. This method doesn't decline the
    /// tenants, so the app asks about a tenant again if a signed-in user's account publishes it.
    func signedOut(_ login: String, stillSignedIn: [String]) {
        for membership in Relays.memberships(relays.memberships, toForgetAfterSignOutOf: login, stillSignedIn: stillSignedIn) {
            forget(membership)
        }
        keepPublished(by: stillSignedIn)
    }

    /// Joins the tenant that the app asked about, or records that the user declined it. It records
    /// only published tenants, because the user can open a join link again.
    func answer(_ offer: RelayOffer, join: Bool) {
        if linkedTenant == offer.tenant { linkedTenant = nil }
        if join {
            self.join(offer.tenant, organization: offer.published?.organization)
        } else if offer.published != nil {
            relays.decline(offer.tenant)
        }
    }

    func join(_ tenant: RelayTenant, organization: String?) {
        relays.join(tenant, organization: organization)
        // Marks the new tenant as signed out until the sign-in ends.
        relays.sync()
    }

    /// Stops using a tenant on this device. The app doesn't ask about it again, even if an account
    /// publishes it, because the user just removed it.
    func remove(_ membership: RelayMembership) {
        forget(membership)
        relays.decline(membership.tenant)
    }

    private func forget(_ membership: RelayMembership) {
        relays.forget(membership)
        signInErrors[membership.id] = nil
    }

    // MARK: Signing in

    /// Opens a tenant's sign-in page in a browser sheet. When the relay redirects to
    /// `hermes://relay.session`, the sheet closes and the app finishes the sign-in.
    private func showSignIn(_ url: URL) {
        // The address of a tenant's sign-in page contains the tenant's ID.
        guard let tenantID = relays.memberships.map(\.id).first(where: url.pathComponents.contains) else { return }
        let session = ASWebAuthenticationSession(url: url, callback: .customScheme("hermes")) { @Sendable [weak self] link, error in
            let wasCancelled = (error as? ASWebAuthenticationSessionError)?.code == .canceledLogin
            let message = wasCancelled ? nil : error.map(describe)
            Task { @MainActor in await self?.finishSignIn(to: tenantID, link: link, error: message) }
        }
        session.presentationContextProvider = presenter
        self.session = session
        isSigningIn = session.start()
    }

    private func finishSignIn(to tenantID: String, link: URL?, error: String?) async {
        session = nil
        isSigningIn = false
        signInErrors[tenantID] = error
        if let link, case .session(let id, let grant, let state) = RelayLink(url: link) {
            signInErrors[tenantID] = await relays.finishSignIn(tenantID: id, grant: grant, state: state)
        }
    }

    // MARK: Connections

    /// Connects each tenant again when its retry delay ends. Runs until its task is cancelled.
    func keepConnected() async {
        while (try? await Task.sleep(for: GitHubStore.tick)) != nil { relays.sync() }
    }

    /// Opens or closes the connections. If a connection is still waiting for its session, the app asks iOS for
    /// background time to receive the session, because the relay may have spent the connection's token.
    func setConnected(_ isConnected: Bool) {
        guard !Demo.isOn else { return }
        if isConnected { return relays.resume() }
        relays.suspend()
        guard relays.isConnecting, backgroundTask == .invalid else { return }

        backgroundTask = UIApplication.shared.beginBackgroundTask { [weak self] in
            self?.relays.stopAll()
            self?.endBackgroundTask()
        }
        Task { [relays] in
            for await isConnecting in Observations({ @MainActor in relays.isConnecting }) where !isConnecting { break }
            endBackgroundTask()
        }
    }

    private func endBackgroundTask() {
        guard backgroundTask != .invalid else { return }
        UIApplication.shared.endBackgroundTask(backgroundTask)
        backgroundTask = .invalid
    }
}

/// Finds the window that the sign-in's browser sheet opens over.
private final class SignInPresenter: NSObject, ASWebAuthenticationPresentationContextProviding {
    func presentationAnchor(for session: ASWebAuthenticationSession) -> ASPresentationAnchor {
        let scenes = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }
        return scenes.compactMap(\.keyWindow).first ?? ASPresentationAnchor(windowScene: scenes[0])
    }
}

extension RelayTenant {
    /// The host of the tenant's server.
    var host: String { server.host() ?? server.absoluteString }
}
#endif
